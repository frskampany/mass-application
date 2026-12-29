# P3-02B Authentication and Reconciliation Worker Boundary

## Scope and status

This implementation adds RS256 access-token issuance, API-only legacy HS256 verification, refresh-row session binding, a separate HTTPS/mTLS worker process, a protected worker-readiness proxy, and isolated source tests. The worker exposes only `GET /health`; reconciliation review, approval, apply, rollback, inventory, and export operations remain deferred. Staged migration 011 remains unapplied and is not registered with the automatic migration runner.

No database roles, credentials, certificates, keys, migrations, or production configuration are provisioned by this code change.

## Authentication and session contract

- Newly issued access tokens use RS256, a 3072-bit RSA private key, and a non-secret `kid`.
- `JWT_PRIVATE_KEY_FILE` points to an unencrypted PKCS#8 PEM private key. `JWT_PUBLIC_KEY_FILES` is a JSON object mapping approved `kid` strings to SPKI public-key PEM file paths. The API loads the ring once; `kid` is only an in-memory lookup key and is never interpreted as a path.
- The active `JWT_ACTIVE_KID` must exist in the ring and its public key must match the private key. Every configured RSA key must be at least 3072 bits.
- The exact issuer and audience remain `mass-register-api` and `mass-register-client`. Required RS256 claims are `sub`, `iat`, `exp`, and `sid`. Expiry stays 15 minutes. Clock tolerance defaults to 30 seconds and is bounded to 0–120 seconds.
- `JWT_SECRET` is used only while `JWT_LEGACY_HS256_ENABLED=true`. HS256 is disabled by default. To enable a transition, explicitly set the flag to `true`, provide the secret, and set `JWT_LEGACY_HS256_RETIREMENT_AT` to a deployment-approved future UTC timestamp in the exact form `YYYY-MM-DDTHH:mm:ss.sssZ`. Startup fails if the deadline is missing, malformed, or expired. The verifier independently rejects HS256 at and after that deadline even if the enable flag remains true. The normal API accepts HS256 only before that deadline with explicit `HS256` verification. RS256 never falls back to HS256. The worker is RS256-only and returns `LEGACY_TOKEN_REAUTH_REQUIRED` for HS256 tokens.
- Old HS256 tokens do not contain `sid`; they cannot be tied to a specific refresh row. They are a time-limited exception in the normal API only. Do not use an example date as the production deadline: the deployment owner must provide the exact UTC cutoff. Set it after the last HS256-capable issuer has stopped, allowing at least 15 minutes plus configured clock tolerance for existing tokens. At the deadline HS256 rejection is automatic; operators should then set the flag to `false` and remove the legacy secret. Worker routes reject legacy tokens throughout.
- Login, invitation registration, and refresh rotation insert a refresh row and obtain its UUID before signing the access token. The UUID is the `sid`. New-token verification requires an active, unexpired row with matching `sid` and `sub`. Ordinary rotation revokes only the rotated session, so other device rows remain active. Reuse of a confirmed revoked/rotated refresh token is treated as possible compromise and transactionally revokes all active refresh sessions for that user. This deliberate containment action can sign out other devices; it is distinct from normal rotation.
- Login and registration response envelopes, refresh response fields, logout request fields, and `/api/auth/me` profile responses remain unchanged. `/me` continues to use the current database membership.

### Key rotation

1. Provision the next 3072-bit RSA private key in the API secret store and its SPKI public key to both API and worker trust stores. Add the new public `kid` while retaining all current public keys.
2. Validate offline that the active private key matches the public key under the active `kid`; the API performs this check at startup.
3. Change `JWT_ACTIVE_KID` to the new key and restart the API. Do not send the private key to the worker.
4. Keep the previous public key in both rings until all tokens signed with that `kid` have expired plus clock tolerance. Track aggregate verification outcomes by `kid` without logging JWTs.
5. Remove the old public key only after telemetry confirms no valid old-key tokens remain and the overlap deadline has passed; restart API and worker.

Emergency response to a compromised signing key: remove its `kid` from verifier rings, restart API and worker, and require affected clients to refresh or sign in again. A normal rotation must not remove an old key early.

### HS256 retirement and rollback

Retire HS256 only after the 15-minute lifetime plus clock tolerance has elapsed since the last HS256-capable issuer was stopped. Set `JWT_LEGACY_HS256_ENABLED=false`, remove the legacy secret, and restart the API. If the RS rollout must be rolled back, stop the worker boundary and roll back to the prior API release; existing refresh rows remain compatible, and clients must refresh their access tokens. A rollback does not restore worker functionality. Do not roll back to a release that exposes the HMAC secret to the worker.

