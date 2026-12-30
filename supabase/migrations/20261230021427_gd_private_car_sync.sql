-- Private to the service RPC. Never grant a mobile client direct table access.
create table license_private.car_sync_scopes (
  tenant text primary key, topic uuid not null default gen_random_uuid(), seq bigint not null default 0
);
create table license_private.car_contracts (
  tenant text not null, id text not null, revision bigint not null,
  body jsonb, primary key (tenant,id), unique (tenant,revision),
  check (body is null or (jsonb_typeof(body)='object' and
    body @> jsonb_build_object('tenantId',tenant,'id',id)))
);
create table license_private.car_receipts (
  tenant text not null, operation uuid not null, fingerprint bytea not null,
  primary key(tenant,operation)
);
alter table license_private.car_sync_scopes enable row level security;
alter table license_private.car_contracts enable row level security;
alter table license_private.car_receipts enable row level security;
revoke all on license_private.car_sync_scopes,license_private.car_contracts,
  license_private.car_receipts from public,anon,authenticated;

create function public.gd_cars_sync(p_tenant text,p_device_hash text,p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  verb text := p_input->>'op';
  k text := p_input->>'id';
  doc jsonb := p_input->'body';
  token uuid;
  fingerprint_in bytea;
  channel_name text;
  counter bigint;
  cursor_in bigint;
  entry record;
  page jsonb := '[]';
  total_size int := 0;
begin
  perform 1 from license_private.plans p join license_private.devices d using(tenant,module)
    where p.tenant=p_tenant and p.module='cars' and p.tier='D' and p.active
      and p.expiry>now() and d.device_hash=p_device_hash and not d.revoked
    for share of p,d;
  if not found then return '{"error":"denied"}'; end if;
  if verb='pull' then
    cursor_in := greatest(0,(p_input->>'after')::bigint);
    insert into license_private.car_sync_scopes(tenant) values(p_tenant) on conflict do nothing;
    select topic::text into channel_name from license_private.car_sync_scopes where tenant=p_tenant;
    for entry in select id,revision,body from license_private.car_contracts
        where tenant=p_tenant and revision>cursor_in order by revision limit 51 loop
      total_size := total_size + coalesce(octet_length(entry.body::text),0);
      if jsonb_array_length(page)>=50 or (total_size>1500000 and jsonb_array_length(page)>0) then
        return jsonb_build_object('rows',page,'more',true,'topic',channel_name);
      end if;
      page := page || jsonb_build_array(to_jsonb(entry));
    end loop;
    return jsonb_build_object('rows',page,'more',false,'topic',channel_name);
  end if;
  if verb is null or verb not in ('put','delete') or k is null or length(k) not between 1 and 180
     or position('/' in k)>0 or p_input->>'operation' is null then return '{"error":"invalid"}'; end if;
  if verb='put' then
    if doc is null or jsonb_typeof(doc)<>'object' or
       not (doc @> jsonb_build_object('tenantId',p_tenant,'id',k)) or
       doc ?| array['sellerPhotoUrl','buyerPhotoUrl'] or octet_length(doc::text)>7200000
       then return '{"error":"invalid"}'; end if;
  else
    doc := null;
  end if;
  token := (p_input->>'operation')::uuid;
  fingerprint_in := sha256(convert_to(jsonb_build_array(verb,k,doc)::text,'UTF8'));
  insert into license_private.car_receipts(tenant,operation,fingerprint)
    values(p_tenant,token,fingerprint_in) on conflict do nothing;
  if not found then
    if exists(select 1 from license_private.car_receipts where tenant=p_tenant
        and operation=token and fingerprint=fingerprint_in)
      then return jsonb_build_object('ack',token); end if;
    return '{"error":"conflict"}';
  end if;
  -- Serialize revision assignment with commit per shop, including tombstones.
  insert into license_private.car_sync_scopes as s(tenant,seq) values(p_tenant,1)
    on conflict(tenant) do update set seq=s.seq+1 returning seq,topic::text into counter,channel_name;
  insert into license_private.car_contracts(tenant,id,revision,body) values(p_tenant,k,counter,doc)
    on conflict(tenant,id) do update set revision=excluded.revision,body=excluded.body;
  begin
    perform realtime.send('{}'::jsonb,'refresh','cars-'||channel_name,false);
  exception when others then
    -- Hints contain no contract data. Clients also reconcile on a timer.
    null;
  end;
  return jsonb_build_object('ack',token);
end;
$$;
revoke all on function public.gd_cars_sync(text,text,jsonb) from public,anon,authenticated;
grant execute on function public.gd_cars_sync(text,text,jsonb) to service_role;
