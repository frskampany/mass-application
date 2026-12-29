-- Mass Register V2.0 - staged, mapping-gated tenant finalization (006)
--
-- Apply only after 005 has been applied explicitly, a reviewed mapping has
-- been loaded into public.tenant_user_parish_mapping, and its coverage has been
-- independently verified. This file is outside database/migrations/ and is
-- never picked up by either automatic migration runner.
--
-- Missing or conflicting mappings abort the transaction. No default parish is
-- selected and entries.type is never updated.

BEGIN;

SET LOCAL search_path TO pg_catalog, public;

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
         AND c.conkey = ARRAY[(
           SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'migration_key'
             AND a.attnum > 0 AND NOT a.attisdropped
         )]::smallint[]
     ) OR NOT EXISTS (
       SELECT 1 FROM public.staged_migration_completions
       WHERE migration_key = '005_parish_invitation_foundation'
     ) THEN
    RAISE EXCEPTION 'Migration 006 requires the exact public migration-marker schema and completed migration 005';
  END IF;

  IF pg_catalog.to_regclass('public.parishes') IS NULL
     OR pg_catalog.to_regclass('public.tenant_user_parish_mapping') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'users'
         AND column_name = 'parish_id' AND data_type = 'uuid' AND is_nullable = 'YES'
     ) OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'entries'
         AND column_name = 'parish_id' AND data_type = 'uuid' AND is_nullable = 'YES'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.users'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
                               WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id'
                                 AND a.attnum > 0 AND NOT a.attisdropped)]::smallint[]
         AND c.confrelid = 'public.parishes'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
                                WHERE a.attrelid = c.confrelid AND a.attname = 'id'
                                  AND a.attnum > 0 AND NOT a.attisdropped)]::smallint[]
         AND c.confdeltype = 'r' AND c.confupdtype = 'a'
     ) OR (SELECT COUNT(*) FROM information_schema.columns
           WHERE table_schema = 'public' AND table_name = 'tenant_user_parish_mapping') <> 6
     OR EXISTS (
       SELECT 1
       FROM (VALUES
         ('user_id', 'uuid', 'NO'),
         ('parish_id', 'uuid', 'NO'),
         ('mapped_by_user_id', 'uuid', 'YES'),
         ('approved_by_user_id', 'uuid', 'YES'),
         ('approved_at', 'timestamp with time zone', 'YES'),
         ('created_at', 'timestamp with time zone', 'NO')
       ) AS expected(column_name, data_type, is_nullable)
       LEFT JOIN information_schema.columns c
         ON c.table_schema = 'public' AND c.table_name = 'tenant_user_parish_mapping'
        AND c.column_name = expected.column_name
       WHERE c.column_name IS NULL OR c.data_type IS DISTINCT FROM expected.data_type
          OR c.is_nullable IS DISTINCT FROM expected.is_nullable
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_user_parish_mapping'::pg_catalog.regclass
         AND c.contype = 'p' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'user_id')]::smallint[]
     ) OR (SELECT COUNT(*) FROM pg_catalog.pg_constraint
           WHERE conrelid = 'public.tenant_user_parish_mapping'::pg_catalog.regclass
             AND contype = 'f') <> 4 OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_user_parish_mapping'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'user_id')]::smallint[]
         AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.confrelid AND a.attname = 'id')]::smallint[]
         AND c.confdeltype = 'c' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_user_parish_mapping'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'parish_id')]::smallint[]
         AND c.confrelid = 'public.parishes'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.confrelid AND a.attname = 'id')]::smallint[]
         AND c.confdeltype = 'r' AND c.confupdtype = 'a'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint c
       WHERE c.conrelid = 'public.tenant_user_parish_mapping'::pg_catalog.regclass
         AND c.contype = 'f' AND c.convalidated AND NOT c.condeferrable
         AND c.conkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.conrelid AND a.attname = 'mapped_by_user_id')]::smallint[]
         AND c.confrelid = 'public.users'::pg_catalog.regclass
         AND c.confkey = ARRAY[(SELECT a.attnum FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = c.confrelid AND a.attname = 'id')]::smallint[]
         AND c.confdeltype = 'n' AND c.confupdtype = 'a'
     ) THEN
    RAISE EXCEPTION 'Migration 006 requires the current migration 005 parish schema';
  END IF;
END;
$$;

-- Apply in a reviewed maintenance window. Freeze mapping writes before validating
-- approval provenance, then lock entries before users as required by the entry
-- foreign-key relationship. This keeps the checked mappings stable through commit.
LOCK TABLE public.tenant_user_parish_mapping IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.entries, public.users IN ACCESS EXCLUSIVE MODE;

