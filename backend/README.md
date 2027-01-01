# Mass Register V2.0 — Backend (Phase 1)

Independent Node.js + Express + PostgreSQL backend foundation for the Mass Register application.

## Prerequisites

- **Node.js** `22.0.0` or higher (`node -v`)
- **npm** `10+` (`npm -v`)
- **PostgreSQL** `15+` (local PostgreSQL or [Neon](https://neon.tech) serverless PostgreSQL)

## Installation

```bash
cd backend
npm install
```

## Environment Setup

1. Copy `.env.example` to `.env` and configure the API process values.
2. Mount the RS256 private key and public key from a secret manager or protected file mount.
3. For a worker-enabled deployment, separately configure the isolated reconciliation worker and mount its own credentials. Do not copy worker credentials into the public API service.
4. Use absolute paths for every key and certificate file. The example file documents variable names and contains placeholders only.

The API process requires:
- `DATABASE_URL`: PostgreSQL URL using a dedicated least-privilege API login and verified TLS.
- `JWT_PRIVATE_KEY_FILE`, `JWT_ACTIVE_KID`, and `JWT_PUBLIC_KEY_FILES`: matching RSA 3072-bit-or-stronger RS256 signing and verification keys.
- When `RECONCILIATION_WORKER_ENABLED=true` (the default), `RECONCILIATION_WORKER_HOST`, mTLS client certificate/key, and server CA are required for the private worker connection. DNS names are resolved for every connection; every returned address must be private/loopback, and the TLS certificate is verified against the configured hostname. When explicitly set to `false` for a worker-disabled demo, these worker transport values and credentials are not required.
- `FRONTEND_URL`: exact comma-separated browser origins when a browser client is used. Native mobile requests do not depend on CORS.

When historical reconciliation is enabled, the worker process separately requires `RECONCILIATION_WORKER_BIND_HOST`, `RECONCILIATION_WORKER_TLS_SERVER_NAME`, TLS server certificate/key, client CA, dedicated `RECONCILIATION_WORKER_DATABASE_URL`, and `RECONCILIATION_JWT_PUBLIC_KEY_FILES`. These settings are not needed in worker-disabled demo mode. On Render Private Services, bind to `0.0.0.0`; the server certificate must contain the exact `RECONCILIATION_WORKER_TLS_SERVER_NAME` DNS name in its Subject Alternative Name. The worker database URL must use the dedicated `mass_register_reconciliation_worker` login and verified TLS. Keep API and worker secrets in separate deployment secret scopes.

Legacy HS256 verification is disabled by default. Do not enable it for a new installation. A legacy transition requires a strong `JWT_SECRET` and a future canonical UTC `JWT_LEGACY_HS256_RETIREMENT_AT` deadline, and must be separately planned.

> **Security:** Never commit `.env`, private keys, certificates, keystores, database credentials, or worker credentials. The values in `.env.example` are placeholders, not deployable secrets.

### Reconciliation worker identity boundary

Reconciliation requests are authenticated by Express and independently re-authenticated by the dedicated private worker. The worker verifies the original RS256 bearer token, the exact active session, and current user/parish membership before deriving the actor context. Database operations receive that derived actor and session and recheck their current database state. PostgreSQL does **not** verify the HTTP bearer token or cryptographically bind the supplied actor UUID to it; the worker process and its dedicated database credential are trusted components. Keep that credential exclusive to the worker, isolate the worker and its mTLS transport, and treat worker-process or credential compromise as an actor-impersonation risk. Do not expose the worker database credential to Express or clients.

The worker's read-only access to the minimum user, parish, and refresh-session identity columns exists only for this independent live-session check; it confers no reconciliation-table DML and no ability to bypass the database's function allowlist. The database still validates the exact actor/session pair and current parish/role when an operation runs, but it cannot prove that the worker obtained that pair from the bearer token. A compromised worker or worker database credential must therefore be treated as capable of impersonating actors, subject to current database membership, session, designation, and batch checks. Token values and assertion material must never be logged or persisted by either process.

Migration 011 remains staged and is not run by the automatic migration runner. Its ordinary entry and Mass Type write guards require a transaction-bound permit issued by a narrow database function that acquires the shared or exclusive migration gate before the write. Do not add direct DML paths that bypass those guards or permits.

## PostgreSQL & Neon Setup

### Option A: Neon PostgreSQL (Recommended for Cloud)

1. Create a free project at [neon.tech](https://neon.tech).
2. Copy the **Connection string** (Pooled or Direct) from the Neon dashboard. It looks like:
   `postgresql://neondb_owner:PASSWORD@ep-xxxx.region.aws.neon.tech/neondb?sslmode=require`
3. Paste it into `DATABASE_URL` in `backend/.env`.
4. `src/config/database.js` automatically enables SSL when `sslmode=require` or `.neon.tech` is present.

### Option B: Local PostgreSQL

1. Create a database (e.g., `mass_register`):

   ```bash
   createdb mass_register
   ```

2. Set `DATABASE_URL=postgresql://postgres:YOUR_PASSWORD@localhost:5432/mass_register` in `backend/.env`.

## Database Schema Execution

Run `database/schema.sql` and all migrations in `database/migrations/` against your PostgreSQL database using:

```bash
npm run db:migrate
```

Both [database/schema.sql](database/schema.sql) and [database/migrations/002_auth_refresh_tokens.sql](database/migrations/002_auth_refresh_tokens.sql) use `CREATE TABLE IF NOT EXISTS`, `CREATE INDEX IF NOT EXISTS`, and transactions (`BEGIN` ... `COMMIT`), so they are safe to re-run without dropping or overwriting existing data.

Verify connectivity and tables (`users`, `entries`, `audit_logs`, `refresh_tokens`):

```bash
npm run db:check
```

## Local Server Startup

Start in development mode (auto-reloads on file changes):

```bash
npm run dev
```

Or start in standard mode:

```bash
npm start
```

The server listens on `http://localhost:5000` (or the `PORT` configured in `.env`).

## API Endpoints (Phase 1)

### Entry creation idempotency

`POST /api/entries` accepts an `Idempotency-Key` for safe retries. Flutter and other current clients must generate a stable key once per logical entry submission and reuse that same key when retrying after an ambiguous timeout. Do not generate a new key for each retry.

Keyless entry creation remains temporarily accepted for older clients, but it is a non-idempotent compatibility path: retrying a request without a key can create a duplicate. Remove this path only after an explicitly approved compatibility-removal decision.

### Staged tenant migration maintenance window

Apply staged migrations 005 through 010 only in numeric order. Migrations 008 and 009 acquire a transaction-scoped PostgreSQL advisory write gate and then lock `public.mass_types` before `public.entries`. The entry service takes the matching shared transaction lock before every entry mutation. These database locks drain and pause writers from the updated backend while each migration runs; they are an enforced gate, not an operator-documentation substitute.

Stop any older backend binaries or direct-write integrations that do not participate in this gate before starting migration 008 or 009. They are not identifiable from a loopback URL or guaranteed to honor the advisory lock. Do not begin until those writers are stopped; table locks additionally block direct writes during the transaction.

### Platform Operator bootstrap target acknowledgement

Bootstrap requires separate exact-target and production-risk confirmations for every target, plus a separate remote-target approval for non-loopback endpoints. The prompt warns that `localhost`, `127.0.0.1`, and `::1` may be port-forwarded or proxied to production. Loopback is not treated as proof of a development database. Never proceed unless the operator has independently verified the target.

### `GET /api/health`

Returns server status, API version, database connectivity status, and current UTC timestamp.

Example `200 OK`:

```json
{
  "status": "ok",
  "version": "2.0.0",
  "environment": "development",
  "database": {
    "status": "connected",
    "connected": true
  },
  "timestamp": "2026-11-25T13:00:00.000Z"
}
```

### `GET /api/health/db`

Checks PostgreSQL connectivity safely without exposing credentials or internal error details.

- Returns `200 OK` when PostgreSQL is reachable.
- Returns `503 Service Unavailable` when PostgreSQL is not configured or unreachable.

## Authentication APIs (Phase 2)

### `POST /api/auth/register`

Creates a new user account with the default `user` role (public registration never assigns `admin`).

- **Body:** `{ "name": "Fr. John", "email": "john@parish.org", "password": "strongpassword" }`
- **Validation:** `name` (1–150 chars), `email` (normalized to lowercase, trimmed), `password` (8–128 chars).
- **Responses:** `201 Created` with `{ success: true, user, accessToken, expiresIn, refreshToken }`, `400` on validation error, `409` on duplicate email.

### `POST /api/auth/login`

Authenticates an existing user and issues a short-lived JWT access token (`15m`) plus a revocable refresh token (`30d`).

- **Body:** `{ "email": "john@parish.org", "password": "strongpassword" }`
- **Responses:** `200 OK` with `{ success: true, user, accessToken, expiresIn, refreshToken }`, `401` on invalid credentials.

### `GET /api/auth/me`

Returns the authenticated user's profile (requires `Authorization: Bearer <accessToken>`).

- **Responses:** `200 OK` with `{ success: true, user }`, `401` if token is missing, invalid, or expired.

### `POST /api/auth/refresh`

Rotates a valid refresh token atomically inside a PostgreSQL transaction (`FOR UPDATE` row lock) and returns a new `accessToken` and `refreshToken`. If a previously revoked refresh token is reused, all active refresh tokens for that user are revoked.

- **Body:** `{ "refreshToken": "<raw-refresh-token>" }`

### `POST /api/auth/logout`

Revokes the supplied refresh token (or all refresh tokens for the authenticated user when `allDevices: true`).

- **Body:** `{ "refreshToken": "<raw-refresh-token>", "allDevices": false }`
- **Important:** Logout revokes refresh tokens in PostgreSQL so no new access tokens can be minted. Already-issued JWT access tokens remain valid until their 15-minute expiry.

## Admin Management

Public registration cannot create admins. Create an admin account interactively via the CLI:

```bash
npm run admin:create
```

## Client-Side Token Storage (Flutter)

- Store `accessToken` in memory (or encrypted storage) and `refreshToken` **only** in platform-encrypted storage (`flutter_secure_storage`, backed by Android Keystore / iOS Keychain).
- Never store tokens in plain `SharedPreferences`, `localStorage`, or logs.

## Testing

Run the automated test suite (uses Node.js built-in test runner):

```bash
npm test
```

## Zero-cost demo deployment mode

For a demo host that cannot run a separate private worker, set `RECONCILIATION_WORKER_ENABLED=false`. This skips loading worker mTLS credentials at API startup and makes `/api/reconciliation/*` return HTTP 503 with `RECONCILIATION_WORKER_DISABLED`. Core authentication, parish, entry, and Mass Type routes continue to use the database directly. This mode does not move worker code into the public API and does not weaken mTLS; it explicitly disables historical reconciliation. Set the flag to `true` (the default) only when the separately isolated private worker and all mTLS credentials are configured.

## Render Deployment Preparation

Choose one deployment mode. Do not configure a private worker for the zero-cost demo mode.

### Worker-disabled demo (zero-cost target)
1. Create a Render **Web Service** for this repository.
2. Set **Root Directory** to `backend`, **Build Command** to `npm install`, and **Start Command** to `npm start`.
3. Set `NODE_ENV=production`, `RECONCILIATION_WORKER_ENABLED=false`, `DATABASE_URL` to a dedicated least-privilege API login with verified TLS, and the RS256 values `JWT_PRIVATE_KEY_FILE`, `JWT_ACTIVE_KID`, and `JWT_PUBLIC_KEY_FILES`.
4. Set `FRONTEND_URL` to the exact deployed browser origin when using a web client. Native mobile clients do not require CORS.
5. Mount only the API signing key and public-key material. Do not add worker mTLS or worker database credentials.
6. Set **Health Check Path** to `/api/health`.

In this mode, the API starts without worker transport credentials and `/api/reconciliation/*` intentionally returns HTTP 503 with code `RECONCILIATION_WORKER_DISABLED`. Authentication, parish, entry, and Mass Type routes still require a correctly provisioned database and RS256 keys. This mode does not apply migration 011 and does not provide historical reconciliation.

### Worker-enabled deployment
Only use this mode after the database role and migration gates are separately resolved. Deploy the API as a Web Service and the reconciliation worker as a **Private Service**, not a Background Worker. The worker must bind to `0.0.0.0`; use its Render private hostname as both `RECONCILIATION_WORKER_HOST` (API) and `RECONCILIATION_WORKER_TLS_SERVER_NAME` (worker). DNS answers are checked at connection time and public or mixed answers fail closed; TLS hostname verification and mutual TLS remain mandatory.

The API service needs the database URL, RS256 signing/public keys, worker client certificate/key, worker CA, and worker private hostname/port. The worker service needs only its TLS key/certificate, API client CA, dedicated worker database URL/CA, and JWT public-key ring. Never mount the API JWT private key or API database URL into the worker service.

Production migration 011 is not part of deployment and must not be applied as an automatic side effect.
