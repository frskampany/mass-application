import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadEnv } from '../src/config/env.js';
import { checkDatabaseConnection, closePool, getPool, initPool } from '../src/config/database.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DATABASE_DIR = path.resolve(__dirname, '..', 'database');
const SCHEMA_PATH = path.join(DATABASE_DIR, 'schema.sql');
// Tenant migrations live in database/staged-migrations and are deliberately
// excluded from this automatic runner until reviewed membership mappings are
// available and a separately gated rollout is approved.
const MIGRATIONS_DIR = path.join(DATABASE_DIR, 'migrations');

function safeErrorCode(value) {
  const code = String(value ?? '');
  return /^[A-Z][A-Z0-9_]{0,31}$/.test(code) || /^[A-Z0-9]{5}$/.test(code)
    ? code
    : 'UNKNOWN';
}

async function getMigrationFiles() {
  try {
    const entries = await fs.readdir(MIGRATIONS_DIR, { withFileTypes: true });
    return entries
      .filter((entry) => entry.isFile() && entry.name.endsWith('.sql'))
      .map((entry) => entry.name)
      .sort();
  } catch (err) {
    if (err.code === 'ENOENT') {
      return [];
    }
    throw err;
  }
}

async function main() {
  const env = loadEnv();

  if (!env.databaseUrl) {
    console.error('[db:migrate] DATABASE_URL is not configured in backend/.env.');
    process.exitCode = 1;
    return;
  }

  initPool(env.databaseUrl, env.nodeEnv);
  const status = await checkDatabaseConnection();

  if (!status.connected) {
    console.error(`[db:migrate] Failed to connect to PostgreSQL (code: ${status.errorCode}).`);
    process.exitCode = 1;
    await closePool();
    return;
  }

  const pool = getPool();

  console.log('[db:migrate] Applying database/schema.sql...');
  const baseSql = await fs.readFile(SCHEMA_PATH, 'utf8');
  await pool.query(baseSql);

  const migrations = await getMigrationFiles();
  for (const file of migrations) {
    console.log(`[db:migrate] Applying database/migrations/${file}...`);
    const migrationSql = await fs.readFile(path.join(MIGRATIONS_DIR, file), 'utf8');
    await pool.query(migrationSql);
  }

  console.log('[db:migrate] All schema and migration files applied successfully.');
  await closePool();
}

main().catch(async (err) => {
  console.error(`[db:migrate] Migration failed (code=${safeErrorCode(err?.code)}); details withheld.`);
  await closePool().catch(() => {});
  process.exit(1);
});
