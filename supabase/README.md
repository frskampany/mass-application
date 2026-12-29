# Mass Register Supabase setup

This folder documents the Supabase PostgreSQL schema and the Flutter client migration. The app now uses Supabase Auth and the Data API for register data. No SQL was run against your hosted Supabase project during this app-side change, and no Firebase records were copied or deleted.

## Files

- [schema.sql](schema.sql): tables, constraints, indexes, auth profile trigger, `create_parish` onboarding RPC, grants, and RLS.
- [migrations/20261105_add_celebrated_on.sql](migrations/20261105_add_celebrated_on.sql): safely adds the optional per-entry celebration date and its column grants.
- [DATABASE.md](DATABASE.md): table relationships and access-policy reference.
- [MIGRATION_PLAN.md](MIGRATION_PLAN.md): non-destructive Firebase-to-Supabase cutover plan.
- No `seed.sql` is included because the app has no canonical default mass-type list.

## Client configuration

The Flutter client reads the project URL and publishable key at build time from the local root-level `supabase.env.json` file. In PowerShell, from the project root:

```powershell
flutter run --dart-define-from-file=supabase.env.json
```

In VS Code, select **Mass Register (Supabase)** in Run and Debug and press **F5**; `.vscode/launch.json` loads the same file without prompting. `supabase.env.json` is Git-ignored. For another checkout, copy `supabase.env.example.json` and add its project's URL and publishable key. The centralized `lib/core/config/supabase_config.dart` validates both values before initialization.

Get these values from the Supabase project's Connect/API settings. Authenticated requests include the user's session JWT, and PostgreSQL RLS remains the authorization boundary. **Never** put a `service_role` or secret key, database password, or privileged connection string in Flutter, source control, or client configuration.

Enable the Email provider in Supabase Auth. To create accounts without an email OTP or confirmation link, turn **Confirm email** off under **Authentication → Sign In / Providers → User Signups**. With confirmation disabled, signup returns an authenticated session and the app creates the parish, owner membership, and initial register year through `create_parish`, then returns the user to Login. If confirmation is enabled, Supabase requires its configured email confirmation flow. In **Authentication → URL Configuration → Redirect URLs**, allow `massregister://auth-callback/reset-password` for password recovery. Supabase's built-in email sender is limited for development; for general signup/reset email delivery, configure a supported custom SMTP provider under **Authentication → SMTP Settings**.

The Firebase Auth and Firestore client paths have been removed. The Firebase project config and backend data are left intact; there is no automatic copy or deletion. Plan and reconcile any Firebase data import separately before production cutover.

## Database schema

The seven tables are already reported as created in the user's Supabase project. Do not rerun the initial schema SQL against that project without first reviewing current database state. The SQL file remains a reference artifact and was not executed as part of this task.

Before using celebration-date saves with the hosted project, run `migrations/20261105_add_celebrated_on.sql` once in the Supabase SQL Editor. It only adds a nullable `celebrated_on` column and grants authenticated insert/update access to that column. Existing celebrated records remain without a celebration date because the app did not previously store that information; the migration does not infer or overwrite historical dates.

## Runtime behavior and validation

Register queries use Supabase PostgREST and refresh after successful writes; they do not require Realtime to be enabled. RLS and SQL grants apply to all client requests. Entry create, update, delete and custom mass-type addition refresh their dependent Riverpod queries. The app's existing mass-type UI lists parish types and adds new ones; it does not expose mass-type edit/delete controls.

Local reminders are device-local notifications, not Supabase push notifications. Turn on **Settings → Reminders** to grant OS notification permission and schedule an 8:00 AM reminder for each date with pending Mass entries in the next 60 days. Dates are interpreted in the parish's `Asia/Kolkata` timezone. Android declares notification and reboot permissions/receivers; Android 13+ prompts for notifications. iOS prompts when reminders are enabled. Turning reminders off or signing out cancels this app's scheduled reminders. The app does not currently register push-device tokens, and scheduling should be verified on physical Android and iOS devices.

Firestore's offline write queue is not provided by PostgREST: users need a network connection for server reads and writes, and the offline banner is informational.

The app has not been tested against your hosted Supabase project and no production data migration or deployment was performed. Before release, test signup with and without email confirmation, first-login parish onboarding, login, password reset, logout/remember-me, parish-member RLS, register CRUD, due-date queries, and PDF exports in a test project. Keep Firebase data intact until the import and reconciliation plan is separately approved.

## References

- [Supabase Flutter initialization](https://supabase.com/docs/reference/dart/initializing)
- [Supabase Flutter Auth](https://supabase.com/docs/guides/auth/quickstarts/flutter)
- [Supabase Row Level Security](https://supabase.com/docs/guides/database/postgres/row-level-security)
