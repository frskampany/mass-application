-- Mass Register V2.0 - staged tenant foundation (005)
--
-- This file is intentionally outside database/migrations/. The existing
-- automatic migration runner must never apply tenant work before an explicit
-- user_id-to-parish_id mapping and rollout plan have been reviewed.
--
-- This stage is additive only: existing users remain parish_id NULL. It does
-- not assign users, entries, or mass types to any parish. Do not move this file
-- into database/migrations/ or apply it as part of the general migration run.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

-- This staged migration requires the base-schema trigger helper in public.
-- Do not create or relocate a replacement here if an earlier run placed it elsewhere.
DO $$
BEGIN
  IF pg_catalog.to_regprocedure('public.set_updated_at()') IS NULL OR NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_language l ON l.oid = p.prolang
    WHERE p.oid = pg_catalog.to_regprocedure('public.set_updated_at()')
      AND p.prorettype = 'pg_catalog.trigger'::pg_catalog.regtype
      AND p.prokind = 'f'
      AND l.lanname = 'plpgsql'
      AND NOT p.prosecdef
      AND p.proconfig IS NULL
      AND p.prosrc = E'\nBEGIN\n  NEW.updated_at = NOW();\n  RETURN NEW;\nEND;\n'
  ) THEN
    RAISE EXCEPTION 'Migration 005 requires the canonical public.set_updated_at() trigger function; review the base schema installation';
  END IF;
END;
$$;

-- Transactional stage markers let later migrations distinguish a completed
-- prior stage from similarly named, partially created objects.
CREATE TABLE IF NOT EXISTS public.staged_migration_completions (
  migration_key VARCHAR(100) PRIMARY KEY,
  completed_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now()
);

DO $$
BEGIN
  IF (SELECT COUNT(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'staged_migration_completions') <> 2
     OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'staged_migration_completions'
         AND column_name = 'migration_key' AND data_type = 'character varying'
         AND character_maximum_length = 100 AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'staged_migration_completions'
         AND column_name = 'completed_at' AND data_type = 'timestamp with time zone'
         AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.staged_migration_completions'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(
           SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'migration_key'
             AND a.attnum > 0 AND NOT a.attisdropped
         )]::smallint[]
     ) OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
           WHERE conrelid = 'public.staged_migration_completions'::pg_catalog.regclass
             AND contype = 'p') <> 1 THEN
    RAISE EXCEPTION 'Migration 005 requires the exact public staged-migration marker schema';
  END IF;
END;
$$;

-- Coordinate a maintenance window before applying. Lock entries before users
-- to avoid inversion with entry inserts that hold the entries table lock and
-- then validate their user foreign key.
LOCK TABLE public.entries, public.users IN ACCESS EXCLUSIVE MODE;

CREATE TABLE IF NOT EXISTS public.parishes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name VARCHAR(150) NOT NULL,
  status VARCHAR(10) NOT NULL DEFAULT 'active'
    CHECK (status IN ('active', 'inactive')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

DROP TRIGGER IF EXISTS trg_parishes_updated_at ON public.parishes;
CREATE TRIGGER trg_parishes_updated_at
  BEFORE UPDATE ON public.parishes
  FOR EACH ROW
  EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.users
  ADD COLUMN IF NOT EXISTS parish_id UUID;

ALTER TABLE public.entries
  ADD COLUMN IF NOT EXISTS parish_id UUID;

CREATE INDEX IF NOT EXISTS public.idx_entries_parish_id
  ON public.entries (parish_id);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conname = 'users_parish_id_fkey'
      AND conrelid = 'public.users'::pg_catalog.regclass
  ) THEN
    ALTER TABLE public.users
      ADD CONSTRAINT users_parish_id_fkey
      FOREIGN KEY (parish_id) REFERENCES public.parishes(id) ON DELETE RESTRICT;
  END IF;
END;
$$;

ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_role_check;
ALTER TABLE public.users
  ADD CONSTRAINT users_role_check
  CHECK (role IN ('platform_operator', 'admin', 'user'));

ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_platform_operator_parish_check;
ALTER TABLE public.users
  ADD CONSTRAINT users_platform_operator_parish_check
  CHECK (role <> 'platform_operator' OR parish_id IS NULL);

CREATE TABLE IF NOT EXISTS public.invitations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  token_hash CHAR(64) NOT NULL UNIQUE,
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE CASCADE,
  intended_role VARCHAR(20) NOT NULL
    CHECK (intended_role IN ('admin', 'user')),
  created_by_user_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  expires_at TIMESTAMPTZ NOT NULL,
  used_at TIMESTAMPTZ,
  redeemed_user_id UUID REFERENCES public.users(id) ON DELETE RESTRICT,
  revoked_at TIMESTAMPTZ,
  revoked_by_user_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  CONSTRAINT invitations_expiry_after_creation
    CHECK (expires_at > created_at),
  CONSTRAINT invitations_use_state_consistent
    CHECK ((used_at IS NULL) = (redeemed_user_id IS NULL)),
  CONSTRAINT invitations_cannot_be_used_and_revoked
    CHECK (used_at IS NULL OR revoked_at IS NULL)
);

-- This table is populated only from a separately reviewed mapping artifact.
-- The finalization stage refuses to infer or default any missing assignment.
CREATE TABLE IF NOT EXISTS public.tenant_user_parish_mapping (
  user_id UUID PRIMARY KEY REFERENCES public.users(id) ON DELETE CASCADE,
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  mapped_by_user_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  approved_by_user_id UUID REFERENCES public.users(id) ON DELETE RESTRICT,
  approved_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Existing rows from an earlier draft have no approval provenance and must be
-- explicitly reviewed before 006 can finalize them.
ALTER TABLE public.tenant_user_parish_mapping
  ADD COLUMN IF NOT EXISTS approved_by_user_id UUID REFERENCES public.users(id) ON DELETE RESTRICT;
ALTER TABLE public.tenant_user_parish_mapping
  ADD COLUMN IF NOT EXISTS approved_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS public.idx_invitations_parish_created
  ON public.invitations (parish_id, created_at DESC);

CREATE INDEX IF NOT EXISTS public.idx_invitations_pending_expiry
  ON public.invitations (expires_at)
  WHERE used_at IS NULL AND revoked_at IS NULL;

-- Serialize first-admin invitation issuance and retain at most one outstanding
-- first-admin invitation per parish. An expired unused invite must be revoked
-- before a replacement is issued.
CREATE UNIQUE INDEX IF NOT EXISTS public.idx_invitations_one_pending_admin_per_parish
  ON public.invitations (parish_id)
  WHERE intended_role = 'admin' AND used_at IS NULL AND revoked_at IS NULL;

INSERT INTO public.staged_migration_completions (migration_key, completed_at)
VALUES ('005_parish_invitation_foundation', pg_catalog.now())
ON CONFLICT (migration_key) DO UPDATE
SET completed_at = EXCLUDED.completed_at;

COMMIT;
