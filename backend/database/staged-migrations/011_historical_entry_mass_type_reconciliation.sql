-- Mass Register V2.0 - Phase 3 reconciliation ledger schema (011).
-- Apply manually only after staged migration 010 has been verified complete.
-- This migration adds protected workflow metadata and a read-only inventory
-- function; it does not modify entries, Mass Types, snapshots, or mappings.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

DO $$
BEGIN
  IF pg_catalog.current_setting('server_version_num')::INTEGER < 150000 THEN
    RAISE EXCEPTION 'Migration 011 requires PostgreSQL 15 or newer';
  END IF;
END;
$$;

-- Fail before locking when the required base relations or 010 marker are absent.
DO $$
BEGIN
  IF pg_catalog.to_regclass('public.parishes') IS NULL
     OR pg_catalog.to_regclass('public.users') IS NULL
     OR pg_catalog.to_regclass('public.entries') IS NULL
     OR pg_catalog.to_regclass('public.mass_types') IS NULL
     OR pg_catalog.to_regclass('public.refresh_tokens') IS NULL
     OR pg_catalog.to_regclass('public.staged_migration_completions') IS NULL THEN
    RAISE EXCEPTION 'Migration 011 requires the public tenant schema from migrations 005-010';
  END IF;

  IF (SELECT COUNT(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'staged_migration_completions') <> 2
     OR EXISTS (
       SELECT 1 FROM (VALUES
         ('migration_key', 'character varying', 100, 'NO'),
         ('completed_at', 'timestamp with time zone', NULL::INTEGER, 'NO')
       ) AS expected(column_name, data_type, max_length, is_nullable)
       LEFT JOIN information_schema.columns actual
         ON actual.table_schema = 'public'
        AND actual.table_name = 'staged_migration_completions'
        AND actual.column_name = expected.column_name
       WHERE actual.column_name IS NULL
          OR actual.data_type IS DISTINCT FROM expected.data_type
          OR actual.character_maximum_length IS DISTINCT FROM expected.max_length
          OR actual.is_nullable IS DISTINCT FROM expected.is_nullable
     )
     OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.staged_migration_completions'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(
           SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'migration_key'
             AND a.attnum > 0 AND NOT a.attisdropped
         )]::SMALLINT[]
     )
     OR NOT EXISTS (
       SELECT 1 FROM public.staged_migration_completions
       WHERE migration_key = '010_backfill_existing_parish_default_mass_types'
     ) THEN
    RAISE EXCEPTION 'Migration 011 requires the exact completion-marker schema and successful migration 010';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.staged_migration_completions
    WHERE migration_key = '011_historical_entry_mass_type_reconciliation'
  ) THEN
    RAISE EXCEPTION 'Migration 011 is already marked complete; do not reapply it';
  END IF;
  IF pg_catalog.to_regprocedure('public.digest(bytea,text)') IS NULL THEN
    RAISE EXCEPTION 'Migration 011 requires pgcrypto digest(bytea,text) in public';
  END IF;
  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.refresh_tokens'::pg_catalog.regclass
         AND a.attname = 'id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = 'pg_catalog.uuid'::pg_catalog.regtype AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.refresh_tokens'::pg_catalog.regclass
         AND a.attname = 'user_id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = 'pg_catalog.uuid'::pg_catalog.regtype AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.refresh_tokens'::pg_catalog.regclass
         AND a.attname = 'expires_at' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = 'pg_catalog.timestamptz'::pg_catalog.regtype AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.refresh_tokens'::pg_catalog.regclass
         AND a.attname = 'revoked_at' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = 'pg_catalog.timestamptz'::pg_catalog.regtype AND NOT a.attnotnull
     ) THEN
    RAISE EXCEPTION 'Migration 011 requires the session columns used by reconciliation worker authentication';
  END IF;
  IF pg_catalog.to_regprocedure('public.historical_entry_type_snapshot_hash(text)') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.reject_historical_reconciliation_mutation()') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.validate_historical_reconciliation_authority()') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.validate_historical_reconciliation_decision()') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.validate_historical_reconciliation_batch_event()') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.validate_historical_reconciliation_progress()') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.capture_historical_reconciliation_entry_link()') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.historical_reconciliation_actor_authorized(uuid,uuid)') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.get_historical_entry_inventory_page(uuid,uuid,uuid,integer)') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.get_historical_reconciliation_mass_type_catalogue_page(uuid,uuid,uuid,integer)') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.record_historical_reconciliation_export_audit_event(uuid,uuid,uuid,bytea,text,text)') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.protected_revoke_auth_session_by_id(uuid,uuid)') IS NOT NULL
     OR pg_catalog.to_regprocedure('public.protected_lock_entry_actor(uuid,uuid,uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'Migration 011 found a conflicting public reconciliation function; inspect before applying';
  END IF;
END;
$$;

-- The migration never creates login credentials. The NOLOGIN API permission
-- role, NOLOGIN owner and dedicated LOGIN worker are provisioned separately.
-- PostgreSQL validates current actor/session rows here; it does not verify an
-- HTTP bearer token or infer an actor from a connection setting.
DO $$
DECLARE
  owner_role_oid OID;
  worker_role_oid OID;
  api_role_oid OID;
  current_role_is_super BOOLEAN;
  current_role_is_neon_admin BOOLEAN;
  current_role_oid OID;
  neon_managed BOOLEAN;
BEGIN
  SELECT oid INTO owner_role_oid
  FROM pg_catalog.pg_roles
  WHERE rolname = 'mass_register_reconciliation_owner'
    AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
    AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls;
  SELECT oid INTO worker_role_oid
  FROM pg_catalog.pg_roles
  WHERE rolname = 'mass_register_reconciliation_worker'
    AND rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
    AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
    AND NOT rolinherit;
  SELECT oid INTO api_role_oid
  FROM pg_catalog.pg_roles
  WHERE rolname = 'mass_register_api'
    AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
    AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit;
  SELECT r.oid, r.rolsuper INTO current_role_oid, current_role_is_super
  FROM pg_catalog.pg_roles r WHERE r.rolname = CURRENT_USER;
  SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='neon_superuser')
    INTO neon_managed;
  current_role_is_neon_admin := FALSE;
  IF neon_managed THEN
    current_role_is_neon_admin :=
      pg_catalog.pg_has_role(CURRENT_USER, 'neon_superuser', 'USAGE');
  END IF;

  IF owner_role_oid IS NULL OR worker_role_oid IS NULL OR api_role_oid IS NULL
     OR owner_role_oid = worker_role_oid OR owner_role_oid = api_role_oid
     OR worker_role_oid = api_role_oid THEN
    RAISE EXCEPTION 'Migration 011 requires the separately provisioned NOLOGIN API/owner roles and restricted worker LOGIN role';
  END IF;
  IF current_role_is_super IS DISTINCT FROM TRUE
     AND current_role_is_neon_admin IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'Migration 011 requires PostgreSQL superuser or Neon neon_superuser privileges to establish protected ownership and grants';
  END IF;

  -- Neon grants the creating role ADMIN/SET membership in each newly-created
  -- role (with INHERIT disabled). Permit only that temporary bootstrap edge;
  -- it is revoked after all protected objects have been transferred.
  IF EXISTS (
       SELECT 1 FROM pg_catalog.pg_auth_members m
       WHERE (m.member = worker_role_oid OR m.roleid = worker_role_oid)
         AND NOT (neon_managed AND m.roleid = worker_role_oid
           AND m.member = current_role_oid AND m.admin_option
           AND NOT m.inherit_option AND NOT m.set_option)
     )
     OR (neon_managed IS FALSE
         AND pg_catalog.pg_has_role(worker_role_oid, owner_role_oid, 'MEMBER')) THEN
    RAISE EXCEPTION 'The reconciliation worker must have no role memberships or grantees except the temporary Neon creator membership';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_auth_members m
    WHERE (m.member = owner_role_oid OR m.roleid = owner_role_oid)
      AND NOT (
        neon_managed AND m.roleid = owner_role_oid AND m.member = current_role_oid
        AND (
          (m.admin_option AND NOT m.inherit_option AND NOT m.set_option)
          OR (NOT m.admin_option AND NOT m.inherit_option AND m.set_option
              AND m.grantor = current_role_oid)
        )
      )
  ) THEN
    RAISE EXCEPTION 'The reconciliation owner must have no role memberships or grantees except the temporary Neon creator membership';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_auth_members m
    WHERE m.member = api_role_oid
  ) THEN
    RAISE EXCEPTION 'mass_register_api must not inherit other database roles';
  END IF;
  IF pg_catalog.has_schema_privilege(worker_role_oid, 'public', 'CREATE') THEN
    RAISE EXCEPTION 'The reconciliation worker must not have CREATE on public';
  END IF;
  IF NOT pg_catalog.has_schema_privilege(CURRENT_USER, 'public', 'CREATE')
     AND NOT current_role_is_super AND NOT current_role_is_neon_admin THEN
    RAISE EXCEPTION 'Migration 011 requires controlled CREATE access to public';
  END IF;

  -- Neon creates a provider-managed ADMIN membership with SET disabled. Add a
  -- narrowly scoped self-membership with SET enabled so ownership can be
  -- transferred to the NOLOGIN owner role without granting it to other users.
  IF neon_managed THEN
    EXECUTE pg_catalog.format(
      'GRANT %I TO CURRENT_USER WITH INHERIT FALSE, SET TRUE',
      'mass_register_reconciliation_owner'
    );
  END IF;
END;
$$;

-- Serialize with staged migrations 008/009 and participating entry writers.
SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_locks
    WHERE locktype = 'advisory' AND pid = pg_catalog.pg_backend_pid()
      AND classid = 741205::pg_catalog.oid AND objid = 92008::pg_catalog.oid
      AND objsubid = 2 AND mode = 'ExclusiveLock' AND granted
  ) THEN
    RAISE EXCEPTION 'Migration 011 could not establish its database write-pause lock';
  END IF;
END;
$$;

-- Match migration lock conventions: parish, Mass Type, entry, then user data.
LOCK TABLE public.parishes, public.invitations, public.users, public.refresh_tokens,
  public.mass_types, public.entries,
  public.staged_migration_completions IN SHARE ROW EXCLUSIVE MODE;

-- Recheck after acquiring locks. Completion markers are historical evidence,
-- so also reject missing or drifted tenant/catalogue definitions.
CREATE TEMP TABLE phase3_expected_user_tenant_check (
  role VARCHAR(20),
  parish_id UUID,
  CONSTRAINT users_tenant_membership_check CHECK (
    (role = 'platform_operator' AND parish_id IS NULL) OR
    (role IN ('admin', 'user') AND parish_id IS NOT NULL)
  )
) ON COMMIT DROP;

CREATE TEMP TABLE phase3_expected_mass_type_index (
  parish_id UUID,
  name VARCHAR(100)
) ON COMMIT DROP;
CREATE UNIQUE INDEX phase3_expected_mass_type_index_uq
  ON pg_temp.phase3_expected_mass_type_index (parish_id, (pg_catalog.lower(name)))
  WHERE parish_id IS NOT NULL;

DO $$
DECLARE
  expected_entry_type OID;
  expected_id_type OID;
BEGIN
  IF NOT EXISTS (
       SELECT 1 FROM public.staged_migration_completions
       WHERE migration_key = '010_backfill_existing_parish_default_mass_types'
     ) THEN
    RAISE EXCEPTION 'Migration 011 requires successful completion of migration 010';
  END IF;

  expected_id_type := 'pg_catalog.uuid'::pg_catalog.regtype::OID;
  expected_entry_type := 'pg_catalog.varchar'::pg_catalog.regtype::OID;

  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.parishes'::pg_catalog.regclass
         AND a.attname = 'id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_id_type AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.users'::pg_catalog.regclass
         AND a.attname = 'id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_id_type AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.users'::pg_catalog.regclass
         AND a.attname = 'parish_id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_id_type AND NOT a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.entries'::pg_catalog.regclass
         AND a.attname = 'id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_id_type AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.entries'::pg_catalog.regclass
         AND a.attname = 'parish_id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_id_type AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.entries'::pg_catalog.regclass
         AND a.attname = 'mass_type_id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_id_type AND NOT a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.entries'::pg_catalog.regclass
         AND a.attname = 'type' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_entry_type AND a.atttypmod = 104 AND NOT a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.mass_types'::pg_catalog.regclass
         AND a.attname = 'id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_id_type AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.mass_types'::pg_catalog.regclass
         AND a.attname = 'parish_id' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_id_type AND NOT a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.mass_types'::pg_catalog.regclass
         AND a.attname = 'name' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = expected_entry_type AND a.atttypmod = 104 AND a.attnotnull
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a
       WHERE a.attrelid = 'public.mass_types'::pg_catalog.regclass
         AND a.attname = 'is_default' AND a.attnum > 0 AND NOT a.attisdropped
         AND a.atttypid = 'pg_catalog.bool'::pg_catalog.regtype
         AND a.attnotnull
     ) THEN
    RAISE EXCEPTION 'Migration 011 requires the exact tenant entry and Mass Type columns from migrations 005-010';
  END IF;

  IF NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint actual
       JOIN pg_catalog.pg_constraint expected
         ON expected.conrelid = pg_catalog.to_regclass('pg_temp.phase3_expected_user_tenant_check')
        AND expected.conname = 'users_tenant_membership_check'
        AND expected.contype = 'c' AND expected.convalidated
       WHERE actual.conrelid = 'public.users'::pg_catalog.regclass
         AND actual.conname = 'users_tenant_membership_check'
         AND actual.contype = 'c' AND actual.convalidated
         AND pg_catalog.pg_get_expr(actual.conbin, actual.conrelid)
             IS NOT DISTINCT FROM pg_catalog.pg_get_expr(expected.conbin, expected.conrelid)
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.parishes'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
                               WHERE a.attrelid = c.conrelid AND a.attname = 'id')]::SMALLINT[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.users'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
                               WHERE a.attrelid = c.conrelid AND a.attname = 'id')]::SMALLINT[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entries'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
                               WHERE a.attrelid = c.conrelid AND a.attname = 'id')]::SMALLINT[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
                               WHERE a.attrelid = c.conrelid AND a.attname = 'id')]::SMALLINT[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.users'::pg_catalog.regclass
         AND c.contype = 'u' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::SMALLINT[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entries'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'user_id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::SMALLINT[]
         AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'parish_id')
         ]::SMALLINT[] AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entries'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'mass_type_id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::SMALLINT[]
         AND c.confrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.confkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.confrelid AND a.attname = 'parish_id')
         ]::SMALLINT[] AND c.confdeltype = 'r' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.entries'::pg_catalog.regclass
         AND c.contype = 'u' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::SMALLINT[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.contype = 'u' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'id'),
           (SELECT a.attnum FROM pg_catalog.pg_attribute a WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')
         ]::SMALLINT[]
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.mass_types'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
                               WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')]::SMALLINT[]
         AND c.confrelid = 'public.parishes'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
                                WHERE a.attrelid = c.confrelid AND a.attname = 'id')]::SMALLINT[]
         AND c.confdeltype = 'r' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_index actual
       JOIN pg_catalog.pg_class actual_idx ON actual_idx.oid = actual.indexrelid
       JOIN pg_catalog.pg_am actual_am ON actual_am.oid = actual_idx.relam
       JOIN pg_catalog.pg_index reference
         ON reference.indexrelid = pg_catalog.to_regclass('pg_temp.phase3_expected_mass_type_index_uq')
       JOIN pg_catalog.pg_class reference_idx ON reference_idx.oid = reference.indexrelid
       JOIN pg_catalog.pg_am reference_am ON reference_am.oid = reference_idx.relam
       WHERE actual.indrelid = 'public.mass_types'::pg_catalog.regclass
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
    RAISE EXCEPTION 'Migration 011 requires the exact tenant membership, entry foreign keys, and parish Mass Type index from migrations 006-010';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_attrdef d
    JOIN pg_catalog.pg_attribute a ON a.attrelid = d.adrelid AND a.attnum = d.adnum
    WHERE d.adrelid = 'public.mass_types'::pg_catalog.regclass
      AND a.attname = 'is_default'
      AND pg_catalog.pg_get_expr(d.adbin, d.adrelid) = 'false'
  ) THEN
    RAISE EXCEPTION 'Migration 011 requires the exact is_default default from migration 009';
  END IF;
END;
$$;

-- Hash exact UTF-8 snapshot bytes and distinguish SQL NULL from empty text.
CREATE FUNCTION public.historical_entry_type_snapshot_hash(value TEXT)
RETURNS BYTEA
LANGUAGE SQL
IMMUTABLE
PARALLEL SAFE
SET search_path = pg_catalog, public
AS $$
  SELECT public.digest(
    CASE WHEN value IS NULL
      THEN pg_catalog.convert_to('NULL:', 'UTF8')
      ELSE pg_catalog.convert_to(
        'TEXT:' || pg_catalog.octet_length(pg_catalog.convert_to(value, 'UTF8'))::TEXT || ':' || value,
        'UTF8'
      )
    END,
    'sha256'
  )
$$;

CREATE SEQUENCE public.historical_reconciliation_reviewer_event_order_seq AS BIGINT;

CREATE TABLE public.historical_reconciliation_reviewer_events (
  event_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  event_order BIGINT NOT NULL UNIQUE,
  reviewer_user_id UUID NOT NULL,
  parish_id UUID NOT NULL,

  action VARCHAR(16) NOT NULL CHECK (action IN ('designated', 'revoked')),
  authorized_by_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  rationale TEXT NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(rationale)) > 0),
  FOREIGN KEY (reviewer_user_id, parish_id)
    REFERENCES public.users(id, parish_id) ON DELETE RESTRICT,
  CHECK (pg_catalog.isfinite(occurred_at))
);

CREATE TABLE public.historical_reconciliation_batches (
  batch_id UUID NOT NULL DEFAULT pg_catalog.gen_random_uuid(),
  batch_version INTEGER NOT NULL CHECK (batch_version > 0),
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  created_by_reviewer_user_id UUID NOT NULL,
  replaces_batch_version INTEGER,

  created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  inventory_sha256 BYTEA NOT NULL CHECK (pg_catalog.octet_length(inventory_sha256) = 32),
  requested_chunk_size INTEGER NOT NULL DEFAULT 50 CHECK (requested_chunk_size > 0),
  PRIMARY KEY (batch_id, batch_version),
  FOREIGN KEY (created_by_reviewer_user_id, parish_id)
    REFERENCES public.users(id, parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (batch_id, replaces_batch_version)
    REFERENCES public.historical_reconciliation_batches(batch_id, batch_version) ON DELETE RESTRICT,
  UNIQUE (batch_id, replaces_batch_version),
  CHECK (replaces_batch_version IS NULL OR replaces_batch_version < batch_version),
  CHECK (pg_catalog.isfinite(created_at))
);

CREATE TABLE public.historical_reconciliation_batch_events (
  event_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  batch_id UUID NOT NULL,
  batch_version INTEGER NOT NULL,
  event_type VARCHAR(16) NOT NULL CHECK (event_type IN ('frozen', 'closed', 'cancelled')),
  actor_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,

  occurred_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  details TEXT NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(details)) > 0),
  FOREIGN KEY (batch_id, batch_version)
    REFERENCES public.historical_reconciliation_batches(batch_id, batch_version) ON DELETE RESTRICT,
  CHECK (pg_catalog.isfinite(occurred_at)),
  UNIQUE (batch_id, batch_version, event_type)
);

CREATE TABLE public.historical_reconciliation_decisions (
  decision_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  batch_id UUID NOT NULL,
  batch_version INTEGER NOT NULL,
  entry_id UUID NOT NULL,
  parish_id UUID NOT NULL,
  original_type TEXT,
  snapshot_sha256 BYTEA NOT NULL,
  decision VARCHAR(20) NOT NULL CHECK (decision IN ('link', 'remain_unlinked')),
  target_mass_type_id UUID,
  reviewer_user_id UUID NOT NULL,

  reviewed_at TIMESTAMPTZ NOT NULL,
  rationale TEXT NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(rationale)) > 0),
  FOREIGN KEY (batch_id, batch_version)
    REFERENCES public.historical_reconciliation_batches(batch_id, batch_version) ON DELETE RESTRICT,
  FOREIGN KEY (entry_id, parish_id)
    REFERENCES public.entries(id, parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (reviewer_user_id, parish_id)
    REFERENCES public.users(id, parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (target_mass_type_id, parish_id)
    REFERENCES public.mass_types(id, parish_id) ON DELETE RESTRICT,
  CHECK (
    (decision = 'link' AND target_mass_type_id IS NOT NULL) OR
    (decision = 'remain_unlinked' AND target_mass_type_id IS NULL)
  ),
  CHECK (snapshot_sha256 = public.historical_entry_type_snapshot_hash(original_type)),
  CHECK (pg_catalog.isfinite(reviewed_at)),
  UNIQUE (batch_id, batch_version, entry_id),
  UNIQUE (decision_id, batch_id, batch_version, entry_id, parish_id)
);

CREATE TABLE public.historical_reconciliation_batch_approvals (
  approval_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  batch_id UUID NOT NULL,
  batch_version INTEGER NOT NULL,
  approved_by_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,

  approved_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  rationale TEXT NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(rationale)) > 0),
  FOREIGN KEY (batch_id, batch_version)
    REFERENCES public.historical_reconciliation_batches(batch_id, batch_version) ON DELETE RESTRICT,
  CHECK (pg_catalog.isfinite(approved_at)),
  UNIQUE (batch_id, batch_version)
);

