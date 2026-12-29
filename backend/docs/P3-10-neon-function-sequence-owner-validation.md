# P3-10 — Neon function and sequence ownership validation

## Status

**Disposable sequence and function ownership transfers succeeded; rollback cleanup confirmed.**

## Evidence

On the disposable Neon branch `mass-app-test`, a transactional probe:

1. Created restricted NOLOGIN role `mass_register_p310_owner_probe`.
2. Granted the role to `CURRENT_USER` with `INHERIT FALSE, SET TRUE`.
3. Granted CREATE on schema `public` to the temporary owner role.
4. Created disposable sequence `public.mass_register_p310_probe_seq`.
5. Created disposable function `public.mass_register_p310_probe_fn()`.
6. Transferred sequence ownership to `mass_register_p310_owner_probe`.
7. Transferred function ownership to `mass_register_p310_owner_probe`.

The user's SQL Editor screenshots show both catalog queries returning the expected owner:
- Sequence owner: `mass_register_p310_owner_probe`.
- Function owner: `mass_register_p310_owner_probe`.

The transaction's `ROLLBACK` statement was executed. A follow-up catalog query returned:
- `probe_role_remains = false`
- `probe_sequence_remains = false`
- `probe_function_remains = false`

## Interpretation

On this disposable Neon branch, the documented role-membership path supported ownership transfer for a table (P3-08), sequence, and function (P3-10). This validates these basic PostgreSQL object-type capabilities under the tested role and schema setup.

It does not prove migration 011 is ready. The migration must still be reviewed and rehearsed for all exact objects, function signatures, dependencies, trigger relationships, ACLs, default privileges, SECURITY DEFINER behavior, and API/worker role boundaries.

## Remaining gates

- Inventory and classify every object created or altered by migration 011.
- Verify all ownership transfers use the intended temporary SET membership and minimum required schema privileges.
- Verify owner roles remain NOLOGIN and cannot be assumed by API or worker roles.
- Remove temporary membership and schema CREATE grants when no longer needed, then assert no unintended membership or privilege remains.
- Validate SECURITY DEFINER functions, safe search_path settings, triggers, sequences, identity proof structures, and dependencies.
- Verify exact function ownership changes do not break auth/session, invitation, parish, entry, Mass Type, or reconciliation flows.
- Run a full staged migration rehearsal on a disposable Neon branch with synthetic data and negative security tests.
- Keep the migration fail-closed until every gate passes. Do not bypass the original superuser guard based solely on these small capability probes.

## Safety

- All probes were run on disposable branch `mass-app-test`.
- Probe transactions were rolled back.
- Follow-up catalog checks confirmed all three temporary probe objects were absent.
- No production database operation was performed.
- Migration 011 remains unchanged and unapplied.
