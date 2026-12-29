import dns from 'node:dns';
import net from 'node:net';
import pg from 'pg';
import parseConnectionString from 'pg-connection-string';

const { Pool } = pg;

let pool = null;
let poolUrlIdentity = null;
let dnsIndex = 0;

function roundRobinLookup(hostname, options, callback) {
  if (typeof options === 'function') {
    callback = options;
    options = {};
  }
  dns.lookup(hostname, { ...options, all: true }, (err, addresses) => {
    if (err || !addresses || addresses.length === 0) {
      return dns.lookup(hostname, options, callback);
    }
    if (options.all) {
      return callback(null, addresses);
    }
    const chosen = addresses[dnsIndex % addresses.length];
    dnsIndex = (dnsIndex + 1) % addresses.length;
    return callback(null, chosen.address, chosen.family);
  });
}

function createRotatingSocket() {
  const socket = new net.Socket();
  const origConnect = socket.connect.bind(socket);
  socket.connect = (port, host, ...rest) => {
    if (typeof host === 'string' && (typeof port === 'number' || typeof port === 'string')) {
      return origConnect({ port: Number(port), host, lookup: roundRobinLookup }, ...rest);
    }
    return origConnect(port, host, ...rest);
  };
  return socket;
}

function shouldUseSsl(databaseUrl, nodeEnv) {
  if (!databaseUrl) return false;
  try {
    const parsed = new URL(databaseUrl);
    const host = parsed.hostname.toLowerCase();
    const sslMode = parsed.searchParams.get('sslmode');

    if (sslMode === 'disable') return false;
    if (sslMode === 'require' || sslMode === 'verify-full' || sslMode === 'verify-ca') {
      return { rejectUnauthorized: true, servername: parsed.hostname };
    }
    if (host.endsWith('.neon.tech') || (host !== 'localhost' && host !== '127.0.0.1')) {
      if (nodeEnv === 'production' || host.endsWith('.neon.tech')) {
        return { rejectUnauthorized: true, servername: parsed.hostname };
      }
    }
    return false;
  } catch {
    return false;
  }
}

function isLocalDatabaseHost(host) {
  if (typeof host !== 'string' || host.length === 0) return false;
  const normalizedHost = host.toLowerCase().replace(/^\[|\]$/g, '');
  return (
    normalizedHost === 'localhost' ||
    normalizedHost === '127.0.0.1' ||
    normalizedHost === '::1' ||
    normalizedHost.startsWith('/')
  );
}

function safeErrorCode(err) {
  const code = String(err?.code ?? '');
  return /^[A-Z][A-Z0-9_]{0,31}$/.test(code) || /^[A-Z0-9]{5}$/.test(code)
    ? code
    : 'UNKNOWN';
}

/**
 * Initializes the PostgreSQL connection pool if DATABASE_URL is configured.
 *
 * @param {string | null} databaseUrl
 * @param {string} nodeEnv
 */
export function initPool(databaseUrl, nodeEnv = 'development') {
  if (pool) {
    if (databaseUrl !== poolUrlIdentity) {
      throw new Error('Database pool is already initialized with a different connection URL');
    }
    return pool;
  }

  if (!databaseUrl) {
    return null;
  }

  let parsedUrl;
  let connectionOptions;
  try {
    parsedUrl = new URL(databaseUrl);
    connectionOptions = parseConnectionString(databaseUrl);
  } catch {
    throw new Error('Invalid PostgreSQL connection URL');
  }

  // Require and explicitly pass URL credentials so pg cannot substitute
  // PGPASSWORD (or other PG* connection defaults) for missing URL fields.
  if (
    typeof connectionOptions.user !== 'string' || connectionOptions.user === '' ||
    typeof connectionOptions.password !== 'string' || connectionOptions.password === ''
  ) {
    throw new Error('PostgreSQL connection URL must specify a username and password');
  }

  // Match the effective host pg-connection-string will use, including a host
  // query parameter, before deciding whether the connection is remote.
  if (typeof connectionOptions.host !== 'string' || connectionOptions.host.trim() === '') {
    throw new Error('PostgreSQL connection URL must specify an explicit host');
  }
  // Fill libpq defaults explicitly so pg cannot consult PGPORT or PGDATABASE.
  // The required non-empty URL fields above prevent PGUSER/PGPASSWORD fallback,
  // and the required host prevents PGHOST fallback.
  connectionOptions.port = connectionOptions.port || 5432;
  connectionOptions.database = connectionOptions.database || connectionOptions.user;
  const remoteConnection = !isLocalDatabaseHost(connectionOptions.host);
  if (remoteConnection) {
    const unsafeSslModes = parsedUrl.searchParams
      .getAll('sslmode')
      .map((mode) => mode.toLowerCase());
    if (unsafeSslModes.some((mode) => mode === 'disable' || mode === 'no-verify')) {
      throw new Error('Remote PostgreSQL connections require verified TLS');
    }

    // pg parses connectionString after other options, allowing URL SSL
    // parameters to override them. Parse once here and enforce TLS afterward.
    const configuredSsl = connectionOptions.ssl;
    const verifiedSsl =
      configuredSsl && typeof configuredSsl === 'object' ? { ...configuredSsl } : {};
    delete verifiedSsl.checkServerIdentity;
    verifiedSsl.rejectUnauthorized = true;
    connectionOptions.ssl = verifiedSsl;
  } else {
    // Always set SSL explicitly: an unset option lets pg honor PGSSLMODE.
    connectionOptions.ssl = shouldUseSsl(databaseUrl, nodeEnv) || false;
  }

  // Do not pass connectionString: pg would parse it again and override the
  // enforced SSL options above. The parsed fields preserve its connection setup.
  delete connectionOptions.connectionString;
  for (const poolOption of [
    'Client',
    'Promise',
    'allowExitOnIdle',
    'connectionTimeoutMillis',
    'idleTimeoutMillis',
    'log',
    'max',
    'maxLifetimeSeconds',
    'maxUses',
    'min',
    'onConnect',
    'poolSize',
    'types',
    'verify',
  ]) {
    delete connectionOptions[poolOption];
  }

  const nextPool = new Pool({
    ...connectionOptions,
    stream: createRotatingSocket,
    max: 10,
    idleTimeoutMillis: 30_000,
    connectionTimeoutMillis: 8_000,
    query_timeout: 10_000,
    keepAlive: true,
    keepAliveInitialDelayMillis: 10_000,
  });

  nextPool.on('error', (err) => {
    console.error(
      `[database] Unexpected idle client error (${safeErrorCode(err)}); pool reported an error`
    );
  });

  pool = nextPool;
  poolUrlIdentity = databaseUrl;
  return pool;
}