## Private mTLS transport

- Run `npm run worker:reconciliation` as a separate OS service/process with a restricted environment. It does not call `loadEnv()`, load `.env`, or import the normal application pool. Before configuration, it removes inherited `DATABASE_URL`, all `PG*`, API JWT secret/private-key and API signing-ring variables; it uses only `RECONCILIATION_WORKER_DATABASE_URL` and its separate public-key-ring configuration.
- The worker bind address must be a literal loopback or private IP. The API client target must also be a literal private/loopback IP. Do not publish or port-forward the worker listener.
- Express connects with a client certificate to the configured worker IP. It validates the server certificate chain against `RECONCILIATION_WORKER_SERVER_CA_FILE`, validates the IP SAN using Node's default TLS identity check, requires `rejectUnauthorized: true`, and negotiates TLS 1.2 or newer.
- The worker requests and validates a client certificate against `RECONCILIATION_WORKER_CLIENT_CA_FILE`; TLS verification cannot be disabled. It then requires the exact client URI SAN `urn:mass-register:service:express-api`. The API client certificate and private key must match and include that URI SAN.
- The worker server certificate must match its configured bind IP SAN. The API's configured trust CA must issue that certificate for the configured IP. Server and client certificates must have the respective serverAuth/clientAuth extended key usage; the TLS handshake rejects certificates with incompatible usage.
- Certificate files are loaded at process startup. Use an approved internal CA, restrictive filesystem/secret-store permissions, short certificate lifetimes (recommended maximum 90 days), and an overlap trust bundle for renewal. Rotate trust first, restart both processes, deploy new leaf certificates, verify health, then remove old trust. Emergency revocation requires removing the affected CA/certificate from trust and restarting both services; this implementation does not dynamically reload CRLs.
- The API forwards the original bearer token only in the `Authorization` header over mTLS to the fixed worker `/health` path. It does not forward inbound actor, role, parish, cookie, or arbitrary headers. No token is placed in a URL, log, trace, or response. There are no mutating worker operations in this phase, so no mutation retry is implemented. Future mutating routes must have durable idempotency and operation-specific authorization before being exposed.
- The API and worker enforce an 8-second worker request deadline and a 64 KiB request/response limit. Failures return safe codes and request IDs; no network retry occurs. The public API exposes only authenticated `GET /api/reconciliation/worker-health`, which returns a generic readiness status. The worker's own `/health` is accessible only after mTLS and independent bearer-token authentication.
- Worker startup fails if key/certificate/CA files, the dedicated DB URL, the public key ring, or DB connectivity is unavailable. Shutdown stops accepting requests, drains existing connections, force-closes remaining HTTP connections after the bounded grace period, then closes its pool.

### Configuration names

| Process | Required configuration names |
| --- | --- |
| Express API | `JWT_PRIVATE_KEY_FILE`, `JWT_ACTIVE_KID`, `JWT_PUBLIC_KEY_FILES`, `RECONCILIATION_WORKER_HOST`, `RECONCILIATION_WORKER_PORT` (default 5443), `RECONCILIATION_WORKER_CLIENT_CERT_FILE`, `RECONCILIATION_WORKER_CLIENT_KEY_FILE`, `RECONCILIATION_WORKER_SERVER_CA_FILE`, `RECONCILIATION_WORKER_REQUEST_LIMIT_BYTES` and `RECONCILIATION_WORKER_RESPONSE_LIMIT_BYTES` (each default 65536, minimum 1024) |
| Express API transition | `JWT_LEGACY_HS256_ENABLED` (defaults to `false`; must be explicitly `true` to enter transition), `JWT_LEGACY_HS256_RETIREMENT_AT` (required future UTC timestamp while enabled), `JWT_SECRET` while enabled, `JWT_CLOCK_TOLERANCE_SECONDS` (default 30) |
| Worker process | `RECONCILIATION_WORKER_BIND_HOST`, `RECONCILIATION_WORKER_PORT` (default 5443), `RECONCILIATION_WORKER_TLS_CERT_FILE`, `RECONCILIATION_WORKER_TLS_KEY_FILE`, `RECONCILIATION_WORKER_CLIENT_CA_FILE`, `RECONCILIATION_WORKER_DATABASE_URL`, `RECONCILIATION_WORKER_DATABASE_CA_FILE` when a private DB CA is needed, `RECONCILIATION_JWT_PUBLIC_KEY_FILES`, `RECONCILIATION_WORKER_REQUEST_LIMIT_BYTES` (default 65536, minimum 1024), `JWT_CLOCK_TOLERANCE_SECONDS` |

