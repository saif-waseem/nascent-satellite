-- Additive phase. Apply the separate cutover only after clients are ready.
create function license_private.gd_archive_read(shop text, device text, resource text, cursor_id text, code text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  data jsonb;
  allowed boolean;
begin
  if resource='car_profile' then
    -- Code lookup returns only a matching profile. No code or admin identity leaves the server.
    select jsonb_agg(jsonb_build_object(
       'id',t.id,'name',t.name,'createdAt',t.created_at,'isActive',true,
       'isCarsEnabled',true,'carsTier',p.tier,'carsExpiryDate',p.expiry,'carsDeviceLimit',p.capacity
    )) into data from public.tenants t join license_private.plans p on p.tenant=t.id
    where p.module='cars' and p.active and (p.expiry is null or p.expiry>now()) and t.is_active and
      ((code is not null and shop is null and length(btrim(code)) between 1 and 128
          and t.cars_activation_code=code and p.code_hash=public.gd_activation_digest(t.id,'cars',code))
        or (code is null and t.id=shop and exists(select 1 from license_private.devices d
          where d.tenant=t.id and d.module='cars' and not d.revoked and d.device_hash=device)));
    if jsonb_array_length(data)=1 then return jsonb_build_object('profile',data->0); end if;
    return '{"denied":true}';
  end if;

  select exists(
    select 1 from license_private.devices d join license_private.plans p using(tenant,module)
    where d.tenant=shop and d.module='pos' and d.device_hash=device and not d.revoked
      and p.active and (p.expiry is null or p.expiry>now())
      and (p.tier='D' or exists(
        select 1 from license_private.transfers t where t.tenant=shop and t.module='pos'
            and t.completed_at is null and t.target='D' and t.selected=device
      ))) into allowed;
  if not allowed or code is not null then return '{"denied":true}'; end if;
  if resource='customers' then
    select jsonb_agg(to_jsonb(r) order by id) into data from (
      select id,tenant_id,name,phone_number,balance,address,created_at from public.customers
      where tenant_id=shop and (cursor_id is null or id>cursor_id) order by id limit 250
    ) r;
  elsif resource='sales_invoices' then
    select jsonb_agg(to_jsonb(r) order by id) into data from (
      select id,tenant_id,invoice_number,cashier_id,cashier_name,customer_id,customer_name,
        subtotal,discount,tax,total,paid_amount,remaining_amount,payment_method,items,status,notes,created_at
      from public.sales_invoices where tenant_id=shop and (cursor_id is null or id>cursor_id) order by id limit 250
    ) r;
  else return '{"denied":true}';
  end if;
  return jsonb_build_object('rows',coalesce(data,'[]'::jsonb));
end $$;
revoke all on function license_private.gd_archive_read(text,text,text,text,text) from public,anon,authenticated;
grant usage on schema license_private to service_role;
grant execute on function license_private.gd_archive_read(text,text,text,text,text) to service_role;
create function public.gd_archive_read(shop text, device text, resource text, cursor_id text, code text)
returns jsonb language sql stable security invoker set search_path='' as $$
 select license_private.gd_archive_read(shop,device,resource,cursor_id,code);
$$;
revoke all on function public.gd_archive_read(text,text,text,text,text) from public,anon,authenticated;
grant execute on function public.gd_archive_read(text,text,text,text,text) to service_role;
