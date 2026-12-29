import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import pg from 'pg';
import { after, afterEach, before, beforeEach, describe, it } from 'node:test';

// The service modules create their mutable test hooks when they are imported.
process.env.NODE_ENV = 'test';

const [{ createApp }, { createTestJwtConfig, signTestAccessToken }, { testHooks: entryHooks }, { testHooks: massHooks }, database] =
  await Promise.all([
    import('../src/app.js'),
    import('./helpers/testJwtConfig.js'),
    import('../src/services/entry.service.js'),
    import('../src/services/massType.service.js'),
    import('../src/config/database.js'),
  ]);

const { initPool, getPool, closePool } = database;
const TEST_JWT_CONFIG = createTestJwtConfig({ jwtLegacyHs256Enabled: false });
const TEST_ADMIN_SESSION_ID = randomUUID();
const TEST_USER_SESSION_ID = randomUUID();
const HOOK_TIMEOUT_MS = 5_000;
const HTTP_TIMEOUT_MS = 15_000;
const REQUEST_SETTLE_TIMEOUT_MS = HTTP_TIMEOUT_MS + 2_000;
const SERVER_OPERATION_TIMEOUT_MS = 20_000;
const LOCK_POLL_QUERY_TIMEOUT_MS = 1_000;
const SERVER_START_TIMEOUT_MS = 5_000;
const SERVER_CLOSE_TIMEOUT_MS = 3_000;
const SERVER_FORCE_CLOSE_TIMEOUT_MS = 3_000;
const POOL_CLOSE_TIMEOUT_MS = 5_000;
const MAX_CAPTURED_RESPONSE_BYTES = 64 * 1024;
const MAX_RESPONSE_ERROR_EXCERPT_CHARS = 240;
let app;
let server;
let baseUrl;
let serverClosePromise;
let fixturePool;
let requestSequence = 0;
let hookResetSafe = true;
const TEST_USER_ID = randomUUID();
const TEST_ADMIN_ID = randomUUID();
const TEST_PARISH_ID = randomUUID();
const TEST_USER_EMAIL = `concurrency-${TEST_USER_ID}@example.test`;
const TEST_ADMIN_EMAIL = `concurrency-admin-${TEST_ADMIN_ID}@example.test`;
let testUserProvisioned = false;
let testAdminProvisioned = false;
let testParishProvisioned = false;
const serverRequestOperations = new Map();

/** Initialise a test‑only pool using the approved TEST_DATABASE_URL. */
function initTestPool() {
  const testUrl = process.env.TEST_DATABASE_URL;
  const approved = process.env.APPROVED_TEST_DB_URL;
  if (!testUrl || !approved) {
    console.error('TEST_DATABASE_URL and APPROVED_TEST_DB_URL are required; aborting concurrency tests');
    process.exit(1);
  }
  if (testUrl !== approved) {
    console.error('TEST_DATABASE_URL does not match approved test database – aborting');
    process.exit(1);
  }

  let parsedUrl;
  try {
    if (
      /[\u0000-\u0020\u007f\\]/.test(testUrl) ||
      /%(?![0-9a-f]{2})/i.test(testUrl) ||
      testUrl.includes('?') ||
      testUrl.includes('#')
    ) {
      throw new Error('ambiguous URL');
    }
    parsedUrl = new URL(testUrl);
  } catch {
    console.error('TEST_DATABASE_URL is malformed; aborting concurrency tests');
    process.exit(1);
  }

  const hostname = parsedUrl.hostname.toLowerCase().replace(/^\[|\]$/g, '');
  if (
    parsedUrl.href !== testUrl ||
    !['postgres:', 'postgresql:'].includes(parsedUrl.protocol) ||
    parsedUrl.username !== (process.env.TEST_DATABASE_USER ?? 'mass_register_test_user') ||
    parsedUrl.password === '' ||
    hostname !== '127.0.0.1' ||
    parsedUrl.port !== '5432' ||
    parsedUrl.pathname !== '/mass_register_test' ||
    parsedUrl.search !== '' ||
    parsedUrl.hash !== ''
  ) {
    console.error('Concurrency tests require an unambiguous local mass_register_test URL without query parameters; aborting');
    process.exit(1);
  }

  // Initialise the singleton pool with the test URL (no fallback to DATABASE_URL).
  const pool = initPool(testUrl, 'test');
  if (!pool) {
    console.error('Failed to initialise test DB pool – aborting');
    process.exit(1);
  }
  return pool;
}

/** Privileged connection is restricted to exact fixture seed/cleanup on CI PostgreSQL. */
function initFixturePool() {
  const fixtureUrl = process.env.TEST_FIXTURE_DATABASE_URL;
  const approved = process.env.APPROVED_TEST_FIXTURE_DATABASE_URL;
  if (!fixtureUrl || fixtureUrl !== approved) {
    throw new Error('An approved disposable fixture database URL is required');
  }
  const parsed = new URL(fixtureUrl);
  if (
    parsed.protocol !== 'postgresql:' ||
    parsed.username !== 'mass_register_test_user' ||
    parsed.hostname !== '127.0.0.1' ||
    parsed.port !== '5432' ||
    parsed.pathname !== '/mass_register_test' ||
    parsed.search || parsed.hash
  ) {
    throw new Error('Fixture database must be the approved local disposable PostgreSQL database');
  }
  return new pg.Pool({ connectionString: fixtureUrl });
}

