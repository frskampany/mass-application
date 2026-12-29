# P3-03 — Database Role Provisioning and Migration 011 Security Review

**Status: implementation review in progress — no database migration executed.**

## Repository baseline

- Review base: `production-readiness/hardening`
- Migration: `backend/database/staged-migrations/011_historical_entry_mass_type_reconciliation.sql`
- Automatic migration runner: `backend/scripts/migrate.js`
- Migration 011 remains in the staged-migrations directory. The normal runner reads only the automatic migration directory.

## Confirmed design properties in the current 011 source

- Migration requires PostgreSQL 15+, the 010 completion marker, the expected tenant schema, and pre-provisioned API/owner/worker roles.
- The owner role is required to be NOLOGIN; the worker is required to be a separate LOGIN role without role memberships.
- The migration obtains the shared/exclusive advisory gate and creates its reconciliation ledger within one transaction.
- Reconciliation tables/functions are assigned to the owner role, with worker-side column-limited membership reads and no direct ledger/entries/Mass Type DML grants.
- Migration 011 has a completion marker and remains excluded from the automatic runner.
- The source contains several layers of trigger checks, SECURITY DEFINER helpers, fixed search paths, and effective ACL assertions.

## Security issue requiring an explicit redesign

The role named `mass_register_reconciliation_owner` is currently made owner of both reconciliation ledger objects and core identity/security functions. It receives broad column privileges on `users`, `parishes`, `invitations`, `refresh_tokens`, `entries`, and `mass_types`, as well as access to `audit_logs` and identity-mutation proof rows.

In particular, current grants allow the reconciliation owner to update `parishes.name/status`, update invitation lifecycle fields, revoke/rotate sessions, and alter ordinary Mass Type names. The migration's identity functions use this same owner role to implement general authentication, parish, invitation, entry-authorization, and session flows.

Simply removing these grants would break those functions. The correct remediation is a role separation redesign, not a blind REVOKE:
1. Retain `mass_register_reconciliation_owner` as a NOLOGIN owner only for reconciliation ledger tables, reconciliation SECURITY DEFINER functions, and narrowly necessary reconciliation proofs.
2. Introduce a separate NOLOGIN identity-function owner (suggested role: `mass_register_identity_owner`) for existing protected identity and ordinary API-write functions/triggers that legitimately need identity/session/parish/entry permissions.
3. Transfer only the identity helper functions and their required identity proof structures/trigger functions to the identity owner. Keep reconciliation-specific authorization, batch, operation, transition and rollback functions under the reconciliation owner.
4. Reassign only the function EXECUTE grants to the appropriate API or worker role. Reconciliation worker gets no identity mutation function execution.
5. Add a database role/ownership matrix and exact effective-privilege assertions for both owner roles, API and worker. Keep both owner roles NOLOGIN, without members or grantees, and ensure neither runtime login can SET ROLE to either owner.
6. Preserve the advisory gate and transaction-bound actor/session checks. Preserve the invariant that normal application writes cannot forge reconciliation proofs or mutate ledger tables directly.
7. Keep migration 011 staged and keep `backend/scripts/migrate.js` unchanged.

## Critical acceptance tests

Run only against a disposable local PostgreSQL 15+ test database with synthetic data and the exact isolated role matrix.

- API login cannot SET ROLE to either NOLOGIN owner.
- Worker login cannot SET ROLE to either owner and cannot access identity mutation functions.
- Reconciliation owner has no UPDATE/INSERT/DELETE/TRUNCATE/REFERENCES/TRIGGER on `users`, `parishes`, `refresh_tokens`, `invitations`, `entries`, `mass_types`, or `audit_logs`.
- Identity owner cannot read or mutate reconciliation ledger/operation/proof tables, and cannot execute reconciliation workflow functions.
- API cannot write identity tables or reconciliation ledger tables directly; it can only execute its enumerated protected functions and scoped ordinary entry/Mass Type operations.
- Worker can read only required identity/session columns and execute only explicitly approved reconciliation functions. It has no direct ledger, entries, Mass Type or audit-log DML.
- No PUBLIC function EXECUTE on any SECURITY DEFINER helper; no unexpected schema CREATE, table ACL, column ACL, sequence ACL, default ACL, ownership, or grant option.
- Forged actor UUIDs, GUC values, role claims, parish IDs and direct SQL DML do not create a valid audit/proof transition.
- Normal login/refresh/logout/parish/invitation flows still work through the identity-owner boundary.
- `entries.type` remains unchanged by reconciliation; only exact approved `mass_type_id` transitions may be applied in later phases.

## Explicitly not done

- No edits to migration 011 or any application source yet.
- No role provisioning, database connection, SQL execution, migration rehearsal, production/Neon access, data change or deployment.
- No claim that the current role grants are safe for production.
