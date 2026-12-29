import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIRECTORY = path.dirname(fileURLToPath(import.meta.url));
const BACKEND_DIRECTORY = path.resolve(SCRIPT_DIRECTORY, '..');
const DATABASE_DIRECTORY = path.resolve(BACKEND_DIRECTORY, 'database');

function validateTestDatabaseUrl() {
  const testUrl = process.env.TEST_DATABASE_URL;
  const approvedUrl = process.env.APPROVED_TEST_DB_URL;
  if (!testUrl || !approvedUrl || testUrl !== approvedUrl) {
    throw new Error('Test database URL is missing or not approved');
  }

  let parsedUrl;
  try {
    if (
      /[\u0000-\u0020\u007f\\]/.test(testUrl) ||
      /%(?![0-9a-f]{2})/i.test(testUrl) ||
      testUrl.includes('?') ||
      testUrl.includes('#')
    ) {
      throw new Error('Ambiguous URL');
    }
    parsedUrl = new URL(testUrl);
  } catch {
    throw new Error('Test database URL is malformed');
  }

  if (
    parsedUrl.href !== testUrl ||
    !['postgres:', 'postgresql:'].includes(parsedUrl.protocol) ||
    parsedUrl.username !== 'mass_register_test_user' ||
    parsedUrl.password === '' ||
    parsedUrl.hostname !== '127.0.0.1' ||
    parsedUrl.port !== '5432' ||
    parsedUrl.pathname !== '/mass_register_test' ||
    parsedUrl.search !== '' ||
    parsedUrl.hash !== ''
  ) {
    throw new Error('Test database URL must target the approved local test database');
  }

  return testUrl;
}

function resolveWithin(rootDirectory, relativePath) {
  const root = path.resolve(rootDirectory);
  const resolved = path.resolve(root, relativePath);
  const relative = path.relative(root, resolved);
  if (
    !relative ||
    relative === '..' ||
    relative.startsWith(`..${path.sep}`) ||
    path.isAbsolute(relative)
  ) {
    throw new Error('Migration file path is outside the database directory');
  }
  return resolved;
}

function assertContained(rootDirectory, targetPath) {
  const relative = path.relative(rootDirectory, targetPath);
  if (
    !relative ||
    relative === '..' ||
    relative.startsWith(`..${path.sep}`) ||
    path.isAbsolute(relative)
  ) {
    throw new Error('Migration path is outside the database directory');
  }
}

async function readSafeSqlFile(rootDirectory, relativePath) {
  const rootRealPath = await fs.realpath(rootDirectory);
  const resolvedPath = resolveWithin(rootDirectory, relativePath);
  const realPath = await fs.realpath(resolvedPath);
  assertContained(rootRealPath, realPath);
  const fileStat = await fs.stat(realPath);
  if (!fileStat.isFile()) throw new Error('Migration path is not a file');
  return fs.readFile(realPath, 'utf8');
}

async function loadMigrationSql() {
  const backendRealPath = await fs.realpath(BACKEND_DIRECTORY);
  const databaseRealPath = await fs.realpath(DATABASE_DIRECTORY);
  assertContained(backendRealPath, databaseRealPath);
  const schemaSql = await readSafeSqlFile(databaseRealPath, 'schema.sql');
  const migrationsDirectory = resolveWithin(databaseRealPath, 'migrations');
  const migrationsRealPath = await fs.realpath(migrationsDirectory);
  assertContained(databaseRealPath, migrationsRealPath);

  const entries = await fs.readdir(migrationsRealPath, { withFileTypes: true });
  const sqlEntries = entries.filter((entry) => entry.name.endsWith('.sql'));
  for (const entry of sqlEntries) {
    if (!entry.isFile() || !/^\d+_[a-z0-9_-]+\.sql$/i.test(entry.name)) {
      throw new Error('Migration directory contains an invalid SQL file');
    }
  }

  sqlEntries.sort((left, right) =>
    left.name < right.name ? -1 : left.name > right.name ? 1 : 0
  );
  const migrations = [];
  for (const entry of sqlEntries) {
    const sql = await readSafeSqlFile(migrationsRealPath, entry.name);
    migrations.push({ name: entry.name, sql });
  }

  return [{ name: 'schema.sql', sql: schemaSql }, ...migrations];
}

async function main() {
  let databaseModule;
  let poolInitialized = false;
  let failed = false;

  try {
    const testDatabaseUrl = validateTestDatabaseUrl();
    const migrations = await loadMigrationSql();

    // Import the pool module only after validation succeeds.
    databaseModule = await import('../src/config/database.js');
    const pool = databaseModule.initPool(testDatabaseUrl, 'test');
    if (!pool) throw new Error('Test database pool initialization failed');
    poolInitialized = true;

    for (const migration of migrations) {
      await pool.query(migration.sql);
    }
  } catch {
    failed = true;
  } finally {
    if (poolInitialized) {
      try {
        await databaseModule.closePool();
      } catch {
        failed = true;
      }
    }
  }

  if (failed) {
    console.error('[db:migrate:test] Migration failed; details withheld.');
    process.exitCode = 1;
    return;
  }

  console.log('[db:migrate:test] Local test database migrations completed.');
}

await main();
