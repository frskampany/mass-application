import readline from 'node:readline';
import { stdin as input, stdout as output } from 'node:process';
import bcrypt from 'bcryptjs';
import { z } from 'zod';
import parseConnectionString from 'pg-connection-string';
import { loadEnv } from '../src/config/env.js';
import { closePool, getPool, initPool } from '../src/config/database.js';
import { assertTenantSchema } from '../src/utils/tenantSchema.js';

const bootstrapSchema = z.object({
  name: z.string().trim().min(1).max(150),
  email: z.string().trim().toLowerCase().email().max(255),
  password: z.string().min(8).max(128),
});

function confirmFlagsPresent(argv) {
  if (!argv.includes('--confirm-first-platform-operator')) {
    throw new Error('Explicit first-operator confirmation is required');
  }
}

function getDatabaseTarget(databaseUrl) {
  let parsedUrl;
  let options;
  try {
    parsedUrl = new URL(databaseUrl);
    options = parseConnectionString(databaseUrl);
  } catch {
    throw new Error('Database target is invalid');
  }
  const targetOverrideParameters = new Set([
    'host', 'hostaddr', 'port', 'dbname', 'database', 'user', 'username', 'password',
    'options', 'service', 'servicefile', 'target_session_attrs', 'load_balance_hosts',
  ]);
  if (
    !['postgres:', 'postgresql:'].includes(parsedUrl.protocol) ||
    parsedUrl.href !== databaseUrl ||
    parsedUrl.hash !== '' ||
    [...parsedUrl.searchParams.keys()].some((key) => targetOverrideParameters.has(key.toLowerCase()))
  ) {
    throw new Error('Database target is ambiguous or unsupported');
  }

  const hostValue = options.host;
  const username = options.user;
  const password = options.password;
  const database = options.database;
  const host = typeof hostValue === 'string' ? hostValue.trim() : '';
  const normalizedUrlHost = parsedUrl.hostname.replace(/^\[|\]$/g, '').toLowerCase();
  const normalizedHost = host.replace(/^\[|\]$/g, '').toLowerCase();
  const urlPort = parsedUrl.port ? Number(parsedUrl.port) : 5432;
  const parsedPort = options.port ? Number(options.port) : urlPort;
  const port = String(parsedPort);
  let urlUsername;
  let urlDatabase;
  try {
    urlUsername = decodeURIComponent(parsedUrl.username);
    urlDatabase = decodeURIComponent(parsedUrl.pathname.slice(1));
  } catch {
    throw new Error('Database target is malformed');
  }
  if (
    !host || host.includes(',') || /\s/.test(host) ||
    !normalizedUrlHost || normalizedHost !== normalizedUrlHost ||
    typeof username !== 'string' || username.length === 0 || username !== urlUsername ||
    typeof password !== 'string' || password.length === 0 ||
    typeof database !== 'string' || database.length === 0 || database !== urlDatabase ||
    !Number.isInteger(parsedPort) || parsedPort < 1 || parsedPort > 65535 ||
    (parsedUrl.port && parsedPort !== urlPort)
  ) {
    throw new Error('Database target is incomplete or ambiguous');
  }

  const displayHost = normalizedHost.includes(':') ? `[${normalizedHost}]` : normalizedHost;
  const identity = `${displayHost}:${port}/${database}`;
  // Loopback describes only the URL's first hop. It does not prove the server
  // behind a port-forward or proxy is a development database.
  const loopbackHosts = new Set(['localhost', '127.0.0.1', '::1']);
  return {
    identity,
    classification: loopbackHosts.has(normalizedHost) ? 'loopback-endpoint' : 'remote-endpoint',
  };
}

function ask(prompt) {
  const rl = readline.createInterface({ input, output });
  return rl.question(prompt).finally(() => rl.close());
}

