# P3-08 — Neon-supported SET ROLE ownership path

## Status

**Provider-documented path identified; disposable-branch validation pending.**

This stage follows P3-07. It does not modify migration 011 and does not authorize production changes.

## Evidence from the disposable branch

The user's earlier probe established:

- SQL-created restricted roles can be created by `neondb_owner`.
- A direct `ALTER TABLE ... OWNER TO newly_created_role` failed with SQLSTATE 42501 and `must be able to SET ROLE`.
- The probe transaction was rolled back and a catalog query confirmed the temporary role was absent.

This is consistent with Neon’s documented PostgreSQL 16+ behavior: when a non-superuser CREATEROLE role creates another role using SQL, it receives an ADMIN-only membership (no INHERIT and no SET). ADMIN permits managing membership but does not itself permit SET ROLE.

## Provider-documented remediation to validate

Neon documents granting the created owner role back to the current role with SET enabled, then granting CREATE on the target schema to the new owner, before transferring object ownership. The documented pattern is:

```sql
GRANT app_owner TO CURRENT_USER WITH INHERIT FALSE, SET TRUE;
GRANT CREATE ON SCHEMA public TO app_owner;
ALTER TABLE public.example OWNER TO app_owner;
```

This is a reference pattern, not an instruction to run against production. Exact role membership cleanup and privilege boundaries must be tested in a transaction on `mass-app-test`.

## Disposable-branch test plan

Use a unique temporary owner role and table. Run in one explicit transaction:

1. Create a restricted NOLOGIN owner role.
2. Grant that role to CURRENT_USER with `INHERIT FALSE, SET TRUE`.
3. Grant CREATE on public to the temporary owner role.
4. Create a disposable table as the current user.
5. Transfer the disposable table to the temporary owner role.
6. Inspect `pg_class.relowner` and `pg_auth_members` including `admin_option`, `inherit_option`, and `set_option`.
7. Roll back the entire transaction.
8. In a new statement, confirm the temporary role and table are absent.

Do not use existing application tables, functions, sequences, triggers, or production roles in this probe.

## Security conditions before any migration redesign

A successful table transfer is necessary but not sufficient. Before using this approach in migration 011:

- Determine how role membership is granted and revoked around every ownership transfer.
- Ensure the reconciliation owner and identity owner are provisioned by a trusted path that does not create unintended cross-membership.
- Grant only schema CREATE required for the transfer; avoid leaving broad schema privileges.
- Verify function ownership transfers separately, including required schema privileges and exact signatures.
- Verify API and worker roles cannot SET ROLE to either owner.
- Verify no unintended INHERIT, SET, or ADMIN memberships remain.
- Inventory all object owners, ACLs, default ACLs, triggers, SECURITY DEFINER routines, and dependencies.
- Keep the migration fail-closed if any provider capability or security assertion is not proven.

## Safety

- No database DDL or grants were executed as part of this documentation change.
- The prior disposable ownership probe was rolled back.
- Migration 011 remains unchanged and unapplied.
- Production remains untouched.
