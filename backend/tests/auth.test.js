import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import jwt from 'jsonwebtoken';
import { after, beforeEach, describe, it } from 'node:test';
import express from 'express';
import { createApp } from '../src/app.js';
import { authenticate, authorize } from '../src/middleware/auth.js';
import { errorHandler } from '../src/middleware/errorHandler.js';
import { registerUser } from '../src/services/auth.service.js';
import { hashRefreshToken } from '../src/utils/jwt.js';
import { createTestJwtConfig } from './helpers/testJwtConfig.js';

const TEST_JWT_SECRET = 'test-jwt-secret-that-is-at-least-32-characters-long';

/**
 * In-memory transactional DB double that mirrors PostgreSQL constraints,
 * transaction rollback, and row-level locking for refresh_tokens.
 */
function createInMemoryAuthDb() {
  let users = [];
  let refreshTokens = [];
  let invitations = [];
  let auditLogs = [];
  const parish = { id: crypto.randomUUID(), name: 'Test Parish', status: 'active' };
  let txLock = Promise.resolve();
  let failNextRefreshInsert = false;

  function cloneState() {
    return {
      users: structuredClone(users),
      refreshTokens: structuredClone(refreshTokens),
      invitations: structuredClone(invitations),
      auditLogs: structuredClone(auditLogs),
    };
  }

  function restoreState(snapshot) {
    users = snapshot.users;
    refreshTokens = snapshot.refreshTokens;
    invitations = snapshot.invitations;
    auditLogs = snapshot.auditLogs;
  }

  async function executeQuery(sql, params = []) {
    const normalized = sql.replace(/\s+/g, ' ').trim().replace(/\bpublic\./g, '');

    // Protected identity functions are the only mutation interface used by the
    // current service. This double models their return contracts and transaction
    // effects without connecting to PostgreSQL.
    if (normalized.startsWith('SELECT pg_catalog.pg_advisory_xact_lock(')) {
      return { rows: [], rowCount: 1 };
    }
    if (normalized.startsWith('SELECT * FROM protected_redeem_registration_invitation(')) {
      const [tokenHash, name, rawEmail, passwordHash] = params;
      const email = String(rawEmail).trim().toLowerCase();
      const invitation = invitations.find((row) => row.token_hash === tokenHash);
      if (!invitation || invitation.used_at || invitation.revoked_at || new Date(invitation.expires_at) <= new Date() || parish.status !== 'active') {
        const error = new Error('Invitation is invalid or unavailable');
        error.code = 'P0101';
        throw error;
      }
      if (users.some((row) => row.email.toLowerCase() === email)) {
        const error = new Error('duplicate key value violates unique constraint');
        error.code = '23505';
        throw error;
      }
      const now = new Date().toISOString();
      const row = {
        id: crypto.randomUUID(), name, email, password_hash: passwordHash,
        role: invitation.intended_role, parish_id: invitation.parish_id,
        created_at: now, updated_at: now, invitation_id: invitation.id,
      };
      users.push(row);
      invitation.used_at = now;
      invitation.redeemed_user_id = row.id;
      return { rows: [{ ...row, parish_name: parish.name }], rowCount: 1 };
    }
    if (normalized.startsWith('SELECT * FROM protected_create_auth_session(')) {
      if (failNextRefreshInsert) {
        failNextRefreshInsert = false;
        throw new Error('Simulated refresh_tokens insert failure');
      }
      const [userId, tokenHash, expiresAt, userAgent] = params;
      const user = users.find((row) => row.id === userId);
      if (!user) return { rows: [], rowCount: 0 };
      const sessionId = crypto.randomUUID();
      refreshTokens.push({
        id: sessionId, user_id: userId, token_hash: tokenHash,
        expires_at: expiresAt instanceof Date ? expiresAt.toISOString() : expiresAt,
        revoked_at: null, replaced_by_hash: null, user_agent: userAgent ?? null,
        created_at: new Date().toISOString(),
      });
      return { rows: [{
        session_id: sessionId, user_id: user.id, name: user.name,
        email: user.email, role: user.role, parish_id: user.parish_id,
        parish_name: parish.name, created_at: user.created_at, updated_at: user.updated_at,
      }], rowCount: 1 };
    }
    if (normalized.startsWith('SELECT * FROM protected_rotate_auth_session(')) {
      const [oldHash, nextHash, expiresAt, userAgent] = params;
      const old = refreshTokens.find((row) => row.token_hash === oldHash);
      if (!old) return { rows: [{ status: 'not_found' }], rowCount: 1 };
      if (old.revoked_at) {
        for (const row of refreshTokens) {
          if (row.user_id === old.user_id && !row.revoked_at) row.revoked_at = new Date().toISOString();
        }
        return { rows: [{ status: 'revoked', user_id: old.user_id }], rowCount: 1 };
      }
      if (new Date(old.expires_at) <= new Date()) return { rows: [{ status: 'expired' }], rowCount: 1 };
      const user = users.find((row) => row.id === old.user_id);
      if (!user || (user.role !== 'platform_operator' && (user.parish_id !== parish.id || parish.status !== 'active'))) {
        return { rows: [{ status: 'unavailable' }], rowCount: 1 };
      }
      old.revoked_at = new Date().toISOString();
      old.replaced_by_hash = nextHash;
      const sessionId = crypto.randomUUID();
      refreshTokens.push({
        id: sessionId, user_id: user.id, token_hash: nextHash,
        expires_at: expiresAt instanceof Date ? expiresAt.toISOString() : expiresAt,
        revoked_at: null, replaced_by_hash: null, user_agent: userAgent ?? null,
        created_at: new Date().toISOString(),
      });
      return { rows: [{
        status: 'ok', session_id: sessionId, user_id: user.id, id: user.id,
        name: user.name, email: user.email, role: user.role,
        parish_id: user.parish_id, parish_name: parish.name,
        created_at: user.created_at, updated_at: user.updated_at,
      }], rowCount: 1 };
    }
    if (normalized.startsWith('SELECT protected_revoke_all_user_sessions(')) {
      const [actorId, sessionId, targetId] = params;
      const active = refreshTokens.find((row) => row.id === sessionId && row.user_id === actorId && !row.revoked_at && new Date(row.expires_at) > new Date());
      if (!active || actorId !== targetId) {
        const error = new Error('Active session authorization failed');
        error.code = '42501';
        throw error;
      }
      let revokedCount = 0;
      for (const row of refreshTokens) {
        if (row.user_id === targetId && !row.revoked_at) {
          row.revoked_at = new Date().toISOString();
          revokedCount += 1;
        }
      }
      return { rows: [{ protected_revoke_all_user_sessions: revokedCount }], rowCount: 1 };
    }
    if (normalized.startsWith('SELECT protected_revoke_auth_session_by_id(')) {
      const [userId, sessionId] = params;
      const row = refreshTokens.find((item) => item.id === sessionId && item.user_id === userId && !item.revoked_at && new Date(item.expires_at) > new Date());
      if (!row) return { rows: [], rowCount: 0 };
      row.revoked_at = new Date().toISOString();
      return { rows: [{ user_id: userId }], rowCount: 1 };
    }
    if (normalized.includes('FROM users u') && normalized.includes('LEFT JOIN refresh_tokens rt') && normalized.includes('WHERE u.id = $1')) {
      const [id, sessionId] = params;
      const found = users.find((u) => u.id === id);
      const active = refreshTokens.find((row) => row.id === sessionId && row.user_id === id && !row.revoked_at && new Date(row.expires_at) > new Date());
      return { rows: found ? [{ ...found, parish_name: parish.name, parish_status: parish.status, active_session_id: active?.id ?? null }] : [], rowCount: found ? 1 : 0 };
    }
    if (normalized.includes('FROM refresh_tokens rt INNER JOIN users u ON u.id = rt.user_id') && normalized.includes('WHERE rt.token_hash = $1')) {
      const [tokenHash] = params;
      const rt = refreshTokens.find((t) => t.token_hash === tokenHash);
      if (!rt) return { rows: [], rowCount: 0 };
      const u = users.find((user) => user.id === rt.user_id);
      if (!u) return { rows: [], rowCount: 0 };
      return { rows: [{ token_id: rt.id, user_id: rt.user_id, expires_at: rt.expires_at,
        revoked_at: rt.revoked_at, id: u.id, name: u.name, email: u.email, role: u.role,
        parish_id: u.parish_id, parish_name: parish.name, parish_status: parish.status,
        created_at: u.created_at, updated_at: u.updated_at }], rowCount: 1 };
    }
    if (normalized.startsWith('INSERT INTO audit_logs')) {
      const [userId, action, details] = params;
      auditLogs.push({ id: crypto.randomUUID(), user_id: userId, action, details });
      return { rows: [], rowCount: 1 };
    }

    if (normalized.startsWith('SELECT') && normalized.includes("to_regclass('parishes')")) {
      return { rows: [{ has_parishes: true, users_have_parish: true, entries_have_parish: true, has_invitations: true, has_mass_types: true, mass_types_have_parish: true, entries_have_mass_type_id: true, mass_types_have_is_default: true, has_entry_idempotency: true, has_parish_creation_idempotency: true }], rowCount: 1 };
    }
    if (normalized.includes('FROM users u') && normalized.includes('LEFT JOIN refresh_tokens rt') && normalized.includes('WHERE u.id = $1')) {
      const [id, sessionId] = params;
      const found = users.find((u) => u.id === id);
      const active = refreshTokens.find((row) => row.id === sessionId && row.user_id === id && !row.revoked_at && new Date(row.expires_at) > new Date());
      return { rows: found ? [{ ...found, parish_name: parish.name, parish_status: parish.status, active_session_id: active?.id ?? null }] : [], rowCount: found ? 1 : 0 };
    }

    if (normalized.includes('FROM users u') && normalized.includes('WHERE u.email = $1')) {
      const [email] = params;
      const found = users.find((u) => u.email === email);
      return { rows: found ? [{ ...found, parish_name: parish.name, parish_status: parish.status }] : [], rowCount: found ? 1 : 0 };
    }

    if (normalized.includes('FROM users u') && normalized.includes('WHERE u.id = $1')) {
      const [id] = params;
      const found = users.find((u) => u.id === id);
      return { rows: found ? [{ ...found, parish_name: parish.name, parish_status: parish.status }] : [], rowCount: found ? 1 : 0 };
    }

    if (normalized.startsWith('INSERT INTO audit_logs')) {
      const [userId, action, details] = params;
      auditLogs.push({ id: crypto.randomUUID(), user_id: userId, action, details });
      return { rows: [], rowCount: 1 };
    }

    throw new Error(`Unhandled SQL in test double: ${normalized}`);
  }

  return {
    reset() {
      users = [];
      refreshTokens = [];
      invitations = [];
      auditLogs = [];
      failNextRefreshInsert = false;
    },
    createInvitationToken() {
      const token = crypto.randomBytes(32).toString('base64url');
      invitations.push({
        id: crypto.randomUUID(),
        parish_id: parish.id,
        token_hash: hashRefreshToken(token),
        intended_role: 'user',
        expires_at: new Date(Date.now() + 60_000).toISOString(),
        used_at: null,
        revoked_at: null,
      });
      return token;
    },
    setFailNextRefreshInsert(flag) {
      failNextRefreshInsert = flag;
    },
    getUsers: () => users,
    getRefreshTokens: () => refreshTokens,
    query: executeQuery,
    async connect() {
      let releaseLock;
      const prev = txLock;
      txLock = new Promise((resolve) => {
        releaseLock = resolve;
      });
      await prev;

      let snapshot = null;
      return {
        async query(sql, params) {
          const cmd = sql.trim().toUpperCase();
          if (cmd === 'BEGIN') {
            snapshot = cloneState();
            return { rows: [], rowCount: 0, command: 'BEGIN' };
          }
          if (cmd === 'COMMIT') {
            snapshot = null;
            return { rows: [], rowCount: 0, command: 'COMMIT' };
          }
          if (cmd === 'ROLLBACK') {
            if (snapshot) {
              restoreState(snapshot);
              snapshot = null;
            }
            return { rows: [], rowCount: 0, command: 'ROLLBACK' };
          }
          return executeQuery(sql, params);
        },
        release() {
          releaseLock();
        },
      };
    },
  };
}

