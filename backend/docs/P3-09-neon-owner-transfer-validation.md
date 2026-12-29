# P3-09 — Neon owner-transfer validation evidence

## Status

**Disposable ownership-transfer probe succeeded; cleanup verification is still required.**

## User-supplied Neon SQL Editor evidence

On the disposable `mass-app-test` branch, the transactional probe showed:

- A restricted NOLOGIN role `mass_register_p308_owner_probe` was created.
- The role was granted to `CURRENT_USER` with `INHERIT FALSE, SET TRUE`.
- CREATE on schema `public` was granted to the temporary owner role.
- A disposable table `public.mass_register_p308_probe_table` was created.
- `ALTER TABLE ... OWNER TO mass_register_p308_owner_probe` succeeded.
- The ownership query returned `actual_owner = mass_register_p308_owner_probe`.
- The query sequence includes a `ROLLBACK` statement.

The membership inspection showed two membership records for the probe role, with different grantors. The screenshot crop does not expose every membership option column, so do not infer the full effective membership state from the visible fields alone.

## Interpretation

The P3-07 error was not evidence that Neon categorically disallows ownership transfer. The P3-08 supported path—granting the new role back to the current role with SET enabled and granting schema CREATE to the target owner—allowed the disposable table ownership transfer to succeed.

This is a necessary capability result, not proof that migration 011 is ready. Migration 011 still requires a full object/dependency/ACL review and rehearsal.

## Cleanup gate

The transaction screenshot includes ROLLBACK. Before considering cleanup complete, run a new query on `mass-app-test`:

```sql
SELECT
  EXISTS (
    SELECT 1 FROM pg_roles
    WHERE rolname = 'mass_register_p308_owner_probe'
  ) AS probe_role_remains,
  to_regclass('public.mass_register_p308_probe_table') IS NOT NULL
    AS probe_table_remains;
```

Expected result after a successful rollback: both values are `false`.

If either value is true, stop and report the result; do not drop or alter unrelated objects.

## Next migration-design requirements

Before applying this ownership pattern in migration 011:

1. Define exactly which owner roles are needed and provision them with restrictive attributes.
2. Grant each owner role back to the migration executor with `INHERIT FALSE, SET TRUE` only for the controlled ownership-transfer phase.
3. Grant only the exact schema CREATE privilege required for object creation/ownership transfer.
4. Transfer only explicitly inventoried objects; do not transfer Neon extension objects or unrelated existing application objects.
5. Revoke temporary schema CREATE and role memberships after the transfer phase where supported and verify effective privileges.
6. Verify owner roles cannot log in, API/worker roles cannot SET ROLE to owners, and no unintended INHERIT/ADMIN memberships remain.
7. Test function ownership, sequences, triggers, SECURITY DEFINER search_path, ACLs, default privileges, and dependent object behavior—not just one table.
8. Preserve fail-closed checks and do not remove migration 011's superuser guard until the complete provider-supported migration path has been demonstrated and independently reviewed.

## Safety

- The test was performed on the disposable `mass-app-test` branch.
- The test transaction's ROLLBACK statement was executed.
- Cleanup is pending the explicit catalog check above.
- No production database operation was performed.
- Migration 011 remains unchanged and unapplied.
