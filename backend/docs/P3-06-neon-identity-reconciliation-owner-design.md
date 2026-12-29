# P3-06 — Neon-compatible identity/reconciliation ownership design

## Status

**Design gate only — no SQL changes, role changes, grants, ownership transfers, or migration execution.**

This document follows the read-only Neon preflight recorded in P3-05 and the source review of staged migration 011. The target is a safe role split that can be rehearsed on the disposable `mass-app-test` Neon branch. It is not approval to apply migration 011.

## Evidence from the disposable Neon branch

The supplied SQL Editor screenshots show:

- PostgreSQL 18.7 (`server_version_num = 180007`).
- Session/effective role `neondb_owner`.
- `neondb_owner` is a member of `neon_superuser`; the membership row has `admin_option = false`, `inherit_option = true`, and `set_option = true`.
- The `neon_superuser`, `neon_service`, and `neondb_owner` roles all report `rolsuper = false`.
- Migration completion markers 005–010 are present; the shown required base relations exist.
- The observed preflight does not establish that Neon permits the ownership and ACL operations required by migration 011.

These are screenshot observations, not a live connector check. Repeat the read-only checks immediately before any rehearsal.

## Confirmed hard blocker

Migration 011 reads `pg_roles.rolsuper` for `CURRENT_USER` and raises:

```
Migration 011 requires a database superuser to establish the protected owner and worker grants
```

The observed `neondb_owner` has `rolsuper = false`. Membership in Neon-managed `neon_superuser` does not make the role a PostgreSQL superuser. Do not weaken or bypass this guard based only on role membership, and do not attempt to modify Neon-managed roles.

## Current ownership/trust-boundary problem

The current migration provisions three logical roles:

- `mass_register_reconciliation_owner`: NOLOGIN, restricted owner.
- `mass_register_reconciliation_worker`: restricted LOGIN worker, no memberships.
- `mass_register_api`: NOLOGIN permission role for API entry points.

However, the source assigns both reconciliation-ledger objects and general identity/auth/session/API security functions to `mass_register_reconciliation_owner`. This makes the reconciliation owner a broader identity-trust principal than its name and purpose imply.

### Identity proof subsystem

The migration creates:

- `public.identity_mutation_proofs` and its pending-proof unique index.
- `public.issue_identity_mutation_proof(oid,text,uuid)`.
- `public.consume_identity_mutation_proof()` as a trigger function.
- `public.assert_identity_mutation_proof_consumed()` as a deferred constraint-trigger function.
- Triggers on `users`, `parishes`, `refresh_tokens`, and `invitations`.

These objects form a single transaction/backend-bound proof protocol. Their ownership, table/sequence privileges, trigger execution, and deferred cleanup must move together if separated. A partial transfer would break or weaken the authorization boundary.

### General identity/auth/session function family

The source creates or uses these identity-facing helpers and protected functions (signatures shown in the migration):

- `lock_identity_actor(uuid,uuid,uuid,boolean,boolean)`
- `protected_redeem_registration_invitation(character,character varying,character varying,text)`
- `protected_create_auth_session(uuid,character,timestamp with time zone,character varying)`
- `protected_create_parish(uuid,uuid,character varying)`
- `protected_update_parish(uuid,uuid,uuid,character varying,character varying)`
- `protected_create_member_invitation(uuid,uuid,uuid,character)`
- `protected_create_first_admin_invitation(uuid,uuid,uuid,character)`
- `protected_revoke_invitation(uuid,uuid,uuid)`
- `protected_rotate_auth_session(character,character,timestamp with time zone,character varying)`
- `protected_revoke_auth_session(uuid,uuid,character)`
- `protected_revoke_all_user_sessions(uuid,uuid,uuid)`

These use the identity proof helpers and/or read and mutate identity, parish, invitation, and session state. They cannot be reassigned by name alone: each function body, called helper, trigger, and table/column privilege must be traced.

### Entry and Mass Type API authorization family

The migration also creates:

