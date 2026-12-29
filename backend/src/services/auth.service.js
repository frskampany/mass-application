import bcrypt from 'bcryptjs';
import { connectWithRetry, getPool, queryWithRetry } from '../config/database.js';
import { ApiError } from '../utils/apiError.js';
import { assertTenantSchema } from '../utils/tenantSchema.js';
import {
  ACCESS_TOKEN_EXPIRY,
  REFRESH_TOKEN_TTL_DAYS,
  generateRefreshToken,
  hashRefreshToken,
  signAccessToken,
} from '../utils/jwt.js';

const DUMMY_BCRYPT_HASH = '$2a$10$N9qo8uLOickgx2ZMRZoMyeIjZAgcfl7p92ldGxad68LJZdL17lhWy';

function resolveDb(db) {
  const target = db ?? getPool();
  if (!target) {
    throw new ApiError(503, 'Database is not available', 'DATABASE_UNAVAILABLE');
  }
  return target;
}

async function withTransaction(db, fn) {
  if (typeof db.transaction === 'function') {
    return db.transaction(async (tx) => {
      await acquireIdentityWriteGate(tx);
      return fn(tx);
    });
  }
  if (typeof db.connect === 'function') {
    const client = await connectWithRetry(db);
    const txStart = Date.now();
    let releaseError;
    try {
      await client.query('BEGIN');
      await acquireIdentityWriteGate(client);
      const result = await fn(client);
      const commitResult = await client.query('COMMIT');
      if (commitResult.command !== 'COMMIT') {
        throw new ApiError(503, 'Registration could not be committed', 'TRANSACTION_COMMIT_FAILED');
      }
      return result;
    } catch (err) {
      if (err && typeof err === 'object' && !err.dbPhase && !(err instanceof ApiError) && err.code !== '23505') {
        err.dbPhase = 'sql_execution';
        const code = /^[A-Z][A-Z0-9_]{0,31}$/.test(String(err.code ?? ''))
          ? err.code
          : 'UNKNOWN';
        console.error(`[database] sql_execution failed (${Date.now() - txStart}ms, code=${code})`);
      }
      try {
        await client.query('ROLLBACK');
      } catch (rollbackError) {
        releaseError = rollbackError;
        if (err && typeof err === 'object') err.rollbackFailed = true;
      }
      throw err;
    } finally {
      client.release(releaseError);
    }
  }
  throw new ApiError(503, 'Identity mutation requires an explicit database transaction', 'TRANSACTION_REQUIRED');
}

async function acquireIdentityWriteGate(tx) {
  await tx.query('SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008)');
}

