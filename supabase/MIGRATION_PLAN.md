# Firebase to Supabase migration plan

This plan tracks the app-side migration and the still-pending production data cutover. No Firebase data was read from a live project, exported, altered, or deleted; no Supabase SQL was executed during the app changes. The user reports that the seven Supabase tables already exist.

## 1. Prepare and test the Supabase project

1. Confirm the target project and region, and verify the existing tables, RPC, grants, and RLS in the Supabase Dashboard. Do not rerun `schema.sql` against the existing database without reviewing its state.
2. Configure Supabase Auth email/password and email-confirmation behavior.
3. In a disposable project, test sign-up profile creation, `create_parish`, role permissions, and RLS using two test users in one parish plus an outsider. Add pgTAP tests before production.
4. Keep the Supabase publishable key client-side only; reserve service-role/secret keys and database credentials for controlled server-side migration tooling.

## 2. App-side migration prepared

The Flutter app now uses Supabase Auth and PostgREST in its auth and register repositories. The implementation:

1. Initializes Supabase from the centralized configuration, populated by `supabase.env.json` using `--dart-define-from-file`.
2. Uses Supabase Auth for email/password sign-in, signup, password reset, password update, sign-out, and auth state. Registration stores parish details as untrusted metadata only; it does not store passwords in PostgreSQL.
3. Calls `create_parish` at signup or first login to create the first parish owner and initial year.
4. Scopes register year, entry, mass-type, and due-date queries by the user's current parish and relies on the existing RLS policies.
5. Keeps report calculations and PDF/export UI on the same domain models, maps ISO `mass_date`, and refreshes FutureProviders after writes.
6. Keeps local theme and remember-me values in SharedPreferences.
7. Registers a mobile callback scheme for password reset. The matching redirect URL must be allow-listed in Supabase Auth settings.

The current data model uses the first membership returned for an account; a parish-switcher UI is not part of this app migration. Push-device token registration and server push delivery remain future work. Local notification dependencies and timezone initialization remain in the app.

## 3. Inventory and export the Firebase source

Before any write to Supabase, create a read-only export and a protected backup of:

- Firebase Auth user identity/email and the Firestore `users/{uid}` profile documents.
- Each user's `entries` subcollection, retaining each Firestore document ID and all fields `year, month, date, type, remark, amount, celebrated, createdAt`.
- Each user's `massTypes` subcollection (`name` and document ID).
- Each user's `settings/app.years` list.

Do not export passwords or credential hashes. Firebase Auth accounts cannot be copied by moving profile rows; plan an account re-registration/invitation/password-reset flow, or separately verify an officially supported Auth migration route. Keep any Firebase-UID → Supabase-UID mapping in a controlled migration file, not in the Flutter bundle.

## 4. Resolve parish ownership and migrate without overwriting

1. The current model stores parish/diocese on each individual profile, with no parish ID or shared membership concept. Do **not** merge records just because parish names match. Initially map each legacy user to a separate parish unless the parish identity is verified and the owners authorize sharing.
2. Create/recreate Auth users through Supabase Auth's supported admin/invitation flow, then map old UIDs to new Auth UUIDs.
3. Create the profile, parish, owner membership, and year rows. The signup trigger creates profiles; `create_parish` creates the initial parish/year. Do not create Auth rows by direct SQL.
4. Import legacy custom mass types, then entries. Store each old entry's Firestore document ID in `legacy_firestore_id` so retries can identify prior imports. Copy the original date/year/month/type/remark/amount/celebrated values; do not silently normalize invalid source rows. Quarantine invalid rows for review.
5. Import extra `settings/app.years` values into `parish_register_years`. The current year is created by the parish RPC.

Use a controlled server-side script or private migration environment with the necessary credentials. Never put service-role credentials in Flutter, the repository, or a client environment file. Keep the source Firebase export and Firebase project unchanged throughout this phase.

## 5. Reconcile and cut over

- Compare user/profile, parish, membership, year, mass-type, and entry counts.
- For every user/parish/year, compare received, celebrated, pending, and amount totals. Sample dates and remarks against the export.
- Run RLS allow/deny tests: one member, a second parish member, a viewer, an outsider, and an unauthenticated request.
- Run the Supabase-backed app in a test build and exercise sign-up, login/reset, entry create/edit/delete, year selection, month view, due panel, profile editing, PDF reports, and sign-out.
- Keep Firebase read-only or available as rollback until the Supabase build is released and reconciled. Switch production writes only with an explicit cutover. Do not delete Firebase data as part of the schema-preparation task.

