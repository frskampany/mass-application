# Mass Register V2.0

Flutter application and independent Node.js/PostgreSQL API for parish Mass-intention registers, reports, and local reminders.

The current V2 application uses the backend API for authentication and register data. The legacy Supabase/Firebase setup described in older project notes is not the V2 deployment path.

## Repository layout

- `lib/` — Flutter application.
- `test/` — Flutter unit, widget, and API integration tests.
- `backend/` — Node.js 22+ / Express API and PostgreSQL services.
- `backend/database/migrations/` — numbered baseline migrations.
- `backend/database/staged-migrations/` — separately reviewed tenant and reconciliation migrations. These are not part of the automatic migration runner.
- `android/` — Android application and release signing configuration template.

## Requirements

- Flutter SDK compatible with the Dart SDK constraint in `pubspec.yaml`.
- Node.js 22+ and npm 10+.
- PostgreSQL 15+.
- HTTPS endpoint for the API in production.

## Flutter development

```bash
flutter pub get
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:5000/api
```

For a physical device, use the reachable HTTPS API URL (or the development machine's LAN address during local testing), not the Android emulator loopback address.

The default API URL is emulator-only: `http://10.0.2.2:5000/api`. Always override it for a production build:

```bash
flutter build appbundle --release --dart-define=API_BASE_URL=https://YOUR_API_HOST/api
```

Do not put database credentials, JWT signing keys, worker credentials, or other privileged secrets in Flutter `--dart-define` values. The API URL is configuration, not a secret.

## Android release signing

Release builds are deliberately configured to require a dedicated upload keystore; they never fall back to the Android debug key.

1. Create or obtain the app's upload keystore and store it securely outside source control.
2. Copy `android/key.properties.example` to `android/key.properties`.
3. Fill in `storeFile`, `storePassword`, `keyAlias`, and `keyPassword`.
4. Keep both `key.properties` and the keystore private. They are ignored by Git.
5. Increment the version/build number in `pubspec.yaml` for each Play Store release.

If the app is already published, use its existing application ID and the matching upload key. Do not change either without checking Play Console ownership and signing configuration.

## Backend setup

See [backend/README.md](backend/README.md) for installation, required environment variables, API operation, and the dedicated reconciliation worker trust boundary.

At minimum, production requires:
- `NODE_ENV=production`
- A production PostgreSQL `DATABASE_URL` with verified TLS.
- An RS256 signing key (RSA 3072-bit or stronger), active key ID, and public-key ring.
- The private worker's mTLS identity, private network endpoint, dedicated database login, and public-key ring when reconciliation services are enabled.
- Explicit allowed browser origins in `FRONTEND_URL` where a browser client is used.
- A secret manager or protected file mount for all private keys, certificates, and database credentials.

Never commit `.env`, private keys, certificates, keystores, passwords, or connection strings.

## Database change safety

Do not run the baseline or staged migrations against a database containing real parish data without a separately approved migration plan, verified backup/restore, preflight checks, and post-migration validation.

Staged migrations 005–011 are deliberately excluded from the automatic migration runner. Apply them only in their documented order and only after their prerequisites, role grants, compatibility requirements, and maintenance window have been independently verified. Migration 011 is especially sensitive: it requires PostgreSQL 15+, migration 010 completion, the exact API/worker database-role model, and a controlled reconciliation rollout. It must not be applied as part of an ordinary application deployment.

## Verification

Flutter:

```bash
flutter analyze
flutter test
```

Backend (mock-only test suite; no production database required):

```bash
cd backend
npm ci
npm test
```

These commands are verification instructions, not evidence that a particular commit has passed them. Record the exact commit and tool versions with any release sign-off.

A manually triggered GitHub Actions workflow is available at **Actions → Manual production-readiness verification → Run workflow**. It runs the backend mock-only test suite and Flutter analysis/tests; it does not connect to a production database, apply migrations, or deploy services.

## Production release checklist

- [ ] Review and approve the exact commit/PR.
- [ ] Run Flutter analysis and the complete Flutter test suite on the supported Flutter SDK.
- [ ] Run backend tests and static checks in a clean environment.
- [ ] Complete a PostgreSQL 15+ isolated migration rehearsal, including restore and rollback exercises.
- [ ] Verify production database roles, grants, TLS, backups, monitoring, and alerting.
- [ ] Approve and execute the production migration plan separately.
- [ ] Configure production API secrets and private reconciliation worker transport.
- [ ] Build a release AAB using the production HTTPS API URL and the protected upload keystore.
- [ ] Test the release on physical Android devices, including sign-in, session restoration, entry create/edit/delete, reports, offline behavior, and notifications.
- [ ] Verify Play Console listing, privacy policy, Data Safety declarations, target SDK, signing, and staged rollout.
- [ ] Deploy the backend and publish the mobile release only after explicit release approval.

## Architecture and scope

Mass Register V2.0 is multi-parish. Parish membership and current roles are server-authoritative; entry visibility remains per-user. Historical entry names are preserved. Historical reconciliation requires explicit human review and separately approved batches. Invitation management remains outside the current implementation scope unless explicitly reopened.