-- This proof is inserted only by database triggers following a real
-- mass_type_id transition or a verified remain-unlinked close event.
CREATE TABLE public.historical_reconciliation_application_proofs (
  batch_id UUID NOT NULL,
  batch_version INTEGER NOT NULL,
  decision_id UUID NOT NULL,
  entry_id UUID NOT NULL,
  parish_id UUID NOT NULL,
  outcome VARCHAR(16) NOT NULL CHECK (outcome IN ('linked', 'left_unlinked')),
  applied_mass_type_id UUID,
  snapshot_sha256 BYTEA NOT NULL CHECK (pg_catalog.octet_length(snapshot_sha256) = 32),
  applied_by_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,

  proved_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (batch_id, batch_version, entry_id),
  FOREIGN KEY (batch_id, batch_version)
    REFERENCES public.historical_reconciliation_batches(batch_id, batch_version) ON DELETE RESTRICT,
  FOREIGN KEY (decision_id, batch_id, batch_version, entry_id, parish_id)
    REFERENCES public.historical_reconciliation_decisions
      (decision_id, batch_id, batch_version, entry_id, parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (entry_id, parish_id)
    REFERENCES public.entries(id, parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (applied_mass_type_id, parish_id)
    REFERENCES public.mass_types(id, parish_id) ON DELETE RESTRICT,
  CHECK (
    (outcome = 'linked' AND applied_mass_type_id IS NOT NULL) OR
    (outcome = 'left_unlinked' AND applied_mass_type_id IS NULL)
  ),
  CHECK (pg_catalog.isfinite(proved_at))
);

CREATE TABLE public.historical_reconciliation_application_progress (
  batch_id UUID NOT NULL,
  batch_version INTEGER NOT NULL,
  decision_id UUID NOT NULL,
  entry_id UUID NOT NULL,
  parish_id UUID NOT NULL,
  outcome VARCHAR(16) NOT NULL CHECK (outcome IN ('linked', 'left_unlinked')),
  applied_mass_type_id UUID,
  snapshot_sha256 BYTEA NOT NULL CHECK (pg_catalog.octet_length(snapshot_sha256) = 32),
  applied_by_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,

  applied_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (batch_id, batch_version, entry_id),
  FOREIGN KEY (batch_id, batch_version)
    REFERENCES public.historical_reconciliation_batches(batch_id, batch_version) ON DELETE RESTRICT,
  FOREIGN KEY (decision_id, batch_id, batch_version, entry_id, parish_id)
    REFERENCES public.historical_reconciliation_decisions
      (decision_id, batch_id, batch_version, entry_id, parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (entry_id, parish_id)
    REFERENCES public.entries(id, parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (batch_id, batch_version, entry_id)
    REFERENCES public.historical_reconciliation_application_proofs
      (batch_id, batch_version, entry_id) ON DELETE RESTRICT,
  FOREIGN KEY (applied_mass_type_id, parish_id)
    REFERENCES public.mass_types(id, parish_id) ON DELETE RESTRICT,
  CHECK (
    (outcome = 'linked' AND applied_mass_type_id IS NOT NULL) OR
    (outcome = 'left_unlinked' AND applied_mass_type_id IS NULL)
  ),
  CHECK (pg_catalog.isfinite(applied_at))
);

CREATE TABLE public.historical_reconciliation_export_audit_events (
  event_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  artifact_id UUID NOT NULL,
  artifact_sha256 BYTEA NOT NULL CHECK (pg_catalog.octet_length(artifact_sha256) = 32),
  actor_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  action VARCHAR(16) NOT NULL CHECK (action IN ('created', 'accessed', 'deleted')),
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
  outcome VARCHAR(16) NOT NULL CHECK (outcome IN ('success', 'failure')),
  CHECK (pg_catalog.isfinite(occurred_at))
);

CREATE INDEX historical_reconciliation_reviewer_scope_idx
  ON public.historical_reconciliation_reviewer_events (reviewer_user_id, parish_id, occurred_at DESC);
CREATE INDEX historical_reconciliation_batch_parish_idx
  ON public.historical_reconciliation_batches (parish_id, created_at DESC);
CREATE INDEX historical_reconciliation_batch_events_lookup_idx
  ON public.historical_reconciliation_batch_events (batch_id, batch_version, occurred_at);
CREATE INDEX historical_reconciliation_decisions_scope_idx
  ON public.historical_reconciliation_decisions (parish_id, batch_id, batch_version, entry_id);
CREATE INDEX historical_reconciliation_decisions_reviewer_idx
  ON public.historical_reconciliation_decisions (reviewer_user_id, reviewed_at DESC);
CREATE INDEX historical_reconciliation_decisions_target_idx
  ON public.historical_reconciliation_decisions (target_mass_type_id, parish_id)
  WHERE target_mass_type_id IS NOT NULL;
CREATE INDEX historical_reconciliation_progress_pending_idx
  ON public.historical_reconciliation_application_progress (batch_id, batch_version, applied_at);
CREATE INDEX historical_reconciliation_proofs_decision_idx
  ON public.historical_reconciliation_application_proofs (decision_id, batch_id, batch_version);
CREATE INDEX historical_reconciliation_export_audit_scope_idx
  ON public.historical_reconciliation_export_audit_events (parish_id, actor_user_id, occurred_at DESC);

-- All ledger/event records are append-only. Corrections require a new event or
-- batch version; ordinary application roles cannot rewrite review history.
CREATE FUNCTION public.reject_historical_reconciliation_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF TG_TABLE_SCHEMA <> 'public' OR NOT (
       (TG_OP IN ('UPDATE', 'DELETE') AND TG_WHEN = 'BEFORE'
        AND TG_LEVEL = 'ROW'
        AND TG_NAME = 'trg_' || TG_TABLE_NAME || '_append_only'
        AND TG_RELID IS NOT DISTINCT FROM CASE TG_TABLE_NAME
          WHEN 'historical_reconciliation_reviewer_events' THEN 'public.historical_reconciliation_reviewer_events'::pg_catalog.regclass
          WHEN 'historical_reconciliation_batches' THEN 'public.historical_reconciliation_batches'::pg_catalog.regclass
          WHEN 'historical_reconciliation_batch_events' THEN 'public.historical_reconciliation_batch_events'::pg_catalog.regclass
          WHEN 'historical_reconciliation_decisions' THEN 'public.historical_reconciliation_decisions'::pg_catalog.regclass
          WHEN 'historical_reconciliation_batch_approvals' THEN 'public.historical_reconciliation_batch_approvals'::pg_catalog.regclass
          WHEN 'historical_reconciliation_application_proofs' THEN 'public.historical_reconciliation_application_proofs'::pg_catalog.regclass
          WHEN 'historical_reconciliation_application_progress' THEN 'public.historical_reconciliation_application_progress'::pg_catalog.regclass
          WHEN 'historical_reconciliation_export_audit_events' THEN 'public.historical_reconciliation_export_audit_events'::pg_catalog.regclass
          ELSE NULL::pg_catalog.regclass
        END)
       OR (TG_OP = 'TRUNCATE' AND TG_WHEN = 'BEFORE'
        AND TG_LEVEL = 'STATEMENT'
        AND TG_NAME = 'trg_' || TG_TABLE_NAME || '_no_truncate'
        AND TG_RELID IS NOT DISTINCT FROM CASE TG_TABLE_NAME
          WHEN 'historical_reconciliation_reviewer_events' THEN 'public.historical_reconciliation_reviewer_events'::pg_catalog.regclass
          WHEN 'historical_reconciliation_batches' THEN 'public.historical_reconciliation_batches'::pg_catalog.regclass
          WHEN 'historical_reconciliation_batch_events' THEN 'public.historical_reconciliation_batch_events'::pg_catalog.regclass
          WHEN 'historical_reconciliation_decisions' THEN 'public.historical_reconciliation_decisions'::pg_catalog.regclass
          WHEN 'historical_reconciliation_batch_approvals' THEN 'public.historical_reconciliation_batch_approvals'::pg_catalog.regclass
          WHEN 'historical_reconciliation_application_proofs' THEN 'public.historical_reconciliation_application_proofs'::pg_catalog.regclass
          WHEN 'historical_reconciliation_application_progress' THEN 'public.historical_reconciliation_application_progress'::pg_catalog.regclass
          WHEN 'historical_reconciliation_export_audit_events' THEN 'public.historical_reconciliation_export_audit_events'::pg_catalog.regclass
          ELSE NULL::pg_catalog.regclass
        END)
     ) THEN
    RAISE EXCEPTION 'Invalid reconciliation audit trigger origin';
  END IF;
  RAISE EXCEPTION 'Historical reconciliation records are append-only';
END;
$$;

DO $$
DECLARE
  table_name TEXT;
BEGIN
  FOREACH table_name IN ARRAY ARRAY[
    'historical_reconciliation_reviewer_events',
    'historical_reconciliation_batches',
    'historical_reconciliation_batch_events',
    'historical_reconciliation_decisions',
    'historical_reconciliation_batch_approvals',
    'historical_reconciliation_application_proofs',
    'historical_reconciliation_application_progress',
    'historical_reconciliation_export_audit_events'
  ] LOOP
    EXECUTE pg_catalog.format(
      'CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.reject_historical_reconciliation_mutation()',
      'trg_' || table_name || '_append_only', table_name
    );
    EXECUTE pg_catalog.format(
      'CREATE TRIGGER %I BEFORE TRUNCATE ON public.%I FOR EACH STATEMENT EXECUTE FUNCTION public.reject_historical_reconciliation_mutation()',
      'trg_' || table_name || '_no_truncate', table_name
    );
    EXECUTE pg_catalog.format('REVOKE ALL PRIVILEGES ON public.%I FROM PUBLIC', table_name);
  END LOOP;
  REVOKE CREATE ON SCHEMA public FROM PUBLIC;
  REVOKE USAGE, SELECT ON SEQUENCE public.historical_reconciliation_reviewer_event_order_seq FROM PUBLIC;
END;
$$;

-- Enforce platform-operator designation authority and approval separation at
-- the database boundary. Per-decision designation and freeze-state checks are
-- repeated by the future validator/applier immediately before each batch.
CREATE FUNCTION public.validate_historical_reconciliation_authority()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  actor_role TEXT;
  actor_parish UUID;
  reviewer_parish UUID;
  parish_status TEXT;
  creator UUID;
BEGIN
  IF TG_OP <> 'INSERT' OR TG_WHEN <> 'BEFORE' OR TG_LEVEL <> 'ROW' OR NOT (
       (TG_RELID = 'public.historical_reconciliation_reviewer_events'::pg_catalog.regclass
        AND TG_NAME = 'trg_historical_reconciliation_reviewer_authority')
       OR (TG_RELID = 'public.historical_reconciliation_batches'::pg_catalog.regclass
           AND TG_NAME = 'trg_historical_reconciliation_batch_creator_authority')
       OR (TG_RELID = 'public.historical_reconciliation_batch_approvals'::pg_catalog.regclass
           AND TG_NAME = 'trg_historical_reconciliation_batch_approval_authority')
     ) THEN
    RAISE EXCEPTION 'Invalid reconciliation authority trigger origin';
  END IF;
  IF TG_TABLE_NAME = 'historical_reconciliation_reviewer_events' THEN
    -- Serialize designation/revocation with review submissions for this user.
    SELECT u.role, u.parish_id, p.status
      INTO actor_role, reviewer_parish, parish_status
    FROM public.users u
    LEFT JOIN public.parishes p ON p.id = u.parish_id
    WHERE u.id = NEW.reviewer_user_id;
    IF (actor_role IS DISTINCT FROM 'admin' AND actor_role IS DISTINCT FROM 'user')
       OR reviewer_parish IS DISTINCT FROM NEW.parish_id
       OR parish_status IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'Only a parish member can be designated as a reviewer';
    END IF;
    SELECT role, parish_id INTO actor_role, actor_parish
    FROM public.users WHERE id = NEW.authorized_by_user_id;
    IF actor_role IS DISTINCT FROM 'platform_operator' OR actor_parish IS NOT NULL THEN
      RAISE EXCEPTION 'Reviewer designation requires a platform operator';
    END IF;
    NEW.event_order := pg_catalog.nextval(
      'public.historical_reconciliation_reviewer_event_order_seq'::pg_catalog.regclass
    );
    NEW.occurred_at := pg_catalog.clock_timestamp();
  ELSIF TG_TABLE_NAME = 'historical_reconciliation_batches' THEN
    SELECT u.role, u.parish_id, p.status
      INTO actor_role, reviewer_parish, parish_status
    FROM public.users u
    LEFT JOIN public.parishes p ON p.id = u.parish_id
    WHERE u.id = NEW.created_by_reviewer_user_id;
    IF (actor_role IS DISTINCT FROM 'admin' AND actor_role IS DISTINCT FROM 'user')
       OR reviewer_parish IS DISTINCT FROM NEW.parish_id
       OR parish_status IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'A parish member must create the reconciliation batch';
    END IF;
    -- Creator eligibility is parish membership only. A separately designated
    -- coordinator sponsors the batch, and the reviewer is assigned later.
    NEW.created_at := pg_catalog.clock_timestamp();
  ELSIF TG_TABLE_NAME = 'historical_reconciliation_batch_approvals' THEN
    NEW.approved_at := pg_catalog.clock_timestamp();
    SELECT b.created_by_reviewer_user_id INTO creator
      FROM public.historical_reconciliation_batches b
      WHERE b.batch_id = NEW.batch_id AND b.batch_version = NEW.batch_version
      FOR UPDATE;
    IF creator IS NULL THEN
      RAISE EXCEPTION 'Batch approval requires an existing batch';
    END IF;
    SELECT role, parish_id INTO actor_role, actor_parish
    FROM public.users WHERE id = NEW.approved_by_user_id;
    IF actor_role IS DISTINCT FROM 'platform_operator' OR actor_parish IS NOT NULL THEN
      RAISE EXCEPTION 'Batch approval requires a platform operator';
    END IF;
    IF creator = NEW.approved_by_user_id OR EXISTS (
      SELECT 1 FROM public.historical_reconciliation_decisions d
      WHERE d.batch_id = NEW.batch_id AND d.batch_version = NEW.batch_version
        AND d.reviewer_user_id = NEW.approved_by_user_id
    ) THEN
      RAISE EXCEPTION 'A reviewer cannot approve their own reconciliation batch';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.historical_reconciliation_batch_events e
      WHERE e.batch_id = NEW.batch_id AND e.batch_version = NEW.batch_version
        AND e.event_type = 'frozen' AND e.occurred_at <= NEW.approved_at
    ) OR EXISTS (
      SELECT 1 FROM public.historical_reconciliation_batch_events e
      WHERE e.batch_id = NEW.batch_id AND e.batch_version = NEW.batch_version
        AND e.event_type IN ('closed', 'cancelled')
    ) THEN
      RAISE EXCEPTION 'Only a frozen reconciliation batch can be approved';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_historical_reconciliation_reviewer_authority
  BEFORE INSERT ON public.historical_reconciliation_reviewer_events
  FOR EACH ROW EXECUTE FUNCTION public.validate_historical_reconciliation_authority();
CREATE TRIGGER trg_historical_reconciliation_batch_approval_authority
  BEFORE INSERT ON public.historical_reconciliation_batch_approvals
  FOR EACH ROW EXECUTE FUNCTION public.validate_historical_reconciliation_authority();
CREATE TRIGGER trg_historical_reconciliation_batch_creator_authority
  BEFORE INSERT ON public.historical_reconciliation_batches
  FOR EACH ROW EXECUTE FUNCTION public.validate_historical_reconciliation_authority();

CREATE FUNCTION public.validate_historical_reconciliation_application_proof()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  decision_value VARCHAR(20);
  decision_target UUID;
  decision_hash BYTEA;
  decision_type TEXT;
  current_type TEXT;
  current_link UUID;
  actor_role TEXT;
  actor_parish UUID;
  batch_creator UUID;
  batch_approver UUID;
BEGIN
  IF TG_RELID <> 'public.historical_reconciliation_application_proofs'::pg_catalog.regclass
     OR TG_OP <> 'INSERT' OR TG_WHEN <> 'BEFORE' OR TG_LEVEL <> 'ROW'
     OR TG_NAME <> 'trg_historical_reconciliation_proof_validate' THEN
    RAISE EXCEPTION 'Invalid reconciliation proof trigger origin';
  END IF;

  SELECT d.decision, d.target_mass_type_id, d.snapshot_sha256, d.original_type
    INTO decision_value, decision_target, decision_hash, decision_type
  FROM public.historical_reconciliation_decisions d
  WHERE d.decision_id = NEW.decision_id
    AND d.batch_id = NEW.batch_id AND d.batch_version = NEW.batch_version
    AND d.entry_id = NEW.entry_id AND d.parish_id = NEW.parish_id;
  IF NOT FOUND OR decision_hash IS DISTINCT FROM NEW.snapshot_sha256 THEN
    RAISE EXCEPTION 'Application proof does not match its approved decision';
  END IF;
  IF (decision_value = 'link' AND
      (NEW.outcome IS DISTINCT FROM 'linked' OR NEW.applied_mass_type_id IS DISTINCT FROM decision_target))
     OR (decision_value = 'remain_unlinked' AND
      (NEW.outcome IS DISTINCT FROM 'left_unlinked' OR NEW.applied_mass_type_id IS NOT NULL)) THEN
    RAISE EXCEPTION 'Application proof outcome differs from its approved decision';
  END IF;
  IF NOT EXISTS (
       SELECT 1 FROM public.historical_reconciliation_batch_events e
       WHERE e.batch_id = NEW.batch_id AND e.batch_version = NEW.batch_version
         AND e.event_type = 'frozen'
     ) OR NOT EXISTS (
       SELECT 1 FROM public.historical_reconciliation_batch_approvals a
       WHERE a.batch_id = NEW.batch_id AND a.batch_version = NEW.batch_version
     ) OR EXISTS (
       SELECT 1 FROM public.historical_reconciliation_batch_events e
       WHERE e.batch_id = NEW.batch_id AND e.batch_version = NEW.batch_version
         AND e.event_type IN ('closed', 'cancelled')
     ) THEN
    RAISE EXCEPTION 'Application proof requires a frozen, approved, open batch';
  END IF;

  SELECT e.type, e.mass_type_id INTO current_type, current_link
  FROM public.entries e
  WHERE e.id = NEW.entry_id AND e.parish_id = NEW.parish_id
  FOR UPDATE;
  IF NOT FOUND
     OR decision_type IS DISTINCT FROM current_type
     OR public.historical_entry_type_snapshot_hash(current_type) IS DISTINCT FROM NEW.snapshot_sha256
     OR (NEW.outcome = 'linked' AND current_link IS DISTINCT FROM NEW.applied_mass_type_id)
     OR (NEW.outcome = 'left_unlinked' AND current_link IS NOT NULL) THEN
    RAISE EXCEPTION 'Current entry state does not prove the reconciliation outcome';
  END IF;

  SELECT role, parish_id INTO actor_role, actor_parish
  FROM public.users WHERE id = NEW.applied_by_user_id;
  SELECT b.created_by_reviewer_user_id INTO batch_creator
  FROM public.historical_reconciliation_batches b
  WHERE b.batch_id = NEW.batch_id AND b.batch_version = NEW.batch_version;
  SELECT a.approved_by_user_id INTO batch_approver
  FROM public.historical_reconciliation_batch_approvals a
  WHERE a.batch_id = NEW.batch_id AND a.batch_version = NEW.batch_version;
  IF actor_role IS DISTINCT FROM 'platform_operator' OR actor_parish IS NOT NULL
     OR NEW.applied_by_user_id IS NOT DISTINCT FROM batch_creator
     OR NEW.applied_by_user_id IS NOT DISTINCT FROM batch_approver
     OR EXISTS (
       SELECT 1 FROM public.historical_reconciliation_decisions d
       WHERE d.batch_id = NEW.batch_id AND d.batch_version = NEW.batch_version
         AND d.reviewer_user_id = NEW.applied_by_user_id
     ) THEN
    RAISE EXCEPTION 'Application proof requires a platform operator';
  END IF;
  NEW.proved_at := pg_catalog.clock_timestamp();
  RETURN NEW;
END;
$$;

CREATE FUNCTION public.create_historical_reconciliation_progress_from_proof()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF TG_RELID <> 'public.historical_reconciliation_application_proofs'::pg_catalog.regclass
     OR TG_OP <> 'INSERT' OR TG_WHEN <> 'AFTER' OR TG_LEVEL <> 'ROW'
     OR TG_NAME <> 'trg_historical_reconciliation_proof_creates_progress' THEN
    RAISE EXCEPTION 'Invalid reconciliation progress-creation trigger origin';
  END IF;
  INSERT INTO public.historical_reconciliation_application_progress (
    batch_id, batch_version, decision_id, entry_id, parish_id, outcome,
    applied_mass_type_id, snapshot_sha256, applied_by_user_id
  ) VALUES (
    NEW.batch_id, NEW.batch_version, NEW.decision_id, NEW.entry_id, NEW.parish_id,
    NEW.outcome, NEW.applied_mass_type_id, NEW.snapshot_sha256, NEW.applied_by_user_id
  );
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_historical_reconciliation_proof_validate
  BEFORE INSERT ON public.historical_reconciliation_application_proofs
  FOR EACH ROW EXECUTE FUNCTION public.validate_historical_reconciliation_application_proof();
CREATE TRIGGER trg_historical_reconciliation_proof_creates_progress
  AFTER INSERT ON public.historical_reconciliation_application_proofs
  FOR EACH ROW EXECUTE FUNCTION public.create_historical_reconciliation_progress_from_proof();

CREATE FUNCTION public.validate_historical_reconciliation_decision()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  batch_parish UUID;
  entry_type TEXT;
  entry_link UUID;
  designation_action TEXT;
  reviewer_role TEXT;
  reviewer_parish UUID;
  parish_status TEXT;
BEGIN
  IF TG_RELID <> 'public.historical_reconciliation_decisions'::pg_catalog.regclass
     OR TG_OP <> 'INSERT' OR TG_WHEN <> 'BEFORE' OR TG_LEVEL <> 'ROW'
     OR TG_NAME <> 'trg_historical_reconciliation_decision_validate' THEN
    RAISE EXCEPTION 'Invalid reconciliation decision trigger origin';
  END IF;
  SELECT b.parish_id INTO batch_parish
  FROM public.historical_reconciliation_batches b
  WHERE b.batch_id = NEW.batch_id AND b.batch_version = NEW.batch_version
  FOR UPDATE;
  IF batch_parish IS NULL OR batch_parish IS DISTINCT FROM NEW.parish_id THEN
    RAISE EXCEPTION 'Decision parish must match its reconciliation batch';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.historical_reconciliation_batch_events e
    WHERE e.batch_id = NEW.batch_id AND e.batch_version = NEW.batch_version
      AND e.event_type = 'frozen'
  ) THEN
    RAISE EXCEPTION 'Frozen reconciliation decisions are immutable';
  END IF;

  SELECT e.type, e.mass_type_id INTO entry_type, entry_link
  FROM public.entries e
  WHERE e.id = NEW.entry_id AND e.parish_id = NEW.parish_id
  FOR UPDATE;
  IF NOT FOUND OR entry_link IS NOT NULL THEN
    RAISE EXCEPTION 'Only an existing unlinked entry in the approved parish may be reviewed';
  END IF;
  IF entry_type IS DISTINCT FROM NEW.original_type
     OR public.historical_entry_type_snapshot_hash(entry_type) IS DISTINCT FROM NEW.snapshot_sha256 THEN
    RAISE EXCEPTION 'Historical entry snapshot changed before decision recording';
  END IF;

  SELECT u.role, u.parish_id, p.status
    INTO reviewer_role, reviewer_parish, parish_status
  FROM public.users u
  LEFT JOIN public.parishes p ON p.id = u.parish_id
  WHERE u.id = NEW.reviewer_user_id;
  IF (reviewer_role IS DISTINCT FROM 'admin' AND reviewer_role IS DISTINCT FROM 'user')
     OR reviewer_parish IS DISTINCT FROM NEW.parish_id
     OR parish_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'Only a parish member may review a reconciliation decision';
  END IF;
  NEW.reviewed_at := pg_catalog.clock_timestamp();

  SELECT e.action INTO designation_action
  FROM public.historical_reconciliation_reviewer_events e
  WHERE e.reviewer_user_id = NEW.reviewer_user_id
    AND e.parish_id = NEW.parish_id
  ORDER BY e.event_order DESC
  LIMIT 1;
  IF designation_action IS DISTINCT FROM 'designated' THEN
    RAISE EXCEPTION 'Decision reviewer is not designated for this parish and time';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_historical_reconciliation_decision_validate
  BEFORE INSERT ON public.historical_reconciliation_decisions
  FOR EACH ROW EXECUTE FUNCTION public.validate_historical_reconciliation_decision();

CREATE FUNCTION public.validate_historical_reconciliation_batch_event()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  batch_parish UUID;
  actor_role TEXT;
  actor_parish UUID;
  actor_parish_status TEXT;
  batch_creator UUID;
  batch_approver UUID;
BEGIN
  IF TG_RELID <> 'public.historical_reconciliation_batch_events'::pg_catalog.regclass
     OR TG_OP <> 'INSERT' OR TG_WHEN <> 'BEFORE' OR TG_LEVEL <> 'ROW'
     OR TG_NAME <> 'trg_historical_reconciliation_batch_event_validate' THEN
    RAISE EXCEPTION 'Invalid reconciliation batch-event trigger origin';
  END IF;
  SELECT b.parish_id INTO batch_parish
  FROM public.historical_reconciliation_batches b
  WHERE b.batch_id = NEW.batch_id AND b.batch_version = NEW.batch_version
  FOR UPDATE;
  IF batch_parish IS NULL THEN
    RAISE EXCEPTION 'Batch event requires an existing batch';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.historical_reconciliation_batch_events e
    WHERE e.batch_id = NEW.batch_id AND e.batch_version = NEW.batch_version
      AND e.event_type IN ('closed', 'cancelled')
  ) THEN
    RAISE EXCEPTION 'Closed or cancelled batch cannot accept lifecycle events';
  END IF;
  IF NEW.event_type = 'frozen' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.historical_reconciliation_decisions d
      WHERE d.batch_id = NEW.batch_id AND d.batch_version = NEW.batch_version
    ) THEN
      RAISE EXCEPTION 'An empty reconciliation batch cannot be frozen';
    END IF;
    SELECT u.role, u.parish_id, p.status
      INTO actor_role, actor_parish, actor_parish_status
    FROM public.users u
    LEFT JOIN public.parishes p ON p.id = u.parish_id
    WHERE u.id = NEW.actor_user_id;
    IF (actor_role IS DISTINCT FROM 'admin' AND actor_role IS DISTINCT FROM 'user')
       OR actor_parish IS DISTINCT FROM batch_parish
       OR actor_parish_status IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'Only a parish member may freeze the batch';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.historical_reconciliation_reviewer_events r
      WHERE r.reviewer_user_id = NEW.actor_user_id AND r.parish_id = batch_parish
        AND r.action = 'designated'
        AND r.event_order = (
          SELECT pg_catalog.max(latest.event_order)
          FROM public.historical_reconciliation_reviewer_events latest
          WHERE latest.reviewer_user_id = r.reviewer_user_id
            AND latest.parish_id = r.parish_id
        )
        AND r.action = 'designated'
    ) THEN
      RAISE EXCEPTION 'Only a designated parish reviewer may freeze the batch';
    END IF;
  ELSE
    SELECT role, parish_id INTO actor_role, actor_parish
    FROM public.users WHERE id = NEW.actor_user_id;
    IF actor_role IS DISTINCT FROM 'platform_operator' OR actor_parish IS NOT NULL THEN
      RAISE EXCEPTION 'Only a platform operator may close or cancel a batch';
    END IF;
    IF NEW.event_type = 'closed' THEN
      SELECT b.created_by_reviewer_user_id INTO batch_creator
      FROM public.historical_reconciliation_batches b
      WHERE b.batch_id = NEW.batch_id AND b.batch_version = NEW.batch_version;
      SELECT a.approved_by_user_id INTO batch_approver
      FROM public.historical_reconciliation_batch_approvals a
      WHERE a.batch_id = NEW.batch_id AND a.batch_version = NEW.batch_version;
      IF batch_approver IS NULL THEN
        RAISE EXCEPTION 'A batch can close only after platform-operator approval';
      END IF;
      IF NEW.actor_user_id IS NOT DISTINCT FROM batch_creator
         OR NEW.actor_user_id IS NOT DISTINCT FROM batch_approver
         OR EXISTS (
           SELECT 1 FROM public.historical_reconciliation_decisions d
           WHERE d.batch_id = NEW.batch_id AND d.batch_version = NEW.batch_version
             AND d.reviewer_user_id = NEW.actor_user_id
         ) THEN
        RAISE EXCEPTION 'Batch closer must be separate from the creator, reviewer, and approver';
      END IF;

      -- Remain-unlinked decisions are proven at close, in this same transaction.
      INSERT INTO public.historical_reconciliation_application_proofs (
        batch_id, batch_version, decision_id, entry_id, parish_id, outcome,
        applied_mass_type_id, snapshot_sha256, applied_by_user_id
      )
      SELECT d.batch_id, d.batch_version, d.decision_id, d.entry_id, d.parish_id,
             'left_unlinked', NULL, d.snapshot_sha256, NEW.actor_user_id
      FROM public.historical_reconciliation_decisions d
      WHERE d.batch_id = NEW.batch_id AND d.batch_version = NEW.batch_version
        AND d.decision = 'remain_unlinked'
        AND NOT EXISTS (
          SELECT 1 FROM public.historical_reconciliation_application_progress p
          WHERE p.batch_id = d.batch_id AND p.batch_version = d.batch_version
            AND p.decision_id = d.decision_id
        );

      IF EXISTS (
        SELECT 1 FROM public.historical_reconciliation_decisions d
        WHERE d.batch_id = NEW.batch_id AND d.batch_version = NEW.batch_version
          AND NOT EXISTS (
            SELECT 1 FROM public.historical_reconciliation_application_progress p
            WHERE p.batch_id = d.batch_id AND p.batch_version = d.batch_version
              AND p.decision_id = d.decision_id
          )
      ) THEN
        RAISE EXCEPTION 'A batch can close only after every decision has verified progress';
      END IF;
    END IF;
    IF NEW.event_type = 'cancelled' AND EXISTS (
      SELECT 1 FROM public.historical_reconciliation_application_progress p
      WHERE p.batch_id = NEW.batch_id AND p.batch_version = NEW.batch_version
    ) THEN
      RAISE EXCEPTION 'A partially applied batch cannot be cancelled';
    END IF;
  END IF;
  NEW.occurred_at := pg_catalog.clock_timestamp();
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_historical_reconciliation_batch_event_validate
  BEFORE INSERT ON public.historical_reconciliation_batch_events
  FOR EACH ROW EXECUTE FUNCTION public.validate_historical_reconciliation_batch_event();

CREATE FUNCTION public.validate_historical_reconciliation_progress()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  batch_exists BOOLEAN;
  expected_decision VARCHAR(20);
  expected_target UUID;
  expected_hash BYTEA;
  current_type TEXT;
  current_link UUID;
  actor_role TEXT;
  actor_parish UUID;
BEGIN
  IF TG_RELID <> 'public.historical_reconciliation_application_progress'::pg_catalog.regclass
     OR TG_OP <> 'INSERT' OR TG_WHEN <> 'BEFORE' OR TG_LEVEL <> 'ROW'
     OR TG_NAME <> 'trg_historical_reconciliation_progress_validate'
     OR pg_catalog.pg_trigger_depth() < 2 THEN
    RAISE EXCEPTION 'Invalid reconciliation progress trigger origin';
  END IF;

  SELECT TRUE INTO batch_exists
  FROM public.historical_reconciliation_batches b
  WHERE b.batch_id = NEW.batch_id AND b.batch_version = NEW.batch_version
  FOR UPDATE;
  IF batch_exists IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'Application progress requires an existing batch';
  END IF;

  SELECT d.decision, d.target_mass_type_id, d.snapshot_sha256
    INTO expected_decision, expected_target, expected_hash
  FROM public.historical_reconciliation_decisions d
  WHERE d.decision_id = NEW.decision_id
    AND d.batch_id = NEW.batch_id AND d.batch_version = NEW.batch_version
    AND d.entry_id = NEW.entry_id AND d.parish_id = NEW.parish_id;
  IF NOT FOUND OR expected_hash IS DISTINCT FROM NEW.snapshot_sha256
     OR (expected_decision = 'link' AND
         (NEW.outcome IS DISTINCT FROM 'linked' OR NEW.applied_mass_type_id IS DISTINCT FROM expected_target))
     OR (expected_decision = 'remain_unlinked' AND
         (NEW.outcome IS DISTINCT FROM 'left_unlinked' OR NEW.applied_mass_type_id IS NOT NULL)) THEN
    RAISE EXCEPTION 'Application progress does not match its approved decision';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.historical_reconciliation_application_proofs proof
    WHERE proof.batch_id = NEW.batch_id AND proof.batch_version = NEW.batch_version
      AND proof.entry_id = NEW.entry_id AND proof.decision_id = NEW.decision_id
      AND proof.parish_id = NEW.parish_id
      AND proof.outcome = NEW.outcome
      AND proof.applied_mass_type_id IS NOT DISTINCT FROM NEW.applied_mass_type_id
      AND proof.snapshot_sha256 = NEW.snapshot_sha256
      AND proof.applied_by_user_id = NEW.applied_by_user_id
  ) THEN
    RAISE EXCEPTION 'Application progress lacks matching database-generated proof';
  END IF;
  IF NOT EXISTS (
       SELECT 1 FROM public.historical_reconciliation_batch_events e
       WHERE e.batch_id = NEW.batch_id AND e.batch_version = NEW.batch_version
         AND e.event_type = 'frozen'
     ) OR NOT EXISTS (
       SELECT 1 FROM public.historical_reconciliation_batch_approvals a
       WHERE a.batch_id = NEW.batch_id AND a.batch_version = NEW.batch_version
     ) OR EXISTS (
       SELECT 1 FROM public.historical_reconciliation_batch_events e
       WHERE e.batch_id = NEW.batch_id AND e.batch_version = NEW.batch_version
         AND e.event_type IN ('closed', 'cancelled')
     ) THEN
    RAISE EXCEPTION 'Application progress requires a frozen, approved, open batch';
  END IF;

  SELECT e.type, e.mass_type_id INTO current_type, current_link
  FROM public.entries e
  WHERE e.id = NEW.entry_id AND e.parish_id = NEW.parish_id
  FOR UPDATE;
  IF NOT FOUND
     OR public.historical_entry_type_snapshot_hash(current_type) IS DISTINCT FROM NEW.snapshot_sha256
     OR (NEW.outcome = 'linked' AND current_link IS DISTINCT FROM NEW.applied_mass_type_id)
     OR (NEW.outcome = 'left_unlinked' AND current_link IS NOT NULL) THEN
    RAISE EXCEPTION 'Entry state does not match the recorded reconciliation outcome';
  END IF;

  SELECT role, parish_id INTO actor_role, actor_parish
  FROM public.users WHERE id = NEW.applied_by_user_id;
  IF actor_role IS DISTINCT FROM 'platform_operator' OR actor_parish IS NOT NULL
     OR EXISTS (
       SELECT 1 FROM public.historical_reconciliation_batches b
       WHERE b.batch_id = NEW.batch_id AND b.batch_version = NEW.batch_version
         AND b.created_by_reviewer_user_id = NEW.applied_by_user_id
     ) OR EXISTS (
       SELECT 1 FROM public.historical_reconciliation_batch_approvals a
       WHERE a.batch_id = NEW.batch_id AND a.batch_version = NEW.batch_version
         AND a.approved_by_user_id = NEW.applied_by_user_id
     ) OR EXISTS (
       SELECT 1 FROM public.historical_reconciliation_decisions d
       WHERE d.batch_id = NEW.batch_id AND d.batch_version = NEW.batch_version
         AND d.reviewer_user_id = NEW.applied_by_user_id
     ) THEN
    RAISE EXCEPTION 'Applying a reconciliation batch requires a platform operator';
  END IF;
  NEW.applied_at := pg_catalog.clock_timestamp();
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_historical_reconciliation_progress_validate
  BEFORE INSERT ON public.historical_reconciliation_application_progress
  FOR EACH ROW EXECUTE FUNCTION public.validate_historical_reconciliation_progress();