function toSafeUser(row) {
  return {
    id: row.id,
    name: row.name,
    email: row.email,
    role: row.role,
    parishId: row.parish_id ?? null,
    parishName: row.parish_name ?? null,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function getRefreshExpiryDate() {
  const expiresAt = new Date();
  expiresAt.setDate(expiresAt.getDate() + REFRESH_TOKEN_TTL_DAYS);
  return expiresAt;
}

async function recordRequiredAuditLog(db, userId, action, details = {}) {
  await db.query(
    `INSERT INTO public.audit_logs (user_id, action, details)
     VALUES ($1, $2, $3::jsonb)`,
    [userId, action, JSON.stringify(details)]
  );
}

async function issueSessionTokens(db, user, config, userAgent = null) {
  const refreshToken = generateRefreshToken();
  const tokenHash = hashRefreshToken(refreshToken);
  const expiresAt = getRefreshExpiryDate();
  const safeUserAgent = userAgent ? String(userAgent).slice(0, 255) : null;

  const result = await db.query(
    `SELECT * FROM public.protected_create_auth_session($1, $2, $3, $4)`,
    [user.id, tokenHash, expiresAt, safeUserAgent]
  );
  const sessionRow = result.rows[0];
  const sessionId = sessionRow?.session_id;
  if (!sessionId) {
    throw new ApiError(503, 'Session could not be created', 'SESSION_CREATE_FAILED');
  }
  const sessionUser = {
    id: sessionRow.user_id,
    name: sessionRow.name,
    email: sessionRow.email,
    role: sessionRow.role,
    parish_id: sessionRow.parish_id,
    parish_name: sessionRow.parish_name,
    created_at: sessionRow.created_at,
    updated_at: sessionRow.updated_at,
  };
  const accessToken = signAccessToken(sessionUser, config, sessionId);

  return {
    user: sessionUser,
    accessToken,
    expiresIn: ACCESS_TOKEN_EXPIRY,
    refreshToken,
  };
}

export async function registerUser(
  { name, email, password, userAgent, invitationToken },
  config,
  dbOverride = null
) {
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);
  const rounds = config.nodeEnv === 'test' ? 10 : 12;
  const passwordHash = await bcrypt.hash(password, rounds);
  const tokenHash = hashRefreshToken(invitationToken);

  let created;
  try {
    created = await withTransaction(db, async (tx) => {
      const result = await tx.query(
        `SELECT * FROM public.protected_redeem_registration_invitation($1, $2, $3, $4)`,
        [tokenHash, name, email, passwordHash]
      );
      const userRow = result.rows[0];
      if (!userRow) {
        throw new ApiError(400, 'Invitation is invalid or no longer available', 'INVITATION_INVALID');
      }

      const tokens = await issueSessionTokens(tx, userRow, config, userAgent);
      await recordRequiredAuditLog(tx, userRow.id, 'auth.register', {
        role: userRow.role,
        parishId: userRow.parish_id,
        invitationId: userRow.invitation_id,
      });
      return { userRow: tokens.user, tokens };
    });
  } catch (err) {
    if (err?.code === 'P0101') {
      throw new ApiError(400, 'Invitation is invalid or no longer available', 'INVITATION_INVALID');
    }
    if (err?.code === '42501') {
      throw new ApiError(403, 'Account membership is unavailable', 'ACCOUNT_UNAVAILABLE');
    }
    if (err?.code === '23505') {
      throw new ApiError(409, 'An account with this email already exists', 'EMAIL_ALREADY_EXISTS');
    }
    throw err;
  }

  return {
    user: toSafeUser(created.userRow),
    ...created.tokens,
  };
}

export async function loginUser({ email, password, userAgent }, config, dbOverride = null) {
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);

  const result = await queryWithRetry(
    db,
    `SELECT u.id, u.name, u.email, u.password_hash, u.role, u.parish_id,
            p.name AS parish_name, p.status AS parish_status,
            u.created_at, u.updated_at
     FROM public.users u
     LEFT JOIN public.parishes p ON p.id = u.parish_id
     WHERE u.email = $1
     LIMIT 1`,
    [email]
  );

  const userRow = result.rows[0];
  if (!userRow) {
    // Constant-time mitigation against email enumeration
    await bcrypt.compare(password, DUMMY_BCRYPT_HASH);
    throw new ApiError(401, 'Invalid email or password', 'INVALID_CREDENTIALS');
  }

  const passwordMatches = await bcrypt.compare(password, userRow.password_hash);
  if (!passwordMatches) {
    throw new ApiError(401, 'Invalid email or password', 'INVALID_CREDENTIALS');
  }

  if (
    (userRow.role === 'platform_operator' && userRow.parish_id !== null) ||
    (userRow.role !== 'platform_operator' &&
      (!userRow.parish_id || userRow.parish_status !== 'active'))
  ) {
    throw new ApiError(403, 'Account membership is unavailable', 'ACCOUNT_UNAVAILABLE');
  }

  let tokens;
  try {
    tokens = await withTransaction(db, async (tx) => {
      const issued = await issueSessionTokens(tx, userRow, config, userAgent);
      await recordRequiredAuditLog(tx, userRow.id, 'auth.login');
      return issued;
    });
  } catch (error) {
    if (error?.code === '42501') {
      throw new ApiError(403, 'Account membership is unavailable', 'ACCOUNT_UNAVAILABLE');
    }
    throw error;
  }
  return {
    user: toSafeUser(tokens.user),
    ...tokens,
  };
}

