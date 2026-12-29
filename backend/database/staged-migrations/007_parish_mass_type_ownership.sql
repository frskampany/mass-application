-- Mass Register V2.0 - staged parish-owned mass types.
-- Apply only after staged migrations 005 and 006 have been explicitly reviewed
-- and finalized. This migration preserves all global mass_types rows with a
-- NULL parish_id; it never guesses their ownership or changes entry.type.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

CREATE TEMP TABLE phase2a13_expected_user_tenant_check (
  role VARCHAR(20),
  parish_id UUID,
  CONSTRAINT users_tenant_membership_check CHECK (
    (role = 'platform_operator' AND parish_id IS NULL) OR
    (role IN ('admin', 'user') AND parish_id IS NOT NULL)
  )
) ON COMMIT DROP;

DO $$
BEGIN
  IF pg_catalog.to_regclass('public.staged_migration_completions') IS NULL
     OR (SELECT COUNT(*) FROM information_schema.columns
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
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'migration_key')]::smallint[]
     )
     OR NOT EXISTS (SELECT 1 FROM public.staged_migration_completions
                    WHERE migration_key = '006_finalize_user_parish_mapping') THEN
    RAISE EXCEPTION 'Migration 007 requires completed migration 006';
  END IF;

  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint actual
       JOIN pg_catalog.pg_constraint expected
         ON expected.conrelid = pg_catalog.to_regclass('pg_temp.phase2a13_expected_user_tenant_check')
        AND expected.conname = 'users_tenant_membership_check'
        AND expected.contype = 'c' AND expected.convalidated
       WHERE actual.conrelid = 'public.users'::pg_catalog.regclass
         AND actual.conname = 'users_tenant_membership_check'
         AND actual.contype = 'c' AND actual.convalidated
         AND pg_catalog.pg_get_expr(actual.conbin, actual.conrelid)
             IS NOT DISTINCT FROM pg_catalog.pg_get_expr(expected.conbin, expected.conrelid)
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.entries'::pg_catalog.regclass
         AND a.attname = 'parish_id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = 'pg_catalog.uuid'::pg_catalog.regtype AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entries'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'user_id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::smallint[]
         AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'parish_id')
         ]::smallint[]
         AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.users'::pg_catalog.regclass
         AND c.contype = 'u' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::smallint[]
     ) THEN
    RAISE EXCEPTION 'Migration 007 requires the exact current tenant definitions from migration 006';
  END IF;
END;
$$;

ALTER TABLE public.mass_types
  ADD COLUMN IF NOT EXISTS parish_id UUID REFERENCES public.parishes(id) ON DELETE RESTRICT;

-- Old global uniqueness prevented identical names in separate parishes.
-- Legacy rows remain present and unassigned; new writes require a parish.
DROP INDEX IF EXISTS public.idx_mass_types_lower_name;
CREATE INDEX IF NOT EXISTS public.idx_mass_types_parish_id ON public.mass_types (parish_id);
CREATE UNIQUE INDEX IF NOT EXISTS public.idx_mass_types_parish_lower_name
  ON public.mass_types (parish_id, LOWER(name))
  WHERE parish_id IS NOT NULL;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
                 WHERE conname = 'mass_types_id_parish_id_key'
                   AND conrelid = 'public.mass_types'::pg_catalog.regclass) THEN
    ALTER TABLE public.mass_types ADD CONSTRAINT mass_types_id_parish_id_key
      UNIQUE (id, parish_id);
  END IF;
END;
$$;

CREATE TABLE IF NOT EXISTS public.mass_type_name_history (
  mass_type_id UUID NOT NULL,
  parish_id UUID NOT NULL,
  name VARCHAR(100) NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (mass_type_id, parish_id, name),
  FOREIGN KEY (mass_type_id, parish_id)
    REFERENCES public.mass_types(id, parish_id) ON DELETE CASCADE
);

INSERT INTO public.mass_type_name_history (mass_type_id, parish_id, name)
SELECT id, parish_id, name FROM public.mass_types WHERE parish_id IS NOT NULL
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.retain_mass_type_name_history()
RETURNS TRIGGER AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.mass_type_name_history (mass_type_id, parish_id, name)
    VALUES (NEW.id, NEW.parish_id, NEW.name)
    ON CONFLICT DO NOTHING;
  ELSIF OLD.name IS DISTINCT FROM NEW.name THEN
    INSERT INTO public.mass_type_name_history (mass_type_id, parish_id, name)
    VALUES (OLD.id, OLD.parish_id, OLD.name), (NEW.id, NEW.parish_id, NEW.name)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_mass_types_name_history_insert ON public.mass_types;
CREATE TRIGGER trg_mass_types_name_history_insert
  AFTER INSERT ON public.mass_types
  FOR EACH ROW EXECUTE FUNCTION public.retain_mass_type_name_history();
DROP TRIGGER IF EXISTS trg_mass_types_name_history_update ON public.mass_types;
CREATE TRIGGER trg_mass_types_name_history_update
  AFTER UPDATE OF name ON public.mass_types
  FOR EACH ROW EXECUTE FUNCTION public.retain_mass_type_name_history();

