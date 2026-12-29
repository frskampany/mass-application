# P3-04 — Neon role preflight findings

**Status:** Read-only preflight completed; migration 011 remains blocked.

## Evidence captured from Neon SQL Editor

The operator ran the read-only preflight against the Neon project and selected the `Primary` branch / `neondb` database.

Observed results:

- `current_user` and `session_user`: `neondb_owner`.
- PostgreSQL version: `18.7` (`server_version_num = 180007`).
- `neondb_owner` is a member of `neon_superuser`; this is a Neon-managed role membership, not proof that the current role has PostgreSQL `rolsuper = true`.
- `neon_service` is also a member of `neon_superuser`.
- The six staged completion markers 005 through 010 are present:
  - `005_parish_invitation_foundation`
  - `006_finalize_user_parish_mapping`
  - `007_parish_mass_type_ownership`
  - `008_finalize_entry_mass_type_mapping`
  - `009_mass_type_defaults_entry_idempotency`
  - `010_backfill_existing_parish_default_mass_types`
- The migration 011 completion marker is absent.
- The preflight's base-relation checks for parishes, users, entries, mass_types, refresh_tokens, invitations and staged completion markers returned true.
- The custom roles `mass_register_reconciliation_owner`, `mass_register_reconciliation_worker`, `mass_register_api`, and `mass_register_identity_owner` were not present in the inspected role list.

## Compatibility blocker

Migration 011 currently queries `pg_roles.rolsuper` for `CURRENT_USER` and raises an exception unless it is true. The Neon preflight shows that `neondb_owner` is not a PostgreSQL superuser, despite its membership in the managed `neon_superuser` role.

Therefore, the current migration's superuser gate is incompatible with the observed Neon execution role. Do not work around this by granting membership in a managed role, changing role attributes, or weakening the gate without replacing the privileged operations with a reviewed Neon-supported design.

The migration also assumes it can create/alter protected object ownership and role ACLs in ways that must be tested against Neon. PostgreSQL version compatibility alone does not establish that those operations are permitted.

## Required engineering work before any production migration

1. Inventory every `ALTER ... OWNER`, `GRANT`, `REVOKE`, role membership check, and protected function/table owner assumption in migration 011.
2. Separate identity/auth function ownership from reconciliation-ledger ownership; do not simply remove broad grants from the reconciliation owner because the existing auth and parish flows depend on protected functions.
3. Design role provisioning for Neon using only supported project roles and permissions. Keep LOGIN credentials outside source control and chat.
4. Replace the superuser-only precondition only after proving that the required DDL and ACL operations can be executed by the actual Neon migration role. If Neon cannot support the intended boundary, redesign the boundary rather than bypassing it.
5. Add disposable-Neon or equivalent integration coverage for role creation, ownership transfer, function execution, ACL assertions, and application login/session/parish/invitation flows.
6. Rehearse on a restored non-production copy, verify backup/restore, and obtain explicit release approval before applying migration 011 to production.

## Safety boundary

This preflight was read-only. No custom roles were created, no privileges were granted or revoked, no object ownership was changed, migration 011 was not executed, and no production data was modified.

**Release decision:** BLOCKED — continue with implementation and disposable-environment testing only.
