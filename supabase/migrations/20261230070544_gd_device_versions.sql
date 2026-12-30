-- No business data. Only the service, after checking the caller, can use these routines.
create table license_private.device_versions (
 tenant text not null, module text not null check(module in ('pos','cars','admin')),
 device_hash text not null check(device_hash ~ '^[0-9a-f]{64}$'),
 platform text not null check(platform in ('android','windows')),
 version text not null check(version ~ '^[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}$'),
 build integer not null check(build>0), current_patch integer check(current_patch>=0),
 next_patch integer check(next_patch>=0), seen_at timestamptz not null default now(),
 primary key (tenant,module,device_hash)
);
create table license_private.release_targets (
 module text not null check(module in ('pos','cars','admin')),
 platform text not null check(platform in ('android','windows')),
 build integer not null check(build>0), version text not null check(version ~ '^[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}$'),
 patch integer not null check(patch>=0), primary key(module,platform,build)
);
alter table license_private.device_versions enable row level security;
alter table license_private.release_targets enable row level security;
revoke all on license_private.device_versions,license_private.release_targets from public,anon,authenticated;
-- Verified stable baselines, by release. Keep 212 supported independently of 213.
insert into license_private.release_targets(module,platform,build,version,patch)
 select m,p,b,v,n from (values
 ('pos',212,'1.10.11',1),('pos',213,'1.10.12',0),
 ('cars',12,'1.1.10',0),('admin',8,'0.2.6',0)
 ) t(m,b,v,n) cross join (values('android'),('windows')) platforms(p);

create function license_private.device_versions_api(p_action text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 shop text:=p_data->>'tenant';
 app text:=p_data->>'module';
 h text:=p_data->>'hash';
 result jsonb;
begin
 if p_action='report' then
   if shop is null or length(btrim(shop)) not between 1 and 150 or app is null or
      (app<>'admin' and not exists(
          select 1 from license_private.devices d join license_private.plans p using(tenant,module)
          where d.tenant=shop and d.module=app and d.device_hash=h and not d.revoked
          and p.active and (p.expiry is null or p.expiry>now())
      )) then return '{"allowed":false}'; end if;
   insert into license_private.device_versions(tenant,module,device_hash,platform,version,build,current_patch,next_patch)
   values(shop,app,h,p_data->>'platform',p_data->>'version',(p_data->>'build')::integer,
      (p_data->>'current')::integer,(p_data->>'next')::integer)
   on conflict(tenant,module,device_hash) do update set
     platform=excluded.platform,version=excluded.version,build=excluded.build,
     current_patch=excluded.current_patch,next_patch=excluded.next_patch,seen_at=now();
   return '{"allowed":true}';
 elsif p_action='target' then
   insert into license_private.release_targets(module,platform,build,version,patch)
   values(app,p_data->>'platform',(p_data->>'build')::integer,p_data->>'version',(p_data->>'patch')::integer)
   on conflict(module,platform,build) do update set patch=excluded.patch
   where license_private.release_targets.version=excluded.version;
   return jsonb_build_object('allowed',found);
 elsif p_action='list' then
   with registered as (
     select tenant,module,device_hash from license_private.devices
       where module in ('pos','cars') and not revoked
     union all
     select tenant,module,device_hash from license_private.device_versions where module='admin'
   ), page as (
     select r.tenant,r.module,
       upper(left(encode(sha256(convert_to('gd-label-v1|'||r.tenant||'|'||r.module||'|'||r.device_hash,'UTF8')),'hex'),8)) as label,
       v.platform,v.version,v.build,v.current_patch,v.next_patch,v.seen_at,t.patch as target
     from registered r left join license_private.device_versions v using(tenant,module,device_hash)
     left join license_private.release_targets t on t.module=r.module and t.platform=v.platform and t.build=v.build and t.version=v.version
     order by r.tenant,r.module,r.device_hash limit 200 offset greatest(0,(p_data->>'offset')::integer)
   ) select jsonb_build_object('devices',coalesce(jsonb_agg(to_jsonb(page)),'[]'::jsonb),
     'targets',(select jsonb_agg(to_jsonb(t) order by module,platform,build desc) from license_private.release_targets t),
     'at',now()) into result from page;
   return result;
 end if;
 return '{"allowed":false}';
end $$;
revoke all on function license_private.device_versions_api(text,jsonb) from public,anon,authenticated;
grant usage on schema license_private to service_role;
grant execute on function license_private.device_versions_api(text,jsonb) to service_role;
create function public.gd_device_versions(p_action text,p_data jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select license_private.device_versions_api(p_action,p_data);
$$;
revoke all on function public.gd_device_versions(text,jsonb) from public,anon,authenticated;
grant execute on function public.gd_device_versions(text,jsonb) to service_role;
