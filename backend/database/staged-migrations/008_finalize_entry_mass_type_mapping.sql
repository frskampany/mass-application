-- Mass Register V2.0 - apply only after every approved mapping has been
-- reviewed and loaded. This updates only mass_type_id; historical type text is
-- never trimmed, recased, renamed, or overwritten. Unmapped history remains
-- intentionally unlinked and continues to display its original type value.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

DO $$
BEGIN
  IF pg_catalog.current_setting('server_version_num')::INTEGER < 150000 THEN
    RAISE EXCEPTION 'Migration 008 requires PostgreSQL 15 or newer for exact index catalog verification';
  END IF;
END;
$$;

-- Pause entry.service writers before taking table locks. The shared lock is
-- acquired by every entry mutation at transaction start; this exclusive lock
-- drains those transactions and blocks new ones through COMMIT.
SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_locks
    WHERE locktype = 'advisory' AND pid = pg_catalog.pg_backend_pid()
      AND classid = 741205::pg_catalog.oid AND objid = 92008::pg_catalog.oid
      AND objsubid = 2 AND mode = 'ExclusiveLock' AND granted
  ) THEN
    RAISE EXCEPTION 'Migration 008 could not establish its database write-pause lock';
  END IF;
END;
$$;

-- Keep the lock order aligned with application writes: Mass Type, then entry.
-- EXCLUSIVE blocks both DML and SELECT FOR SHARE on Mass Types; the entry lock
-- blocks direct DML. This is the database-enforced write pause. Older binaries
-- that do not participate in the advisory gate must still be stopped.
LOCK TABLE public.mass_types IN EXCLUSIVE MODE;
LOCK TABLE public.entries IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.tenant_entry_mass_type_mapping,
  public.tenant_mass_type_reconciliation, public.users
  IN SHARE ROW EXCLUSIVE MODE;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_locks
    WHERE locktype = 'relation' AND pid = pg_catalog.pg_backend_pid()
      AND relation = 'public.mass_types'::pg_catalog.regclass
      AND mode = 'ExclusiveLock' AND granted
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_locks
    WHERE locktype = 'relation' AND pid = pg_catalog.pg_backend_pid()
      AND relation = 'public.entries'::pg_catalog.regclass
      AND mode = 'ShareRowExclusiveLock' AND granted
  ) THEN
    RAISE EXCEPTION 'Migration 008 could not establish its verified table write pause';
  END IF;
END;
$$;

