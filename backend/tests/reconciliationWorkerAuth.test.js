import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { describe, it } from 'node:test';
import jwt from 'jsonwebtoken';
import { createReconciliationWorkerAuth } from '../src/services/reconciliation-worker-auth.js';
import { signAccessToken } from '../src/utils/jwt.js';
import { createTestJwtConfig } from './helpers/testJwtConfig.js';

const config = createTestJwtConfig({ jwtSecret: null, jwtLegacyHs256Enabled: false });

async function runAuth({ row, claims = {}, rawHeaders, authorization, activeSessionId } = {}) {
  const subject = randomUUID();
  const sid = randomUUID();
  const token = signAccessToken({ id: subject, role: 'admin' }, config, sid);
  const queryCalls = [];
  const db = {
    async query(sql, params) {
      queryCalls.push({ sql, params });
      return { rows: row === undefined ? [{ id: subject, role: 'admin', parish_id: randomUUID(), parish_status: 'active', active_session_id: activeSessionId ?? sid }] : row ? [{ id: subject, ...row, active_session_id: activeSessionId ?? sid }] : [], rowCount: row === false ? 0 : 1 };
    },
  };
  const req = {
    headers: { authorization: authorization ?? `Bearer ${token}` },
    rawHeaders: rawHeaders ?? ['authorization', `Bearer ${token}`],
    body: claims,
  };
  let error;
  await createReconciliationWorkerAuth(config, db)(req, {}, (value) => { error = value; });
  return { req, error, queryCalls, subject, sid, token };
}

describe('reconciliation worker independent identity verification', () => {
  it('accepts a matching active session and derives actor from database identity', async () => {
    const outcome = await runAuth();
    assert.equal(outcome.error, undefined);
    assert.equal(outcome.req.auth.userId, outcome.subject);
    assert.equal(outcome.req.auth.role, 'admin');
    assert.equal(outcome.req.auth.sessionId, outcome.sid);
    assert.match(outcome.queryCalls[0].sql, /public\.refresh_tokens/);
    assert.match(outcome.queryCalls[0].sql, /public\.users/);
    assert.match(outcome.queryCalls[0].sql, /public\.parishes/);
    assert.match(outcome.queryCalls[0].sql, /rt\.revoked_at IS NULL AND rt\.expires_at > pg_catalog\.now\(\)/);
    assert.doesNotMatch(outcome.queryCalls[0].sql, /password_hash|token_hash/);
  });

  it('rejects revoked, expired, missing, rotated and mismatched sessions', async () => {
    const missing = await runAuth({ row: false });
    assert.equal(missing.error?.statusCode, 401);
    const rotated = await runAuth({ activeSessionId: randomUUID() });
    assert.equal(rotated.error?.statusCode, 401);
  });

  it('rejects a deleted user and inactive parish', async () => {
    const deleted = await runAuth({ row: false });
    assert.equal(deleted.error?.statusCode, 401);
    const inactiveParish = await runAuth({ row: { role: 'admin', parish_id: randomUUID(), parish_status: 'inactive' } });
    assert.equal(inactiveParish.error?.code, 'ACCOUNT_UNAVAILABLE');
  });

  it('uses current database role and parish instead of token or forged actor fields', async () => {
    const currentParish = randomUUID();
    const outcome = await runAuth({
      row: { role: 'user', parish_id: currentParish, parish_status: 'active' },
      claims: { actorId: randomUUID(), role: 'platform_operator', parishId: randomUUID() },
    });
    assert.equal(outcome.error, undefined);
    assert.deepEqual(outcome.req.auth, {
      userId: outcome.subject,
      role: 'user',
      parishId: currentParish,
      sessionId: outcome.sid,
    });
  });

  it('rejects inconsistent role and parish membership', async () => {
    const operatorWithParish = await runAuth({ row: { role: 'platform_operator', parish_id: randomUUID(), parish_status: 'active' } });
    assert.equal(operatorWithParish.error?.code, 'ACCOUNT_UNAVAILABLE');
    const memberWithoutParish = await runAuth({ row: { role: 'user', parish_id: null, parish_status: null } });
    assert.equal(memberWithoutParish.error?.code, 'ACCOUNT_UNAVAILABLE');
  });

  it('rejects duplicate or malformed bearer authorization headers', async () => {
    const duplicate = await runAuth({ rawHeaders: ['authorization', 'Bearer x.y.z', 'authorization', 'Bearer a.b.c'] });
    assert.equal(duplicate.error?.code, 'UNAUTHORIZED');
    const malformed = await runAuth({ authorization: 'Bearer token-without-jwt-segments' });
    assert.equal(malformed.error?.code, 'UNAUTHORIZED');
  });

  it('rejects a legacy HS256 token before issuing any database query', async () => {
    const legacyConfig = createTestJwtConfig();
    const token = jwt.sign({ sub: randomUUID() }, legacyConfig.jwtSecret, {
      algorithm: 'HS256', expiresIn: '15m', issuer: 'mass-register-api', audience: 'mass-register-client',
    });
    let queryCount = 0;
    const req = { headers: { authorization: `Bearer ${token}` }, rawHeaders: ['authorization', `Bearer ${token}`] };
    let error;
    await createReconciliationWorkerAuth(legacyConfig, { async query() { queryCount += 1; return { rows: [] }; } })(req, {}, (value) => { error = value; });
    assert.equal(error?.code, 'LEGACY_TOKEN_REAUTH_REQUIRED');
    assert.equal(queryCount, 0);
  });
});
