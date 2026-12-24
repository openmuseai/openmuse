-- Install as a database administrator. Grant the dedicated gateway role only
-- USAGE on this schema and EXECUTE on this function, never table access.
BEGIN;
CREATE SCHEMA IF NOT EXISTS mobile_social;
REVOKE ALL ON SCHEMA mobile_social FROM PUBLIC;
CREATE OR REPLACE FUNCTION mobile_social.link_identity(
    channel text, social_session uuid, phone_session uuid
) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, pg_temp AS $fn$
DECLARE
  src uuid;
  dst uuid;
  identity_id uuid;
BEGIN
  IF channel IS NULL OR channel NOT IN ('douyin','wechat') THEN RETURN false; END IF;
  SELECT user_id INTO src FROM auth.sessions
    WHERE id = social_session AND created_at > now() - interval '10 minutes'
      AND (not_after IS NULL OR not_after > now());
  SELECT user_id INTO dst FROM auth.sessions
    WHERE id = phone_session AND created_at > now() - interval '1 minute'
      AND (not_after IS NULL OR not_after > now());
  IF src IS NULL OR dst IS NULL OR src = dst THEN RETURN false; END IF;
  IF NOT EXISTS (SELECT FROM auth.mfa_amr_claims WHERE session_id=social_session AND authentication_method='oauth')
     OR NOT EXISTS (SELECT FROM auth.mfa_amr_claims WHERE session_id=phone_session AND authentication_method='otp')
     THEN RETURN false;
  END IF;
  PERFORM 1 FROM auth.users WHERE id IN (src,dst) ORDER BY id FOR UPDATE;
  IF NOT EXISTS (SELECT FROM auth.users WHERE id=dst AND phone_confirmed_at IS NOT NULL
      AND phone ~ '^861[3-9][0-9]{9}$' AND deleted_at IS NULL AND NOT is_anonymous
      AND (banned_until IS NULL OR banned_until <= now()))
    OR NOT EXISTS (SELECT FROM auth.identities WHERE user_id=dst AND provider='phone')
    OR NOT EXISTS (SELECT FROM auth.users WHERE id=src AND phone IS NULL
      AND nullif(email,'') IS NULL AND deleted_at IS NULL AND NOT is_anonymous
      AND (banned_until IS NULL OR banned_until <= now()))
    OR EXISTS (SELECT FROM auth.identities WHERE user_id=dst AND provider=channel)
    OR (SELECT count(*) FROM auth.identities WHERE user_id=src) <> 1
    THEN RETURN false;
  END IF;
  SELECT id INTO identity_id FROM auth.identities WHERE user_id=src AND provider=channel FOR UPDATE;
  IF identity_id IS NULL THEN RETURN false; END IF;
  -- Existing workspaces and their ACLs are never transferred. Only the two
  -- operator-approved historical QA identities may leave a provisioned user.
  IF EXISTS (SELECT FROM public.af_user WHERE uuid=src)
     AND NOT EXISTS (SELECT FROM mobile_social.legacy_qa WHERE identity=identity_id AND owner_id=src AND target_id=dst)
    THEN RETURN false;
  END IF;
  UPDATE auth.identities SET user_id=dst, updated_at=now()
    WHERE id=identity_id AND user_id=src;
  IF NOT FOUND THEN RETURN false; END IF;
  UPDATE auth.users u SET raw_app_meta_data=jsonb_set(
     coalesce(u.raw_app_meta_data,'{}'::jsonb),'{providers}',
     coalesce((SELECT jsonb_agg(DISTINCT provider) FROM auth.identities WHERE user_id=u.id),'[]'::jsonb)),
     updated_at=now() WHERE u.id IN (src,dst);
  RETURN true;
END;
$fn$;
REVOKE ALL ON FUNCTION mobile_social.link_identity(text,uuid,uuid) FROM PUBLIC;
CREATE TABLE IF NOT EXISTS mobile_social.legacy_qa(identity uuid PRIMARY KEY, owner_id uuid NOT NULL, target_id uuid NOT NULL);
COMMIT;