-- This helper accepts an actor UUID only across the protected dedicated-worker
-- boundary. PostgreSQL does not validate the HTTP bearer token; the worker must
-- derive this UUID from its independently verified bearer/session context.
CREATE FUNCTION public.historical_reconciliation_actor_authorized(
  p_actor_user_id UUID,
  p_parish_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  actor_role TEXT;
  actor_parish UUID;
  parish_status TEXT;
  latest_designation TEXT;
BEGIN
  IF p_actor_user_id IS NULL OR p_parish_id IS NULL THEN
    RETURN FALSE;
  END IF;

  SELECT p.status INTO parish_status
  FROM public.parishes p
  WHERE p.id = p_parish_id
  FOR SHARE;
  IF parish_status IS DISTINCT FROM 'active' THEN
    RETURN FALSE;
  END IF;

  SELECT u.role, u.parish_id INTO actor_role, actor_parish
  FROM public.users u
  WHERE u.id = p_actor_user_id;
  IF NOT FOUND THEN
    RETURN FALSE;
  END IF;

  IF actor_role = 'platform_operator' THEN
    RETURN actor_parish IS NULL;
  END IF;
  IF actor_role IS DISTINCT FROM 'admin' AND actor_role IS DISTINCT FROM 'user' THEN
    RETURN FALSE;
  END IF;
  IF actor_parish IS DISTINCT FROM p_parish_id THEN
    RETURN FALSE;
  END IF;

  SELECT r.action INTO latest_designation
  FROM public.historical_reconciliation_reviewer_events r
  WHERE r.reviewer_user_id = p_actor_user_id AND r.parish_id = p_parish_id
  ORDER BY r.event_order DESC
  LIMIT 1;
  RETURN COALESCE(latest_designation = 'designated', FALSE);
END;
$$;

-- Inventory is read-only, parish-scoped, and keyset-paginated by immutable
-- entry UUID. This reports unlinked candidates only; the inventory itself never
-- selects an entry. A later explicit ledger decision is required before apply.
CREATE FUNCTION public.get_historical_entry_inventory_page(
  p_actor_user_id UUID,
  p_parish_id UUID,
  p_after_entry_id UUID,
  p_page_size INTEGER
)
RETURNS TABLE (
  entry_id UUID,
  parish_id UUID,
  year INTEGER,
  month INTEGER,
  entry_date DATE,
  created_at TIMESTAMPTZ,
  mass_type_id UUID,
  mass_type_name TEXT,
  historical_type TEXT,
  snapshot_sha256 BYTEA,
  is_linked BOOLEAN,
  is_unlinked_candidate BOOLEAN
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF p_page_size IS NULL OR p_page_size < 1 OR p_page_size > 100 THEN
    RAISE EXCEPTION 'Inventory page size must be between 1 and 100'
      USING ERRCODE = '22023';
  END IF;
  IF NOT public.historical_reconciliation_actor_authorized(p_actor_user_id, p_parish_id) THEN
    RAISE EXCEPTION 'Actor is not authorized for this parish inventory'
      USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT e.id, e.parish_id, e.year, e.month, e.date, e.created_at,
         e.mass_type_id, mt.name::TEXT, e.type::TEXT,
         public.historical_entry_type_snapshot_hash(e.type::TEXT),
         e.mass_type_id IS NOT NULL, e.mass_type_id IS NULL
  FROM public.entries e
  LEFT JOIN public.mass_types mt
    ON mt.id = e.mass_type_id AND mt.parish_id = e.parish_id
  WHERE e.parish_id = p_parish_id
    AND (p_after_entry_id IS NULL OR e.id > p_after_entry_id)
  ORDER BY e.id
  LIMIT p_page_size;
END;
$$;

-- A separate keyset page exposes only the current parish's canonical catalogue
-- values needed for review; it does not confer authority to mutate the catalogue.
CREATE FUNCTION public.get_historical_reconciliation_mass_type_catalogue_page(
  p_actor_user_id UUID,
  p_parish_id UUID,
  p_after_mass_type_id UUID,
  p_page_size INTEGER
)
RETURNS TABLE (mass_type_id UUID, name TEXT, is_default BOOLEAN)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF p_page_size IS NULL OR p_page_size < 1 OR p_page_size > 100 THEN
    RAISE EXCEPTION 'Mass Type catalogue page size must be between 1 and 100'
      USING ERRCODE = '22023';
  END IF;
  IF NOT public.historical_reconciliation_actor_authorized(p_actor_user_id, p_parish_id) THEN
    RAISE EXCEPTION 'Actor is not authorized for this parish Mass Type catalogue'
      USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT mt.id, mt.name::TEXT, mt.is_default
  FROM public.mass_types mt
  WHERE mt.parish_id = p_parish_id
    AND (p_after_mass_type_id IS NULL OR mt.id > p_after_mass_type_id)
  ORDER BY mt.id
  LIMIT p_page_size;
END;
$$;

-- Audit metadata only. This does not store export bytes or provide a download
-- mechanism; encrypted KMS-backed artifact storage remains separately gated.
CREATE FUNCTION public.record_historical_reconciliation_export_audit_event(
  p_actor_user_id UUID,
  p_parish_id UUID,
  p_artifact_id UUID,
  p_artifact_sha256 BYTEA,
  p_action TEXT,
  p_outcome TEXT
)
RETURNS TABLE (event_id UUID, occurred_at TIMESTAMPTZ)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  created_event_exists BOOLEAN;
  deletion_succeeded BOOLEAN;
BEGIN
  IF p_artifact_id IS NULL OR p_artifact_sha256 IS NULL
     OR pg_catalog.octet_length(p_artifact_sha256) <> 32
     OR p_action IS NULL OR p_action NOT IN ('created', 'accessed', 'deleted')
     OR p_outcome IS NULL OR p_outcome NOT IN ('success', 'failure') THEN
    RAISE EXCEPTION 'Invalid reconciliation export audit event'
      USING ERRCODE = '22023';
  END IF;
  IF NOT public.historical_reconciliation_actor_authorized(p_actor_user_id, p_parish_id) THEN
    RAISE EXCEPTION 'Actor is not authorized for this parish export audit event'
      USING ERRCODE = '42501';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('mass-register-reconciliation-export:' || p_artifact_id::TEXT, 0)
  );

  SELECT EXISTS (
    SELECT 1 FROM public.historical_reconciliation_export_audit_events e
    WHERE e.artifact_id = p_artifact_id AND e.parish_id = p_parish_id
      AND e.artifact_sha256 = p_artifact_sha256
      AND e.action = 'created' AND e.outcome = 'success'
  ) INTO created_event_exists;
  SELECT EXISTS (
    SELECT 1 FROM public.historical_reconciliation_export_audit_events e
    WHERE e.artifact_id = p_artifact_id AND e.parish_id = p_parish_id
      AND e.action = 'deleted' AND e.outcome = 'success'
  ) INTO deletion_succeeded;

  IF (p_action = 'created' AND EXISTS (
        SELECT 1 FROM public.historical_reconciliation_export_audit_events e
        WHERE e.artifact_id = p_artifact_id
      )) OR (p_action <> 'created' AND NOT created_event_exists)
     OR (p_action <> 'created' AND EXISTS (
        SELECT 1 FROM public.historical_reconciliation_export_audit_events e
        WHERE e.artifact_id = p_artifact_id
          AND (e.parish_id <> p_parish_id OR e.artifact_sha256 <> p_artifact_sha256)
       )) OR deletion_succeeded THEN
    RAISE EXCEPTION 'Export audit event is inconsistent with artifact lifecycle'
      USING ERRCODE = '23514';
  END IF;

  RETURN QUERY
  INSERT INTO public.historical_reconciliation_export_audit_events AS audit (
    artifact_id, artifact_sha256, actor_user_id, parish_id, action, outcome
  ) VALUES (
    p_artifact_id, p_artifact_sha256, p_actor_user_id, p_parish_id, p_action, p_outcome
  ) RETURNING audit.event_id, audit.occurred_at;
END;
$$;

-- Identity writes are admitted only through narrowly granted definer functions.
-- Their private proof is bound to the current backend and transaction, consumed
-- once by an exact relation/operation trigger, and checked by a deferred
-- constraint trigger before commit. No session GUC participates in authority.
CREATE TABLE public.identity_mutation_proofs (
  proof_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  transaction_id pg_catalog.xid8 NOT NULL,
  backend_pid INTEGER NOT NULL,
  target_relation OID NOT NULL,
  target_operation TEXT NOT NULL CHECK (target_operation IN ('INSERT', 'UPDATE')),
  target_id UUID NOT NULL,
  consumed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  CHECK (pg_catalog.isfinite(created_at)),
  CHECK (consumed_at IS NULL OR pg_catalog.isfinite(consumed_at))
);

CREATE UNIQUE INDEX identity_mutation_proofs_one_pending_idx
  ON public.identity_mutation_proofs
     (transaction_id, backend_pid, target_relation, target_operation, target_id)
  WHERE consumed_at IS NULL;

CREATE FUNCTION public.issue_identity_mutation_proof(
  p_target_relation OID, p_target_operation TEXT, p_target_id UUID
)
RETURNS BIGINT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE v_proof_id BIGINT;
BEGIN
  IF p_target_id IS NULL OR NOT (
    (p_target_relation = 'public.users'::pg_catalog.regclass AND p_target_operation = 'INSERT') OR
    (p_target_relation = 'public.parishes'::pg_catalog.regclass AND p_target_operation IN ('INSERT','UPDATE')) OR
    (p_target_relation = 'public.refresh_tokens'::pg_catalog.regclass AND p_target_operation IN ('INSERT','UPDATE')) OR
    (p_target_relation = 'public.invitations'::pg_catalog.regclass AND p_target_operation IN ('INSERT','UPDATE'))
  ) THEN
    RAISE EXCEPTION 'Invalid protected identity mutation proof request' USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.identity_mutation_proofs
    (transaction_id, backend_pid, target_relation, target_operation, target_id)
  VALUES (pg_catalog.pg_current_xact_id(), pg_catalog.pg_backend_pid(),
          p_target_relation, p_target_operation, p_target_id)
  RETURNING proof_id INTO v_proof_id;
  RETURN v_proof_id;
END;
$$;

CREATE FUNCTION public.consume_identity_mutation_proof()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE v_target_id UUID; v_proof_id BIGINT;
BEGIN
  IF TG_LEVEL <> 'ROW' OR TG_WHEN <> 'BEFORE' OR TG_TABLE_SCHEMA <> 'public' OR NOT (
    (TG_RELID = 'public.users'::pg_catalog.regclass AND TG_OP = 'INSERT' AND TG_NAME = 'trg_users_identity_boundary') OR
    (TG_RELID = 'public.parishes'::pg_catalog.regclass AND TG_OP IN ('INSERT','UPDATE') AND TG_NAME = 'trg_parishes_identity_boundary') OR
    (TG_RELID = 'public.refresh_tokens'::pg_catalog.regclass AND TG_OP IN ('INSERT','UPDATE') AND TG_NAME = 'trg_refresh_tokens_identity_boundary') OR
    (TG_RELID = 'public.invitations'::pg_catalog.regclass AND TG_OP IN ('INSERT','UPDATE') AND TG_NAME = 'trg_invitations_identity_boundary')
  ) THEN
    RAISE EXCEPTION 'Invalid identity trigger origin' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'INSERT' THEN
    v_target_id := NEW.id;
  ELSE
    IF NEW.id IS DISTINCT FROM OLD.id THEN
      RAISE EXCEPTION 'Identity primary keys cannot be changed' USING ERRCODE = '42501';
    END IF;
    v_target_id := OLD.id;
  END IF;
  SELECT p.proof_id INTO v_proof_id
  FROM public.identity_mutation_proofs p
  WHERE p.transaction_id = pg_catalog.pg_current_xact_id()
    AND p.backend_pid = pg_catalog.pg_backend_pid()
    AND p.target_relation = TG_RELID
    AND p.target_operation = TG_OP
    AND p.target_id = v_target_id
    AND p.consumed_at IS NULL
  ORDER BY p.proof_id
  LIMIT 1
  FOR UPDATE;
  IF v_proof_id IS NULL THEN
    RAISE EXCEPTION 'Identity mutation lacks a transaction-bound authorization proof' USING ERRCODE = '42501';
  END IF;
  UPDATE public.identity_mutation_proofs
  SET consumed_at = pg_catalog.clock_timestamp()
  WHERE proof_id = v_proof_id AND consumed_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Identity mutation proof was already consumed' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'INSERT' THEN RETURN NEW; END IF;
  RETURN NEW;
END;
$$;

CREATE FUNCTION public.assert_identity_mutation_proof_consumed()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF TG_RELID <> 'public.identity_mutation_proofs'::pg_catalog.regclass
     OR TG_OP <> 'INSERT' OR TG_WHEN <> 'AFTER' OR TG_LEVEL <> 'ROW'
     OR TG_NAME <> 'trg_identity_mutation_proofs_commit_check' THEN
    RAISE EXCEPTION 'Invalid deferred identity-proof trigger origin' USING ERRCODE = '42501';
  END IF;
  IF NEW.transaction_id <> pg_catalog.pg_current_xact_id()
     OR NEW.backend_pid <> pg_catalog.pg_backend_pid()
     OR NOT EXISTS (
       SELECT 1 FROM public.identity_mutation_proofs p
       WHERE p.proof_id = NEW.proof_id
         AND p.transaction_id = pg_catalog.pg_current_xact_id()
         AND p.backend_pid = pg_catalog.pg_backend_pid()
         AND p.consumed_at IS NOT NULL
     ) THEN
    RAISE EXCEPTION 'Unconsumed or replayed identity proof cannot commit' USING ERRCODE = '23514';
  END IF;
  DELETE FROM public.identity_mutation_proofs p
  WHERE p.proof_id = NEW.proof_id
    AND p.transaction_id = pg_catalog.pg_current_xact_id()
    AND p.backend_pid = pg_catalog.pg_backend_pid()
    AND p.consumed_at IS NOT NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Consumed identity proof could not be retired at transaction end' USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END;
$$;

CREATE TRIGGER trg_users_identity_boundary
  BEFORE INSERT OR UPDATE OR DELETE ON public.users
  FOR EACH ROW EXECUTE FUNCTION public.consume_identity_mutation_proof();
CREATE TRIGGER trg_parishes_identity_boundary
  BEFORE INSERT OR UPDATE OR DELETE ON public.parishes
  FOR EACH ROW EXECUTE FUNCTION public.consume_identity_mutation_proof();
CREATE TRIGGER trg_refresh_tokens_identity_boundary
  BEFORE INSERT OR UPDATE OR DELETE ON public.refresh_tokens
  FOR EACH ROW EXECUTE FUNCTION public.consume_identity_mutation_proof();
CREATE TRIGGER trg_invitations_identity_boundary
  BEFORE INSERT OR UPDATE OR DELETE ON public.invitations
  FOR EACH ROW EXECUTE FUNCTION public.consume_identity_mutation_proof();
CREATE CONSTRAINT TRIGGER trg_identity_mutation_proofs_commit_check
  AFTER INSERT ON public.identity_mutation_proofs
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION public.assert_identity_mutation_proof_consumed();

-- The caller already owns the exclusive identity gate, which stabilizes role
-- and membership state without requiring UPDATE privilege on users. This helper
-- locks sorted parish rows and then the exact session row. It is internal to
-- owner-controlled definer functions and is never executable by API or worker.
CREATE FUNCTION public.lock_identity_actor(
  p_actor_user_id UUID, p_actor_session_id UUID, p_target_parish_id UUID,
  p_require_session BOOLEAN DEFAULT TRUE, p_require_active_target BOOLEAN DEFAULT TRUE
)
RETURNS TABLE(actor_role TEXT, actor_parish_id UUID)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE v_role TEXT; v_parish UUID; v_lock_parish UUID; v_status TEXT; v_session UUID;
BEGIN
  SELECT u.role::TEXT, u.parish_id INTO v_role, v_parish
  FROM public.users u WHERE u.id = p_actor_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Actor is unavailable' USING ERRCODE = '42501'; END IF;

  FOR v_lock_parish IN
    SELECT DISTINCT x.parish_id
    FROM unnest(ARRAY[v_parish, p_target_parish_id]) AS x(parish_id)
    WHERE x.parish_id IS NOT NULL ORDER BY x.parish_id
  LOOP
    SELECT p.status INTO v_status FROM public.parishes p
    WHERE p.id = v_lock_parish FOR UPDATE;
    IF NOT FOUND THEN
      IF p_target_parish_id IS NOT NULL AND v_lock_parish = p_target_parish_id THEN
        RAISE EXCEPTION 'PARISH_NOT_FOUND' USING ERRCODE = 'P0104';
      END IF;
      RAISE EXCEPTION 'Parish is unavailable' USING ERRCODE = '42501';
    END IF;
    IF v_lock_parish = v_parish AND v_status <> 'active' THEN
      RAISE EXCEPTION 'Parish is inactive' USING ERRCODE = '42501';
    END IF;
    IF p_require_active_target AND v_lock_parish = p_target_parish_id
       AND v_status <> 'active' THEN
      RAISE EXCEPTION 'Parish is inactive' USING ERRCODE = '42501';
    END IF;
  END LOOP;

  IF p_require_session AND p_actor_session_id IS NULL THEN
    RAISE EXCEPTION 'Verified session is required' USING ERRCODE = '42501';
  END IF;
  IF p_actor_session_id IS NOT NULL THEN
    SELECT rt.id INTO v_session FROM public.refresh_tokens rt
    WHERE rt.id = p_actor_session_id AND rt.user_id = p_actor_user_id
      AND rt.revoked_at IS NULL AND rt.expires_at > pg_catalog.clock_timestamp()
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Verified session is no longer active' USING ERRCODE = '42501'; END IF;
  END IF;
  IF v_role = 'platform_operator' THEN
    IF v_parish IS NOT NULL THEN RAISE EXCEPTION 'Invalid operator membership' USING ERRCODE = '42501'; END IF;
  ELSIF v_role IN ('admin','user') THEN
    IF v_parish IS NULL THEN RAISE EXCEPTION 'Parish membership is unavailable' USING ERRCODE = '42501'; END IF;
  ELSE
    RAISE EXCEPTION 'Actor role is unavailable' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY SELECT v_role, v_parish;
END;
$$;

-- Entry and Mass Type API writers need serialization against identity revocation,
-- without direct UPDATE privilege on identity tables (required by PostgreSQL for
-- SELECT ... FOR SHARE). This owner-controlled wrapper obtains the shared gate,
-- then locks and validates the exact actor, parish, and active session.
CREATE FUNCTION public.protected_lock_entry_actor(
  p_actor_user_id UUID, p_actor_session_id UUID, p_parish_id UUID
)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_role TEXT; v_actor_parish UUID; v_status TEXT; v_session UUID;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock_shared(741205,92008);
  SELECT u.role::TEXT,u.parish_id INTO v_role,v_actor_parish
    FROM public.users u WHERE u.id=p_actor_user_id;
  IF NOT FOUND OR v_role NOT IN ('admin','user') OR v_actor_parish IS DISTINCT FROM p_parish_id THEN
    RAISE EXCEPTION 'Active parish membership is required' USING ERRCODE='42501';
  END IF;
  SELECT p.status INTO v_status FROM public.parishes p WHERE p.id=p_parish_id FOR UPDATE;
  IF NOT FOUND OR v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'Parish is unavailable' USING ERRCODE='42501';
  END IF;
  SELECT rt.id INTO v_session FROM public.refresh_tokens rt
    WHERE rt.id=p_actor_session_id AND rt.user_id=p_actor_user_id
      AND rt.revoked_at IS NULL AND rt.expires_at>pg_catalog.clock_timestamp()
    FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Verified session is no longer active' USING ERRCODE='P0105'; END IF;
  RETURN v_role;
END;
$$;

CREATE FUNCTION public.protected_redeem_registration_invitation(
  p_token_hash CHAR(64), p_name VARCHAR(150), p_email VARCHAR(255), p_password_hash TEXT
)
RETURNS TABLE(id UUID, name VARCHAR, email VARCHAR, role VARCHAR, parish_id UUID,
              invitation_id UUID,
              parish_name VARCHAR, created_at TIMESTAMPTZ, updated_at TIMESTAMPTZ)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_parish UUID; v_invitation UUID; v_role VARCHAR(20); v_expiry TIMESTAMPTZ;
        v_used TIMESTAMPTZ; v_revoked TIMESTAMPTZ; v_user UUID; v_redeemed INTEGER;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$'
     OR p_name IS NULL OR pg_catalog.btrim(p_name) = '' OR p_email IS NULL
     OR p_password_hash IS NULL OR p_password_hash = '' THEN
    RAISE EXCEPTION 'INVITATION_INVALID' USING ERRCODE = 'P0101';
  END IF;
  SELECT i.id, i.parish_id INTO v_invitation, v_parish
  FROM public.invitations i WHERE i.token_hash = p_token_hash;
  IF NOT FOUND THEN RAISE EXCEPTION 'INVITATION_INVALID' USING ERRCODE = 'P0101'; END IF;
  PERFORM 1 FROM public.parishes p WHERE p.id = v_parish AND p.status = 'active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'INVITATION_INVALID' USING ERRCODE = 'P0101'; END IF;
  SELECT i.intended_role, i.expires_at, i.used_at, i.revoked_at
    INTO v_role, v_expiry, v_used, v_revoked
  FROM public.invitations i WHERE i.id = v_invitation AND i.token_hash = p_token_hash FOR UPDATE;
  IF NOT FOUND OR v_used IS NOT NULL OR v_revoked IS NOT NULL
     OR v_expiry <= pg_catalog.clock_timestamp() THEN
    RAISE EXCEPTION 'INVITATION_INVALID' USING ERRCODE = 'P0101';
  END IF;
  v_user := pg_catalog.gen_random_uuid();
  PERFORM public.issue_identity_mutation_proof('public.users'::pg_catalog.regclass, 'INSERT', v_user);
  INSERT INTO public.users (id, name, email, password_hash, role, parish_id)
  VALUES (v_user, p_name, p_email, p_password_hash, v_role, v_parish);
  PERFORM public.issue_identity_mutation_proof('public.invitations'::pg_catalog.regclass, 'UPDATE', v_invitation);
  UPDATE public.invitations SET used_at = pg_catalog.clock_timestamp(), redeemed_user_id = v_user
  WHERE id = v_invitation AND used_at IS NULL AND revoked_at IS NULL
    AND expires_at > pg_catalog.clock_timestamp();
  GET DIAGNOSTICS v_redeemed = ROW_COUNT;
  IF v_redeemed <> 1 THEN RAISE EXCEPTION 'INVITATION_INVALID' USING ERRCODE = 'P0101'; END IF;
  RETURN QUERY SELECT u.id, u.name, u.email, u.role, u.parish_id, v_invitation, p.name,
                      u.created_at, u.updated_at
  FROM public.users u JOIN public.parishes p ON p.id = u.parish_id WHERE u.id = v_user;
END;
$$;

CREATE FUNCTION public.protected_create_auth_session(
  p_user_id UUID, p_token_hash CHAR(64), p_expires_at TIMESTAMPTZ, p_user_agent VARCHAR(255)
)
RETURNS TABLE(session_id UUID, user_id UUID, name VARCHAR, email VARCHAR, role TEXT,
              parish_id UUID, parish_name VARCHAR, created_at TIMESTAMPTZ, updated_at TIMESTAMPTZ)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_role TEXT; v_parish UUID; v_id UUID := pg_catalog.gen_random_uuid();
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$'
     OR p_expires_at IS NULL OR p_expires_at <= pg_catalog.clock_timestamp() THEN
    RAISE EXCEPTION 'SESSION_CREATE_FAILED' USING ERRCODE = 'P0102';
  END IF;
  SELECT a.actor_role, a.actor_parish_id INTO v_role, v_parish
  FROM public.lock_identity_actor(p_user_id, NULL, NULL, FALSE) a;
  PERFORM public.issue_identity_mutation_proof('public.refresh_tokens'::pg_catalog.regclass, 'INSERT', v_id);
  INSERT INTO public.refresh_tokens (id, user_id, token_hash, expires_at, user_agent)
  VALUES (v_id, p_user_id, p_token_hash, p_expires_at, p_user_agent);
  RETURN QUERY SELECT v_id, u.id, u.name, u.email, u.role::TEXT, u.parish_id,
                      p.name, u.created_at, u.updated_at
  FROM public.users u LEFT JOIN public.parishes p ON p.id = u.parish_id
  WHERE u.id = p_user_id;
END;
$$;

CREATE FUNCTION public.protected_create_parish(
  p_actor_user_id UUID, p_actor_session_id UUID, p_name VARCHAR(150)
)
RETURNS TABLE(id UUID, name VARCHAR, status VARCHAR, created_at TIMESTAMPTZ, updated_at TIMESTAMPTZ)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_role TEXT; v_actor_parish UUID; v_id UUID := pg_catalog.gen_random_uuid();
        v_now TIMESTAMPTZ := pg_catalog.clock_timestamp();
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  SELECT a.actor_role, a.actor_parish_id INTO v_role, v_actor_parish
  FROM public.lock_identity_actor(p_actor_user_id, p_actor_session_id, NULL, TRUE) a;
  IF v_role <> 'platform_operator' OR v_actor_parish IS NOT NULL
     OR p_name IS NULL OR pg_catalog.btrim(p_name) = '' THEN
    RAISE EXCEPTION 'PARISH_MUTATION_FORBIDDEN' USING ERRCODE = 'P0103';
  END IF;
  PERFORM public.issue_identity_mutation_proof('public.parishes'::pg_catalog.regclass, 'INSERT', v_id);
  INSERT INTO public.parishes (id, name, status, created_at, updated_at)
  VALUES (v_id, p_name, 'active', v_now, v_now);
  INSERT INTO public.mass_types (parish_id, name, is_default) VALUES
    (v_id, 'ഒരു കുർബാന', TRUE),
    (v_id, 'ഉയിർവരുടെ പാട്ടുകുർബാന', TRUE),
    (v_id, 'മരിച്ചവരുടെ പാട്ടുകുർബാന', TRUE),
    (v_id, 'റാസ', TRUE),
    (v_id, 'ഉഭയ കുർബാന', TRUE),
    (v_id, 'തനതു കുർബാന', TRUE),
    (v_id, 'വികാരി കുർബാന', TRUE),
    (v_id, 'Bination', TRUE);
  RETURN QUERY SELECT p.id, p.name, p.status, p.created_at, p.updated_at
  FROM public.parishes p WHERE p.id = v_id;
END;
$$;

CREATE FUNCTION public.protected_update_parish(
  p_actor_user_id UUID, p_actor_session_id UUID, p_parish_id UUID,
  p_name VARCHAR(150), p_status VARCHAR(10)
)
RETURNS TABLE(id UUID, name VARCHAR, status VARCHAR, created_at TIMESTAMPTZ, updated_at TIMESTAMPTZ)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_role TEXT; v_actor_parish UUID; v_old_status VARCHAR(10); v_old_name VARCHAR(150);
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  IF NOT EXISTS (SELECT 1 FROM public.parishes p WHERE p.id = p_parish_id) THEN
    RAISE EXCEPTION 'PARISH_NOT_FOUND' USING ERRCODE = 'P0104';
  END IF;
  SELECT a.actor_role, a.actor_parish_id INTO v_role, v_actor_parish
  FROM public.lock_identity_actor(p_actor_user_id, p_actor_session_id, p_parish_id, TRUE, FALSE) a;
  IF v_role <> 'platform_operator' OR v_actor_parish IS NOT NULL
     OR (p_name IS NULL AND p_status IS NULL)
     OR (p_name IS NOT NULL AND pg_catalog.btrim(p_name) = '')
     OR (p_status IS NOT NULL AND p_status NOT IN ('active','inactive')) THEN
    RAISE EXCEPTION 'PARISH_MUTATION_FORBIDDEN' USING ERRCODE = 'P0103';
  END IF;
  SELECT p.name, p.status INTO v_old_name, v_old_status
  FROM public.parishes p WHERE p.id = p_parish_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PARISH_NOT_FOUND' USING ERRCODE = 'P0104'; END IF;
  PERFORM public.issue_identity_mutation_proof('public.parishes'::pg_catalog.regclass, 'UPDATE', p_parish_id);
  UPDATE public.parishes p
  SET name = COALESCE(p_name, v_old_name), status = COALESCE(p_status, v_old_status)
  WHERE p.id = p_parish_id;
  RETURN QUERY SELECT p.id, p.name, p.status, p.created_at, p.updated_at
  FROM public.parishes p WHERE p.id = p_parish_id;
END;
$$;

CREATE FUNCTION public.protected_create_member_invitation(
  p_actor_user_id UUID, p_actor_session_id UUID, p_parish_id UUID, p_token_hash CHAR(64)
)
RETURNS TABLE(id UUID, parish_id UUID, intended_role VARCHAR, expires_at TIMESTAMPTZ)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_role TEXT; v_actor_parish UUID; v_id UUID := pg_catalog.gen_random_uuid();
        v_expiry TIMESTAMPTZ := pg_catalog.clock_timestamp() + INTERVAL '7 days';
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  SELECT a.actor_role, a.actor_parish_id INTO v_role, v_actor_parish
  FROM public.lock_identity_actor(p_actor_user_id, p_actor_session_id, p_parish_id, TRUE) a;
  IF v_role <> 'admin' OR v_actor_parish IS DISTINCT FROM p_parish_id
     OR p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'INVITATION_MUTATION_FORBIDDEN' USING ERRCODE = 'P0105';
  END IF;
  PERFORM public.issue_identity_mutation_proof('public.invitations'::pg_catalog.regclass, 'INSERT', v_id);
  INSERT INTO public.invitations (id, token_hash, parish_id, intended_role,
                                  created_by_user_id, expires_at)
  VALUES (v_id, p_token_hash, p_parish_id, 'user', p_actor_user_id, v_expiry);
  RETURN QUERY SELECT i.id, i.parish_id, i.intended_role, i.expires_at
  FROM public.invitations i WHERE i.id = v_id;
END;
$$;

CREATE FUNCTION public.protected_create_first_admin_invitation(
  p_actor_user_id UUID, p_actor_session_id UUID, p_parish_id UUID, p_token_hash CHAR(64)
)
RETURNS TABLE(id UUID, parish_id UUID, intended_role VARCHAR, expires_at TIMESTAMPTZ)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_role TEXT; v_actor_parish UUID; v_existing_id UUID; v_existing_expiry TIMESTAMPTZ;
        v_parish_status TEXT;
        v_id UUID := pg_catalog.gen_random_uuid(); v_expiry TIMESTAMPTZ := pg_catalog.clock_timestamp() + INTERVAL '7 days';
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  SELECT a.actor_role, a.actor_parish_id INTO v_role, v_actor_parish
  FROM public.lock_identity_actor(p_actor_user_id, p_actor_session_id, p_parish_id, TRUE, FALSE) a;
  IF v_role <> 'platform_operator' OR v_actor_parish IS NOT NULL
     OR p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'INVITATION_MUTATION_FORBIDDEN' USING ERRCODE = 'P0105';
  END IF;
  SELECT p.status INTO v_parish_status FROM public.parishes p WHERE p.id = p_parish_id;
  IF v_parish_status <> 'active' THEN RAISE EXCEPTION 'PARISH_INACTIVE' USING ERRCODE = 'P0111'; END IF;
  IF EXISTS (SELECT 1 FROM public.users u WHERE u.parish_id = p_parish_id AND u.role = 'admin') THEN
    RAISE EXCEPTION 'PARISH_ADMIN_EXISTS' USING ERRCODE = 'P0106';
  END IF;
  FOR v_existing_id, v_existing_expiry IN
    SELECT i.id, i.expires_at FROM public.invitations i
    WHERE i.parish_id = p_parish_id AND i.intended_role = 'admin'
      AND i.used_at IS NULL AND i.revoked_at IS NULL
    ORDER BY i.id FOR UPDATE
  LOOP
    IF v_existing_expiry > pg_catalog.clock_timestamp() THEN
      RAISE EXCEPTION 'ADMIN_INVITATION_PENDING' USING ERRCODE = 'P0107';
    END IF;
    PERFORM public.issue_identity_mutation_proof('public.invitations'::pg_catalog.regclass, 'UPDATE', v_existing_id);
    UPDATE public.invitations SET revoked_at = pg_catalog.clock_timestamp(),
      revoked_by_user_id = p_actor_user_id WHERE id = v_existing_id
        AND used_at IS NULL AND revoked_at IS NULL;
    INSERT INTO public.audit_logs (user_id, action, details)
    VALUES (p_actor_user_id, 'invitation.expired_first_admin_revoked',
      pg_catalog.jsonb_build_object('invitationId', v_existing_id, 'parishId', p_parish_id));
  END LOOP;
  PERFORM public.issue_identity_mutation_proof('public.invitations'::pg_catalog.regclass, 'INSERT', v_id);
  INSERT INTO public.invitations (id, token_hash, parish_id, intended_role,
                                  created_by_user_id, expires_at)
  VALUES (v_id, p_token_hash, p_parish_id, 'admin', p_actor_user_id, v_expiry);
  RETURN QUERY SELECT i.id, i.parish_id, i.intended_role, i.expires_at
  FROM public.invitations i WHERE i.id = v_id;
END;
$$;

CREATE FUNCTION public.protected_revoke_invitation(
  p_actor_user_id UUID, p_actor_session_id UUID, p_invitation_id UUID
)
RETURNS TABLE(id UUID, parish_id UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_parish UUID; v_role TEXT; v_actor_parish UUID; v_creator UUID;
        v_intended VARCHAR(20); v_used TIMESTAMPTZ; v_revoked TIMESTAMPTZ;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  SELECT i.parish_id INTO v_parish FROM public.invitations i WHERE i.id = p_invitation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'INVITATION_NOT_FOUND' USING ERRCODE = 'P0108'; END IF;
  SELECT a.actor_role, a.actor_parish_id INTO v_role, v_actor_parish
  FROM public.lock_identity_actor(p_actor_user_id, p_actor_session_id, v_parish, TRUE, FALSE) a;
  SELECT i.created_by_user_id, i.intended_role, i.used_at, i.revoked_at
    INTO v_creator, v_intended, v_used, v_revoked
  FROM public.invitations i WHERE i.id = p_invitation_id AND i.parish_id = v_parish FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'INVITATION_NOT_FOUND' USING ERRCODE = 'P0108'; END IF;
  IF v_used IS NOT NULL OR v_revoked IS NOT NULL THEN
    RAISE EXCEPTION 'INVITATION_NOT_PENDING' USING ERRCODE = 'P0109';
  END IF;
  IF v_role <> 'platform_operator' AND NOT (
       v_role = 'admin' AND v_actor_parish = v_parish
       AND v_creator = p_actor_user_id AND v_intended = 'user'
     ) THEN
    RAISE EXCEPTION 'INVITATION_NOT_FOUND' USING ERRCODE = 'P0108';
  END IF;
  PERFORM public.issue_identity_mutation_proof('public.invitations'::pg_catalog.regclass, 'UPDATE', p_invitation_id);
  UPDATE public.invitations SET revoked_at = pg_catalog.clock_timestamp(),
    revoked_by_user_id = p_actor_user_id WHERE id = p_invitation_id;
  RETURN QUERY SELECT p_invitation_id, v_parish;
END;
$$;

CREATE FUNCTION public.protected_rotate_auth_session(
  p_refresh_token_hash CHAR(64), p_next_token_hash CHAR(64),
  p_next_expires_at TIMESTAMPTZ, p_user_agent VARCHAR(255)
)
RETURNS TABLE(status TEXT, session_id UUID, user_id UUID, name VARCHAR, email VARCHAR,
              role TEXT, parish_id UUID, parish_name VARCHAR, created_at TIMESTAMPTZ,
              updated_at TIMESTAMPTZ)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_user UUID; v_session UUID; v_role TEXT; v_parish UUID; v_status TEXT;
        v_expiry TIMESTAMPTZ; v_revoked TIMESTAMPTZ; v_new_session UUID;
        v_row RECORD; v_count INTEGER;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  IF p_refresh_token_hash IS NULL OR p_refresh_token_hash !~ '^[0-9a-f]{64}$'
     OR p_next_token_hash IS NULL OR p_next_token_hash !~ '^[0-9a-f]{64}$'
     OR p_next_expires_at IS NULL OR p_next_expires_at <= pg_catalog.clock_timestamp() THEN
    RAISE EXCEPTION 'INVALID_REFRESH_TOKEN' USING ERRCODE = 'P0110';
  END IF;
  SELECT rt.user_id, rt.id INTO v_user, v_session
  FROM public.refresh_tokens rt WHERE rt.token_hash = p_refresh_token_hash;
  IF NOT FOUND THEN RETURN QUERY SELECT 'not_found', NULL::UUID, NULL::UUID, NULL::VARCHAR,
    NULL::VARCHAR, NULL::TEXT, NULL::UUID, NULL::VARCHAR, NULL::TIMESTAMPTZ, NULL::TIMESTAMPTZ; RETURN; END IF;

  -- user -> parish -> session is the common identity-row order. A revoked-token
  -- reuse branch locks all sessions in UUID order before revoking any of them.
  SELECT u.role::TEXT, u.parish_id INTO v_role, v_parish
  FROM public.users u WHERE u.id = v_user;
  IF NOT FOUND THEN RETURN QUERY SELECT 'not_found', NULL::UUID, v_user, NULL::VARCHAR,
    NULL::VARCHAR, NULL::TEXT, NULL::UUID, NULL::VARCHAR, NULL::TIMESTAMPTZ, NULL::TIMESTAMPTZ; RETURN; END IF;
  IF v_parish IS NOT NULL THEN
    SELECT p.status INTO v_status FROM public.parishes p WHERE p.id = v_parish FOR UPDATE;
  END IF;
  IF v_role NOT IN ('platform_operator','admin','user') OR
     (v_role = 'platform_operator' AND v_parish IS NOT NULL) OR
     (v_role <> 'platform_operator' AND (v_parish IS NULL OR v_status <> 'active')) THEN
    RETURN QUERY SELECT 'unavailable', NULL::UUID, v_user, NULL::VARCHAR,
      NULL::VARCHAR, v_role, v_parish, NULL::VARCHAR, NULL::TIMESTAMPTZ, NULL::TIMESTAMPTZ; RETURN;
  END IF;

  FOR v_row IN SELECT rt.id FROM public.refresh_tokens rt
               WHERE rt.user_id = v_user ORDER BY rt.id FOR UPDATE
  LOOP
    NULL;
  END LOOP;
  SELECT rt.expires_at, rt.revoked_at INTO v_expiry, v_revoked
  FROM public.refresh_tokens rt
  WHERE rt.id = v_session AND rt.user_id = v_user AND rt.token_hash = p_refresh_token_hash;
  IF NOT FOUND THEN RETURN QUERY SELECT 'not_found', NULL::UUID, v_user, NULL::VARCHAR,
    NULL::VARCHAR, NULL::TEXT, NULL::UUID, NULL::VARCHAR, NULL::TIMESTAMPTZ, NULL::TIMESTAMPTZ; RETURN; END IF;

  IF v_revoked IS NOT NULL THEN
    FOR v_row IN SELECT rt.id FROM public.refresh_tokens rt
                 WHERE rt.user_id = v_user AND rt.revoked_at IS NULL
                 ORDER BY rt.id FOR UPDATE
    LOOP
      PERFORM public.issue_identity_mutation_proof('public.refresh_tokens'::pg_catalog.regclass, 'UPDATE', v_row.id);
      UPDATE public.refresh_tokens SET revoked_at = pg_catalog.clock_timestamp()
      WHERE id = v_row.id AND revoked_at IS NULL;
    END LOOP;
    RETURN QUERY SELECT 'revoked', v_session, v_user, NULL::VARCHAR, NULL::VARCHAR,
      v_role, v_parish, NULL::VARCHAR, NULL::TIMESTAMPTZ, NULL::TIMESTAMPTZ; RETURN;
  END IF;
  IF v_expiry <= pg_catalog.clock_timestamp() THEN
    PERFORM public.issue_identity_mutation_proof('public.refresh_tokens'::pg_catalog.regclass, 'UPDATE', v_session);
    UPDATE public.refresh_tokens SET revoked_at = pg_catalog.clock_timestamp()
    WHERE id = v_session AND revoked_at IS NULL;
    RETURN QUERY SELECT 'expired', v_session, v_user, NULL::VARCHAR, NULL::VARCHAR,
      v_role, v_parish, NULL::VARCHAR, NULL::TIMESTAMPTZ, NULL::TIMESTAMPTZ; RETURN;
  END IF;

  PERFORM public.issue_identity_mutation_proof('public.refresh_tokens'::pg_catalog.regclass, 'UPDATE', v_session);
  UPDATE public.refresh_tokens SET revoked_at = pg_catalog.clock_timestamp(), replaced_by_hash = p_next_token_hash
  WHERE id = v_session AND revoked_at IS NULL;
  IF NOT FOUND THEN
    RETURN QUERY SELECT 'revoked', v_session, v_user, NULL::VARCHAR, NULL::VARCHAR,
      v_role, v_parish, NULL::VARCHAR, NULL::TIMESTAMPTZ, NULL::TIMESTAMPTZ; RETURN;
  END IF;
  v_new_session := pg_catalog.gen_random_uuid();
  PERFORM public.issue_identity_mutation_proof('public.refresh_tokens'::pg_catalog.regclass, 'INSERT', v_new_session);
  INSERT INTO public.refresh_tokens (id, user_id, token_hash, expires_at, user_agent)
  VALUES (v_new_session, v_user, p_next_token_hash, p_next_expires_at, p_user_agent);
  RETURN QUERY SELECT 'ok', v_new_session, u.id, u.name, u.email, u.role::TEXT,
                      u.parish_id, p.name, u.created_at, u.updated_at
  FROM public.users u LEFT JOIN public.parishes p ON p.id = u.parish_id WHERE u.id = v_user;
END;
$$;

CREATE FUNCTION public.protected_revoke_auth_session(
  p_actor_user_id UUID, p_actor_session_id UUID, p_refresh_token_hash CHAR(64)
)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_role TEXT; v_parish UUID;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  SELECT a.actor_role, a.actor_parish_id INTO v_role, v_parish
  FROM public.lock_identity_actor(p_actor_user_id, p_actor_session_id, NULL, TRUE) a;
  IF p_refresh_token_hash IS NULL OR p_refresh_token_hash !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  PERFORM 1 FROM public.refresh_tokens rt
  WHERE rt.id = p_actor_session_id AND rt.user_id = p_actor_user_id
    AND rt.token_hash = p_refresh_token_hash AND rt.revoked_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN RETURN NULL; END IF;
  PERFORM public.issue_identity_mutation_proof('public.refresh_tokens'::pg_catalog.regclass, 'UPDATE', p_actor_session_id);
  UPDATE public.refresh_tokens SET revoked_at = pg_catalog.clock_timestamp()
  WHERE id = p_actor_session_id AND user_id = p_actor_user_id AND revoked_at IS NULL;
  RETURN p_actor_user_id;
END;
$$;

-- Logout by the exact verified JWT sid remains available when a client no
-- longer has its refresh-token value. It cannot revoke any other session.
CREATE FUNCTION public.protected_revoke_auth_session_by_id(
  p_actor_user_id UUID,p_actor_session_id UUID
)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_role TEXT; v_parish UUID;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205,92008);
  SELECT a.actor_role,a.actor_parish_id INTO v_role,v_parish
    FROM public.lock_identity_actor(p_actor_user_id,p_actor_session_id,NULL,TRUE,FALSE) a;
  PERFORM 1 FROM public.refresh_tokens WHERE id=p_actor_session_id AND user_id=p_actor_user_id
    AND revoked_at IS NULL AND expires_at>pg_catalog.clock_timestamp() FOR UPDATE;
  IF NOT FOUND THEN RETURN NULL; END IF;
  PERFORM public.issue_identity_mutation_proof('public.refresh_tokens'::pg_catalog.regclass,'UPDATE',p_actor_session_id);
  UPDATE public.refresh_tokens SET revoked_at=pg_catalog.clock_timestamp()
    WHERE id=p_actor_session_id AND user_id=p_actor_user_id AND revoked_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Session changed during logout' USING ERRCODE='42501'; END IF;
  RETURN p_actor_user_id;
END;
$$;

CREATE FUNCTION public.protected_revoke_all_user_sessions(
  p_actor_user_id UUID, p_actor_session_id UUID, p_target_user_id UUID
)
RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $$
DECLARE v_actor_role TEXT; v_actor_parish UUID; v_target_role TEXT; v_target_parish UUID;
        v_user_id UUID; v_parish_id UUID; v_session UUID; v_count INTEGER := 0;
        v_active BOOLEAN; v_parish_status TEXT;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(741205, 92008);
  IF p_actor_user_id IS NULL OR p_actor_session_id IS NULL OR p_target_user_id IS NULL THEN
    RAISE EXCEPTION 'Verified actor, session and target are required' USING ERRCODE = '42501';
  END IF;
  SELECT u.role::TEXT, u.parish_id INTO v_actor_role, v_actor_parish
  FROM public.users u WHERE u.id = p_actor_user_id;
  SELECT u.role::TEXT, u.parish_id INTO v_target_role, v_target_parish
  FROM public.users u WHERE u.id = p_target_user_id;
  IF v_actor_role IS NULL OR v_target_role IS NULL THEN
    RAISE EXCEPTION 'Account is unavailable' USING ERRCODE = '42501';
  END IF;
  -- The exclusive write gate serializes all identity changes with this
  -- operation. The owner intentionally has no UPDATE privilege on users, so
  -- identity stability comes from the gate rather than SELECT ... FOR UPDATE.
  FOR v_parish_id IN SELECT DISTINCT x.id
                     FROM unnest(ARRAY[v_actor_parish,v_target_parish]) x(id)
                     WHERE x.id IS NOT NULL ORDER BY x.id
  LOOP
    SELECT p.status INTO v_parish_status FROM public.parishes p WHERE p.id = v_parish_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Parish is unavailable' USING ERRCODE = '42501'; END IF;
    IF v_parish_id = v_actor_parish AND v_parish_status <> 'active' THEN
      RAISE EXCEPTION 'Actor parish is inactive' USING ERRCODE = '42501';
    END IF;
  END LOOP;
  FOR v_session IN SELECT rt.id FROM public.refresh_tokens rt
                   WHERE rt.id = p_actor_session_id
                      OR (rt.user_id = p_target_user_id AND rt.revoked_at IS NULL)
                   ORDER BY rt.id FOR UPDATE
  LOOP
    NULL;
  END LOOP;
  SELECT EXISTS (SELECT 1 FROM public.refresh_tokens rt WHERE rt.id = p_actor_session_id
    AND rt.user_id = p_actor_user_id AND rt.revoked_at IS NULL
    AND rt.expires_at > pg_catalog.clock_timestamp()) INTO v_active;
  IF v_actor_role NOT IN ('platform_operator','admin','user')
     OR (v_actor_role = 'platform_operator' AND v_actor_parish IS NOT NULL)
     OR (v_actor_role <> 'platform_operator' AND v_actor_parish IS NULL)
     OR NOT v_active OR NOT (
       p_actor_user_id = p_target_user_id OR
       (v_actor_role = 'platform_operator' AND v_actor_parish IS NULL)
     ) THEN
    RAISE EXCEPTION 'Logout-all is not authorized' USING ERRCODE = '42501';
  END IF;
  FOR v_session IN SELECT rt.id FROM public.refresh_tokens rt
                   WHERE rt.user_id = p_target_user_id AND rt.revoked_at IS NULL
                   ORDER BY rt.id
  LOOP
    PERFORM public.issue_identity_mutation_proof('public.refresh_tokens'::pg_catalog.regclass, 'UPDATE', v_session);
    UPDATE public.refresh_tokens SET revoked_at = pg_catalog.clock_timestamp()
    WHERE id = v_session AND revoked_at IS NULL;
    IF FOUND THEN v_count := v_count + 1; END IF;
  END LOOP;
  RETURN v_count;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.reject_historical_reconciliation_mutation() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.validate_historical_reconciliation_authority() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.validate_historical_reconciliation_application_proof() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.create_historical_reconciliation_progress_from_proof() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.validate_historical_reconciliation_decision() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.validate_historical_reconciliation_batch_event() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.validate_historical_reconciliation_progress() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.historical_entry_type_snapshot_hash(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.historical_reconciliation_actor_authorized(UUID, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_historical_entry_inventory_page(UUID, UUID, UUID, INTEGER) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_historical_reconciliation_mass_type_catalogue_page(UUID, UUID, UUID, INTEGER) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.record_historical_reconciliation_export_audit_event(UUID, UUID, UUID, BYTEA, TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.issue_identity_mutation_proof(OID, TEXT, UUID),
  public.consume_identity_mutation_proof(),
  public.assert_identity_mutation_proof_consumed(),
  public.lock_identity_actor(UUID, UUID, UUID, BOOLEAN, BOOLEAN),
  public.protected_redeem_registration_invitation(CHAR, VARCHAR, VARCHAR, TEXT),
  public.protected_create_auth_session(UUID, CHAR, TIMESTAMPTZ, VARCHAR),
  public.protected_create_parish(UUID, UUID, VARCHAR),
  public.protected_update_parish(UUID, UUID, UUID, VARCHAR, VARCHAR),
  public.protected_create_member_invitation(UUID, UUID, UUID, CHAR),
  public.protected_create_first_admin_invitation(UUID, UUID, UUID, CHAR),
  public.protected_revoke_invitation(UUID, UUID, UUID),
  public.protected_rotate_auth_session(CHAR, CHAR, TIMESTAMPTZ, VARCHAR),
  public.protected_revoke_auth_session(UUID, UUID, CHAR),
  public.protected_revoke_all_user_sessions(UUID, UUID, UUID)
FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
REVOKE ALL ON FUNCTION public.protected_lock_entry_actor(UUID,UUID,UUID)
  FROM PUBLIC,mass_register_api,mass_register_reconciliation_worker;

-- Ownership is held by a non-login NOLOGIN role. The dedicated worker receives
-- only read access needed to independently validate sessions and execute the
-- two currently supported functions. No ledger table or sequence is exposed.
GRANT USAGE ON SCHEMA public TO mass_register_reconciliation_owner;
-- PostgreSQL requires the new owner to have CREATE on the containing schema
-- when ownership of functions is transferred. This is granted only to the
-- isolated NOLOGIN owner; it is never granted to the API or worker roles.
GRANT CREATE ON SCHEMA public TO mass_register_reconciliation_owner;
ALTER SEQUENCE public.historical_reconciliation_reviewer_event_order_seq
  OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_reviewer_events OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_batches OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_batch_events OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_decisions OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_batch_approvals OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_application_proofs OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_application_progress OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_export_audit_events OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.identity_mutation_proofs OWNER TO mass_register_reconciliation_owner;
-- The identity sequence ownership follows its table during ALTER TABLE OWNER.

-- The Mass Type name-history trigger runs on API inserts/renames. Keep its
-- table write behind the protected owner instead of granting history-table DML
-- to the API login.
ALTER FUNCTION public.retain_mass_type_name_history() SECURITY DEFINER;
ALTER FUNCTION public.retain_mass_type_name_history() SET search_path = pg_catalog, public;
ALTER FUNCTION public.retain_mass_type_name_history() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.historical_entry_type_snapshot_hash(TEXT) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.reject_historical_reconciliation_mutation() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.validate_historical_reconciliation_authority() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.validate_historical_reconciliation_application_proof() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.create_historical_reconciliation_progress_from_proof() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.validate_historical_reconciliation_decision() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.validate_historical_reconciliation_batch_event() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.validate_historical_reconciliation_progress() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.historical_reconciliation_actor_authorized(UUID, UUID) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.get_historical_entry_inventory_page(UUID, UUID, UUID, INTEGER) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.get_historical_reconciliation_mass_type_catalogue_page(UUID, UUID, UUID, INTEGER) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.record_historical_reconciliation_export_audit_event(UUID, UUID, UUID, BYTEA, TEXT, TEXT) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.issue_identity_mutation_proof(OID, TEXT, UUID) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.consume_identity_mutation_proof() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.assert_identity_mutation_proof_consumed() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.lock_identity_actor(UUID, UUID, UUID, BOOLEAN, BOOLEAN) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_lock_entry_actor(UUID,UUID,UUID) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_redeem_registration_invitation(CHAR, VARCHAR, VARCHAR, TEXT) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_create_auth_session(UUID, CHAR, TIMESTAMPTZ, VARCHAR) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_create_parish(UUID, UUID, VARCHAR) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_update_parish(UUID, UUID, UUID, VARCHAR, VARCHAR) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_create_member_invitation(UUID, UUID, UUID, CHAR) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_create_first_admin_invitation(UUID, UUID, UUID, CHAR) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_revoke_invitation(UUID, UUID, UUID) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_rotate_auth_session(CHAR, CHAR, TIMESTAMPTZ, VARCHAR) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_revoke_auth_session(UUID, UUID, CHAR) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_revoke_all_user_sessions(UUID, UUID, UUID) OWNER TO mass_register_reconciliation_owner;

-- Future owner-created objects default to private. Per-operation grants below
-- are the only supported way to expose a protected function.
SET LOCAL ROLE mass_register_reconciliation_owner;
ALTER DEFAULT PRIVILEGES
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
ALTER DEFAULT PRIVILEGES
  REVOKE ALL ON TABLES FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
ALTER DEFAULT PRIVILEGES
  REVOKE ALL ON SEQUENCES FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
ALTER DEFAULT PRIVILEGES
  REVOKE USAGE ON TYPES FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  REVOKE ALL ON TABLES FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  REVOKE ALL ON SEQUENCES FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  REVOKE USAGE ON TYPES FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
RESET ROLE;

REVOKE ALL PRIVILEGES ON TABLE public.users, public.parishes, public.entries, public.mass_types,
  public.refresh_tokens, public.invitations, public.identity_mutation_proofs
  FROM PUBLIC, mass_register_api, mass_register_reconciliation_owner, mass_register_reconciliation_worker;
DO $$
DECLARE
  column_record RECORD;
BEGIN
  FOR column_record IN
    SELECT n.nspname, c.relname, a.attname
    FROM pg_catalog.pg_attribute a
    JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname IN ('users', 'parishes', 'entries', 'mass_types', 'refresh_tokens',
                        'invitations', 'identity_mutation_proofs')
      AND a.attnum > 0 AND NOT a.attisdropped
  LOOP
    EXECUTE pg_catalog.format(
      'REVOKE SELECT (%1$I), INSERT (%1$I), UPDATE (%1$I), REFERENCES (%1$I) ON TABLE public.%2$I FROM PUBLIC, mass_register_api, mass_register_reconciliation_owner, mass_register_reconciliation_worker',
      column_record.attname, column_record.relname
    );
  END LOOP;
END;
$$;

GRANT SELECT (id, name, email, role, parish_id, created_at, updated_at),
  INSERT (id, name, email, password_hash, role, parish_id)
  ON public.users TO mass_register_reconciliation_owner;
GRANT SELECT (id, name, status, created_at, updated_at), INSERT (id, name, status, created_at, updated_at),
  UPDATE (name, status) ON public.parishes TO mass_register_reconciliation_owner;
GRANT SELECT (id, parish_id, intended_role, created_by_user_id, expires_at, used_at, redeemed_user_id,
              revoked_at, revoked_by_user_id, token_hash),
  INSERT (id, token_hash, parish_id, intended_role, created_by_user_id, expires_at),
  UPDATE (used_at, redeemed_user_id, revoked_at, revoked_by_user_id)
  ON public.invitations TO mass_register_reconciliation_owner;
GRANT SELECT (id, user_id, token_hash, expires_at, revoked_at, replaced_by_hash, user_agent),
  INSERT (id, user_id, token_hash, expires_at, user_agent),
  UPDATE (revoked_at, replaced_by_hash) ON public.refresh_tokens TO mass_register_reconciliation_owner;
GRANT SELECT (id, user_id, parish_id, mass_type_id, type, year, month, date, created_at),
  UPDATE (mass_type_id) ON public.entries TO mass_register_reconciliation_owner;
GRANT SELECT (id, parish_id, name, is_default), INSERT (parish_id, name, is_default)
  ON public.mass_types TO mass_register_reconciliation_owner;
GRANT UPDATE (name) ON public.mass_types TO mass_register_reconciliation_owner;
GRANT SELECT (mass_type_id, parish_id, name), INSERT (mass_type_id, parish_id, name)
  ON public.mass_type_name_history TO mass_register_reconciliation_owner;
GRANT INSERT (user_id, action, details) ON public.audit_logs TO mass_register_reconciliation_owner;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.identity_mutation_proofs TO mass_register_reconciliation_owner;
GRANT USAGE, SELECT ON SEQUENCE public.identity_mutation_proofs_proof_id_seq
  TO mass_register_reconciliation_owner;

-- Move legacy identity tables under the isolated NOLOGIN owner. The current
-- migrator retains only temporary SET membership; API and worker access is
-- re-granted below from this owner after the transfer.
ALTER TABLE public.users OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.parishes OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.entries OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.mass_types OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.refresh_tokens OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.invitations OWNER TO mass_register_reconciliation_owner;

-- ACL changes on objects transferred to the NOLOGIN owner must execute as
-- that owner. Existing application tables above remain owned by the migrator.
SET LOCAL ROLE mass_register_reconciliation_owner;
REVOKE ALL PRIVILEGES ON SEQUENCE public.historical_reconciliation_reviewer_event_order_seq
  FROM PUBLIC, mass_register_reconciliation_worker;
REVOKE ALL PRIVILEGES ON SEQUENCE public.identity_mutation_proofs_proof_id_seq
  FROM PUBLIC, mass_register_api, mass_register_reconciliation_worker;
-- The migration actor must finish creating foreign keys that reference the
-- protected identity tables. Grant REFERENCES only for this transaction, then
-- revoke it before commit; the API and worker never receive this privilege.
SET LOCAL ROLE mass_register_reconciliation_owner;
DO $refs$
DECLARE rel RECORD;
BEGIN
  FOR rel IN
    SELECT n.nspname, c.relname
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relkind IN ('r','p')
      AND c.relowner=(SELECT oid FROM pg_catalog.pg_roles WHERE rolname=CURRENT_USER)
  LOOP
    EXECUTE pg_catalog.format(
      'GRANT REFERENCES ON TABLE %I.%I TO %I', rel.nspname, rel.relname, SESSION_USER
    );
  END LOOP;
END $refs$;
DO $trigger_bootstrap$
BEGIN
  EXECUTE pg_catalog.format(
    'GRANT TRIGGER ON TABLE public.entries, public.mass_types TO %I', SESSION_USER
  );
END $trigger_bootstrap$;
RESET ROLE;

GRANT USAGE ON SCHEMA public TO mass_register_api;
-- This pre-existing table remains owned by the migration actor, not the protected owner.
GRANT SELECT, INSERT, UPDATE ON public.parish_creation_idempotency TO mass_register_api;
SET LOCAL ROLE mass_register_reconciliation_owner;
GRANT SELECT (id, name, email, password_hash, role, parish_id, created_at, updated_at)
  ON public.users TO mass_register_api;
GRANT SELECT (id, name, status, created_at, updated_at) ON public.parishes TO mass_register_api;
GRANT SELECT (id, user_id, expires_at, revoked_at) ON public.refresh_tokens TO mass_register_api;
-- Entry and Mass Type services remain application-authorized writers. These
-- scoped column grants preserve those paths while withholding ownership,
-- parish reassignment, default metadata, and direct identity-table mutation.
GRANT SELECT (id, user_id, parish_id, mass_type_id, year, month, date, type,
              offered_by, remark, amount, celebrated, celebrated_on, created_at, updated_at)
  ON public.entries TO mass_register_api;
GRANT INSERT (id, user_id, parish_id, mass_type_id, year, month, date, type,
              offered_by, remark, amount, celebrated, celebrated_on)
  ON public.entries TO mass_register_api;
GRANT UPDATE (mass_type_id, year, month, date, type, offered_by, remark, amount,
              celebrated, celebrated_on)
  ON public.entries TO mass_register_api;
GRANT DELETE ON public.entries TO mass_register_api;
GRANT SELECT (id, parish_id, name, is_default) ON public.mass_types TO mass_register_api;
GRANT INSERT (id, parish_id, name) ON public.mass_types TO mass_register_api;
GRANT UPDATE (name) ON public.mass_types TO mass_register_api;
GRANT DELETE ON public.mass_types TO mass_register_api;
GRANT INSERT (user_id, action, details) ON public.audit_logs TO mass_register_api;
GRANT EXECUTE ON FUNCTION public.protected_redeem_registration_invitation(CHAR, VARCHAR, VARCHAR, TEXT),
  public.protected_create_auth_session(UUID, CHAR, TIMESTAMPTZ, VARCHAR),
  public.protected_create_parish(UUID, UUID, VARCHAR),
  public.protected_update_parish(UUID, UUID, UUID, VARCHAR, VARCHAR),
  public.protected_create_member_invitation(UUID, UUID, UUID, CHAR),
  public.protected_create_first_admin_invitation(UUID, UUID, UUID, CHAR),
  public.protected_revoke_invitation(UUID, UUID, UUID),
  public.protected_rotate_auth_session(CHAR, CHAR, TIMESTAMPTZ, VARCHAR),
  public.protected_revoke_auth_session(UUID, UUID, CHAR),
  public.protected_revoke_all_user_sessions(UUID, UUID, UUID)
TO mass_register_api;
GRANT EXECUTE ON FUNCTION public.protected_lock_entry_actor(UUID,UUID,UUID) TO mass_register_api;
REVOKE ALL ON FUNCTION public.historical_entry_type_snapshot_hash(TEXT),
  public.reject_historical_reconciliation_mutation(),
  public.validate_historical_reconciliation_authority(),
  public.validate_historical_reconciliation_application_proof(),
  public.create_historical_reconciliation_progress_from_proof(),
  public.validate_historical_reconciliation_decision(),
  public.validate_historical_reconciliation_batch_event(),
  public.validate_historical_reconciliation_progress(),
  public.historical_reconciliation_actor_authorized(UUID, UUID),
  public.get_historical_entry_inventory_page(UUID, UUID, UUID, INTEGER),
  public.get_historical_reconciliation_mass_type_catalogue_page(UUID, UUID, UUID, INTEGER),
  public.record_historical_reconciliation_export_audit_event(UUID, UUID, UUID, BYTEA, TEXT, TEXT)
  FROM mass_register_reconciliation_worker;
-- Grant the worker only the scoped reads required by its authentication checks.
SET LOCAL ROLE mass_register_reconciliation_owner;
GRANT SELECT (id, role, parish_id) ON public.users TO mass_register_reconciliation_worker;
GRANT SELECT (id, status) ON public.parishes TO mass_register_reconciliation_worker;
GRANT SELECT (id, user_id, expires_at, revoked_at) ON public.refresh_tokens
  TO mass_register_reconciliation_worker;
GRANT USAGE ON SCHEMA public TO mass_register_reconciliation_worker;
-- The reconciliation inventory functions are owned by the protected owner.
GRANT EXECUTE ON FUNCTION public.get_historical_entry_inventory_page(UUID, UUID, UUID, INTEGER)
  TO mass_register_reconciliation_worker;
GRANT EXECUTE ON FUNCTION public.get_historical_reconciliation_mass_type_catalogue_page(UUID, UUID, UUID, INTEGER)
  TO mass_register_reconciliation_worker;
GRANT EXECUTE ON FUNCTION public.record_historical_reconciliation_export_audit_event(UUID, UUID, UUID, BYTEA, TEXT, TEXT)
  TO mass_register_reconciliation_worker;

RESET ROLE;

-- Fail closed if ownership or effective privileges exceed this allowlist.
DO $$
DECLARE
  owner_role_oid OID;
  worker_role_oid OID;
  api_role_oid OID;
BEGIN
  SELECT oid INTO owner_role_oid FROM pg_catalog.pg_roles
  WHERE rolname = 'mass_register_reconciliation_owner';
  SELECT oid INTO worker_role_oid FROM pg_catalog.pg_roles
  WHERE rolname = 'mass_register_reconciliation_worker';
  SELECT oid INTO api_role_oid FROM pg_catalog.pg_roles WHERE rolname = 'mass_register_api';

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c
    WHERE c.oid IN (
      'public.historical_reconciliation_reviewer_events'::pg_catalog.regclass,
      'public.historical_reconciliation_batches'::pg_catalog.regclass,
      'public.historical_reconciliation_batch_events'::pg_catalog.regclass,
      'public.historical_reconciliation_decisions'::pg_catalog.regclass,
      'public.historical_reconciliation_batch_approvals'::pg_catalog.regclass,
      'public.historical_reconciliation_application_proofs'::pg_catalog.regclass,
      'public.historical_reconciliation_application_progress'::pg_catalog.regclass,
      'public.historical_reconciliation_export_audit_events'::pg_catalog.regclass,
      'public.historical_reconciliation_reviewer_event_order_seq'::pg_catalog.regclass
    ) AND c.relowner <> owner_role_oid
  ) OR EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c
    CROSS JOIN LATERAL pg_catalog.aclexplode(
      COALESCE(c.relacl, pg_catalog.acldefault(
        CASE WHEN c.relkind = 'S' THEN 'S'::pg_catalog."char" ELSE 'r'::pg_catalog."char" END,
        c.relowner
      ))
    ) acl
    WHERE c.oid IN (
      'public.historical_reconciliation_reviewer_events'::pg_catalog.regclass,
      'public.historical_reconciliation_batches'::pg_catalog.regclass,
      'public.historical_reconciliation_batch_events'::pg_catalog.regclass,
      'public.historical_reconciliation_decisions'::pg_catalog.regclass,
      'public.historical_reconciliation_batch_approvals'::pg_catalog.regclass,
      'public.historical_reconciliation_application_proofs'::pg_catalog.regclass,
      'public.historical_reconciliation_application_progress'::pg_catalog.regclass,
      'public.historical_reconciliation_export_audit_events'::pg_catalog.regclass,
      'public.historical_reconciliation_reviewer_event_order_seq'::pg_catalog.regclass
    ) AND acl.grantee <> owner_role_oid
      AND NOT (
        acl.grantee = pg_catalog.to_regrole(SESSION_USER)::OID
        AND acl.privilege_type = 'REFERENCES' AND NOT acl.is_grantable
      )
  ) OR EXISTS (
    SELECT 1 FROM pg_catalog.pg_attribute a
    CROSS JOIN LATERAL pg_catalog.aclexplode(a.attacl) acl
    WHERE a.attrelid IN (
      'public.historical_reconciliation_reviewer_events'::pg_catalog.regclass,
      'public.historical_reconciliation_batches'::pg_catalog.regclass,
      'public.historical_reconciliation_batch_events'::pg_catalog.regclass,
      'public.historical_reconciliation_decisions'::pg_catalog.regclass,
      'public.historical_reconciliation_batch_approvals'::pg_catalog.regclass,
      'public.historical_reconciliation_application_proofs'::pg_catalog.regclass,
      'public.historical_reconciliation_application_progress'::pg_catalog.regclass,
      'public.historical_reconciliation_export_audit_events'::pg_catalog.regclass
    ) AND a.attnum > 0 AND NOT a.attisdropped AND acl.grantee <> owner_role_oid
  ) OR EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid IN (
      'public.historical_entry_type_snapshot_hash(text)'::pg_catalog.regprocedure,
      'public.reject_historical_reconciliation_mutation()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_authority()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_application_proof()'::pg_catalog.regprocedure,
      'public.create_historical_reconciliation_progress_from_proof()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_decision()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_batch_event()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_progress()'::pg_catalog.regprocedure,
      'public.historical_reconciliation_actor_authorized(uuid,uuid)'::pg_catalog.regprocedure,
      'public.get_historical_entry_inventory_page(uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
      'public.get_historical_reconciliation_mass_type_catalogue_page(uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
      'public.record_historical_reconciliation_export_audit_event(uuid,uuid,uuid,bytea,text,text)'::pg_catalog.regprocedure
    ) AND p.proowner <> owner_role_oid
  ) OR EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    CROSS JOIN LATERAL pg_catalog.aclexplode(
      COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))
    ) acl
    WHERE p.oid IN (
      'public.historical_entry_type_snapshot_hash(text)'::pg_catalog.regprocedure,
      'public.reject_historical_reconciliation_mutation()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_authority()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_application_proof()'::pg_catalog.regprocedure,
      'public.create_historical_reconciliation_progress_from_proof()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_decision()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_batch_event()'::pg_catalog.regprocedure,
      'public.validate_historical_reconciliation_progress()'::pg_catalog.regprocedure,
      'public.historical_reconciliation_actor_authorized(uuid,uuid)'::pg_catalog.regprocedure,
      'public.get_historical_entry_inventory_page(uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
      'public.get_historical_reconciliation_mass_type_catalogue_page(uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
      'public.record_historical_reconciliation_export_audit_event(uuid,uuid,uuid,bytea,text,text)'::pg_catalog.regprocedure
    ) AND NOT (
      acl.grantee = owner_role_oid
      OR (acl.grantee = worker_role_oid
          AND p.oid IN (
            'public.get_historical_entry_inventory_page(uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
            'public.get_historical_reconciliation_mass_type_catalogue_page(uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
            'public.record_historical_reconciliation_export_audit_event(uuid,uuid,uuid,bytea,text,text)'::pg_catalog.regprocedure
          ) AND acl.privilege_type = 'EXECUTE' AND NOT acl.is_grantable)
    )
  ) OR EXISTS (
    SELECT 1 FROM pg_catalog.pg_namespace n
    CROSS JOIN LATERAL pg_catalog.aclexplode(
      COALESCE(n.nspacl, pg_catalog.acldefault('n', n.nspowner))
    ) acl
    WHERE n.oid = 'public'::pg_catalog.regnamespace
      AND acl.grantee NOT IN (n.nspowner, owner_role_oid)
      AND acl.privilege_type = 'CREATE'
  ) OR pg_catalog.has_schema_privilege(worker_role_oid, 'public', 'CREATE')
    OR EXISTS (
      SELECT 1 FROM pg_catalog.pg_class c
      WHERE c.oid IN (
        'public.historical_reconciliation_reviewer_events'::pg_catalog.regclass,
        'public.historical_reconciliation_batches'::pg_catalog.regclass,
        'public.historical_reconciliation_batch_events'::pg_catalog.regclass,
        'public.historical_reconciliation_decisions'::pg_catalog.regclass,
        'public.historical_reconciliation_batch_approvals'::pg_catalog.regclass,
        'public.historical_reconciliation_application_proofs'::pg_catalog.regclass,
        'public.historical_reconciliation_application_progress'::pg_catalog.regclass,
        'public.historical_reconciliation_export_audit_events'::pg_catalog.regclass
      ) AND (
        pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'SELECT')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'INSERT')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'UPDATE')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'DELETE')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'TRUNCATE')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'REFERENCES')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'TRIGGER')
      )
    ) OR EXISTS (
      SELECT 1 FROM pg_catalog.pg_class c
      WHERE c.oid IN ('public.entries'::pg_catalog.regclass, 'public.mass_types'::pg_catalog.regclass)
        AND (
          pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'SELECT')
          OR pg_catalog.has_any_column_privilege(worker_role_oid, c.oid, 'SELECT')
          OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'INSERT')
          OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'UPDATE')
          OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'DELETE')
          OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'TRUNCATE')
          OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'REFERENCES')
          OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'TRIGGER')
        )
    ) OR EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid IN (
        'public.users'::pg_catalog.regclass,
        'public.parishes'::pg_catalog.regclass,
        'public.refresh_tokens'::pg_catalog.regclass
      ) AND a.attnum > 0 AND NOT a.attisdropped
        AND pg_catalog.has_column_privilege(worker_role_oid, a.attrelid, a.attname, 'SELECT')
        AND NOT (
          (a.attrelid = 'public.users'::pg_catalog.regclass AND a.attname IN ('id', 'role', 'parish_id'))
          OR (a.attrelid = 'public.parishes'::pg_catalog.regclass AND a.attname IN ('id', 'status'))
          OR (a.attrelid = 'public.refresh_tokens'::pg_catalog.regclass AND a.attname IN ('id', 'user_id', 'expires_at', 'revoked_at'))
        )
    ) OR EXISTS (
      SELECT 1 FROM pg_catalog.pg_class c
      WHERE c.oid IN (
        'public.users'::pg_catalog.regclass,
        'public.parishes'::pg_catalog.regclass,
        'public.refresh_tokens'::pg_catalog.regclass
      ) AND (
        pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'INSERT')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'UPDATE')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'DELETE')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'TRUNCATE')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'REFERENCES')
        OR pg_catalog.has_table_privilege(worker_role_oid, c.oid, 'TRIGGER')
        OR pg_catalog.has_any_column_privilege(worker_role_oid, c.oid, 'INSERT')
        OR pg_catalog.has_any_column_privilege(worker_role_oid, c.oid, 'UPDATE')
        OR pg_catalog.has_any_column_privilege(worker_role_oid, c.oid, 'REFERENCES')
      )
    ) OR EXISTS (
      SELECT 1 FROM pg_catalog.pg_class c
      CROSS JOIN LATERAL pg_catalog.aclexplode(
        COALESCE(c.relacl, pg_catalog.acldefault('r', c.relowner))
      ) acl
      WHERE c.oid IN (
        'public.users'::pg_catalog.regclass,
        'public.parishes'::pg_catalog.regclass,
        'public.refresh_tokens'::pg_catalog.regclass
      ) AND acl.grantee = 0
    ) OR EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      CROSS JOIN LATERAL pg_catalog.aclexplode(a.attacl) acl
      WHERE a.attrelid IN (
        'public.users'::pg_catalog.regclass,
        'public.parishes'::pg_catalog.regclass,
        'public.refresh_tokens'::pg_catalog.regclass
      ) AND acl.grantee = 0
    ) THEN
    RAISE EXCEPTION 'Migration 011 requires exact reconciliation ownership, function grants, and least-privilege worker access';
  END IF;

  IF NOT pg_catalog.has_column_privilege(worker_role_oid, 'public.users', 'id', 'SELECT')
     OR NOT pg_catalog.has_column_privilege(worker_role_oid, 'public.users', 'role', 'SELECT')
     OR NOT pg_catalog.has_column_privilege(worker_role_oid, 'public.users', 'parish_id', 'SELECT')
     OR NOT pg_catalog.has_column_privilege(worker_role_oid, 'public.parishes', 'id', 'SELECT')
     OR NOT pg_catalog.has_column_privilege(worker_role_oid, 'public.parishes', 'status', 'SELECT')
     OR NOT pg_catalog.has_column_privilege(worker_role_oid, 'public.refresh_tokens', 'id', 'SELECT')
     OR NOT pg_catalog.has_column_privilege(worker_role_oid, 'public.refresh_tokens', 'user_id', 'SELECT')
     OR NOT pg_catalog.has_column_privilege(worker_role_oid, 'public.refresh_tokens', 'expires_at', 'SELECT')
     OR NOT pg_catalog.has_column_privilege(worker_role_oid, 'public.refresh_tokens', 'revoked_at', 'SELECT')
     OR NOT pg_catalog.has_function_privilege(worker_role_oid,
       'public.get_historical_entry_inventory_page(uuid,uuid,uuid,integer)', 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege(worker_role_oid,
       'public.record_historical_reconciliation_export_audit_event(uuid,uuid,uuid,bytea,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Migration 011 could not establish the minimum worker authentication and inventory grants';
  END IF;
  IF NOT pg_catalog.has_function_privilege(worker_role_oid,
       'public.get_historical_reconciliation_mass_type_catalogue_page(uuid,uuid,uuid,integer)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Migration 011 could not establish the parish catalogue inventory grant';
  END IF;
  IF pg_catalog.has_function_privilege(worker_role_oid,
       'public.historical_reconciliation_actor_authorized(uuid,uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'The worker must not execute the internal reconciliation authorization helper directly';
  END IF;
END;
$$;

-- Effective identity ACL guard: real LOGIN roles are checked because the
-- deployment's API login name is intentionally not assumed by this migration.
DO $$
DECLARE owner_oid OID; api_oid OID; worker_oid OID; role_row RECORD;
        func_signature TEXT;
BEGIN
  SELECT oid INTO owner_oid FROM pg_catalog.pg_roles WHERE rolname = 'mass_register_reconciliation_owner';
  SELECT oid INTO api_oid FROM pg_catalog.pg_roles WHERE rolname = 'mass_register_api';
  SELECT oid INTO worker_oid FROM pg_catalog.pg_roles WHERE rolname = 'mass_register_reconciliation_worker';
  IF owner_oid IS NULL OR api_oid IS NULL OR worker_oid IS NULL THEN
    RAISE EXCEPTION 'Protected identity roles are missing';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c JOIN pg_catalog.pg_roles r ON r.oid = c.relowner
    WHERE c.oid IN ('public.users'::pg_catalog.regclass, 'public.parishes'::pg_catalog.regclass,
                    'public.refresh_tokens'::pg_catalog.regclass, 'public.invitations'::pg_catalog.regclass,
                    'public.entries'::pg_catalog.regclass, 'public.mass_types'::pg_catalog.regclass)
      AND r.rolcanlogin AND NOT r.rolsuper
  ) THEN
    RAISE EXCEPTION 'A non-superuser LOGIN role owns an identity table and could bypass trigger administration';
  END IF;

  -- The current migrator temporarily SETs the protected owner role so it can
  -- transfer ownership. Its effective grants are checked again after that
  -- temporary membership is revoked immediately before COMMIT.
  FOR role_row IN SELECT r.oid, r.rolname FROM pg_catalog.pg_roles r
                  WHERE r.rolcanlogin AND NOT r.rolsuper
                    AND r.oid <> CURRENT_USER::pg_catalog.regrole
                    AND NOT (EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='neon_superuser')
                      AND pg_catalog.pg_has_role(r.oid,'neon_superuser','USAGE'))
  LOOP
    IF EXISTS (
      SELECT 1 FROM (VALUES
        ('public.users'::pg_catalog.regclass),
        ('public.parishes'::pg_catalog.regclass),
        ('public.refresh_tokens'::pg_catalog.regclass),
        ('public.invitations'::pg_catalog.regclass),
        ('public.identity_mutation_proofs'::pg_catalog.regclass)
      ) AS rels(relation_oid)
      WHERE pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'INSERT')
         OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'UPDATE')
         OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'DELETE')
         OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'TRUNCATE')
         OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'TRIGGER')
         OR pg_catalog.has_any_column_privilege(role_row.oid, rels.relation_oid, 'INSERT')
         OR pg_catalog.has_any_column_privilege(role_row.oid, rels.relation_oid, 'UPDATE')
         OR (rels.relation_oid = 'public.identity_mutation_proofs'::pg_catalog.regclass AND (
           pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'SELECT')
           OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'REFERENCES')
           OR pg_catalog.has_any_column_privilege(role_row.oid, rels.relation_oid, 'SELECT')
           OR pg_catalog.has_any_column_privilege(role_row.oid, rels.relation_oid, 'REFERENCES')
         ))
    ) THEN
      RAISE EXCEPTION 'LOGIN role % retains direct identity-table DML; revoke it before enabling migration 011', role_row.rolname;
    END IF;
  END LOOP;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_roles r
    WHERE r.rolcanlogin AND NOT r.rolsuper AND (
      (r.oid <> pg_catalog.to_regrole(SESSION_USER)::OID AND (
        pg_catalog.has_table_privilege(r.oid,'public.entries','TRIGGER')
        OR pg_catalog.has_table_privilege(r.oid,'public.mass_types','TRIGGER')
      ))
      OR pg_catalog.has_table_privilege(r.oid,'public.entries','TRUNCATE')
      OR pg_catalog.has_table_privilege(r.oid,'public.mass_types','TRUNCATE')
    )
  ) THEN
    RAISE EXCEPTION 'A non-superuser LOGIN role can bypass entry or Mass Type row guards; revoke TRIGGER/TRUNCATE before enabling migration 011';
  END IF;

  IF pg_catalog.has_table_privilege(api_oid, 'public.identity_mutation_proofs', 'SELECT')
     OR pg_catalog.has_table_privilege(api_oid, 'public.identity_mutation_proofs', 'INSERT')
     OR pg_catalog.has_table_privilege(api_oid, 'public.identity_mutation_proofs', 'UPDATE')
     OR pg_catalog.has_table_privilege(api_oid, 'public.identity_mutation_proofs', 'DELETE')
     OR pg_catalog.has_any_column_privilege(api_oid, 'public.identity_mutation_proofs', 'SELECT')
     OR pg_catalog.has_any_column_privilege(api_oid, 'public.identity_mutation_proofs', 'INSERT')
     OR pg_catalog.has_any_column_privilege(api_oid, 'public.identity_mutation_proofs', 'UPDATE')
     OR pg_catalog.has_table_privilege(worker_oid, 'public.identity_mutation_proofs', 'SELECT')
     OR pg_catalog.has_table_privilege(worker_oid, 'public.identity_mutation_proofs', 'INSERT')
     OR pg_catalog.has_table_privilege(worker_oid, 'public.identity_mutation_proofs', 'UPDATE')
     OR pg_catalog.has_table_privilege(worker_oid, 'public.identity_mutation_proofs', 'DELETE') THEN
    RAISE EXCEPTION 'API and worker roles must not access transaction-bound identity proofs';
  END IF;

  FOREACH func_signature IN ARRAY ARRAY[
    'public.protected_redeem_registration_invitation(character,character varying,character varying,text)',
    'public.protected_create_auth_session(uuid,character, timestamp with time zone,character varying)',
    'public.protected_create_parish(uuid,uuid,character varying)',
    'public.protected_update_parish(uuid,uuid,uuid,character varying,character varying)',
    'public.protected_create_member_invitation(uuid,uuid,uuid,character)',
    'public.protected_create_first_admin_invitation(uuid,uuid,uuid,character)',
    'public.protected_revoke_invitation(uuid,uuid,uuid)',
    'public.protected_rotate_auth_session(character,character,timestamp with time zone,character varying)',
    'public.protected_revoke_auth_session(uuid,uuid,character)',
    'public.protected_revoke_all_user_sessions(uuid,uuid,uuid)',
    'public.protected_lock_entry_actor(uuid,uuid,uuid)'
  ] LOOP
    IF NOT pg_catalog.has_function_privilege(api_oid, func_signature, 'EXECUTE')
       OR pg_catalog.has_function_privilege(worker_oid, func_signature, 'EXECUTE')
       OR pg_catalog.has_function_privilege(0::OID, func_signature, 'EXECUTE') THEN
      RAISE EXCEPTION 'Protected identity function grants are not exact for %', func_signature;
    END IF;
  END LOOP;

  IF pg_catalog.has_function_privilege(api_oid, 'public.issue_identity_mutation_proof(oid,text,uuid)', 'EXECUTE')
     OR pg_catalog.has_function_privilege(api_oid, 'public.consume_identity_mutation_proof()', 'EXECUTE')
     OR pg_catalog.has_function_privilege(api_oid, 'public.assert_identity_mutation_proof_consumed()', 'EXECUTE')
     OR pg_catalog.has_function_privilege(api_oid, 'public.lock_identity_actor(uuid,uuid,uuid,boolean,boolean)', 'EXECUTE')
     OR pg_catalog.has_function_privilege(worker_oid, 'public.consume_identity_mutation_proof()', 'EXECUTE')
     OR pg_catalog.has_function_privilege(worker_oid, 'public.assert_identity_mutation_proof_consumed()', 'EXECUTE')
     OR pg_catalog.has_function_privilege(worker_oid, 'public.issue_identity_mutation_proof(oid,text,uuid)', 'EXECUTE')
     OR pg_catalog.has_function_privilege(worker_oid, 'public.lock_identity_actor(uuid,uuid,uuid,boolean,boolean)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Internal proof and identity helpers must remain inaccessible to API and worker roles';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_default_acl d
    CROSS JOIN LATERAL pg_catalog.aclexplode(d.defaclacl) acl
    WHERE d.defaclrole = owner_oid AND acl.grantee <> owner_oid
  ) THEN
    RAISE EXCEPTION 'Reconciliation owner has unexpected default grants to PUBLIC or named roles';
  END IF;
