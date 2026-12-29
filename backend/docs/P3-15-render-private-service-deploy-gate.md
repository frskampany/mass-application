# P3-15 — Render private worker deployment gate

## Decision

Use a Render **Private Service** for the reconciliation worker, not a Background Worker, because the Express API initiates inbound mTLS HTTP requests to the worker. Render documents that private services accept traffic from other same-region services, while background workers cannot receive inbound private-network traffic.

Render private services receive an internal hostname on the shared private network. Render documents that these hostnames resolve to changing private IPs and that direct IP communication is an advanced alternative.

## Confirmed source-level incompatibility

The current application code does not accept Render's normal internal hostname:

- `backend/src/utils/privateNetwork.js` accepts only literal RFC1918/loopback IPv4 or ULA/loopback IPv6 addresses; it rejects DNS hostnames.
- `backend/src/config/reconciliation-client.js` applies this IP-only check to `RECONCILIATION_WORKER_HOST`.
- `backend/src/config/reconciliation-worker.js` applies the same IP-only check to `RECONCILIATION_WORKER_BIND_HOST`.
- The worker server certificate must pass `certificate.checkIP(bindHost)`, which is an IP SAN check rather than a DNS SAN check.

Therefore the current code cannot be safely deployed as a standard Render private-service hostname configuration. Do not put a public URL into these variables or weaken the private-network check to accept arbitrary hostnames.

## Required code change before Render deployment

Implement and test a provider-neutral private endpoint policy:

1. Accept either a literal private IP or a strict DNS hostname when configured for private service discovery.
2. Resolve hostnames with the OS DNS resolver and reject the endpoint if any resolved address is not private/loopback. Re-resolve at connection time or use a bounded cache so Render's changing service IPs are supported.
3. Prevent DNS rebinding/time-of-check-to-time-of-use gaps: connect only to validated resolved addresses while preserving TLS SNI and hostname verification against the configured DNS hostname. If the Node TLS/client stack cannot safely pin the resolved address while retaining hostname verification, use a supported lookup callback and test it.
4. Require the worker TLS certificate to contain a DNS SAN matching the configured internal hostname; retain IP SAN validation when an IP is configured.
5. Keep mTLS client certificate identity verification, CA validation, exact worker identity, request limits, and JWT/session verification unchanged.
6. Add unit tests for private IPv4/IPv6, public DNS, mixed public/private DNS answers, empty/error DNS answers, hostname SAN mismatch, certificate expiry, and DNS answer changes.
7. Add an integration test from a Render private service in the same region to the API service, proving no public route is used.

Do not implement a shortcut that accepts any hostname or disables certificate verification.

## Render service topology

- API: Render Web Service; root `backend`; build `npm install`; start `npm start`; health path `/api/health`.
- Worker: Render Private Service in the same region/workspace; root `backend`; build `npm install`; start `npm run worker:reconciliation`; private listener must receive mTLS traffic.
- Do not use a Render Background Worker for this request/response worker protocol because background workers do not receive inbound private-network connections.
- Neon: keep the database in the existing Neon project/region, use separate API and reconciliation-worker database logins, and use TLS with certificate verification.

## Environment/secret boundaries

API service only:
- `DATABASE_URL` for the API database role
- `JWT_PRIVATE_KEY_FILE`, `JWT_ACTIVE_KID`, `JWT_PUBLIC_KEY_FILES`
- `RECONCILIATION_WORKER_HOST`, `RECONCILIATION_WORKER_PORT`
- `RECONCILIATION_WORKER_CLIENT_CERT_FILE`, `RECONCILIATION_WORKER_CLIENT_KEY_FILE`, `RECONCILIATION_WORKER_SERVER_CA_FILE`

Worker service only:
- `RECONCILIATION_WORKER_DATABASE_URL` (must use `mass_register_reconciliation_worker`)
- `RECONCILIATION_WORKER_BIND_HOST`, `RECONCILIATION_WORKER_PORT`
- `RECONCILIATION_WORKER_TLS_KEY_FILE`, `RECONCILIATION_WORKER_TLS_CERT_FILE`, `RECONCILIATION_WORKER_CLIENT_CA_FILE`
- `RECONCILIATION_JWT_PUBLIC_KEY_FILES`

Provision certificate/key/CA files as provider-supported secret files at absolute paths. Never commit keys, passwords, database URLs, or tokens. The worker entrypoint explicitly strips API database and signing-key environment variables; preserve this isolation.

## Deployment gate

Do not deploy until:
- the hostname/IP and TLS SAN implementation above is merged with tests;
- application roles and grants are provisioned and verified on a disposable Neon branch;
- migration 011 role lifecycle and identity/reconciliation ownership split are fully rehearsed;
- API/worker positive and negative privilege tests pass;
- secrets and secret-file mounts are configured in both Render services;
- API health, worker mTLS health, and end-to-end login/session/reconciliation tests pass.

## References

- Render Private Network: https://render.com/docs/private-network
- Render Private Services: https://render.com/docs/private-services
- Render Service Types: https://render.com/docs/service-types

## Safety

- Documentation only.
- No Render services or settings were created or changed.
- No credentials or key material were requested or recorded.
- Migration 011 remains blocked, fail-closed, and unapplied.
