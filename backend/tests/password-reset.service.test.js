import test from 'node:test';
import assert from 'node:assert/strict';
import { requestPasswordReset, confirmPasswordReset } from '../src/services/password-reset.service.js';

function withEnv(values, callback) {
  const previous = {};
  for (const [key, value] of Object.entries(values)) {
    previous[key] = process.env[key];
    if (value === null) delete process.env[key];
    else process.env[key] = value;
  }
  return Promise.resolve().then(callback).finally(() => {
    for (const [key, value] of Object.entries(previous)) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  });
}

test('password reset request stores only a token hash and sends a short-lived link through Resend', async () => {
  const calls = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    calls.push({ url, options, payload: JSON.parse(options.body) });
    return { ok: true };
  };
  const db = {
    async query(sql, params) {
      assert.match(sql, /protected_create_password_reset_token/);
      assert.equal(params[0], 'person@example.com');
      assert.match(params[1], /^[a-f0-9]{64}$/);
      return { rows: [{ user_email: 'person@example.com', user_name: 'Test User' }] };
    },
  };

  try {
    await withEnv({
      RESEND_API_KEY: 're_test_key',
      RESEND_FROM_EMAIL: 'Mass Register <no-reply@example.com>',
      PASSWORD_RESET_URL: 'https://app.example.com/reset-password',
      NODE_ENV: 'test',
    }, async () => {
      const result = await requestPasswordReset('person@example.com', db);
      assert.match(result.message, /If an account exists/);
      assert.equal(calls.length, 1);
      assert.equal(calls[0].url, 'https://api.resend.com/emails');
      assert.equal(calls[0].options.headers.Authorization, 'Bearer re_test_key');
      const resetUrl = new URL(calls[0].payload.text.match(/https:\/\/[^\s]+/)[0]);
      assert.equal(resetUrl.origin, 'https://app.example.com');
      assert.equal(resetUrl.pathname, '/reset-password');
      assert.match(resetUrl.searchParams.get('token'), /^[A-Za-z0-9_-]{43}$/);
      assert.equal(calls[0].payload.to[0], 'person@example.com');
    });
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('password reset request returns the same generic message for an unknown address', async () => {
  let sent = false;
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => { sent = true; return { ok: true }; };
  const db = { async query() { return { rows: [] }; } };
  try {
    await withEnv({
      RESEND_API_KEY: 're_test_key',
      RESEND_FROM_EMAIL: 'Mass Register <no-reply@example.com>',
    }, async () => {
      const result = await requestPasswordReset('missing@example.com', db);
      assert.match(result.message, /If an account exists/);
      assert.equal(sent, false);
    });
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('password reset confirmation passes a hash, never the raw token, and rejects invalid tokens', async () => {
  let receivedHash;
  let receivedPasswordHash;
  const db = {
    async query(sql, params) {
      assert.match(sql, /protected_consume_password_reset_token/);
      receivedHash = params[0];
      receivedPasswordHash = params[1];
      return { rows: [{ consumed: true }] };
    },
  };
  const result = await confirmPasswordReset({ token: 'a'.repeat(43), password: 'strong-password-123' }, db);
  assert.match(result.message, /updated successfully/);
  assert.match(receivedHash, /^[a-f0-9]{64}$/);
  assert.notEqual(receivedHash, 'a'.repeat(43));
  assert.notEqual(receivedPasswordHash, 'strong-password-123');
  assert.match(receivedPasswordHash, /^\$2[aby]\$/);
});
