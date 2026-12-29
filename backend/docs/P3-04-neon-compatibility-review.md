# Neon PostgreSQL compatibility review for staged migration 011

## Scope

This is a platform-compatibility review, not an approval to run migration 011.
The read-only SQL preflight is in
`backend/database/preflight/011_neon_readiness.sql`.

The Neon project screenshots supplied during this review show PostgreSQL
18.7, a connection as `neondb_owner`, membership in `neon_superuser`,
and `is_superuser = off`. The fresh database also showed zero rows in
`users`, `entries`, `audit_logs`, `refresh_tokens`, and `mass_types`.
The staged completion markers shown in the console include migrations
005 through 010, with migration 011 absent.

## Confirmed incompatibility

Migration 011 currently reads `pg_roles.rolsuper` for `CURRENT_USER` and
raises an exception unless it is true. That is incompatible with the Neon
managed role model: Neon explicitly documents that `neon_superuser` is not
a PostgreSQL superuser. Membership in `neon_superuser` must not be treated
as equivalent to `rolsuper = true`.

Neon documentation also describes PostgreSQL 16+ role-creation behavior:
roles created with SQL by a CREATEROLE role can receive a bootstrap
ADMIN-only membership row (grantor `cloud_admin`, with SET and INHERIT
disabled). The current migration rejects any membership row where the
worker or owner role appears as either member or granted role. That blanket
check can reject this managed-service bootstrap row even though it does not
confer SET or inherited privileges.

References:
- Neon role model: https://neon.com/docs/manage/roles
- Neon database access and ownership requirements:
  https://neon.com/docs/manage/database-access

## Important ownership nuance

Neon does not allow its managed `neon_superuser` role to own database
objects. Neon documents a supported pattern for assigning an object to a
NOLOGIN owner role: grant that owner role to the current administrator with
the SET option, grant the owner CREATE on the target schema, transfer the
object, then remove the temporary membership and schema grant.

This is not a blanket replacement for PostgreSQL superuser. The migration
must explicitly prove that every ownership transfer and ACL operation it
needs is supported by the connected Neon role. It must not silently replace
the superuser assertion with `pg_has_role(..., 'neon_superuser', 'MEMBER')`.

## Required implementation before migration 011 can be approved

1. Separate reconciliation-ledger ownership from identity/authentication
   function ownership. The current migration assigns identity and ordinary
   API-write security-definer functions to the reconciliation owner, which
   is broader than the intended ledger boundary.
2. Add a dedicated `mass_register_identity_owner` NOLOGIN role and transfer
   identity proof objects/functions and identity/auth functions to it.
3. Replace the unconditional `rolsuper` gate with a Neon-aware capability
   preflight that checks the exact role, schema, object-owner and ACL
   operations needed. Fail closed when any operation is unsupported.
4. Make membership assertions inspect `admin_option`,
   `inherit_option`, `set_option`, and grantor. Permit only the documented
   Neon bootstrap ADMIN-only membership row where appropriate; continue to
   reject SET/INHERIT membership for the worker and API roles.
5. Implement temporary owner-role SET membership and schema CREATE grants
   only around explicit ownership transfers, then revoke them and verify
   that no effective membership or excess schema privileges remain.
6. Add a disposable-Neon rehearsal covering all ownership transfers,
   function ACLs, trigger execution, API auth/session flows, worker access,
   rollback, and repeat-run rejection.

## Current decision

**BLOCKED — do not run migration 011 on the Neon production branch.**

The SQL preflight is SELECT-only. It is safe to run to collect role and
schema facts, but a passing preflight alone does not authorize migration 011.
No role, grant, object, migration marker, or production data is changed by
this review.
