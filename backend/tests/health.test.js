import assert from 'node:assert/strict';
import { after, before, describe, it } from 'node:test';
import { createApp } from '../src/app.js';

describe('Health and error-handling endpoints', () => {
  let server;
  let baseUrl;

  before(async () => {
    const app = createApp({
      nodeEnv: 'test',
      frontendUrls: ['https://allowed.example.com'],
    });

    await new Promise((resolve) => {
      server = app.listen(0, '127.0.0.1', () => {
        const address = server.address();
        baseUrl = `http://127.0.0.1:${address.port}`;
        resolve();
      });
    });
  });

  after(async () => {
    if (server) {
      await new Promise((resolve) => server.close(resolve));
    }
  });

  it('GET /api/health returns 200 with server status, version, db status, and timestamp', async () => {
    const res = await fetch(`${baseUrl}/api/health`);
    const body = await res.json();

    assert.equal(res.status, 200);
    assert.equal(body.status, 'ok');
    assert.equal(body.version, '2.0.0');
    assert.equal(body.environment, 'test');
    assert.equal(body.database.status, 'not_configured');
    assert.equal(body.database.connected, false);
    assert.ok(!Number.isNaN(Date.parse(body.timestamp)));
    assert.equal(res.headers.get('x-powered-by'), null);
    assert.equal(res.headers.get('x-content-type-options'), 'nosniff');
  });

  it('GET /api/health/db returns 503 safely when PostgreSQL is not configured', async () => {
    const res = await fetch(`${baseUrl}/api/health/db`);
    const body = await res.json();

    assert.equal(res.status, 503);
    assert.equal(body.status, 'unavailable');
    assert.equal(body.database.configured, false);
    assert.equal(body.database.connected, false);
    assert.equal(body.database.status, 'not_configured');
    assert.equal(body.stack, undefined);
  });

  it('returns 404 JSON for unknown routes', async () => {
    const res = await fetch(`${baseUrl}/api/does-not-exist`);
    const body = await res.json();

    assert.equal(res.status, 404);
    assert.equal(body.success, false);
    assert.equal(body.error.code, 'NOT_FOUND');
  });

  it('returns 400 JSON for malformed JSON payloads', async () => {
    const res = await fetch(`${baseUrl}/api/health`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: '{"broken": ',
    });
    const body = await res.json();

    assert.equal(res.status, 400);
    assert.equal(body.success, false);
    assert.equal(body.error.code, 'INVALID_JSON');
  });

  it('rejects disallowed CORS origins with 403', async () => {
    const res = await fetch(`${baseUrl}/api/health`, {
      headers: { Origin: 'https://evil.example.com' },
    });
    const body = await res.json();

    assert.equal(res.status, 403);
    assert.equal(body.success, false);
    assert.equal(body.error.code, 'CORS_FORBIDDEN');
  });
});
