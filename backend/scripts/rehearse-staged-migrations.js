import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { closePool, getPool, initPool } from '../src/config/database.js';

const SCRIPT_DIRECTORY = path.dirname(fileURLToPath(import.meta.url));
const STAGED_DIRECTORY = path.resolve(SCRIPT_DIRECTORY, '../database/staged-migrations');
const MIGRATIONS = [
  '005_parish_invitation_foundation.sql',
  '006_finalize_user_parish_mapping.sql',
  '007_parish_mass_type_ownership.sql',
  '008_finalize_entry_mass_type_mapping.sql',
  '009_mass_type_defaults_entry_idempotency.sql',
  '010_backfill_existing_parish_default_mass_types.sql',
];

function approvedLocalTestUrl() {
  const value = process.env.TEST_DATABASE_URL;
  if (!value || value !== process.env.APPROVED_TEST_DB_URL) {
    throw new Error('An explicitly approved test database URL is required');
  }
  const url = new URL(value);
  if (
    url.protocol !== 'postgres:' && url.protocol !== 'postgresql:' ||
    url.username !== 'mass_register_test_user' ||
    !url.password ||
    url.hostname !== '127.0.0.1' ||
    url.port !== '5432' ||
    url.pathname !== '/mass_register_test' ||
    url.search || url.hash || url.href !== value
  ) {
    throw new Error('Refusing to connect: URL is not the approved disposable local test database');
  }
  return value;
}

async function main() {
  let pool;
  try {
    const databaseUrl = approvedLocalTestUrl();
    pool = initPool(databaseUrl, 'test');
    if (!pool) throw new Error('Could not initialize isolated test database');

    const version = await pool.query('SHOW server_version_num');
    if (Number(version.rows[0].server_version_num) < 150000) {
      throw new Error('Staged migration rehearsal requires PostgreSQL 15+');
    }

    const existing = await pool.query(
      "SELECT COUNT(*)::int AS count FROM public.users"
    );
    const entries = await pool.query(
      "SELECT COUNT(*)::int AS count FROM public.entries"
    );
    if (existing.rows[0].count !== 0 || entries.rows[0].count !== 0) {
      throw new Error('Refusing to seed a non-empty test database');
    }

    const parishId = '10000000-0000-4000-8000-000000000001';
    const adminId = '10000000-0000-4000-8000-000000000002';
    const userId = '10000000-0000-4000-8000-000000000003';
    const operatorId = '10000000-0000-4000-8000-000000000004';
    const adminEntryId = '10000000-0000-4000-8000-000000000005';
    const userEntryId = '10000000-0000-4000-8000-000000000006';
    const originalType = '  Legacy Mass Type  ';

    await pool.query(
      `INSERT INTO public.users (id, name, email, password_hash, role)
       VALUES
         ($1, 'Synthetic Admin', 'admin-fixture@example.test', 'test-only', 'admin'),
         ($2, 'Synthetic User', 'user-fixture@example.test', 'test-only', 'user')`,
      [adminId, userId]
    );
    await pool.query(
      `INSERT INTO public.entries (id, user_id, year, month, date, type, amount)
       VALUES
         ($1, $2, 2026, 12, DATE '2026-12-01', $4, 100),
         ($3, $5, 2026, 12, DATE '2026-12-02', $4, 50)`,
      [adminEntryId, adminId, userEntryId, originalType, userId]
    );

    for (const file of MIGRATIONS) {
      if (!/^0(?:0[5-9]|10)_.*\.sql$/.test(file)) {
        throw new Error('Unexpected staged migration path');
      }
      const sql = await fs.readFile(path.join(STAGED_DIRECTORY, file), 'utf8');
      await pool.query(sql);
    }

    await pool.query(
      `INSERT INTO public.parishes (id, name, status)
       VALUES ($1, 'Synthetic Rehearsal Parish', 'active')`,
      [parishId]
    );
    await pool.query(
      `INSERT INTO public.users (id, name, email, password_hash, role, parish_id)
       VALUES ($1, 'Synthetic Platform Operator', 'operator-fixture@example.test', 'test-only', 'platform_operator', NULL)`,
      [operatorId]
    );
    await pool.query(
      `INSERT INTO public.tenant_user_parish_mapping
         (user_id, parish_id, mapped_by_user_id, approved_by_user_id, approved_at)
       VALUES
         ($1, $3, $4, $4, pg_catalog.now()),
         ($2, $3, $4, $4, pg_catalog.now())`,
      [adminId, userId, parishId, operatorId]
    );

    // 006-010 must run after the explicit, synthetic mapping is reviewed and loaded.
    for (const file of MIGRATIONS.slice(1)) {
      const sql = await fs.readFile(path.join(STAGED_DIRECTORY, file), 'utf8');
      await pool.query(sql);
    }

    const checks = await pool.query(
      `SELECT
         (SELECT COUNT(*)::int FROM public.users WHERE role IN ('admin','user') AND parish_id = $1) AS mapped_users,
         (SELECT COUNT(*)::int FROM public.entries WHERE parish_id = $1) AS mapped_entries,
         (SELECT COUNT(*)::int FROM public.mass_types WHERE parish_id = $1 AND is_default = TRUE) AS default_types,
         (SELECT COUNT(*)::int FROM public.entries WHERE type = $2 AND mass_type_id IS NULL) AS preserved_history,
         (SELECT COUNT(*)::int FROM public.staged_migration_completions
           WHERE migration_key = ANY($3::varchar[])) AS completed_migrations`,
      [parishId, originalType, MIGRATIONS.map((name) => name.replace(/\.sql$/, ''))]
    );
    const result = checks.rows[0];
    if (
      result.mapped_users !== 2 ||
      result.mapped_entries !== 2 ||
      result.default_types !== 8 ||
      result.preserved_history !== 2 ||
      result.completed_migrations !== 6
    ) {
      throw new Error('Staged migration postconditions did not match the synthetic fixture');
    }

    process.stdout.write(
      'PostgreSQL 15+ staged migrations 005-010 passed on disposable synthetic data.\n' +
      'Verified: 2 explicit user mappings, 2 entry parish links, 8 default Mass Types, ' +
      'historical type text preserved, and all 6 completion markers. Migration 011 was not run.\n'
    );
  } finally {
    if (pool) await closePool();
  }
}

main().catch((error) => {
  // Do not print connection strings, SQL parameters, or server error details in CI logs.
  process.stderr.write('[staged-migration-rehearsal] Failed: ' + String(error?.message ?? 'unknown error') + '\n');
  process.exitCode = 1;
});
