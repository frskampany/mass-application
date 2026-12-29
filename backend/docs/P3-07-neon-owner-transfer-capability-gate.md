# P3-07 — Neon owner-transfer capability gate

## Status

**Capability gate failed for the tested ownership-transfer path. No migration patch is authorized by this result.**

Testing was performed by the user in the disposable Neon branch `mass-app-test`. The production branch was not used.

## Evidence

### Restricted role creation

A transaction created `mass_register_p307_probe` with:

- `NOLOGIN`
- `NOSUPERUSER`
- `NOCREATEDB`
- `NOCREATEROLE`
- `NOREPLICATION`
- `NOBYPASSRLS`

The role catalog query showed the role was non-superuser and non-login. The transaction was rolled back successfully. A subsequent catalog query returned no matching role, confirming cleanup.

### Ownership transfer probe

A second transaction attempted to:

1. Create `mass_register_p307_owner_probe` as a restricted NOLOGIN role.
2. Create `public.mass_register_p307_probe_table`.
3. Run `ALTER TABLE ... OWNER TO mass_register_p307_owner_probe`.

The ownership transfer failed with:

```
ERROR: must be able to SET ROLE "mass_register_p307_owner_probe"
SQLSTATE: 42501
```

The transaction entered the failed state and the user then explicitly rolled it back. A subsequent query for `mass_register_p307_owner_probe` returned no result, consistent with rollback cleanup.

Earlier role-creation probe output showed `pg_has_role(current_user, 'mass_register_p307_probe', 'MEMBER') = true`. That membership predicate did not establish that `SET ROLE` was permitted for the separate owner-transfer probe. Do not treat a `MEMBER` result alone as proof of SET ROLE capability.

## Gate decision

- Creating a restricted NOLOGIN role as `neondb_owner`: **observed successful**.
- Transferring a newly created table to that role with `ALTER TABLE ... OWNER TO`: **observed blocked** by SQLSTATE 42501.
- Neon-supported role grant / `SET ROLE` route: **not yet established**.
- Migration 011: **must remain unchanged and unapplied** until a provider-supported, least-privilege ownership and grant strategy is demonstrated.

Do not work around the failure by weakening the migration's superuser guard, transferring objects to broad Neon-managed roles, granting broad privileges, or running unverified role-membership changes in production.

## Next safe investigation

On the disposable branch only, inspect the exact role membership options for the probe roles if they exist, and consult current Neon-supported role/ownership guidance. Any further membership experiment must be isolated in a transaction, use only disposable test roles, and be rolled back. A successful catalog membership check is not sufficient: the exact `SET ROLE` and ownership operation must succeed in a controlled disposable test before the migration design can rely on it.

If Neon does not support the required ownership transfer, evaluate a design that avoids separate object-owner roles only if its security properties can be independently proven. Otherwise declare migration 011 unsupported on this provider and retain the fail-closed guard.

## Safety record

- Only read-only catalog queries and temporary transactional probes were run on `mass-app-test`.
- Probe transactions were rolled back.
- No production database operation was performed.
- No migration 011 execution occurred.
- No permanent application role, table, grant, or ownership change was made by this capability test.