ALTER TABLE public.entries
  ADD COLUMN IF NOT EXISTS mass_type_id UUID;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
                 WHERE conname = 'entries_id_parish_id_key'
                   AND conrelid = 'public.entries'::pg_catalog.regclass) THEN
    ALTER TABLE public.entries ADD CONSTRAINT entries_id_parish_id_key
      UNIQUE (id, parish_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
                 WHERE conname = 'entries_mass_type_parish_fkey'
                   AND conrelid = 'public.entries'::pg_catalog.regclass) THEN
    ALTER TABLE public.entries ADD CONSTRAINT entries_mass_type_parish_fkey
      FOREIGN KEY (mass_type_id, parish_id)
      REFERENCES public.mass_types (id, parish_id)
      ON DELETE RESTRICT;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.reject_unowned_mass_type_writes()
RETURNS TRIGGER AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.parish_id IS NULL THEN
      RAISE EXCEPTION 'Unassigned legacy mass types are read-only';
    END IF;
    RETURN OLD;
  END IF;
  IF NEW.parish_id IS NULL OR
     (TG_OP = 'UPDATE' AND OLD.parish_id IS NULL) OR
     (TG_OP = 'UPDATE' AND OLD.parish_id IS DISTINCT FROM NEW.parish_id) THEN
    RAISE EXCEPTION 'Mass type ownership is immutable and legacy rows are read-only';
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_mass_types_require_parish ON public.mass_types;
CREATE TRIGGER trg_mass_types_require_parish
  BEFORE INSERT OR UPDATE OR DELETE ON public.mass_types
  FOR EACH ROW EXECUTE FUNCTION public.reject_unowned_mass_type_writes();

-- Reconciliation is explicit and may fan one legacy global type out to
-- independently owned parish catalogue rows. No application endpoint writes
-- these records; a platform operator reviews each mapping before insertion.
CREATE TABLE IF NOT EXISTS public.tenant_mass_type_reconciliation (
  legacy_mass_type_id UUID NOT NULL REFERENCES public.mass_types(id) ON DELETE RESTRICT,
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  canonical_mass_type_id UUID NOT NULL,
  approved_by_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  approved_at TIMESTAMPTZ NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (legacy_mass_type_id, parish_id),
  FOREIGN KEY (canonical_mass_type_id, parish_id)
    REFERENCES public.mass_types(id, parish_id) ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS public.tenant_entry_mass_type_mapping (
  entry_id UUID PRIMARY KEY,
  parish_id UUID NOT NULL,
  mass_type_id UUID NOT NULL,
  approved_by_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  approved_at TIMESTAMPTZ NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  FOREIGN KEY (entry_id, parish_id)
    REFERENCES public.entries(id, parish_id) ON DELETE CASCADE,
  FOREIGN KEY (mass_type_id, parish_id)
    REFERENCES public.mass_types(id, parish_id) ON DELETE RESTRICT
);

CREATE OR REPLACE FUNCTION public.validate_tenant_mapping_approval()
RETURNS TRIGGER AS $$
DECLARE
  reviewer_role VARCHAR(20);
  legacy_parish UUID;
BEGIN
  SELECT role INTO reviewer_role FROM public.users WHERE id = NEW.approved_by_user_id;
  IF reviewer_role IS DISTINCT FROM 'platform_operator' THEN
    RAISE EXCEPTION 'Tenant mapping approval requires a platform operator';
  END IF;

  IF TG_TABLE_NAME = 'tenant_mass_type_reconciliation' THEN
    SELECT parish_id INTO legacy_parish
      FROM public.mass_types WHERE id = NEW.legacy_mass_type_id;
    IF legacy_parish IS NOT NULL THEN
      RAISE EXCEPTION 'Only an unassigned legacy mass type can be reconciled';
    END IF;
    IF NEW.approved_at > NOW() THEN
      RAISE EXCEPTION 'Approval timestamp cannot be in the future';
    END IF;
  ELSIF NEW.approved_at > NOW() THEN
    RAISE EXCEPTION 'Approval timestamp cannot be in the future';
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_tenant_mass_type_reconciliation_approval
  ON public.tenant_mass_type_reconciliation;
CREATE TRIGGER trg_tenant_mass_type_reconciliation_approval
  BEFORE INSERT OR UPDATE ON public.tenant_mass_type_reconciliation
  FOR EACH ROW EXECUTE FUNCTION public.validate_tenant_mapping_approval();

DROP TRIGGER IF EXISTS trg_tenant_entry_mass_type_mapping_approval
  ON public.tenant_entry_mass_type_mapping;
CREATE TRIGGER trg_tenant_entry_mass_type_mapping_approval
  BEFORE INSERT OR UPDATE ON public.tenant_entry_mass_type_mapping
  FOR EACH ROW EXECUTE FUNCTION public.validate_tenant_mapping_approval();

INSERT INTO public.staged_migration_completions (migration_key, completed_at)
VALUES ('007_parish_mass_type_ownership', pg_catalog.now())
ON CONFLICT (migration_key) DO UPDATE
SET completed_at = EXCLUDED.completed_at;

COMMIT;