END;
$$;

DO $$
DECLARE owner_oid OID;
BEGIN
  SELECT oid INTO owner_oid FROM pg_catalog.pg_roles WHERE rolname = 'mass_register_reconciliation_owner';
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid IN (
      'public.issue_identity_mutation_proof(oid,text,uuid)'::pg_catalog.regprocedure,
      'public.consume_identity_mutation_proof()'::pg_catalog.regprocedure,
      'public.assert_identity_mutation_proof_consumed()'::pg_catalog.regprocedure,
      'public.lock_identity_actor(uuid,uuid,uuid,boolean,boolean)'::pg_catalog.regprocedure,
      'public.protected_redeem_registration_invitation(character,character varying,character varying,text)'::pg_catalog.regprocedure,
      'public.protected_create_auth_session(uuid,character,timestamp with time zone,character varying)'::pg_catalog.regprocedure,
      'public.protected_create_parish(uuid,uuid,character varying)'::pg_catalog.regprocedure,
      'public.protected_update_parish(uuid,uuid,uuid,character varying,character varying)'::pg_catalog.regprocedure,
      'public.protected_create_member_invitation(uuid,uuid,uuid,character)'::pg_catalog.regprocedure,
      'public.protected_create_first_admin_invitation(uuid,uuid,uuid,character)'::pg_catalog.regprocedure,
      'public.protected_revoke_invitation(uuid,uuid,uuid)'::pg_catalog.regprocedure,
      'public.protected_rotate_auth_session(character,character,timestamp with time zone,character varying)'::pg_catalog.regprocedure,
      'public.protected_revoke_auth_session(uuid,uuid,character)'::pg_catalog.regprocedure,
      'public.protected_revoke_all_user_sessions(uuid,uuid,uuid)'::pg_catalog.regprocedure,
      'public.protected_lock_entry_actor(uuid,uuid,uuid)'::pg_catalog.regprocedure
    ) AND (p.proowner <> owner_oid OR NOT p.prosecdef
      OR NOT COALESCE(p.proconfig @> ARRAY['search_path=pg_catalog, public'], FALSE))
  ) THEN
    RAISE EXCEPTION 'Identity boundary functions must be SECURITY DEFINER with the NOLOGIN owner and fixed search_path';
  END IF;
