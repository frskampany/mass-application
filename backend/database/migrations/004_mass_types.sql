-- Mass Register V2.0 - Migration 004
-- Adds mass types with case-insensitive name uniqueness.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

CREATE TABLE IF NOT EXISTS public.mass_types (
  id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  name VARCHAR(100) NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS public.idx_mass_types_lower_name
  ON public.mass_types (pg_catalog.lower(name));

COMMIT;
