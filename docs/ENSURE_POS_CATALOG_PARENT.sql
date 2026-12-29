-- Review in isolation after DEVICE_SEATS and the catalog schema. No backfill.
-- A plan is private. Only provision the foreign-key parent for an active cloud POS.
-- No activation code, plan hash, contact details, or admin rights are copied.
begin;
create or replace function license_private.ensure_catalog_parent()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if new.module='pos' and new.tier='D' and new.active
     and (new.expiry is null or new.expiry>now()) then
    if btrim(new.tenant)='' then raise exception 'Missing tenant identifier'; end if;
    insert into public.tenants(
      id,name,is_active,is_store_enabled,is_pos_enabled,is_cars_enabled,
      pos_tier,pos_device_limit,pos_expiry_date,is_trial_active,pos_video_gen_enabled
    ) values(
      new.tenant,new.tenant,true,false,true,false,
      new.tier,new.capacity,new.expiry,false,false
    ) on conflict(id) do nothing;
  end if;
  return new;
end $$;
revoke all on function license_private.ensure_catalog_parent() from public, anon, authenticated;
drop trigger if exists ensure_catalog_parent on license_private.plans;
create trigger ensure_catalog_parent after insert or update on license_private.plans
  for each row execute function license_private.ensure_catalog_parent();
commit;