END;
$$;

-- P3-R5A operation workflow. Caller identities come only from the independently
-- authenticating worker and are revalidated in each protected function.
CREATE TABLE public.historical_reconciliation_operation_ledger (
  operation_id UUID PRIMARY KEY,
  transaction_id pg_catalog.xid8 NOT NULL,
  backend_pid INTEGER NOT NULL,
  canonicalization_version INTEGER NOT NULL CHECK (canonicalization_version = 1),
  actor_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  actor_session_id UUID NOT NULL REFERENCES public.refresh_tokens(id) ON DELETE RESTRICT,
  operation_name VARCHAR(64) NOT NULL,
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  batch_id UUID, batch_version INTEGER,
  request_hash BYTEA NOT NULL CHECK (pg_catalog.octet_length(request_hash) = 32),
  result_body JSONB,
  completed_at TIMESTAMPTZ,
  committed_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  CHECK ((batch_id IS NULL) = (batch_version IS NULL)),
  CHECK (pg_catalog.isfinite(committed_at)),
  CHECK (completed_at IS NULL OR pg_catalog.isfinite(completed_at)),
  CHECK ((result_body IS NULL) = (completed_at IS NULL)),
  FOREIGN KEY (batch_id, batch_version)
    REFERENCES public.historical_reconciliation_batches(batch_id, batch_version) ON DELETE RESTRICT
);

CREATE TABLE public.historical_reconciliation_designation_current (
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  designation_type VARCHAR(24) NOT NULL CHECK (designation_type IN ('coordinator','reviewer','rollback_operator')),
  target_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  active BOOLEAN NOT NULL,
  changed_by_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  changed_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  PRIMARY KEY (parish_id, designation_type, target_user_id),
  CHECK (pg_catalog.isfinite(changed_at))
);
CREATE UNIQUE INDEX historical_reconciliation_one_coordinator_uq
  ON public.historical_reconciliation_designation_current(parish_id)
  WHERE designation_type = 'coordinator' AND active;

CREATE TABLE public.historical_reconciliation_designation_events (
  event_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  designation_type VARCHAR(24) NOT NULL CHECK (designation_type IN ('coordinator','reviewer','rollback_operator')),
  target_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  action VARCHAR(16) NOT NULL CHECK (action IN ('designated','revoked')),
  actor_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  rationale VARCHAR(1000) NOT NULL CHECK (pg_catalog.length(rationale) BETWEEN 1 AND 1000 AND pg_catalog.btrim(rationale) <> ''),
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  CHECK (pg_catalog.isfinite(occurred_at))
);
CREATE INDEX historical_reconciliation_designation_history_idx
  ON public.historical_reconciliation_designation_events(parish_id,designation_type,target_user_id,occurred_at DESC);

CREATE TABLE public.historical_reconciliation_batch_participants (
  batch_id UUID NOT NULL, batch_version INTEGER NOT NULL,
  participant_role VARCHAR(24) NOT NULL CHECK (participant_role IN ('coordinator','creator','reviewer','approver','applier','rollback_operator')),
  participant_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  assigned_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  PRIMARY KEY (batch_id,batch_version,participant_role),
  FOREIGN KEY (batch_id,batch_version) REFERENCES public.historical_reconciliation_batches(batch_id,batch_version) ON DELETE RESTRICT,
  CHECK (pg_catalog.isfinite(assigned_at))
);

CREATE TABLE public.historical_reconciliation_selections (
  batch_id UUID NOT NULL, batch_version INTEGER NOT NULL, entry_id UUID NOT NULL, parish_id UUID NOT NULL,
  original_type TEXT, snapshot_sha256 BYTEA NOT NULL CHECK (pg_catalog.octet_length(snapshot_sha256)=32),
  selected_by_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  selected_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  PRIMARY KEY (batch_id,batch_version,entry_id),
  FOREIGN KEY (batch_id,batch_version) REFERENCES public.historical_reconciliation_batches(batch_id,batch_version) ON DELETE RESTRICT,
  CONSTRAINT historical_reconciliation_selections_entry_parish_fk
    FOREIGN KEY (entry_id,parish_id) REFERENCES public.entries(id,parish_id) ON DELETE RESTRICT,
  CHECK (snapshot_sha256 = public.historical_entry_type_snapshot_hash(original_type)),
  CHECK (pg_catalog.isfinite(selected_at))
);
CREATE INDEX historical_reconciliation_selection_scope_idx
  ON public.historical_reconciliation_selections(parish_id,batch_id,batch_version,entry_id);

CREATE TABLE public.historical_reconciliation_lifecycle_events (
  event_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  batch_id UUID NOT NULL, batch_version INTEGER NOT NULL,
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  event_type VARCHAR(32) NOT NULL CHECK (event_type IN ('coordinator_sponsored','invalidated','replacement_created','rollback_operator_replaced','closed','revocation_closed','cancelled','rollback_completed')),
  actor_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  related_user_id UUID REFERENCES public.users(id) ON DELETE RESTRICT,
  rationale VARCHAR(1000) NOT NULL CHECK (pg_catalog.length(rationale) BETWEEN 1 AND 1000 AND pg_catalog.btrim(rationale) <> ''),
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  FOREIGN KEY (batch_id,batch_version) REFERENCES public.historical_reconciliation_batches(batch_id,batch_version) ON DELETE RESTRICT,
  CHECK (pg_catalog.isfinite(occurred_at))
);
CREATE INDEX historical_reconciliation_lifecycle_scope_idx
  ON public.historical_reconciliation_lifecycle_events(batch_id,batch_version,occurred_at);

-- A revoked rollback operator is never overwritten in the participant ledger.
-- A platform operator may append a successor event for a partially applied
-- batch; only the latest currently designated successor may perform rollback.
CREATE TABLE public.historical_reconciliation_rollback_operator_replacement_events (
  replacement_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  batch_id UUID NOT NULL,
  batch_version INTEGER NOT NULL,
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  previous_operator_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  replacement_operator_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  authorized_by_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  rationale VARCHAR(1000) NOT NULL CHECK (pg_catalog.length(rationale) BETWEEN 1 AND 1000 AND pg_catalog.btrim(rationale) <> ''),
  operation_id UUID NOT NULL REFERENCES public.historical_reconciliation_operation_ledger(operation_id) ON DELETE RESTRICT,
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  FOREIGN KEY (batch_id,batch_version) REFERENCES public.historical_reconciliation_batches(batch_id,batch_version) ON DELETE RESTRICT,
  CHECK (previous_operator_user_id <> replacement_operator_user_id),
  CHECK (pg_catalog.isfinite(occurred_at))
);
CREATE INDEX historical_reconciliation_rollback_replacement_latest_idx
  ON public.historical_reconciliation_rollback_operator_replacement_events(batch_id,batch_version,occurred_at DESC,replacement_id DESC);

-- Ordinary API writes receive a one-row, one-operation permit only after the
-- protected function acquires the proper advisory gate and verifies actor,
-- session and tenant. The permit is transaction/backend bound and is retired
-- before commit; the API role cannot manipulate this table directly.
CREATE TABLE public.mass_register_api_write_permits (
  permit_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  transaction_id pg_catalog.xid8 NOT NULL,
  backend_pid INTEGER NOT NULL,
  target_relation OID NOT NULL,
  target_operation TEXT NOT NULL CHECK (target_operation IN ('INSERT','UPDATE','DELETE')),
  target_id UUID NOT NULL,
  actor_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  actor_session_id UUID NOT NULL REFERENCES public.refresh_tokens(id) ON DELETE RESTRICT,
  parish_id UUID NOT NULL REFERENCES public.parishes(id) ON DELETE RESTRICT,
  changes_mass_type BOOLEAN NOT NULL DEFAULT FALSE,
  consumed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  CHECK (target_relation IN ('public.entries'::pg_catalog.regclass,'public.mass_types'::pg_catalog.regclass)),
  CHECK ((target_relation='public.entries'::pg_catalog.regclass AND target_operation IN ('INSERT','UPDATE','DELETE'))
      OR (target_relation='public.mass_types'::pg_catalog.regclass AND target_operation IN ('INSERT','UPDATE','DELETE'))),
  CHECK (target_relation='public.entries'::pg_catalog.regclass OR NOT changes_mass_type),
  CHECK (consumed_at IS NULL OR pg_catalog.isfinite(consumed_at)),
  CHECK (pg_catalog.isfinite(created_at))
);
CREATE UNIQUE INDEX mass_register_api_write_permit_once_idx
  ON public.mass_register_api_write_permits(transaction_id,backend_pid,target_relation,target_operation,target_id);