- `protected_lock_entry_actor(uuid,uuid,uuid)`
- `protected_authorize_entry_write(uuid,uuid,uuid,uuid,text,boolean)`
- `protected_authorize_mass_type_write(uuid,uuid,uuid,uuid,text)`

These are API-facing authorization functions, not reconciliation-ledger operations. They validate actor/session/parish authority and coordinate ordinary entry/Mass Type writes. Their final owner and grants must be decided separately from reconciliation-worker functions.

### Reconciliation-only family

The reconciliation owner should remain limited to the ledger, reconciliation proof/permit structures, and reconciliation-specific SECURITY DEFINER functions/triggers. The migration's exact object list and dependencies must be mechanically inventoried before any ownership transfer is written. The worker should retain only its explicitly allowlisted reconciliation entry points and narrowly required read access.

## Proposed target separation (design proposal, not executable SQL)

1. Keep `mass_register_reconciliation_owner` as a NOLOGIN owner for reconciliation-only tables, sequences, functions, triggers, and permits.
2. Introduce `mass_register_identity_owner` as a NOLOGIN, non-superuser owner for the identity proof subsystem and identity/auth/session functions that require its protected table access.
3. Decide whether the two entry/Mass Type authorization functions belong under the identity owner or a third narrowly scoped API-write owner only after dependency and privilege analysis. Do not automatically place them under either owner.
4. Keep `mass_register_api` as a permission role only; it must not own protected objects or inherit unrelated roles.
5. Keep the reconciliation worker isolated with no role memberships and only the exact worker function allowlist.
6. Do not grant the API role direct DML on protected identity or reconciliation tables. Do not grant worker direct ledger/entry/Mass Type DML.
7. Keep fixed `search_path = pg_catalog, public` on every SECURITY DEFINER function and preserve explicit function EXECUTE allowlists.
8. Preserve the fail-closed preflight until the exact Neon-supported mechanism for creating/owning objects and applying grants has been demonstrated on the disposable branch.

## Required dependency/ACL inventory before implementation

For every object in migration 011, record:

- Object type, schema/name/signature, current creator/owner, and intended owner.
- SECURITY DEFINER status and function-level `search_path`.
- Direct reads/writes and column-level requirements in the function body.
- Called functions and transitive dependencies.
- Trigger attachment, trigger timing, constraint/deferred behavior, and trigger-function owner.
- Table, sequence, schema, and column ACLs, including PUBLIC and inherited effective privileges.
- Default privileges and grants to API, worker, owner, and application login roles.
- Whether ownership transfer requires a role membership or provider-level privilege unsupported by Neon.

The inventory must include all functions and triggers, not only the names listed above, plus every identity/reconciliation table, sequence, index, and default privilege changed by migration 011.

## Neon rehearsal acceptance criteria

Do not attempt the revised migration until all of the following are true on `mass-app-test` or a fresh disposable child branch:

1. Neon-supported role/ownership semantics are documented and verified without modifying Neon-managed roles.
2. The migration's preflight rejects unsupported privilege configurations before taking application locks or changing objects.
3. The exact revised migration applies atomically and records marker 011 only on full success.
4. Ownership, effective ACLs, PUBLIC access, API allowlists, and worker isolation assertions all pass.
5. Negative tests prove API/worker roles cannot directly mutate protected tables or execute unapproved functions.
6. Integration tests cover registration/invitation redemption, login/session create/rotate/revoke, parish create/update, ordinary entry writes, Mass Type writes, and reconciliation worker access.
7. Rollback/recovery is rehearsed on the disposable branch and a fresh snapshot is confirmed.
8. Backend automated tests and database integration tests pass.

If Neon cannot safely support the required owner/grant model without PostgreSQL superuser access, migration 011 remains unsupported on this provider until the design is changed and independently reviewed. Do not substitute a weaker role guard.

## Current gate

- P3-05 preflight evidence: recorded.
- P3-06 ownership split: design proposal only.
- Migration 011 source: unchanged.
- Neon database roles/privileges: unchanged by this work.
- Migration 011: not applied.
- Production: not modified and not approved for deployment.
