-- Mass Register V2.0 - staged API readiness additions.
--
-- Apply only after staged migrations 005-008 have been reviewed and applied
-- explicitly. This file remains outside database/migrations/ and is not picked
-- up by automatic migration runners. Do not execute as part of this change.
--
-- Idempotency records are retained for at least 90 days. No automatic cleanup
-- is configured. Any future purge must be explicitly approved and must happen
-- only after the maximum supported client retry/offline period has elapsed.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

DO $$
BEGIN
  IF pg_catalog.current_setting('server_version_num')::INTEGER < 150000 THEN
    RAISE EXCEPTION 'Migration 009 requires PostgreSQL 15 or newer for exact index catalog verification';
  END IF;
END;
$$;

DO $$
BEGIN
  IF pg_catalog.to_regclass('public.parishes') IS NULL OR
     pg_catalog.to_regclass('public.mass_types') IS NULL OR
     pg_catalog.to_regclass('public.entries') IS NULL OR
     NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint
       WHERE conname = 'users_id_parish_id_key'
         AND conrelid = 'public.users'::pg_catalog.regclass
     ) OR
     NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint
       WHERE conname = 'entries_mass_type_parish_fkey'
         AND conrelid = 'public.entries'::pg_catalog.regclass
     ) THEN
    RAISE EXCEPTION 'Migration 009 requires finalized tenant and mass-type migrations 005-008';
  END IF;

  IF pg_catalog.to_regclass('public.staged_migration_completions') IS NULL THEN
    RAISE EXCEPTION 'Migration 009 requires the migration 008 completion marker';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.staged_migration_completions
    WHERE migration_key = '008_finalize_entry_mass_type_mapping'
  ) THEN
    RAISE EXCEPTION 'Migration 009 requires successful completion of migration 008';
  END IF;

END;
$$;

-- Match the application write gate: wait for active entry mutations, block new
-- ones, then lock Mass Types before entries. EXCLUSIVE also blocks legacy
-- SELECT FOR SHARE users of Mass Types; the entry table lock blocks direct DML.
SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_locks
    WHERE locktype = 'advisory' AND pid = pg_catalog.pg_backend_pid()
      AND classid = 741205::pg_catalog.oid AND objid = 92008::pg_catalog.oid
      AND objsubid = 2 AND mode = 'ExclusiveLock' AND granted
  ) THEN
    RAISE EXCEPTION 'Migration 009 could not establish its database write-pause lock';
  END IF;
END;
$$;

-- Advisory locking pauses participating application writers. The table locks
-- enforce a database-level pause for direct DML and hold validated inputs
-- stable until COMMIT. Stop older binaries that use an incompatible lock order.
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
    RAISE EXCEPTION 'Migration 009 could not establish its verified table write pause';
  END IF;
END;
$$;

DO $$
BEGIN
  -- The 008 marker alone can become stale if a mapping is edited afterward.
  -- Revalidate every current approved mapping before introducing Phase 2A
  -- schema. IS DISTINCT FROM also catches missing joined rows and NULL drift.
  IF EXISTS (
    SELECT 1
    FROM public.tenant_entry_mass_type_mapping m
    LEFT JOIN public.entries e ON e.id = m.entry_id
    LEFT JOIN public.mass_types mt ON mt.id = m.mass_type_id
    LEFT JOIN public.users reviewer ON reviewer.id = m.approved_by_user_id
    WHERE e.id IS NULL
       OR e.parish_id IS DISTINCT FROM m.parish_id
       OR e.mass_type_id IS DISTINCT FROM m.mass_type_id
       OR mt.id IS NULL
       OR mt.parish_id IS DISTINCT FROM m.parish_id
       OR reviewer.id IS NULL
       OR reviewer.role IS DISTINCT FROM 'platform_operator'
       OR reviewer.parish_id IS NOT NULL
       OR m.approved_at IS NULL
       OR NOT pg_catalog.isfinite(m.approved_at)
       OR m.approved_at > NOW()
  ) THEN
    RAISE EXCEPTION 'Migration 009 found missing, conflicting, or inconsistent approved entry Mass Type mappings';
  END IF;
END;
$$;

ALTER TABLE public.mass_types
  ADD COLUMN IF NOT EXISTS is_default BOOLEAN NOT NULL DEFAULT FALSE;

CREATE TABLE IF NOT EXISTS public.entry_creation_idempotency (
  user_id UUID NOT NULL,
  parish_id UUID NOT NULL,
  idempotency_key VARCHAR(200) NOT NULL
    CHECK (idempotency_key ~ '^[A-Za-z0-9._:-]{1,200}$'),
  request_hash CHAR(64) NOT NULL
    CHECK (request_hash ~ '^[a-f0-9]{64}$'),
  response_body JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  completed_at TIMESTAMPTZ,
  PRIMARY KEY (user_id, parish_id, idempotency_key),
  FOREIGN KEY (user_id, parish_id)
    REFERENCES public.users (id, parish_id) ON DELETE CASCADE,
  FOREIGN KEY (parish_id)
    REFERENCES public.parishes (id) ON DELETE CASCADE,
  CHECK (response_body IS NULL OR jsonb_typeof(response_body) = 'object'),
  CHECK ((response_body IS NULL) = (completed_at IS NULL))
);