describe('Phase 2 Authentication APIs', () => {
  const db = createInMemoryAuthDb();
  const registrationPayload = (payload) => ({ ...payload, invitationToken: db.createInvitationToken() });
  const config = createTestJwtConfig({
    nodeEnv: 'test',
    frontendUrls: [],
    jwtSecret: TEST_JWT_SECRET,
  });

  let server;
  let baseUrl;

  beforeEach(async () => {
    db.reset();
    if (server) {
      await new Promise((resolve) => server.close(resolve));
    }
    const app = createApp(config, { db });
    await new Promise((resolve) => {
      server = app.listen(0, '127.0.0.1', () => {
        baseUrl = `http://127.0.0.1:${server.address().port}`;
        resolve();
      });
    });
  });

  after(async () => {
    if (server) {
      await new Promise((resolve) => server.close(resolve));
    }
  });

  it('registers a user using the invitation role and stores only a refresh-token hash', async () => {
    const res = await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(registrationPayload({
        name: 'Fr. Thomas',
        email: '  Thomas@Parish.ORG ',
        password: 'StrongPassword123!',
      })),
    });

    const body = await res.json();
    assert.equal(res.status, 201);
    assert.equal(body.success, true);
    assert.equal(body.user.email, 'thomas@parish.org');
    assert.equal(body.user.role, 'user');
    assert.equal(body.user.password_hash, undefined);
    assert.ok(body.accessToken);
    assert.ok(body.refreshToken);
    assert.equal(jwt.decode(body.accessToken, { complete: true }).header.alg, 'RS256');

    const storedTokens = db.getRefreshTokens();
    assert.equal(storedTokens.length, 1);
    assert.notEqual(storedTokens[0].token_hash, body.refreshToken);
    assert.equal(storedTokens[0].token_hash, hashRefreshToken(body.refreshToken));
    assert.equal(jwt.decode(body.accessToken).sid, storedTokens[0].id);
  });

  it('rolls back user creation if initial refresh-token insertion fails', async () => {
    db.setFailNextRefreshInsert(true);

    await assert.rejects(
      () =>
        registerUser(
          {
            name: 'Rollback User',
            email: 'rollback@parish.org',
            password: 'StrongPassword123!',
            invitationToken: db.createInvitationToken(),
          },
          config,
          db
        ),
      /Simulated refresh_tokens insert failure/
    );

    assert.equal(db.getUsers().length, 0);
    assert.equal(db.getRefreshTokens().length, 0);
  });

  it('rejects duplicate email registration with 409', async () => {
    await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(registrationPayload({
        name: 'First User',
        email: 'dup@parish.org',
        password: 'StrongPassword123!',
      })),
    });

    const res = await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(registrationPayload({
        name: 'Second User',
        email: 'DUP@parish.org',
        password: 'StrongPassword123!',
      })),
    });

    const body = await res.json();
    assert.equal(res.status, 409);
    assert.equal(body.error.code, 'EMAIL_ALREADY_EXISTS');
  });

  it('rejects invalid registration input with 400', async () => {
    const res = await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        name: '',
        email: 'not-an-email',
        password: 'short',
      }),
    });

    const body = await res.json();
    assert.equal(res.status, 400);
    assert.equal(body.error.code, 'VALIDATION_ERROR');
  });

  it('rejects client-supplied role during invitation registration', async () => {
    const response = await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        ...registrationPayload({ name: 'Role Tamper', email: 'role-tamper@parish.org', password: 'StrongPassword123!' }),
        role: 'admin',
      }),
    });
    const body = await response.json();
    assert.equal(response.status, 400);
    assert.equal(body.error.code, 'VALIDATION_ERROR');
  });

  it('logs in with valid credentials and rejects wrong password', async () => {
    await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(registrationPayload({
        name: 'Login User',
        email: 'login@parish.org',
        password: 'CorrectPassword123!',
      })),
    });

    const okRes = await fetch(`${baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        email: 'LOGIN@parish.org',
        password: 'CorrectPassword123!',
      }),
    });
    const okBody = await okRes.json();
    assert.equal(okRes.status, 200);
    assert.ok(okBody.accessToken);
    assert.ok(okBody.refreshToken);
    assert.equal(okBody.user.password_hash, undefined);

    const badRes = await fetch(`${baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        email: 'login@parish.org',
        password: 'WrongPassword!',
      }),
    });
    const badBody = await badRes.json();
    assert.equal(badRes.status, 401);
    assert.equal(badBody.error.code, 'INVALID_CREDENTIALS');
  });

  it('protects GET /api/auth/me against missing/invalid JWT and returns profile for valid JWT', async () => {
    const noAuth = await fetch(`${baseUrl}/api/auth/me`);
    assert.equal(noAuth.status, 401);

    const badAuth = await fetch(`${baseUrl}/api/auth/me`, {
      headers: { Authorization: 'Bearer invalid.jwt.token' },
    });
    assert.equal(badAuth.status, 401);

    const regRes = await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(registrationPayload({
        name: 'Profile User',
        email: 'me@parish.org',
        password: 'StrongPassword123!',
      })),
    });
    assert.equal(regRes.status, 201);
    const { accessToken } = await regRes.json();

    const meRes = await fetch(`${baseUrl}/api/auth/me`, {
      headers: { Authorization: `Bearer ${accessToken}` },
    });
    const meBody = await meRes.json();
    assert.equal(meRes.status, 200);
    assert.equal(meBody.user.email, 'me@parish.org');
    assert.equal(meBody.user.password_hash, undefined);
  });

  it('enforces role-based authorization via authorize(...roles)', async () => {
    const rbacApp = express();
    rbacApp.get(
      '/admin-only',
      authenticate(config, { db }),
      authorize('admin'),
      (_req, res) => res.json({ ok: true })
    );
    rbacApp.use(errorHandler);

    const rbacServer = await new Promise((resolve) => {
      const s = rbacApp.listen(0, '127.0.0.1', () => resolve(s));
    });

    try {
      const rbacUrl = `http://127.0.0.1:${rbacServer.address().port}`;

      const regRes = await fetch(`${baseUrl}/api/auth/register`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(registrationPayload({
          name: 'Regular User',
          email: 'user@parish.org',
          password: 'StrongPassword123!',
        })),
      });
      assert.equal(regRes.status, 201);
      const { accessToken: userToken } = await regRes.json();

      const forbiddenRes = await fetch(`${rbacUrl}/admin-only`, {
        headers: { Authorization: `Bearer ${userToken}` },
      });
      assert.equal(forbiddenRes.status, 403);

      // Promote user in test DB and login again to obtain admin JWT
      db.getUsers()[0].role = 'admin';
      const loginRes = await fetch(`${baseUrl}/api/auth/login`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          email: 'user@parish.org',
          password: 'StrongPassword123!',
        }),
      });
      assert.equal(loginRes.status, 200);
      const { accessToken: adminToken } = await loginRes.json();

      const allowedRes = await fetch(`${rbacUrl}/admin-only`, {
        headers: { Authorization: `Bearer ${adminToken}` },
      });
      assert.equal(allowedRes.status, 200);
    } finally {
      await new Promise((resolve) => rbacServer.close(resolve));
    }
  });

  it('rotates refresh tokens and revokes all user tokens on reuse', async () => {
    const regRes = await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(registrationPayload({
        name: 'Refresh User',
        email: 'refresh@parish.org',
        password: 'StrongPassword123!',
      })),
    });
    assert.equal(regRes.status, 201);
    const { refreshToken: token1, accessToken: access1 } = await regRes.json();

    const r1 = await fetch(`${baseUrl}/api/auth/refresh`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: token1 }),
    });
    const b1 = await r1.json();
    assert.equal(r1.status, 200);
    assert.ok(b1.refreshToken);
    assert.notEqual(b1.refreshToken, token1);
    const oldSessionId = jwt.decode(access1).sid;
    const nextSessionId = jwt.decode(b1.accessToken).sid;
    assert.notEqual(nextSessionId, oldSessionId);
    assert.equal(db.getRefreshTokens().find((row) => row.id === oldSessionId).revoked_at !== null, true);
    assert.equal(db.getRefreshTokens().find((row) => row.id === nextSessionId).revoked_at, null);

    // Reuse old token1 -> must fail and revoke token2 as well
    const reuse = await fetch(`${baseUrl}/api/auth/refresh`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: token1 }),
    });
    assert.equal(reuse.status, 401);

    const afterReuse = await fetch(`${baseUrl}/api/auth/refresh`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: b1.refreshToken }),
    });
    assert.equal(afterReuse.status, 401);
  });

  it('keeps another device session active during ordinary refresh rotation', async () => {
    const regRes = await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(registrationPayload({
        name: 'Multi Device User',
        email: 'multi-device@parish.org',
        password: 'StrongPassword123!',
      })),
    });
    assert.equal(regRes.status, 201);
    const first = await regRes.json();

    const secondLogin = await fetch(`${baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'multi-device@parish.org', password: 'StrongPassword123!' }),
    });
    assert.equal(secondLogin.status, 200);
    const second = await secondLogin.json();
    const firstSessionId = jwt.decode(first.accessToken).sid;
    const secondSessionId = jwt.decode(second.accessToken).sid;

    const rotated = await fetch(`${baseUrl}/api/auth/refresh`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: first.refreshToken }),
    });
    assert.equal(rotated.status, 200);
    assert.notEqual(db.getRefreshTokens().find((row) => row.id === firstSessionId).revoked_at, null);
    assert.equal(db.getRefreshTokens().find((row) => row.id === secondSessionId).revoked_at, null);

    const secondStillWorks = await fetch(`${baseUrl}/api/auth/refresh`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: second.refreshToken }),
    });
    assert.equal(secondStillWorks.status, 200);
  });

  it('prevents concurrent refresh-token race conditions (only one succeeds)', async () => {
    const regRes = await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(registrationPayload({
        name: 'Race User',
        email: 'race@parish.org',
        password: 'StrongPassword123!',
      })),
    });
    assert.equal(regRes.status, 201);
    const { refreshToken, accessToken } = await regRes.json();

    const [resA, resB] = await Promise.all([
      fetch(`${baseUrl}/api/auth/refresh`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken }),
      }),
      fetch(`${baseUrl}/api/auth/refresh`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ refreshToken }),
      }),
    ]);

    const statuses = [resA.status, resB.status].sort((a, b) => a - b);
    assert.deepEqual(statuses, [200, 401]);
  });

  it('revokes refresh token on POST /api/auth/logout', async () => {
    const regRes = await fetch(`${baseUrl}/api/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(registrationPayload({
        name: 'Logout User',
        email: 'logout@parish.org',
        password: 'StrongPassword123!',
      })),
    });
    assert.equal(regRes.status, 201);
    const { refreshToken, accessToken } = await regRes.json();
    const sessionId = jwt.decode(accessToken).sid;

    const logoutRes = await fetch(`${baseUrl}/api/auth/logout`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${accessToken}` },
      body: JSON.stringify({ refreshToken }),
    });
    assert.equal(logoutRes.status, 200);
    assert.notEqual(db.getRefreshTokens().find((row) => row.id === sessionId).revoked_at, null);

    const refreshAfterLogout = await fetch(`${baseUrl}/api/auth/refresh`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken }),
    });
    assert.equal(refreshAfterLogout.status, 401);
  });
});
