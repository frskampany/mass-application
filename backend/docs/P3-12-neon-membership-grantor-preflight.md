# P3-12 — Neon role membership grantor preflight

## Status

**BLOCKED: membership cleanup is not yet proven on the tested Neon role path.**

## Observed disposable-branch evidence

On Neon branch `mass-app-test`, a transactional role probe created `mass_register_p311_probe`, attempted to grant it to `CURRENT_USER` with `INHERIT FALSE, SET TRUE`, checked SET capability, attempted REVOKE, and then rolled back.

The screenshots show:

- Before the explicit grant, a membership row already existed:
  - granted role: `mass_register_p311_probe`
  - member role: `neondb_owner`
  - grantor: `cloud_admin`
  - `admin_option = true`
  - `inherit_option = false`
- The SET capability check returned `true`.
- After the explicit REVOKE, a membership row was still visible with grantor `cloud_admin`.

## Interpretation

The probe does **not** establish that the explicit grant/revoke lifecycle is safe or complete. The membership row appears to have been established by Neon/provider role management, not by the tested explicit grant. The remaining row must not be treated as an ordinary temporary membership owned by the migration executor.

Do not blindly revoke or alter provider-managed `cloud_admin` membership. Do not infer that `REVOKE ... FROM CURRENT_USER` removed the membership, and do not remove the migration 011 superuser guard on this evidence.

The transaction was rolled back, so the probe role and its transactional changes should not persist. A separate post-rollback catalog check is still required if the branch is reused.

## Required next investigation

1. On a fresh disposable Neon branch, inspect the exact membership rows and grantors for a pre-existing, separately provisioned NOLOGIN owner role before any grant.
2. Record whether Neon automatically creates owner-to-role membership and the exact grantor/SET/INHERIT options.
3. Use a provider-supported, explicitly controllable membership arrangement to test grant and revoke; identify the actual grantor and the privileges needed to revoke that grant.
4. Verify the membership row disappears after revoke, or document the provider-managed edge and prove it is harmless and cannot be used by API/worker roles.
5. Verify final role membership state with `pg_auth_members`, `pg_has_role(..., 'MEMBER')`, and `pg_has_role(..., 'SET')` for the migration executor, API login, worker login, and protected owner roles.
6. Do not execute migration 011 until the role lifecycle and final privilege state are demonstrated end-to-end.

## Safety

- Disposable Neon branch only.
- Probe transaction rolled back.
- No production database operation occurred.
- Migration 011 remains unchanged, fail-closed, and unapplied.
