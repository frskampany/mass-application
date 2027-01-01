import { createHash, randomUUID } from 'node:crypto';
import { getPool, queryWithRetry } from '../config/database.js';
import { ApiError } from '../utils/apiError.js';
import { assertTenantSchema, requireParishId } from '../utils/tenantSchema.js';

// Test hooks are available only in test mode and pause after FOR SHARE.
let testHooks = {};
if (process.env.NODE_ENV === 'test') {
  const resetEntryHooks = () => {
    testHooks.enteredShare = new Promise((resolve) => (testHooks._shareEnteredResolve = resolve));
    const releasePromise = new Promise((resolve) => (testHooks._shareReleaseResolve = resolve));
    testHooks.releaseShare = () => testHooks._shareReleaseResolve?.();
    testHooks.afterShareLock = async () => {
      testHooks._shareEnteredResolve?.();
      return releasePromise;
    };
    testHooks._sharePid = undefined;
    testHooks._waitingPid = undefined;
  };
  resetEntryHooks();
  testHooks.reset = resetEntryHooks;
} else {
  testHooks = Object.freeze({});
}
export { testHooks };

const SORT_COLUMN_MAP = Object.freeze({ date: 'date', createdAt: 'created_at', amount: 'amount' });

// Shared transaction lock used by entry writers. Staged migrations 008/009
// take the matching exclusive lock before locking tables, pausing new writes
// and draining in-flight writes before migration work begins.
const MIGRATION_WRITE_GATE_CLASS = 741205;
const MIGRATION_WRITE_GATE_ID = 92008;

function resolveDb(db) {
  const target = db ?? getPool();
  if (!target) throw new ApiError(503, 'Database is not available', 'DATABASE_UNAVAILABLE');
  return target;
}

function formatDateOnly(value) {
  if (value instanceof Date) {
    return `${value.getFullYear()}-${String(value.getMonth() + 1).padStart(2, '0')}-${String(value.getDate()).padStart(2, '0')}`;
  }
  return typeof value === 'string' ? value.slice(0, 10) : value;
}

