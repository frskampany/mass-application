# P3-14 — Render deployment and private worker topology audit

## Status

**Deployment configuration gap identified. No hosting provider or production settings were changed.**

## Repository evidence

The backend README documents a Render Web Service with:
- Root directory: `backend`
- Build command: `npm install`
- Start command: `npm start`
- Environment values including `NODE_ENV`, `DATABASE_URL`, `JWT_SECRET`, and `FRONTEND_URL`
- Health check path: `/api/health`

This is the repository's documented deployment target, but it is not proof that the user's live service is already on Render.

The actual application startup code requires more production configuration than the README's short list:
- RS256 signing configuration: `JWT_PRIVATE_KEY_FILE`, `JWT_ACTIVE_KID`, and `JWT_PUBLIC_KEY_FILES`
- Express-to-worker mTLS configuration: `RECONCILIATION_WORKER_HOST`, `RECONCILIATION_WORKER_CLIENT_CERT_FILE`, `RECONCILIATION_WORKER_CLIENT_KEY_FILE`, `RECONCILIATION_WORKER_SERVER_CA_FILE`, and optional port/limits
- Worker process configuration: `RECONCILIATION_WORKER_BIND_HOST`, `RECONCILIATION_WORKER_TLS_KEY_FILE`, `RECONCILIATION_WORKER_TLS_CERT_FILE`, `RECONCILIATION_WORKER_CLIENT_CA_FILE`, `RECONCILIATION_WORKER_DATABASE_URL`, `RECONCILIATION_JWT_PUBLIC_KEY_FILES`, and optional database CA/port/limits
- The worker database URL parser requires the exact username `mass_register_reconciliation_worker` and an explicit host, port, database, username, and password with no query options.
- The worker removes `DATABASE_URL`, `PG*`, and Express JWT signing secrets before importing its dependencies, keeping the worker DB credential isolated.

## Critical network compatibility concern

Both worker and client configuration call `isPrivateOrLoopbackAddress` for their listener/target. The worker TLS certificate must pass `certificate.checkIP(bindHost)`. Therefore a normal DNS-only private service hostname cannot simply be inserted into these settings unless the implementation and certificate validation are deliberately changed and reviewed.

The current README describes a single Render Web Service but does not document:
- a separately deployed reconciliation worker process/service;
- a private IP or equivalent supported private endpoint satisfying the current IP-only validation;
- how mTLS certificate/key/CA files are provisioned as absolute filesystem paths;
- how the worker-only database credential is kept out of the Express service;
- how the RS256 public key ring is shared without exposing the private signing key to the worker.

Do not assume Render supports the exact private-IP and certificate SAN model used by this code. Confirm the chosen provider's current private networking behavior and test a real service-to-service connection before deployment. If the platform provides only private DNS hostnames, the code may need a reviewed hostname/SAN validation change rather than an unsafe public endpoint workaround.

## Recommended deployment topology

1. Express API web service: Render Web Service, if confirmed as the actual target; owns the API DB URL and RS256 private signing key.
2. Reconciliation worker: separate private service/process with no public ingress; owns only the worker DB URL and worker TLS server key.
3. Private mTLS link: API client certificate to worker, mutual CA verification, fixed identity SANs, strict request limits.
4. Neon PostgreSQL: distinct deployment/API DB login path and dedicated worker login role; no privileged owner credential in application runtime.
5. File secrets: provision key/certificate/CA files through provider-supported secret-file mounts; never commit PEMs or passwords.
6. Health and release gates: API `/api/health`, worker `/health` over mTLS, DB privilege probes, and end-to-end auth/session checks.

## Immediate verification needed

Before writing provider-specific deployment manifests, establish whether the actual backend service is already on Render and whether a separate worker service exists. Do not ask the user to paste secret values. Service names, provider, and non-sensitive deployment topology are sufficient.

## Safety

- Documentation only.
- No deployment or provider settings changed.
- No credentials or private keys requested or recorded.
- Migration 011 remains blocked, fail-closed, and unapplied.