CREATE TABLE public.historical_reconciliation_transition_permits (
  permit_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  transaction_id pg_catalog.xid8 NOT NULL, backend_pid INTEGER NOT NULL,
  operation_id UUID NOT NULL REFERENCES public.historical_reconciliation_operation_ledger(operation_id) ON DELETE RESTRICT,
  batch_id UUID NOT NULL, batch_version INTEGER NOT NULL, parish_id UUID NOT NULL, entry_id UUID NOT NULL,
  operation_kind VARCHAR(16) NOT NULL CHECK (operation_kind IN ('apply','rollback')),
  old_mass_type_id UUID, new_mass_type_id UUID, original_type TEXT,
  snapshot_sha256 BYTEA NOT NULL CHECK (pg_catalog.octet_length(snapshot_sha256)=32),
  actor_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  actor_session_id UUID NOT NULL REFERENCES public.refresh_tokens(id) ON DELETE RESTRICT,
  consumed_at TIMESTAMPTZ,
  CHECK ((operation_kind='apply' AND old_mass_type_id IS NULL AND new_mass_type_id IS NOT NULL)
      OR (operation_kind='rollback' AND old_mass_type_id IS NOT NULL AND new_mass_type_id IS NULL)),
  CHECK (consumed_at IS NULL OR pg_catalog.isfinite(consumed_at)),
  FOREIGN KEY (batch_id,batch_version) REFERENCES public.historical_reconciliation_batches(batch_id,batch_version) ON DELETE RESTRICT,
  FOREIGN KEY (entry_id,parish_id) REFERENCES public.entries(id,parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (old_mass_type_id,parish_id) REFERENCES public.mass_types(id,parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (new_mass_type_id,parish_id) REFERENCES public.mass_types(id,parish_id) ON DELETE RESTRICT,
  CHECK (snapshot_sha256 = public.historical_entry_type_snapshot_hash(original_type))
);
CREATE UNIQUE INDEX historical_reconciliation_transition_per_entry_tx_uq
  ON public.historical_reconciliation_transition_permits(transaction_id,backend_pid,entry_id);

CREATE FUNCTION public.consume_mass_register_api_write_permit()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_permit public.mass_register_api_write_permits%ROWTYPE;
        v_canonical_name TEXT;
BEGIN
  IF TG_TABLE_SCHEMA<>'public' OR TG_WHEN<>'BEFORE' OR TG_LEVEL<>'ROW' OR NOT (
    (TG_RELID='public.entries'::pg_catalog.regclass AND TG_NAME='trg_a_entries_api_write_guard'
      AND TG_OP IN ('INSERT','UPDATE','DELETE')) OR
    (TG_RELID='public.mass_types'::pg_catalog.regclass AND TG_NAME='trg_mass_types_api_write_guard'
      AND TG_OP IN ('INSERT','UPDATE','DELETE'))
  ) THEN RAISE EXCEPTION 'Invalid API write-guard trigger origin' USING ERRCODE='42501'; END IF;

  -- Reconciliation owns its own stricter permit and durable evidence path.
  -- Let that exact row transition reach the reconciliation guard unchanged.
  -- Keep entry-only record fields inside a relation-specific branch.
  -- PL/pgSQL may evaluate boolean terms in an order that touches NEW.mass_type_id
  -- even for a mass_types trigger, whose NEW record has no such field.
  IF TG_RELID='public.entries'::pg_catalog.regclass THEN
    IF TG_OP='UPDATE'
       AND NEW.mass_type_id IS DISTINCT FROM OLD.mass_type_id
       AND EXISTS (SELECT 1 FROM public.historical_reconciliation_transition_permits p
         WHERE p.transaction_id=pg_catalog.pg_current_xact_id() AND p.backend_pid=pg_catalog.pg_backend_pid()
           AND p.entry_id=OLD.id AND p.parish_id=OLD.parish_id AND p.consumed_at IS NULL) THEN
      RETURN NEW;
    END IF;
  END IF;

  SELECT p.* INTO v_permit FROM public.mass_register_api_write_permits p
  WHERE p.transaction_id=pg_catalog.pg_current_xact_id() AND p.backend_pid=pg_catalog.pg_backend_pid()
    AND p.target_relation=TG_RELID AND p.target_operation=TG_OP
    AND p.target_id=CASE WHEN TG_OP='INSERT' THEN NEW.id ELSE OLD.id END
    AND p.consumed_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Ordinary write requires a protected transaction-bound permit' USING ERRCODE='42501'; END IF;

  IF TG_RELID='public.entries'::pg_catalog.regclass THEN
    IF TG_OP='INSERT' THEN
      IF NEW.user_id IS DISTINCT FROM v_permit.actor_user_id OR NEW.parish_id IS DISTINCT FROM v_permit.parish_id THEN
        RAISE EXCEPTION 'Entry permit scope does not match inserted row' USING ERRCODE='42501';
      END IF;
      IF NEW.mass_type_id IS NULL THEN
        RAISE EXCEPTION 'New entries require a parish-owned Mass Type' USING ERRCODE='23514';
      END IF;
      SELECT m.name INTO v_canonical_name FROM public.mass_types m
        WHERE m.id=NEW.mass_type_id AND m.parish_id=NEW.parish_id;
      IF NOT FOUND OR NEW.type IS DISTINCT FROM v_canonical_name THEN
        RAISE EXCEPTION 'Entry Mass Type snapshot must match the parish catalogue' USING ERRCODE='23514';
      END IF;
    ELSE
      IF OLD.user_id IS DISTINCT FROM v_permit.actor_user_id OR OLD.parish_id IS DISTINCT FROM v_permit.parish_id THEN
        RAISE EXCEPTION 'Entry permit scope does not match existing row' USING ERRCODE='42501';
      END IF;
      IF TG_OP='UPDATE' AND (NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.parish_id IS DISTINCT FROM OLD.parish_id) THEN
        RAISE EXCEPTION 'Entry ownership cannot be changed' USING ERRCODE='42501';
      END IF;
      IF TG_OP='UPDATE' AND NEW.mass_type_id IS NOT DISTINCT FROM OLD.mass_type_id
         AND NEW.type IS DISTINCT FROM OLD.type THEN
        RAISE EXCEPTION 'Historical entry type snapshots cannot be changed by ordinary edits' USING ERRCODE='23514';
      END IF;
      IF TG_OP='UPDATE' AND NEW.mass_type_id IS DISTINCT FROM OLD.mass_type_id THEN
        IF NEW.mass_type_id IS NULL THEN
          RAISE EXCEPTION 'Ordinary edits cannot clear a Mass Type relationship' USING ERRCODE='23514';
        END IF;
        SELECT m.name INTO v_canonical_name FROM public.mass_types m
          WHERE m.id=NEW.mass_type_id AND m.parish_id=NEW.parish_id;
        IF NOT FOUND OR NEW.type IS DISTINCT FROM v_canonical_name THEN
          RAISE EXCEPTION 'Entry Mass Type snapshot must match the parish catalogue' USING ERRCODE='23514';
        END IF;
      END IF;
      IF TG_OP='UPDATE' AND NEW.mass_type_id IS DISTINCT FROM OLD.mass_type_id
         AND EXISTS (SELECT 1 FROM public.historical_reconciliation_selections s WHERE s.entry_id=OLD.id) THEN
        RAISE EXCEPTION 'Entry is selected for historical reconciliation' USING ERRCODE='P0114';
      END IF;
      IF TG_OP='DELETE' AND EXISTS (SELECT 1 FROM public.historical_reconciliation_selections s WHERE s.entry_id=OLD.id) THEN
        RAISE EXCEPTION 'Entry is selected for historical reconciliation' USING ERRCODE='P0114';
      END IF;
    END IF;
  ELSE
    IF TG_OP='INSERT' THEN
      IF NEW.parish_id IS DISTINCT FROM v_permit.parish_id THEN
        RAISE EXCEPTION 'Mass Type permit scope does not match inserted row' USING ERRCODE='42501';
      END IF;
    ELSE
      IF OLD.parish_id IS DISTINCT FROM v_permit.parish_id OR (TG_OP='UPDATE' AND NEW.parish_id IS DISTINCT FROM OLD.parish_id) THEN
        RAISE EXCEPTION 'Mass Type permit scope does not match row' USING ERRCODE='42501';
      END IF;
      IF OLD.is_default AND TG_OP IN ('UPDATE','DELETE') THEN
        RAISE EXCEPTION 'Default Mass Types cannot be renamed or deleted' USING ERRCODE='23514';
      END IF;
    END IF;
  END IF;

  UPDATE public.mass_register_api_write_permits SET consumed_at=pg_catalog.clock_timestamp()
  WHERE permit_id=v_permit.permit_id AND consumed_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Ordinary write permit was already consumed' USING ERRCODE='42501'; END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END $$;

CREATE FUNCTION public.assert_mass_register_api_write_permit_consumed()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
  IF TG_RELID<>'public.mass_register_api_write_permits'::pg_catalog.regclass
     OR TG_NAME<>'trg_mass_register_api_write_permit_commit_check'
     OR TG_OP<>'INSERT' OR TG_WHEN<>'AFTER' OR TG_LEVEL<>'ROW' THEN
    RAISE EXCEPTION 'Invalid deferred API write permit trigger origin' USING ERRCODE='42501';
  END IF;
  IF NEW.transaction_id<>pg_catalog.pg_current_xact_id() OR NEW.backend_pid<>pg_catalog.pg_backend_pid()
     OR NOT EXISTS (SELECT 1 FROM public.mass_register_api_write_permits p WHERE p.permit_id=NEW.permit_id
       AND p.transaction_id=pg_catalog.pg_current_xact_id() AND p.backend_pid=pg_catalog.pg_backend_pid()
       AND p.consumed_at IS NOT NULL) THEN
    RAISE EXCEPTION 'Unconsumed API write permit cannot commit' USING ERRCODE='23514';
  END IF;
  DELETE FROM public.mass_register_api_write_permits p WHERE p.permit_id=NEW.permit_id
    AND p.transaction_id=pg_catalog.pg_current_xact_id() AND p.backend_pid=pg_catalog.pg_backend_pid()
    AND p.consumed_at IS NOT NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Consumed API write permit could not be retired' USING ERRCODE='23514'; END IF;
  RETURN NULL;
END $$;

CREATE TRIGGER trg_a_entries_api_write_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.entries FOR EACH ROW
  EXECUTE FUNCTION public.consume_mass_register_api_write_permit();
CREATE TRIGGER trg_mass_types_api_write_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.mass_types FOR EACH ROW
  EXECUTE FUNCTION public.consume_mass_register_api_write_permit();
CREATE CONSTRAINT TRIGGER trg_mass_register_api_write_permit_commit_check
  AFTER INSERT ON public.mass_register_api_write_permits DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.assert_mass_register_api_write_permit_consumed();

CREATE FUNCTION public.protected_authorize_entry_write(
  p_actor_user_id UUID,p_actor_session_id UUID,p_parish_id UUID,p_entry_id UUID,
  p_operation TEXT,p_changes_mass_type BOOLEAN DEFAULT FALSE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_role TEXT; v_owner UUID; v_parish UUID;
BEGIN
  IF p_operation NOT IN ('INSERT','UPDATE','DELETE') OR p_entry_id IS NULL
     OR (p_operation<>'UPDATE' AND p_changes_mass_type) THEN
    RAISE EXCEPTION 'Invalid ordinary entry write authorization request' USING ERRCODE='22023';
  END IF;
  SELECT public.protected_lock_entry_actor(p_actor_user_id,p_actor_session_id,p_parish_id) INTO v_role;
  IF p_operation='INSERT' THEN
    IF EXISTS(SELECT 1 FROM public.entries e WHERE e.id=p_entry_id) THEN
      RAISE EXCEPTION 'Entry identifier already exists' USING ERRCODE='23505';
    END IF;
  ELSE
    SELECT e.user_id,e.parish_id INTO v_owner,v_parish FROM public.entries e WHERE e.id=p_entry_id FOR UPDATE;
    IF NOT FOUND OR v_owner IS DISTINCT FROM p_actor_user_id OR v_parish IS DISTINCT FROM p_parish_id THEN
      RAISE EXCEPTION 'Entry not found' USING ERRCODE='P0104';
    END IF;
    IF EXISTS(SELECT 1 FROM public.historical_reconciliation_selections s WHERE s.entry_id=p_entry_id)
       AND (p_operation='DELETE' OR p_changes_mass_type) THEN
      RAISE EXCEPTION 'Entry is selected for historical reconciliation' USING ERRCODE='P0114';
    END IF;
  END IF;
  INSERT INTO public.mass_register_api_write_permits(transaction_id,backend_pid,target_relation,target_operation,
    target_id,actor_user_id,actor_session_id,parish_id,changes_mass_type)
  VALUES(pg_catalog.pg_current_xact_id(),pg_catalog.pg_backend_pid(),'public.entries'::pg_catalog.regclass,
    p_operation,p_entry_id,p_actor_user_id,p_actor_session_id,p_parish_id,p_changes_mass_type);
END $$;

CREATE FUNCTION public.protected_authorize_mass_type_write(
  p_actor_user_id UUID,p_actor_session_id UUID,p_parish_id UUID,p_mass_type_id UUID,p_operation TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_role TEXT; v_is_default BOOLEAN;
BEGIN
  IF p_operation NOT IN ('INSERT','UPDATE','DELETE') OR p_mass_type_id IS NULL THEN
    RAISE EXCEPTION 'Invalid Mass Type write authorization request' USING ERRCODE='22023';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(741205,92008);
  SELECT public.protected_lock_entry_actor(p_actor_user_id,p_actor_session_id,p_parish_id) INTO v_role;
  IF v_role IS DISTINCT FROM 'admin' THEN RAISE EXCEPTION 'Parish administrator is required' USING ERRCODE='42501'; END IF;
  IF p_operation='INSERT' THEN
    IF EXISTS(SELECT 1 FROM public.mass_types m WHERE m.id=p_mass_type_id) THEN
      RAISE EXCEPTION 'Mass Type identifier already exists' USING ERRCODE='23505';
    END IF;
  ELSE
    SELECT m.is_default INTO v_is_default FROM public.mass_types m
      WHERE m.id=p_mass_type_id AND m.parish_id=p_parish_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Mass Type not found' USING ERRCODE='P0104'; END IF;
    IF v_is_default THEN RAISE EXCEPTION 'Default Mass Types cannot be renamed or deleted' USING ERRCODE='P0112'; END IF;
    IF p_operation='DELETE' AND EXISTS(
      SELECT 1 FROM public.entries e JOIN public.mass_type_name_history h
        ON h.parish_id=e.parish_id AND pg_catalog.lower(h.name)=pg_catalog.lower(e.type)
      WHERE h.mass_type_id=p_mass_type_id AND e.parish_id=p_parish_id AND e.mass_type_id IS NULL
    ) THEN RAISE EXCEPTION 'Mass Type is referenced by historical entries' USING ERRCODE='P0113'; END IF;
  END IF;
  INSERT INTO public.mass_register_api_write_permits(transaction_id,backend_pid,target_relation,target_operation,
    target_id,actor_user_id,actor_session_id,parish_id)
  VALUES(pg_catalog.pg_current_xact_id(),pg_catalog.pg_backend_pid(),'public.mass_types'::pg_catalog.regclass,
    p_operation,p_mass_type_id,p_actor_user_id,p_actor_session_id,p_parish_id);
END $$;

CREATE TABLE public.historical_reconciliation_transition_evidence (
  evidence_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  -- The ephemeral permit is deleted by its deferred commit check; retain its
  -- immutable UUID as evidence without an FK that would prevent retirement.
  permit_id UUID NOT NULL UNIQUE,
  operation_id UUID NOT NULL REFERENCES public.historical_reconciliation_operation_ledger(operation_id) ON DELETE RESTRICT,
  batch_id UUID NOT NULL, batch_version INTEGER NOT NULL, parish_id UUID NOT NULL, entry_id UUID NOT NULL,
  operation_kind VARCHAR(16) NOT NULL CHECK (operation_kind IN ('apply','rollback')),
  old_mass_type_id UUID, new_mass_type_id UUID, original_type TEXT,
  snapshot_sha256 BYTEA NOT NULL CHECK (pg_catalog.octet_length(snapshot_sha256)=32),
  actor_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  actor_session_id UUID NOT NULL REFERENCES public.refresh_tokens(id) ON DELETE RESTRICT,
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  FOREIGN KEY (batch_id,batch_version) REFERENCES public.historical_reconciliation_batches(batch_id,batch_version) ON DELETE RESTRICT,
  FOREIGN KEY (entry_id,parish_id) REFERENCES public.entries(id,parish_id) ON DELETE RESTRICT,
  CHECK (snapshot_sha256 = public.historical_entry_type_snapshot_hash(original_type)),
  CHECK (pg_catalog.isfinite(occurred_at))
);

CREATE TABLE public.historical_reconciliation_rollback_evidence (
  rollback_id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  batch_id UUID NOT NULL, batch_version INTEGER NOT NULL, parish_id UUID NOT NULL, entry_id UUID NOT NULL,
  original_transition_evidence_id UUID NOT NULL REFERENCES public.historical_reconciliation_transition_evidence(evidence_id) ON DELETE RESTRICT,
  mass_type_id UUID NOT NULL, original_type TEXT,
  snapshot_sha256 BYTEA NOT NULL CHECK (pg_catalog.octet_length(snapshot_sha256)=32),
  rollback_operator_user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  rollback_session_id UUID NOT NULL REFERENCES public.refresh_tokens(id) ON DELETE RESTRICT,
  operation_id UUID NOT NULL REFERENCES public.historical_reconciliation_operation_ledger(operation_id) ON DELETE RESTRICT,
  rolled_back_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  FOREIGN KEY (batch_id,batch_version) REFERENCES public.historical_reconciliation_batches(batch_id,batch_version) ON DELETE RESTRICT,
  FOREIGN KEY (entry_id,parish_id) REFERENCES public.entries(id,parish_id) ON DELETE RESTRICT,
  FOREIGN KEY (mass_type_id,parish_id) REFERENCES public.mass_types(id,parish_id) ON DELETE RESTRICT,
  CHECK (snapshot_sha256 = public.historical_entry_type_snapshot_hash(original_type)),
  CHECK (pg_catalog.isfinite(rolled_back_at)), UNIQUE (original_transition_evidence_id)
);

CREATE FUNCTION public.reject_historical_reconciliation_append_only()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  IF TG_TABLE_SCHEMA <> 'public' OR NOT (TG_RELID IN (
       'public.historical_reconciliation_operation_ledger'::pg_catalog.regclass,
       'public.historical_reconciliation_designation_events'::pg_catalog.regclass,
       'public.historical_reconciliation_batch_participants'::pg_catalog.regclass,
       'public.historical_reconciliation_selections'::pg_catalog.regclass,
       'public.historical_reconciliation_lifecycle_events'::pg_catalog.regclass,
       'public.historical_reconciliation_rollback_operator_replacement_events'::pg_catalog.regclass,
       'public.historical_reconciliation_transition_evidence'::pg_catalog.regclass,
       'public.historical_reconciliation_rollback_evidence'::pg_catalog.regclass)) THEN
    RAISE EXCEPTION 'Invalid append-only trigger relation' USING ERRCODE='42501';
  END IF;
  IF TG_RELID='public.historical_reconciliation_operation_ledger'::pg_catalog.regclass
     AND TG_OP='UPDATE' AND TG_LEVEL='ROW' AND TG_WHEN='BEFORE'
     AND OLD.result_body IS NULL AND OLD.completed_at IS NULL
     AND NEW.operation_id=OLD.operation_id AND NEW.transaction_id=OLD.transaction_id
     AND NEW.backend_pid=OLD.backend_pid AND NEW.actor_user_id=OLD.actor_user_id
     AND NEW.actor_session_id=OLD.actor_session_id AND NEW.operation_name=OLD.operation_name
     AND NEW.parish_id=OLD.parish_id AND NEW.batch_id IS NOT DISTINCT FROM OLD.batch_id
     AND NEW.batch_version IS NOT DISTINCT FROM OLD.batch_version
     AND NEW.canonicalization_version=OLD.canonicalization_version AND NEW.request_hash=OLD.request_hash
     AND NEW.result_body IS NOT NULL AND NEW.completed_at IS NOT NULL THEN
    RETURN NEW;
  END IF;
  IF TG_OP IN ('UPDATE','DELETE') AND TG_LEVEL='ROW' AND TG_WHEN='BEFORE' THEN
    RAISE EXCEPTION 'Reconciliation evidence is append-only' USING ERRCODE='42501';
  ELSIF TG_OP='TRUNCATE' AND TG_LEVEL='STATEMENT' AND TG_WHEN='BEFORE' THEN
    RAISE EXCEPTION 'Reconciliation evidence is append-only' USING ERRCODE='42501';
  END IF;
  RAISE EXCEPTION 'Invalid append-only trigger operation' USING ERRCODE='42501';
END;
$$;
DO $$ DECLARE t TEXT; BEGIN
  FOREACH t IN ARRAY ARRAY['historical_reconciliation_operation_ledger','historical_reconciliation_designation_events',
    'historical_reconciliation_batch_participants','historical_reconciliation_selections',
    'historical_reconciliation_lifecycle_events','historical_reconciliation_rollback_operator_replacement_events',
    'historical_reconciliation_transition_evidence',
    'historical_reconciliation_rollback_evidence'] LOOP
    -- PostgreSQL identifiers are limited to 63 bytes. Hash the table name so
    -- the row and statement trigger names remain short and collision-resistant.
    EXECUTE pg_catalog.format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.reject_historical_reconciliation_append_only()', 'trg_hr_'||pg_catalog.substr(pg_catalog.md5(t),1,12)||'_ao',t);
    EXECUTE pg_catalog.format('CREATE TRIGGER %I BEFORE TRUNCATE ON public.%I FOR EACH STATEMENT EXECUTE FUNCTION public.reject_historical_reconciliation_append_only()', 'trg_hr_'||pg_catalog.substr(pg_catalog.md5(t),1,12)||'_nt',t);
  END LOOP;
END $$;

CREATE FUNCTION public.assert_historical_reconciliation_six_participants(
  p_coordinator UUID,p_creator UUID,p_reviewer UUID,p_approver UUID,p_applier UUID,p_rollback UUID)
RETURNS BOOLEAN LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,public AS $$
BEGIN
  IF p_coordinator IS NULL OR p_creator IS NULL OR p_reviewer IS NULL OR p_approver IS NULL OR p_applier IS NULL OR p_rollback IS NULL
     OR p_coordinator=p_creator OR p_coordinator=p_reviewer OR p_coordinator=p_approver OR p_coordinator=p_applier OR p_coordinator=p_rollback
     OR p_creator=p_reviewer OR p_creator=p_approver OR p_creator=p_applier OR p_creator=p_rollback
     OR p_reviewer=p_approver OR p_reviewer=p_applier OR p_reviewer=p_rollback
     OR p_approver=p_applier OR p_approver=p_rollback OR p_applier=p_rollback THEN
    RAISE EXCEPTION 'All six reconciliation participants must be distinct' USING ERRCODE='23514';
  END IF;
  RETURN TRUE;
END $$;

CREATE FUNCTION public.lock_historical_reconciliation_actor(
  p_actor UUID,p_session UUID,p_parish UUID,p_users UUID[] DEFAULT ARRAY[]::UUID[])
RETURNS TABLE(actor_role TEXT,actor_parish UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_id UUID; v_role TEXT; v_actor_parish UUID; v_status TEXT; v_session UUID;
BEGIN
  IF p_actor IS NULL OR p_session IS NULL OR p_parish IS NULL THEN RAISE EXCEPTION 'Verified actor, session and parish are required' USING ERRCODE='42501'; END IF;
  FOR v_id IN SELECT DISTINCT x.id FROM unnest(COALESCE(p_users,ARRAY[]::UUID[])||ARRAY[p_actor]) x(id) WHERE x.id IS NOT NULL ORDER BY x.id LOOP
    -- Role and parish state is serialized by the shared/exclusive advisory
    -- gate. Avoid row-locking reads here: the reconciliation owner deliberately
    -- has no UPDATE privilege on users.
    PERFORM 1 FROM public.users u WHERE u.id=v_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Account is unavailable' USING ERRCODE='42501'; END IF;
  END LOOP;
  SELECT u.role::TEXT,u.parish_id INTO v_role,v_actor_parish FROM public.users u WHERE u.id=p_actor;
  FOR v_id IN SELECT DISTINCT x.id FROM unnest(ARRAY[v_actor_parish,p_parish]) x(id) WHERE x.id IS NOT NULL ORDER BY x.id LOOP
    SELECT p.status INTO v_status FROM public.parishes p WHERE p.id=v_id FOR SHARE;
    IF NOT FOUND OR v_status<>'active' THEN RAISE EXCEPTION 'Parish is unavailable' USING ERRCODE='42501'; END IF;
  END LOOP;
  SELECT rt.id INTO v_session FROM public.refresh_tokens rt WHERE rt.id=p_session AND rt.user_id=p_actor
    AND rt.revoked_at IS NULL AND rt.expires_at>pg_catalog.clock_timestamp() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Verified session is no longer active' USING ERRCODE='42501'; END IF;
  IF v_role='platform_operator' THEN
    IF v_actor_parish IS NOT NULL THEN RAISE EXCEPTION 'Invalid operator membership' USING ERRCODE='42501'; END IF;
  ELSIF v_role IN ('admin','user') THEN
    IF v_actor_parish IS DISTINCT FROM p_parish THEN RAISE EXCEPTION 'Parish membership is unavailable' USING ERRCODE='42501'; END IF;
  ELSE RAISE EXCEPTION 'Actor role is unavailable' USING ERRCODE='42501'; END IF;
  RETURN QUERY SELECT v_role,v_actor_parish;
END $$;

CREATE FUNCTION public.assign_historical_reconciliation_participant(
  p_batch_id UUID,p_batch_version INTEGER,p_role TEXT,p_user_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_existing UUID; v_coordinator UUID; v_creator UUID; v_reviewer UUID; v_approver UUID; v_applier UUID; v_rollback UUID; r RECORD;
BEGIN
  IF p_role NOT IN ('coordinator','creator','reviewer','approver','applier','rollback_operator') OR p_user_id IS NULL THEN
    RAISE EXCEPTION 'Invalid reconciliation participant' USING ERRCODE='23514';
  END IF;
  SELECT participant_user_id INTO v_existing FROM public.historical_reconciliation_batch_participants
  WHERE batch_id=p_batch_id AND batch_version=p_batch_version AND participant_role=p_role;
  IF FOUND THEN
    IF v_existing IS DISTINCT FROM p_user_id THEN RAISE EXCEPTION 'Participant cannot be replaced in a batch version' USING ERRCODE='23514'; END IF;
    RETURN;
  END IF;
  FOR r IN SELECT participant_role,participant_user_id FROM public.historical_reconciliation_batch_participants
    WHERE batch_id=p_batch_id AND batch_version=p_batch_version LOOP
    CASE r.participant_role
      WHEN 'coordinator' THEN v_coordinator:=r.participant_user_id;
      WHEN 'creator' THEN v_creator:=r.participant_user_id;
      WHEN 'reviewer' THEN v_reviewer:=r.participant_user_id;
      WHEN 'approver' THEN v_approver:=r.participant_user_id;
      WHEN 'applier' THEN v_applier:=r.participant_user_id;
      WHEN 'rollback_operator' THEN v_rollback:=r.participant_user_id;
    END CASE;
  END LOOP;
  CASE p_role
    WHEN 'coordinator' THEN v_coordinator:=p_user_id;
    WHEN 'creator' THEN v_creator:=p_user_id;
    WHEN 'reviewer' THEN v_reviewer:=p_user_id;
    WHEN 'approver' THEN v_approver:=p_user_id;
    WHEN 'applier' THEN v_applier:=p_user_id;
    WHEN 'rollback_operator' THEN v_rollback:=p_user_id;
  END CASE;
  IF (v_coordinator IS NOT NULL AND v_creator IS NOT NULL AND v_coordinator=v_creator)
     OR (v_coordinator IS NOT NULL AND v_reviewer IS NOT NULL AND v_coordinator=v_reviewer)
     OR (v_coordinator IS NOT NULL AND v_approver IS NOT NULL AND v_coordinator=v_approver)
     OR (v_coordinator IS NOT NULL AND v_applier IS NOT NULL AND v_coordinator=v_applier)
     OR (v_coordinator IS NOT NULL AND v_rollback IS NOT NULL AND v_coordinator=v_rollback)
     OR (v_creator IS NOT NULL AND v_reviewer IS NOT NULL AND v_creator=v_reviewer)
     OR (v_creator IS NOT NULL AND v_approver IS NOT NULL AND v_creator=v_approver)
     OR (v_creator IS NOT NULL AND v_applier IS NOT NULL AND v_creator=v_applier)
     OR (v_creator IS NOT NULL AND v_rollback IS NOT NULL AND v_creator=v_rollback)
     OR (v_reviewer IS NOT NULL AND v_approver IS NOT NULL AND v_reviewer=v_approver)
     OR (v_reviewer IS NOT NULL AND v_applier IS NOT NULL AND v_reviewer=v_applier)
     OR (v_reviewer IS NOT NULL AND v_rollback IS NOT NULL AND v_reviewer=v_rollback)
     OR (v_approver IS NOT NULL AND v_applier IS NOT NULL AND v_approver=v_applier)
     OR (v_approver IS NOT NULL AND v_rollback IS NOT NULL AND v_approver=v_rollback)
     OR (v_applier IS NOT NULL AND v_rollback IS NOT NULL AND v_applier=v_rollback) THEN
    RAISE EXCEPTION 'All assigned reconciliation participants must be distinct' USING ERRCODE='23514';
  END IF;
  INSERT INTO public.historical_reconciliation_batch_participants(batch_id,batch_version,participant_role,participant_user_id)
    VALUES(p_batch_id,p_batch_version,p_role,p_user_id);
END $$;

CREATE FUNCTION public.assert_historical_reconciliation_json_keys(p_object JSONB,p_expected TEXT[])
RETURNS VOID LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,public AS $$
BEGIN
  IF pg_catalog.jsonb_typeof(p_object)<>'object'
     OR EXISTS(SELECT 1 FROM pg_catalog.jsonb_object_keys(p_object) AS keys(key) WHERE NOT (key=ANY(p_expected)))
     OR EXISTS(SELECT 1 FROM unnest(p_expected) AS expected(key) WHERE NOT (p_object ? key)) THEN
    RAISE EXCEPTION 'Reconciliation operation payload has missing or unknown fields' USING ERRCODE='22023';
  END IF;
END $$;

CREATE FUNCTION public.historical_reconciliation_is_designated(p_parish UUID,p_type TEXT,p_user UUID)
RETURNS BOOLEAN LANGUAGE SQL STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
  SELECT EXISTS(SELECT 1 FROM public.historical_reconciliation_designation_current d
    WHERE d.parish_id=p_parish AND d.designation_type=p_type AND d.target_user_id=p_user AND d.active)
$$;

CREATE FUNCTION public.historical_reconciliation_participant(p_batch UUID,p_version INTEGER,p_role TEXT)
RETURNS UUID LANGUAGE SQL STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
  SELECT p.participant_user_id FROM public.historical_reconciliation_batch_participants p
  WHERE p.batch_id=p_batch AND p.batch_version=p_version AND p.participant_role=p_role
$$;

CREATE FUNCTION public.consume_historical_reconciliation_transition_permit()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_permit public.historical_reconciliation_transition_permits%ROWTYPE;
BEGIN
  IF TG_RELID<>'public.entries'::pg_catalog.regclass OR TG_TABLE_SCHEMA<>'public'
     OR TG_NAME<>'trg_historical_reconciliation_entry_transition_permit'
     OR TG_OP<>'UPDATE' OR TG_WHEN<>'BEFORE' OR TG_LEVEL<>'ROW' THEN
    RAISE EXCEPTION 'Invalid reconciliation entry trigger origin' USING ERRCODE='42501';
  END IF;
  IF NEW.mass_type_id IS NOT DISTINCT FROM OLD.mass_type_id THEN RETURN NEW; END IF;
  SELECT p.* INTO v_permit FROM public.historical_reconciliation_transition_permits p
  WHERE p.transaction_id=pg_catalog.pg_current_xact_id() AND p.backend_pid=pg_catalog.pg_backend_pid()
    AND p.entry_id=OLD.id AND p.parish_id=OLD.parish_id AND p.consumed_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RETURN NEW; END IF;
  IF NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.parish_id IS DISTINCT FROM OLD.parish_id
     OR NEW.type IS DISTINCT FROM OLD.type OR OLD.type IS DISTINCT FROM v_permit.original_type
     OR public.historical_entry_type_snapshot_hash(OLD.type) IS DISTINCT FROM v_permit.snapshot_sha256
     OR OLD.mass_type_id IS DISTINCT FROM v_permit.old_mass_type_id
     OR NEW.mass_type_id IS DISTINCT FROM v_permit.new_mass_type_id THEN
    RAISE EXCEPTION 'Entry change does not match the reconciliation permit' USING ERRCODE='23514';
  END IF;
  UPDATE public.historical_reconciliation_transition_permits SET consumed_at=pg_catalog.clock_timestamp()
  WHERE permit_id=v_permit.permit_id AND consumed_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation permit was already consumed' USING ERRCODE='23514'; END IF;
  RETURN NEW;
END $$;

CREATE FUNCTION public.capture_historical_reconciliation_transition()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_permit public.historical_reconciliation_transition_permits%ROWTYPE; v_original UUID;
BEGIN
  IF TG_RELID<>'public.entries'::pg_catalog.regclass OR TG_TABLE_SCHEMA<>'public'
     OR TG_NAME<>'trg_historical_reconciliation_transition_evidence'
     OR TG_OP<>'UPDATE' OR TG_WHEN<>'AFTER' OR TG_LEVEL<>'ROW' THEN
    RAISE EXCEPTION 'Invalid reconciliation transition trigger origin' USING ERRCODE='42501';
  END IF;
  IF NEW.mass_type_id IS NOT DISTINCT FROM OLD.mass_type_id THEN RETURN NULL; END IF;
  SELECT p.* INTO v_permit FROM public.historical_reconciliation_transition_permits p
  WHERE p.transaction_id=pg_catalog.pg_current_xact_id() AND p.backend_pid=pg_catalog.pg_backend_pid()
    AND p.entry_id=OLD.id AND p.parish_id=OLD.parish_id AND p.consumed_at IS NOT NULL FOR UPDATE;
  IF NOT FOUND THEN
    IF EXISTS(SELECT 1 FROM public.historical_reconciliation_selections s WHERE s.entry_id=OLD.id) THEN
      RAISE EXCEPTION 'Selected reconciliation entry changed without reconciliation proof' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
  END IF;
  IF NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.parish_id IS DISTINCT FROM OLD.parish_id
     OR NEW.type IS DISTINCT FROM OLD.type OR OLD.type IS DISTINCT FROM v_permit.original_type
     OR OLD.mass_type_id IS DISTINCT FROM v_permit.old_mass_type_id
     OR NEW.mass_type_id IS DISTINCT FROM v_permit.new_mass_type_id THEN
    RAISE EXCEPTION 'Transition lacks matching consumed proof' USING ERRCODE='23514';
  END IF;
  INSERT INTO public.historical_reconciliation_transition_evidence
    (permit_id,operation_id,batch_id,batch_version,parish_id,entry_id,operation_kind,old_mass_type_id,new_mass_type_id,
     original_type,snapshot_sha256,actor_user_id,actor_session_id)
  VALUES(v_permit.permit_id,v_permit.operation_id,v_permit.batch_id,v_permit.batch_version,v_permit.parish_id,v_permit.entry_id,
     v_permit.operation_kind,v_permit.old_mass_type_id,v_permit.new_mass_type_id,v_permit.original_type,
     v_permit.snapshot_sha256,v_permit.actor_user_id,v_permit.actor_session_id);
  IF v_permit.operation_kind='rollback' THEN
    SELECT e.evidence_id INTO v_original FROM public.historical_reconciliation_transition_evidence e
    WHERE e.batch_id=v_permit.batch_id AND e.batch_version=v_permit.batch_version AND e.entry_id=v_permit.entry_id
      AND e.operation_kind='apply' AND e.new_mass_type_id=v_permit.old_mass_type_id
      AND e.snapshot_sha256=v_permit.snapshot_sha256 ORDER BY e.occurred_at DESC LIMIT 1;
    IF v_original IS NULL THEN RAISE EXCEPTION 'Rollback lacks exact application evidence' USING ERRCODE='23514'; END IF;
    INSERT INTO public.historical_reconciliation_rollback_evidence
      (batch_id,batch_version,parish_id,entry_id,original_transition_evidence_id,mass_type_id,original_type,
       snapshot_sha256,rollback_operator_user_id,rollback_session_id,operation_id)
    VALUES(v_permit.batch_id,v_permit.batch_version,v_permit.parish_id,v_permit.entry_id,v_original,
      v_permit.old_mass_type_id,v_permit.original_type,v_permit.snapshot_sha256,v_permit.actor_user_id,
      v_permit.actor_session_id,v_permit.operation_id);
  END IF;
  RETURN NULL;
END $$;

CREATE FUNCTION public.assert_historical_reconciliation_transition_consumed()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
  IF TG_RELID<>'public.historical_reconciliation_transition_permits'::pg_catalog.regclass
     OR TG_NAME<>'trg_historical_reconciliation_transition_commit_check'
     OR TG_OP<>'INSERT' OR TG_WHEN<>'AFTER' OR TG_LEVEL<>'ROW' THEN
    RAISE EXCEPTION 'Invalid deferred transition trigger origin' USING ERRCODE='42501';
  END IF;
  IF NEW.transaction_id<>pg_catalog.pg_current_xact_id() OR NEW.backend_pid<>pg_catalog.pg_backend_pid()
     OR NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_transition_permits p
       JOIN public.historical_reconciliation_transition_evidence e ON e.permit_id=p.permit_id
       WHERE p.permit_id=NEW.permit_id AND p.consumed_at IS NOT NULL
         AND p.transaction_id=pg_catalog.pg_current_xact_id() AND p.backend_pid=pg_catalog.pg_backend_pid()) THEN
    RAISE EXCEPTION 'Missing, unconsumed or unproved transition permit' USING ERRCODE='23514';
  END IF;
  DELETE FROM public.historical_reconciliation_transition_permits p WHERE p.permit_id=NEW.permit_id
    AND p.transaction_id=pg_catalog.pg_current_xact_id() AND p.backend_pid=pg_catalog.pg_backend_pid() AND p.consumed_at IS NOT NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Transition permit could not be retired' USING ERRCODE='23514'; END IF;
  RETURN NULL;
END $$;

CREATE TRIGGER trg_historical_reconciliation_entry_transition_permit
  BEFORE UPDATE OF mass_type_id ON public.entries FOR EACH ROW EXECUTE FUNCTION public.consume_historical_reconciliation_transition_permit();
CREATE TRIGGER trg_historical_reconciliation_transition_evidence
  AFTER UPDATE OF mass_type_id ON public.entries FOR EACH ROW EXECUTE FUNCTION public.capture_historical_reconciliation_transition();
CREATE CONSTRAINT TRIGGER trg_historical_reconciliation_transition_commit_check
  AFTER INSERT ON public.historical_reconciliation_transition_permits DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.assert_historical_reconciliation_transition_consumed();

CREATE FUNCTION public.assert_historical_reconciliation_operation_completed()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
  IF TG_RELID<>'public.historical_reconciliation_operation_ledger'::pg_catalog.regclass
     OR TG_NAME<>'trg_historical_reconciliation_operation_commit_check'
     OR TG_OP<>'INSERT' OR TG_WHEN<>'AFTER' OR TG_LEVEL<>'ROW' THEN
    RAISE EXCEPTION 'Invalid deferred operation trigger origin' USING ERRCODE='42501';
  END IF;
  IF NEW.transaction_id<>pg_catalog.pg_current_xact_id() OR NEW.backend_pid<>pg_catalog.pg_backend_pid()
     OR NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_operation_ledger o
       WHERE o.operation_id=NEW.operation_id AND o.transaction_id=pg_catalog.pg_current_xact_id()
         AND o.backend_pid=pg_catalog.pg_backend_pid() AND o.result_body IS NOT NULL AND o.completed_at IS NOT NULL) THEN
    RAISE EXCEPTION 'Operation result reservation was not completed' USING ERRCODE='23514';
  END IF;
  RETURN NULL;
END $$;
CREATE CONSTRAINT TRIGGER trg_historical_reconciliation_operation_commit_check
  AFTER INSERT ON public.historical_reconciliation_operation_ledger DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.assert_historical_reconciliation_operation_completed();

-- Every already-assigned human role is revalidated while the dispatcher holds
-- sorted user locks and the shared/exclusive identity gate. Revocation can
-- permit explicit rollback, but never further application.
CREATE FUNCTION public.assert_historical_reconciliation_participant_authority(
  p_batch_id UUID,p_batch_version INTEGER,p_parish_id UUID,p_allow_revoked_review_roles BOOLEAN DEFAULT FALSE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT bp.participant_role,bp.participant_user_id,u.role::TEXT AS current_role,u.parish_id AS current_parish
    FROM public.historical_reconciliation_batch_participants bp
    JOIN public.users u ON u.id=bp.participant_user_id
    WHERE bp.batch_id=p_batch_id AND bp.batch_version=p_batch_version
    ORDER BY bp.participant_user_id,bp.participant_role
  LOOP
    IF r.participant_role IN ('creator','coordinator','reviewer') THEN
      IF r.current_role NOT IN ('admin','user') OR r.current_parish IS DISTINCT FROM p_parish_id THEN
        RAISE EXCEPTION 'Parish participant membership is no longer valid' USING ERRCODE='42501';
      END IF;
      IF r.participant_role='coordinator' AND NOT p_allow_revoked_review_roles
         AND NOT public.historical_reconciliation_is_designated(p_parish_id,'coordinator',r.participant_user_id) THEN
        RAISE EXCEPTION 'Coordinator designation is no longer active' USING ERRCODE='42501';
      END IF;
      IF r.participant_role='reviewer' AND NOT p_allow_revoked_review_roles
         AND NOT public.historical_reconciliation_is_designated(p_parish_id,'reviewer',r.participant_user_id) THEN
        RAISE EXCEPTION 'Reviewer designation is no longer active' USING ERRCODE='42501';
      END IF;
    ELSE
      IF r.participant_role='rollback_operator' AND p_allow_revoked_review_roles THEN
        -- The original rollback identity is immutable history after revocation
        -- or replacement. The live operator is checked by the rollback branch.
        CONTINUE;
      END IF;
      IF r.current_role IS DISTINCT FROM 'platform_operator' OR r.current_parish IS NOT NULL THEN
        RAISE EXCEPTION 'Platform participant status is no longer valid' USING ERRCODE='42501';
      END IF;
    END IF;
  END LOOP;
END;
$$;

CREATE FUNCTION public.execute_historical_reconciliation_operation(
  p_actor_user_id UUID,p_actor_session_id UUID,p_operation_id UUID,p_canonicalization_version INTEGER,
  p_operation TEXT,p_parish_id UUID,p_batch_id UUID,p_batch_version INTEGER,p_request JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE
  v_role TEXT; v_actor_parish UUID; v_hash BYTEA; v_old_hash BYTEA; v_old_result JSONB;
  v_users UUID[]:=ARRAY[]::UUID[]; v_ids UUID[]:=ARRAY[]::UUID[]; v_id UUID;
  v_target UUID; v_batch UUID; v_version INTEGER; v_parish UUID; v_type UUID;
  v_designation TEXT; v_action TEXT; v_target_role TEXT; v_target_parish UUID;
  v_creator UUID; v_coord UUID; v_reviewer UUID; v_approver UUID; v_applier UUID; v_rollback UUID;
  v_limit INTEGER; v_done INTEGER:=0; v_result JSONB; v_rec RECORD; v_entry public.entries%ROWTYPE;
  v_snapshot TEXT; v_snapshot_hash BYTEA; v_rationale TEXT; v_canonical_request JSONB; v_invalidated BOOLEAN;
BEGIN
  IF p_operation_id IS NULL OR p_actor_user_id IS NULL OR p_actor_session_id IS NULL OR p_parish_id IS NULL
     OR p_canonicalization_version<>1 OR pg_catalog.jsonb_typeof(p_request)<>'object' THEN
    RAISE EXCEPTION 'Invalid reconciliation operation envelope' USING ERRCODE='22023';
  END IF;
  IF p_operation NOT IN ('coordinator.designate','coordinator.revoke','reviewer.designate','reviewer.revoke',
      'rollback_operator.designate','rollback_operator.revoke','batch.create','batch.replace','batch.sponsor',
      'batch.rollback_operator.replace','decision.submit','batch.freeze','batch.approve','batch.apply','batch.rollback','batch.close','batch.cancel') THEN
    RAISE EXCEPTION 'Unknown reconciliation operation' USING ERRCODE='22023';
  END IF;
  IF p_operation IN ('batch.replace','batch.sponsor','batch.rollback_operator.replace','decision.submit',
       'batch.freeze','batch.approve','batch.apply','batch.rollback','batch.close','batch.cancel')
     AND (p_batch_id IS NULL OR p_batch_version IS NULL OR p_batch_version < 1) THEN
    RAISE EXCEPTION 'Batch operations require a valid batch and version scope' USING ERRCODE='22023';
  END IF;
  IF p_operation IN ('coordinator.designate','coordinator.revoke','reviewer.designate','reviewer.revoke',
      'rollback_operator.designate','rollback_operator.revoke') THEN
    PERFORM pg_catalog.pg_advisory_xact_lock(741205,92008);
  ELSE
    PERFORM pg_catalog.pg_advisory_xact_lock_shared(741205,92008);
  END IF;
  -- Gate-first, globally serialized operation UUID; collisions only serialize extra work.
  PERFORM pg_catalog.pg_advisory_xact_lock(741206,pg_catalog.hashtext(p_operation_id::TEXT));

  IF p_operation IN ('coordinator.designate','coordinator.revoke','reviewer.designate','reviewer.revoke','rollback_operator.designate','rollback_operator.revoke','batch.rollback_operator.replace') THEN
    PERFORM public.assert_historical_reconciliation_json_keys(p_request,ARRAY['targetUserId','rationale']);
    v_target:=(p_request->>'targetUserId')::UUID; v_rationale:=p_request->>'rationale';
    IF v_target IS NULL OR v_rationale IS NULL OR pg_catalog.length(v_rationale) NOT BETWEEN 1 AND 1000 OR pg_catalog.btrim(v_rationale)='' THEN
      RAISE EXCEPTION 'Invalid designation request' USING ERRCODE='22023'; END IF;
    v_canonical_request:=pg_catalog.jsonb_build_object('targetUserId',v_target,'rationale',v_rationale);
    v_users:=ARRAY[v_target];
  ELSIF p_operation IN ('batch.create','batch.replace') THEN
    IF p_operation='batch.create' THEN PERFORM public.assert_historical_reconciliation_json_keys(p_request,ARRAY['entryIds','rationale']);
    ELSE PERFORM public.assert_historical_reconciliation_json_keys(p_request,ARRAY['entryIds','rationale','replacesVersion']); END IF;
    IF pg_catalog.jsonb_typeof(p_request->'entryIds')<>'array' OR pg_catalog.jsonb_array_length(p_request->'entryIds') NOT BETWEEN 1 AND 500
       OR p_request->>'rationale' IS NULL OR pg_catalog.length(p_request->>'rationale') NOT BETWEEN 1 AND 1000 OR pg_catalog.btrim(p_request->>'rationale')='' THEN
      RAISE EXCEPTION 'Batch requires 1 to 500 selected entries and a rationale' USING ERRCODE='22023'; END IF;
    SELECT pg_catalog.array_agg(x.id ORDER BY x.id) INTO v_ids FROM
      (SELECT DISTINCT value::UUID AS id FROM pg_catalog.jsonb_array_elements_text(p_request->'entryIds')) x;
    IF pg_catalog.cardinality(v_ids)<>pg_catalog.jsonb_array_length(p_request->'entryIds') THEN RAISE EXCEPTION 'Entry IDs must be unique' USING ERRCODE='22023'; END IF;
    IF p_operation='batch.create' THEN
      v_canonical_request:=pg_catalog.jsonb_build_object('entryIds',pg_catalog.to_jsonb(v_ids),'rationale',p_request->>'rationale');
    ELSE
      IF pg_catalog.jsonb_typeof(p_request->'replacesVersion')<>'number' OR (p_request->>'replacesVersion')::INTEGER<1 THEN RAISE EXCEPTION 'Replacement version is invalid' USING ERRCODE='22023'; END IF;
      v_canonical_request:=pg_catalog.jsonb_build_object('entryIds',pg_catalog.to_jsonb(v_ids),'rationale',p_request->>'rationale','replacesVersion',(p_request->>'replacesVersion')::INTEGER);
    END IF;
    SELECT COALESCE(pg_catalog.array_agg(DISTINCT e.user_id ORDER BY e.user_id),ARRAY[]::UUID[]) INTO v_users FROM public.entries e WHERE e.id=ANY(v_ids) AND e.parish_id=p_parish_id;
  ELSIF p_operation='decision.submit' THEN
    PERFORM public.assert_historical_reconciliation_json_keys(p_request,ARRAY['entryId','decision','targetMassTypeId','rationale']);
    v_id:=(p_request->>'entryId')::UUID;
    v_rationale:=p_request->>'rationale';
    IF p_request->>'decision' NOT IN ('link','remain_unlinked') OR v_rationale IS NULL
       OR pg_catalog.length(v_rationale) NOT BETWEEN 1 AND 1000 OR pg_catalog.btrim(v_rationale)='' THEN RAISE EXCEPTION 'Decision request is invalid' USING ERRCODE='22023'; END IF;
    IF p_request->>'decision'='link' THEN v_type:=(p_request->>'targetMassTypeId')::UUID;
    ELSIF p_request->'targetMassTypeId'<>'null'::JSONB THEN RAISE EXCEPTION 'remain_unlinked cannot include a target' USING ERRCODE='22023'; END IF;
    v_canonical_request:=pg_catalog.jsonb_build_object('entryId',v_id,'decision',p_request->>'decision','targetMassTypeId',v_type,'rationale',v_rationale);
    SELECT COALESCE(pg_catalog.array_agg(DISTINCT e.user_id ORDER BY e.user_id),ARRAY[]::UUID[]) INTO v_users FROM public.entries e WHERE e.id=v_id AND e.parish_id=p_parish_id;
  ELSIF p_operation='batch.apply' THEN
    PERFORM public.assert_historical_reconciliation_json_keys(p_request,ARRAY['limit','rollbackOperatorUserId']);
    IF pg_catalog.jsonb_typeof(p_request->'limit')<>'number' OR (p_request->>'limit')::INTEGER NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'Chunk limit must be between 1 and 50' USING ERRCODE='22023'; END IF;
    v_target:=(p_request->>'rollbackOperatorUserId')::UUID; v_limit:=(p_request->>'limit')::INTEGER;
    v_canonical_request:=pg_catalog.jsonb_build_object('limit',v_limit,'rollbackOperatorUserId',v_target); v_users:=ARRAY[v_target];
  ELSIF p_operation='batch.rollback' THEN
    PERFORM public.assert_historical_reconciliation_json_keys(p_request,ARRAY['limit','rationale']);
    v_rationale:=p_request->>'rationale';
    IF v_rationale IS NULL OR pg_catalog.length(v_rationale) NOT BETWEEN 1 AND 1000 OR pg_catalog.btrim(v_rationale)='' THEN RAISE EXCEPTION 'Rollback rationale is required' USING ERRCODE='22023'; END IF;
    IF pg_catalog.jsonb_typeof(p_request->'limit')<>'number' OR (p_request->>'limit')::INTEGER NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'Chunk limit must be between 1 and 50' USING ERRCODE='22023'; END IF;
    v_limit:=(p_request->>'limit')::INTEGER; v_canonical_request:=pg_catalog.jsonb_build_object('limit',v_limit,'rationale',v_rationale);
  ELSIF p_operation='batch.rollback_operator.replace' THEN
    PERFORM public.assert_historical_reconciliation_json_keys(p_request,ARRAY['targetUserId','rationale']);
    v_target:=(p_request->>'targetUserId')::UUID; v_rationale:=p_request->>'rationale';
    IF v_target IS NULL OR v_rationale IS NULL OR pg_catalog.length(v_rationale) NOT BETWEEN 1 AND 1000 OR pg_catalog.btrim(v_rationale)='' THEN
      RAISE EXCEPTION 'Rollback operator replacement is invalid' USING ERRCODE='22023';
    END IF;
    v_canonical_request:=pg_catalog.jsonb_build_object('targetUserId',v_target,'rationale',v_rationale);
    v_users:=ARRAY[v_target];
  ELSIF p_operation IN ('batch.sponsor','batch.freeze','batch.approve','batch.close','batch.cancel') THEN
    PERFORM public.assert_historical_reconciliation_json_keys(p_request,ARRAY['rationale']);
    v_rationale:=p_request->>'rationale';
    IF v_rationale IS NULL OR pg_catalog.length(v_rationale) NOT BETWEEN 1 AND 1000 OR pg_catalog.btrim(v_rationale)='' THEN RAISE EXCEPTION 'Rationale is required' USING ERRCODE='22023'; END IF;
    v_canonical_request:=pg_catalog.jsonb_build_object('rationale',v_rationale);
  END IF;

  IF p_batch_id IS NOT NULL THEN
    SELECT COALESCE(pg_catalog.array_agg(DISTINCT participant_user_id ORDER BY participant_user_id),ARRAY[]::UUID[]) INTO v_ids
      FROM public.historical_reconciliation_batch_participants WHERE batch_id=p_batch_id AND batch_version=p_batch_version;
    v_users:=v_users||v_ids;
    IF p_operation IN ('batch.apply','batch.rollback') THEN
      SELECT COALESCE(pg_catalog.array_agg(DISTINCT e.user_id ORDER BY e.user_id),ARRAY[]::UUID[]) INTO v_ids
      FROM public.historical_reconciliation_decisions d JOIN public.entries e ON e.id=d.entry_id
      LEFT JOIN public.historical_reconciliation_application_progress ap ON ap.batch_id=d.batch_id AND ap.batch_version=d.batch_version AND ap.entry_id=d.entry_id
      WHERE d.batch_id=p_batch_id AND d.batch_version=p_batch_version AND ap.entry_id IS NULL AND e.parish_id=p_parish_id;
      v_users:=v_users||v_ids;
    END IF;
  END IF;

  SELECT a.actor_role,a.actor_parish INTO v_role,v_actor_parish
    FROM public.lock_historical_reconciliation_actor(p_actor_user_id,p_actor_session_id,p_parish_id,v_users) a;
  IF v_role<>'platform_operator' AND v_actor_parish IS DISTINCT FROM p_parish_id THEN RAISE EXCEPTION 'Parish scope is unavailable' USING ERRCODE='42501'; END IF;
  IF p_batch_id IS NOT NULL THEN
    SELECT b.parish_id INTO v_parish FROM public.historical_reconciliation_batches b
      WHERE b.batch_id=p_batch_id AND b.batch_version=p_batch_version FOR UPDATE;
    IF NOT FOUND OR v_parish IS DISTINCT FROM p_parish_id THEN RAISE EXCEPTION 'Batch not found' USING ERRCODE='P0104'; END IF;
  END IF;
  IF p_operation IN ('coordinator.designate','coordinator.revoke','reviewer.designate','reviewer.revoke','rollback_operator.designate','rollback_operator.revoke','batch.rollback_operator.replace',
      'batch.approve','batch.apply','batch.close') AND (v_role<>'platform_operator' OR v_actor_parish IS NOT NULL) THEN
    RAISE EXCEPTION 'Platform operator authorization is required' USING ERRCODE='42501'; END IF;
  IF p_operation IN ('batch.create','batch.replace') AND v_role NOT IN ('admin','user') THEN RAISE EXCEPTION 'Parish member authorization is required' USING ERRCODE='42501'; END IF;
  IF p_operation='batch.sponsor' AND NOT public.historical_reconciliation_is_designated(p_parish_id,'coordinator',p_actor_user_id) THEN RAISE EXCEPTION 'Active coordinator designation is required' USING ERRCODE='42501'; END IF;
  IF p_operation='batch.cancel' AND NOT public.historical_reconciliation_is_designated(p_parish_id,'coordinator',p_actor_user_id) THEN RAISE EXCEPTION 'Active coordinator designation is required' USING ERRCODE='42501'; END IF;
  IF p_operation IN ('decision.submit','batch.freeze') AND NOT public.historical_reconciliation_is_designated(p_parish_id,'reviewer',p_actor_user_id) THEN RAISE EXCEPTION 'Active reviewer designation is required' USING ERRCODE='42501'; END IF;
  IF p_operation='batch.rollback' AND NOT public.historical_reconciliation_is_designated(p_parish_id,'rollback_operator',p_actor_user_id) THEN RAISE EXCEPTION 'Active rollback-operator designation is required' USING ERRCODE='42501'; END IF;
  IF p_operation='batch.rollback_operator.replace' THEN
    SELECT u.role::TEXT,u.parish_id INTO v_target_role,v_target_parish FROM public.users u WHERE u.id=v_target;
    IF v_target_role IS DISTINCT FROM 'platform_operator' OR v_target_parish IS NOT NULL
       OR NOT public.historical_reconciliation_is_designated(p_parish_id,'rollback_operator',v_target) THEN
      RAISE EXCEPTION 'Replacement must be a currently designated parish-less platform operator' USING ERRCODE='42501';
    END IF;
  END IF;
  IF p_batch_id IS NOT NULL THEN
    -- Replayed results receive the same current participant-role and
    -- designation checks as a first execution. Rollback and closure remain
    -- available after coordinator/reviewer revocation so committed evidence
    -- can be resolved without reopening or rewriting it.
    PERFORM public.assert_historical_reconciliation_participant_authority(
      p_batch_id,p_batch_version,p_parish_id,p_operation IN ('batch.rollback','batch.close','batch.rollback_operator.replace')
    );
    IF p_operation='batch.apply'
       AND NOT public.historical_reconciliation_is_designated(
         p_parish_id,'rollback_operator',v_target
       ) THEN
      RAISE EXCEPTION 'Active rollback-operator designation is required' USING ERRCODE='42501';
    END IF;
  END IF;

  v_hash:=public.digest(pg_catalog.convert_to(pg_catalog.jsonb_build_object('canonicalizationVersion',p_canonicalization_version,
    'operationId',p_operation_id,'actorUserId',p_actor_user_id,'actorSessionId',p_actor_session_id,'operation',p_operation,
    'parishId',p_parish_id,'batchId',p_batch_id,'batchVersion',p_batch_version,'payload',v_canonical_request)::TEXT,'UTF8'),'sha256');
  SELECT o.request_hash,o.result_body INTO v_old_hash,v_old_result FROM public.historical_reconciliation_operation_ledger o WHERE o.operation_id=p_operation_id;
  IF FOUND THEN
    IF v_old_hash IS DISTINCT FROM v_hash THEN RAISE EXCEPTION 'Operation ID conflict' USING ERRCODE='P0130'; END IF;
    IF v_old_result IS NULL THEN RAISE EXCEPTION 'Operation result is unavailable' USING ERRCODE='P0131'; END IF;
    IF p_operation='batch.approve' AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_approvals a
        WHERE a.batch_id=p_batch_id AND a.batch_version=p_batch_version AND a.approved_by_user_id=p_actor_user_id) THEN
      RAISE EXCEPTION 'Current actor is not the recorded approver' USING ERRCODE='42501';
    ELSIF p_operation='batch.apply' AND (public.historical_reconciliation_participant(p_batch_id,p_batch_version,'applier') IS DISTINCT FROM p_actor_user_id
        OR public.historical_reconciliation_participant(p_batch_id,p_batch_version,'rollback_operator') IS DISTINCT FROM v_target) THEN
      RAISE EXCEPTION 'Current actor is not the recorded applier for this operation' USING ERRCODE='42501';
    ELSIF p_operation='batch.rollback' AND COALESCE(
        (SELECT re.replacement_operator_user_id FROM public.historical_reconciliation_rollback_operator_replacement_events re
         WHERE re.batch_id=p_batch_id AND re.batch_version=p_batch_version
         ORDER BY re.occurred_at DESC,re.replacement_id DESC LIMIT 1),
        public.historical_reconciliation_participant(p_batch_id,p_batch_version,'rollback_operator')) IS DISTINCT FROM p_actor_user_id THEN
      RAISE EXCEPTION 'Current actor is not the assigned rollback operator' USING ERRCODE='42501';
    ELSIF p_operation='batch.close' AND public.historical_reconciliation_participant(p_batch_id,p_batch_version,'applier') IS DISTINCT FROM p_actor_user_id THEN
      RAISE EXCEPTION 'Current actor is not the assigned applier' USING ERRCODE='42501';
    END IF;
    RETURN v_old_result;
  END IF;
  INSERT INTO public.historical_reconciliation_operation_ledger(operation_id,transaction_id,backend_pid,canonicalization_version,
    actor_user_id,actor_session_id,operation_name,parish_id,batch_id,batch_version,request_hash)
  VALUES(p_operation_id,pg_catalog.pg_current_xact_id(),pg_catalog.pg_backend_pid(),p_canonicalization_version,
    p_actor_user_id,p_actor_session_id,p_operation,p_parish_id,p_batch_id,p_batch_version,v_hash);

  IF p_operation IN ('coordinator.designate','coordinator.revoke','reviewer.designate','reviewer.revoke','rollback_operator.designate','rollback_operator.revoke') THEN
    v_designation:=CASE WHEN p_operation LIKE 'coordinator.%' THEN 'coordinator' WHEN p_operation LIKE 'reviewer.%' THEN 'reviewer' ELSE 'rollback_operator' END;
    v_action:=CASE WHEN p_operation LIKE '%.designate' THEN 'designated' ELSE 'revoked' END;
    SELECT u.role::TEXT,u.parish_id INTO v_target_role,v_target_parish FROM public.users u WHERE u.id=v_target;
    IF v_action='designated' AND v_designation IN ('coordinator','reviewer')
       AND (v_target_role NOT IN ('admin','user') OR v_target_parish IS DISTINCT FROM p_parish_id) THEN
      RAISE EXCEPTION 'Target must be an active member of the specified parish' USING ERRCODE='42501';
    END IF;
    IF v_action='designated' AND v_designation='rollback_operator'
       AND (v_target_role IS DISTINCT FROM 'platform_operator' OR v_target_parish IS NOT NULL) THEN
      RAISE EXCEPTION 'Rollback operator must be a parish-less platform operator' USING ERRCODE='42501';
    END IF;
    IF v_action='designated' THEN
      INSERT INTO public.historical_reconciliation_designation_current(parish_id,designation_type,target_user_id,active,changed_by_user_id)
      VALUES(p_parish_id,v_designation,v_target,TRUE,p_actor_user_id)
      ON CONFLICT(parish_id,designation_type,target_user_id) DO UPDATE SET active=TRUE,changed_by_user_id=EXCLUDED.changed_by_user_id,changed_at=pg_catalog.clock_timestamp();
    ELSE
      UPDATE public.historical_reconciliation_designation_current SET active=FALSE,changed_by_user_id=p_actor_user_id,changed_at=pg_catalog.clock_timestamp()
       WHERE parish_id=p_parish_id AND designation_type=v_designation AND target_user_id=v_target AND active;
      IF NOT FOUND THEN RAISE EXCEPTION 'Active designation not found' USING ERRCODE='P0104'; END IF;
    END IF;
    INSERT INTO public.historical_reconciliation_designation_events(parish_id,designation_type,target_user_id,action,actor_user_id,rationale)
      VALUES(p_parish_id,v_designation,v_target,v_action,p_actor_user_id,v_rationale);
    IF v_designation='reviewer' THEN
      INSERT INTO public.historical_reconciliation_reviewer_events(reviewer_user_id,parish_id,action,authorized_by_user_id,rationale)
        VALUES(v_target,p_parish_id,v_action,p_actor_user_id,v_rationale);
    END IF;
    IF v_action='revoked' THEN
      FOR v_rec IN SELECT b.batch_id,b.batch_version FROM public.historical_reconciliation_batches b
        WHERE b.parish_id=p_parish_id AND (EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_participants bp
          WHERE bp.batch_id=b.batch_id AND bp.batch_version=b.batch_version AND bp.participant_role=v_designation AND bp.participant_user_id=v_target)
          OR (v_designation='rollback_operator' AND EXISTS(SELECT 1 FROM public.historical_reconciliation_rollback_operator_replacement_events re
            WHERE re.batch_id=b.batch_id AND re.batch_version=b.batch_version AND re.replacement_operator_user_id=v_target
              AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_rollback_operator_replacement_events newer
                WHERE newer.batch_id=re.batch_id AND newer.batch_version=re.batch_version
                  AND (newer.occurred_at,newer.replacement_id)>(re.occurred_at,re.replacement_id)))))
          AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=b.batch_id AND l.batch_version=b.batch_version AND l.event_type IN ('invalidated','closed','cancelled'))
        ORDER BY b.batch_id,b.batch_version FOR UPDATE LOOP
        INSERT INTO public.historical_reconciliation_lifecycle_events(batch_id,batch_version,parish_id,event_type,actor_user_id,related_user_id,rationale)
          VALUES(v_rec.batch_id,v_rec.batch_version,p_parish_id,'invalidated',p_actor_user_id,v_target,v_rationale);
      END LOOP;
    END IF;
    v_result:=pg_catalog.jsonb_build_object('designation',v_designation,'targetUserId',v_target,'status',v_action);

  ELSIF p_operation='batch.rollback_operator.replace' THEN
    IF NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l
        WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='invalidated')
       OR EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l
        WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type IN ('closed','cancelled','rollback_completed'))
       OR NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_transition_evidence e
        WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.operation_kind='apply')
       OR NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_transition_evidence e
        WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.operation_kind='apply'
          AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_rollback_evidence rb WHERE rb.original_transition_evidence_id=e.evidence_id)) THEN
      RAISE EXCEPTION 'Only an invalidated, partially applied batch can replace its rollback operator' USING ERRCODE='23514';
    END IF;
    v_rollback:=COALESCE(
      (SELECT re.replacement_operator_user_id FROM public.historical_reconciliation_rollback_operator_replacement_events re
       WHERE re.batch_id=p_batch_id AND re.batch_version=p_batch_version
       ORDER BY re.occurred_at DESC,re.replacement_id DESC LIMIT 1),
      public.historical_reconciliation_participant(p_batch_id,p_batch_version,'rollback_operator'));
    IF v_rollback IS NULL OR v_target=v_rollback OR public.historical_reconciliation_is_designated(p_parish_id,'rollback_operator',v_rollback)
       OR NOT public.historical_reconciliation_is_designated(p_parish_id,'rollback_operator',v_target) THEN
      RAISE EXCEPTION 'The previous rollback operator must be revoked and the replacement currently designated' USING ERRCODE='42501';
    END IF;
    v_coord:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'coordinator');
    v_creator:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'creator');
    v_reviewer:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'reviewer');
    SELECT a.approved_by_user_id INTO v_approver FROM public.historical_reconciliation_batch_approvals a WHERE a.batch_id=p_batch_id AND a.batch_version=p_batch_version;
    v_applier:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'applier');
    IF v_target IN (v_coord,v_creator,v_reviewer,v_approver,v_applier,v_rollback) THEN
      RAISE EXCEPTION 'Replacement rollback operator must be distinct from every batch participant and prior operator' USING ERRCODE='23514';
    END IF;
    PERFORM public.assert_historical_reconciliation_six_participants(v_coord,v_creator,v_reviewer,v_approver,v_applier,v_target);
    INSERT INTO public.historical_reconciliation_rollback_operator_replacement_events(
      batch_id,batch_version,parish_id,previous_operator_user_id,replacement_operator_user_id,authorized_by_user_id,rationale,operation_id)
    VALUES(p_batch_id,p_batch_version,p_parish_id,v_rollback,v_target,p_actor_user_id,v_rationale,p_operation_id);
    INSERT INTO public.historical_reconciliation_lifecycle_events(batch_id,batch_version,parish_id,event_type,actor_user_id,related_user_id,rationale)
      VALUES(p_batch_id,p_batch_version,p_parish_id,'rollback_operator_replaced',p_actor_user_id,v_target,v_rationale);
    v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,
      'rollbackOperatorUserId',v_target,'status','rollback_operator_replaced');

  ELSIF p_operation IN ('batch.create','batch.replace') THEN
    IF p_operation='batch.create' THEN v_batch:=pg_catalog.gen_random_uuid(); v_version:=1;
    ELSE
      IF p_batch_id IS NULL OR p_batch_version IS NULL OR (p_request->>'replacesVersion')::INTEGER IS DISTINCT FROM p_batch_version THEN RAISE EXCEPTION 'Replacement version is invalid' USING ERRCODE='22023'; END IF;
      IF NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='invalidated')
         AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.event_type='cancelled') THEN RAISE EXCEPTION 'Only invalidated or cancelled batches can be replaced' USING ERRCODE='23514'; END IF;
      v_batch:=p_batch_id; v_version:=p_batch_version+1;
    END IF;
    INSERT INTO public.historical_reconciliation_batches(batch_id,batch_version,parish_id,created_by_reviewer_user_id,replaces_batch_version,inventory_sha256,requested_chunk_size)
    VALUES(v_batch,v_version,p_parish_id,p_actor_user_id,CASE WHEN p_operation='batch.replace' THEN p_batch_version ELSE NULL END,
      public.digest(pg_catalog.convert_to((p_request->'entryIds')::TEXT,'UTF8'),'sha256'),50);
    PERFORM public.assign_historical_reconciliation_participant(v_batch,v_version,'creator',p_actor_user_id);
    FOR v_id IN SELECT value::UUID FROM pg_catalog.jsonb_array_elements_text(p_request->'entryIds') ORDER BY value::UUID LOOP
      SELECT e.* INTO v_entry FROM public.entries e WHERE e.id=v_id AND e.parish_id=p_parish_id FOR UPDATE;
      IF NOT FOUND OR v_entry.mass_type_id IS NOT NULL THEN RAISE EXCEPTION 'Selected entry is not an unlinked entry in this parish' USING ERRCODE='23514'; END IF;
      INSERT INTO public.historical_reconciliation_selections(batch_id,batch_version,entry_id,parish_id,original_type,snapshot_sha256,selected_by_user_id)
      VALUES(v_batch,v_version,v_entry.id,p_parish_id,v_entry.type,public.historical_entry_type_snapshot_hash(v_entry.type),p_actor_user_id);
    END LOOP;
    IF p_operation='batch.replace' THEN
      INSERT INTO public.historical_reconciliation_lifecycle_events(batch_id,batch_version,parish_id,event_type,actor_user_id,related_user_id,rationale)
        VALUES(v_batch,v_version,p_parish_id,'replacement_created',p_actor_user_id,p_actor_user_id,p_request->>'rationale');
    END IF;
    v_result:=pg_catalog.jsonb_build_object('batchId',v_batch,'batchVersion',v_version,'selectedCount',pg_catalog.jsonb_array_length(p_request->'entryIds'),'status','draft');

  ELSIF p_operation='batch.sponsor' THEN
    IF NOT public.historical_reconciliation_is_designated(p_parish_id,'coordinator',p_actor_user_id) THEN RAISE EXCEPTION 'Coordinator designation is no longer active' USING ERRCODE='42501'; END IF;
    IF EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type IN ('coordinator_sponsored','invalidated','cancelled'))
       OR EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version) THEN
      RAISE EXCEPTION 'Batch cannot be sponsored in its current state' USING ERRCODE='23514';
    END IF;
    v_creator:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'creator');
    IF v_creator IS NULL THEN RAISE EXCEPTION 'Batch creator is unavailable' USING ERRCODE='23514'; END IF;
    PERFORM public.assign_historical_reconciliation_participant(p_batch_id,p_batch_version,'coordinator',p_actor_user_id);
    PERFORM public.assert_historical_reconciliation_participant_authority(p_batch_id,p_batch_version,p_parish_id,FALSE);
    INSERT INTO public.historical_reconciliation_lifecycle_events(batch_id,batch_version,parish_id,event_type,actor_user_id,rationale)
      VALUES(p_batch_id,p_batch_version,p_parish_id,'coordinator_sponsored',p_actor_user_id,v_rationale);
    v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'status','sponsored');

  ELSIF p_operation='decision.submit' THEN
    IF p_request->>'decision' NOT IN ('link','remain_unlinked') THEN RAISE EXCEPTION 'Invalid decision' USING ERRCODE='22023'; END IF;
    v_id:=(p_request->>'entryId')::UUID; v_rationale:=p_request->>'rationale';
    IF NOT public.historical_reconciliation_is_designated(p_parish_id,'reviewer',p_actor_user_id)
       OR NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='coordinator_sponsored')
       OR EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type IN ('invalidated','cancelled'))
       OR EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.event_type IN ('frozen','cancelled')) THEN RAISE EXCEPTION 'Batch is not open for review' USING ERRCODE='42501'; END IF;
    PERFORM public.assign_historical_reconciliation_participant(p_batch_id,p_batch_version,'reviewer',p_actor_user_id);
    PERFORM public.assert_historical_reconciliation_participant_authority(p_batch_id,p_batch_version,p_parish_id,FALSE);
    SELECT s.original_type,s.snapshot_sha256 INTO v_snapshot,v_snapshot_hash FROM public.historical_reconciliation_selections s
      WHERE s.batch_id=p_batch_id AND s.batch_version=p_batch_version AND s.entry_id=v_id AND s.parish_id=p_parish_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Entry was not explicitly selected' USING ERRCODE='P0104'; END IF;
    IF p_request->>'decision'='link' THEN
      v_type:=(p_request->>'targetMassTypeId')::UUID; PERFORM 1 FROM public.mass_types m WHERE m.id=v_type AND m.parish_id=p_parish_id FOR SHARE;
      IF NOT FOUND THEN RAISE EXCEPTION 'Target Mass Type is unavailable in this parish' USING ERRCODE='P0104'; END IF;
    ELSE v_type:=NULL; END IF;
    SELECT e.* INTO v_entry FROM public.entries e WHERE e.id=v_id AND e.parish_id=p_parish_id FOR UPDATE;
    IF NOT FOUND OR v_entry.mass_type_id IS NOT NULL OR v_entry.type IS DISTINCT FROM v_snapshot
       OR public.historical_entry_type_snapshot_hash(v_entry.type) IS DISTINCT FROM v_snapshot_hash THEN RAISE EXCEPTION 'Historical entry changed after selection' USING ERRCODE='23514'; END IF;
    INSERT INTO public.historical_reconciliation_decisions(batch_id,batch_version,entry_id,parish_id,original_type,snapshot_sha256,decision,target_mass_type_id,reviewer_user_id,reviewed_at,rationale)
    VALUES(p_batch_id,p_batch_version,v_id,p_parish_id,v_snapshot,v_snapshot_hash,p_request->>'decision',v_type,p_actor_user_id,pg_catalog.clock_timestamp(),v_rationale);
    v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'entryId',v_id,'status','recorded');

  ELSIF p_operation='batch.freeze' THEN
    IF NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='coordinator_sponsored')
       OR EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type IN ('invalidated','cancelled'))
       OR EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version) THEN
      RAISE EXCEPTION 'Batch is not eligible for freeze' USING ERRCODE='23514';
    END IF;
    IF (SELECT pg_catalog.count(*) FROM public.historical_reconciliation_selections s WHERE s.batch_id=p_batch_id AND s.batch_version=p_batch_version)
       <> (SELECT pg_catalog.count(*) FROM public.historical_reconciliation_decisions d WHERE d.batch_id=p_batch_id AND d.batch_version=p_batch_version AND d.reviewer_user_id=p_actor_user_id) THEN RAISE EXCEPTION 'Every selected entry requires a decision by this reviewer' USING ERRCODE='23514'; END IF;
    PERFORM public.assign_historical_reconciliation_participant(p_batch_id,p_batch_version,'reviewer',p_actor_user_id);
    PERFORM public.assert_historical_reconciliation_participant_authority(p_batch_id,p_batch_version,p_parish_id,FALSE);
    FOR v_type IN SELECT DISTINCT target_mass_type_id FROM public.historical_reconciliation_decisions WHERE batch_id=p_batch_id AND batch_version=p_batch_version AND target_mass_type_id IS NOT NULL ORDER BY target_mass_type_id LOOP
        PERFORM 1 FROM public.mass_types m WHERE m.id=v_type AND m.parish_id=p_parish_id FOR SHARE;
      IF NOT FOUND THEN RAISE EXCEPTION 'Approved Mass Type is unavailable' USING ERRCODE='23514'; END IF;
    END LOOP;
    FOR v_id IN SELECT entry_id FROM public.historical_reconciliation_selections WHERE batch_id=p_batch_id AND batch_version=p_batch_version ORDER BY entry_id LOOP
      SELECT e.* INTO v_entry FROM public.entries e WHERE e.id=v_id AND e.parish_id=p_parish_id FOR UPDATE;
      IF NOT FOUND OR v_entry.mass_type_id IS NOT NULL OR NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_selections s WHERE s.batch_id=p_batch_id AND s.batch_version=p_batch_version AND s.entry_id=v_id AND s.original_type IS NOT DISTINCT FROM v_entry.type AND s.snapshot_sha256=public.historical_entry_type_snapshot_hash(v_entry.type)) THEN RAISE EXCEPTION 'Selected entry changed before freeze' USING ERRCODE='23514'; END IF;
    END LOOP;
    INSERT INTO public.historical_reconciliation_batch_events(batch_id,batch_version,event_type,actor_user_id,details) VALUES(p_batch_id,p_batch_version,'frozen',p_actor_user_id,v_rationale);
    v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'status','frozen');

  ELSIF p_operation='batch.approve' THEN
    IF NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.event_type='frozen')
       OR EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='invalidated') THEN
      RAISE EXCEPTION 'Only a valid frozen batch can be approved' USING ERRCODE='23514';
    END IF;
    PERFORM public.assign_historical_reconciliation_participant(p_batch_id,p_batch_version,'approver',p_actor_user_id);
    PERFORM public.assert_historical_reconciliation_participant_authority(p_batch_id,p_batch_version,p_parish_id,FALSE);
    INSERT INTO public.historical_reconciliation_batch_approvals(batch_id,batch_version,approved_by_user_id,rationale)
      VALUES(p_batch_id,p_batch_version,p_actor_user_id,v_rationale);
    v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'status','approved');

  ELSIF p_operation IN ('batch.apply','batch.rollback') THEN
    IF pg_catalog.jsonb_typeof(p_request->'limit')<>'number' OR (p_request->>'limit')::INTEGER NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'Chunk limit must be 1 to 50' USING ERRCODE='22023'; END IF;
    v_limit:=(p_request->>'limit')::INTEGER;
    IF NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_approvals a WHERE a.batch_id=p_batch_id AND a.batch_version=p_batch_version)
       OR (p_operation='batch.apply' AND EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='invalidated'))
       OR EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.event_type IN ('closed','cancelled')) THEN RAISE EXCEPTION 'Batch is not open for this operation' USING ERRCODE='23514'; END IF;
    v_coord:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'coordinator');
    v_creator:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'creator');
    v_reviewer:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'reviewer');
    SELECT approved_by_user_id INTO v_approver FROM public.historical_reconciliation_batch_approvals WHERE batch_id=p_batch_id AND batch_version=p_batch_version;
    IF p_operation='batch.apply' THEN
      SELECT u.role::TEXT,u.parish_id INTO v_target_role,v_target_parish FROM public.users u WHERE u.id=v_target;
      IF v_role<>'platform_operator' OR v_actor_parish IS NOT NULL OR v_target_role IS DISTINCT FROM 'platform_operator'
         OR v_target_parish IS NOT NULL OR NOT public.historical_reconciliation_is_designated(p_parish_id,'rollback_operator',v_target) THEN RAISE EXCEPTION 'Applier or rollback designation is invalid' USING ERRCODE='42501'; END IF;
      PERFORM public.assign_historical_reconciliation_participant(p_batch_id,p_batch_version,'applier',p_actor_user_id);
      PERFORM public.assign_historical_reconciliation_participant(p_batch_id,p_batch_version,'rollback_operator',v_target);
      v_applier:=p_actor_user_id; v_rollback:=v_target;
    ELSE
      v_applier:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'applier');
      v_rollback:=COALESCE(
        (SELECT re.replacement_operator_user_id FROM public.historical_reconciliation_rollback_operator_replacement_events re
         WHERE re.batch_id=p_batch_id AND re.batch_version=p_batch_version
         ORDER BY re.occurred_at DESC,re.replacement_id DESC LIMIT 1),
        public.historical_reconciliation_participant(p_batch_id,p_batch_version,'rollback_operator'));
      IF p_actor_user_id IS DISTINCT FROM v_rollback OR NOT public.historical_reconciliation_is_designated(p_parish_id,'rollback_operator',p_actor_user_id) THEN RAISE EXCEPTION 'Rollback operator is not authorized' USING ERRCODE='42501'; END IF;
    END IF;
    PERFORM public.assert_historical_reconciliation_six_participants(v_coord,v_creator,v_reviewer,v_approver,v_applier,v_rollback);
    IF p_operation='batch.apply' THEN
      PERFORM public.assert_historical_reconciliation_participant_authority(p_batch_id,p_batch_version,p_parish_id,FALSE);
      FOR v_type IN SELECT DISTINCT d.target_mass_type_id FROM public.historical_reconciliation_decisions d LEFT JOIN public.historical_reconciliation_application_progress ap USING(batch_id,batch_version,entry_id)
        WHERE d.batch_id=p_batch_id AND d.batch_version=p_batch_version AND ap.entry_id IS NULL AND d.target_mass_type_id IS NOT NULL ORDER BY d.target_mass_type_id LOOP
          PERFORM 1 FROM public.mass_types m WHERE m.id=v_type AND m.parish_id=p_parish_id FOR SHARE; IF NOT FOUND THEN RAISE EXCEPTION 'Target Mass Type is unavailable' USING ERRCODE='23514'; END IF;
      END LOOP;
      FOR v_rec IN SELECT d.* FROM public.historical_reconciliation_decisions d LEFT JOIN public.historical_reconciliation_application_progress ap USING(batch_id,batch_version,entry_id)
        WHERE d.batch_id=p_batch_id AND d.batch_version=p_batch_version AND ap.entry_id IS NULL ORDER BY d.entry_id LIMIT v_limit LOOP
        SELECT e.* INTO v_entry FROM public.entries e WHERE e.id=v_rec.entry_id AND e.parish_id=p_parish_id FOR UPDATE;
        IF NOT FOUND OR v_entry.mass_type_id IS NOT NULL OR v_entry.type IS DISTINCT FROM v_rec.original_type OR public.historical_entry_type_snapshot_hash(v_entry.type) IS DISTINCT FROM v_rec.snapshot_sha256 THEN RAISE EXCEPTION 'Entry no longer matches approved snapshot' USING ERRCODE='23514'; END IF;
        IF v_rec.decision='link' THEN
          INSERT INTO public.historical_reconciliation_transition_permits(operation_id,transaction_id,backend_pid,batch_id,batch_version,parish_id,entry_id,operation_kind,old_mass_type_id,new_mass_type_id,original_type,snapshot_sha256,actor_user_id,actor_session_id)
          VALUES(p_operation_id,pg_catalog.pg_current_xact_id(),pg_catalog.pg_backend_pid(),p_batch_id,p_batch_version,p_parish_id,v_rec.entry_id,'apply',NULL,v_rec.target_mass_type_id,v_entry.type,v_rec.snapshot_sha256,p_actor_user_id,p_actor_session_id);
          UPDATE public.entries SET mass_type_id=v_rec.target_mass_type_id WHERE id=v_rec.entry_id AND parish_id=p_parish_id AND mass_type_id IS NULL;
          IF NOT FOUND THEN RAISE EXCEPTION 'Entry link changed during application' USING ERRCODE='23514'; END IF;
          INSERT INTO public.historical_reconciliation_application_proofs(batch_id,batch_version,decision_id,entry_id,parish_id,outcome,applied_mass_type_id,snapshot_sha256,applied_by_user_id)
            VALUES(p_batch_id,p_batch_version,v_rec.decision_id,v_rec.entry_id,p_parish_id,'linked',v_rec.target_mass_type_id,v_rec.snapshot_sha256,p_actor_user_id);
        ELSE
          INSERT INTO public.historical_reconciliation_application_proofs(batch_id,batch_version,decision_id,entry_id,parish_id,outcome,applied_mass_type_id,snapshot_sha256,applied_by_user_id)
            VALUES(p_batch_id,p_batch_version,v_rec.decision_id,v_rec.entry_id,p_parish_id,'left_unlinked',NULL,v_rec.snapshot_sha256,p_actor_user_id);
        END IF;
        v_done:=v_done+1;
      END LOOP;
      v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'processed',v_done,'status','applied');
    ELSE
      PERFORM public.assert_historical_reconciliation_participant_authority(p_batch_id,p_batch_version,p_parish_id,TRUE);
      FOR v_type IN SELECT DISTINCT e.new_mass_type_id FROM public.historical_reconciliation_transition_evidence e
        WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.operation_kind='apply'
          AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_rollback_evidence rb WHERE rb.original_transition_evidence_id=e.evidence_id)
        ORDER BY e.new_mass_type_id LOOP
        PERFORM 1 FROM public.mass_types m WHERE m.id=v_type AND m.parish_id=p_parish_id FOR SHARE;
        IF NOT FOUND THEN RAISE EXCEPTION 'Previously applied Mass Type is unavailable' USING ERRCODE='23514'; END IF;
      END LOOP;
      FOR v_rec IN SELECT e.* FROM public.historical_reconciliation_transition_evidence e
        WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.operation_kind='apply'
          AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_rollback_evidence rb WHERE rb.original_transition_evidence_id=e.evidence_id)
        ORDER BY e.entry_id LIMIT v_limit LOOP
        SELECT e.* INTO v_entry FROM public.entries e WHERE e.id=v_rec.entry_id AND e.parish_id=p_parish_id FOR UPDATE;
        IF NOT FOUND OR v_entry.mass_type_id IS DISTINCT FROM v_rec.new_mass_type_id OR v_entry.type IS DISTINCT FROM v_rec.original_type OR public.historical_entry_type_snapshot_hash(v_entry.type) IS DISTINCT FROM v_rec.snapshot_sha256 THEN RAISE EXCEPTION 'Entry differs from the exact batch link or snapshot' USING ERRCODE='23514'; END IF;
        INSERT INTO public.historical_reconciliation_transition_permits(operation_id,transaction_id,backend_pid,batch_id,batch_version,parish_id,entry_id,operation_kind,old_mass_type_id,new_mass_type_id,original_type,snapshot_sha256,actor_user_id,actor_session_id)
          VALUES(p_operation_id,pg_catalog.pg_current_xact_id(),pg_catalog.pg_backend_pid(),p_batch_id,p_batch_version,p_parish_id,v_rec.entry_id,'rollback',v_rec.new_mass_type_id,NULL,v_entry.type,v_rec.snapshot_sha256,p_actor_user_id,p_actor_session_id);
        UPDATE public.entries SET mass_type_id=NULL WHERE id=v_rec.entry_id AND parish_id=p_parish_id AND mass_type_id=v_rec.new_mass_type_id;
        IF NOT FOUND THEN RAISE EXCEPTION 'Entry link changed during rollback' USING ERRCODE='23514'; END IF;
        v_done:=v_done+1;
      END LOOP;
      v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'processed',v_done,'status','rolled_back');
      IF v_done>0 AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_transition_evidence e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.operation_kind='apply'
        AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_rollback_evidence rb WHERE rb.original_transition_evidence_id=e.evidence_id)) THEN
        INSERT INTO public.historical_reconciliation_lifecycle_events(batch_id,batch_version,parish_id,event_type,actor_user_id,rationale)
          VALUES(p_batch_id,p_batch_version,p_parish_id,'rollback_completed',p_actor_user_id,v_rationale);
      END IF;
    END IF;

  ELSIF p_operation='batch.close' THEN
    SELECT EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l
      WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='invalidated')
      INTO v_invalidated;
    IF v_invalidated AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_application_progress x
        WHERE x.batch_id=p_batch_id AND x.batch_version=p_batch_version) THEN
      -- A batch invalidated before its first committed chunk has no applier or
      -- rollback operator yet. A current platform operator may close it without
      -- fabricating missing participants; the immutable revocation event and
      -- decisions remain intact, and a replacement version must be reviewed.
      INSERT INTO public.historical_reconciliation_lifecycle_events(batch_id,batch_version,parish_id,event_type,actor_user_id,rationale)
        VALUES(p_batch_id,p_batch_version,p_parish_id,'revocation_closed',p_actor_user_id,v_rationale);
      v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'status','revocation_closed');
    ELSE
      v_coord:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'coordinator');
      v_creator:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'creator');
      v_reviewer:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'reviewer');
      SELECT approved_by_user_id INTO v_approver FROM public.historical_reconciliation_batch_approvals WHERE batch_id=p_batch_id AND batch_version=p_batch_version;
      v_applier:=public.historical_reconciliation_participant(p_batch_id,p_batch_version,'applier');
      v_rollback:=COALESCE(
        (SELECT re.replacement_operator_user_id FROM public.historical_reconciliation_rollback_operator_replacement_events re
         WHERE re.batch_id=p_batch_id AND re.batch_version=p_batch_version
         ORDER BY re.occurred_at DESC,re.replacement_id DESC LIMIT 1),
        public.historical_reconciliation_participant(p_batch_id,p_batch_version,'rollback_operator'));
      PERFORM public.assert_historical_reconciliation_six_participants(v_coord,v_creator,v_reviewer,v_approver,v_applier,v_rollback);
      PERFORM public.assert_historical_reconciliation_participant_authority(p_batch_id,p_batch_version,p_parish_id,v_invalidated);
      IF p_actor_user_id IS DISTINCT FROM v_applier OR (NOT v_invalidated
        AND EXISTS(SELECT 1 FROM public.historical_reconciliation_decisions d WHERE d.batch_id=p_batch_id AND d.batch_version=p_batch_version
        AND NOT EXISTS(SELECT 1 FROM public.historical_reconciliation_application_progress x WHERE x.batch_id=d.batch_id AND x.batch_version=d.batch_version AND x.entry_id=d.entry_id))) THEN
        RAISE EXCEPTION 'Only the assigned applier may close a fully applied batch' USING ERRCODE='23514';
      END IF;
      IF v_invalidated THEN
        INSERT INTO public.historical_reconciliation_lifecycle_events(batch_id,batch_version,parish_id,event_type,actor_user_id,rationale)
          VALUES(p_batch_id,p_batch_version,p_parish_id,'revocation_closed',p_actor_user_id,v_rationale);
        v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'status','revocation_closed');
      ELSE
        INSERT INTO public.historical_reconciliation_batch_events(batch_id,batch_version,event_type,actor_user_id,details) VALUES(p_batch_id,p_batch_version,'closed',p_actor_user_id,v_rationale);
        INSERT INTO public.historical_reconciliation_lifecycle_events(batch_id,batch_version,parish_id,event_type,actor_user_id,rationale) VALUES(p_batch_id,p_batch_version,p_parish_id,'closed',p_actor_user_id,v_rationale);
        v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'status','closed');
      END IF;
    END IF;
  ELSIF p_operation='batch.cancel' THEN
    IF p_actor_user_id IS DISTINCT FROM public.historical_reconciliation_participant(p_batch_id,p_batch_version,'coordinator')
      OR EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.event_type='frozen')
      OR EXISTS(SELECT 1 FROM public.historical_reconciliation_application_progress x WHERE x.batch_id=p_batch_id AND x.batch_version=p_batch_version) THEN RAISE EXCEPTION 'Only the coordinator may cancel an unapplied, unfrozen batch' USING ERRCODE='23514'; END IF;
    INSERT INTO public.historical_reconciliation_lifecycle_events(batch_id,batch_version,parish_id,event_type,actor_user_id,rationale) VALUES(p_batch_id,p_batch_version,p_parish_id,'cancelled',p_actor_user_id,v_rationale);
    v_result:=pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'status','cancelled');
  END IF;

  UPDATE public.historical_reconciliation_operation_ledger SET result_body=v_result,completed_at=pg_catalog.clock_timestamp()
    WHERE operation_id=p_operation_id AND transaction_id=pg_catalog.pg_current_xact_id() AND backend_pid=pg_catalog.pg_backend_pid() AND result_body IS NULL AND completed_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Operation result could not be sealed' USING ERRCODE='23514'; END IF;
  RETURN v_result;
