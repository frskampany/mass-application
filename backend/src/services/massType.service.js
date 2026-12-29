import { randomUUID } from 'node:crypto';
import { getPool } from '../config/database.js';
import { ApiError } from '../utils/apiError.js';
import { assertTenantSchema, requireParishId } from '../utils/tenantSchema.js';

// Test hooks pause after the scoped mass-type row lock has been acquired.
let testHooks = {};
if (process.env.NODE_ENV === 'test') {
  const resetMassHooks = () => {
    testHooks.enteredUpdate = new Promise((resolve) => (testHooks._updateEnteredResolve = resolve));
    const releasePromise = new Promise((resolve) => (testHooks._updateReleaseResolve = resolve));
    testHooks.releaseUpdate = () => testHooks._updateReleaseResolve?.();
    testHooks.afterUpdateLock = async () => {
      testHooks._updateEnteredResolve?.();
      return releasePromise;
    };
    testHooks._updatePid = undefined;
    testHooks._waitingPid = undefined;
  };
  resetMassHooks();
  testHooks.reset = resetMassHooks;
} else {
  testHooks = Object.freeze({});
}
export { testHooks };

function resolveDb(db) {
  const target = db ?? getPool();
  if (!target) throw new ApiError(503, 'Database is not available', 'DATABASE_UNAVAILABLE');
  return target;
}

async function requireMassTypeSchema(db) {
  await assertTenantSchema(db, { massTypes: true, entryLinks: true, massTypeDefaults: true });
}

async function beginMassTypeWrite(db, trackWaitingPid = false) {
  if (typeof db.connect !== 'function') {
    throw new ApiError(503, 'A transaction-capable database connection is required', 'DATABASE_UNAVAILABLE');
  }
  const client = await db.connect();
  try {
    await client.query('BEGIN');
    if (trackWaitingPid && process.env.NODE_ENV === 'test') {
      const waitingPid = await client.query('SELECT pg_backend_pid() AS pid');
      testHooks._waitingPid = waitingPid.rows[0].pid;
    }
    // Catalogue mutations exclude shared-gate entry writes and reconciliation
    // chunks while the target type is being changed.
    await client.query('SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008)');
    return client;
  } catch (error) {
    client.release(error);
    throw error;
  }
}

async function lockMassTypeActor(client, actor, parishId, requireAdmin = true) {
  if (!actor?.userId || !actor?.sessionId) {
    throw new ApiError(401, 'A verified active session is required', 'UNAUTHORIZED');
  }
  let currentRole;
  try {
    const result = await client.query(
      'SELECT public.protected_lock_entry_actor($1::uuid, $2::uuid, $3::uuid) AS role',
      [actor.userId, actor.sessionId, parishId]
    );
    currentRole = result.rows[0]?.role;
  } catch (error) {
    if (error?.code === 'P0105') {
      throw new ApiError(401, 'Session is no longer active', 'INVALID_TOKEN');
    }
    if (error?.code === '42501') {
      throw new ApiError(403, 'Account membership or session is unavailable', 'ACCOUNT_UNAVAILABLE');
    }
    throw error;
  }
  if (requireAdmin ? currentRole !== 'admin' : !['admin', 'user'].includes(currentRole)) {
    throw new ApiError(403, 'Account membership is unavailable', 'ACCOUNT_UNAVAILABLE');
  }
}

async function authorizeMassTypeWrite(client, actor, parishId, massTypeId, operation) {
  try {
    await client.query(
      `SELECT public.protected_authorize_mass_type_write(
        $1::uuid, $2::uuid, $3::uuid, $4::uuid, $5::text
      )`,
      [actor.userId, actor.sessionId, parishId, massTypeId, operation]
    );
  } catch (error) {
    if (error?.code === 'P0104') throw new ApiError(404, 'Mass type not found', 'MASS_TYPE_NOT_FOUND');
    if (error?.code === 'P0105') throw new ApiError(401, 'Session is no longer active', 'INVALID_TOKEN');
    if (error?.code === '42501') throw new ApiError(403, 'Account membership or session is unavailable', 'ACCOUNT_UNAVAILABLE');
    throw error;
  }
}

function toMassTypeDto(row) {
  return { id: row.id, name: row.name, isDefault: Boolean(row.is_default) };
}

export async function listMassTypes(parishId, dbOverride = null) {
  requireParishId(parishId);
  const db = resolveDb(dbOverride);
  await requireMassTypeSchema(db);
  const result = await db.query(
    `SELECT id, name, is_default FROM public.mass_types
     WHERE parish_id = $1 ORDER BY LOWER(name) ASC, id`,
    [parishId]
  );
  return result.rows.map(toMassTypeDto);
}

export async function createMassType(parishId, { name }, dbOverride = null, actor = null) {
  requireParishId(parishId);
  const db = resolveDb(dbOverride);
  await requireMassTypeSchema(db);
  const client = await beginMassTypeWrite(db);
  let releaseError;
  try {
    await lockMassTypeActor(client, actor, parishId);
    const id = randomUUID();
    await authorizeMassTypeWrite(client, actor, parishId, id, 'INSERT');
    const result = await client.query(
      `INSERT INTO public.mass_types (id, parish_id, name) VALUES ($1, $2, $3)
       RETURNING id, name, is_default`,
      [id, parishId, name]
    );
    const commitResult = await client.query('COMMIT');
    if (commitResult.command !== 'COMMIT') {
      throw new ApiError(503, 'Mass Type creation could not be committed', 'TRANSACTION_COMMIT_FAILED');
    }
    client.release();
    return toMassTypeDto(result.rows[0]);
  } catch (error) {
    try { await client.query('ROLLBACK'); } catch (rollbackError) { releaseError = rollbackError; }
    client.release(releaseError);
    if (error.code === '23505') {
      throw new ApiError(409, `Mass type "${name}" already exists in this parish`, 'MASS_TYPE_DUPLICATE');
    }
    throw error;
  }
}

