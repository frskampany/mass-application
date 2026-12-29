import { createPrivateKey, createPublicKey, X509Certificate } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { isAbsolute } from 'node:path';
import net from 'node:net';
import { isPrivateOrLoopbackAddress, isValidDnsHostname, parsePort } from '../utils/privateNetwork.js';
import { EXPRESS_WORKER_CLIENT_ID } from '../utils/reconciliationConstants.js';

export { EXPRESS_WORKER_CLIENT_ID };

function required(raw, name) {
  const value = raw[name];
  if (typeof value !== 'string' || value.trim() === '') {
    throw new Error('Reconciliation worker configuration is incomplete');
  }
  return value.trim();
}

function readFile(path) {
  try {
    if (!isAbsolute(path)) throw new Error();
    return readFileSync(path);
  } catch {
    throw new Error('Reconciliation worker credential files could not be loaded');
  }
}

function parseByteLimit(value, fallback, name) {
  const limit = value === undefined || value === '' ? fallback : Number(value);
  if (!Number.isInteger(limit) || limit < 1024 || limit > 64 * 1024) {
    throw new Error(`${name} must be between 1024 and 65536 bytes`);
  }
  return limit;
}

export function readReconciliationWorkerPublicKeyRing(rawJson) {
  let entries;
  try {
    entries = JSON.parse(rawJson);
  } catch {
    throw new Error('Reconciliation worker key-ring configuration is invalid');
  }
  if (!entries || typeof entries !== 'object' || Array.isArray(entries)) {
    throw new Error('Reconciliation worker key-ring configuration is invalid');
  }
  const ring = Object.create(null);
  try {
    for (const [kid, filePath] of Object.entries(entries)) {
      if (!/^[A-Za-z0-9._-]{1,64}$/.test(kid) || typeof filePath !== 'string' || !filePath.trim() || !isAbsolute(filePath)) {
        throw new Error();
      }
      const pem = readFile(filePath).toString('utf8');
      const trimmedPem = pem.trim();
      const beginMarkers = trimmedPem.match(/-----BEGIN [A-Z ]+-----/g) ?? [];
      const endMarkers = trimmedPem.match(/-----END [A-Z ]+-----/g) ?? [];
      if (
        /-----BEGIN (?:RSA |ENCRYPTED )?PRIVATE KEY-----/.test(trimmedPem) ||
        beginMarkers.length !== 1 || beginMarkers[0] !== '-----BEGIN PUBLIC KEY-----' ||
        endMarkers.length !== 1 || endMarkers[0] !== '-----END PUBLIC KEY-----' ||
        !/^-----BEGIN PUBLIC KEY-----\\r?\\n[A-Za-z0-9+/=\\r\\n]+-----END PUBLIC KEY-----$/.test(trimmedPem)
      ) {
        throw new Error();
      }
      const key = createPublicKey({ key: trimmedPem, format: 'pem', type: 'spki' });
      if (key.asymmetricKeyType !== 'rsa' || (key.asymmetricKeyDetails?.modulusLength ?? 0) < 3072) {
        throw new Error();
      }
      ring[kid] = key.export({ type: 'spki', format: 'pem' }).toString();
    }
  } catch {
    throw new Error('Reconciliation worker public-key ring is invalid');
  }
  if (Object.keys(ring).length === 0) throw new Error('Reconciliation worker public-key ring is empty');
  return Object.freeze(ring);
}

function assertKeyMatchesCertificate(keyPem, certPem) {
  try {
    const privateKey = createPrivateKey(keyPem);
    const certificate = new X509Certificate(certPem);
    const privatePublicKey = createPublicKey(privateKey).export({ type: 'spki', format: 'der' });
    const certificatePublicKey = certificate.publicKey.export({ type: 'spki', format: 'der' });
    if (!privatePublicKey.equals(certificatePublicKey)) throw new Error();
    return certificate;
  } catch {
    throw new Error('Reconciliation worker TLS key and certificate are invalid');
  }
}

export function loadReconciliationWorkerConfig(raw = process.env) {
  const bindHost = required(raw, 'RECONCILIATION_WORKER_BIND_HOST');
  const tlsServerName = required(raw, 'RECONCILIATION_WORKER_TLS_SERVER_NAME');
  const isIp = net.isIP(tlsServerName) !== 0;
  if (isIp ? !isPrivateOrLoopbackAddress(tlsServerName) : !isValidDnsHostname(tlsServerName)) {
    throw new Error('Reconciliation worker TLS server name must be a valid private IP or DNS hostname');
  }
  if (bindHost !== '0.0.0.0' && !isPrivateOrLoopbackAddress(bindHost)) {
    throw new Error('Reconciliation worker must bind to 0.0.0.0 or a loopback/private IP address');
  }
  const tlsKey = readFile(required(raw, 'RECONCILIATION_WORKER_TLS_KEY_FILE'));
  const tlsCert = readFile(required(raw, 'RECONCILIATION_WORKER_TLS_CERT_FILE'));
  const clientCa = readFile(required(raw, 'RECONCILIATION_WORKER_CLIENT_CA_FILE'));
  const certificate = assertKeyMatchesCertificate(tlsKey, tlsCert);
  const hasExpectedSanType = isIp
    ? /(?:^|,\\s*)IP Address:[^,]+/.test(certificate.subjectAltName ?? '')
    : /(?:^|,\\s*)DNS:[^,]+/.test(certificate.subjectAltName ?? '');
  const certificateMatches = hasExpectedSanType && (isIp
    ? certificate.checkIP(tlsServerName)
    : certificate.checkHost(tlsServerName));
  if (!certificateMatches) {
    throw new Error('Reconciliation worker certificate must match RECONCILIATION_WORKER_TLS_SERVER_NAME');
  }

  const rawTolerance = raw.JWT_CLOCK_TOLERANCE_SECONDS === undefined || raw.JWT_CLOCK_TOLERANCE_SECONDS === ''
    ? 30
    : Number(raw.JWT_CLOCK_TOLERANCE_SECONDS);
  if (!Number.isInteger(rawTolerance) || rawTolerance < 0 || rawTolerance > 120) {
    throw new Error('JWT clock tolerance configuration is invalid');
  }
  const workerConfig = Object.freeze({
    bindHost,
    tlsServerName,
    port: parsePort(raw.RECONCILIATION_WORKER_PORT, 5443),
    tlsKey,
    tlsCert,
    clientCa,
    expectedClientIdentity: EXPRESS_WORKER_CLIENT_ID,
    databaseUrl: required(raw, 'RECONCILIATION_WORKER_DATABASE_URL'),
    databaseCaFile: raw.RECONCILIATION_WORKER_DATABASE_CA_FILE?.trim() || null,
    jwtPublicKeys: readReconciliationWorkerPublicKeyRing(required(raw, 'RECONCILIATION_JWT_PUBLIC_KEY_FILES')),
    jwtClockToleranceSeconds: rawTolerance,
    bodyLimitBytes: parseByteLimit(raw.RECONCILIATION_WORKER_REQUEST_LIMIT_BYTES, 64 * 1024, 'Worker request limit'),
  });
  return workerConfig;
}