END $$;

CREATE FUNCTION public.get_historical_entry_inventory_page_v2(
  p_actor_user_id UUID,p_actor_session_id UUID,p_parish_id UUID,p_after_entry_id UUID,p_page_size INTEGER)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_role TEXT; v_actor_parish UUID; v_items JSONB; v_more BOOLEAN; v_next UUID;
BEGIN
  IF p_page_size IS NULL OR p_page_size NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid inventory page size' USING ERRCODE='22023'; END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock_shared(741205,92008);
  SELECT a.actor_role,a.actor_parish INTO v_role,v_actor_parish
    FROM public.lock_historical_reconciliation_actor(p_actor_user_id,p_actor_session_id,p_parish_id) a;
  IF v_role<>'platform_operator' AND NOT public.historical_reconciliation_is_designated(p_parish_id,'reviewer',p_actor_user_id) THEN
    RAISE EXCEPTION 'Current reviewer designation is required' USING ERRCODE='42501';
  END IF;
  WITH page AS (
    SELECT e.id AS entry_id,e.parish_id,e.year,e.month,e.date,e.created_at,e.mass_type_id,mt.name AS mass_type_name,
      e.type AS historical_type,public.historical_entry_type_snapshot_hash(e.type::TEXT) AS snapshot_hash,
      e.mass_type_id IS NOT NULL AS is_linked,e.mass_type_id IS NULL AS is_unlinked_candidate,
      pg_catalog.row_number() OVER(ORDER BY e.id) AS rn
    FROM public.entries e LEFT JOIN public.mass_types mt ON mt.id=e.mass_type_id AND mt.parish_id=e.parish_id
    WHERE e.parish_id=p_parish_id AND (p_after_entry_id IS NULL OR e.id>p_after_entry_id)
    ORDER BY e.id LIMIT p_page_size+1
  )
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
      'entryId',entry_id,'parishId',parish_id,'year',year,'month',month,'date',date,'createdAt',created_at,
      'massTypeId',mass_type_id,'massTypeName',mass_type_name,'historicalType',historical_type,
      'snapshotSha256',pg_catalog.encode(snapshot_hash,'hex'),'isLinked',is_linked,'isUnlinkedCandidate',is_unlinked_candidate
    ) ORDER BY entry_id) FILTER(WHERE rn<=p_page_size),'[]'::JSONB),
    COALESCE(pg_catalog.bool_or(rn>p_page_size),FALSE),max(entry_id) FILTER(WHERE rn<=p_page_size)
    INTO v_items,v_more,v_next FROM page;
  RETURN pg_catalog.jsonb_build_object('items',v_items,'nextCursor',CASE WHEN v_more THEN v_next ELSE NULL END,'hasMore',v_more);
END $$;

CREATE FUNCTION public.get_historical_reconciliation_mass_type_catalogue_page_v2(
  p_actor_user_id UUID,p_actor_session_id UUID,p_parish_id UUID,p_after_mass_type_id UUID,p_page_size INTEGER)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_role TEXT; v_actor_parish UUID; v_items JSONB; v_more BOOLEAN; v_next UUID;
BEGIN
  IF p_page_size IS NULL OR p_page_size NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid catalogue page size' USING ERRCODE='22023'; END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock_shared(741205,92008);
  SELECT a.actor_role,a.actor_parish INTO v_role,v_actor_parish
    FROM public.lock_historical_reconciliation_actor(p_actor_user_id,p_actor_session_id,p_parish_id) a;
  IF v_role<>'platform_operator' AND NOT public.historical_reconciliation_is_designated(p_parish_id,'reviewer',p_actor_user_id) THEN
    RAISE EXCEPTION 'Current reviewer designation is required' USING ERRCODE='42501';
  END IF;
  WITH page AS (
    SELECT mt.id,mt.name,mt.is_default,pg_catalog.row_number() OVER(ORDER BY mt.id) AS rn
    FROM public.mass_types mt WHERE mt.parish_id=p_parish_id AND (p_after_mass_type_id IS NULL OR mt.id>p_after_mass_type_id)
    ORDER BY mt.id LIMIT p_page_size+1
  )
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('id',id,'name',name,'isDefault',is_default) ORDER BY id)
      FILTER(WHERE rn<=p_page_size),'[]'::JSONB),COALESCE(pg_catalog.bool_or(rn>p_page_size),FALSE),max(id) FILTER(WHERE rn<=p_page_size)
    INTO v_items,v_more,v_next FROM page;
  RETURN pg_catalog.jsonb_build_object('items',v_items,'nextCursor',CASE WHEN v_more THEN v_next ELSE NULL END,'hasMore',v_more);
END $$;

