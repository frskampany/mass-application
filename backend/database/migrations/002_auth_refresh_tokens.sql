-- Mass Register V2.0 - Phase 2 Authentication Migration
-- Adds revocable refresh_tokens table for session management.
-- Safe to run repeatedly; preserves all existing tables and data.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

CREATE TABLE IF NOT EXISTS public.refresh_tokens (
  id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  token_hash VARCHAR(64) NOT NULL UNIQUE,
  expires_at TIMESTAMPTZ NOT NULL,
  revoked_at TIMESTAMPTZ,
  replaced_by_hash VARCHAR(64),
  user_agent VARCHAR(255),
  created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now()
);

CREATE INDEX IF NOT EXISTS public.idx_refresh_tokens_user_id ON public.refresh_tokens (user_id);
CREATE INDEX IF NOT EXISTS public.idx_refresh_tokens_expires_at ON public.refresh_tokens (expires_at);

COMMIT;
