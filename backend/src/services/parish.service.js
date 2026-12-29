import { randomBytes, createHash } from 'node:crypto';
import { getPool, connectWithRetry } from '../config/database.js';
import { ApiError } from '../utils/apiError.js';
import { assertTenantSchema } from '../utils/tenantSchema.js';

function resolveDb(db) {
  const target = db ?? getPool();
  if (!target) throw new ApiError(503, 'Database is not available', 'DATABASE_UNAVAILABLE');
  return target;
}

function mapProtectedMutationError(error) {
  if (['42501', 'P0105'].includes(error?.code)) {
    throw new ApiError(403, 'Insufficient permissions or session is no longer active', 'FORBIDDEN');
  }
  if (error?.code === 'P0103') throw new ApiError(403, 'Insufficient permissions', 'FORBIDDEN');
  if (error?.code === 'P0104') throw new ApiError(404, 'Parish not found', 'PARISH_NOT_FOUND');
  if (error?.code === 'P0111') throw new ApiError(409, 'Inactive parishes cannot receive invitations', 'PARISH_INACTIVE');
  if (error?.code === 'P0106') throw new ApiError(409, 'A parish administrator already exists', 'PARISH_ADMIN_EXISTS');
  if (error?.code === 'P0107') throw new ApiError(409, 'A first-administrator invitation is already pending', 'ADMIN_INVITATION_PENDING');
  if (error?.code === 'P0108') throw new ApiError(404, 'Invitation not found', 'INVITATION_NOT_FOUND');
  if (error?.code === 'P0109') throw new ApiError(409, 'Invitation is no longer pending', 'INVITATION_NOT_PENDING');
  throw error;
}

async function withTransaction(db, callback) {
  if (typeof db.transaction === 'function') {
    return db.transaction(async (tx) => {
      await tx.query('SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008)');
      return callback(tx);
    });
  }
  const client = await connectWithRetry(db);
  let releaseError;
  try {
    await client.query('BEGIN');
    await client.query('SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008)');
    const result = await callback(client);
    const commitResult = await client.query('COMMIT');
    if (commitResult.command !== 'COMMIT') {
      throw new ApiError(503, 'Parish transaction could not be committed', 'TRANSACTION_COMMIT_FAILED');
    }
    return result;
  } catch (error) {
    try {
      await client.query('ROLLBACK');
    } catch (rollbackError) {
      releaseError = rollbackError;
      if (error && typeof error === 'object') error.rollbackFailed = true;
    }
    throw error;
  } finally {
    client.release(releaseError);
  }
}

async function audit(db, userId, action, details) {
  await db.query(
    `INSERT INTO public.audit_logs (user_id, action, details)
     VALUES ($1, $2, $3::jsonb)`,
    [userId, action, JSON.stringify(details)]
  );
}

function hashParishCreateRequest(name) {
  return createHash('sha256')
    .update(JSON.stringify({ name: name.trim() }), 'utf8')
    .digest('hex');
}

async function acquireParishCreateIdempotency(tx, operatorId, key, requestHash) {
  const inserted = await tx.query(
    `INSERT INTO public.parish_creation_idempotency
       (operator_user_id, operation, idempotency_key, request_hash)
     VALUES ($1, 'parish.create', $2, $3)
     ON CONFLICT (operator_user_id, operation, idempotency_key) DO NOTHING
     RETURNING idempotency_key`,
    [operatorId, key, requestHash]
  );
  if (inserted.rows[0]) return null;

  const existing = await tx.query(
    `SELECT request_hash, response_body
     FROM public.parish_creation_idempotency
     WHERE operator_user_id = $1 AND operation = 'parish.create'
       AND idempotency_key = $2
     FOR UPDATE`,
    [operatorId, key]
  );
  const record = existing.rows[0];
  if (!record) {
    throw new ApiError(503, 'Parish request result could not be safely replayed', 'IDEMPOTENCY_RESULT_UNAVAILABLE');
  }
  if (record.request_hash !== requestHash) {
    throw new ApiError(409, 'Idempotency key was already used for a different parish request', 'IDEMPOTENCY_KEY_REUSED');
  }
  if (!record.response_body || typeof record.response_body !== 'object') {
    throw new ApiError(503, 'Parish request result is unavailable', 'IDEMPOTENCY_RESULT_UNAVAILABLE');
  }
  return record.response_body;
}