function toEntryDto(row) {
  return {
    id: row.id,
    userId: row.user_id,
    year: Number(row.year),
    month: Number(row.month),
    date: formatDateOnly(row.date),
    massTypeId: row.mass_type_id ?? null,
    type: row.type ?? null,
    offeredBy: row.offered_by ?? null,
    remark: row.remark ?? null,
    amount: Number(row.amount ?? 0),
    celebrated: Boolean(row.celebrated),
    celebratedOn: row.celebrated_on ? formatDateOnly(row.celebrated_on) : null,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function buildFilterConditions(userId, parishId, filters) {
  const conditions = ['user_id = $1', 'parish_id = $2'];
  const params = [userId, parishId];
  if (filters.year !== undefined) { params.push(filters.year); conditions.push(`year = $${params.length}`); }
  if (filters.month !== undefined) { params.push(filters.month); conditions.push(`month = $${params.length}`); }
  if (filters.type !== undefined) { params.push(filters.type); conditions.push(`type = $${params.length}`); }
  if (filters.search !== undefined) { params.push(`%${filters.search}%`); conditions.push(`(COALESCE(remark, '') ILIKE $${params.length} OR COALESCE(offered_by, '') ILIKE $${params.length})`); }
  if (filters.dateFrom !== undefined) { params.push(filters.dateFrom); conditions.push(`date >= $${params.length}`); }
  if (filters.dateTo !== undefined) { params.push(filters.dateTo); conditions.push(`date <= $${params.length}`); }
  return { whereClause: conditions.join(' AND '), params };
}

async function lockCanonicalMassType(client, parishId, { massTypeId, type }) {
  if (massTypeId !== undefined) {
    const result = await client.query(
      `SELECT id, name FROM public.mass_types
       WHERE id = $1 AND parish_id = $2 FOR SHARE`,
      [massTypeId, parishId]
    );
    const massType = result.rows[0];
    if (!massType) {
      throw new ApiError(400, 'Selected mass type is not available in this parish', 'MASS_TYPE_NOT_FOUND');
    }
    if (type !== undefined && (type === null || type.toLowerCase() !== massType.name.toLowerCase())) {
      throw new ApiError(400, 'Mass Type ID and name do not match', 'MASS_TYPE_MISMATCH');
    }
    return massType;
  }
  if (type === null || type === undefined) return null;
  const result = await client.query(
    `SELECT id, name FROM public.mass_types
     WHERE parish_id = $1 AND LOWER(name) = LOWER($2) FOR SHARE`,
    [parishId, type]
  );
  if (!result.rows[0]) {
    throw new ApiError(400, 'Selected mass type is not available in this parish', 'MASS_TYPE_NOT_FOUND');
  }
  return result.rows[0];
}

function hashEntryRequest(data) {
  return createHash('sha256').update(JSON.stringify(data), 'utf8').digest('hex');
}

async function acquireIdempotencyRecord(client, userId, parishId, key, requestHash) {
  const inserted = await client.query(
    `INSERT INTO public.entry_creation_idempotency
       (user_id, parish_id, idempotency_key, request_hash)
     VALUES ($1, $2, $3, $4)
     ON CONFLICT (user_id, parish_id, idempotency_key) DO NOTHING
     RETURNING idempotency_key`,
    [userId, parishId, key, requestHash]
  );
  if (inserted.rows[0]) return null;

  const existing = await client.query(
    `SELECT request_hash, response_body
     FROM public.entry_creation_idempotency
     WHERE user_id = $1 AND parish_id = $2 AND idempotency_key = $3
     FOR UPDATE`,
    [userId, parishId, key]
  );
  const record = existing.rows[0];
  if (!record) {
    throw new ApiError(503, 'Entry request could not be safely replayed', 'IDEMPOTENCY_RESULT_UNAVAILABLE');
  }
  if (record.request_hash !== requestHash) {
    throw new ApiError(409, 'Idempotency key was already used for a different request', 'IDEMPOTENCY_KEY_REUSED');
  }
  if (!record.response_body || typeof record.response_body !== 'object') {
    throw new ApiError(503, 'Entry request result is unavailable', 'IDEMPOTENCY_RESULT_UNAVAILABLE');
  }
  return record.response_body;
}

async function beginTransaction(db) {
  if (typeof db.connect !== 'function') {
    throw new ApiError(503, 'A transaction-capable database connection is required', 'DATABASE_UNAVAILABLE');
  }
  const client = await db.connect();
  try {
    await client.query('BEGIN');
    return client;
  } catch (error) {
    client.release(error);
    throw error;
  }
}

async function acquireMigrationWriteGate(client) {
  await client.query(
    'SELECT pg_catalog.pg_advisory_xact_lock_shared($1::integer, $2::integer)',
    [MIGRATION_WRITE_GATE_CLASS, MIGRATION_WRITE_GATE_ID]
  );
}

// All entry writes revalidate and hold identity rows after the shared gate.
// Identity-changing protected functions take the exclusive gate first, so a
// role, parish, deactivation or session revocation cannot race this write.
async function lockEntryWriteIdentity(client, userId, parishId, sessionId) {
  if (!sessionId) throw new ApiError(401, 'A verified active session is required', 'UNAUTHORIZED');
  try {
    await client.query(
      'SELECT public.protected_lock_entry_actor($1::uuid, $2::uuid, $3::uuid)',
      [userId, sessionId, parishId]
    );
  } catch (error) {
    if (error?.code === 'P0105') {
      throw new ApiError(401, 'Session is no longer active', 'INVALID_TOKEN');
    }
    if (error?.code === '42501') {
      throw new ApiError(403, 'Account membership or session is unavailable', 'ACCOUNT_UNAVAILABLE');
    }
    throw error;
  }
}

async function authorizeEntryWrite(client, userId, parishId, sessionId, entryId, operation, changesMassType = false) {
  try {
    await client.query(
      `SELECT public.protected_authorize_entry_write(
        $1::uuid, $2::uuid, $3::uuid, $4::uuid, $5::text, $6::boolean
      )`,
      [userId, sessionId, parishId, entryId, operation, changesMassType]
    );
  } catch (error) {
    if (error?.code === 'P0104') {
      throw new ApiError(404, 'Entry not found', 'ENTRY_NOT_FOUND');
    }
    if (error?.code === 'P0114') {
      throw new ApiError(409, 'This entry is selected for historical reconciliation and cannot be changed in that way', 'ENTRY_RECONCILIATION_LOCKED');
    }
    if (error?.code === 'P0105') {
      throw new ApiError(401, 'Session is no longer active', 'INVALID_TOKEN');
    }
    if (error?.code === '42501') {
      throw new ApiError(403, 'Account membership or session is unavailable', 'ACCOUNT_UNAVAILABLE');
    }
    throw error;
  }
}

export async function createEntry(userId, parishId, data, dbOverride = null, idempotencyKey = null, sessionId = null) {
  requireParishId(parishId);
  if (
    data.massTypeId === undefined &&
    (typeof data.type !== 'string' || data.type.trim().length === 0)
  ) {
    throw new ApiError(400, 'A parish Mass Type ID or non-empty Mass Type name is required', 'MASS_TYPE_REQUIRED');
  }
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db, { entryLinks: true, entryIdempotency: Boolean(idempotencyKey) });
  const client = await beginTransaction(db);
  let releaseError;
  try {
    if (process.env.NODE_ENV === 'test') {
      const waiting = await client.query('SELECT pg_backend_pid() AS pid');
      testHooks._waitingPid = waiting.rows[0].pid;
    }
    await acquireMigrationWriteGate(client);
    if (idempotencyKey) {
      await client.query(
        'SELECT pg_catalog.pg_advisory_xact_lock(741206, pg_catalog.hashtext($1::text))',
        [`entry:${userId}:${parishId}:${idempotencyKey}`]
      );
    }
    await lockEntryWriteIdentity(client, userId, parishId, sessionId);
    if (idempotencyKey) {
      const replay = await acquireIdempotencyRecord(
        client, userId, parishId, idempotencyKey, hashEntryRequest(data)
      );
      if (replay) {
        const commitResult = await client.query('COMMIT');
        if (commitResult.command !== 'COMMIT') {
          throw new ApiError(503, 'Entry replay could not be committed', 'TRANSACTION_COMMIT_FAILED');
        }
        return replay;
      }
    }
    const entryId = randomUUID();
    await authorizeEntryWrite(client, userId, parishId, sessionId, entryId, 'INSERT');
    const massType = await lockCanonicalMassType(client, parishId, data);
    if (massType && process.env.NODE_ENV === 'test') {
      const holder = await client.query('SELECT pg_backend_pid() AS pid');
      testHooks._sharePid = holder.rows[0].pid;
      await (testHooks.afterShareLock?.() ?? Promise.resolve());
    }
    const result = await client.query(
      `INSERT INTO public.entries
         (id, user_id, parish_id, mass_type_id, year, month, date, type, offered_by,
          remark, amount, celebrated, celebrated_on)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)
         RETURNING id, user_id, parish_id, mass_type_id, year, month, date, type, offered_by, remark,
                 amount, celebrated, celebrated_on, created_at, updated_at`,
      [entryId, userId, parishId, massType?.id ?? null, data.year, data.month, data.date,
       massType?.name ?? null, data.offeredBy ?? null, data.remark ?? null,
       data.amount ?? 0, Boolean(data.celebrated), data.celebratedOn ?? null]
    );
    const entry = toEntryDto(result.rows[0]);
    if (idempotencyKey) {
      const stored = await client.query(
        `UPDATE public.entry_creation_idempotency
         SET response_body = $1::jsonb, completed_at = NOW()
         WHERE user_id = $2 AND parish_id = $3 AND idempotency_key = $4`,
        [JSON.stringify(entry), userId, parishId, idempotencyKey]
      );
      if (stored.rowCount !== 1) {
        throw new ApiError(503, 'Entry result could not be stored safely', 'IDEMPOTENCY_RESULT_UNAVAILABLE');
      }
    }
    const commitResult = await client.query('COMMIT');
    if (commitResult.command !== 'COMMIT') {
      throw new ApiError(503, 'Entry could not be committed', 'TRANSACTION_COMMIT_FAILED');
    }
    return entry;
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

export async function listEntries(userId, parishId, filters, dbOverride = null) {
  requireParishId(parishId);
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db, { entryLinks: true });
  const { whereClause, params } = buildFilterConditions(userId, parishId, filters);
  const countResult = await queryWithRetry(db, `SELECT COUNT(*)::int AS total FROM public.entries WHERE ${whereClause}`, params);
  const total = Number(countResult.rows[0]?.total ?? 0);
  const limit = filters.limit;
  const page = filters.page;
  const offset = (page - 1) * limit;
  const sortCol = SORT_COLUMN_MAP[filters.sortBy] ?? 'date';
  const sortDir = filters.sortOrder === 'asc' ? 'ASC' : 'DESC';
  const listParams = [...params, limit, offset];
  const rowsResult = await queryWithRetry(
    db,
    `SELECT id, user_id, mass_type_id, year, month, date, type, offered_by, remark, amount,
            celebrated, celebrated_on, created_at, updated_at
     FROM public.entries WHERE ${whereClause}
     ORDER BY ${sortCol} ${sortDir}, created_at DESC
     LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`,
    listParams
  );
  return {
    entries: rowsResult.rows.map(toEntryDto),
    pagination: { page, limit, total, totalPages: total === 0 ? 0 : Math.ceil(total / limit) },
  };
}

export async function getEntryById(userId, parishId, entryId, dbOverride = null) {
  requireParishId(parishId);
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db, { entryLinks: true });
  const result = await queryWithRetry(
    db,
    `SELECT id, user_id, mass_type_id, year, month, date, type, offered_by, remark, amount,
            celebrated, celebrated_on, created_at, updated_at
     FROM public.entries WHERE id = $1 AND user_id = $2 AND parish_id = $3 LIMIT 1`,
    [entryId, userId, parishId]
  );
  if (!result.rows[0]) throw new ApiError(404, 'Entry not found', 'ENTRY_NOT_FOUND');
  return toEntryDto(result.rows[0]);
}

export async function updateEntry(userId, parishId, entryId, updates, dbOverride = null, sessionId = null) {
  requireParishId(parishId);
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db, { entryLinks: true });
  const client = await beginTransaction(db);
  let releaseError;
  try {
    await acquireMigrationWriteGate(client);
    await lockEntryWriteIdentity(client, userId, parishId, sessionId);
    const changesMassType = updates.massTypeId !== undefined || updates.type !== undefined;
    const resolvedMassType = changesMassType
      ? await lockCanonicalMassType(client, parishId, updates)
      : null;
    await authorizeEntryWrite(client, userId, parishId, sessionId, entryId, 'UPDATE',
      changesMassType);
    const existing = await client.query(
      `SELECT id, mass_type_id, type FROM public.entries WHERE id = $1 AND user_id = $2 AND parish_id = $3`,
      [entryId, userId, parishId]
    );
    if (!existing.rows[0]) throw new ApiError(404, 'Entry not found', 'ENTRY_NOT_FOUND');
    if (
      updates.type === null &&
      (existing.rows[0].mass_type_id !== null || existing.rows[0].type !== null)
    ) {
      throw new ApiError(400, 'An existing Mass Type snapshot cannot be cleared', 'MASS_TYPE_SNAPSHOT_REQUIRED');
    }

    const allowedFields = [
      ['year', 'year'], ['month', 'month'], ['date', 'date'],
      ['offeredBy', 'offered_by'], ['remark', 'remark'], ['amount', 'amount'],
      ['celebrated', 'celebrated'], ['celebratedOn', 'celebrated_on'],
    ];
    const setClauses = [];
    const params = [];
    for (const [key, column] of allowedFields) {
      if (updates[key] === undefined) continue;
      params.push(updates[key]);
      setClauses.push(`${column} = $${params.length}`);
    }
    if (changesMassType) {
      params.push(resolvedMassType?.id ?? null);
      setClauses.push(`mass_type_id = $${params.length}`);
      params.push(resolvedMassType?.name ?? null);
      setClauses.push(`type = $${params.length}`);
    }
    if (setClauses.length === 0) throw new ApiError(400, 'At least one field must be provided for update', 'VALIDATION_ERROR');
    params.push(entryId, userId, parishId);
    const result = await client.query(
      `UPDATE public.entries SET ${setClauses.join(', ')}
       WHERE id = $${params.length - 2} AND user_id = $${params.length - 1}
         AND parish_id = $${params.length}
       RETURNING id, user_id, parish_id, mass_type_id, year, month, date, type, offered_by, remark,
                 amount, celebrated, celebrated_on, created_at, updated_at`,
      params
    );
    if (!result.rows[0]) throw new ApiError(404, 'Entry not found', 'ENTRY_NOT_FOUND');
    const commitResult = await client.query('COMMIT');
    if (commitResult.command !== 'COMMIT') {
      throw new ApiError(503, 'Entry update could not be committed', 'TRANSACTION_COMMIT_FAILED');
    }
    return toEntryDto(result.rows[0]);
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

export async function deleteEntry(userId, parishId, entryId, dbOverride = null, sessionId = null) {
  requireParishId(parishId);
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);
  const client = await beginTransaction(db);
  let releaseError;
  try {
    await acquireMigrationWriteGate(client);
    await lockEntryWriteIdentity(client, userId, parishId, sessionId);
    await authorizeEntryWrite(client, userId, parishId, sessionId, entryId, 'DELETE');
    const result = await client.query(
      `DELETE FROM public.entries WHERE id = $1 AND user_id = $2 AND parish_id = $3 RETURNING id`,
      [entryId, userId, parishId]
    );
    if (!result.rows[0]) throw new ApiError(404, 'Entry not found', 'ENTRY_NOT_FOUND');
    const commitResult = await client.query('COMMIT');
    if (commitResult.command !== 'COMMIT') {
      throw new ApiError(503, 'Entry deletion could not be committed', 'TRANSACTION_COMMIT_FAILED');
    }
    return { id: result.rows[0].id };
  } catch (error) {
    try {
      await client.query('ROLLBACK');
    } catch (rollbackError) {
      releaseError = rollbackError;
      if (error && typeof error === 'object') error.rollbackFailed = true;
    }
    if (error?.code === '23503' && error?.constraint === 'historical_reconciliation_selections_entry_parish_fk') {
      throw new ApiError(409, 'This entry is selected for historical reconciliation and cannot be deleted', 'ENTRY_RECONCILIATION_LOCKED');
    }
    throw error;
  } finally {
    client.release(releaseError);
  }
}

export async function getEntryStats(userId, parishId, filters = {}, dbOverride = null) {
  requireParishId(parishId);
  const db = resolveDb(dbOverride);
  await assertTenantSchema(db);
  const { whereClause, params } = buildFilterConditions(userId, parishId, filters);
  const summaryResult = await queryWithRetry(db,
    `SELECT COUNT(*)::int AS total_entries,
            COALESCE(SUM(amount), 0)::numeric(12,2) AS total_amount,
            COUNT(*) FILTER (WHERE celebrated = TRUE)::int AS total_celebrated,
            COUNT(*) FILTER (WHERE celebrated = FALSE)::int AS total_pending
       FROM public.entries WHERE ${whereClause}`, params);
  const byYearResult = await queryWithRetry(db,
    `SELECT year, COUNT(*)::int AS total_entries,
            COALESCE(SUM(amount), 0)::numeric(12,2) AS total_amount,
            COUNT(*) FILTER (WHERE celebrated = TRUE)::int AS total_celebrated,
            COUNT(*) FILTER (WHERE celebrated = FALSE)::int AS total_pending
       FROM public.entries WHERE ${whereClause} GROUP BY year ORDER BY year DESC`, params);
  const byMonthResult = await queryWithRetry(db,
    `SELECT year, month, COUNT(*)::int AS total_entries,
            COALESCE(SUM(amount), 0)::numeric(12,2) AS total_amount,
            COUNT(*) FILTER (WHERE celebrated = TRUE)::int AS total_celebrated,
            COUNT(*) FILTER (WHERE celebrated = FALSE)::int AS total_pending
       FROM public.entries WHERE ${whereClause}
       GROUP BY year, month ORDER BY year DESC, month DESC`, params);
  const summary = summaryResult.rows[0] ?? {};
  return {
    totalEntries: Number(summary.total_entries ?? 0),
    totalAmount: Number(summary.total_amount ?? 0),
    totalCelebrated: Number(summary.total_celebrated ?? 0),
    totalPending: Number(summary.total_pending ?? 0),
    byYear: byYearResult.rows.map((row) => ({ year: Number(row.year), totalEntries: Number(row.total_entries), totalAmount: Number(row.total_amount), totalCelebrated: Number(row.total_celebrated), totalPending: Number(row.total_pending) })),
    byMonth: byMonthResult.rows.map((row) => ({ year: Number(row.year), month: Number(row.month), totalEntries: Number(row.total_entries), totalAmount: Number(row.total_amount), totalCelebrated: Number(row.total_celebrated), totalPending: Number(row.total_pending) })),
  };
}
