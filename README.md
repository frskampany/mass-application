# Mass Register

Flutter application for parish Mass intention registers, reports and local reminders.

## Supabase configuration

The app initializes Supabase once through `lib/core/config/supabase_config.dart`. This workspace uses the local, Git-ignored `supabase.env.json` file for its project URL and **publishable** key. The configured URL is `https://okanqbtcexwzqocyrrbi.supabase.co`.

Run from the project root in PowerShell:

```powershell
flutter run --dart-define-from-file=supabase.env.json
```

In VS Code, choose **Mass Register (Supabase)** in Run and Debug and press **F5**. The launch configuration loads the same file without prompting.

The local config file is Git-ignored. To set up another checkout, copy `supabase.env.example.json` to `supabase.env.json` and replace the placeholder with that project's Supabase publishable key. The app validates that the URL is an HTTPS Supabase project URL and that the key begins with `sb_publishable_`; startup displays a clear configuration error if either is invalid.

For an Android release bundle, use:

```powershell
flutter build appbundle --release --dart-define-from-file=supabase.env.json
```

Only a Supabase **publishable** key belongs in Flutter. Never place a `service_role`, secret key, database password or privileged connection string in this file or app. Publishable keys rely on the database's RLS policies for authorization.

## Authentication email setup

Enable email/password authentication in Supabase. Under **Authentication → URL Configuration → Redirect URLs**, allow:

- `massregister://auth-callback/login` for signup confirmation
- `massregister://auth-callback/reset-password` for password recovery

For general email delivery, configure a supported SMTP provider under **Authentication → SMTP Settings**. Supabase's built-in email sender is limited for development. See [Supabase setup notes](supabase/README.md) for more detail.

## Database and migration notes

The Flutter app uses Supabase Auth and PostgreSQL under RLS. Do not rerun the initial schema against a project with existing data without first reviewing its current state. Firebase project configuration and data are retained; no Firebase data is deleted or imported automatically. See [the migration plan](supabase/MIGRATION_PLAN.md).