const TRANSIENT_CONNECT_CODES = new Set([
  'ETIMEDOUT',
  'ECONNRESET',
  'ECONNREFUSED',
  'EHOSTUNREACH',
  'ENETUNREACH',
]);

function isTransientConnectError(err) {
  if (!err) return false;
  if (TRANSIENT_CONNECT_CODES.has(err.code)) return true;
  const msg = String(err.message || '').toLowerCase();
  return (
    msg.includes('connection timeout') ||
    msg.includes('connection terminated unexpectedly') ||
    msg.includes('timeout expired')
  );
}

/**
 * Acquires a client from the pool, retrying once ONLY if connection
 * establishment itself fails with a transient network/timeout error
 * before any SQL statement has been executed.
 */
export async function connectWithRetry(db, maxAttempts = 3) {
  const start = Date.now();
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    try {
      return await db.connect();
    } catch (err) {
      const durationMs = Date.now() - start;
      const canRetry = attempt < maxAttempts && isTransientConnectError(err);
      console.error(
        `[database] pool_connect failed (attempt ${attempt}/${maxAttempts}, ${durationMs}ms, code=${safeErrorCode(err)})`
      );
      if (!canRetry) {
        if (err && typeof err === 'object') {
          err.dbPhase = 'pool_connect';
        }
        throw err;
      }
    }
  }
}

export function getPool() {
  return pool;
}

/**
 * Pre-warms one pool connection at startup so the first real request does not
 * pay the full Neon cold-start cost. Failure is non-fatal — the server still starts.
 */
export async function preWarmPool(db) {
  if (!db) return;
  try {
    const client = await connectWithRetry(db, 3);
    try {
      await client.query('SELECT 1');
    } finally {
      client.release();
    }
    console.log('[database] Pool pre-warmed successfully.');
  } catch (err) {
    console.warn(
      `[database] Pool pre-warm failed (non-fatal, code=${safeErrorCode(err)})`
    );
  }
}

/**
 * Runs a query with up to `maxAttempts` connection-acquisition retries.
 * Only the pool.connect() step is retried — the SQL itself is never duplicated.
 *
 * If `db` does not expose a `connect()` method (e.g. a test double that only
 * implements `query()`), falls back to calling `db.query()` directly so that
 * unit tests continue to work without change.
 *
 * @param {import('pg').Pool | { query: Function }} db
 * @param {string} sql
 * @param {unknown[]} [params]
 * @param {number} [maxAttempts]
 */
export async function queryWithRetry(db, sql, params = [], maxAttempts = 3) {
  // Test-double / transaction-client path: no connect() available.
  if (typeof db.connect !== 'function') {
    return db.query(sql, params);
  }

  const client = await connectWithRetry(db, maxAttempts);
  try {
    return await client.query(sql, params);
  } catch (err) {
    if (err && typeof err === 'object') {
      err.dbPhase = 'sql_execution';
    }
    throw err;
  } finally {
    client.release();
  }
}

/**
 * Safely verifies PostgreSQL connectivity without exposing credentials or internals.
 */
export async function checkDatabaseConnection() {
  if (!pool) {
    return {
      configured: false,
      connected: false,
      status: 'not_configured',
    };
  }

  const start = Date.now();
  const maxAttempts = 3;

  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    try {
      const result = await pool.query('SELECT NOW() AS server_time');
      return {
        configured: true,
        connected: true,
        status: 'connected',
        latencyMs: Date.now() - start,
        serverTime: result.rows[0]?.server_time ?? null,
      };
    } catch (err) {
      if (attempt === maxAttempts) {
        return {
          configured: true,
          connected: false,
          status: 'disconnected',
          latencyMs: Date.now() - start,
          errorCode: err.code || 'CONNECTION_ERROR',
        };
      }
    }
  }
}

/**
 * Gracefully closes the PostgreSQL connection pool.
 */
export async function closePool() {
  if (!pool) {
    return;
  }
  const activePool = pool;
  pool = null;
  poolUrlIdentity = null;
  await activePool.end();
}
