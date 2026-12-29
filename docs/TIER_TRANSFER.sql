BEGIN;
CREATE TABLE IF NOT EXISTS license_private.transfers(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 tenant text NOT NULL, module text NOT NULL,
 source text NOT NULL, target text NOT NULL CHECK(target IN ('A','B','C_MONTHLY','D')),
 capacity integer NOT NULL CHECK(capacity=-1 OR capacity>0),
 selected text, created_at timestamptz NOT NULL DEFAULT now(),
 completed_at timestamptz, retain_until timestamptz,
 FOREIGN KEY(tenant,module) REFERENCES license_private.plans(tenant,module)
);
ALTER TABLE license_private.transfers ADD COLUMN IF NOT EXISTS wait_waived boolean NOT NULL DEFAULT false;
ALTER TABLE license_private.transfers ADD COLUMN IF NOT EXISTS automatic boolean NOT NULL DEFAULT false,
 ADD COLUMN IF NOT EXISTS progress jsonb;
ALTER TABLE license_private.transfers ADD COLUMN IF NOT EXISTS designated text;
CREATE UNIQUE INDEX IF NOT EXISTS one_open_transition ON license_private.transfers(tenant,module) WHERE completed_at IS NULL;
CREATE TABLE IF NOT EXISTS license_private.transfer_chunks(
 transfer_id uuid REFERENCES license_private.transfers(id) ON DELETE CASCADE,
 seq integer NOT NULL CHECK(seq>=0), payload text NOT NULL, PRIMARY KEY(transfer_id,seq)
);
CREATE TABLE IF NOT EXISTS license_private.transfer_ready(
 transfer_id uuid REFERENCES license_private.transfers(id) ON DELETE CASCADE,
 device_hash text NOT NULL, PRIMARY KEY(transfer_id,device_hash)
);
REVOKE ALL ON ALL TABLES IN SCHEMA license_private FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION license_private.check_cutover() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF EXISTS (SELECT 1 FROM license_private.transfers WHERE tenant=OLD.tenant AND module=OLD.module AND completed_at IS NULL)
 AND (NEW.tier<>OLD.tier OR NEW.capacity<>OLD.capacity) THEN RAISE EXCEPTION 'Pending transfer'; END IF;
 IF NEW.tier<>OLD.tier AND EXISTS(SELECT 1 FROM license_private.devices WHERE tenant=OLD.tenant AND module=OLD.module AND NOT revoked)
 AND NOT EXISTS(SELECT 1 FROM license_private.transfers WHERE tenant=OLD.tenant AND module=OLD.module AND source=OLD.tier AND target=NEW.tier AND completed_at=now() AND xmin::text=pg_current_xact_id()::text)
 THEN RAISE EXCEPTION 'Transfer required'; END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS prevent_early_cutover ON license_private.plans;
