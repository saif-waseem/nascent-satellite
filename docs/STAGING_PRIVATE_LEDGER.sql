-- STAGING ONLY. Clients using just a publishable key (including legacy ledger reads)
-- will have no access. See CODEX-021 before evaluating a production rollout.
begin;
do $$
begin
  if current_setting('gd.staging_private_ledger', true) is distinct from 'isolated-fixture' then
    raise exception 'Only run the private ledger trial in an isolated fixture';
  end if;
end $$;

create schema if not exists gd_ledger_private;
revoke all on schema gd_ledger_private from public, anon, authenticated;
grant usage on schema gd_ledger_private to authenticated;
-- Only the migration owner seeds this table, after independent owner verification.
-- Never derive permission from a client-supplied tenant ID or editable user profile.
create table if not exists gd_ledger_private.membership (
  user_id uuid not null references auth.users(id) on delete cascade,
  tenant_id text not null references public.tenants(id) on delete cascade,
  resource text not null check(resource in ('customers','orders','sales_invoices')),
  can_write boolean not null default false,
  primary key(user_id,resource,tenant_id)
);
revoke all on gd_ledger_private.membership from public, anon, authenticated;
grant select on gd_ledger_private.membership to authenticated;
alter table gd_ledger_private.membership enable row level security;
drop policy if exists ledger_self on gd_ledger_private.membership;
create policy ledger_self on gd_ledger_private.membership for select to authenticated
  using(user_id = (select auth.uid()));

do $$
declare
  tbl text;
  access_read text;
  access_write text;
  guard text;
begin
  foreach tbl in array array['customers','orders','sales_invoices'] loop
    execute format('alter table public.%I enable row level security',tbl);
    execute format('revoke truncate, references, trigger on public.%I from public, anon, authenticated',tbl);
    foreach guard in array array['ledger_identity','ledger_read','ledger_add','ledger_edit','ledger_delete'] loop
      execute format('drop policy if exists %I on public.%I',guard,tbl);
    end loop;
    -- Restrict existing permissive rules. These guards grant no permissions by themselves.
    execute format('create policy ledger_identity on public.%I as restrictive for all to public
        using(current_user = ''authenticated'') with check(current_user = ''authenticated'')',tbl);
    access_read := format('tenant_id in (select m.tenant_id from gd_ledger_private.membership m
        where m.user_id=(select auth.uid()) and m.resource=%L)',tbl);
    access_write := format('tenant_id in (select m.tenant_id from gd_ledger_private.membership m
        where m.user_id=(select auth.uid()) and m.resource=%L and m.can_write)',tbl);
    execute format('create policy ledger_read on public.%I as restrictive for select to authenticated using (%s)',tbl,access_read);
    execute format('create policy ledger_add on public.%I as restrictive for insert to authenticated with check (%s)',tbl,access_write);
    execute format('create policy ledger_edit on public.%I as restrictive for update to authenticated using (%s) with check (%s)',tbl,access_write,access_write);
    execute format('create policy ledger_delete on public.%I as restrictive for delete to authenticated using (%s)',tbl,access_write);
  end loop;
end $$;

-- Even an operator with access to two shops must never move a row between them.
create or replace function gd_ledger_private.keep_tenant() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
  if old.tenant_id is distinct from new.tenant_id then
    raise exception 'Cannot change tenant' using errcode='42501';
  end if;
  return new;
end $$;
revoke all on function gd_ledger_private.keep_tenant() from public, anon, authenticated;
do $$
declare tbl text;
begin
  foreach tbl in array array['customers','orders','sales_invoices'] loop
    execute format('drop trigger if exists ledger_keep_tenant on public.%I',tbl);
    execute format('create trigger ledger_keep_tenant before update of tenant_id on public.%I
        for each row execute function gd_ledger_private.keep_tenant()',tbl);
  end loop;
end $$;
commit;
