-- Mass Register V2.0 - separate, additive default-catalogue backfill.
--
-- Apply only after 009 and after reviewing existing parish-owned Mass Types.
-- It adds missing defaults for existing parishes, never assigns global legacy
-- rows, never overwrites custom rows, and aborts if a custom row collides with
-- an approved default name so an administrator can resolve the conflict first.
-- This is staged and is not executed by automatic migration runners.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

DO $$
BEGIN
  IF pg_catalog.current_setting('server_version_num')::INTEGER < 150000 THEN
    RAISE EXCEPTION 'Migration 010 requires PostgreSQL 15 or newer for exact index catalog verification';
  END IF;
END;
$$;

-- createParish inserts into public.parishes first and then mass_types, so acquire the
-- same table order. SHARE ROW EXCLUSIVE conflicts with application INSERT,
-- UPDATE and DELETE table locks while allowing ordinary reads. Hold both locks
-- through collision checks, insertion and final verification.
LOCK TABLE public.parishes, public.mass_types IN SHARE ROW EXCLUSIVE MODE;

-- Build same-server reference expressions so CHECK verification compares parsed
-- PostgreSQL expressions without lossy case/parenthesis normalization.
CREATE TEMP TABLE phase2a4_expected_entry_checks (
  idempotency_key VARCHAR(200) CONSTRAINT entry_creation_idempotency_idempotency_key_check CHECK (idempotency_key ~ '^[A-Za-z0-9._:-]{1,200}$'),
  request_hash CHAR(64) CONSTRAINT entry_creation_idempotency_request_hash_check CHECK (request_hash ~ '^[a-f0-9]{64}$'),
  response_body JSONB CONSTRAINT entry_creation_idempotency_response_body_check CHECK (response_body IS NULL OR jsonb_typeof(response_body) = 'object'),
  completed_at TIMESTAMPTZ,
  CONSTRAINT entry_creation_idempotency_check CHECK ((response_body IS NULL) = (completed_at IS NULL))
) ON COMMIT DROP;

CREATE TEMP TABLE phase2a4_expected_parish_checks (
  operation VARCHAR(64) CONSTRAINT parish_creation_idempotency_operation_check CHECK (operation = 'parish.create'),
  idempotency_key VARCHAR(200) CONSTRAINT parish_creation_idempotency_idempotency_key_check CHECK (idempotency_key ~ '^[A-Za-z0-9._:-]{1,200}$'),
  request_hash CHAR(64) CONSTRAINT parish_creation_idempotency_request_hash_check CHECK (request_hash ~ '^[a-f0-9]{64}$'),
  response_body JSONB CONSTRAINT parish_creation_idempotency_response_body_check CHECK (response_body IS NULL OR jsonb_typeof(response_body) = 'object'),
  completed_at TIMESTAMPTZ,
  CONSTRAINT parish_creation_idempotency_check CHECK ((response_body IS NULL) = (completed_at IS NULL))
) ON COMMIT DROP;

-- Match migration 006's tenant-membership rule independently of the 009 marker.
CREATE TEMP TABLE phase2a9_expected_user_tenant_check (
  role VARCHAR(20),
  parish_id UUID,
  CONSTRAINT users_tenant_membership_check CHECK (
    (role = 'platform_operator' AND parish_id IS NULL) OR
    (role IN ('admin', 'user') AND parish_id IS NOT NULL)
  )
) ON COMMIT DROP;
CREATE TEMP TABLE phase2a4_expected_mass_type_index (
  parish_id UUID,
  name VARCHAR(100)
) ON COMMIT DROP;
CREATE UNIQUE INDEX phase2a4_expected_mass_type_index_uq
  ON pg_temp.phase2a4_expected_mass_type_index (parish_id, (lower(name)))
  WHERE parish_id IS NOT NULL;