function toParish(row) {
  return {
    id: row.id,
    name: row.name,
    status: row.status,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

export async function listParishes(dbOverride = null) {
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);
  const result = await db.query(
    `SELECT id, name, status, created_at, updated_at
     FROM public.parishes ORDER BY name, id`
  );
  return result.rows.map(toParish);
}

export async function createParish(name, actor, idempotencyKey, dbOverride = null) {
  if (typeof idempotencyKey !== 'string' || !/^[A-Za-z0-9._:-]{1,200}$/.test(idempotencyKey)) {
    throw new ApiError(400, 'A valid Idempotency-Key header is required', 'VALIDATION_ERROR');
  }
  const db = resolveDb(dbOverride);
  const normalizedName = name.trim();
  const requestHash = hashParishCreateRequest(normalizedName);
  await assertTenantSchema(db, {
    massTypeDefaults: true,
    parishCreationIdempotency: true,
  });
  return withTransaction(db, async (tx) => {
    const activeSession = await tx.query(
      `SELECT rt.id FROM public.refresh_tokens rt
       JOIN public.users u ON u.id = rt.user_id
       WHERE u.id = $1 AND rt.id = $2 AND u.role = 'platform_operator'
         AND u.parish_id IS NULL AND rt.revoked_at IS NULL
         AND rt.expires_at > pg_catalog.clock_timestamp()`,
      [actor.userId, actor.sessionId]
    );
    if (!activeSession.rows[0]) {
      throw new ApiError(401, 'A verified active session is required', 'UNAUTHORIZED');
    }
    const replay = await acquireParishCreateIdempotency(tx, actor.userId, idempotencyKey, requestHash);
    if (replay) return replay;

    let result;
    try {
      result = await tx.query(
        `SELECT * FROM public.protected_create_parish($1, $2, $3)`,
        [actor.userId, actor.sessionId, normalizedName]
      );
    } catch (error) { mapProtectedMutationError(error); }
    const parish = result.rows[0];
    if (!parish) throw new ApiError(503, 'Parish creation failed', 'PARISH_CREATE_FAILED');
    await audit(tx, actor.userId, 'parish.created', { parishId: parish.id });
    const response = toParish(parish);
    const stored = await tx.query(
      `UPDATE public.parish_creation_idempotency
       SET response_body = $1::jsonb, completed_at = NOW()
       WHERE operator_user_id = $2 AND operation = 'parish.create'
         AND idempotency_key = $3`,
      [JSON.stringify(response), actor.userId, idempotencyKey]
    );
    if (stored.rowCount !== 1) {
      throw new ApiError(503, 'Parish result could not be stored safely', 'IDEMPOTENCY_RESULT_UNAVAILABLE');
    }
    return response;
  });
}

export async function updateParish(parishId, updates, actor, dbOverride = null) {
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);
  return withTransaction(db, async (tx) => {
    let result;
    try {
      result = await tx.query(
        `SELECT * FROM public.protected_update_parish($1, $2, $3, $4, $5)`,
        [actor.userId, actor.sessionId, parishId, updates.name ?? null, updates.status ?? null]
      );
    } catch (error) { mapProtectedMutationError(error); }
    if (!result.rows[0]) throw new ApiError(404, 'Parish not found', 'PARISH_NOT_FOUND');
    await audit(tx, actor.userId, 'parish.updated', {
      parishId,
      changedFields: Object.keys(updates),
    });
    return toParish(result.rows[0]);
  });
}

function digestToken(token) {
  return createHash('sha256').update(token, 'utf8').digest('hex');
}

function makeInvitationToken() {
  return randomBytes(32).toString('base64url');
}

function invitationResult(row, token) {
  // The raw token exists only in this creation response and is never persisted.
  return {
    id: row.id,
    token,
    role: row.intended_role,
    parishId: row.parish_id,
    expiresAt: row.expires_at,
  };
}

export async function createMemberInvitation(actor, dbOverride = null) {
  if (actor.role !== 'admin' || !actor.parishId) {
    throw new ApiError(403, 'Insufficient permissions', 'FORBIDDEN');
  }
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);
  const token = makeInvitationToken();
  const result = await withTransaction(db, async (tx) => {
    let invitation;
    try {
      invitation = await tx.query(
        `SELECT * FROM public.protected_create_member_invitation($1, $2, $3, $4)`,
        [actor.userId, actor.sessionId, actor.parishId, digestToken(token)]
      );
    } catch (error) { mapProtectedMutationError(error); }
    await audit(tx, actor.userId, 'invitation.created', {
      invitationId: invitation.rows[0]?.id,
      parishId: actor.parishId,
      intendedRole: 'user',
    });
    if (!invitation.rows[0]) throw new ApiError(503, 'Invitation creation failed', 'INVITATION_CREATE_FAILED');
    return invitation.rows[0];
  });
  return invitationResult(result, token);
}

export async function createFirstAdminInvitation(parishId, actor, dbOverride = null) {
  if (actor.role !== 'platform_operator') {
    throw new ApiError(403, 'Insufficient permissions', 'FORBIDDEN');
  }
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);
  const token = makeInvitationToken();
  const result = await withTransaction(db, async (tx) => {
    let invitation;
    try {
      invitation = await tx.query(
        `SELECT * FROM public.protected_create_first_admin_invitation($1, $2, $3, $4)`,
        [actor.userId, actor.sessionId, parishId, digestToken(token)]
      );
    } catch (error) { mapProtectedMutationError(error); }
    if (!invitation.rows[0]) throw new ApiError(503, 'Invitation creation failed', 'INVITATION_CREATE_FAILED');
    await audit(tx, actor.userId, 'invitation.first_admin_created', {
      invitationId: invitation.rows[0].id,
      parishId,
      intendedRole: 'admin',
    });
    return invitation.rows[0];
  });
  return invitationResult(result, token);
}

export async function revokeInvitation(invitationId, actor, dbOverride = null) {
  if (!['platform_operator', 'admin'].includes(actor.role)) {
    throw new ApiError(403, 'Insufficient permissions', 'FORBIDDEN');
  }
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);
  return withTransaction(db, async (tx) => {
    let result;
    try {
      result = await tx.query(
        `SELECT * FROM public.protected_revoke_invitation($1, $2, $3)`,
        [actor.userId, actor.sessionId, invitationId]
      );
    } catch (error) { mapProtectedMutationError(error); }
    if (!result.rows[0]?.id) throw new ApiError(404, 'Invitation not found', 'INVITATION_NOT_FOUND');
    await audit(tx, actor.userId, 'invitation.revoked', {
      invitationId,
      parishId: result.rows[0].parish_id,
    });
    return { id: result.rows[0].id };
  });
}