CREATE TEMP TABLE phase2a13_expected_mass_type_index (
  parish_id UUID,
  name VARCHAR(100)
) ON COMMIT DROP;
CREATE UNIQUE INDEX phase2a13_expected_mass_type_index_uq
  ON pg_temp.phase2a13_expected_mass_type_index (parish_id, (pg_catalog.lower(name)))
  WHERE parish_id IS NOT NULL;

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
           WHERE a.attrelid = c.conrelid AND a.attname = 'migration_key'
             AND a.attnum > 0 AND NOT a.attisdropped)]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM public.staged_migration_completions
       WHERE migration_key = '007_parish_mass_type_ownership'
     ) THEN
    RAISE EXCEPTION 'Migration 008 requires the exact marker schema and completed migration 007';
  END IF;

  -- Verify complete mapping-table shape before reading any mapping record.
  IF (SELECT COUNT(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'tenant_entry_mass_type_mapping') <> 6
     OR EXISTS (
       SELECT 1
       FROM (VALUES
         ('entry_id', 'uuid', 'NO'),
         ('parish_id', 'uuid', 'NO'),
         ('mass_type_id', 'uuid', 'NO'),
         ('approved_by_user_id', 'uuid', 'NO'),
         ('approved_at', 'timestamp with time zone', 'NO'),
         ('created_at', 'timestamp with time zone', 'NO')
       ) AS expected(column_name, data_type, is_nullable)
       LEFT JOIN information_schema.columns c
         ON c.table_schema = 'public' AND c.table_name = 'tenant_entry_mass_type_mapping'
        AND c.column_name = expected.column_name
       WHERE c.column_name IS NULL OR c.data_type IS DISTINCT FROM expected.data_type
          OR c.is_nullable IS DISTINCT FROM expected.is_nullable
     ) OR (SELECT COUNT(*) FROM information_schema.columns
           WHERE table_schema = 'public' AND table_name = 'tenant_mass_type_reconciliation') <> 6
     OR EXISTS (
       SELECT 1
       FROM (VALUES
         ('legacy_mass_type_id', 'uuid', 'NO'),
         ('parish_id', 'uuid', 'NO'),
         ('canonical_mass_type_id', 'uuid', 'NO'),
         ('approved_by_user_id', 'uuid', 'NO'),
         ('approved_at', 'timestamp with time zone', 'NO'),
         ('created_at', 'timestamp with time zone', 'NO')
       ) AS expected(column_name, data_type, is_nullable)
       LEFT JOIN information_schema.columns c
         ON c.table_schema = 'public' AND c.table_name = 'tenant_mass_type_reconciliation'
        AND c.column_name = expected.column_name
       WHERE c.column_name IS NULL OR c.data_type IS DISTINCT FROM expected.data_type
          OR c.is_nullable IS DISTINCT FROM expected.is_nullable
     ) THEN
    RAISE EXCEPTION 'Migration 008 found an incomplete or incompatible mapping table definition';
  END IF;

  -- Validate PKs and every required FK by ordered source/target columns and
  -- actions. Names alone are not evidence of the expected relationships.
  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_entry_mass_type_mapping'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'entry_id')]::smallint[]
     ) OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
           WHERE conrelid = 'public.tenant_entry_mass_type_mapping'::pg_catalog.regclass
             AND contype = 'f') <> 3
     OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_entry_mass_type_mapping'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.confmatchtype = 's' AND c.confdeltype = 'c' AND c.confupdtype = 'a'
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'entry_id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::smallint[] AND c.confrelid = 'public.entries'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'parish_id')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_entry_mass_type_mapping'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.confmatchtype = 's' AND c.confdeltype = 'r' AND c.confupdtype = 'a'
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'mass_type_id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::smallint[] AND c.confrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'parish_id')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_entry_mass_type_mapping'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.confmatchtype = 's' AND c.confdeltype = 'r' AND c.confupdtype = 'a'
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'approved_by_user_id')]::smallint[]
         AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.confrelid AND a.attname = 'id')]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_mass_type_reconciliation'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'legacy_mass_type_id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::smallint[]
     ) OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
           WHERE conrelid = 'public.tenant_mass_type_reconciliation'::pg_catalog.regclass
             AND contype = 'f') <> 4 THEN
    RAISE EXCEPTION 'Migration 008 found missing or incompatible mapping keys or foreign keys';
  END IF;

  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_mass_type_reconciliation'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.confmatchtype = 's' AND c.confdeltype = 'r' AND c.confupdtype = 'a'
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'legacy_mass_type_id')]::smallint[]
         AND c.confrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.confrelid AND a.attname = 'id')]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_mass_type_reconciliation'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.confmatchtype = 's' AND c.confdeltype = 'r' AND c.confupdtype = 'a'
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')]::smallint[]
         AND c.confrelid = 'public.parishes'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.confrelid AND a.attname = 'id')]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_mass_type_reconciliation'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.confmatchtype = 's' AND c.confdeltype = 'r' AND c.confupdtype = 'a'
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'canonical_mass_type_id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::smallint[]
         AND c.confrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'parish_id')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_mass_type_reconciliation'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.confmatchtype = 's' AND c.confdeltype = 'r' AND c.confupdtype = 'a'
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'approved_by_user_id')]::smallint[]
         AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.confrelid AND a.attname = 'id')]::smallint[]
     ) THEN
    RAISE EXCEPTION 'Migration 008 found missing or incompatible reconciliation foreign keys';
  END IF;

  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.entries'::pg_catalog.regclass
         AND a.attname = 'mass_type_id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = 'pg_catalog.uuid'::pg_catalog.regtype AND NOT a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.mass_types'::pg_catalog.regclass
         AND a.attname = 'parish_id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = 'pg_catalog.uuid'::pg_catalog.regtype AND NOT a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.contype = 'u' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')]::smallint[]
         AND c.confrelid = 'public.parishes'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.confrelid AND a.attname = 'id')]::smallint[]
         AND c.confdeltype = 'r' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entries'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'mass_type_id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::smallint[] AND c.confrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'parish_id')
         ]::smallint[] AND c.confdeltype = 'r' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1
       FROM pg_catalog.pg_index actual
       JOIN pg_catalog.pg_class actual_index ON actual_index.oid = actual.indexrelid
       JOIN pg_catalog.pg_am actual_am ON actual_am.oid = actual_index.relam
       JOIN pg_catalog.pg_index reference
         ON reference.indexrelid = pg_catalog.to_regclass('pg_temp.phase2a13_expected_mass_type_index_uq')
       JOIN pg_catalog.pg_class reference_index ON reference_index.oid = reference.indexrelid
       JOIN pg_catalog.pg_am reference_am ON reference_am.oid = reference_index.relam
       WHERE actual.indrelid = 'public.mass_types'::pg_catalog.regclass
         AND actual_index.relname = 'idx_mass_types_parish_lower_name'
         AND actual.indisunique AND actual.indisvalid AND actual.indisready
         AND NOT actual.indisexclusion AND NOT actual.indnullsnotdistinct
         AND actual.indnkeyatts = 2 AND actual.indnatts = 2
         AND actual_am.amname = 'btree' AND actual_am.amname = reference_am.amname
         AND actual.indnullsnotdistinct = reference.indnullsnotdistinct
         AND actual.indkey[0] = (SELECT a.attnum FROM pg_catalog.pg_attribute a
                                 WHERE a.attrelid = actual.indrelid AND a.attname = 'parish_id')
         AND actual.indkey[1] = 0
         AND reference.indkey[0] = 1 AND reference.indkey[1] = 0
         AND actual.indclass[0] = reference.indclass[0]
         AND actual.indclass[1] = reference.indclass[1]
         AND actual.indcollation[0] = reference.indcollation[0]
         AND actual.indcollation[1] = reference.indcollation[1]
         AND actual.indoption[0] = reference.indoption[0]
         AND actual.indoption[1] = reference.indoption[1]
         AND pg_catalog.pg_get_expr(actual.indexprs, actual.indrelid)
             IS NOT DISTINCT FROM pg_catalog.pg_get_expr(reference.indexprs, reference.indrelid)
         AND pg_catalog.pg_get_expr(actual.indpred, actual.indrelid)
             IS NOT DISTINCT FROM pg_catalog.pg_get_expr(reference.indpred, reference.indrelid)
     ) THEN
    RAISE EXCEPTION 'Migration 008 requires the exact parish-scoped Mass Type schema from migration 007';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.tenant_entry_mass_type_mapping m
    LEFT JOIN public.entries e ON e.id = m.entry_id
    LEFT JOIN public.mass_types mt ON mt.id = m.mass_type_id
    LEFT JOIN public.users reviewer ON reviewer.id = m.approved_by_user_id
    WHERE e.id IS NULL
       OR e.parish_id IS DISTINCT FROM m.parish_id
       OR (e.mass_type_id IS NOT NULL AND e.mass_type_id IS DISTINCT FROM m.mass_type_id)
       OR mt.id IS NULL OR mt.parish_id IS DISTINCT FROM m.parish_id
       OR reviewer.id IS NULL
       OR reviewer.role IS DISTINCT FROM 'platform_operator'
       OR reviewer.parish_id IS NOT NULL
       OR m.approved_at IS NULL OR NOT pg_catalog.isfinite(m.approved_at)
       OR m.approved_at > pg_catalog.now()
  ) THEN
    RAISE EXCEPTION 'Entry Mass Type mappings require valid entries, parish-owned types, and existing platform-operator approval';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.tenant_mass_type_reconciliation m
    LEFT JOIN public.mass_types legacy ON legacy.id = m.legacy_mass_type_id
    LEFT JOIN public.mass_types canonical ON canonical.id = m.canonical_mass_type_id
    LEFT JOIN public.parishes p ON p.id = m.parish_id
    LEFT JOIN public.users reviewer ON reviewer.id = m.approved_by_user_id
    WHERE legacy.id IS NULL OR legacy.parish_id IS NOT NULL
       OR canonical.id IS NULL OR canonical.parish_id IS DISTINCT FROM m.parish_id
       OR p.id IS NULL OR reviewer.id IS NULL
       OR reviewer.role IS DISTINCT FROM 'platform_operator'
       OR reviewer.parish_id IS NOT NULL
       OR m.approved_at IS NULL OR NOT pg_catalog.isfinite(m.approved_at)
       OR m.approved_at > pg_catalog.now()
  ) THEN
    RAISE EXCEPTION 'Mass Type reconciliation requires an unassigned legacy source and existing platform-operator approval';
  END IF;
END;
$$;

UPDATE public.entries e
SET mass_type_id = m.mass_type_id
FROM public.tenant_entry_mass_type_mapping m
WHERE e.id = m.entry_id
  AND e.parish_id = m.parish_id
  AND e.mass_type_id IS NULL;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.tenant_entry_mass_type_mapping m
    JOIN public.entries e ON e.id = m.entry_id AND e.parish_id = m.parish_id
    WHERE e.mass_type_id IS DISTINCT FROM m.mass_type_id
  ) THEN
    RAISE EXCEPTION 'Migration 008 could not apply every approved entry Mass Type mapping';
  END IF;
END;
$$;

INSERT INTO public.staged_migration_completions (migration_key, completed_at)
VALUES ('008_finalize_entry_mass_type_mapping', NOW())
ON CONFLICT (migration_key) DO UPDATE
SET completed_at = EXCLUDED.completed_at;

COMMIT;
