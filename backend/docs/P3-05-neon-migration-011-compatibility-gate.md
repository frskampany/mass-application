# P3-05 — Neon PostgreSQL 18.7 compatibility gate for migration 011

## Status

**BLOCKED — do not execute migration 011 on the Neon production branch yet.**

This document records the read-only Neon Console preflight supplied during the P3-04 review. It is a deployment gate, not permission to run SQL or alter production.

## Observed Neon state

The screenshots show the following:

- PostgreSQL server version: **18.7** (server_version_num = 180007), so the migration's PostgreSQL 15+ version requirement is satisfied.
- Database/session role: **neondb_owner**.
- neondb_owner has rolsuper = false.
- The role-membership query shows neondb_owner is a member of Neon-managed neon_superuser and neon_service; the membership rows show admin_option = false.
- pg_has_role(current_user, 'neon_superuser', 'MEMBER') and the corresponding USAGE check returned true, while current_setting('is_superuser') returned off.
- The staged completion table contains exactly the six expected markers for migrations 005 through 010: 005_parish_invitation_foundation, 006_finalize_user_parish_mapping, 007_parish_mass_type_ownership, 008_finalize_entry_mass_type_mapping, 009_mass_type_defaults_entry_idempotency, and 010_backfill_existing_parish_default_mass_types.
- The read-only count query returned zero parishes, users, entries, Mass Types, and existing default Mass Types at the time of the screenshot. The required base relations and completion-marker relation were present.
- A manual Neon snapshot was created and is visible in Backup & Restore.

These are observations from the supplied screenshots, not a live connection check. Re-run the read-only preflight immediately before any future deployment.

## Hard blocker in migration 011

The current migration explicitly reads pg_roles.rolsuper for CURRENT_USER and raises:

> Migration 011 requires a database superuser to establish the protected owner and worker grants

Being a member of Neon-managed neon_superuser is not the same as PostgreSQL's rolsuper = true. The observed session therefore fails this migration gate even though Neon reports the managed role membership as usable. Do not work around this by weakening the guard or granting extra membership.

The migration also transfers ownership of many objects and changes schema/table/function ACLs. Neon managed roles and schema ownership rules must be rehearsed against a disposable Neon branch before those statements are considered compatible.

## Required engineering work before migration 011

1. Preserve the current fail-closed superuser check until a provider-supported, least-privilege ownership strategy is proven.
2. Separate reconciliation-ledger ownership from identity/auth/session ownership. The current migration assigns both sets of functions and identity_mutation_proofs to mass_register_reconciliation_owner; this mixes unrelated trust boundaries.
3. Rework the ownership and ACL assertions as one reviewed change. Include every SECURITY DEFINER function, trigger function, table, sequence, default privilege, and API/worker grant. Do not simply revoke the broad grants: auth, invitation, parish, and session flows call these protected functions.
4. Determine which Neon role can legitimately own protected objects and whether it can grant the required privileges without being a PostgreSQL superuser. Document the supported Neon-specific path; if no safe path exists, migration 011 remains unsupported on this provider.
5. Rehearse the exact revised migration on a disposable Neon branch restored from the snapshot. Verify both successful application and rollback/recovery. Do not use the production branch for rehearsal.
6. Run backend tests and real database integration tests for login, invitation redemption, parish creation/update, session creation/rotation/revocation, ordinary entry writes, Mass Type writes, and reconciliation worker read-only access.
7. Only after all checks pass, schedule a controlled production change with a fresh backup and a reviewed rollback plan.

## Current production gate

- Migrations 005–010: completion markers observed.
- Migration 011: **not applied** (no 011 completion marker was shown).
- Snapshot: created (as shown in Neon Console).
- Role/ACL compatibility: **not proven**.
- Production deployment: **not approved**.

No credentials, connection strings, role passwords, or tokens belong in this document or in GitHub issues/PR comments.