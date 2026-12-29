import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { describe, it } from 'node:test';
import jwt from 'jsonwebtoken';
import { authenticate } from '../src/middleware/auth.js';
import { JWT_AUDIENCE, JWT_ISSUER, signAccessToken } from '../src/utils/jwt.js';
import { createTestJwtConfig } from './helpers/testJwtConfig.js';

const config = createTestJwtConfig();

function makeDb({ active = true, activeSessionIds = null, role = 'admin', parishId = randomUUID(), parishStatus = 'active' } = {}) {
  const queries = [];
  return {
    queries,
    async query(sql, params = []) {
      queries.push({ sql, params });
      if (sql.includes('to_regclass')) {
        return { rows: [{ has_parishes: true, users_have_parish: true, entries_have_parish: true, has_invitations: true }] };
      }
      if (sql.includes('FROM public.users u')) {
        return { rows: [{
          id: params[0], email: 'person@example.test', role, parish_id: parishId,
          parish_name: 'Test Parish', parish_status: parishStatus,
          active_session_id: active && (!activeSessionIds || activeSessionIds.includes(params[1])) ? params[1] : null,
        }] };
      }
      throw new Error('Unexpected test query');
    },
  };
}

async function authenticateToken(token, db, authConfig = config) {
  const req = { headers: { authorization: `Bearer ${token}` } };
  let error;
  await authenticate(authConfig, { db })(req, {}, (value) => { error = value; });
  return { req, error };
}

describe('Express access-token session binding', () => {
  it('accepts an active matching session and uses current DB membership', async () => {
    const userId = randomUUID();
    const sid = randomUUID();
    const token = signAccessToken({ id: userId, role: 'user' }, config, sid);
    const db = makeDb({ role: 'admin' });
    const result = await authenticateToken(token, db);
    assert.equal(result.error, undefined);
    assert.equal(result.req.auth.userId, userId);
    assert.equal(result.req.auth.role, 'admin');
    assert.equal(db.queries[1].params[1], sid);
  });

  it('rejects revoked, rotated, expired or missing session rows', async () => {
    const token = signAccessToken({ id: randomUUID() }, config, randomUUID());
    const result = await authenticateToken(token, makeDb({ active: false }));
    assert.equal(result.error?.code, 'INVALID_TOKEN');
  });

  it('keeps independent device sessions separate by sid', async () => {
    const userId = randomUUID();
    const activeSid = randomUUID();
    const otherSid = randomUUID();
    const activeToken = signAccessToken({ id: userId }, config, activeSid);
    const otherToken = signAccessToken({ id: userId }, config, otherSid);
    const db = makeDb({ activeSessionIds: [activeSid] });
    assert.equal((await authenticateToken(activeToken, db)).error, undefined);
    assert.equal((await authenticateToken(otherToken, db)).error?.code, 'INVALID_TOKEN');
  });

  it('accepts pre-session HS256 tokens only in the configured normal-API transition', async () => {
    const userId = randomUUID();
    const legacy = jwt.sign({ sub: userId }, config.jwtSecret, {
      algorithm: 'HS256', expiresIn: '15m', issuer: JWT_ISSUER, audience: JWT_AUDIENCE,
    });
    assert.equal((await authenticateToken(legacy, makeDb())).error, undefined);
    const disabled = await authenticateToken(legacy, makeDb(), { ...config, jwtLegacyHs256Enabled: false });
    assert.equal(disabled.error?.code, 'INVALID_TOKEN');
  });

  it('rejects malformed or changed RS tokens without legacy fallback', async () => {
    const token = signAccessToken({ id: randomUUID() }, config, randomUUID());
    const [header, payload, signature] = token.split('.');
    const modified = `${header}.${Buffer.from(JSON.stringify({ sub: randomUUID() })).toString('base64url')}.${signature}`;
    assert.equal((await authenticateToken(modified, makeDb())).error?.code, 'INVALID_TOKEN');
    assert.ok(signature);
  });
});
