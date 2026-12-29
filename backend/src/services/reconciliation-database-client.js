import { ApiError } from '../utils/apiError.js';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function requireUuid(value, field) {
  if (typeof value !== 'string' || !UUID.test(value)) {
    throw new ApiError(400, `${field} must be a UUID`, 'VALIDATION_ERROR');
  }
}

function firstJson(result) {
  const value = result.rows?.[0]?.result;
  if (value === undefined || value === null) {
    throw new ApiError(503, 'Reconciliation database returned no result', 'RECONCILIATION_RESULT_UNAVAILABLE');
  }
  return value;
}

function mapDatabaseError(error) {
  const statusByCode = {
    '22023': 400,
    '23514': 409,
    '42501': 403,
    P0104: 404,
    P0130: 409,
    P0131: 503,
  };
  const codeBySqlState = {
    '22023': 'RECONCILIATION_VALIDATION_ERROR',
    '23514': 'RECONCILIATION_STATE_CONFLICT',
    '42501': 'FORBIDDEN',
    P0104: 'RECONCILIATION_RESOURCE_NOT_FOUND',
    P0130: 'IDEMPOTENCY_KEY_REUSED',
    P0131: 'RECONCILIATION_RESULT_UNAVAILABLE',
  };
  const status = statusByCode[error?.code] ?? 503;
  throw new ApiError(
    status,
    status === 403 ? 'Reconciliation authorization failed'
      : status === 404 ? 'Reconciliation resource was not found'
        : status === 409 ? 'Reconciliation request conflicts with current state'
          : status === 400 ? 'Reconciliation request is invalid'
            : 'Reconciliation service is temporarily unavailable',
    codeBySqlState[error?.code] ?? 'RECONCILIATION_DATABASE_UNAVAILABLE'
  );
}

async function safeQuery(db, sql, values) {
  try {
    return await db.query(sql, values);
  } catch (error) {
    mapDatabaseError(error);
  }
}

/** Calls only fixed, migration-owned SECURITY DEFINER functions. */
export function createReconciliationDatabaseClient(db) {
  if (!db || typeof db.query !== 'function') throw new Error('Dedicated reconciliation database client is required');

  return Object.freeze({
    async executeOperation(actor, operation) {
      requireUuid(actor?.userId, 'actor userId');
      requireUuid(actor?.sessionId, 'actor sessionId');
      const result = await safeQuery(db,
        `SELECT public.execute_historical_reconciliation_operation(
          $1::uuid, $2::uuid, $3::uuid, $4::integer, $5::text,
          $6::uuid, $7::uuid, $8::integer, $9::jsonb
        ) AS result`,
        [actor.userId, actor.sessionId, operation.operationId,
          operation.canonicalizationVersion, operation.operation,
          operation.parishId, operation.batchId ?? null,
          operation.batchVersion ?? null, JSON.stringify(operation.payload)]
      );
      return firstJson(result);
    },

    async inventory(actor, parishId, cursor, limit) {
      requireUuid(actor?.userId, 'actor userId');
      requireUuid(actor?.sessionId, 'actor sessionId');
      requireUuid(parishId, 'parishId');
      if (cursor !== null) requireUuid(cursor, 'cursor');
      const result = await safeQuery(db,
        `SELECT public.get_historical_entry_inventory_page_v2(
          $1::uuid, $2::uuid, $3::uuid, $4::uuid, $5::integer
        ) AS result`,
        [actor.userId, actor.sessionId, parishId, cursor, limit]
      );
      return firstJson(result);
    },

    async catalogue(actor, parishId, cursor, limit) {
      requireUuid(actor?.userId, 'actor userId');
      requireUuid(actor?.sessionId, 'actor sessionId');
      requireUuid(parishId, 'parishId');
      if (cursor !== null) requireUuid(cursor, 'cursor');
      const result = await safeQuery(db,
        `SELECT public.get_historical_reconciliation_mass_type_catalogue_page_v2(
          $1::uuid, $2::uuid, $3::uuid, $4::uuid, $5::integer
        ) AS result`,
        [actor.userId, actor.sessionId, parishId, cursor, limit]
      );
      return firstJson(result);
    },

    async batchStatus(actor, parishId, batchId, batchVersion) {
      requireUuid(actor?.userId, 'actor userId');
      requireUuid(actor?.sessionId, 'actor sessionId');
      requireUuid(parishId, 'parishId');
      requireUuid(batchId, 'batchId');
      const result = await safeQuery(db,
        `SELECT public.get_historical_reconciliation_batch_status_v1(
          $1::uuid, $2::uuid, $3::uuid, $4::uuid, $5::integer
        ) AS result`,
        [actor.userId, actor.sessionId, parishId, batchId, batchVersion]
      );
      return firstJson(result);
    },
  });
}
