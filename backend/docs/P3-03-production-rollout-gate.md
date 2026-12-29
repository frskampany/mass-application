# P3-03 Production Rollout Gate

This is a release gate, not an authorization to run migration 011 or any follow-up SQL in production.

## Current release state

- Review-only branch: `p3-03/database-role-hardening`
- Current branch change: security review documentation only.
- Migration 011 has **not** been changed, executed, or marked complete by this work.
- No production database connection is available through this GitHub repository connection.
- No production deployment has been attempted.

## Required before production

### 1. Identify the actual deployment target

Record the provider, project/environment name, PostgreSQL endpoint identity (hostname only; never record credentials), PostgreSQL version, and the exact application release commit. Confirm the target is production, not staging, and that the migration operator has the required controlled privileges.

### 2. Confirm the current database state read-only

Before any write:
- Confirm PostgreSQL is 15+.
- Confirm staged migrations 005-010 completion markers and schema contracts.
- Confirm migration 011 is not already marked complete.
- Confirm the exact effective role memberships, owners, table/column/sequence ACLs, default ACLs, PUBLIC grants, and SECURITY DEFINER function owners.
- Confirm the API and reconciliation worker connect using distinct runtime identities and neither can SET ROLE to a NOLOGIN owner.
- Confirm the existing role grants match the reviewed migration source. Stop on any drift.

### 3. Back up and rehearse

- Take a provider-supported recoverable backup/snapshot and record its restore point.
- Restore that backup into an isolated disposable PostgreSQL 15+ environment.
- Rehearse the complete intended migration sequence against the restored copy with the real production schema and synthetic/sanitized test data.
- Run application tests for login, refresh, logout, invitation redemption/revocation, parish create/update, ordinary entry writes, Mass Type CRUD, worker inventory, and reconciliation authorization.
- Verify historical entry `type` snapshots remain unchanged.
- Record before/after row counts, constraints, role ACL matrix, and completion markers.

### 4. Release approval and execution

Production execution requires:
- A reviewed, non-draft PR with passing CI and database-backed rehearsal evidence.
- A named operator and a maintenance window.
- A tested rollback/restore procedure.
- Explicit approval from the production database owner.
- A production connection supplied through the approved deployment secret manager or deployment system, never pasted into GitHub files or chat.

Run only the exact reviewed SQL artifact. Do not run staged migration 011 through the automatic migration runner. Do not combine an unreviewed role redesign with 011 in the same production window.

### 5. Post-deploy verification

- Verify migration completion marker and expected object ownership.
- Re-run read-only effective-privilege assertions as the actual API and worker login roles.
- Verify health checks and smoke tests for all listed authentication/tenant flows.
- Verify the reconciliation worker can read only the approved inventory data and cannot mutate protected tables.
- Monitor application errors, authentication failures, database locks, and worker health.
- Stop and restore from the verified backup if any invariant fails.

## Hard stop conditions

Do not deploy if any of these is true:
- The production target or PostgreSQL version is unknown.
- No verified backup/restore point exists.
- Migration 010 completion or tenant schema contract is missing.
- Migration 011 is already marked complete or has partial/unexpected objects.
- Effective privileges differ from the reviewed allowlist.
- The role separation redesign has not been implemented and tested.
- Any database-backed security test or application smoke test fails.
- Production owner approval is absent.

## Operator input still required

The repository connection alone does not provide database access. The deployment owner must identify the provider/environment and arrange the approved deployment path. Do not send passwords, connection strings, private keys, or service-role secrets in chat or commit them to the repository.
