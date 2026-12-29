# P3-11 — Migration 011 Neon role architecture audit

## Status

**Architecture audit only. Migration 011 remains unchanged, fail-closed, and unapplied.**

P3-08 and P3-10 established that a non-superuser Neon executor can transfer ownership of a disposable table, sequence, and function when:
- a restricted NOLOGIN owner role is created;
- that role is granted to the current executor with `INHERIT FALSE, SET TRUE`;
- the target owner receives CREATE on the target schema;
- the object is transferred while the transaction is active.

The P3-08/P3-10 probes were rolled back, and subsequent catalog checks confirmed their temporary roles and objects were absent.

This proves basic PostgreSQL object ownership operations on the tested Neon branch. It does not prove the full migration is compatible or secure.

## Findings in the current migration 011 source

### 1. The superuser guard still blocks Neon

The current migration explicitly reads `pg_roles.rolsuper` for CURRENT_USER and raises:

```
Migration 011 requires a database superuser to establish the protected owner and worker grants
```

The disposable Neon branch reports `neondb_owner.rolsuper = false`. Do not remove this guard until the complete provider-supported sequence is implemented and rehearsed.

### 2. Owner-role membership lifecycle must be redesigned

The migration currently requires the pre-provisioned reconciliation owner to have no memberships or grantees before it starts. That is a useful fail-closed baseline.

The Neon ownership-transfer probe requires a temporary membership edge from the migration executor to the owner role with `SET TRUE`. Therefore a Neon-compatible migration must:

1. Verify the owner role has no pre-existing memberships or grantees.
2. Create only the narrowly scoped temporary membership required for the ownership transfer phase.
3. Transfer the explicitly inventoried objects.
4. Revoke the temporary membership before commit.
5. Assert the owner role has no memberships or grantees at commit.
6. Assert API and worker roles cannot SET ROLE to the owner.

The exact grantor and revoke behavior must be tested on the target Neon role setup. A pre-existing owner membership must never be silently accepted.

### 3. Schema CREATE privilege lifecycle is missing from the proven path

The disposable tests granted CREATE on `public` to the temporary owner role before transfer. The migration must grant only the needed schema privilege for the controlled ownership-transfer phase and revoke it afterward where supported. Final assertions must verify owner roles do not retain schema CREATE unless an explicit, reviewed requirement exists.

### 4. Identity and reconciliation trust boundaries are mixed

The current migration transfers identity mutation proof structures and a broad set of protected auth/session, parish, invitation, and identity functions to `mass_register_reconciliation_owner`, alongside reconciliation-specific ledger objects and functions.

This combines two distinct trust domains. A separate `mass_register_identity_owner` NOLOGIN role should be evaluated for identity proof structures and protected identity/auth/session/parish/invitation functions. The reconciliation owner should own only reconciliation-specific ledgers and protected reconciliation functions.

This is not a mechanical REVOKE/GRANT change: function bodies, trigger dependencies, table/column privileges, default ACLs, and cross-function calls must be inventoried first. Existing production application table owners and unrelated trigger functions must remain unchanged.

### 5. Existing role provisioning contract is external

The migration expects the API role, reconciliation owner, and reconciliation worker to be provisioned separately. It must not assume that Neon-managed `neon_superuser` membership is PostgreSQL superuser status or a substitute for least-privilege role setup.

The worker must remain LOGIN, restricted, NOINHERIT, and without memberships/grantees. The API permission role must remain NOLOGIN and NOINHERIT. Owner roles must remain NOLOGIN, restricted, and without memberships/grantees at the final committed state.

## Proposed migration execution phases — design only

1. **Preflight:** verify PostgreSQL version, migration 010 marker, schema/relations, role attributes, no unexpected role memberships, and required Neon capability assumptions.
2. **Acquire locks:** retain the existing advisory and table-lock/write-pause protections.
3. **Create new protected objects:** create ledger tables, sequences, and functions using the migration executor.
4. **Temporary owner assumption:** grant executor-to-owner memberships with `INHERIT FALSE, SET TRUE`; grant minimum schema CREATE to each owner role.
5. **Transfer ownership:** transfer only exact object allowlists to the corresponding identity or reconciliation owner.
6. **Apply ACLs:** revoke PUBLIC defaults and grant exact EXECUTE/table/sequence permissions to API and worker roles; preserve the API/worker separation.
7. **Remove temporary capabilities:** revoke schema CREATE and executor-to-owner membership edges; verify owner roles have no memberships/grantees and cannot be assumed by API/worker.
8. **Assert final security state:** verify every SECURITY DEFINER function has a fixed safe search_path, correct owner, exact EXECUTE ACL, and no unintended direct/effective access; verify trigger and sequence dependencies.
9. **Commit marker:** write migration 011 completion marker only after all assertions pass.

This phase outline is not executable SQL and is not authorization to apply migration 011.

## Required follow-up tests before a migration patch

- Disposable Neon branch: test temporary grant/revoke lifecycle and final no-membership assertion.
- Test ownership transfers for all object types and exact signatures created by migration 011.
- Test identity-owner and reconciliation-owner split with cross-domain function calls and triggers.
- Verify default privileges and schema ACL behavior under the actual Neon executor and owner roles.
- Verify API login role can execute only the API allowlist and cannot access reconciliation tables directly.
- Verify worker login role can execute only the worker allowlist and cannot access protected identity/auth/session functions or ledger tables directly.
- Run positive integration tests for login, invitation redemption, parish creation/update, session create/rotate/revoke, entry writes, Mass Type writes, reconciliation inventory, and worker operations.
- Run negative privilege tests for direct table access, unapproved function execution, owner-role SET ROLE, and unexpected grants.
- Rehearse the full migration and rollback on a fresh disposable Neon branch with representative synthetic data.
- Review rollback semantics, backup/restore, operational write-pause, and post-migration verification.

## Decision

Do not patch away the superuser guard based only on the successful small ownership probes. Implement the role lifecycle and identity/reconciliation split as a reviewed migration redesign, then prove the complete sequence on a fresh disposable Neon branch. If any required privilege or security assertion cannot be demonstrated, keep migration 011 blocked on Neon.

## Safety

- Documentation only.
- No database SQL was executed for this audit.
- Migration 011 is unchanged and unapplied.
- No production database operation occurred.
