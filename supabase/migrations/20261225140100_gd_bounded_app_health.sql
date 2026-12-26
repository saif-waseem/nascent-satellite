create table license_private.app_health (
 app text not null check(app in ('pos','cars','admin','store','super','test')),
 platform text not null check(platform in ('windows','android','ios','macos','other')),
 category text not null check(category in ('framework','uncaught','license','sync','save','startup','timeout','format','state','network','test')),
 build integer not null check(build between 0 and 999999),
 hits integer not null default 1,
 last_seen timestamptz not null default now(),
 primary key(app,platform,category)
);
alter table license_private.app_health enable row level security;
revoke all on license_private.app_health from public,anon,authenticated;
create function public.gd_app_health(p_report jsonb default null) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if p_report is null then
 return coalesce((select jsonb_agg(to_jsonb(h) order by last_seen desc) from license_private.app_health h where last_seen>now()-interval '30 days'),'[]'::jsonb);
 end if;
 insert into license_private.app_health as h(app,platform,category,build) values(p_report->>'app',p_report->>'platform',p_report->>'category',(p_report->>'build')::int)
 on conflict(app,platform,category) do update set hits=case when h.build<>excluded.build or h.last_seen<now()-interval '30 days' then 1 else least(h.hits+1,99999999) end,build=excluded.build,last_seen=now() where h.last_seen<now()-interval '15 seconds';
 return '{"ok":true}'::jsonb;
end; $$;
revoke execute on function public.gd_app_health(jsonb) from public,anon,authenticated;
grant execute on function public.gd_app_health(jsonb) to service_role;
