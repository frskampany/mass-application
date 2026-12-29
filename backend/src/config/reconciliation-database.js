import { readFileSync } from 'node:fs';
import { isAbsolute } from 'node:path';
import pg from 'pg';

const { Pool } = pg;
let reconciliationPool = null;
let urlIdentity = null;

function decode(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    throw new Error('Dedicated reconciliation database URL is malformed');
  }
}

function containsControlCharacter(value) {
  return [...value].some((character) => {
    const code = character.charCodeAt(0);
    return code <= 0x20 || code === 0x7f;
  });
}

function parseDedicatedDatabaseUrl(connectionUrl) {
  let url;
  try {
    if (containsControlCharacter(connectionUrl) || connectionUrl.includes('\\') || /%(?![0-9a-f]{2})/i.test(connectionUrl)) {
      throw new Error();
    }
    url = new URL(connectionUrl);
  } catch {
    throw new Error('Dedicated reconciliation database URL is malformed');
  }
  if (
    !['postgres:', 'postgresql:'].includes(url.protocol) ||
    !url.hostname || !url.port || !url.username || !url.password ||
    !url.pathname || url.pathname === '/' || url.search || url.hash
  ) {
    throw new Error('Dedicated reconciliation database URL must specify explicit connection fields and no query options');
  }
  const host = url.hostname.replace(/^\[|\]$/g, '');
  const port = Number(url.port);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error('Dedicated reconciliation database URL has an invalid port');
  }
  const database = decode(url.pathname.slice(1));
  const user = decode(url.username);
  const password = decode(url.password);
  if (
    !host || !database || database.includes('/') || containsControlCharacter(database) ||
    !user || !password || containsControlCharacter(user) || containsControlCharacter(password)
  ) {
    throw new Error('Dedicated reconciliation database URL must specify explicit connection fields');
  }
  if (user !== 'mass_register_reconciliation_worker') {
    throw new Error('Dedicated reconciliation database URL must use the worker login');
  }
  return { host, port, database, user, password };
}

function sanitizedCode(error) {
  const code = String(error?.code ?? '');
  return /^[A-Z][A-Z0-9_]{0,31}$/.test(code) || /^[A-Z0-9]{5}$/.test(code) ? code : 'UNKNOWN';
}

/** Creates only the dedicated worker pool; no application-pool or PG* fallback exists. */
export function initReconciliationPool(config) {
  const connectionUrl = config?.databaseUrl;
  if (reconciliationPool) {
    if (connectionUrl !== urlIdentity) {
      throw new Error('Reconciliation database pool is already initialized with a different target');
    }
    return reconciliationPool;
  }
  if (typeof connectionUrl !== 'string' || connectionUrl.length === 0) {
    throw new Error('Dedicated reconciliation database configuration is required');
  }

  const options = parseDedicatedDatabaseUrl(connectionUrl);
  let ca;
  if (config.databaseCaFile) {
    try {
      if (!isAbsolute(config.databaseCaFile)) throw new Error();
      ca = readFileSync(config.databaseCaFile, 'utf8');
    } catch {
      throw new Error('Dedicated reconciliation database CA file could not be loaded');
    }
  }
  // Even local worker database connections use verified TLS; there is no
  // PGSSLMODE or connection-string downgrade path.
  const ssl = { rejectUnauthorized: true, ...(ca ? { ca } : {}) };

  const nextPool = new Pool({
    ...options,
    ssl,
    max: 3,
    idleTimeoutMillis: 10_000,
    connectionTimeoutMillis: 5_000,
    query_timeout: 10_000,
    keepAlive: true,
  });
  nextPool.on('error', (error) => {
    console.error(`[reconciliation-db] Idle client error (code=${sanitizedCode(error)})`);
  });
  reconciliationPool = nextPool;
  urlIdentity = connectionUrl;
  return reconciliationPool;
}

export async function closeReconciliationPool() {
  if (!reconciliationPool) return;
  const active = reconciliationPool;
  await active.end();
  reconciliationPool = null;
  urlIdentity = null;
}
