-- Apply after DEVICE_SEATS.sql and TIER_TRANSFER.sql. Only pos-staff calls this RPC.
BEGIN;
CREATE TABLE IF NOT EXISTS license_private.attendance_streams (
 tenant text PRIMARY KEY, topic uuid NOT NULL DEFAULT gen_random_uuid(), revision bigint NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS license_private.attendance (
 tenant text NOT NULL REFERENCES license_private.attendance_streams(tenant),
 id text NOT NULL, body jsonb NOT NULL, revision bigint NOT NULL, mirrored boolean NOT NULL DEFAULT false,
 PRIMARY KEY (tenant,id),
 CHECK (body->>'tenantId' = tenant AND body->>'id' = id AND length(body->>'staffId') > 0)
);
CREATE UNIQUE INDEX IF NOT EXISTS attendance_one_open ON license_private.attendance(tenant,(body->>'staffId'))
 WHERE body->>'checkOut' IS NULL;
CREATE INDEX IF NOT EXISTS attendance_delta ON license_private.attendance(tenant,revision);
REVOKE ALL ON license_private.attendance,license_private.attendance_streams FROM PUBLIC,anon,authenticated;
ALTER TABLE license_private.attendance ENABLE ROW LEVEL SECURITY;
ALTER TABLE license_private.attendance_streams ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.gd_pos_attendance(p_tenant text,p_device_hash text,p_input jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
 plan license_private.plans%ROWTYPE;
 stream license_private.attendance_streams%ROWTYPE;
 job jsonb;
 importing boolean;
 op text:=p_input->>'op';
 rec jsonb; prior jsonb; rid text;
 since bigint:=coalesce((p_input->>'since')::bigint,-1);
 changed boolean:=false;
 result jsonb;
BEGIN
 IF p_device_hash IS NULL OR op IS NULL THEN RETURN '{"error":"denied"}'; END IF;
 SELECT * INTO plan FROM license_private.plans WHERE tenant=p_tenant AND module='pos' FOR UPDATE;
 IF NOT FOUND THEN RETURN '{"error":"denied"}'; END IF;
 job:=public.gd_transfer(p_tenant,'pos',p_device_hash,'{"op":"status"}');
 IF job->>'pending' IS NULL OR job ? 'error' THEN RETURN '{"error":"denied"}'; END IF;
 importing:=coalesce(job->>'target'='D' AND job->>'selected'='true' AND job->>'remaining'='0',false);
 IF plan.tier<>'D' AND NOT importing THEN RETURN '{"error":"denied"}'; END IF;
 IF (op='import' AND NOT importing) OR
    (op IN ('checkIn','checkOut') AND (plan.tier<>'D' OR job->>'pending'<>'false')) THEN
   RETURN '{"error":"denied"}';
 END IF;

 SELECT * INTO stream FROM license_private.attendance_streams WHERE tenant=p_tenant;
 IF NOT FOUND THEN
   IF op<>'seed' THEN RETURN '{"seed":true}'; END IF;
   INSERT INTO license_private.attendance_streams(tenant) VALUES(p_tenant) RETURNING * INTO stream;
 ELSIF op='seed' THEN
   RETURN '{"ready":true}';
 END IF;
 IF op='ack' THEN
   UPDATE license_private.attendance SET mirrored=true
   WHERE tenant=p_tenant AND id=p_input->>'id' AND revision=(p_input->>'revision')::bigint;
   RETURN '{"saved":true}';
 ELSIF op IN ('seed','checkIn','checkOut','import') THEN
   FOR rec IN SELECT value FROM jsonb_array_elements(CASE WHEN op='seed' THEN p_input->'rows' ELSE jsonb_build_array(p_input->'row') END) LOOP
     rid:=rec->>'id';
     IF rid IS NULL OR rid !~ '^[a-zA-Z0-9_-]{1,150}$' THEN RAISE EXCEPTION 'Invalid attendance id'; END IF;
     SELECT body INTO prior FROM license_private.attendance WHERE tenant=p_tenant AND id=rid;
     IF op='checkOut' THEN
       IF prior IS NULL OR (prior->>'staffId') IS DISTINCT FROM (rec->>'staffId') OR rec->>'checkOut' IS NULL
       THEN RETURN '{"error":"conflict"}'; END IF;
       rec:=prior||jsonb_build_object('checkOut',rec->>'checkOut');
     END IF;
     IF (rec->>'tenantId') IS DISTINCT FROM p_tenant OR coalesce(length(rec->>'staffId'),0)=0
        OR rec->>'checkIn' IS NULL OR NOT isfinite((rec->>'checkIn')::timestamptz)
        OR (rec->>'checkOut' IS NOT NULL AND (NOT isfinite((rec->>'checkOut')::timestamptz)
          OR (rec->>'checkOut')::timestamptz < (rec->>'checkIn')::timestamptz))
        OR (op='checkIn' AND rec->>'checkOut' IS NOT NULL) THEN
       RAISE EXCEPTION 'Invalid attendance record';
     END IF;
     IF prior=rec THEN CONTINUE; END IF;
     IF prior IS NOT NULL AND (op NOT IN ('checkOut','import') OR prior->>'checkOut' IS NOT NULL
       OR rec->>'checkOut' IS NULL OR (prior-'checkOut')<>(rec-'checkOut')) THEN
       RETURN '{"error":"conflict"}';
     END IF;
     stream.revision:=stream.revision+1;
     INSERT INTO license_private.attendance(tenant,id,body,revision,mirrored)
       VALUES(p_tenant,rid,rec,stream.revision,op='seed')
       ON CONFLICT (tenant,id) DO UPDATE SET body=excluded.body,revision=excluded.revision,mirrored=false;
     changed:=true;
   END LOOP;
   IF changed THEN
     UPDATE license_private.attendance_streams SET revision=stream.revision WHERE tenant=p_tenant;
     IF op<>'seed' THEN
       -- Wake-up hint only. No staff, store or attendance fields go on the channel.
       BEGIN
         PERFORM realtime.send('{}'::jsonb,'changed','pos-clock-'||stream.topic::text,false);
       EXCEPTION WHEN OTHERS THEN NULL; -- Clients reconcile after reconnect and periodically.
       END;
     END IF;
   END IF;
 ELSIF op<>'list' THEN RETURN '{"error":"denied"}';
 END IF;
 result:=jsonb_build_object('saved',true,'revision',stream.revision,'topic','pos-clock-'||stream.topic::text);
 IF op='list' THEN
   result:=result||jsonb_build_object('rows',coalesce((SELECT jsonb_agg(body ORDER BY revision)
     FROM license_private.attendance WHERE tenant=p_tenant AND (revision>since OR since>stream.revision)),'[]'::jsonb));
 END IF;
 RETURN result||jsonb_build_object('backup',coalesce((SELECT jsonb_agg(b) FROM (
   SELECT body,revision FROM license_private.attendance WHERE tenant=p_tenant AND NOT mirrored ORDER BY revision LIMIT 4
 ) b),'[]'::jsonb));
EXCEPTION WHEN unique_violation THEN RETURN '{"error":"conflict"}';
END $$;
REVOKE ALL ON FUNCTION public.gd_pos_attendance(text,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.gd_pos_attendance(text,text,jsonb) TO service_role;
COMMIT;
