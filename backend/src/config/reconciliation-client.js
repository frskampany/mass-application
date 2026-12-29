import { createPrivateKey, createPublicKey, X509Certificate } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { isAbsolute } from 'node:path';
import net from 'node:net';
import { createPrivateDnsLookup, isPrivateOrLoopbackAddress, isValidDnsHostname, parsePort } from '../utils/privateNetwork.js';
import { EXPRESS_WORKER_CLIENT_ID } from '../utils/reconciliationConstants.js';

function required(raw, name) {
  const value = raw[name];
  if (typeof value !== 'string' || value.trim() === '') {
    throw new Error('Reconciliation worker client configuration is incomplete');
  }
  return value.trim();
}

function readFile(path) {
  try {
    if (!isAbsolute(path)) throw new Error();
    return readFileSync(path);
  } catch {
    throw new Error('Reconciliation worker client credential files could not be loaded');
  }
}

function parseByteLimit(value, fallback, name) {
  const limit = value === undefined || value === '' ? fallback : Number(value);
  if (!Number.isInteger(limit) || limit < 1024 || limit > 64 * 1024) {
    throw new Error(`${name} must be between 1024 and 65536 bytes`);
  }
  return limit;
}

export function loadReconciliationClientConfig(raw = process.env) {
  const host = required(raw, 'RECONCILIATION_WORKER_HOST');
  const isIp = net.isIP(host) !== 0;
  if (isIp ? !isPrivateOrLoopbackAddress(host) : !isValidDnsHostname(host)) {
    throw new Error('Reconciliation worker client must target a valid private IP or DNS hostname');
  }
  const cert = readFile(required(raw, 'RECONCILIATION_WORKER_CLIENT_CERT_FILE'));
  const key = readFile(required(raw, 'RECONCILIATION_WORKER_CLIENT_KEY_FILE'));
  const ca = readFile(required(raw, 'RECONCILIATION_WORKER_SERVER_CA_FILE'));
  try {
    const x509 = new X509Certificate(cert);
    const privateKey = createPrivateKey(key);
    const certKey = x509.publicKey.export({ type: 'spki', format: 'der' });
    const privatePublicKey = createPublicKey(privateKey).export({ type: 'spki', format: 'der' });
    if (!certKey.equals(privatePublicKey)) throw new Error();
    if (!x509.subjectAltName?.split(/,\\s*/).includes(`URI:${EXPRESS_WORKER_CLIENT_ID}`)) throw new Error();
  } catch {
    throw new Error('Reconciliation worker client certificate identity is invalid');
  }
  return Object.freeze({
    host,
    port: parsePort(raw.RECONCILIATION_WORKER_PORT, 5443),
    cert,
    key,
    ca,
    lookup: isIp ? undefined : createPrivateDnsLookup(host),
    timeoutMs: 8_000,
    requestLimitBytes: parseByteLimit(raw.RECONCILIATION_WORKER_REQUEST_LIMIT_BYTES, 64 * 1024, 'Worker request limit'),
    responseLimitBytes: parseByteLimit(raw.RECONCILIATION_WORKER_RESPONSE_LIMIT_BYTES, 64 * 1024, 'Worker response limit'),
  });
}
