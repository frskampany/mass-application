-- Mass Register staged migration 012: password reset token storage.
-- Requires migration 011 to be safely rehearsed and completed first.
BEGIN;
SET LOCAL search_path TO pg_catalog, public;
-- Temporarily assume the protected owner role for the preflight and all protected
-- objects. The membership is revoked before this transaction ends.
GRANT mass_register_reconciliation_owner TO CURRENT_USER WITH INHERIT FALSE, SET TRUE;
GRANT SELECT, INSERT ON TABLE public.staged_migration_completions TO mass_register_reconciliation_owner;
SET LOCAL ROLE mass_register_reconciliation_owner;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.staged_migration_completions WHERE migration_key = '011_historical_entry_mass_type_reconciliation') THEN
    RAISE EXCEPTION 'Migration 012 requires successful completion of migration 011';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'mass_register_reconciliation_owner' AND NOT rolcanlogin)
     OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'mass_register_api' AND NOT rolcanlogin) THEN
    RAISE EXCEPTION 'Migration 012 requires protected owner and API roles';
  END IF;
END $$;

CREATE TABLE public.password_reset_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  token_hash CHAR(64) NOT NULL UNIQUE,
  expires_at TIMESTAMPTZ NOT NULL,
  used_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT password_reset_tokens_hash_format CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  CONSTRAINT password_reset_tokens_expiry CHECK (expires_at > created_at)
);
CREATE INDEX password_reset_tokens_user_created_idx ON public.password_reset_tokens(user_id, created_at DESC);
ALTER TABLE public.password_reset_tokens OWNER TO mass_register_reconciliation_owner;
CREATE FUNCTION public.protected_create_password_reset_token(p_email VARCHAR, p_token_hash CHAR(64))
RETURNS TABLE(user_email VARCHAR, user_name VARCHAR)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE v_user_id UUID; v_email VARCHAR; v_name VARCHAR;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  SELECT u.id, u.email, u.name INTO v_user_id, v_email, v_name FROM public.users u
    WHERE pg_catalog.lower(u.email) = pg_catalog.lower(p_email) LIMIT 1;
  IF v_user_id IS NULL THEN RETURN; END IF;
  DELETE FROM public.password_reset_tokens WHERE user_id = v_user_id AND used_at IS NULL;
  INSERT INTO public.password_reset_tokens(user_id, token_hash, expires_at)
    VALUES (v_user_id, p_token_hash, pg_catalog.now() + INTERVAL '15 minutes');
  RETURN QUERY SELECT v_email, v_name;
END $$;
CREATE FUNCTION public.protected_consume_password_reset_token(p_token_hash CHAR(64), p_password_hash VARCHAR)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE v_user_id UUID;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  SELECT t.user_id INTO v_user_id FROM public.password_reset_tokens t
    WHERE t.token_hash = p_token_hash AND t.used_at IS NULL AND t.expires_at > pg_catalog.now() FOR UPDATE;
  IF v_user_id IS NULL THEN RETURN FALSE; END IF;
  UPDATE public.password_reset_tokens SET used_at = pg_catalog.now() WHERE token_hash = p_token_hash AND used_at IS NULL;
  UPDATE public.users SET password_hash = p_password_hash, updated_at = pg_catalog.now() WHERE id = v_user_id;
  UPDATE public.refresh_tokens SET revoked_at = pg_catalog.now() WHERE user_id = v_user_id AND revoked_at IS NULL;
  RETURN TRUE;
END $$;
ALTER FUNCTION public.protected_create_password_reset_token(VARCHAR, CHAR) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_consume_password_reset_token(CHAR, VARCHAR) OWNER TO mass_register_reconciliation_owner;
REVOKE ALL ON TABLE public.password_reset_tokens FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
REVOKE ALL ON FUNCTION public.protected_create_password_reset_token(VARCHAR, CHAR) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.protected_consume_password_reset_token(CHAR, VARCHAR) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.protected_create_password_reset_token(VARCHAR, CHAR), public.protected_consume_password_reset_token(CHAR, VARCHAR) TO mass_register_api;
INSERT INTO public.staged_migration_completions(migration_key, completed_at) VALUES ('012_password_reset_tokens', pg_catalog.now());
RESET ROLE;
REVOKE SELECT, INSERT ON TABLE public.staged_migration_completions FROM mass_register_reconciliation_owner;
REVOKE mass_register_reconciliation_owner FROM CURRENT_USER;
COMMIT;
