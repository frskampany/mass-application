-- Neon-specific, read-only preflight for staged migration 011.
-- Run this in the Neon SQL Editor on the intended branch/database.
-- This script performs SELECTs only. It does not create roles, grant privileges,
-- lock tables, write migration markers, or apply migration 011.

-- 1) Server and effective connection identity.
SELECT
  current_database() AS database_name,
  session_user AS session_role,
  current_user AS effective_role,
  current_setting('server_version') AS postgres_version,
  current_setting('server_version_num')::integer AS postgres_version_num,
  r.rolsuper AS effective_role_is_postgres_superuser,
  r.rolcreaterole AS effective_role_can_create_roles,
  r.rolcreatedb AS effective_role_can_create_databases,
  r.rolbypassrls AS effective_role_bypasses_rls,
  EXISTS (
    SELECT 1
    FROM pg_catalog.pg_roles ns
    WHERE ns.rolname = 'neon_superuser'
      AND pg_catalog.pg_has_role(current_user, ns.oid, 'MEMBER')
  ) AS is_member_of_neon_superuser
FROM pg_catalog.pg_roles r
WHERE r.rolname = current_user;

-- 2) Neon role membership facts. On PostgreSQL 16+, role creation can leave
-- an ADMIN-only membership row granted by cloud_admin. Such a row is not
-- equivalent to SET or INHERIT and must not be mistaken for effective access.
SELECT
  parent.rolname AS granted_role,
  member.rolname AS member_role,
  grantor.rolname AS grantor_role,
  m.admin_option,
  m.inherit_option,
  m.set_option
FROM pg_catalog.pg_auth_members m
JOIN pg_catalog.pg_roles parent ON parent.oid = m.roleid
JOIN pg_catalog.pg_roles member ON member.oid = m.member
JOIN pg_catalog.pg_roles grantor ON grantor.oid = m.grantor
WHERE parent.rolname IN (
        'neon_superuser',
        'mass_register_reconciliation_owner',
        'mass_register_reconciliation_worker',
        'mass_register_api'
      )
   OR member.rolname IN (
        current_user,
        'mass_register_reconciliation_owner',
        'mass_register_reconciliation_worker',
        'mass_register_api'
      )
ORDER BY parent.rolname, member.rolname, grantor.rolname;

-- 3) Expected migration roles and their attributes (zero rows means they
-- have not yet been provisioned; do not infer that they are safe to create
-- through the Neon Console, which assigns neon_superuser membership).
SELECT
  rolname,
  rolcanlogin,
  rolsuper,
  rolcreatedb,
  rolcreaterole,
  rolreplication,
  rolbypassrls,
  rolinherit
FROM pg_catalog.pg_roles
WHERE rolname IN (
  'mass_register_reconciliation_owner',
  'mass_register_reconciliation_worker',
  'mass_register_api',
  'mass_register_identity_owner'
)
ORDER BY rolname;

-- 4) Required staged migration markers.
SELECT migration_key, completed_at
FROM public.staged_migration_completions
WHERE migration_key IN (
  '005_parish_invitation_foundation',
  '006_finalize_user_parish_mapping',
  '007_parish_mass_type_ownership',
  '008_finalize_entry_mass_type_mapping',
  '009_mass_type_defaults_entry_idempotency',
  '010_backfill_existing_parish_default_mass_types',
  '011_historical_entry_mass_type_reconciliation'
)
ORDER BY migration_key;

-- 5) Fresh-schema counts. This is diagnostic only; non-zero values are not
-- required for migration 011, but unexpected missing relations are blockers.
SELECT
  to_regclass('public.parishes') IS NOT NULL AS has_parishes,
  to_regclass('public.users') IS NOT NULL AS has_users,
  to_regclass('public.entries') IS NOT NULL AS has_entries,
  to_regclass('public.mass_types') IS NOT NULL AS has_mass_types,
  to_regclass('public.refresh_tokens') IS NOT NULL AS has_refresh_tokens,
  to_regclass('public.invitations') IS NOT NULL AS has_invitations,
  to_regclass('public.staged_migration_completions') IS NOT NULL AS has_completion_markers;
