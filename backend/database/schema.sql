-- Mass Register V2.0 - Phase 1 PostgreSQL Schema
-- Requires PostgreSQL 15+ (including Neon PostgreSQL).
-- Preserves compatibility with Firestore users/{uid}/entries fields:
--   year, month, date, type, remark, amount, celebrated, createdAt

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

DO $$
BEGIN
  IF pg_catalog.current_setting('server_version_num')::INTEGER < 150000 THEN
    RAISE EXCEPTION 'Mass Register requires PostgreSQL 15 or newer';
  END IF;
END;
$$;

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;

-- Refuse conflicting copies or incompatible public definitions of the helper.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE p.proname = 'set_updated_at'
      AND p.pronargs = 0
      AND p.prokind = 'f'
      AND n.nspname <> 'public'
  ) THEN
    RAISE EXCEPTION 'set_updated_at() exists outside public; review its location before applying the base schema';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_language l ON l.oid = p.prolang
    WHERE p.oid = pg_catalog.to_regprocedure('public.set_updated_at()')
      AND (
        p.prorettype <> 'pg_catalog.trigger'::pg_catalog.regtype OR
        p.prokind <> 'f' OR
        l.lanname <> 'plpgsql' OR
        p.prosecdef OR
        p.proconfig IS NOT NULL OR
        p.prosrc IS DISTINCT FROM E'\nBEGIN\n  NEW.updated_at = NOW();\n  RETURN NEW;\nEND;\n'
      )
  ) THEN
    RAISE EXCEPTION 'public.set_updated_at() has an incompatible definition; review it before applying the base schema';
  END IF;
END;
$$;

-- Automatic updated_at timestamp maintenance
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- 1. Users table
CREATE TABLE IF NOT EXISTS public.users (
  id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  name VARCHAR(150) NOT NULL,
  email VARCHAR(255) NOT NULL UNIQUE,
  password_hash TEXT NOT NULL,
  role VARCHAR(20) NOT NULL DEFAULT 'user' CHECK (role IN ('admin', 'user')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now()
);

DROP TRIGGER IF EXISTS trg_users_updated_at ON public.users;
CREATE TRIGGER trg_users_updated_at
  BEFORE UPDATE ON public.users
  FOR EACH ROW
  EXECUTE FUNCTION public.set_updated_at();

-- 2. Mass Register entries table
CREATE TABLE IF NOT EXISTS public.entries (
  id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  year INTEGER NOT NULL CHECK (year BETWEEN 1900 AND 2100),
  month INTEGER NOT NULL CHECK (month BETWEEN 1 AND 12),
  date DATE NOT NULL,
  type VARCHAR(100),
  offered_by TEXT,
  remark TEXT,
  amount NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (amount >= 0),
  celebrated BOOLEAN NOT NULL DEFAULT FALSE,
  celebrated_on DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now()
);

DROP TRIGGER IF EXISTS trg_entries_updated_at ON public.entries;
CREATE TRIGGER trg_entries_updated_at
  BEFORE UPDATE ON public.entries
  FOR EACH ROW
  EXECUTE FUNCTION public.set_updated_at();

CREATE INDEX IF NOT EXISTS public.idx_entries_user_id ON public.entries (user_id);
CREATE INDEX IF NOT EXISTS public.idx_entries_date ON public.entries (date);
CREATE INDEX IF NOT EXISTS public.idx_entries_year_month ON public.entries (year, month);
CREATE INDEX IF NOT EXISTS public.idx_entries_user_year_month ON public.entries (user_id, year, month);

-- 3. Audit logs table
CREATE TABLE IF NOT EXISTS public.audit_logs (
  id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  user_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  action VARCHAR(100) NOT NULL,
  details JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now()
);

CREATE INDEX IF NOT EXISTS public.idx_audit_logs_user_id ON public.audit_logs (user_id);
CREATE INDEX IF NOT EXISTS public.idx_audit_logs_created_at ON public.audit_logs (created_at DESC);

COMMIT;
