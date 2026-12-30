-- Phase two only. Execute in the same transaction as the opt-in after
-- checking active clients and archiving the original grants. Never auto-run.
do $$
declare tbl text;
begin
  if current_setting('gd.archive_cutover',true) is distinct from 'clients_verified'
     or to_regprocedure('public.gd_archive_read(text,text,text,text,text)') is null then
    raise exception 'Protected readers must be verified first';
  end if;
  foreach tbl in array array['tenants','customers','sales_invoices','orders'] loop
    execute format('alter table public.%I enable row level security',tbl);
    execute format('revoke all on table public.%I from public,anon,authenticated',tbl);
    execute format('drop policy if exists gd_private_only on public.%I',tbl);
    execute format('create policy gd_private_only on public.%I as restrictive for all to anon,authenticated using(false) with check(false)',tbl);
  end loop;
end $$;