DO $$
BEGIN
  IF pg_catalog.to_regclass('public.staged_migration_completions') IS NULL OR
     NOT EXISTS (
       SELECT 1 FROM public.staged_migration_completions
       WHERE migration_key = '009_mass_type_defaults_entry_idempotency'
     ) THEN
    RAISE EXCEPTION 'Migration 010 requires the exact migration 009 completion marker';
  END IF;

  -- Revalidate tenant integrity independently; the 009 marker records a past
  -- successful migration and cannot prove these objects have not since drifted.
  IF NOT EXISTS (
       SELECT 1
       FROM pg_catalog.pg_constraint actual
       JOIN pg_catalog.pg_constraint expected
         ON expected.conrelid = pg_catalog.to_regclass('pg_temp.phase2a9_expected_user_tenant_check')
        AND expected.conname = 'users_tenant_membership_check'
        AND expected.contype = 'c' AND expected.convalidated
       WHERE actual.conrelid = 'public.users'::pg_catalog.regclass
         AND actual.conname = 'users_tenant_membership_check'
         AND actual.contype = 'c' AND actual.convalidated
         AND pg_catalog.pg_get_expr(actual.conbin, actual.conrelid)
             IS NOT DISTINCT FROM pg_catalog.pg_get_expr(expected.conbin, expected.conrelid)
     ) OR NOT EXISTS (
       SELECT 1
       FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.entries'::pg_catalog.regclass
         AND a.attname = 'parish_id'
         AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = 'pg_catalog.uuid'::pg_catalog.regtype
         AND a.attnotnull
     ) THEN
    RAISE EXCEPTION 'Migration 010 found missing or incompatible tenant-integrity schema';
  END IF;
  IF NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'mass_types'
         AND column_name = 'is_default' AND data_type = 'boolean'
         AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_indexes
       WHERE schemaname = 'public'
         AND indexname = 'idx_mass_types_parish_lower_name'
     ) OR pg_catalog.to_regclass('public.entry_creation_idempotency') IS NULL
       OR pg_catalog.to_regclass('public.parish_creation_idempotency') IS NULL
     OR pg_catalog.to_regclass('public.idx_entry_creation_idempotency_created_at') IS NULL
       OR pg_catalog.to_regclass('public.idx_parish_creation_idempotency_created_at') IS NULL
     OR EXISTS (
       SELECT 1
       FROM (VALUES
         ('entry_creation_idempotency', 'user_id'),
         ('entry_creation_idempotency', 'parish_id'),
         ('entry_creation_idempotency', 'idempotency_key'),
         ('entry_creation_idempotency', 'request_hash'),
         ('entry_creation_idempotency', 'response_body'),
         ('entry_creation_idempotency', 'created_at'),
         ('entry_creation_idempotency', 'completed_at'),
         ('parish_creation_idempotency', 'operator_user_id'),
         ('parish_creation_idempotency', 'operation'),
         ('parish_creation_idempotency', 'idempotency_key'),
         ('parish_creation_idempotency', 'request_hash'),
         ('parish_creation_idempotency', 'response_body'),
         ('parish_creation_idempotency', 'created_at'),
         ('parish_creation_idempotency', 'completed_at')
       ) AS required(table_name, column_name)
       LEFT JOIN information_schema.columns c
         ON c.table_schema = 'public'
        AND c.table_name = required.table_name
        AND c.column_name = required.column_name
       WHERE c.column_name IS NULL
     )
     OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint
       WHERE conrelid = pg_catalog.to_regclass('public.entry_creation_idempotency')
         AND conname = 'entry_creation_idempotency_pkey' AND contype = 'p'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint
       WHERE conrelid = pg_catalog.to_regclass('public.parish_creation_idempotency')
         AND conname = 'parish_creation_idempotency_pkey' AND contype = 'p'
     ) THEN
    RAISE EXCEPTION 'Migration 010 requires migration 009 and parish-scoped Mass Type uniqueness';
  END IF;

  -- Independently verify exact catalog definitions rather than trusting the
  -- 009 marker or object names, which may outlive later manual schema changes.
  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
       JOIN pg_catalog.pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE a.attrelid = 'public.mass_types'::pg_catalog.regclass AND a.attname = 'is_default'
         AND a.attnotnull AND t.typname = 'bool'
         AND pg_catalog.pg_get_expr(d.adbin, d.adrelid) = 'false'
     ) THEN
    RAISE EXCEPTION 'Migration 010 requires the exact is_default definition';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_index actual
    JOIN pg_catalog.pg_class actual_index ON actual_index.oid = actual.indexrelid
    JOIN pg_catalog.pg_am actual_am ON actual_am.oid = actual_index.relam
    JOIN pg_catalog.pg_index reference
      ON reference.indexrelid = pg_catalog.to_regclass('pg_temp.phase2a4_expected_mass_type_index_uq')
    JOIN pg_catalog.pg_class reference_index ON reference_index.oid = reference.indexrelid
    JOIN pg_catalog.pg_am reference_am ON reference_am.oid = reference_index.relam
    WHERE actual.indrelid = 'public.mass_types'::pg_catalog.regclass
      AND actual_index.relname = 'idx_mass_types_parish_lower_name'
      AND actual.indisunique AND actual.indisvalid AND actual.indisready
      AND NOT actual.indisexclusion AND NOT actual.indnullsnotdistinct
      AND actual.indnkeyatts = 2 AND actual.indnatts = 2
      AND actual_am.amname = 'btree' AND actual_am.amname = reference_am.amname
      AND actual.indnullsnotdistinct = reference.indnullsnotdistinct
      AND actual.indkey[0] = (SELECT attnum FROM pg_catalog.pg_attribute
                              WHERE attrelid = actual.indrelid AND attname = 'parish_id')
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
    RAISE EXCEPTION 'Migration parish Mass Type index verification failed: exact definition mismatch';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM (VALUES
      ('entry_creation_idempotency', 'user_id', 'uuid', NULL::integer, 'NO'),
      ('entry_creation_idempotency', 'parish_id', 'uuid', NULL::integer, 'NO'),
      ('entry_creation_idempotency', 'idempotency_key', 'character varying', 200, 'NO'),
      ('entry_creation_idempotency', 'request_hash', 'character', 64, 'NO'),
      ('entry_creation_idempotency', 'response_body', 'jsonb', NULL::integer, 'YES'),
      ('entry_creation_idempotency', 'created_at', 'timestamp with time zone', NULL::integer, 'NO'),
      ('entry_creation_idempotency', 'completed_at', 'timestamp with time zone', NULL::integer, 'YES'),
      ('parish_creation_idempotency', 'operator_user_id', 'uuid', NULL::integer, 'NO'),
      ('parish_creation_idempotency', 'operation', 'character varying', 64, 'NO'),
      ('parish_creation_idempotency', 'idempotency_key', 'character varying', 200, 'NO'),
      ('parish_creation_idempotency', 'request_hash', 'character', 64, 'NO'),
      ('parish_creation_idempotency', 'response_body', 'jsonb', NULL::integer, 'YES'),
      ('parish_creation_idempotency', 'created_at', 'timestamp with time zone', NULL::integer, 'NO'),
      ('parish_creation_idempotency', 'completed_at', 'timestamp with time zone', NULL::integer, 'YES')
    ) AS expected(table_name, column_name, expected_type, expected_length, expected_nullable)
    LEFT JOIN information_schema.columns c
      ON c.table_schema = 'public'
     AND c.table_name = expected.table_name
     AND c.column_name = expected.column_name
    WHERE c.column_name IS NULL OR c.data_type IS DISTINCT FROM expected.expected_type
       OR c.is_nullable IS DISTINCT FROM expected.expected_nullable
       OR c.character_maximum_length IS DISTINCT FROM expected.expected_length
  ) OR (SELECT COUNT(*) FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'entry_creation_idempotency') <> 7
    OR (SELECT COUNT(*) FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'parish_creation_idempotency') <> 7
    OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entry_creation_idempotency'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'user_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'idempotency_key')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.parish_creation_idempotency'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'operator_user_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'operation'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'idempotency_key')
         ]::smallint[]
     ) THEN
    RAISE EXCEPTION 'Migration 010 requires the exact idempotency table columns and primary keys from 009';
  END IF;

  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attrdef d
       JOIN pg_catalog.pg_attribute a ON a.attrelid = d.adrelid AND a.attnum = d.adnum
       WHERE d.adrelid = 'public.entry_creation_idempotency'::pg_catalog.regclass
         AND a.attname = 'created_at' AND pg_catalog.pg_get_expr(d.adbin, d.adrelid) = 'now()'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attrdef d
       JOIN pg_catalog.pg_attribute a ON a.attrelid = d.adrelid AND a.attnum = d.adnum
       WHERE d.adrelid = 'public.parish_creation_idempotency'::pg_catalog.regclass
         AND a.attname = 'created_at' AND pg_catalog.pg_get_expr(d.adbin, d.adrelid) = 'now()'
     ) OR EXISTS (
       SELECT 1 FROM pg_catalog.pg_attrdef d
       JOIN pg_catalog.pg_attribute a ON a.attrelid = d.adrelid AND a.attnum = d.adnum
       WHERE d.adrelid IN ('public.entry_creation_idempotency'::pg_catalog.regclass, 'public.parish_creation_idempotency'::pg_catalog.regclass)
         AND a.attname <> 'created_at'
     ) THEN
    RAISE EXCEPTION 'Migration 010 requires the exact idempotency column defaults from 009';
  END IF;

  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entry_creation_idempotency'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'user_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[] AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'parish_id')
         ]::smallint[] AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entry_creation_idempotency'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[] AND c.confrelid = 'public.parishes'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id')
         ]::smallint[] AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.parish_creation_idempotency'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'operator_user_id')
         ]::smallint[] AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id')
         ]::smallint[] AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
           WHERE conrelid = 'public.entry_creation_idempotency'::pg_catalog.regclass AND contype = 'f') <> 2
       OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
           WHERE conrelid = 'public.parish_creation_idempotency'::pg_catalog.regclass AND contype = 'f') <> 1 THEN
    RAISE EXCEPTION 'Migration 010 requires the exact idempotency foreign keys and actions from 009';
  END IF;

  -- Compare parser-deparsed expressions from actual and reference constraints.
  IF EXISTS (
    SELECT 1
    FROM (VALUES
      ('public.entry_creation_idempotency', 'entry_creation_idempotency_idempotency_key_check', 'pg_temp.phase2a4_expected_entry_checks'),
      ('public.entry_creation_idempotency', 'entry_creation_idempotency_request_hash_check', 'pg_temp.phase2a4_expected_entry_checks'),
      ('public.entry_creation_idempotency', 'entry_creation_idempotency_response_body_check', 'pg_temp.phase2a4_expected_entry_checks'),
      ('public.entry_creation_idempotency', 'entry_creation_idempotency_check', 'pg_temp.phase2a4_expected_entry_checks'),
      ('public.parish_creation_idempotency', 'parish_creation_idempotency_operation_check', 'pg_temp.phase2a4_expected_parish_checks'),
      ('public.parish_creation_idempotency', 'parish_creation_idempotency_idempotency_key_check', 'pg_temp.phase2a4_expected_parish_checks'),
      ('public.parish_creation_idempotency', 'parish_creation_idempotency_request_hash_check', 'pg_temp.phase2a4_expected_parish_checks'),
      ('public.parish_creation_idempotency', 'parish_creation_idempotency_response_body_check', 'pg_temp.phase2a4_expected_parish_checks'),
      ('public.parish_creation_idempotency', 'parish_creation_idempotency_check', 'pg_temp.phase2a4_expected_parish_checks')
    ) AS expected(table_name, constraint_name, expected_table)
    LEFT JOIN pg_catalog.pg_constraint actual
      ON actual.conrelid = pg_catalog.to_regclass(expected.table_name)
     AND actual.conname = expected.constraint_name
     AND actual.contype = 'c' AND actual.convalidated
    LEFT JOIN pg_catalog.pg_constraint reference
      ON reference.conrelid = pg_catalog.to_regclass(expected.expected_table)
     AND reference.conname = expected.constraint_name
     AND reference.contype = 'c' AND reference.convalidated
    WHERE actual.oid IS NULL OR reference.oid IS NULL
       OR pg_catalog.pg_get_expr(actual.conbin, actual.conrelid)
          IS DISTINCT FROM pg_catalog.pg_get_expr(reference.conbin, reference.conrelid)
  ) OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.entry_creation_idempotency'::pg_catalog.regclass AND contype = 'c') <> 4
    OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.parish_creation_idempotency'::pg_catalog.regclass AND contype = 'c') <> 5 THEN
    RAISE EXCEPTION 'Migration 010 requires the exact idempotency CHECK definitions from 009';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM (VALUES
      ('idx_entry_creation_idempotency_created_at', 'entry_creation_idempotency'),
      ('idx_parish_creation_idempotency_created_at', 'parish_creation_idempotency')
    ) AS expected(index_name, table_name)
    LEFT JOIN pg_catalog.pg_class idx ON idx.oid = pg_catalog.to_regclass('public.' || expected.index_name)
    LEFT JOIN pg_catalog.pg_index i ON i.indexrelid = idx.oid
    LEFT JOIN pg_catalog.pg_class tbl ON tbl.oid = pg_catalog.to_regclass('public.' || expected.table_name)
    LEFT JOIN pg_catalog.pg_am am ON am.oid = idx.relam
    WHERE i.indexrelid IS NULL OR i.indrelid IS DISTINCT FROM tbl.oid
       OR i.indisunique OR NOT i.indisvalid OR NOT i.indisready
       OR i.indnkeyatts <> 1 OR i.indnatts <> 1
       OR i.indkey[0] IS DISTINCT FROM (
         SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = tbl.oid AND attname = 'created_at'
       ) OR i.indexprs IS NOT NULL OR i.indpred IS NOT NULL OR am.amname <> 'btree'
  ) THEN
    RAISE EXCEPTION 'Migration 010 requires the exact supporting indexes from 009';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.parishes p
    CROSS JOIN (VALUES
      ('ഒരു കുർബാന'),
      ('ഉയിർവരുടെ പാട്ടുകുർബാന'),
      ('മരിച്ചവരുടെ പാട്ടുകുർബാന'),
      ('റാസ'),
      ('ഉഭയ കുർബാന'),
      ('തനതു കുർബാന'),
      ('വികാരി കുർബാന'),
      ('Bination')
    ) AS defaults(name)
    JOIN public.mass_types mt
      ON mt.parish_id = p.id
     AND LOWER(mt.name) = LOWER(defaults.name)
    WHERE mt.is_default IS DISTINCT FROM TRUE
       OR mt.name IS DISTINCT FROM defaults.name
  ) THEN
    RAISE EXCEPTION 'Migration 010 found custom Mass Types that collide with approved defaults; review them before backfill';
  END IF;