export async function getUserProfile(userId, dbOverride = null) {
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);

  const result = await queryWithRetry(
    db,
    `SELECT u.id, u.name, u.email, u.role, u.parish_id,
            p.name AS parish_name, p.status AS parish_status,
            u.created_at, u.updated_at
     FROM public.users u
     LEFT JOIN public.parishes p ON p.id = u.parish_id
     WHERE u.id = $1
     LIMIT 1`,
    [userId]
  );

  const userRow = result.rows[0];
  if (!userRow) {
    throw new ApiError(404, 'User not found', 'USER_NOT_FOUND');
  }

  return toSafeUser(userRow);
}

export async function refreshSession({ refreshToken, userAgent }, config, dbOverride = null) {
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);
  const tokenHash = hashRefreshToken(refreshToken);

  const nextRefreshToken = generateRefreshToken();
  const nextTokenHash = hashRefreshToken(nextRefreshToken);
  const nextExpiresAt = getRefreshExpiryDate();
  const safeUserAgent = userAgent ? String(userAgent).slice(0, 255) : null;
  const outcome = await withTransaction(db, async (tx) => {
    const result = await tx.query(
      `SELECT * FROM public.protected_rotate_auth_session($1, $2, $3, $4)`,
      [tokenHash, nextTokenHash, nextExpiresAt, safeUserAgent]
    );
    const current = result.rows[0] ?? { status: 'not_found' };
    if (current.status === 'revoked' && current.user_id) {
      await recordRequiredAuditLog(tx, current.user_id, 'auth.refresh_reuse_detected');
    }
    return current;
  });

  if (outcome.status === 'not_found') {
    throw new ApiError(401, 'Invalid refresh token', 'INVALID_REFRESH_TOKEN');
  }
  if (outcome.status === 'revoked') {
    throw new ApiError(401, 'Refresh token has been revoked', 'REFRESH_TOKEN_REVOKED');
  }
  if (outcome.status === 'expired') {
    throw new ApiError(401, 'Refresh token has expired', 'REFRESH_TOKEN_EXPIRED');
  }
  if (outcome.status === 'unavailable') {
    throw new ApiError(403, 'Account membership is unavailable', 'ACCOUNT_UNAVAILABLE');
  }

  if (outcome.status !== 'ok') {
    throw new ApiError(503, 'Session could not be refreshed', 'SESSION_REFRESH_FAILED');
  }
  const accessToken = signAccessToken(outcome, config, outcome.session_id);
  return {
    user: toSafeUser(outcome),
    accessToken,
    expiresIn: ACCESS_TOKEN_EXPIRY,
    refreshToken: nextRefreshToken,
  };
}

export async function logoutSession({ refreshToken, userId = null, sessionId = null, allDevices = false }, dbOverride = null) {
  const db = resolveDb(dbOverride);

  if (!userId || !sessionId) {
    throw new ApiError(401, 'A verified active session is required', 'UNAUTHORIZED');
  }

  if (allDevices) {
    try {
      await withTransaction(db, async (tx) => {
        await tx.query(
          `SELECT public.protected_revoke_all_user_sessions($1, $2, $1)`,
          [userId, sessionId]
        );
        await recordRequiredAuditLog(tx, userId, 'auth.logout_all');
      });
    } catch (error) {
      if (error?.code === '42501') throw new ApiError(401, 'Session is no longer active', 'INVALID_TOKEN');
      throw error;
    }
    return;
  }

  try {
    await withTransaction(db, async (tx) => {
      const result = await tx.query(
        'SELECT public.protected_revoke_auth_session_by_id($1, $2) AS user_id',
        [userId, sessionId]
      );
      if (!result.rows[0]?.user_id) throw new ApiError(401, 'Session is no longer active', 'INVALID_TOKEN');
      await recordRequiredAuditLog(tx, userId, 'auth.logout');
    });
  } catch (error) {
    if (error?.code === '42501') throw new ApiError(401, 'Session is no longer active', 'INVALID_TOKEN');
    throw error;
  }
}
