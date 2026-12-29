import assert from 'node:assert/strict';
import { generateKeyPairSync } from 'node:crypto';
import { EventEmitter } from 'node:events';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, it } from 'node:test';
import { buildWorkerTlsOptions, hasExpectedExpressClientIdentity } from '../src/reconciliation-worker.js';
import { checkWorkerServerIdentity, requestWorkerHealth } from '../src/services/reconciliation-worker-client.js';
import { EXPRESS_WORKER_CLIENT_ID } from '../src/utils/reconciliationConstants.js';
import { loadReconciliationWorkerConfig, readReconciliationWorkerPublicKeyRing } from '../src/config/reconciliation-worker.js';
import { initReconciliationPool } from '../src/config/reconciliation-database.js';
import { createPrivateDnsLookup, isPrivateOrLoopbackAddress, isValidDnsHostname } from '../src/utils/privateNetwork.js';

const config = {
  host: '127.0.0.1',
  port: 5443,
  cert: Buffer.from('test-client-certificate'),
  key: Buffer.from('test-client-key'),
  ca: Buffer.from('test-ca'),
  timeoutMs: 100,
};
const bearer = 'Bearer header.payload.signature';

function fakeResponseRequest(statusCode, body) {
  let capturedOptions;
  const request = new EventEmitter();
  request.destroy = () => {};
  request.end = () => {
    const response = new EventEmitter();
    response.statusCode = statusCode;
    response.destroy = () => {};
    queueMicrotask(() => {
      capturedOptions.callback(response);
      response.emit('data', Buffer.from(JSON.stringify(body)));
      response.emit('end');
    });
  };
  const requestImpl = (options, callback) => {
    capturedOptions = { ...options, callback };
    return request;
  };
  return { request, requestImpl, getOptions: () => capturedOptions };
}