function request(method, path, token, body) {
  const requestId = `mass-register-concurrency-${++requestSequence}`;
  let resolveServerCompletion;
  const serverCompletion = new Promise((resolve) => {
    resolveServerCompletion = resolve;
  });
  const operation = {
    requestId,
    method,
    path,
    serverStarted: false,
    serverCompleted: false,
    serverStatusCode: null,
    responseBody: null,
    clientSettled: false,
    serverCompletion,
    resolveServerCompletion,
  };
  serverRequestOperations.set(requestId, operation);

  operation.clientPromise = fetch(`${baseUrl}${path}`, {
    method,
    signal: AbortSignal.timeout(HTTP_TIMEOUT_MS),
    headers: {
      Authorization: `Bearer ${token}`,
      'X-Mass-Register-Test-Request': requestId,
      ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  }).then(async (response) => {
    const contentType = response.headers.get('content-type') ?? '';
    const responseText = await response.text();
    if (!/\bjson\b/i.test(contentType)) {
      throw new Error(
        `Expected JSON response (HTTP ${response.status}, ${contentType || 'no content type'}): ${sanitizeResponseExcerpt(responseText)}`
      );
    }

    try {
      return { statusCode: response.status, body: JSON.parse(responseText) };
    } catch {
      throw new Error(
        `Invalid JSON response (HTTP ${response.status}): ${sanitizeResponseExcerpt(responseText)}`
      );
    }
  });
  operation.clientOutcome = operation.clientPromise.then(
    (value) => {
      operation.clientSettled = true;
      return { ok: true, value };
    },
    (error) => {
      operation.clientSettled = true;
      return { ok: false, error };
    }
  );
  return operation;
}

function sanitizeResponseExcerpt(value) {
  return String(value)
    .replace(/postgres(?:ql)?:\/\/[^\s"'<>]+/gi, '[connection string redacted]')
    .replace(/\bBearer\s+[^\s"'<>]+/gi, 'Bearer [redacted]')
    .replace(/((?:password|token|secret|authorization|cookie)(?:_hash)?\s*[=:]\s*)["']?[^"'&,}\s<>]+/gi, '$1[redacted]')
    .replace(/<[^>]*>/g, ' ')
    .replace(/[\r\n\t]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, MAX_RESPONSE_ERROR_EXCERPT_CHARS);
}

/** Helper to create a mass type via API – unique per test. */
async function createMassType(token, baseName, createdIds, pendingRequests) {
  const uniqueName = `${baseName}-${Date.now()}-${Math.random().toString(36).substring(2, 8)}`;
  const pending = request('POST', '/api/mass-types', token, { name: uniqueName });
  pendingRequests.push(pending);
  const res = await pending.clientPromise;
  assert.strictEqual(res.statusCode, 201, `Create mass type ${uniqueName} failed`);
  const massType = res.body.massType;
  assert.ok(massType?.id, 'Create mass type response must include its ID');
  createdIds.massTypeIds.push(massType.id);
  return { id: massType.id, name: massType.name };
}

/** Helper to delete a mass type via API. */
function deleteMassType(token, id, pendingRequests) {
  const pending = request('DELETE', `/api/mass-types/${id}`, token);
  pendingRequests.push(pending);
  return pending;
}

/** Helper to create an entry via API and retain its exact ID for cleanup. */
function createEntry(token, payload, createdIds, pendingRequests) {
  const pending = request('POST', '/api/entries', token, payload);
  pending.clientPromise.then(
    (res) => {
      if (res.statusCode === 201 && res.body.entry?.id) {
        createdIds.entryIds.push(res.body.entry.id);
      }
    },
    () => {}
  );
  pendingRequests.push(pending);
  return pending;
}

function adminToken() {
  return signTestAccessToken({ id: TEST_ADMIN_ID, role: 'admin' }, TEST_JWT_CONFIG, TEST_ADMIN_SESSION_ID);
}

function userToken() {
  return signTestAccessToken({ id: TEST_USER_ID, role: 'user' }, TEST_JWT_CONFIG, TEST_USER_SESSION_ID);
}

function delay(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function withTimeout(promise, timeoutMs, label) {
  let timer;
  try {
    return await Promise.race([
      promise,
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(`Timed out waiting for ${label}`)), timeoutMs);
      }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

async function waitForPid(hooks, key, label, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (hooks[key] === undefined || hooks[key] === null) {
    if (Date.now() >= deadline) {
      throw new Error(`Timed out waiting for ${label}`);
    }
    await delay(10);
  }
  return hooks[key];
}

/** Wait until the waiting backend PID is blocked by the expected holder PID. */
async function waitForBlock(waitingPid, holderPid, timeoutMs = 5000) {
  const pool = getPool();
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const remainingMs = deadline - Date.now();
    if (remainingMs <= 0) return false;
    const { rows } = await withTimeout(
      pool.query('SELECT pg_blocking_pids($1) AS blockers', [waitingPid]),
      Math.min(LOCK_POLL_QUERY_TIMEOUT_MS, remainingMs),
      'PostgreSQL blocker query; lock detection failed'
    );
    const blockers = rows[0]?.blockers ?? [];
    if (blockers.some((pid) => Number(pid) === Number(holderPid))) {
      return true;
    }
    await delay(50);
  }
  return false;
}

async function settleTrackedRequests(operations) {
  const errors = [];
  try {
    const outcomes = await withTimeout(
      Promise.all(operations.map((operation) => operation.clientOutcome)),
      REQUEST_SETTLE_TIMEOUT_MS,
      'client HTTP request settlement'
    );
    for (const outcome of outcomes) {
      if (!outcome.ok) errors.push(outcome.error);
    }
  } catch (error) {
    errors.push(error);
  }

  const unfinishedServerWork = operations.filter(
    (operation) => operation.serverStarted && !operation.serverCompleted
  );
  if (unfinishedServerWork.length) {
    try {
      await withTimeout(
        Promise.all(unfinishedServerWork.map((operation) => operation.serverCompletion)),
        SERVER_OPERATION_TIMEOUT_MS,
        'server-side HTTP operation completion'
      );
    } catch (error) {
      errors.push(error);
    }
  }

  const safe = operations.every(
    (operation) => operation.serverCompleted
  );
  if (!safe) {
    errors.push(
      new Error('Server-side completion could not be confirmed; exact-ID cleanup was skipped')
    );
  }
  return { errors, safe };
}

function reconcileCreatedIds(operations, createdIds) {
  const addUnique = (ids, id) => {
    if (id && !ids.includes(id)) ids.push(id);
  };
  for (const operation of operations) {
    if (!operation.serverCompleted) continue;
    if (operation.method === 'POST' && operation.path === '/api/mass-types') {
      addUnique(createdIds.massTypeIds, operation.responseBody?.massType?.id);
    }
    if (operation.method === 'POST' && operation.path === '/api/entries') {
      addUnique(createdIds.entryIds, operation.responseBody?.entry?.id);
    }
  }
}

async function closeServerReliably(target) {
  if (!target) return;
  if (serverClosePromise) return serverClosePromise;

  serverClosePromise = (async () => {
    let closeError;
    const closed = new Promise((resolve) => {
      try {
        target.close((error) => {
          closeError = error;
          resolve();
        });
      } catch (error) {
        closeError = error;
        resolve();
      }
    });

    try {
      await withTimeout(closed, SERVER_CLOSE_TIMEOUT_MS, 'graceful HTTP server close');
    } catch (gracefulError) {
      if (typeof target.closeAllConnections !== 'function') {
        throw new AggregateError(
          [gracefulError, new Error('This Node.js server does not support closeAllConnections()')],
          'HTTP server could not be closed reliably'
        );
      }
      target.closeAllConnections();
      try {
        await withTimeout(closed, SERVER_FORCE_CLOSE_TIMEOUT_MS, 'forced HTTP server close');
      } catch (forcedError) {
        throw new AggregateError(
          [gracefulError, forcedError],
          'HTTP server remained open after forced connection close'
        );
      }
    }

    // A failed listen is already closed; all other close errors are teardown failures.
    if (closeError && closeError.code !== 'ERR_SERVER_NOT_RUNNING') throw closeError;
  })();

  return serverClosePromise;
}

function trackExpressRequestCompletion(target) {
  target.prependListener('request', (req, res) => {
    const requestId = req.headers['x-mass-register-test-request'];
    const operation = serverRequestOperations.get(requestId);
    if (!operation) return;

    operation.serverStarted = true;
    const responseChunks = [];
    let capturedBytes = 0;
    let responseTruncated = false;
    res.once('finish', () => {
      operation.serverStatusCode = res.statusCode;
      const contentType = String(res.getHeader('content-type') ?? '');
      if (!responseTruncated && /\bjson\b/i.test(contentType)) {
        try {
          const responseBody = JSON.parse(Buffer.concat(responseChunks).toString('utf8'));
          const previousWasSuccessful =
            operation.responseStatusCode >= 200 && operation.responseStatusCode < 300;
          const currentIsSuccessful = res.statusCode >= 200 && res.statusCode < 300;
          if (!previousWasSuccessful || currentIsSuccessful) {
            operation.responseBody = responseBody;
            operation.responseStatusCode = res.statusCode;
          }
        } catch {
          // The client helper reports malformed or non-JSON responses separately.
        }
      }
      operation.serverCompleted = true;
      operation.resolveServerCompletion();
    });

    const originalEnd = res.end;
    res.end = function captureResponseEnd(...args) {
      const [chunk, encoding] = args;
      if (chunk !== undefined && chunk !== null && capturedBytes < MAX_CAPTURED_RESPONSE_BYTES) {
        let bytes;
        if (typeof chunk === 'string') {
          bytes = Buffer.from(chunk, typeof encoding === 'string' ? encoding : 'utf8');
        } else if (Buffer.isBuffer(chunk) || ArrayBuffer.isView(chunk)) {
          bytes = Buffer.from(chunk);
        }

        if (bytes) {
          const remainingBytes = MAX_CAPTURED_RESPONSE_BYTES - capturedBytes;
          const captured = bytes.subarray(0, remainingBytes);
          responseChunks.push(captured);
          capturedBytes += captured.length;
          if (captured.length < bytes.length) responseTruncated = true;
        }
      }
      try {
        return originalEnd.apply(this, args);
      } finally {
        operation.serverStatusCode = res.statusCode;
      }
    };
  });
}

function releaseHooks() {
  entryHooks.releaseShare?.();
  massHooks.releaseUpdate?.();
}

function releaseAndResetHooks() {
  releaseHooks();
  if (hookResetSafe) {
    entryHooks.reset();
    massHooks.reset();
  }
}

async function cleanupCreated(token, createdIds, pendingRequests) {
  const errors = [];

  // Entries reference mass types by name, so remove entries first.
  for (const id of createdIds.entryIds) {
    const operation = request('DELETE', `/api/entries/${id}`, token);
    pendingRequests.push(operation);
    const settled = await settleTrackedRequests([operation]);
    errors.push(...settled.errors);
    if (!settled.safe) return { errors, safe: false, complete: false };
    const statusCode = operation.serverStatusCode;
    if (statusCode !== 200 && statusCode !== 404) {
      errors.push(new Error(`Entry cleanup failed for ID ${id} (HTTP ${statusCode ?? 'unknown'})`));
      return { errors, safe: true, complete: false };
    }
  }

  for (const id of createdIds.massTypeIds) {
    const operation = request('DELETE', `/api/mass-types/${id}`, adminToken());
    pendingRequests.push(operation);
    const settled = await settleTrackedRequests([operation]);
    errors.push(...settled.errors);
    if (!settled.safe) return { errors, safe: false, complete: false };
    const statusCode = operation.serverStatusCode;
    if (statusCode !== 200 && statusCode !== 404) {
      errors.push(new Error(`Mass type cleanup failed for ID ${id} (HTTP ${statusCode ?? 'unknown'})`));
    }
  }

  return { errors, safe: true, complete: true };
}

beforeEach, describe, it } from 'node:test';

// The service modules create their mutable test hooks when they are imported.
process.env.NODE_ENV = 'test';

const [{ createApp }, { createTestJwtConfig, signTestAccessToken }, { testHooks: entryHooks }, { testHooks: massHooks }, database] =
  await Promise.all([
    import('../src/app.js'),
    import('./helpers/testJwtConfig.js'),
    import('../src/services/entry.service.js'),
    import('../src/services/massType.service.js'),
    import('../src/config/database.js'),
  ]);

const { initPool, getPool, closePool } = database;
const TEST_JWT_CONFIG = createTestJwtConfig({ jwtLegacyHs256Enabled: false });
const TEST_ADMIN_SESSION_ID = randomUUID();
const TEST_USER_SESSION_ID = randomUUID();
const HOOK_TIMEOUT_MS = 5_000;
const HTTP_TIMEOUT_MS = 15_000;
const REQUEST_SETTLE_TIMEOUT_MS = HTTP_TIMEOUT_MS + 2_000;
const SERVER_OPERATION_TIMEOUT_MS = 20_000;
const LOCK_POLL_QUERY_TIMEOUT_MS = 1_000;
const SERVER_START_TIMEOUT_MS = 5_000;
const SERVER_CLOSE_TIMEOUT_MS = 3_000;
const SERVER_FORCE_CLOSE_TIMEOUT_MS = 3_000;
const POOL_CLOSE_TIMEOUT_MS = 5_000;
const MAX_CAPTURED_RESPONSE_BYTES = 64 * 1024;
const MAX_RESPONSE_ERROR_EXCERPT_CHARS = 240;
let app;
let server;
let baseUrl;
let serverClosePromise;
let fixturePool;
let requestSequence = 0;
let hookResetSafe = true;
const TEST_USER_ID = randomUUID();
const TEST_ADMIN_ID = randomUUID();
const TEST_PARISH_ID = randomUUID();
const TEST_USER_EMAIL = `concurrency-${TEST_USER_ID}@example.test`;
const TEST_ADMIN_EMAIL = `concurrency-admin-${TEST_ADMIN_ID}@example.test`;
let testUserProvisioned = false;
let testAdminProvisioned = false;
let testParishProvisioned = false;
const serverRequestOperations = new Map();

/** Initialise a test‑only pool using the approved TEST_DATABASE_URL. */
function initTestPool() {
  const testUrl = process.env.TEST_DATABASE_URL;
  const approved = process.env.APPROVED_TEST_DB_URL;
  if (!testUrl || !approved) {
    console.error('TEST_DATABASE_URL and APPROVED_TEST_DB_URL are required; aborting concurrency tests');
    process.exit(1);
  }
  if (testUrl !== approved) {
    console.error('TEST_DATABASE_URL does not match approved test database – aborting');
    process.exit(1);
  }

  let parsedUrl;
  try {
    if (
      /[\u0000-\u0020\u007f\\]/.test(testUrl) ||
      /%(?![0-9a-f]{2})/i.test(testUrl) ||
      testUrl.includes('?') ||
      testUrl.includes('#')
    ) {
      throw new Error('ambiguous URL');
    }
    parsedUrl = new URL(testUrl);
  } catch {
    console.error('TEST_DATABASE_URL is malformed; aborting concurrency tests');
    process.exit(1);
  }

  const hostname = parsedUrl.hostname.toLowerCase().replace(/^\[|\]$/g, '');
  if (
    parsedUrl.href !== testUrl ||
    !['postgres:', 'postgresql:'].includes(parsedUrl.protocol) ||
    parsedUrl.username !== (process.env.TEST_DATABASE_USER ?? 'mass_register_test_user') ||
    parsedUrl.password === '' ||
    hostname !== '127.0.0.1' ||
    parsedUrl.port !== '5432' ||
    parsedUrl.pathname !== '/mass_register_test' ||
    parsedUrl.search !== '' ||
    parsedUrl.hash !== ''
  ) {
    console.error('Concurrency tests require an unambiguous local mass_register_test URL without query parameters; aborting');
    process.exit(1);
  }

  // Initialise the singleton pool with the test URL (no fallback to DATABASE_URL).
  const pool = initPool(testUrl, 'test');
  if (!pool) {
    console.error('Failed to initialise test DB pool – aborting');
    process.exit(1);
  }
  return pool;
}

/** Privileged connection is restricted to exact fixture seed/cleanup on CI PostgreSQL. */
function initFixturePool() {
  const fixtureUrl = process.env.TEST_FIXTURE_DATABASE_URL;
  const approved = process.env.APPROVED_TEST_FIXTURE_DATABASE_URL;
  if (!fixtureUrl || fixtureUrl !== approved) {
    throw new Error('An approved disposable fixture database URL is required');
  }
  const parsed = new URL(fixtureUrl);
  if (
    parsed.protocol !== 'postgresql:' ||
    parsed.username !== 'mass_register_test_user' ||
    parsed.hostname !== '127.0.0.1' ||
    parsed.port !== '5432' ||
    parsed.pathname !== '/mass_register_test' ||
    parsed.search || parsed.hash
  ) {
    throw new Error('Fixture database must be the approved local disposable PostgreSQL database');
  }
  return new pg.Pool({ connectionString: fixtureUrl });
}

function request(method, path, token, body) {
  const requestId = `mass-register-concurrency-${++requestSequence}`;
  let resolveServerCompletion;
  const serverCompletion = new Promise((resolve) => {
    resolveServerCompletion = resolve;
  });
  const operation = {
    requestId,
    method,
    path,
    serverStarted: false,
    serverCompleted: false,
    serverStatusCode: null,
    responseBody: null,
    clientSettled: false,
    serverCompletion,
    resolveServerCompletion,
  };
  serverRequestOperations.set(requestId, operation);

  operation.clientPromise = fetch(`${baseUrl}${path}`, {
    method,
    signal: AbortSignal.timeout(HTTP_TIMEOUT_MS),
    headers: {
      Authorization: `Bearer ${token}`,
      'X-Mass-Register-Test-Request': requestId,
      ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  }).then(async (response) => {
    const contentType = response.headers.get('content-type') ?? '';
    const responseText = await response.text();
    if (!/\bjson\b/i.test(contentType)) {
      throw new Error(
        `Expected JSON response (HTTP ${response.status}, ${contentType || 'no content type'}): ${sanitizeResponseExcerpt(responseText)}`
      );
    }

    try {
      return { statusCode: response.status, body: JSON.parse(responseText) };
    } catch {
      throw new Error(
        `Invalid JSON response (HTTP ${response.status}): ${sanitizeResponseExcerpt(responseText)}`
      );
    }
  });
  operation.clientOutcome = operation.clientPromise.then(
    (value) => {
      operation.clientSettled = true;
      return { ok: true, value };
    },
    (error) => {
      operation.clientSettled = true;
      return { ok: false, error };
    }
  );
  return operation;
}

function sanitizeResponseExcerpt(value) {
  return String(value)
    .replace(/postgres(?:ql)?:\/\/[^\s"'<>]+/gi, '[connection string redacted]')
    .replace(/\bBearer\s+[^\s"'<>]+/gi, 'Bearer [redacted]')
    .replace(/((?:password|token|secret|authorization|cookie)(?:_hash)?\s*[=:]\s*)["']?[^"'&,}\s<>]+/gi, '$1[redacted]')
    .replace(/<[^>]*>/g, ' ')
    .replace(/[\r\n\t]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, MAX_RESPONSE_ERROR_EXCERPT_CHARS);
}

/** Helper to create a mass type via API – unique per test. */
async function createMassType(token, baseName, createdIds, pendingRequests) {
  const uniqueName = `${baseName}-${Date.now()}-${Math.random().toString(36).substring(2, 8)}`;
  const pending = request('POST', '/api/mass-types', token, { name: uniqueName });
  pendingRequests.push(pending);
  const res = await pending.clientPromise;
  assert.strictEqual(res.statusCode, 201, `Create mass type ${uniqueName} failed`);
  const massType = res.body.massType;
  assert.ok(massType?.id, 'Create mass type response must include its ID');
  createdIds.massTypeIds.push(massType.id);
  return { id: massType.id, name: massType.name };
}

/** Helper to delete a mass type via API. */
function deleteMassType(token, id, pendingRequests) {
  const pending = request('DELETE', `/api/mass-types/${id}`, token);
  pendingRequests.push(pending);
  return pending;
}

/** Helper to create an entry via API and retain its exact ID for cleanup. */
function createEntry(token, payload, createdIds, pendingRequests) {
  const pending = request('POST', '/api/entries', token, payload);
  pending.clientPromise.then(
    (res) => {
      if (res.statusCode === 201 && res.body.entry?.id) {
        createdIds.entryIds.push(res.body.entry.id);
      }
    },
    () => {}
  );
  pendingRequests.push(pending);
  return pending;
}

function adminToken() {
  return signTestAccessToken({ id: TEST_ADMIN_ID, role: 'admin' }, TEST_JWT_CONFIG, TEST_ADMIN_SESSION_ID);
}

function userToken() {
  return signTestAccessToken({ id: TEST_USER_ID, role: 'user' }, TEST_JWT_CONFIG, TEST_USER_SESSION_ID);
}

function delay(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function withTimeout(promise, timeoutMs, label) {
  let timer;
  try {
    return await Promise.race([
      promise,
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(`Timed out waiting for ${label}`)), timeoutMs);
      }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

async function waitForPid(hooks, key, label, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (hooks[key] === undefined || hooks[key] === null) {
    if (Date.now() >= deadline) {
      throw new Error(`Timed out waiting for ${label}`);
    }
    await delay(10);
  }
  return hooks[key];
}

/** Wait until the waiting backend PID is blocked by the expected holder PID. */
async function waitForBlock(waitingPid, holderPid, timeoutMs = 5000) {
  const pool = getPool();
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const remainingMs = deadline - Date.now();
    if (remainingMs <= 0) return false;
    const { rows } = await withTimeout(
      pool.query('SELECT pg_blocking_pids($1) AS blockers', [waitingPid]),
      Math.min(LOCK_POLL_QUERY_TIMEOUT_MS, remainingMs),
      'PostgreSQL blocker query; lock detection failed'
    );
    const blockers = rows[0]?.blockers ?? [];
    if (blockers.some((pid) => Number(pid) === Number(holderPid))) {
      return true;
    }
    await delay(50);
  }
  return false;
}

async function settleTrackedRequests(operations) {
  const errors = [];
  try {
    const outcomes = await withTimeout(
      Promise.all(operations.map((operation) => operation.clientOutcome)),
      REQUEST_SETTLE_TIMEOUT_MS,
      'client HTTP request settlement'
    );
    for (const outcome of outcomes) {
      if (!outcome.ok) errors.push(outcome.error);
    }
  } catch (error) {
    errors.push(error);
  }

  const unfinishedServerWork = operations.filter(
    (operation) => operation.serverStarted && !operation.serverCompleted
  );
  if (unfinishedServerWork.length) {
    try {
      await withTimeout(
        Promise.all(unfinishedServerWork.map((operation) => operation.serverCompletion)),
        SERVER_OPERATION_TIMEOUT_MS,
        'server-side HTTP operation completion'
      );
    } catch (error) {
      errors.push(error);
    }
  }

  const safe = operations.every(
    (operation) => operation.serverCompleted
  );
  if (!safe) {
    errors.push(
      new Error('Server-side completion could not be confirmed; exact-ID cleanup was skipped')
    );
  }
  return { errors, safe };
}

function reconcileCreatedIds(operations, createdIds) {
  const addUnique = (ids, id) => {
    if (id && !ids.includes(id)) ids.push(id);
  };
  for (const operation of operations) {
    if (!operation.serverCompleted) continue;
    if (operation.method === 'POST' && operation.path === '/api/mass-types') {
      addUnique(createdIds.massTypeIds, operation.responseBody?.massType?.id);
    }
    if (operation.method === 'POST' && operation.path === '/api/entries') {
      addUnique(createdIds.entryIds, operation.responseBody?.entry?.id);
    }
  }
}

async function closeServerReliably(target) {
  if (!target) return;
  if (serverClosePromise) return serverClosePromise;

  serverClosePromise = (async () => {
    let closeError;
    const closed = new Promise((resolve) => {
      try {
        target.close((error) => {
          closeError = error;
          resolve();
        });
      } catch (error) {
        closeError = error;
        resolve();
      }
    });

    try {
      await withTimeout(closed, SERVER_CLOSE_TIMEOUT_MS, 'graceful HTTP server close');
    } catch (gracefulError) {
      if (typeof target.closeAllConnections !== 'function') {
        throw new AggregateError(
          [gracefulError, new Error('This Node.js server does not support closeAllConnections()')],
          'HTTP server could not be closed reliably'
        );
      }
      target.closeAllConnections();
      try {
        await withTimeout(closed, SERVER_FORCE_CLOSE_TIMEOUT_MS, 'forced HTTP server close');
      } catch (forcedError) {
        throw new AggregateError(
          [gracefulError, forcedError],
          'HTTP server remained open after forced connection close'
        );
      }
    }

    // A failed listen is already closed; all other close errors are teardown failures.
    if (closeError && closeError.code !== 'ERR_SERVER_NOT_RUNNING') throw closeError;
  })();

  return serverClosePromise;
}

function trackExpressRequestCompletion(target) {
  target.prependListener('request', (req, res) => {
    const requestId = req.headers['x-mass-register-test-request'];
    const operation = serverRequestOperations.get(requestId);
    if (!operation) return;

    operation.serverStarted = true;
    const responseChunks = [];
    let capturedBytes = 0;
    let responseTruncated = false;
    res.once('finish', () => {
      operation.serverStatusCode = res.statusCode;
      const contentType = String(res.getHeader('content-type') ?? '');
      if (!responseTruncated && /\bjson\b/i.test(contentType)) {
        try {
          const responseBody = JSON.parse(Buffer.concat(responseChunks).toString('utf8'));
          const previousWasSuccessful =
            operation.responseStatusCode >= 200 && operation.responseStatusCode < 300;
          const currentIsSuccessful = res.statusCode >= 200 && res.statusCode < 300;
          if (!previousWasSuccessful || currentIsSuccessful) {
            operation.responseBody = responseBody;
            operation.responseStatusCode = res.statusCode;
          }
        } catch {
          // The client helper reports malformed or non-JSON responses separately.
        }
      }
      operation.serverCompleted = true;
      operation.resolveServerCompletion();
    });

    const originalEnd = res.end;
    res.end = function captureResponseEnd(...args) {
      const [chunk, encoding] = args;
      if (chunk !== undefined && chunk !== null && capturedBytes < MAX_CAPTURED_RESPONSE_BYTES) {
        let bytes;
        if (typeof chunk === 'string') {
          bytes = Buffer.from(chunk, typeof encoding === 'string' ? encoding : 'utf8');
        } else if (Buffer.isBuffer(chunk) || ArrayBuffer.isView(chunk)) {
          bytes = Buffer.from(chunk);
        }

        if (bytes) {
          const remainingBytes = MAX_CAPTURED_RESPONSE_BYTES - capturedBytes;
          const captured = bytes.subarray(0, remainingBytes);
          responseChunks.push(captured);
          capturedBytes += captured.length;
          if (captured.length < bytes.length) responseTruncated = true;
        }
      }
      try {
        return originalEnd.apply(this, args);
      } finally {
        operation.serverStatusCode = res.statusCode;
      }
    };
  });
}

function releaseHooks() {
  entryHooks.releaseShare?.();
  massHooks.releaseUpdate?.();
}

function releaseAndResetHooks() {
  releaseHooks();
  if (hookResetSafe) {
    entryHooks.reset();
    massHooks.reset();
  }
}

async function cleanupCreated(token, createdIds, pendingRequests) {
  const errors = [];

  // Entries reference mass types by name, so remove entries first.
  for (const id of createdIds.entryIds) {
    const operation = request('DELETE', `/api/entries/${id}`, token);
    pendingRequests.push(operation);
    const settled = await settleTrackedRequests([operation]);
    errors.push(...settled.errors);
    if (!settled.safe) return { errors, safe: false, complete: false };
    const statusCode = operation.serverStatusCode;
    if (statusCode !== 200 && statusCode !== 404) {
      errors.push(new Error(`Entry cleanup failed for ID ${id} (HTTP ${statusCode ?? 'unknown'})`));
      return { errors, safe: true, complete: false };
    }
  }

  for (const id of createdIds.massTypeIds) {
    const operation = request('DELETE', `/api/mass-types/${id}`, adminToken());
    pendingRequests.push(operation);
    const settled = await settleTrackedRequests([operation]);
    errors.push(...settled.errors);
    if (!settled.safe) return { errors, safe: false, complete: false };
    const statusCode = operation.serverStatusCode;
    if (statusCode !== 200 && statusCode !== 404) {
      errors.push(new Error(`Mass type cleanup failed for ID ${id} (HTTP ${statusCode ?? 'unknown'})`));
    }
  }

  return { errors, safe: true, complete: true };
}

before(async () => {
  initTestPool();

  // CI rehearses migration 011 before the suite. Seed only these disposable
  // test identities through the migration's explicit fixture-only bypass;
  // restore every trigger before exercising the real API write path.
  fixturePool = initFixturePool();
  const pool = fixturePool;
  await pool.query('ALTER TABLE public.parishes DISABLE TRIGGER trg_parishes_identity_boundary');
  await pool.query('ALTER TABLE public.users DISABLE TRIGGER trg_users_identity_boundary');
  await pool.query('ALTER TABLE public.refresh_tokens DISABLE TRIGGER trg_refresh_tokens_identity_boundary');
  try {
  testParishProvisioned = true;
  await getPool().query(
    `INSERT INTO parishes (id, name, status) VALUES ($1, $2, 'active')`,
    [TEST_PARISH_ID, `Concurrency Test Parish ${TEST_PARISH_ID}`]
  );
  testAdminProvisioned = true;
  await getPool().query(
    `INSERT INTO users (id, name, email, password_hash, role, parish_id)
     VALUES ($1, $2, $3, $4, 'admin', $5)`,
    [TEST_ADMIN_ID, 'Concurrency Test Admin', TEST_ADMIN_EMAIL, 'test-only-no-login', TEST_PARISH_ID]
  );
  testUserProvisioned = true;
  await getPool().query(
    `INSERT INTO users (id, name, email, password_hash, role, parish_id)
     VALUES ($1, $2, $3, $4, 'user', $5)`,
    [TEST_USER_ID, 'Concurrency Test User', TEST_USER_EMAIL, 'test-only-no-login', TEST_PARISH_ID]
  );
  await pool.query(
    `INSERT INTO refresh_tokens (id, user_id, token_hash, expires_at)
     VALUES
       ($1, $2, pg_catalog.repeat('a', 64), pg_catalog.now() + INTERVAL '1 hour'),
       ($3, $4, pg_catalog.repeat('b', 64), pg_catalog.now() + INTERVAL '1 hour')`,
    [TEST_ADMIN_SESSION_ID, TEST_ADMIN_ID, TEST_USER_SESSION_ID, TEST_USER_ID]
  );
  } finally {
    await pool.query('ALTER TABLE public.refresh_tokens ENABLE TRIGGER trg_refresh_tokens_identity_boundary');
    await pool.query('ALTER TABLE public.users ENABLE TRIGGER trg_users_identity_boundary');
    await pool.query('ALTER TABLE public.parishes ENABLE TRIGGER trg_parishes_identity_boundary');
  }
});

beforeEach(async () => {
  if (!hookResetSafe) {
    throw new Error('Previous test server work did not settle; refusing to reset shared hooks');
  }
  if (server) {
    await closeServerReliably(server);
    server = null;
    baseUrl = null;
  }
  serverClosePromise = null;
  // Each scenario starts with new entered/release promises from the hook APIs.
  entryHooks.reset();
  massHooks.reset();
  app = createApp({
    ...TEST_JWT_CONFIG,
    nodeEnv: 'test',
    frontendUrls: [],
  }, { db: getPool() });
  server = app.listen(0, '127.0.0.1');
  trackExpressRequestCompletion(server);
  const listening = new Promise((resolve, reject) => {
    const onListening = () => {
      server.off('error', onError);
      resolve();
    };
    const onError = (error) => {
      server.off('listening', onListening);
      reject(error);
    };
    server.once('listening', onListening);
    server.once('error', onError);
  });
  try {
    await withTimeout(listening, SERVER_START_TIMEOUT_MS, 'Express server startup');
  } catch (error) {
    try {
      await closeServerReliably(server);
      server = null;
    } catch (closeError) {
      if (typeof error === 'object' && error !== null) {
        error.setupCleanupErrors = [...(error.setupCleanupErrors ?? []), closeError];
      }
    }
    throw error;
  }
  const address = server.address();
  baseUrl = `http://127.0.0.1:${address.port}`;
});

afterEach(async () => {
  // Ensure no hook can leave a request or transaction paused during teardown.
  releaseAndResetHooks();
  if (server) {
    await closeServerReliably(server);
    server = null;
  }
  baseUrl = null;
});

after(async () => {
  releaseAndResetHooks();
  const cleanupErrors = [];
  const allRequestsCompleted = [...serverRequestOperations.values()].every(
    (operation) => operation.serverCompleted
  );
  const allCreatedIdsKnown = [...serverRequestOperations.values()].every((operation) => {
    if (operation.serverStatusCode !== 201) return true;
    if (operation.method === 'POST' && operation.path === '/api/entries') {
      return Boolean(operation.responseBody?.entry?.id);
    }
    if (operation.method === 'POST' && operation.path === '/api/mass-types') {
      return Boolean(operation.responseBody?.massType?.id);
    }
    return true;
  });

  if (testUserProvisioned || testAdminProvisioned || testParishProvisioned) {
    if (!hookResetSafe || !allRequestsCompleted || !allCreatedIdsKnown) {
      cleanupErrors.push(
        new Error('Fallback fixture cleanup skipped because server-side work or exact created IDs are unconfirmed')
      );
    } else {
      try {
        const pool = fixturePool;
        const createdIds = { entryIds: [], massTypeIds: [] };
        reconcileCreatedIds([...serverRequestOperations.values()], createdIds);
        // Exact-ID cleanup is limited to this approved disposable local database.
        // Disable only the application guard triggers while removing test fixtures.
        const disabledTriggers = [
          ['public.entries', 'trg_a_entries_api_write_guard'],
          ['public.mass_types', 'trg_mass_types_api_write_guard'],
          ['public.refresh_tokens', 'trg_refresh_tokens_identity_boundary'],
          ['public.users', 'trg_users_identity_boundary'],
          ['public.parishes', 'trg_parishes_identity_boundary'],
        ];
        for (const [table, trigger] of disabledTriggers) {
          await pool.query(`ALTER TABLE ${table} DISABLE TRIGGER ${trigger}`);
        }
        try {
          if (createdIds.entryIds.length) {
            await pool.query('DELETE FROM entries WHERE id = ANY($1::uuid[])', [createdIds.entryIds]);
          }
          if (createdIds.massTypeIds.length) {
            await pool.query('DELETE FROM mass_types WHERE id = ANY($1::uuid[])', [createdIds.massTypeIds]);
          }
          if (testUserProvisioned) await pool.query('DELETE FROM users WHERE id = $1', [TEST_USER_ID]);
          if (testAdminProvisioned) await pool.query('DELETE FROM users WHERE id = $1', [TEST_ADMIN_ID]);
          if (testParishProvisioned) await pool.query('DELETE FROM parishes WHERE id = $1', [TEST_PARISH_ID]);
          testUserProvisioned = false;
          testAdminProvisioned = false;
          testParishProvisioned = false;
        } finally {
          for (const [table, trigger] of disabledTriggers.reverse()) {
            await pool.query(`ALTER TABLE ${table} ENABLE TRIGGER ${trigger}`);
          }
        }
      } catch {
        cleanupErrors.push(new Error('Fallback test-user cleanup failed'));
      }
    }
  }

  const poolCloseOutcome = Promise.resolve()
    .then(async () => {
      await closePool();
      if (fixturePool) await fixturePool.end();
    })
    .then(
      () => ({ closed: true }),
      (error) => ({ closed: false, error })
    );
  let outcome;
  try {
    outcome = await withTimeout(poolCloseOutcome, POOL_CLOSE_TIMEOUT_MS, 'PostgreSQL pool shutdown');
  } catch {
    cleanupErrors.push(
      new Error('PostgreSQL pool shutdown did not complete within the configured limit')
    );
  }
  if (outcome && !outcome.closed) {
    cleanupErrors.push(new Error('PostgreSQL pool shutdown failed'));
  }
  if (cleanupErrors.length) {
    throw new AggregateError(cleanupErrors, 'Concurrency test teardown failed');
  }
});

describe('Mass Type Concurrency Tests (safe)', () => {
  const adminJwt = adminToken();
  const userJwt = userToken();

  it('creation‑first race: entry acquires FOR SHARE before delete', async () => {
    const createdIds = { massTypeIds: [], entryIds: [] };
    const pendingRequests = [];
    let originalError;
    let cleanupErrors = [];

    try {
      const mass = await createMassType(adminJwt, 'TestMass', createdIds, pendingRequests);

      // The reset hook pauses entry creation after it holds FOR SHARE.
      const entryPromise = createEntry(userJwt, {
        year: 2023,
        month: 5,
        date: '2023-05-10',
        type: mass.name,
        amount: 100,
      }, createdIds, pendingRequests);
      await withTimeout(entryHooks.enteredShare, HOOK_TIMEOUT_MS, 'entry FOR SHARE hook');
      const entryHolderPid = entryHooks._sharePid;

      // Delete records its PID before attempting FOR UPDATE. It remains blocked,
      // so do not await the delete-side post-lock hook yet.
      const deletePromise = deleteMassType(adminJwt, mass.id, pendingRequests);
      const deleteWaitingPid = await waitForPid(massHooks, '_waitingPid', 'delete waiting PID');
      assert.ok(
        await waitForBlock(deleteWaitingPid, entryHolderPid),
        'Delete should be blocked by the entry transaction'
      );

      entryHooks.releaseShare();
      const entryRes = await entryPromise.clientPromise;
      await withTimeout(massHooks.enteredUpdate, HOOK_TIMEOUT_MS, 'delete FOR UPDATE hook');
      massHooks.releaseUpdate();
      const deleteRes = await deletePromise.clientPromise;

      assert.strictEqual(entryRes.statusCode, 201, 'Entry should be created');
      assert.strictEqual(deleteRes.statusCode, 409, 'Delete should fail while the type is referenced');
      assert.strictEqual(deleteRes.body.error?.code, 'MASS_TYPE_IN_USE');
    } catch (error) {
      originalError = error;
    } finally {
      releaseHooks();
      const settled = await settleTrackedRequests(pendingRequests);
      cleanupErrors.push(...settled.errors);
      reconcileCreatedIds(pendingRequests, createdIds);
      if (!settled.safe) hookResetSafe = false;
      if (settled.safe) {
        try {
          const cleanup = await cleanupCreated(userJwt, createdIds, pendingRequests);
          cleanupErrors.push(...cleanup.errors);
          if (!cleanup.safe) {
            hookResetSafe = false;
          }
          if (!cleanup.complete) {
            cleanupErrors.push(new Error('Cleanup did not complete for every created ID'));
          }
        } catch (error) {
          hookResetSafe = false;
          cleanupErrors.push(error);
        }
      } else {
        cleanupErrors.push(new Error('Exact-ID cleanup skipped because test request work may still be running'));
      }
      try {
        await closeServerReliably(server);
        server = null;
        baseUrl = null;
      } catch (error) {
        cleanupErrors.push(error);
      }
    }

    if (originalError) {
      if (cleanupErrors.length && typeof originalError === 'object') {
        originalError.cleanupErrors = cleanupErrors;
      }
      throw originalError;
    }
    if (cleanupErrors.length) {
      throw new AggregateError(cleanupErrors, 'Concurrency test cleanup failed');
    }
  });

  it('deletion‑first race: delete acquires FOR UPDATE before entry', async () => {
    const createdIds = { massTypeIds: [], entryIds: [] };
    const pendingRequests = [];
    let originalError;
    let cleanupErrors = [];

    try {
      const mass = await createMassType(adminJwt, 'TestMassDel', createdIds, pendingRequests);

      // The reset hook pauses deletion after it holds FOR UPDATE.
      const deletePromise = deleteMassType(adminJwt, mass.id, pendingRequests);
      await withTimeout(massHooks.enteredUpdate, HOOK_TIMEOUT_MS, 'delete FOR UPDATE hook');
      const deleteHolderPid = massHooks._updatePid;

      // Entry records its PID before trying FOR SHARE. It cannot reach the
      // post-lock hook until deletion releases its lock.
      const entryPromise = createEntry(userJwt, {
        year: 2023,
        month: 5,
        date: '2023-05-10',
        type: mass.name,
        amount: 100,
      }, createdIds, pendingRequests);
      const entryWaitingPid = await waitForPid(entryHooks, '_waitingPid', 'entry waiting PID');
      assert.ok(
        await waitForBlock(entryWaitingPid, deleteHolderPid),
        'Entry creation should be blocked by the delete transaction'
      );

      massHooks.releaseUpdate();
      const deleteRes = await deletePromise.clientPromise;
      // The exclusive migration gate is released only after the delete commits.
      // The entry then observes the missing catalogue row and returns not-found;
      // there is no FOR SHARE row lock (or post-lock hook) to wait for.
      const entryRes = await entryPromise.clientPromise;

      assert.strictEqual(deleteRes.statusCode, 200, 'Delete should succeed');
      assert.strictEqual(deleteRes.body.deletedId, mass.id);
      assert.strictEqual(entryRes.statusCode, 400, 'Entry creation should fail after type deletion');
      assert.strictEqual(entryRes.body.error?.code, 'MASS_TYPE_NOT_FOUND');
    } catch (error) {
      originalError = error;
    } finally {
      releaseHooks();
      const settled = await settleTrackedRequests(pendingRequests);
      cleanupErrors.push(...settled.errors);
      reconcileCreatedIds(pendingRequests, createdIds);
      if (!settled.safe) hookResetSafe = false;
      if (settled.safe) {
        try {
          const cleanup = await cleanupCreated(userJwt, createdIds, pendingRequests);
          cleanupErrors.push(...cleanup.errors);
          if (!cleanup.safe) {
            hookResetSafe = false;
          }
          if (!cleanup.complete) {
            cleanupErrors.push(new Error('Cleanup did not complete for every created ID'));
          }
        } catch (error) {
          hookResetSafe = false;
          cleanupErrors.push(error);
        }
      } else {
        cleanupErrors.push(new Error('Exact-ID cleanup skipped because test request work may still be running'));
      }
      try {
        await closeServerReliably(server);
        server = null;
        baseUrl = null;
      } catch (error) {
        cleanupErrors.push(error);
      }
    }

    if (originalError) {
      if (cleanupErrors.length && typeof originalError === 'object') {
        originalError.cleanupErrors = cleanupErrors;
      }
      throw originalError;
    }
    if (cleanupErrors.length) {
      throw new AggregateError(cleanupErrors, 'Concurrency test cleanup failed');
    }
  });
});