Use separate OS service environments. The API-only JWT private-key path and HS256 secret must not be present in the worker service environment. The worker bootstrap removes inherited API/PG names before importing `pg`, and the dedicated database login name is checked explicitly.

## Worker identity and database access

For every worker request, the worker:

1. Requires one syntactically valid bearer token and rejects duplicate Authorization headers.
2. Verifies RS256 only, using a preloaded public-key ring; validates the exact issuer/audience, `sub`, `iat`, `exp`, `sid`, and configured clock tolerance.
3. Queries only the refresh session and current membership fields, requiring a live row matching `sid` and `sub`.
4. Loads current user `id`, `role`, `parish_id` and parish `status`; it rejects a deleted user, unsupported/inconsistent role-parish combination, or inactive/missing parish for parish members.
5. Derives `req.auth` only from that database row. JWT role/parish values and actor headers/body fields are ignored.

The current schema has no separate per-user active/status column. User account availability is therefore represented by row existence, supported current role, and valid current parish membership; parish deactivation is checked. If a separate user suspension feature is added, it must add and enforce a database status field in a separately reviewed schema change.

When reconciliation operations are added, each operation must derive its actor from this verified request context, reload role and reviewer designation at operation time, and enforce reviewer, approver, and applier as three distinct database identities. No caller-provided UUID can substitute for an authenticated actor.

The worker requires `RECONCILIATION_WORKER_DATABASE_URL`; it parses and passes explicit host, port, database, username, password, and verified TLS options to its own `pg.Pool`. Query parameters and fragments are rejected. Remote and local worker DB connections both use verified TLS (`rejectUnauthorized: true`); configure a trusted local CA for an isolated local PostgreSQL server. The pool is bounded and has finite connection/query timeouts. The worker never imports `database.js`.

### Separate database role provisioning contract (not performed here)

Provision separately, after review:

- `mass_register_reconciliation_owner`: `NOLOGIN`, owns only approved reconciliation objects/functions after migration 011 is separately approved and applied.
- `mass_register_reconciliation_worker`: dedicated login, not a member of the owner role. Grant `USAGE` on `public` and column-level `SELECT` only on `public.refresh_tokens(id,user_id,expires_at,revoked_at)`, `public.users(id,role,parish_id)`, and `public.parishes(id,status)`. Do not grant password hash, token hash, email, entry, or general ledger DML access. Until explicit safe reconciliation functions exist, grant no reconciliation function execution.
- Normal application login: no reconciliation ledger DML, function execution, ownership, `CREATE`, trigger privileges, or owner-role membership.
- Migration/operator identity: separate from both runtime identities.

The database team must verify these grants and the applied schema separately. This source change does not create roles or grants.

## Test commands for a later isolated run

Use an isolated environment with generated test-only RSA keys and mock databases. Do not point these tests at production or Neon.

```text
cd backend
node --test tests/jwtAsymmetric.test.js tests/authSessionBinding.test.js tests/reconciliationWorkerAuth.test.js tests/reconciliationWorkerTransport.test.js
```

The transport tests exercise TLS option pinning, the exact peer identity gate, bounded requests, oversized responses, sanitized errors, and no retry using an injected transport. They do not replace an end-to-end mTLS handshake test with provisioned isolated test certificates. Add/run that infrastructure test before deployment approval.

## Deployment and recovery gates

1. Provision and review the API RSA private key, active `kid`, and overlapping public ring. Configure the legacy secret and explicit transition flag.
2. Provision mTLS CA trust and server/client certificates with the required SANs and EKUs. Configure private IP binding and firewall rules; verify there is no public route or port-forward.
3. Provision the dedicated database role and least-privilege grants through a separate approved database task; configure the worker-only URL and trusted database CA. Do not use the normal application credential.
4. Deploy/restart the worker privately, verify its startup health operationally, then deploy/restart the API with the matching worker client configuration.
5. Verify login, refresh rotation, logout invalidation, `/me`, legacy-token overlap, mTLS rejection cases, and worker health using isolated infrastructure.
6. Retire HS256 only after the stated overlap period and telemetry gate.
7. Do not expose reconciliation operations until their authorization, separation-of-duties, idempotency, migration-011 grants, and audit behavior are separately implemented and reviewed.

This document describes source-level behavior and operational prerequisites. It does not assert that keys, certificates, roles, grants, migrations, or runtime connectivity exist.
