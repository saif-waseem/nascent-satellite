BEGIN;
DO $$ DECLARE
t text:='gd-test-'||gen_random_uuid(); j jsonb; r jsonb;
BEGIN
perform public.gd_set_plan(t,'pos','D',2,true,null,'tmp');
perform public.gd_device_seat(t,'pos','1','tmp');perform public.gd_device_seat(t,'pos','2','tmp');
j:=public.gd_transfer(t,'pos',null,'{"op":"begin","target":"A","capacity":1}');
perform public.gd_transfer(t,'pos','2',j||'{"op":"ready"}'::jsonb);
r:=public.gd_transfer(t,'pos','2',j||'{"op":"select"}'::jsonb);
if (r->>'remaining')::int<>1 or (r->>'claimed')::boolean then raise exception 'early';end if;
perform public.gd_transfer(t,'pos','1',j||'{"op":"ready"}'::jsonb);
perform public.gd_transfer(t,'pos','2',j||'{"op":"select"}'::jsonb);
r:=public.gd_transfer(t,'pos','2',j||'{"op":"finish","verified":true,"parts":1}'::jsonb);
if r->>'error' is distinct from 'incomplete' then raise exception 'bad: %',r;end if;
perform public.gd_transfer(t,'pos','2',j||'{"op":"part","seq":0,"payload":"abc"}'::jsonb);
r:=public.gd_transfer(t,'pos','2',j||'{"op":"finish","verified":true,"parts":1}'::jsonb);
if (r->>'retainUntil')::timestamptz is distinct from now()+interval '2 months' then raise exception 'expiry %',r;end if;
if public.gd_device_seat(t,'pos','1',null)->>'reason' is distinct from 'revoked' then raise exception 'capacity';end if;
if public.gd_transfer(t,'pos',null,j||'{"op":"download","seq":0}'::jsonb)->>'payload' is distinct from 'abc' then raise exception 'restore';end if;
UPDATE license_private.transfers SET retain_until=now() where tenant=t;
if public.gd_transfer(t,'pos',null,j||'{"op":"download","seq":0}'::jsonb)->>'payload' is not null then raise exception 'expired';end if;
END $$; SELECT 'passed' as result; ROLLBACK;
BEGIN;
DO $$ DECLARE src text; dst text; m text; t text; j jsonb; r jsonb; tests int:=0;
BEGIN
FOREACH m IN ARRAY ARRAY['cars','pos'] LOOP
 FOREACH src IN ARRAY ARRAY['A','B','C_MONTHLY','D'] LOOP
  FOREACH dst IN ARRAY ARRAY['A','B','C_MONTHLY','D'] LOOP
   IF src=dst THEN CONTINUE; END IF;
   t:='gd-test-'||gen_random_uuid();
   perform public.gd_set_plan(t,m,src,1,true,null,'tmp');
   perform public.gd_device_seat(t,m,'one','tmp');
   j:=public.gd_transfer(t,m,null,jsonb_build_object('op','begin','target',dst,'capacity',1));
   perform public.gd_transfer(t,m,'one',j||'{"op":"ready"}'::jsonb);
   perform public.gd_transfer(t,m,'one',j||'{"op":"select"}'::jsonb);
   IF src='D' THEN perform public.gd_transfer(t,m,'one',j||'{"op":"part","seq":0,"payload":"test"}'::jsonb); END IF;
   r:=public.gd_transfer(t,m,'one',j||'{"op":"finish","verified":true,"parts":1}'::jsonb);
   IF r->>'completed' IS DISTINCT FROM 'true' OR public.gd_device_seat(t,m,'one',null)->>'tier' IS DISTINCT FROM dst OR ((src='D')<>(r->>'retainUntil' IS NOT NULL)) THEN RAISE EXCEPTION 'tier mismatch %, %, %',src,dst,r;END IF;
   tests:=tests+1;
  END LOOP;
 END LOOP;
END LOOP;
IF tests<>24 THEN RAISE EXCEPTION 'incomplete';END IF;
END $$;
SELECT '24 passed' AS tests, (select active from cron.job where jobname='gd-expire-transfer-copies') as cleanup,(select owner_uid is not null from license_private.authority limit 1) as owner_configured;
ROLLBACK;
