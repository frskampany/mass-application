import https from 'node:https';
import { randomUUID } from 'node:crypto';
import express from 'express';
import helmet from 'helmet';
import { closeReconciliationPool, initReconciliationPool } from './config/reconciliation-database.js';
import { loadReconciliationWorkerConfig } from './config/reconciliation-worker.js';
import { createReconciliationWorkerAuth } from './services/reconciliation-worker-auth.js';
import { createReconciliationWorkerOperations } from './services/reconciliation-worker-operations.js';
import {
  parseBatchStatusParams,
  parseInventoryQuery,
  parseReconciliationOperation,
} from './validators/reconciliation-operation.validator.js';
import { ApiError } from './utils/apiError.js';

function safeCode(value) {
  const code = String(value ?? '');
  return /^[A-Z][A-Z0-9_]{0,31}$/.test(code) || /^[A-Z0-9]{5}$/.test(code) ? code : 'UNKNOWN';
}

export function hasExpectedExpressClientIdentity(socket, expectedIdentity) {
  if (!socket?.authorized) return false;
  const peer = socket.getPeerCertificate?.();
  if (!peer?.raw || typeof peer.subjectaltname !== 'string') return false;
  return peer.subjectaltname.split(/,\s*/).includes(`URI:${expectedIdentity}`);
}

export function buildWorkerTlsOptions(config) {
  return {
    key: config.tlsKey,
    cert: config.tlsCert,
    ca: config.clientCa,
    requestCert: true,
    rejectUnauthorized: true,
    minVersion: 'TLSv1.2',
  };
}

export function createReconciliationWorkerApp(config, db) {
  const app = express();
  app.disable('x-powered-by');
  app.use(helmet());
  app.use(express.json({ limit: config.bodyLimitBytes ?? 64 * 1024, strict: true }));
  app.use((req, res, next) => {
    const forwardedId = req.headers['x-request-id'];
    req.requestId = typeof forwardedId === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(forwardedId)
      ? forwardedId
      : randomUUID();
    res.setHeader('x-request-id', req.requestId);
    if (!hasExpectedExpressClientIdentity(req.socket, config.expectedClientIdentity)) {
      return next(new ApiError(403, 'Worker client is not authorized', 'MTLS_CLIENT_FORBIDDEN'));
    }
    return next();
  });
  app.use(createReconciliationWorkerAuth(config, db));
  const operations = createReconciliationWorkerOperations(db);

  // This readiness route proves the mTLS, RS256, session and current membership
  // path. No reconciliation business operations are exposed in this phase.
  app.get('/health', (req, res) => {
    res.status(200).json({ success: true, status: 'ready', requestId: req.requestId });
  });

  app.post('/operations', async (req, res, next) => {
    try {
      const operation = parseReconciliationOperation(req.body);
      const result = await operations.execute(req.auth, operation);
      res.status(200).json({ success: true, result, requestId: req.requestId });
    } catch (error) { next(error); }
  });

  app.get('/inventory', async (req, res, next) => {
    try {
      const query = parseInventoryQuery(req.query);
      const result = await operations.inventory(req.auth, query);
      res.status(200).json({ success: true, result, requestId: req.requestId });
    } catch (error) { next(error); }
  });

  app.get('/mass-types', async (req, res, next) => {
    try {
      const query = parseInventoryQuery(req.query);
      const result = await operations.catalogue(req.auth, query);
      res.status(200).json({ success: true, result, requestId: req.requestId });
    } catch (error) { next(error); }
  });

  app.get('/batches/:batchId/:batchVersion', async (req, res, next) => {
    try {
      const scope = parseBatchStatusParams(req.params, req.query);
      const result = await operations.batchStatus(req.auth, scope);
      res.status(200).json({ success: true, result, requestId: req.requestId });
    } catch (error) { next(error); }
  });

  app.use((_req, _res, next) => next(new ApiError(404, 'Worker route not found', 'NOT_FOUND')));
  app.use((error, req, res, _next) => {
    const status = error instanceof ApiError ? error.statusCode : 500;
    const code = error instanceof ApiError ? error.code : 'WORKER_INTERNAL_ERROR';
    if (!(error instanceof ApiError)) {
      console.error(`[reconciliation-worker] Request failed (requestId=${req.requestId}, code=${safeCode(error?.code)})`);
    }
    res.status(status).json({
      success: false,
      error: {
        code,
        message: error instanceof ApiError ? error.message : 'An unexpected worker error occurred',
      },
      requestId: req.requestId,
    });
  });
  return app;
}

async function verifyWorkerDatabaseContract(db) {
  // Parse/privilege preflight only. LIMIT 0 reads no account or session rows.
  await db.query(
    `SELECT rt.id, rt.user_id, rt.expires_at, rt.revoked_at,
            u.id, u.role, u.parish_id, p.id, p.status
     FROM public.refresh_tokens rt
     INNER JOIN public.users u ON u.id = rt.user_id
     LEFT JOIN public.parishes p ON p.id = u.parish_id
     LIMIT 0`
  );
}

export async function startReconciliationWorker(config = loadReconciliationWorkerConfig()) {
  const db = initReconciliationPool(config);
  let server;
  try {
    await verifyWorkerDatabaseContract(db);
    const app = createReconciliationWorkerApp(config, db);
    server = https.createServer(buildWorkerTlsOptions(config), app);
    await new Promise((resolveListen, rejectListen) => {
      const onError = (error) => rejectListen(error);
      server.once('error', onError);
      server.listen(config.port, config.bindHost, () => {
        server.removeListener('error', onError);
        resolveListen();
      });
    });
    console.log('[reconciliation-worker] Ready on configured private listener');
  } catch (error) {
    if (server?.listening) {
      await new Promise((resolveClose) => server.close(() => resolveClose()));
    }
    await closeReconciliationPool().catch(() => {});
    throw error;
  }

  let shutdownPromise = null;
  const shutdown = () => {
    if (shutdownPromise) return shutdownPromise;
    shutdownPromise = (async () => {
      if (server?.listening) {
        const closePromise = new Promise((resolveClose, rejectClose) => {
          server.close((error) => error ? rejectClose(error) : resolveClose());
          server.closeIdleConnections?.();
        });
        const timeout = setTimeout(() => server.closeAllConnections?.(), 8_000);
        timeout.unref();
        try {
          await closePromise;
        } finally {
          clearTimeout(timeout);
        }
      }
      await closeReconciliationPool();
    })();
    return shutdownPromise;
  };
  return { server, shutdown };
}