CREATE TRIGGER prevent_early_cutover BEFORE UPDATE ON license_private.plans FOR EACH ROW EXECUTE FUNCTION license_private.check_cutover();
CREATE OR REPLACE FUNCTION public.gd_transfer(p_tenant text,p_module text,p_device_hash text,p_input jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
 plan license_private.plans%ROWTYPE;
 job license_private.transfers%ROWTYPE;
 op text:=p_input->>'op';
 part integer:=(p_input->>'seq')::integer;
 remaining integer;
 devices jsonb;
 automatic_request boolean:=coalesce(p_input->'automatic'='true'::jsonb,false);
 auto_mover boolean:=false;
 mover text;
BEGIN
 SELECT * INTO plan FROM license_private.plans WHERE tenant=p_tenant AND module=p_module FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('error','unpublished'); END IF;
 IF p_device_hash IS NOT NULL AND (NOT plan.active OR plan.expiry<=now() OR NOT EXISTS(
   SELECT 1 FROM license_private.devices WHERE tenant=p_tenant AND module=p_module AND device_hash=p_device_hash AND NOT revoked))
 THEN RETURN jsonb_build_object('error','denied'); END IF;
 IF op='archives' AND p_device_hash IS NULL THEN
   RETURN jsonb_build_object('items',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',t.id,'until',t.retain_until,'parts',
     (SELECT count(*) FROM license_private.transfer_chunks c WHERE c.transfer_id=t.id)) ORDER BY t.completed_at DESC),'[]'::jsonb)
     FROM license_private.transfers t WHERE t.tenant=p_tenant AND t.module=p_module AND t.retain_until>now()));
 END IF;
 IF op='download' AND p_device_hash IS NULL THEN
   RETURN jsonb_build_object('payload',(SELECT c.payload FROM license_private.transfer_chunks c JOIN license_private.transfers t ON t.id=c.transfer_id
     WHERE t.tenant=p_tenant AND t.module=p_module AND t.id::text=p_input->>'id' AND t.retain_until>now() AND c.seq=part));
 END IF;
 SELECT * INTO job FROM license_private.transfers WHERE tenant=p_tenant AND module=p_module AND completed_at IS NULL;
 IF op='begin' AND p_device_hash IS NULL THEN
   IF job.id IS NULL AND plan.tier=p_input->>'target' THEN RETURN jsonb_build_object('completed',true,'pending',false); END IF;
   IF job.id IS NULL AND plan.tier<>p_input->>'target' THEN
    INSERT INTO license_private.transfers(tenant,module,source,target,capacity,automatic,wait_waived)
      VALUES(p_tenant,p_module,plan.tier,p_input->>'target',(p_input->>'capacity')::integer,automatic_request,automatic_request) RETURNING * INTO job;
    IF automatic_request AND plan.tier IN ('B','C_MONTHLY') AND job.target IN ('B','C_MONTHLY')
       AND (job.capacity=-1 OR job.capacity >= (SELECT count(*) FROM license_private.devices
         WHERE tenant=p_tenant AND module=p_module AND NOT revoked)) THEN
       UPDATE license_private.transfers SET completed_at=now() WHERE id=job.id;
       UPDATE license_private.plans SET tier=job.target,capacity=job.capacity WHERE tenant=p_tenant AND module=p_module;
       RETURN jsonb_build_object('completed',true,'pending',false);
    END IF;
   ELSIF job.target IS DISTINCT FROM (p_input->>'target') OR job.capacity IS DISTINCT FROM (p_input->>'capacity')::integer THEN
    RETURN jsonb_build_object('error','conflict');
   END IF;
 END IF;
 -- Only the configured mover may automate a copy. If no unique source
 -- can be inferred, only the owner may nominate an enrolled device.
 IF job.id IS NOT NULL AND job.automatic THEN
   mover:=coalesce(job.selected,job.designated);
   IF mover IS NULL THEN
     SELECT CASE WHEN count(*)=1 THEN min(device_hash) END INTO mover
       FROM license_private.devices WHERE tenant=p_tenant AND module=p_module AND NOT revoked;
   END IF;
   IF mover IS NULL AND job.source IN ('B','C_MONTHLY') THEN
     SELECT t.selected INTO mover FROM license_private.transfers t
       WHERE t.tenant=p_tenant AND t.module=p_module AND t.completed_at IS NOT NULL
       AND t.target IN ('B','C_MONTHLY') AND t.selected IS NOT NULL
       ORDER BY t.completed_at DESC LIMIT 1;
   END IF;
   auto_mover:=coalesce(mover=p_device_hash,false);
 END IF;
 IF op='status' AND p_device_hash IS NULL THEN
   IF job.id IS NOT NULL THEN
     SELECT count(*) FILTER (WHERE r.device_hash IS NULL),
       coalesce(jsonb_agg(jsonb_build_object(
         'label',upper(left(encode(sha256(convert_to('gd-label-v1|'||d.tenant||'|'||d.module||'|'||d.device_hash,'UTF8')),'hex'),8)),
         'mover',coalesce(d.device_hash=mover,false),'registeredAt',d.registered_at,'ready',r.device_hash IS NOT NULL)
         ORDER BY d.registered_at,d.device_hash),'[]'::jsonb)
       INTO remaining,devices
       FROM license_private.devices d LEFT JOIN license_private.transfer_ready r
         ON r.transfer_id=job.id AND r.device_hash=d.device_hash
       WHERE d.tenant=p_tenant AND d.module=p_module AND NOT d.revoked;
   END IF;
   RETURN jsonb_build_object('pending',job.id IS NOT NULL,'id',job.id,'target',job.target,
     'requestedCapacity',job.capacity,'tier',plan.tier,'capacity',plan.capacity,
     'active',plan.active,'expiry',plan.expiry) || CASE WHEN job.id IS NULL THEN '{}'::jsonb
     ELSE jsonb_build_object('automatic',job.automatic,'remaining',remaining,'claimed',job.selected IS NOT NULL,'waived',job.wait_waived,'progress',job.progress,'devices',devices) END;
 END IF;
 IF job.id IS NULL THEN RETURN jsonb_build_object('pending',false); END IF;
 IF op NOT IN ('begin','status') AND job.id::text IS DISTINCT FROM p_input->>'id' THEN RETURN jsonb_build_object('error','stale'); END IF;
 IF op='assign' THEN
   IF p_device_hash IS NOT NULL OR NOT job.automatic OR job.selected IS NOT NULL
      OR plan.tier<>job.source OR p_input->'confirmed' IS DISTINCT FROM 'true'::jsonb
      THEN RETURN '{"error":"denied"}'; END IF;
   SELECT CASE WHEN count(*)=1 THEN min(d.device_hash) END INTO mover
     FROM license_private.devices d WHERE d.tenant=p_tenant AND d.module=p_module AND NOT d.revoked
       AND upper(left(encode(sha256(convert_to('gd-label-v1|'||d.tenant||'|'||d.module||'|'||d.device_hash,'UTF8')),'hex'),8))=p_input->>'label';
   IF mover IS NULL THEN RETURN '{"error":"unknown_device"}'; END IF;
   UPDATE license_private.transfers SET designated=mover WHERE id=job.id;
   RETURN '{"assigned":true}';
 END IF;
 IF job.automatic AND op IN ('ready','select') AND NOT auto_mover THEN RETURN '{"error":"not_mover"}'; END IF;
 IF op='waive' THEN
   IF p_device_hash IS NOT NULL OR p_input->'confirmed' IS DISTINCT FROM 'true'::jsonb
      OR job.selected IS NOT NULL OR plan.tier<>job.source THEN
     RETURN jsonb_build_object('error','denied');
   END IF;
   UPDATE license_private.transfers SET wait_waived=true,automatic=automatic_request WHERE id=job.id;
   RETURN jsonb_build_object('pending',true,'waived',true,'id',job.id);
 END IF;
 IF op='cancel' AND p_device_hash IS NULL THEN
   IF job.selected IS NOT NULL THEN RETURN jsonb_build_object('error','claimed'); END IF;
   DELETE FROM license_private.transfers WHERE id=job.id;
   RETURN jsonb_build_object('pending',false);
 END IF;
 IF plan.tier<>job.source THEN RETURN jsonb_build_object('error','changed'); END IF;
 IF op='ready' AND p_device_hash IS NOT NULL THEN
   INSERT INTO license_private.transfer_ready VALUES(job.id,p_device_hash) ON CONFLICT DO NOTHING;
 END IF;
 SELECT count(*) INTO remaining FROM license_private.devices d WHERE d.tenant=p_tenant AND d.module=p_module AND NOT d.revoked
   AND NOT EXISTS(SELECT 1 FROM license_private.transfer_ready r WHERE r.transfer_id=job.id AND r.device_hash=d.device_hash);
 -- The owner waives waiting for OTHER devices only. Never fabricate a ready record.
 IF job.wait_waived AND p_device_hash IS NOT NULL THEN
   IF EXISTS(SELECT 1 FROM license_private.transfer_ready WHERE transfer_id=job.id AND device_hash=p_device_hash) THEN
     remaining:=0;
   ELSIF op='select' THEN
     RETURN jsonb_build_object('error','not_ready');
   END IF;
 END IF;
 IF op='select' AND p_device_hash IS NOT NULL AND remaining=0 AND job.selected IS NULL THEN
   UPDATE license_private.transfers SET selected=p_device_hash WHERE id=job.id RETURNING * INTO job;
 END IF;
 IF op='attention' THEN
   IF NOT auto_mover OR p_device_hash IS NULL THEN RETURN '{"error":"denied"}'; END IF;
   UPDATE license_private.transfers SET progress=coalesce(progress,'{}'::jsonb) ||
     jsonb_build_object('attention',true,'at',clock_timestamp()) WHERE id=job.id;
   RETURN '{"recorded":true}';
 END IF;
 IF op='progress' THEN
   IF p_device_hash IS NULL OR job.selected IS DISTINCT FROM p_device_hash OR remaining<>0
      OR coalesce(p_input->>'total','') !~ '^[0-9]{1,9}$'
      OR coalesce(p_input->>'saved','') !~ '^[0-9]{1,9}$'
      OR coalesce(p_input->>'matched','') !~ '^[0-9]{1,9}$' THEN RETURN '{"error":"denied"}'; END IF;
   IF (p_input->>'saved')::int+(p_input->>'matched')::int > (p_input->>'total')::int THEN RETURN '{"error":"invalid"}'; END IF;
   UPDATE license_private.transfers SET progress=jsonb_build_object(
     'saved',(p_input->>'saved')::int,'matched',(p_input->>'matched')::int,
     'total',(p_input->>'total')::int,'at',clock_timestamp()) WHERE id=job.id;
   RETURN '{"recorded":true}';
 END IF;
 IF op IN ('part','read','finish') THEN
   IF p_device_hash IS NULL OR job.selected IS DISTINCT FROM p_device_hash OR remaining<>0 THEN RETURN jsonb_build_object('error','wait'); END IF;
   IF op='part' AND job.source='D' THEN
     IF part IS NULL OR part NOT BETWEEN 0 AND 511 OR coalesce(length(p_input->>'payload'),0) NOT BETWEEN 1 AND 240000 THEN RETURN jsonb_build_object('error','size'); END IF;
     INSERT INTO license_private.transfer_chunks VALUES(job.id,part,p_input->>'payload') ON CONFLICT DO NOTHING;
   END IF;
   IF op IN ('read','part') THEN
     RETURN jsonb_build_object('payload',(SELECT payload FROM license_private.transfer_chunks WHERE transfer_id=job.id AND seq=part));
   END IF;
   IF p_input->>'verified' IS DISTINCT FROM 'true' THEN RETURN jsonb_build_object('error','unverified'); END IF;
   IF job.source='D' AND NOT EXISTS(
     SELECT 1 FROM license_private.transfer_chunks WHERE transfer_id=job.id HAVING min(seq)=0 AND max(seq)=count(*)-1 AND count(*)=(p_input->>'parts')::int)
   THEN RETURN jsonb_build_object('error','incomplete'); END IF;
   UPDATE license_private.transfers SET completed_at=now(),retain_until=CASE WHEN source='D' THEN now()+interval '2 months' END
     WHERE id=job.id RETURNING * INTO job;
   WITH ranked AS (SELECT device_hash,row_number() OVER(ORDER BY (device_hash=p_device_hash) DESC,registered_at,device_hash) AS n
     FROM license_private.devices WHERE tenant=p_tenant AND module=p_module AND NOT revoked)
   UPDATE license_private.devices d SET revoked=true FROM ranked r WHERE d.tenant=p_tenant AND d.module=p_module AND d.device_hash=r.device_hash
     AND (job.capacity>0 AND r.n>job.capacity);
   UPDATE license_private.plans SET tier=job.target,capacity=job.capacity WHERE tenant=p_tenant AND module=p_module;
   RETURN jsonb_build_object('pending',false,'completed',true,'retainUntil',job.retain_until);
 END IF;
 RETURN jsonb_build_object('pending',true,'id',job.id,'source',job.source,'target',job.target,'remaining',remaining,
   'automatic',job.automatic,'autoMover',coalesce(auto_mover,false),'waived',job.wait_waived,'selected',job.selected=p_device_hash,'claimed',job.selected IS NOT NULL,
   'ready',exists(SELECT 1 FROM license_private.transfer_ready WHERE transfer_id=job.id AND device_hash=p_device_hash));
END $$;
REVOKE ALL ON FUNCTION public.gd_transfer(text,text,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.gd_transfer(text,text,text,jsonb) TO service_role;
SELECT cron.schedule('gd-expire-transfer-copies','17 * * * *',
  $cleanup$DELETE FROM license_private.transfers WHERE completed_at IS NOT NULL AND coalesce(retain_until,completed_at+interval '2 months')<=now()$cleanup$);
COMMIT;