CREATE FUNCTION public.get_historical_reconciliation_batch_status_v1(
  p_actor_user_id UUID,p_actor_session_id UUID,p_parish_id UUID,p_batch_id UUID,p_batch_version INTEGER)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v_role TEXT; v_actor_parish UUID; v_batch_parish UUID; v_is_participant BOOLEAN; v_status TEXT;
        v_selected BIGINT; v_decided BIGINT; v_applied BIGINT; v_linked BIGINT; v_left BIGINT;
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock_shared(741205,92008);
  SELECT a.actor_role,a.actor_parish INTO v_role,v_actor_parish
    FROM public.lock_historical_reconciliation_actor(p_actor_user_id,p_actor_session_id,p_parish_id) a;
  SELECT b.parish_id INTO v_batch_parish FROM public.historical_reconciliation_batches b
    WHERE b.batch_id=p_batch_id AND b.batch_version=p_batch_version FOR SHARE;
  IF NOT FOUND OR v_batch_parish IS DISTINCT FROM p_parish_id THEN RAISE EXCEPTION 'Batch not found' USING ERRCODE='P0104'; END IF;
  SELECT EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_participants p
    WHERE p.batch_id=p_batch_id AND p.batch_version=p_batch_version AND p.participant_user_id=p_actor_user_id)
    INTO v_is_participant;
  IF v_role<>'platform_operator' AND NOT v_is_participant
     AND NOT public.historical_reconciliation_is_designated(p_parish_id,'reviewer',p_actor_user_id) THEN
    RAISE EXCEPTION 'Batch status is not available to this actor' USING ERRCODE='42501';
  END IF;
  SELECT count(*) INTO v_selected FROM public.historical_reconciliation_selections s WHERE s.batch_id=p_batch_id AND s.batch_version=p_batch_version;
  SELECT count(*) INTO v_decided FROM public.historical_reconciliation_decisions d WHERE d.batch_id=p_batch_id AND d.batch_version=p_batch_version;
  SELECT count(*),count(*) FILTER(WHERE p.outcome='linked'),count(*) FILTER(WHERE p.outcome='left_unlinked')
    INTO v_applied,v_linked,v_left FROM public.historical_reconciliation_application_progress p
    WHERE p.batch_id=p_batch_id AND p.batch_version=p_batch_version;
  v_status:=CASE WHEN EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='revocation_closed') THEN 'revocation_closed'
    WHEN EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='invalidated') THEN 'invalidated'
    WHEN EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.event_type='cancelled') THEN 'cancelled'
    WHEN EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.event_type='closed') THEN 'closed'
    WHEN EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_approvals a WHERE a.batch_id=p_batch_id AND a.batch_version=p_batch_version) THEN 'approved'
    WHEN EXISTS(SELECT 1 FROM public.historical_reconciliation_batch_events e WHERE e.batch_id=p_batch_id AND e.batch_version=p_batch_version AND e.event_type='frozen') THEN 'frozen'
    WHEN EXISTS(SELECT 1 FROM public.historical_reconciliation_lifecycle_events l WHERE l.batch_id=p_batch_id AND l.batch_version=p_batch_version AND l.event_type='coordinator_sponsored') THEN 'sponsored'
    ELSE 'draft' END;
  RETURN pg_catalog.jsonb_build_object('batchId',p_batch_id,'batchVersion',p_batch_version,'parishId',p_parish_id,
    'status',v_status,'selectedCount',v_selected,'decisionCount',v_decided,'appliedCount',v_applied,'linkedCount',v_linked,'remainUnlinkedCount',v_left);
END $$;

-- New objects are transferred to the protected owner and closed to direct
-- role access. Only the worker can execute the three read-only functions and
-- the fixed operation dispatcher; export remains unavailable.
ALTER TABLE public.historical_reconciliation_operation_ledger OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_designation_current OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_designation_events OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_batch_participants OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_selections OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_lifecycle_events OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_rollback_operator_replacement_events OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.mass_register_api_write_permits OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_transition_permits OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_transition_evidence OWNER TO mass_register_reconciliation_owner;
ALTER TABLE public.historical_reconciliation_rollback_evidence OWNER TO mass_register_reconciliation_owner;

ALTER FUNCTION public.reject_historical_reconciliation_append_only() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.assert_historical_reconciliation_six_participants(UUID,UUID,UUID,UUID,UUID,UUID) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.lock_historical_reconciliation_actor(UUID,UUID,UUID,UUID[]) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.assign_historical_reconciliation_participant(UUID,INTEGER,TEXT,UUID) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.assert_historical_reconciliation_json_keys(JSONB,TEXT[]) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.historical_reconciliation_is_designated(UUID,TEXT,UUID) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.historical_reconciliation_participant(UUID,INTEGER,TEXT) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.consume_historical_reconciliation_transition_permit() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.capture_historical_reconciliation_transition() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.assert_historical_reconciliation_transition_consumed() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.assert_historical_reconciliation_operation_completed() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.assert_historical_reconciliation_participant_authority(UUID,INTEGER,UUID,BOOLEAN) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.execute_historical_reconciliation_operation(UUID,UUID,UUID,INTEGER,TEXT,UUID,UUID,INTEGER,JSONB) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.get_historical_entry_inventory_page_v2(UUID,UUID,UUID,UUID,INTEGER) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.get_historical_reconciliation_mass_type_catalogue_page_v2(UUID,UUID,UUID,UUID,INTEGER) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.get_historical_reconciliation_batch_status_v1(UUID,UUID,UUID,UUID,INTEGER) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_revoke_auth_session_by_id(UUID,UUID) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.consume_mass_register_api_write_permit() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.assert_mass_register_api_write_permit_consumed() OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_authorize_entry_write(UUID,UUID,UUID,UUID,TEXT,BOOLEAN) OWNER TO mass_register_reconciliation_owner;
ALTER FUNCTION public.protected_authorize_mass_type_write(UUID,UUID,UUID,UUID,TEXT) OWNER TO mass_register_reconciliation_owner;
-- The final protected objects have now been transferred to the NOLOGIN owner.
SET LOCAL ROLE mass_register_reconciliation_owner;
REVOKE ALL ON TABLE public.historical_reconciliation_operation_ledger,
  public.historical_reconciliation_designation_current,public.historical_reconciliation_designation_events,
  public.historical_reconciliation_batch_participants,public.historical_reconciliation_selections,
  public.historical_reconciliation_lifecycle_events,public.historical_reconciliation_rollback_operator_replacement_events,
  public.mass_register_api_write_permits,public.historical_reconciliation_transition_permits,
  public.historical_reconciliation_transition_evidence,public.historical_reconciliation_rollback_evidence
  FROM PUBLIC,mass_register_api,mass_register_reconciliation_worker;
REVOKE ALL ON FUNCTION public.retain_mass_type_name_history(),
  public.reject_historical_reconciliation_append_only(),
  public.consume_mass_register_api_write_permit(),
  public.assert_mass_register_api_write_permit_consumed(),
  public.protected_authorize_entry_write(UUID,UUID,UUID,UUID,TEXT,BOOLEAN),
  public.protected_authorize_mass_type_write(UUID,UUID,UUID,UUID,TEXT),
  public.assert_historical_reconciliation_six_participants(UUID,UUID,UUID,UUID,UUID,UUID),
  public.lock_historical_reconciliation_actor(UUID,UUID,UUID,UUID[]),
  public.assign_historical_reconciliation_participant(UUID,INTEGER,TEXT,UUID),
  public.assert_historical_reconciliation_json_keys(JSONB,TEXT[]),
  public.historical_reconciliation_is_designated(UUID,TEXT,UUID),
  public.historical_reconciliation_participant(UUID,INTEGER,TEXT),
  public.consume_historical_reconciliation_transition_permit(),
  public.capture_historical_reconciliation_transition(),
  public.assert_historical_reconciliation_transition_consumed(),
  public.assert_historical_reconciliation_operation_completed(),
  public.assert_historical_reconciliation_participant_authority(UUID,INTEGER,UUID,BOOLEAN),
  public.execute_historical_reconciliation_operation(UUID,UUID,UUID,INTEGER,TEXT,UUID,UUID,INTEGER,JSONB),
  public.get_historical_entry_inventory_page_v2(UUID,UUID,UUID,UUID,INTEGER),
  public.get_historical_reconciliation_mass_type_catalogue_page_v2(UUID,UUID,UUID,UUID,INTEGER),
  public.get_historical_reconciliation_batch_status_v1(UUID,UUID,UUID,UUID,INTEGER),
  public.protected_revoke_auth_session_by_id(UUID,UUID),
  public.protected_lock_entry_actor(UUID,UUID,UUID),
  public.protected_authorize_entry_write(UUID,UUID,UUID,UUID,TEXT,BOOLEAN),
  public.protected_authorize_mass_type_write(UUID,UUID,UUID,UUID,TEXT)
  FROM PUBLIC,mass_register_api,mass_register_reconciliation_worker;
REVOKE ALL ON FUNCTION public.get_historical_entry_inventory_page(UUID,UUID,UUID,INTEGER),
  public.get_historical_reconciliation_mass_type_catalogue_page(UUID,UUID,UUID,INTEGER),
  public.record_historical_reconciliation_export_audit_event(UUID,UUID,UUID,BYTEA,TEXT,TEXT)
  FROM mass_register_reconciliation_worker;
GRANT EXECUTE ON FUNCTION public.execute_historical_reconciliation_operation(UUID,UUID,UUID,INTEGER,TEXT,UUID,UUID,INTEGER,JSONB),
  public.get_historical_entry_inventory_page_v2(UUID,UUID,UUID,UUID,INTEGER),
  public.get_historical_reconciliation_mass_type_catalogue_page_v2(UUID,UUID,UUID,UUID,INTEGER),
  public.get_historical_reconciliation_batch_status_v1(UUID,UUID,UUID,UUID,INTEGER)
  TO mass_register_reconciliation_worker;
GRANT EXECUTE ON FUNCTION public.protected_revoke_auth_session_by_id(UUID,UUID) TO mass_register_api;
GRANT EXECUTE ON FUNCTION public.protected_authorize_entry_write(UUID,UUID,UUID,UUID,TEXT,BOOLEAN),
  public.protected_authorize_mass_type_write(UUID,UUID,UUID,UUID,TEXT) TO mass_register_api;
GRANT EXECUTE ON FUNCTION public.protected_lock_entry_actor(UUID,UUID,UUID) TO mass_register_api;
GRANT EXECUTE ON FUNCTION public.digest(BYTEA,TEXT) TO mass_register_reconciliation_owner;

DO $ci$
DECLARE v_worker OID; v_owner OID; v_api OID; r RECORD; v_login RECORD;
BEGIN
  SELECT oid INTO v_owner FROM pg_catalog.pg_roles WHERE rolname='mass_register_reconciliation_owner';
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid='public.retain_mass_type_name_history()'::pg_catalog.regprocedure
      AND p.proowner=v_owner AND p.prosecdef
      AND p.proconfig @> ARRAY['search_path=pg_catalog, public']
  ) THEN
    RAISE EXCEPTION 'Mass Type history trigger must run as the protected owner with a fixed search_path';
  END IF;
  SELECT oid INTO v_worker FROM pg_catalog.pg_roles WHERE rolname='mass_register_reconciliation_worker';
  SELECT oid INTO v_owner FROM pg_catalog.pg_roles WHERE rolname='mass_register_reconciliation_owner';
  SELECT oid INTO v_api FROM pg_catalog.pg_roles WHERE rolname='mass_register_api';
  FOR r IN SELECT unnest(ARRAY[
    'public.historical_reconciliation_operation_ledger'::pg_catalog.regclass,
    'public.historical_reconciliation_designation_current'::pg_catalog.regclass,
    'public.historical_reconciliation_designation_events'::pg_catalog.regclass,
    'public.historical_reconciliation_batch_participants'::pg_catalog.regclass,
    'public.historical_reconciliation_selections'::pg_catalog.regclass,
    'public.historical_reconciliation_lifecycle_events'::pg_catalog.regclass,
    'public.historical_reconciliation_rollback_operator_replacement_events'::pg_catalog.regclass,
    'public.mass_register_api_write_permits'::pg_catalog.regclass,
    'public.historical_reconciliation_transition_permits'::pg_catalog.regclass,
    'public.historical_reconciliation_transition_evidence'::pg_catalog.regclass,
    'public.historical_reconciliation_rollback_evidence'::pg_catalog.regclass
  ]) AS rel LOOP
    IF pg_catalog.has_table_privilege(v_worker,r.rel,'SELECT') OR pg_catalog.has_table_privilege(v_worker,r.rel,'INSERT')
       OR pg_catalog.has_table_privilege(v_worker,r.rel,'UPDATE') OR pg_catalog.has_table_privilege(v_worker,r.rel,'DELETE')
       OR pg_catalog.has_table_privilege(v_worker,r.rel,'TRUNCATE') OR pg_catalog.has_table_privilege(v_worker,r.rel,'REFERENCES')
       OR pg_catalog.has_table_privilege(v_worker,r.rel,'TRIGGER')
       OR pg_catalog.has_table_privilege(v_api,r.rel,'SELECT') OR pg_catalog.has_table_privilege(v_api,r.rel,'INSERT')
       OR pg_catalog.has_table_privilege(v_api,r.rel,'UPDATE') OR pg_catalog.has_table_privilege(v_api,r.rel,'DELETE')
       OR pg_catalog.has_table_privilege(v_api,r.rel,'TRUNCATE') OR pg_catalog.has_table_privilege(v_api,r.rel,'REFERENCES')
       OR pg_catalog.has_table_privilege(v_api,r.rel,'TRIGGER') THEN
      RAISE EXCEPTION 'Application and worker roles must not directly access reconciliation tables';
    END IF;
    IF pg_catalog.has_any_column_privilege(v_worker,r.rel,'SELECT') OR pg_catalog.has_any_column_privilege(v_worker,r.rel,'INSERT')
       OR pg_catalog.has_any_column_privilege(v_worker,r.rel,'UPDATE') OR pg_catalog.has_any_column_privilege(v_worker,r.rel,'REFERENCES')
       OR pg_catalog.has_any_column_privilege(v_api,r.rel,'SELECT') OR pg_catalog.has_any_column_privilege(v_api,r.rel,'INSERT')
       OR pg_catalog.has_any_column_privilege(v_api,r.rel,'UPDATE') OR pg_catalog.has_any_column_privilege(v_api,r.rel,'REFERENCES') THEN
      RAISE EXCEPTION 'Application and worker roles must not have column-level reconciliation-table privileges';
    END IF;
  END LOOP;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c
    CROSS JOIN LATERAL pg_catalog.aclexplode(
      COALESCE(c.relacl,pg_catalog.acldefault('r',c.relowner))
    ) acl
    WHERE c.oid IN (
      'public.historical_reconciliation_operation_ledger'::pg_catalog.regclass,
      'public.historical_reconciliation_designation_current'::pg_catalog.regclass,
      'public.historical_reconciliation_designation_events'::pg_catalog.regclass,
      'public.historical_reconciliation_batch_participants'::pg_catalog.regclass,
      'public.historical_reconciliation_selections'::pg_catalog.regclass,
      'public.historical_reconciliation_lifecycle_events'::pg_catalog.regclass,
      'public.historical_reconciliation_rollback_operator_replacement_events'::pg_catalog.regclass,
      'public.mass_register_api_write_permits'::pg_catalog.regclass,
      'public.historical_reconciliation_transition_permits'::pg_catalog.regclass,
      'public.historical_reconciliation_transition_evidence'::pg_catalog.regclass,
      'public.historical_reconciliation_rollback_evidence'::pg_catalog.regclass
    ) AND acl.grantee<>v_owner
      AND NOT (
        acl.grantee=pg_catalog.to_regrole(SESSION_USER)::OID
        AND acl.privilege_type='REFERENCES' AND NOT acl.is_grantable
      )
  ) THEN RAISE EXCEPTION 'Reconciliation tables have unexpected named or PUBLIC grants'; END IF;
  FOR v_login IN
    SELECT oid,rolname FROM pg_catalog.pg_roles
    WHERE rolcanlogin AND NOT rolsuper
      AND NOT (
        EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='neon_superuser')
        AND pg_catalog.pg_has_role(oid,'neon_superuser','USAGE')
      )
      AND oid <> pg_catalog.to_regrole(SESSION_USER)::OID
  LOOP
    FOR r IN SELECT unnest(ARRAY[
      'public.historical_reconciliation_operation_ledger'::pg_catalog.regclass,
      'public.historical_reconciliation_designation_current'::pg_catalog.regclass,
      'public.historical_reconciliation_designation_events'::pg_catalog.regclass,
      'public.historical_reconciliation_batch_participants'::pg_catalog.regclass,
      'public.historical_reconciliation_selections'::pg_catalog.regclass,
      'public.historical_reconciliation_lifecycle_events'::pg_catalog.regclass,
      'public.historical_reconciliation_rollback_operator_replacement_events'::pg_catalog.regclass,
      'public.mass_register_api_write_permits'::pg_catalog.regclass,
      'public.historical_reconciliation_transition_permits'::pg_catalog.regclass,
      'public.historical_reconciliation_transition_evidence'::pg_catalog.regclass,
      'public.historical_reconciliation_rollback_evidence'::pg_catalog.regclass
    ]) AS rel LOOP
      IF pg_catalog.has_table_privilege(v_login.oid,r.rel,'SELECT') OR pg_catalog.has_table_privilege(v_login.oid,r.rel,'INSERT')
         OR pg_catalog.has_table_privilege(v_login.oid,r.rel,'UPDATE') OR pg_catalog.has_table_privilege(v_login.oid,r.rel,'DELETE')
         OR pg_catalog.has_table_privilege(v_login.oid,r.rel,'TRUNCATE')
         OR (pg_catalog.has_table_privilege(v_login.oid,r.rel,'REFERENCES')
             AND v_login.oid <> pg_catalog.to_regrole(SESSION_USER)::OID)
         OR pg_catalog.has_table_privilege(v_login.oid,r.rel,'TRIGGER')
         OR pg_catalog.has_any_column_privilege(v_login.oid,r.rel,'SELECT') OR pg_catalog.has_any_column_privilege(v_login.oid,r.rel,'INSERT')
         OR pg_catalog.has_any_column_privilege(v_login.oid,r.rel,'UPDATE') OR pg_catalog.has_any_column_privilege(v_login.oid,r.rel,'REFERENCES') THEN
        RAISE EXCEPTION 'LOGIN role % has direct reconciliation-table access to % (select %, insert %, update %, delete %, references %, trigger %)',
          v_login.rolname, r.rel::pg_catalog.regclass,
          pg_catalog.has_table_privilege(v_login.oid,r.rel,'SELECT'),
          pg_catalog.has_table_privilege(v_login.oid,r.rel,'INSERT'),
          pg_catalog.has_table_privilege(v_login.oid,r.rel,'UPDATE'),
          pg_catalog.has_table_privilege(v_login.oid,r.rel,'DELETE'),
          pg_catalog.has_table_privilege(v_login.oid,r.rel,'REFERENCES'),
          pg_catalog.has_table_privilege(v_login.oid,r.rel,'TRIGGER');
      END IF;
    END LOOP;
  END LOOP;
  IF NOT pg_catalog.has_function_privilege(v_worker,'public.execute_historical_reconciliation_operation(uuid,uuid,uuid,integer,text,uuid,uuid,integer,jsonb)','EXECUTE')
     OR NOT pg_catalog.has_function_privilege(v_worker,'public.get_historical_entry_inventory_page_v2(uuid,uuid,uuid,uuid,integer)','EXECUTE')
     OR NOT pg_catalog.has_function_privilege(v_worker,'public.get_historical_reconciliation_mass_type_catalogue_page_v2(uuid,uuid,uuid,uuid,integer)','EXECUTE')
     OR NOT pg_catalog.has_function_privilege(v_worker,'public.get_historical_reconciliation_batch_status_v1(uuid,uuid,uuid,uuid,integer)','EXECUTE')
     OR pg_catalog.has_function_privilege(v_worker,'public.get_historical_entry_inventory_page(uuid,uuid,uuid,integer)','EXECUTE')
     OR pg_catalog.has_function_privilege(v_worker,'public.get_historical_reconciliation_mass_type_catalogue_page(uuid,uuid,uuid,integer)','EXECUTE')
     OR pg_catalog.has_function_privilege(v_worker,'public.record_historical_reconciliation_export_audit_event(uuid,uuid,uuid,bytea,text,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Worker function allowlist is not exact';
  END IF;
  IF NOT pg_catalog.has_function_privilege(v_api,'public.protected_revoke_auth_session_by_id(uuid,uuid)','EXECUTE')
      OR NOT pg_catalog.has_function_privilege(v_api,'public.protected_lock_entry_actor(uuid,uuid,uuid)','EXECUTE')
      OR NOT pg_catalog.has_function_privilege(v_api,'public.protected_authorize_entry_write(uuid,uuid,uuid,uuid,text,boolean)','EXECUTE')
      OR NOT pg_catalog.has_function_privilege(v_api,'public.protected_authorize_mass_type_write(uuid,uuid,uuid,uuid,text)','EXECUTE')
     OR pg_catalog.has_function_privilege(v_api,'public.execute_historical_reconciliation_operation(uuid,uuid,uuid,integer,text,uuid,uuid,integer,jsonb)','EXECUTE')
     OR pg_catalog.has_function_privilege(v_api,'public.get_historical_entry_inventory_page_v2(uuid,uuid,uuid,uuid,integer)','EXECUTE')
     OR pg_catalog.has_function_privilege(v_api,'public.get_historical_reconciliation_mass_type_catalogue_page_v2(uuid,uuid,uuid,uuid,integer)','EXECUTE')
     OR pg_catalog.has_function_privilege(v_api,'public.get_historical_reconciliation_batch_status_v1(uuid,uuid,uuid,uuid,integer)','EXECUTE') THEN
    RAISE EXCEPTION 'API function grants do not match the protected allowlist';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid IN (
      'public.reject_historical_reconciliation_append_only()'::pg_catalog.regprocedure,
      'public.lock_historical_reconciliation_actor(uuid,uuid,uuid,uuid[])'::pg_catalog.regprocedure,
      'public.assign_historical_reconciliation_participant(uuid,integer,text,uuid)'::pg_catalog.regprocedure,
      'public.historical_reconciliation_is_designated(uuid,text,uuid)'::pg_catalog.regprocedure,
      'public.historical_reconciliation_participant(uuid,integer,text)'::pg_catalog.regprocedure,
      'public.consume_historical_reconciliation_transition_permit()'::pg_catalog.regprocedure,
      'public.capture_historical_reconciliation_transition()'::pg_catalog.regprocedure,
      'public.assert_historical_reconciliation_transition_consumed()'::pg_catalog.regprocedure,
      'public.assert_historical_reconciliation_operation_completed()'::pg_catalog.regprocedure,
      'public.assert_historical_reconciliation_participant_authority(uuid,integer,uuid,boolean)'::pg_catalog.regprocedure,
      'public.execute_historical_reconciliation_operation(uuid,uuid,uuid,integer,text,uuid,uuid,integer,jsonb)'::pg_catalog.regprocedure,
      'public.get_historical_entry_inventory_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
      'public.get_historical_reconciliation_mass_type_catalogue_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
      'public.get_historical_reconciliation_batch_status_v1(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
      'public.protected_revoke_auth_session_by_id(uuid,uuid)'::pg_catalog.regprocedure,
       'public.protected_lock_entry_actor(uuid,uuid,uuid)'::pg_catalog.regprocedure,
       'public.protected_authorize_entry_write(uuid,uuid,uuid,uuid,text,boolean)'::pg_catalog.regprocedure,
       'public.protected_authorize_mass_type_write(uuid,uuid,uuid,uuid,text)'::pg_catalog.regprocedure
    ) AND (p.proowner<>v_owner OR NOT p.prosecdef
      OR NOT COALESCE(p.proconfig @> ARRAY['search_path=pg_catalog, public'],FALSE))
  ) THEN RAISE EXCEPTION 'Protected functions must have the NOLOGIN owner and fixed search_path'; END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p CROSS JOIN LATERAL pg_catalog.aclexplode(COALESCE(p.proacl,pg_catalog.acldefault('f',p.proowner))) acl
    WHERE p.oid IN (
      'public.reject_historical_reconciliation_append_only()'::pg_catalog.regprocedure,
      'public.lock_historical_reconciliation_actor(uuid,uuid,uuid,uuid[])'::pg_catalog.regprocedure,
      'public.assign_historical_reconciliation_participant(uuid,integer,text,uuid)'::pg_catalog.regprocedure,
      'public.historical_reconciliation_is_designated(uuid,text,uuid)'::pg_catalog.regprocedure,
      'public.historical_reconciliation_participant(uuid,integer,text)'::pg_catalog.regprocedure,
      'public.consume_historical_reconciliation_transition_permit()'::pg_catalog.regprocedure,
      'public.capture_historical_reconciliation_transition()'::pg_catalog.regprocedure,
      'public.assert_historical_reconciliation_transition_consumed()'::pg_catalog.regprocedure,
      'public.assert_historical_reconciliation_operation_completed()'::pg_catalog.regprocedure,
      'public.assert_historical_reconciliation_participant_authority(uuid,integer,uuid,boolean)'::pg_catalog.regprocedure,
      'public.execute_historical_reconciliation_operation(uuid,uuid,uuid,integer,text,uuid,uuid,integer,jsonb)'::pg_catalog.regprocedure,
      'public.get_historical_entry_inventory_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
      'public.get_historical_reconciliation_mass_type_catalogue_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
      'public.get_historical_reconciliation_batch_status_v1(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
       'public.protected_revoke_auth_session_by_id(uuid,uuid)'::pg_catalog.regprocedure,
       'public.protected_lock_entry_actor(uuid,uuid,uuid)'::pg_catalog.regprocedure,
       'public.protected_authorize_entry_write(uuid,uuid,uuid,uuid,text,boolean)'::pg_catalog.regprocedure,
       'public.protected_authorize_mass_type_write(uuid,uuid,uuid,uuid,text)'::pg_catalog.regprocedure
    ) AND NOT (acl.grantee=v_owner AND acl.privilege_type='EXECUTE' AND NOT acl.is_grantable)
      AND NOT (acl.grantee=v_worker AND acl.privilege_type='EXECUTE' AND NOT acl.is_grantable AND p.oid IN (
        'public.execute_historical_reconciliation_operation(uuid,uuid,uuid,integer,text,uuid,uuid,integer,jsonb)'::pg_catalog.regprocedure,
        'public.get_historical_entry_inventory_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
        'public.get_historical_reconciliation_mass_type_catalogue_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
        'public.get_historical_reconciliation_batch_status_v1(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure
      )) AND NOT (acl.grantee=v_api AND acl.privilege_type='EXECUTE' AND NOT acl.is_grantable
        AND p.oid IN ('public.protected_revoke_auth_session_by_id(uuid,uuid)'::pg_catalog.regprocedure,
                       'public.protected_lock_entry_actor(uuid,uuid,uuid)'::pg_catalog.regprocedure,
                       'public.protected_authorize_entry_write(uuid,uuid,uuid,uuid,text,boolean)'::pg_catalog.regprocedure,
                       'public.protected_authorize_mass_type_write(uuid,uuid,uuid,uuid,text)'::pg_catalog.regprocedure))
  ) THEN RAISE EXCEPTION 'Protected function ACLs contain an unintended grant'; END IF;
  FOR r IN SELECT p.oid FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public' AND (p.proname LIKE 'historical_reconciliation%' OR p.proname LIKE 'execute_historical%')
      AND pg_catalog.has_function_privilege(v_worker,p.oid,'EXECUTE')
      AND p.oid NOT IN (
        'public.execute_historical_reconciliation_operation(uuid,uuid,uuid,integer,text,uuid,uuid,integer,jsonb)'::pg_catalog.regprocedure,
        'public.get_historical_entry_inventory_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
        'public.get_historical_reconciliation_mass_type_catalogue_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
        'public.get_historical_reconciliation_batch_status_v1(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure
      ) LOOP RAISE EXCEPTION 'Worker can execute an unapproved reconciliation helper'; END LOOP;
  IF v_owner IS NULL THEN RAISE EXCEPTION 'Protected function owner is unavailable'; END IF;
END $ci$;

-- Exhaustive effective function ACL check for every non-superuser LOGIN role.
-- The deployment login name is intentionally discovered by membership in the
-- NOLOGIN API permission role rather than hard-coded here. The worker login is
-- the sole direct grantee of the four reconciliation entry points.
DO $$
DECLARE
  v_owner OID;
  v_api OID;
  v_worker OID;
  v_login RECORD;
  v_function RECORD;
  v_acl RECORD;
  v_api_functions OID[] := ARRAY[
    'public.protected_redeem_registration_invitation(character,character varying,character varying,text)'::pg_catalog.regprocedure,
    'public.protected_create_auth_session(uuid,character,timestamp with time zone,character varying)'::pg_catalog.regprocedure,
    'public.protected_create_parish(uuid,uuid,character varying)'::pg_catalog.regprocedure,
    'public.protected_update_parish(uuid,uuid,uuid,character varying,character varying)'::pg_catalog.regprocedure,
    'public.protected_create_member_invitation(uuid,uuid,uuid,character)'::pg_catalog.regprocedure,
    'public.protected_create_first_admin_invitation(uuid,uuid,uuid,character)'::pg_catalog.regprocedure,
    'public.protected_revoke_invitation(uuid,uuid,uuid)'::pg_catalog.regprocedure,
    'public.protected_rotate_auth_session(character,character,timestamp with time zone,character varying)'::pg_catalog.regprocedure,
    'public.protected_revoke_auth_session(uuid,uuid,character)'::pg_catalog.regprocedure,
    'public.protected_revoke_all_user_sessions(uuid,uuid,uuid)'::pg_catalog.regprocedure,
    'public.protected_revoke_auth_session_by_id(uuid,uuid)'::pg_catalog.regprocedure,
    'public.protected_lock_entry_actor(uuid,uuid,uuid)'::pg_catalog.regprocedure,
    'public.protected_authorize_entry_write(uuid,uuid,uuid,uuid,text,boolean)'::pg_catalog.regprocedure,
    'public.protected_authorize_mass_type_write(uuid,uuid,uuid,uuid,text)'::pg_catalog.regprocedure
  ];
  v_worker_functions OID[] := ARRAY[
    'public.execute_historical_reconciliation_operation(uuid,uuid,uuid,integer,text,uuid,uuid,integer,jsonb)'::pg_catalog.regprocedure,
    'public.get_historical_entry_inventory_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
    'public.get_historical_reconciliation_mass_type_catalogue_page_v2(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure,
    'public.get_historical_reconciliation_batch_status_v1(uuid,uuid,uuid,uuid,integer)'::pg_catalog.regprocedure
  ];
BEGIN
  SELECT oid INTO v_owner FROM pg_catalog.pg_roles WHERE rolname='mass_register_reconciliation_owner';
  SELECT oid INTO v_api FROM pg_catalog.pg_roles WHERE rolname='mass_register_api';
  SELECT oid INTO v_worker FROM pg_catalog.pg_roles WHERE rolname='mass_register_reconciliation_worker';
  IF v_owner IS NULL OR v_api IS NULL OR v_worker IS NULL THEN
    RAISE EXCEPTION 'Protected role configuration is incomplete';
  END IF;

  FOR v_function IN
    SELECT p.oid, p.proname FROM pg_catalog.pg_proc p
    WHERE p.pronamespace='public'::pg_catalog.regnamespace AND p.proowner=v_owner
  LOOP
    FOR v_acl IN SELECT * FROM pg_catalog.aclexplode(
      COALESCE((SELECT p.proacl FROM pg_catalog.pg_proc p WHERE p.oid=v_function.oid),
               pg_catalog.acldefault('f',v_owner))
    ) LOOP
      IF v_acl.privilege_type='EXECUTE' AND (
           v_acl.grantee=0
           OR (v_acl.grantee<>v_owner AND NOT (
             v_acl.grantee=v_api AND v_function.oid=ANY(v_api_functions)
           ) AND NOT (
             v_acl.grantee=v_worker AND v_function.oid=ANY(v_worker_functions)
           ))
         ) THEN
        RAISE EXCEPTION 'Protected function % has an unexpected EXECUTE grant',v_function.proname;
      END IF;
    END LOOP;
  END LOOP;

  FOR v_login IN
    SELECT r.oid,r.rolname FROM pg_catalog.pg_roles r
    WHERE r.rolcanlogin AND NOT r.rolsuper
  LOOP
    FOR v_function IN
      SELECT p.oid,p.proname FROM pg_catalog.pg_proc p
      WHERE p.pronamespace='public'::pg_catalog.regnamespace AND p.proowner=v_owner
        AND pg_catalog.has_function_privilege(v_login.oid,p.oid,'EXECUTE')
    LOOP
      IF (v_function.oid=ANY(v_api_functions)
          AND pg_catalog.pg_has_role(v_login.oid,v_api,'MEMBER'))
         OR (v_function.oid=ANY(v_worker_functions) AND v_login.oid=v_worker) THEN
        CONTINUE;
      END IF;
      RAISE EXCEPTION 'LOGIN role % has unexpected effective EXECUTE on %',
        v_login.rolname,v_function.proname;
    END LOOP;
  END LOOP;
END $$;

-- Remove the migration-only trigger administration grant before commit.
DO $trigger_cleanup$
BEGIN
  EXECUTE pg_catalog.format(
    'REVOKE TRIGGER ON TABLE public.entries, public.mass_types FROM %I', SESSION_USER
  );
END $trigger_cleanup$;

-- Revoke the migration-only REFERENCES grant after all foreign-key DDL and
-- validation have completed. It is never committed as an application privilege.
DO $refs_cleanup$
DECLARE rel RECORD;
BEGIN
  FOR rel IN
    SELECT n.nspname, c.relname
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relkind IN ('r','p')
      AND c.relowner=(SELECT oid FROM pg_catalog.pg_roles WHERE rolname=CURRENT_USER)
  LOOP
    EXECUTE pg_catalog.format(
      'REVOKE REFERENCES ON TABLE %I.%I FROM %I', rel.nspname, rel.relname, SESSION_USER
    );
  END LOOP;
END $refs_cleanup$;

RESET ROLE;

-- Remove only the temporary self-grant; the provider-managed creator edge is
-- owned by Neon and remains untouched.
DO $$
DECLARE v_neon_managed BOOLEAN;
BEGIN
  SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='neon_superuser')
    INTO v_neon_managed;
  IF v_neon_managed THEN
    EXECUTE pg_catalog.format(
      'REVOKE %I FROM CURRENT_USER GRANTED BY CURRENT_USER',
      'mass_register_reconciliation_owner'
    );
  END IF;
END;
$$;

-- Recheck every non-superuser LOGIN after removing the migrator's temporary
-- SET membership. No LOGIN may retain direct identity-table DML or guard bypass.
DO $$
DECLARE role_row RECORD;
BEGIN
  FOR role_row IN
    SELECT oid, rolname FROM pg_catalog.pg_roles r
    WHERE r.rolcanlogin AND NOT r.rolsuper
      AND NOT (EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='neon_superuser')
        AND pg_catalog.pg_has_role(r.oid,'neon_superuser','USAGE'))
  LOOP
    IF EXISTS (
      SELECT 1 FROM (VALUES
        ('public.users'::pg_catalog.regclass),
        ('public.parishes'::pg_catalog.regclass),
        ('public.refresh_tokens'::pg_catalog.regclass),
        ('public.invitations'::pg_catalog.regclass),
        ('public.identity_mutation_proofs'::pg_catalog.regclass)
      ) AS rels(relation_oid)
      WHERE pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'INSERT')
         OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'UPDATE')
         OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'DELETE')
         OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'TRUNCATE')
         OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'TRIGGER')
         OR pg_catalog.has_any_column_privilege(role_row.oid, rels.relation_oid, 'INSERT')
         OR pg_catalog.has_any_column_privilege(role_row.oid, rels.relation_oid, 'UPDATE')
         OR (rels.relation_oid = 'public.identity_mutation_proofs'::pg_catalog.regclass AND (
           pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'SELECT')
           OR pg_catalog.has_table_privilege(role_row.oid, rels.relation_oid, 'REFERENCES')
           OR pg_catalog.has_any_column_privilege(role_row.oid, rels.relation_oid, 'SELECT')
           OR pg_catalog.has_any_column_privilege(role_row.oid, rels.relation_oid, 'REFERENCES')
         ))
    ) THEN
      RAISE EXCEPTION 'LOGIN role % retains direct identity-table DML after bootstrap cleanup', role_row.rolname;
    END IF;
    IF pg_catalog.has_table_privilege(role_row.oid, 'public.entries', 'TRIGGER')
       OR pg_catalog.has_table_privilege(role_row.oid, 'public.entries', 'TRUNCATE')
       OR pg_catalog.has_table_privilege(role_row.oid, 'public.mass_types', 'TRIGGER')
       OR pg_catalog.has_table_privilege(role_row.oid, 'public.mass_types', 'TRUNCATE') THEN
      RAISE EXCEPTION 'LOGIN role % can bypass entry or Mass Type row guards after bootstrap cleanup', role_row.rolname;
    END IF;
  END LOOP;
END;
$$;

INSERT INTO public.staged_migration_completions (migration_key, completed_at)
VALUES ('011_historical_entry_mass_type_reconciliation', pg_catalog.now())
ON CONFLICT (migration_key) DO UPDATE
SET completed_at = EXCLUDED.completed_at;

COMMIT;
