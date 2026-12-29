# P3-09 — Neon owner-transfer validation evidence

## Status

**Disposable ownership-transfer probe succeeded; rollback cleanup confirmed.**

## User-supplied Neon SQL Editor evidence

On the disposable `mass-app-test` branch, the transactional probe showed:

- A restricted NOLOGIN role `mass_register_p308_owner_probe` was created.
- The role was granted to `CURRENT_USER` with `INHERIT FALSE, SET TRUE`.
- CREATE on schema `public` was granted to the temporary owner role.
- A disposable table `public.mass_register_p308_probe_table` was created.
- `ALTER TABLE ... OWNER TO mass_register_p308_owner_probe` succeeded.
- The ownership query returned `actual_owner = mass_register_p308_owner_probe`.
- The transaction's `ROLLBACK` statement was executed.
- A follow-up catalog query returned `probe_role_remains = false` and `probe_table_remains = false`.

The membership inspection showed two membership records for the probe role, with different grantors. The screenshot crop did not expose every membership option column, so no broader conclusion about all effective membership options is drawn from that crop.

## Interpretation

The P3-07 error was not evidence that Neon categorically disallows ownership transfer. The P3-08 supported path—granting the new role back to the current role with SET enabled and granting schema CREATE to the target owner—allowed the disposable table ownership transfer to succeed.

This is a necessary capability result, not proof that migration 011 is ready. Migration 011 still requires a full object/dependency/ACL review and rehearsal.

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
- The test transaction was rolled back.
- Follow-up catalog checks confirmed both temporary probe objects were absent.
- No production database operation was performed.
- Migration 011 remains unchanged and unapplied.
