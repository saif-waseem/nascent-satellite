begin;
-- Review in isolation after DEVICE_SEATS and the catalog schema. No backfill.
-- A plan is private. Only provision the foreign-key parent for an active cloud POS.
-- No activation code, plan hash, contact details, or admin rights are copied.
create or replace function license_private.ensure_catalog_parent()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if new.module='pos' then
    if btrim(new.tenant)='' then return new; end if;
    insert into public.tenants(
      id,name,is_active,is_store_enabled,is_pos_enabled,is_cars_enabled,
      pos_tier,pos_device_limit,pos_expiry_date,is_trial_active,pos_video_gen_enabled
    )
    select p.tenant,p.tenant,true,false,true,false,p.tier,p.capacity,p.expiry,false,false
    from license_private.plans p
    where p.tenant=new.tenant and p.module='pos' and p.active and p.tier='D'
      and (p.expiry is null or p.expiry>now())
    on conflict(id) do nothing;
  end if;
  return new;
end $$;
revoke all on function license_private.ensure_catalog_parent() from public, anon, authenticated;
drop trigger if exists ensure_catalog_parent on license_private.plans;
create trigger ensure_catalog_parent after insert or update on license_private.plans
  for each row execute function license_private.ensure_catalog_parent();
-- Also cover plans predating this migration at their next valid new enrollment.
drop trigger if exists provision_on_enrollment on license_private.devices;
create trigger provision_on_enrollment after insert on license_private.devices
  for each row when (not new.revoked and new.module='pos')
  execute function license_private.ensure_catalog_parent();
commit;