DO $$
BEGIN
  -- Require the reviewed approval relationship itself, not merely its name.
  -- This also handles older mapping-table drafts where ADD COLUMN IF NOT EXISTS
  -- may have found an existing approved_by_user_id without adding its FK.
  IF (
    SELECT COUNT(*)
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = 'public.tenant_user_parish_mapping'::pg_catalog.regclass
      AND c.contype = 'f'
      AND c.conkey = ARRAY[(
        SELECT a.attnum FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = c.conrelid
          AND a.attname = 'approved_by_user_id'
          AND a.attnum > 0 AND NOT a.attisdropped
      )]::smallint[]
  ) <> 1 OR NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = 'public.tenant_user_parish_mapping'::pg_catalog.regclass
      AND c.contype = 'f'
      AND c.convalidated
      AND NOT c.condeferrable
      AND c.confmatchtype = 's'
      AND c.confdeltype = 'r'
      AND c.confupdtype = 'a'
      AND c.conkey = ARRAY[(
        SELECT a.attnum FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = c.conrelid
          AND a.attname = 'approved_by_user_id'
          AND a.attnum > 0 AND NOT a.attisdropped
      )]::smallint[]
      AND c.confrelid = 'public.users'::pg_catalog.regclass
      AND c.confkey = ARRAY[(
        SELECT a.attnum FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = c.confrelid
          AND a.attname = 'id'
          AND a.attnum > 0 AND NOT a.attisdropped
      )]::smallint[]
  ) OR NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.tenant_user_parish_mapping'::pg_catalog.regclass
      AND a.attname = 'approved_by_user_id'
      AND a.attnum > 0 AND NOT a.attisdropped
      AND a.atttypid = 'pg_catalog.uuid'::pg_catalog.regtype
  ) THEN
    RAISE EXCEPTION 'Tenant mapping requires the exact validated approved_by_user_id foreign key to public.users(id)';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.users u
    LEFT JOIN public.tenant_user_parish_mapping m ON m.user_id = u.id
    WHERE u.role <> 'platform_operator'
      AND u.parish_id IS NULL
      AND m.user_id IS NULL
  ) THEN
    RAISE EXCEPTION 'Tenant finalization requires an explicit mapping for every unassigned user';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.tenant_user_parish_mapping m
    JOIN public.users u ON u.id = m.user_id
    WHERE u.role = 'platform_operator'
       OR (u.parish_id IS NOT NULL AND u.parish_id <> m.parish_id)
  ) THEN
    RAISE EXCEPTION 'Tenant mapping contains a platform operator or conflicts with an existing assignment';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.tenant_user_parish_mapping m
    LEFT JOIN public.users reviewer ON reviewer.id = m.approved_by_user_id
    WHERE m.approved_by_user_id IS NULL
       OR m.approved_at IS NULL
       OR NOT pg_catalog.isfinite(m.approved_at)
       OR m.approved_at > NOW()
       OR reviewer.id IS NULL
       OR reviewer.role <> 'platform_operator'
       OR reviewer.parish_id IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Tenant mapping requires approval provenance from a platform operator';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.entries e
    JOIN public.users u ON u.id = e.user_id
    WHERE e.parish_id IS NOT NULL AND e.parish_id <> u.parish_id
  ) THEN
    RAISE EXCEPTION 'Existing entry parish assignment conflicts with its owning user';
  END IF;
END;
$$;

UPDATE public.users u
SET parish_id = m.parish_id
FROM public.tenant_user_parish_mapping m
WHERE u.id = m.user_id
  AND u.role <> 'platform_operator'
  AND u.parish_id IS NULL;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.users
    WHERE (role = 'platform_operator' AND parish_id IS NOT NULL)
       OR (role IN ('admin', 'user') AND parish_id IS NULL)
  ) THEN
    RAISE EXCEPTION 'Tenant finalization left a user without a valid parish assignment';
  END IF;
END;
$$;

UPDATE public.entries e
SET parish_id = u.parish_id
FROM public.users u
WHERE e.user_id = u.id AND e.parish_id IS NULL;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.entries
    WHERE parish_id IS NULL
  ) THEN
    RAISE EXCEPTION 'Tenant finalization left an entry without its owner parish';
  END IF;
END;
$$;

ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_tenant_membership_check;
ALTER TABLE public.users
  ADD CONSTRAINT users_tenant_membership_check
  CHECK (
    (role = 'platform_operator' AND parish_id IS NULL) OR
    (role IN ('admin', 'user') AND parish_id IS NOT NULL)
  );

ALTER TABLE public.entries ALTER COLUMN parish_id SET NOT NULL;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conname = 'users_id_parish_id_key'
      AND conrelid = 'public.users'::pg_catalog.regclass
  ) THEN
    ALTER TABLE public.users
      ADD CONSTRAINT users_id_parish_id_key UNIQUE (id, parish_id);
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conname = 'entries_user_id_fkey'
      AND conrelid = 'public.entries'::pg_catalog.regclass
  ) THEN
    ALTER TABLE public.entries DROP CONSTRAINT entries_user_id_fkey;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conname = 'entries_user_parish_fkey'
      AND conrelid = 'public.entries'::pg_catalog.regclass
  ) THEN
    ALTER TABLE public.entries
      ADD CONSTRAINT entries_user_parish_fkey
      FOREIGN KEY (user_id, parish_id)
      REFERENCES public.users (id, parish_id)
      ON DELETE CASCADE;
  END IF;
END;
$$;

INSERT INTO public.staged_migration_completions (migration_key, completed_at)
VALUES ('006_finalize_user_parish_mapping', pg_catalog.now())
ON CONFLICT (migration_key) DO UPDATE
SET completed_at = EXCLUDED.completed_at;

COMMIT;
