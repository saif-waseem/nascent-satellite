BEGIN;
CREATE SCHEMA IF NOT EXISTS license_private;
REVOKE ALL ON SCHEMA license_private FROM PUBLIC,anon,authenticated;
CREATE TABLE IF NOT EXISTS license_private.plans (
  tenant text NOT NULL, module text NOT NULL CHECK (module IN ('pos','cars')),
  tier text NOT NULL CHECK (tier IN ('A','B','C_MONTHLY','D')),
  capacity integer NOT NULL CHECK (capacity=-1 OR capacity>0),
  active boolean NOT NULL, expiry timestamptz, code_hash text NOT NULL,
  PRIMARY KEY(tenant,module)
);
CREATE TABLE IF NOT EXISTS license_private.devices (
  tenant text NOT NULL, module text NOT NULL, device_hash text NOT NULL,
  registered_at timestamptz NOT NULL DEFAULT now(), revoked boolean NOT NULL DEFAULT false,
  PRIMARY KEY(tenant,module,device_hash),
  FOREIGN KEY(tenant,module) REFERENCES license_private.plans(tenant,module)
);
CREATE OR REPLACE FUNCTION public.gd_set_plan(
  p_tenant text,p_module text,p_tier text,p_capacity integer,p_active boolean,p_expiry timestamptz,p_code_hash text
) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
  INSERT INTO license_private.plans VALUES(p_tenant,p_module,p_tier,p_capacity,p_active,p_expiry,p_code_hash)
  ON CONFLICT(tenant,module) DO UPDATE SET tier=EXCLUDED.tier,capacity=EXCLUDED.capacity,
    active=EXCLUDED.active,expiry=EXCLUDED.expiry,code_hash=EXCLUDED.code_hash;
$$;
CREATE OR REPLACE FUNCTION public.gd_device_seat(p_tenant text,p_module text,p_device_hash text,p_code_hash text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE plan license_private.plans%ROWTYPE; enrolled license_private.devices%ROWTYPE;
BEGIN
  -- Serializes changes of capacity and all enrollments for this subscription.
  SELECT * INTO plan FROM license_private.plans WHERE tenant=p_tenant AND module=p_module FOR UPDATE;
  IF NOT FOUND OR NOT plan.active OR plan.expiry<=now() THEN RETURN jsonb_build_object('allowed',false,'reason','inactive'); END IF;
  SELECT * INTO enrolled FROM license_private.devices WHERE tenant=p_tenant AND module=p_module AND device_hash=p_device_hash;
  IF FOUND THEN
    IF enrolled.revoked THEN RETURN jsonb_build_object('allowed',false,'reason','revoked'); END IF;
  ELSE
    IF p_code_hash IS NULL OR p_code_hash<>plan.code_hash THEN RETURN jsonb_build_object('allowed',false,'reason','activation'); END IF;
    IF plan.capacity<>-1 AND (SELECT count(*) FROM license_private.devices WHERE tenant=p_tenant AND module=p_module AND NOT revoked)>=plan.capacity
      THEN RETURN jsonb_build_object('allowed',false,'reason','capacity'); END IF;
    INSERT INTO license_private.devices(tenant,module,device_hash) VALUES(p_tenant,p_module,p_device_hash);
  END IF;
  RETURN jsonb_build_object('allowed',true,'tier',plan.tier,'expiry',plan.expiry,'capacity',plan.capacity);
END;
$$;
REVOKE ALL ON FUNCTION public.gd_set_plan(text,text,text,integer,boolean,timestamptz,text),public.gd_device_seat(text,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.gd_set_plan(text,text,text,integer,boolean,timestamptz,text),public.gd_device_seat(text,text,text,text) TO service_role;
CREATE TABLE IF NOT EXISTS license_private.authority (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
  owner_uid text,
  pepper text NOT NULL DEFAULT (gen_random_uuid()::text || gen_random_uuid()::text)
);
INSERT INTO license_private.authority(singleton) VALUES(true) ON CONFLICT DO NOTHING;
REVOKE ALL ON ALL TABLES IN SCHEMA license_private FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.gd_activation_digest(p_tenant text,p_module text,p_code text)
RETURNS text LANGUAGE sql SECURITY DEFINER STABLE SET search_path='' AS $$
  SELECT encode(sha256(convert_to(jsonb_build_array(pepper,p_tenant,p_module,p_code)::text,'UTF8')),'hex')
  FROM license_private.authority WHERE singleton;
$$;
ALTER TABLE license_private.authority ADD COLUMN IF NOT EXISTS desktop_uid text;
CREATE OR REPLACE FUNCTION public.gd_is_license_owner(p_uid text)
RETURNS boolean LANGUAGE sql SECURITY DEFINER STABLE SET search_path='' AS $$
  SELECT EXISTS(SELECT 1 FROM license_private.authority
    WHERE singleton AND length(p_uid)>0 AND (owner_uid=p_uid OR desktop_uid=p_uid));
$$;
REVOKE ALL ON FUNCTION public.gd_activation_digest(text,text,text),public.gd_is_license_owner(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.gd_activation_digest(text,text,text),public.gd_is_license_owner(text) TO service_role;
COMMIT;
