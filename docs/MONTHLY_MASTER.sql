BEGIN;
DO $migration$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='tenants' AND column_name='pos_tier') THEN
    ALTER TABLE public.tenants DROP CONSTRAINT IF EXISTS tenants_pos_tier_check;
    ALTER TABLE public.tenants ADD CONSTRAINT tenants_pos_tier_check CHECK(pos_tier IN ('A','B','C','C_MONTHLY','D'));
  END IF;
END;
$migration$;
ALTER TABLE license_private.plans DROP CONSTRAINT IF EXISTS plans_tier_check;
ALTER TABLE license_private.plans ADD CONSTRAINT plans_tier_check CHECK(tier IN ('A','B','C_MONTHLY','D'));
CREATE TABLE IF NOT EXISTS license_private.backup_principals (
  uid uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant text NOT NULL, module text NOT NULL, UNIQUE(tenant,module),
  FOREIGN KEY(tenant,module) REFERENCES license_private.plans(tenant,module)
);
CREATE OR REPLACE FUNCTION public.gd_backup_path_ok(object_name text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
  SELECT EXISTS(SELECT 1 FROM license_private.backup_principals b
    JOIN license_private.plans p USING(tenant,module)
    WHERE b.uid=(SELECT auth.uid()) AND p.active AND p.tier='C_MONTHLY'
    AND (p.expiry IS NULL OR p.expiry>now())
    AND split_part(object_name,'/',1)=b.uid::text
    AND object_name ~ '^[0-9a-f-]+/[0-9]{13}-[0-9a-f-]{36}[.]gdb$')
$$;
CREATE OR REPLACE FUNCTION public.gd_backup_authorized(p_tenant text,p_module text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
  SELECT EXISTS(SELECT 1 FROM license_private.backup_principals b JOIN license_private.plans p USING(tenant,module)
    WHERE b.uid=(SELECT auth.uid()) AND b.tenant=p_tenant AND b.module=p_module AND p.active AND p.tier='C_MONTHLY' AND (p.expiry IS NULL OR p.expiry>now()))
$$;
REVOKE ALL ON FUNCTION public.gd_backup_authorized(text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.gd_backup_authorized(text,text) TO authenticated;
REVOKE ALL ON FUNCTION public.gd_backup_path_ok(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gd_backup_path_ok(text) TO anon,authenticated;
INSERT INTO storage.buckets(id,name,public) VALUES('gd-master-backups','gd-master-backups',false)
ON CONFLICT(id) DO UPDATE SET public=false;
DROP POLICY IF EXISTS gd_backup_read ON storage.objects;
DROP POLICY IF EXISTS gd_backup_write ON storage.objects;
DROP POLICY IF EXISTS gd_backup_read_guard ON storage.objects;
DROP POLICY IF EXISTS gd_backup_write_guard ON storage.objects;
DROP POLICY IF EXISTS gd_backup_update_guard ON storage.objects;
DROP POLICY IF EXISTS gd_backup_delete_guard ON storage.objects;
CREATE POLICY gd_backup_read ON storage.objects FOR SELECT TO authenticated
USING(bucket_id='gd-master-backups' AND public.gd_backup_path_ok(name));
CREATE POLICY gd_backup_write ON storage.objects FOR INSERT TO authenticated
WITH CHECK(bucket_id='gd-master-backups' AND public.gd_backup_path_ok(name));
CREATE POLICY gd_backup_read_guard ON storage.objects AS RESTRICTIVE FOR SELECT TO public
USING(bucket_id<>'gd-master-backups' OR public.gd_backup_path_ok(name));
CREATE POLICY gd_backup_write_guard ON storage.objects AS RESTRICTIVE FOR INSERT TO public
WITH CHECK(bucket_id<>'gd-master-backups' OR public.gd_backup_path_ok(name));
CREATE POLICY gd_backup_update_guard ON storage.objects AS RESTRICTIVE FOR UPDATE TO public
USING(bucket_id<>'gd-master-backups') WITH CHECK(bucket_id<>'gd-master-backups');
CREATE POLICY gd_backup_delete_guard ON storage.objects AS RESTRICTIVE FOR DELETE TO public
USING(bucket_id<>'gd-master-backups');
COMMIT;