END;
$$;

INSERT INTO public.mass_types (parish_id, name, is_default)
SELECT p.id, defaults.name, TRUE
FROM public.parishes p
CROSS JOIN (VALUES
  ('ഒരു കുർബാന'),
  ('ഉയിർവരുടെ പാട്ടുകുർബാന'),
  ('മരിച്ചവരുടെ പാട്ടുകുർബാന'),
  ('റാസ'),
  ('ഉഭയ കുർബാന'),
  ('തനതു കുർബാന'),
  ('വികാരി കുർബാന'),
  ('Bination')
) AS defaults(name)
ON CONFLICT (parish_id, (LOWER(name))) WHERE parish_id IS NOT NULL DO NOTHING;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.parishes p
    CROSS JOIN (VALUES
      ('ഒരു കുർബാന'),
      ('ഉയിർവരുടെ പാട്ടുകുർബാന'),
      ('മരിച്ചവരുടെ പാട്ടുകുർബാന'),
      ('റാസ'),
      ('ഉഭയ കുർബാന'),
      ('തനതു കുർബാന'),
      ('വികാരി കുർബാന'),
      ('Bination')
    ) AS defaults(name)
    LEFT JOIN public.mass_types mt
      ON mt.parish_id = p.id
     AND LOWER(mt.name) = LOWER(defaults.name)
    WHERE mt.id IS NULL
       OR mt.is_default IS DISTINCT FROM TRUE
       OR mt.name IS DISTINCT FROM defaults.name
  ) OR EXISTS (
    SELECT 1
    FROM public.mass_types mt
    WHERE mt.parish_id IS NOT NULL
      AND mt.is_default = TRUE
      AND NOT EXISTS (
        SELECT 1 FROM (VALUES
          ('ഒരു കുർബാന'),
          ('ഉയിർവരുടെ പാട്ടുകുർബാന'),
          ('മരിച്ചവരുടെ പാട്ടുകുർബാന'),
          ('റാസ'),
          ('ഉഭയ കുർബാന'),
          ('തനതു കുർബാന'),
          ('വികാരി കുർബാന'),
          ('Bination')
        ) AS defaults(name)
        WHERE LOWER(defaults.name) = LOWER(mt.name)
      )
  ) OR EXISTS (
    SELECT p.id
    FROM public.parishes p
    LEFT JOIN public.mass_types mt
      ON mt.parish_id = p.id AND mt.is_default = TRUE
    GROUP BY p.id
    HAVING COUNT(mt.id) <> 8
  ) THEN
    RAISE EXCEPTION 'Migration 010 verification failed: every parish must have exactly the eight approved default Mass Types';
  END IF;
END;
$$;

INSERT INTO public.staged_migration_completions (migration_key, completed_at)
VALUES ('010_backfill_existing_parish_default_mass_types', pg_catalog.now())
ON CONFLICT (migration_key) DO UPDATE
SET completed_at = EXCLUDED.completed_at;

COMMIT;