CREATE INDEX IF NOT EXISTS idx_entry_creation_idempotency_created_at
  ON public.entry_creation_idempotency (created_at);

CREATE TABLE IF NOT EXISTS public.parish_creation_idempotency (
  operator_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  operation VARCHAR(64) NOT NULL CHECK (operation = 'parish.create'),
  idempotency_key VARCHAR(200) NOT NULL
    CHECK (idempotency_key ~ '^[A-Za-z0-9._:-]{1,200}$'),
  request_hash CHAR(64) NOT NULL
    CHECK (request_hash ~ '^[a-f0-9]{64}$'),
  response_body JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  completed_at TIMESTAMPTZ,
  PRIMARY KEY (operator_user_id, operation, idempotency_key),
  CHECK (response_body IS NULL OR jsonb_typeof(response_body) = 'object'),
  CHECK ((response_body IS NULL) = (completed_at IS NULL))
);

CREATE INDEX IF NOT EXISTS idx_parish_creation_idempotency_created_at
  ON public.parish_creation_idempotency (created_at);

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

-- Match migration 006's tenant-membership rule as a parsed expression.
CREATE TEMP TABLE phase2a8_expected_user_tenant_check (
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
-- Do not record completion merely because IF NOT EXISTS statements ran: an
-- older or manually altered object with the same name may have the wrong shape.
DO $$
BEGIN
  -- Column identity, order, nullability, and type for the API schema.
  IF NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'mass_types'
         AND column_name = 'is_default' AND data_type = 'boolean'
         AND is_nullable = 'NO'
         AND column_default = 'false'
     ) OR pg_catalog.to_regclass('public.entry_creation_idempotency') IS NULL
       OR pg_catalog.to_regclass('public.parish_creation_idempotency') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'entry_creation_idempotency'
         AND column_name = 'user_id' AND data_type = 'uuid' AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'entry_creation_idempotency'
         AND column_name = 'parish_id' AND data_type = 'uuid' AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'entry_creation_idempotency'
         AND column_name = 'idempotency_key' AND data_type = 'character varying'
         AND character_maximum_length = 200
         AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'entry_creation_idempotency'
         AND column_name = 'request_hash' AND data_type = 'character'
         AND character_maximum_length = 64
         AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'entry_creation_idempotency'
         AND column_name = 'response_body' AND data_type = 'jsonb' AND is_nullable = 'YES'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'entry_creation_idempotency'
         AND column_name = 'created_at' AND data_type = 'timestamp with time zone'
         AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'entry_creation_idempotency'
         AND column_name = 'completed_at' AND data_type = 'timestamp with time zone'
         AND is_nullable = 'YES'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'parish_creation_idempotency'
         AND column_name = 'operator_user_id' AND data_type = 'uuid' AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'parish_creation_idempotency'
         AND column_name = 'operation' AND data_type = 'character varying'
         AND character_maximum_length = 64
         AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'parish_creation_idempotency'
         AND column_name = 'idempotency_key' AND data_type = 'character varying'
         AND character_maximum_length = 200
         AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'parish_creation_idempotency'
         AND column_name = 'request_hash' AND data_type = 'character'
         AND character_maximum_length = 64
         AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'parish_creation_idempotency'
         AND column_name = 'response_body' AND data_type = 'jsonb' AND is_nullable = 'YES'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'parish_creation_idempotency'
         AND column_name = 'created_at' AND data_type = 'timestamp with time zone'
         AND is_nullable = 'NO'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'parish_creation_idempotency'
         AND column_name = 'completed_at' AND data_type = 'timestamp with time zone'
         AND is_nullable = 'YES'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint
       WHERE conrelid = pg_catalog.to_regclass('public.entry_creation_idempotency')
         AND contype = 'p' AND convalidated
         AND NOT condeferrable
         AND conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = pg_catalog.to_regclass('public.entry_creation_idempotency') AND attname = 'user_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = pg_catalog.to_regclass('public.entry_creation_idempotency') AND attname = 'parish_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = pg_catalog.to_regclass('public.entry_creation_idempotency') AND attname = 'idempotency_key')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint
       WHERE conrelid = pg_catalog.to_regclass('public.parish_creation_idempotency')
         AND contype = 'p' AND convalidated
         AND NOT condeferrable
         AND conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = pg_catalog.to_regclass('public.parish_creation_idempotency') AND attname = 'operator_user_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = pg_catalog.to_regclass('public.parish_creation_idempotency') AND attname = 'operation'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = pg_catalog.to_regclass('public.parish_creation_idempotency') AND attname = 'idempotency_key')
         ]::smallint[]
     ) OR pg_catalog.to_regclass('public.idx_entry_creation_idempotency_created_at') IS NULL
       OR pg_catalog.to_regclass('public.idx_parish_creation_idempotency_created_at') IS NULL
     OR (SELECT COUNT(*) FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'entry_creation_idempotency') <> 7
     OR (SELECT COUNT(*) FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'parish_creation_idempotency') <> 7 THEN
    RAISE EXCEPTION 'Migration 009 verification failed: required schema objects are missing or inconsistent';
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
    RAISE EXCEPTION 'Migration 009 verification failed: idempotency column defaults are inconsistent';
  END IF;

  -- Verify every FK by ordered source/target columns and referential actions.
  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entry_creation_idempotency'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'user_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[]
         AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'parish_id')
         ]::smallint[]
         AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entry_creation_idempotency'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[]
         AND c.confrelid = 'public.parishes'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id')
         ]::smallint[]
         AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.parish_creation_idempotency'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'operator_user_id')
         ]::smallint[]
         AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id')
         ]::smallint[]
         AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
           WHERE conrelid = 'public.entry_creation_idempotency'::pg_catalog.regclass AND contype = 'f') <> 2
       OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
           WHERE conrelid = 'public.parish_creation_idempotency'::pg_catalog.regclass AND contype = 'f') <> 1 THEN
    RAISE EXCEPTION 'Migration 009 verification failed: idempotency foreign keys or actions are inconsistent';
  END IF;

  -- Compare parser-deparsed expressions from the actual and reference
  -- constraints. String literals retain case and grouping is not stripped.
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
    RAISE EXCEPTION 'Migration check verification failed: idempotency CHECK definitions are inconsistent';
  END IF;

  -- The supporting indexes must be valid, ordinary single-column btrees.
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
         SELECT attnum FROM pg_catalog.pg_attribute
         WHERE attrelid = tbl.oid AND attname = 'created_at'
       )
       OR i.indexprs IS NOT NULL OR i.indpred IS NOT NULL OR am.amname <> 'btree'
  ) THEN
    RAISE EXCEPTION 'Migration 009 verification failed: supporting index definitions are inconsistent';
  END IF;

  -- Verify the schema prerequisites that 009 relies on from 006–008.
  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.users'::pg_catalog.regclass AND c.contype = 'u' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.mass_types'::pg_catalog.regclass AND c.contype = 'u' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entries'::pg_catalog.regclass AND c.contype = 'u' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entries'::pg_catalog.regclass AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'mass_type_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[] AND c.confrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'parish_id')
         ]::smallint[] AND c.confdeltype = 'r' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entries'::pg_catalog.regclass AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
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
       WHERE c.conrelid = 'public.tenant_entry_mass_type_mapping'::pg_catalog.regclass AND c.contype = 'p'
         AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'entry_id')
         ]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_entry_mass_type_mapping'::pg_catalog.regclass AND c.contype = 'f'
         AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'entry_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[] AND c.confrelid = 'public.entries'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'parish_id')
         ]::smallint[] AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_entry_mass_type_mapping'::pg_catalog.regclass AND c.contype = 'f'
         AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'mass_type_id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'parish_id')
         ]::smallint[] AND c.confrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id'),
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'parish_id')
         ]::smallint[] AND c.confdeltype = 'r' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_entry_mass_type_mapping'::pg_catalog.regclass AND c.contype = 'f'
         AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'approved_by_user_id')
         ]::smallint[] AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.confrelid AND attname = 'id')
         ]::smallint[] AND c.confdeltype = 'r' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1
       FROM pg_catalog.pg_constraint actual
       JOIN pg_catalog.pg_constraint expected
         ON expected.conrelid = pg_catalog.to_regclass('pg_temp.phase2a8_expected_user_tenant_check')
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
    RAISE EXCEPTION 'Migration 009 verification failed: tenant schema prerequisite definitions are inconsistent';
  END IF;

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
         AND c.conkey = ARRAY[
           (SELECT attnum FROM pg_catalog.pg_attribute WHERE attrelid = c.conrelid AND attname = 'migration_key')
         ]::smallint[]
     ) THEN
    RAISE EXCEPTION 'Migration 009 verification failed: migration completion marker schema is inconsistent';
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
END;
$$;

INSERT INTO public.staged_migration_completions (migration_key, completed_at)
VALUES ('009_mass_type_defaults_entry_idempotency', NOW())
ON CONFLICT (migration_key) DO UPDATE
SET completed_at = EXCLUDED.completed_at;

COMMIT;