export async function updateMassType(parishId, id, { name }, dbOverride = null, actor = null) {
  requireParishId(parishId);
  const db = resolveDb(dbOverride);
  await requireMassTypeSchema(db);
  const client = await db.connect();
  let releaseError;
  try {
    await client.query('BEGIN');
    await client.query('SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008)');
    await lockMassTypeActor(client, actor, parishId);
    await authorizeMassTypeWrite(client, actor, parishId, id, 'UPDATE');
    const lockRes = await client.query(
      `SELECT id, is_default FROM public.mass_types WHERE id = $1 AND parish_id = $2 FOR UPDATE`,
      [id, parishId]
    );
    await (testHooks.afterUpdateLock?.() ?? Promise.resolve());
    if (lockRes.rowCount === 0) throw new ApiError(404, 'Mass type not found', 'MASS_TYPE_NOT_FOUND');
    if (lockRes.rows[0].is_default) {
      throw new ApiError(409, 'Default mass types cannot be renamed', 'MASS_TYPE_DEFAULT');
    }
    const result = await client.query(
      `UPDATE public.mass_types SET name = $1
       WHERE id = $2 AND parish_id = $3 RETURNING id, name, is_default`,
      [name, id, parishId]
    );
    const commitResult = await client.query('COMMIT');
    if (commitResult.command !== 'COMMIT') {
      throw new ApiError(503, 'Mass type update could not be committed', 'TRANSACTION_COMMIT_FAILED');
    }
    return toMassTypeDto(result.rows[0]);
  } catch (error) {
    try {
      await client.query('ROLLBACK');
    } catch (rollbackError) {
      releaseError = rollbackError;
      if (error && typeof error === 'object') error.rollbackFailed = true;
    }
    if (error.code === '23505') {
      throw new ApiError(409, `Mass type "${name}" already exists in this parish`, 'MASS_TYPE_DUPLICATE');
    }
    if (error?.code === 'P0112') {
      throw new ApiError(409, 'Default mass types cannot be renamed', 'MASS_TYPE_DEFAULT');
    }
    throw error;
  } finally {
    client.release(releaseError);
  }
}

export async function deleteMassType(parishId, id, dbOverride = null, actor = null) {
  requireParishId(parishId);
  const db = resolveDb(dbOverride);
  await requireMassTypeSchema(db);
  const client = await db.connect();
  let releaseError;
  try {
    await client.query('BEGIN');
    await client.query('SELECT pg_catalog.pg_advisory_xact_lock(741205, 92008)');
    await lockMassTypeActor(client, actor, parishId);
    if (process.env.NODE_ENV === 'test') {
      const waitingPid = await client.query('SELECT pg_backend_pid() AS pid');
      testHooks._waitingPid = waitingPid.rows[0].pid;
    }
    await authorizeMassTypeWrite(client, actor, parishId, id, 'DELETE');
    const lockRes = await client.query(
      `SELECT id, name, is_default FROM public.mass_types
       WHERE id = $1 AND parish_id = $2 FOR UPDATE`,
      [id, parishId]
    );
    if (process.env.NODE_ENV === 'test') {
      const holderPid = await client.query('SELECT pg_backend_pid() AS pid');
      testHooks._updatePid = holderPid.rows[0].pid;
    }
    await (testHooks.afterUpdateLock?.() ?? Promise.resolve());
    if (lockRes.rowCount === 0) throw new ApiError(404, 'Mass type not found', 'MASS_TYPE_NOT_FOUND');
    if (lockRes.rows[0].is_default) {
      throw new ApiError(409, 'Default mass types cannot be deleted', 'MASS_TYPE_DEFAULT');
    }

    const legacyReference = await client.query(
      `SELECT 1
       FROM public.entries e
       INNER JOIN public.mass_type_name_history h
         ON h.parish_id = e.parish_id
        AND LOWER(h.name) = LOWER(e.type)
       WHERE h.mass_type_id = $1 AND e.parish_id = $2
         AND e.mass_type_id IS NULL
       LIMIT 1`,
      [id, parishId]
    );
    if (legacyReference.rowCount > 0) {
      throw new ApiError(409, 'Cannot delete a mass type that may be referenced by unlinked historical entries', 'MASS_TYPE_IN_USE');
    }

    const result = await client.query(
      `DELETE FROM public.mass_types WHERE id = $1 AND parish_id = $2 RETURNING id`,
      [id, parishId]
    );
    if (result.rowCount === 0) throw new ApiError(404, 'Mass type not found', 'MASS_TYPE_NOT_FOUND');
    const commitResult = await client.query('COMMIT');
    if (commitResult.command !== 'COMMIT') {
      throw new ApiError(503, 'Mass type deletion could not be committed', 'TRANSACTION_COMMIT_FAILED');
    }
    return { id: result.rows[0].id };
  } catch (error) {
    try {
      await client.query('ROLLBACK');
    } catch (rollbackError) {
      releaseError = rollbackError;
      if (error && typeof error === 'object') error.rollbackFailed = true;
    }
    if (error.code === '23503') {
      throw new ApiError(409, 'Cannot delete a mass type referenced by entries or reconciliation records', 'MASS_TYPE_IN_USE');
    }
    if (error?.code === 'P0112') {
      throw new ApiError(409, 'Default mass types cannot be deleted', 'MASS_TYPE_DEFAULT');
    }
    if (error?.code === 'P0113') {
      throw new ApiError(409, 'Cannot delete a mass type referenced by historical entries', 'MASS_TYPE_IN_USE');
    }
    throw error;
  } finally {
    client.release(releaseError);
  }
}