describe('reconciliation worker private transport boundary', () => {
  it('allows loopback and private ranges but excludes link-local targets', () => {
    assert.equal(isPrivateOrLoopbackAddress('127.0.0.1'), true);
    assert.equal(isPrivateOrLoopbackAddress('10.2.3.4'), true);
    assert.equal(isPrivateOrLoopbackAddress('172.16.2.3'), true);
    assert.equal(isPrivateOrLoopbackAddress('192.168.1.20'), true);
    assert.equal(isPrivateOrLoopbackAddress('169.254.169.254'), false);
    assert.equal(isPrivateOrLoopbackAddress('fe80::1'), false);
    assert.equal(isPrivateOrLoopbackAddress('8.8.8.8'), false);
  });

  it('configures server mTLS to require and validate client certificates', () => {
    const options = buildWorkerTlsOptions({ tlsKey: 'key', tlsCert: 'cert', clientCa: 'ca' });
    assert.equal(options.requestCert, true);
    assert.equal(options.rejectUnauthorized, true);
    assert.equal(options.minVersion, 'TLSv1.2');
  });

  it('accepts only a TLS-authorized peer with the exact Express URI identity', () => {
    assert.equal(hasExpectedExpressClientIdentity({
      authorized: true,
      getPeerCertificate: () => ({ raw: Buffer.from('cert'), subjectaltname: `URI:${EXPRESS_WORKER_CLIENT_ID}` }),
    }, EXPRESS_WORKER_CLIENT_ID), true);
    assert.equal(hasExpectedExpressClientIdentity({
      authorized: false,
      getPeerCertificate: () => ({ raw: Buffer.from('cert'), subjectaltname: `URI:${EXPRESS_WORKER_CLIENT_ID}` }),
    }, EXPRESS_WORKER_CLIENT_ID), false);
    assert.equal(hasExpectedExpressClientIdentity({
      authorized: true,
      getPeerCertificate: () => ({ raw: Buffer.from('cert'), subjectaltname: 'URI:urn:other-service' }),
    }, EXPRESS_WORKER_CLIENT_ID), false);
  });

  it('pins TLS verification and forwards only the original bearer and safe headers', async () => {
    const fake = fakeResponseRequest(200, { success: true, status: 'ready' });
    const response = await requestWorkerHealth(config, bearer, { requestImpl: fake.requestImpl });
    const options = fake.getOptions();
    assert.equal(response.status, 200);
    assert.equal(options.rejectUnauthorized, true);
    assert.equal(options.minVersion, 'TLSv1.2');
    assert.equal(options.ca, config.ca);
    assert.equal(options.checkServerIdentity, checkWorkerServerIdentity);
    assert.equal(options.headers.authorization, bearer);
    assert.equal(options.headers['x-actor-id'], undefined);
    assert.equal(options.headers.role, undefined);
    assert.equal(options.headers.parish, undefined);
    assert.equal(options.path, '/health');
  });

  it('uses the private DNS lookup and hostname SNI for the worker TLS connection', async () => {
    const lookup = () => {};
    const fake = fakeResponseRequest(200, { success: true, status: 'ready' });
    await requestWorkerHealth({ ...config, host: 'worker.internal', lookup }, bearer, { requestImpl: fake.requestImpl });
    const options = fake.getOptions();
    assert.equal(options.lookup, lookup);
    assert.equal(options.servername, 'worker.internal');
    assert.equal(options.rejectUnauthorized, true);
  });

  it('rejects a worker certificate whose IP SAN does not match the configured target', () => {
    assert.equal(checkWorkerServerIdentity('127.0.0.1', { subjectaltname: 'IP Address:127.0.0.1' }), undefined);
    assert.ok(checkWorkerServerIdentity('127.0.0.1', { subjectaltname: 'IP Address:127.0.0.2' }) instanceof Error);
  });

  it('does not retry and sanitizes worker-unavailable failures', async () => {
    let calls = 0;
    const requestImpl = () => {
      calls += 1;
      const request = new EventEmitter();
      request.end = () => queueMicrotask(() => request.emit('error', new Error('private transport detail')));
      request.destroy = () => {};
      return request;
    };
    await assert.rejects(requestWorkerHealth(config, bearer, { requestImpl }), (error) => {
      assert.equal(error.code, 'WORKER_UNAVAILABLE');
      assert.doesNotMatch(error.message, /private transport detail|Bearer/);
      return true;
    });
    assert.equal(calls, 1);
  });

  it('rejects oversized or invalid worker responses without exposing body content', async () => {
    const overLimit = fakeResponseRequest(200, 'x'.repeat(70 * 1024));
    await assert.rejects(requestWorkerHealth(config, bearer, { requestImpl: overLimit.requestImpl }), { code: 'WORKER_INVALID_RESPONSE' });
  });

  it('bounds requests and rejects requests without one bearer token', async () => {
    await assert.rejects(requestWorkerHealth({ ...config, timeoutMs: 5 }, bearer, {
      requestImpl: () => Object.assign(new EventEmitter(), { end() {}, destroy() {} }),
    }), { code: 'WORKER_TIMEOUT' });
    await assert.rejects(requestWorkerHealth(config, 'Bearer invalid'), { code: 'UNAUTHORIZED' });
  });

  it('fails closed when worker identity or dedicated database configuration is missing', () => {
    assert.throws(() => loadReconciliationWorkerConfig({}), /configuration is incomplete/);
    assert.throws(() => initReconciliationPool({}), /Dedicated reconciliation database configuration is required/);
  });

  it('accepts only one SPKI public-key PEM and rejects private or combined PEM material', () => {
    const directory = mkdtempSync(join(tmpdir(), 'mass-register-public-key-'));
    try {
      const pair = generateKeyPairSync('rsa', { modulusLength: 3072 });
      const publicPem = pair.publicKey.export({ type: 'spki', format: 'pem' }).toString();
      const privatePem = pair.privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
      const onePublic = join(directory, 'one-public.pem');
      const privateAndPublic = join(directory, 'private-and-public.pem');
      const twoPublic = join(directory, 'two-public.pem');
      const trailingText = join(directory, 'trailing-text.pem');
      writeFileSync(onePublic, publicPem, { mode: 0o600 });
      writeFileSync(privateAndPublic, `${privatePem}\n${publicPem}`, { mode: 0o600 });
      writeFileSync(twoPublic, `${publicPem}\n${publicPem}`, { mode: 0o600 });
      writeFileSync(trailingText, `${publicPem}\nunexpected`, { mode: 0o600 });

      const ring = readReconciliationWorkerPublicKeyRing(JSON.stringify({ 'key-1': onePublic }));
      assert.deepEqual(Object.keys(ring), ['key-1']);
      assert.throws(() => readReconciliationWorkerPublicKeyRing(JSON.stringify({ 'key-1': privateAndPublic })));
      assert.throws(() => readReconciliationWorkerPublicKeyRing(JSON.stringify({ 'key-1': twoPublic })));
      assert.throws(() => readReconciliationWorkerPublicKeyRing(JSON.stringify({ 'key-1': trailingText })));
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  });
});


describe('reconciliation worker private DNS policy', () => {
  it('accepts DNS hostnames but not malformed, IP-literal, or URL inputs', () => {
    assert.equal(isValidDnsHostname('worker.internal'), true);
    assert.equal(isValidDnsHostname('worker-1.render.internal'), true);
    assert.equal(isValidDnsHostname('https://worker.internal'), false);
    assert.equal(isValidDnsHostname('worker..internal'), false);
    assert.equal(isValidDnsHostname('8.8.8.8'), false);
  });

  it('returns only validated private DNS answers and preserves all-address lookup mode', async () => {
    const resolver = (_host, _options, callback) => callback(null, [
      { address: '10.20.0.4', family: 4 },
      { address: 'fd00::4', family: 6 },
    ]);
    const lookup = createPrivateDnsLookup('worker.internal', resolver);
    const records = await new Promise((resolve, reject) => lookup('worker.internal', { all: true }, (error, value) => error ? reject(error) : resolve(value)));
    assert.deepEqual(records.map((record) => record.address), ['10.20.0.4', 'fd00::4']);
    const first = await new Promise((resolve, reject) => lookup('worker.internal', {}, (error, address, family) => error ? reject(error) : resolve({ address, family })));
    assert.deepEqual(first, { address: '10.20.0.4', family: 4 });
  });

  it('rejects public, mixed, empty, failed, and mismatched-host DNS answers', async () => {
    const cases = [
      (_host, _options, callback) => callback(null, [{ address: '8.8.8.8', family: 4 }]),
      (_host, _options, callback) => callback(null, [
        { address: '10.20.0.4', family: 4 },
        { address: '169.254.169.254', family: 4 },
      ]),
      (_host, _options, callback) => callback(null, []),
      (_host, _options, callback) => callback(new Error('resolver unavailable')),
    ];
    for (const resolver of cases) {
      const lookup = createPrivateDnsLookup('worker.internal', resolver);
      await assert.rejects(new Promise((resolve, reject) => lookup('worker.internal', {}, (error, value) => error ? reject(error) : resolve(value))), { code: 'EACCES' });
    }
    const lookup = createPrivateDnsLookup('worker.internal', cases[0]);
    await assert.rejects(new Promise((resolve, reject) => lookup('other.internal', {}, (error, value) => error ? reject(error) : resolve(value))), { code: 'EACCES' });
  });

  it('uses the DNS hostname for TLS certificate verification', () => {
    assert.equal(checkWorkerServerIdentity('worker.internal', { subjectaltname: 'DNS:worker.internal' }), undefined);
    assert.ok(checkWorkerServerIdentity('worker.internal', { subjectaltname: 'DNS:other.internal' }) instanceof Error);
  });
});
