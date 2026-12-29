# P3-13 — Neon application role provisioning contract

## Status

**Preparation only. Do not create production roles or apply migration 011 from this document.**

The disposable Neon branch role inventory supplied in screenshots contains:
- `neondb_owner` (LOGIN, role-creation capable)
- `neon_extension_manager` (NOLOGIN)
- `token_roles` (NOLOGIN)

It does not contain the migration's required application roles:
- `mass_register_api`
- `mass_register_reconciliation_owner`
- `mass_register_reconciliation_worker`

The current migration 011 requires:
- API permission role: NOLOGIN, non-superuser, no CREATEDB/CREATEROLE/REPLICATION/BYPASSRLS, NOINHERIT.
- Reconciliation owner: NOLOGIN, non-superuser, no CREATEDB/CREATEROLE/REPLICATION/BYPASSRLS; at migration preflight it must have no memberships or grantees.
- Reconciliation worker: LOGIN, non-superuser, no CREATEDB/CREATEROLE/REPLICATION/BYPASSRLS, NOINHERIT; at migration preflight it must have no memberships or grantees.
- Migration executor: current SQL additionally requires `rolsuper = true`, which observed Neon `neondb_owner` does not satisfy.

The migration later discovers a deployment LOGIN role through membership in `mass_register_api`. Therefore the deployment connection role must be distinct from the NOLOGIN permission role and must receive only the intended API membership. The exact deployment role name and hosting secret configuration have not yet been verified from the repository/runtime environment; do not invent a login role name or create a password-bearing role until that mapping is confirmed.

## Neon provider membership observation

A disposable role probe showed a membership row granted by `cloud_admin` already existed before the explicit grant, and a row remained after the attempted revoke. This may be Neon-managed membership behavior. Never assume that a membership row was created by the current transaction or blindly revoke a provider-managed grant. Record grantor, ADMIN/INHERIT/SET options, and verify effective access for each principal.

## Safe next sequence

1. Identify the actual backend deployment LOGIN role from the hosting configuration (name only; never share credentials).
2. Confirm whether Neon automatically creates a membership edge for roles created by `neondb_owner`, including grantor and SET option.
3. Create the three required application roles only on a disposable Neon branch, with restrictive attributes and no passwords embedded in SQL or source control.
4. Configure the worker password through Neon’s secure role/password UI and the worker hosting secret store; do not paste it into chat, SQL history, screenshots, or GitHub.
5. Grant the deployment LOGIN role membership in `mass_register_api` only after confirming the app connection uses that login and the role's exact API permission path.
6. Verify owner and worker role membership/grantee state, API effective privileges, schema CREATE, and SET ROLE behavior.
7. Do not attempt migration 011 while the superuser guard and owner membership lifecycle remain unresolved.

## Candidate role attributes (reference only)

The following is an attribute contract, not a ready-to-run script. The actual deployment login role name and Neon membership behavior must be established first.

```sql
-- API permission role:
-- NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
-- NOREPLICATION NOBYPASSRLS NOINHERIT

-- Reconciliation owner:
-- NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
-- NOREPLICATION NOBYPASSRLS

-- Reconciliation worker:
-- LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
-- NOREPLICATION NOBYPASSRLS NOINHERIT
-- Set its password only through Neon secure role management.
```

## Decision

The role contract is understood, but provisioning is not complete. Migration 011 remains fail-closed and unapplied. The next implementation task is a reviewed Neon-compatible role lifecycle and identity/reconciliation owner split, followed by a full disposable-branch rehearsal and application integration tests.

## Safety

- Documentation only.
- No roles were created or altered by this task.
- No credentials were requested or recorded.
- No production database operation occurred.
