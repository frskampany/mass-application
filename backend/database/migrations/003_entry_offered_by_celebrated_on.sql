-- Mass Register V2.0 - Migration 003
-- Adds offered_by and celebrated_on columns to entries for full UI parity.
-- Safe and idempotent to run repeatedly on PostgreSQL 15+ / Neon.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

ALTER TABLE public.entries
  ADD COLUMN IF NOT EXISTS offered_by TEXT;

ALTER TABLE public.entries
  ADD COLUMN IF NOT EXISTS celebrated_on DATE;

COMMIT;