function askHidden(prompt) {
  if (!input.isTTY || typeof input.setRawMode !== 'function') {
    return Promise.reject(new Error('A secure interactive terminal is required'));
  }
  return new Promise((resolve, reject) => {
    readline.emitKeypressEvents(input);
    input.setRawMode(true);
    output.write(prompt);
    let value = '';
    const finish = (error) => {
      input.off('keypress', onKeypress);
      input.setRawMode(false);
      output.write('\n');
      if (error) reject(error);
      else resolve(value);
    };
    const onKeypress = (character, key = {}) => {
      if (key.ctrl && key.name === 'c') return finish(new Error('Input cancelled'));
      if (key.name === 'return' || key.name === 'enter') return finish();
      if (key.name === 'backspace') {
        value = value.slice(0, -1);
        return;
      }
      if (character && !key.ctrl && !key.meta) value += character;
    };
    input.on('keypress', onKeypress);
  });
}

async function main() {
  const argv = process.argv.slice(2);
  confirmFlagsPresent(argv);
  const env = loadEnv();
  if (!env.databaseUrl) throw new Error('Database is not configured');
  const target = getDatabaseTarget(env.databaseUrl);
  if (!argv.includes(`--confirm-database-target=${target.identity}`)) {
    throw new Error('Exact database-target confirmation is required');
  }
  if (!argv.includes(`--confirm-production-risk-database-target=${target.identity}`)) {
    throw new Error('Target-specific production-risk acknowledgement is required for every bootstrap target');
  }
  if (target.classification === 'remote-endpoint') {
    if (!argv.includes(`--confirm-remote-database-target=${target.identity}`)) {
      throw new Error('Remote database bootstrap requires separate target approval');
    }
    if (!argv.includes(`--confirm-production-database-target=${target.identity}`)) {
      throw new Error('Remote database bootstrap requires separate production approval');
    }
  }

  const riskPhrase = `ACKNOWLEDGE PRODUCTION RISK ${target.identity}`;
  const riskAcknowledgement = await ask(
    `WARNING: This parsed endpoint may be a port-forward or proxy to production, even when it is loopback.\n` +
    `Type exactly "${riskPhrase}" to continue: `
  );
  if (riskAcknowledgement !== riskPhrase) {
    throw new Error('Production-risk acknowledgement did not match');
  }

  const raw = {
    name: await ask('Platform operator name: '),
    email: await ask('Platform operator email: '),
    password: await askHidden('Platform operator password (hidden): '),
  };
  const parsed = bootstrapSchema.safeParse(raw);
  if (!parsed.success) throw new Error('Bootstrap details are invalid');

  initPool(env.databaseUrl, env.nodeEnv);
  const pool = getPool();
  await assertTenantSchema(pool);
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query(
      `SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008)`
    );
    const markerTable = await client.query(
      `SELECT pg_catalog.to_regclass('public.staged_migration_completions') IS NOT NULL AS available`
    );
    if (markerTable.rows[0]?.available) {
      const stagedBoundary = await client.query(
        `SELECT 1 FROM public.staged_migration_completions
         WHERE migration_key = '011_historical_entry_mass_type_reconciliation'`
      );
      if (stagedBoundary.rowCount > 0) {
        throw new Error('Direct bootstrap is unavailable after migration 011');
      }
    }
    const existing = await client.query(
      `SELECT 1 FROM public.users WHERE role = 'platform_operator' LIMIT 1`
    );
    if (existing.rowCount > 0) {
      throw new Error('A platform operator already exists');
    }

    const passwordHash = await bcrypt.hash(parsed.data.password, 12);
    const created = await client.query(
      `INSERT INTO public.users (name, email, password_hash, role, parish_id)
       VALUES ($1, $2, $3, 'platform_operator', NULL)
       RETURNING id`,
      [parsed.data.name, parsed.data.email, passwordHash]
    );
    await client.query(
      `INSERT INTO public.audit_logs (user_id, action, details)
       VALUES ($1, 'platform_operator.bootstrapped', '{}'::jsonb)`,
      [created.rows[0].id]
    );
    const commitResult = await client.query('COMMIT');
    if (commitResult.command !== 'COMMIT') {
      throw new Error('Platform operator creation was not committed');
    }
    console.log('[platform-operator:bootstrap] Initial platform operator created.');
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    if (error?.code === '23505') {
      throw new Error('An account with that email already exists');
    }
    throw error;
  } finally {
    client.release();
    await closePool();
  }
}

main().catch(async () => {
  console.error('[platform-operator:bootstrap] Bootstrap failed; details withheld.');
  await closePool().catch(() => {});
  process.exitCode = 1;
});
