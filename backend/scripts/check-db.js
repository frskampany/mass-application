import { loadEnv } from '../src/config/env.js';
import { initPool, checkDatabaseConnection, getPool, closePool } from '../src/config/database.js';

const EXPECTED_TABLES = ['users', 'entries', 'audit_logs', 'refresh_tokens'];

function safeErrorCode(value) {
  const code = String(value ?? '');
  return /^[A-Z][A-Z0-9_]{0,31}$/.test(code) || /^[A-Z0-9]{5}$/.test(code)
    ? code
    : 'UNKNOWN';
}

async function main() {
  const env = loadEnv();

  if (!env.databaseUrl) {
    console.error('[db:check] DATABASE_URL is not configured in backend/.env.');
    console.error('[db:check] Set DATABASE_URL to your PostgreSQL or Neon connection string and retry.');
    process.exitCode = 1;
    return;
  }

  initPool(env.databaseUrl, env.nodeEnv);
  const status = await checkDatabaseConnection();

  if (!status.connected) {
    console.error(`[db:check] Failed to connect to PostgreSQL (code: ${status.errorCode}).`);
    process.exitCode = 1;
    await closePool();
    return;
  }

  console.log(`[db:check] Connected to PostgreSQL in ${status.latencyMs}ms.`);
  console.log(`[db:check] Server time: ${status.serverTime}`);

  const pool = getPool();
  const tableResult = await pool.query(
    `SELECT table_name
     FROM information_schema.tables
     WHERE table_schema = 'public'
       AND table_name = ANY($1::text[])
     ORDER BY table_name`,
    [EXPECTED_TABLES]
  );

  const existingTables = tableResult.rows.map((r) => r.table_name);
  const missingTables = EXPECTED_TABLES.filter((t) => !existingTables.includes(t));

  console.log(`[db:check] Existing tables: ${existingTables.length ? existingTables.join(', ') : 'none'}`);
  if (missingTables.length > 0) {
    console.warn(`[db:check] Missing tables: ${missingTables.join(', ')}`);
    console.warn('[db:check] Run database/schema.sql against your database to create them.');
    process.exitCode = 1;
  } else {
    console.log('[db:check] All Phase 1 tables are present.');
  }

  await closePool();
}

main().catch(async (err) => {
  console.error(`[db:check] Unexpected database-check failure (code=${safeErrorCode(err?.code)}); details withheld.`);
  await closePool().catch(() => {});
  process.exit(1);
});
