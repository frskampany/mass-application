import dotenv from 'dotenv';
import pg from 'pg';
dotenv.config();

const { Pool } = pg;
const url = process.env.DATABASE_URL;
if (!url) { console.error('DATABASE_URL not set'); process.exit(1); }

const parsed = new URL(url);
// Log only safe info — no credentials
console.log('[diag] host:', parsed.hostname);
console.log('[diag] sslmode:', parsed.searchParams.get('sslmode'));
console.log('[diag] channel_binding:', parsed.searchParams.get('channel_binding'));

// --- Test 1: current config (channel_binding=require in URL) ---
console.log('\n--- Test 1: current config (channel_binding=require in URL) ---');
const pool1 = new Pool({
  connectionString: url,
  ssl: { rejectUnauthorized: true, servername: parsed.hostname },
  connectionTimeoutMillis: 10000,
});
try {
  const t0 = Date.now();
  const client = await pool1.connect();
  const res = await client.query('SELECT NOW()');
  client.release();
  console.log('[Test1] CONNECTED in', Date.now() - t0, 'ms, server_time=', res.rows[0].now);
} catch (e) {
  console.error('[Test1] FAILED code=', e.code, 'msg=', e.message);
} finally {
  await pool1.end().catch(() => {});
}

// --- Test 2: without channel_binding in URL ---
console.log('\n--- Test 2: without channel_binding param in URL ---');
const url2 = new URL(url);
url2.searchParams.delete('channel_binding');
const pool2 = new Pool({
  connectionString: url2.toString(),
  ssl: { rejectUnauthorized: true, servername: parsed.hostname },
  connectionTimeoutMillis: 10000,
});
try {
  const t0 = Date.now();
  const client = await pool2.connect();
  const res = await client.query('SELECT NOW()');
  client.release();
  console.log('[Test2] CONNECTED in', Date.now() - t0, 'ms, server_time=', res.rows[0].now);
} catch (e) {
  console.error('[Test2] FAILED code=', e.code, 'msg=', e.message);
} finally {
  await pool2.end().catch(() => {});
}

// --- Test 3: with rotating socket (current pool impl), no channel_binding ---
console.log('\n--- Test 3: rotating socket + no channel_binding ---');
import dns from 'node:dns';
import net from 'node:net';

let dnsIndex = 0;
function roundRobinLookup(hostname, options, callback) {
  if (typeof options === 'function') { callback = options; options = {}; }
  dns.lookup(hostname, { ...options, all: true }, (err, addresses) => {
    if (err || !addresses || addresses.length === 0) return dns.lookup(hostname, options, callback);
    if (options.all) return callback(null, addresses);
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

const url3 = new URL(url);
url3.searchParams.delete('channel_binding');
const pool3 = new Pool({
  connectionString: url3.toString(),
  ssl: { rejectUnauthorized: true, servername: parsed.hostname },
  stream: createRotatingSocket,
  connectionTimeoutMillis: 10000,
  max: 2,
});
try {
  const t0 = Date.now();
  const client = await pool3.connect();
  const res = await client.query('SELECT NOW()');
  client.release();
  console.log('[Test3] CONNECTED in', Date.now() - t0, 'ms, server_time=', res.rows[0].now);
} catch (e) {
  console.error('[Test3] FAILED code=', e.code, 'msg=', e.message);
} finally {
  await pool3.end().catch(() => {});
}

console.log('\n[diag] done');
