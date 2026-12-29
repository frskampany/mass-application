import { ApiError } from '../utils/apiError.js';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const HASH = /^[0-9a-f]{64}$/i;
const OPERATIONS = new Set([
  'coordinator.designate', 'coordinator.revoke',
  'reviewer.designate', 'reviewer.revoke',
  'rollback_operator.designate', 'rollback_operator.revoke',
  'batch.rollback_operator.replace',
  'batch.create', 'batch.replace', 'batch.sponsor', 'decision.submit',
  'batch.freeze', 'batch.approve', 'batch.apply', 'batch.rollback',
  'batch.close', 'batch.cancel',
]);

function invalid(message = 'Reconciliation request is invalid') {
  throw new ApiError(400, message, 'VALIDATION_ERROR');
}

function isObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function exactKeys(value, allowed, required = allowed) {
  if (!isObject(value)) invalid();
  const keys = Object.keys(value);
  if (keys.some((key) => !allowed.includes(key)) || required.some((key) => !Object.hasOwn(value, key))) invalid();
}

function uuid(value, label) {
  if (typeof value !== 'string' || !UUID.test(value)) invalid(`${label} must be a UUID`);
  return value.toLowerCase();
}

function rationale(value) {
  if (typeof value !== 'string' || value.length < 1 || value.length > 1000 || value.trim().length === 0) {
    invalid('Rationale must contain 1 to 1000 non-whitespace characters');
  }
  return value;
}

function batchScope(operation) {
  return !['coordinator.designate', 'coordinator.revoke', 'reviewer.designate',
    'reviewer.revoke', 'rollback_operator.designate', 'rollback_operator.revoke',
    'batch.create'].includes(operation);
}

function parsePayload(operation, payload) {
  switch (operation) {
    case 'coordinator.designate':
    case 'coordinator.revoke':
    case 'reviewer.designate':
    case 'reviewer.revoke':
    case 'rollback_operator.designate':
    case 'rollback_operator.revoke':
      exactKeys(payload, ['targetUserId', 'rationale']);
      return { targetUserId: uuid(payload.targetUserId, 'targetUserId'), rationale: rationale(payload.rationale) };
    case 'batch.rollback_operator.replace':
      exactKeys(payload, ['targetUserId', 'rationale']);
      return { targetUserId: uuid(payload.targetUserId, 'targetUserId'), rationale: rationale(payload.rationale) };
    case 'batch.create':
    case 'batch.replace': {
      exactKeys(payload, operation === 'batch.create'
        ? ['entryIds', 'rationale'] : ['entryIds', 'rationale', 'replacesVersion'],
        operation === 'batch.create' ? ['entryIds', 'rationale'] : ['entryIds', 'rationale', 'replacesVersion']);
      if (!Array.isArray(payload.entryIds) || payload.entryIds.length < 1 || payload.entryIds.length > 500) invalid('A batch must select between 1 and 500 entries');
      const entryIds = payload.entryIds.map((id) => uuid(id, 'entryId'));
      if (new Set(entryIds).size !== entryIds.length) invalid('Entry IDs must be unique');
      // The selected entries are a set; canonical v1 sorts them so retries
      // with equivalent set order produce the same database request hash.
      entryIds.sort();
      const result = { entryIds, rationale: rationale(payload.rationale) };
      if (operation === 'batch.replace') {
        if (!Number.isSafeInteger(payload.replacesVersion) || payload.replacesVersion < 1) invalid('replacesVersion must be a positive integer');
        result.replacesVersion = payload.replacesVersion;
      }
      return result;
    }
    case 'batch.sponsor':
    case 'batch.freeze':
    case 'batch.approve':
    case 'batch.close':
    case 'batch.cancel':
      exactKeys(payload, ['rationale']);
      return { rationale: rationale(payload.rationale) };
    case 'decision.submit':
      exactKeys(payload, ['entryId', 'decision', 'targetMassTypeId', 'rationale'], ['entryId', 'decision', 'rationale']);
      if (!['link', 'remain_unlinked'].includes(payload.decision)) invalid('decision is invalid');
      if (payload.decision === 'link' && !Object.hasOwn(payload, 'targetMassTypeId')) invalid('A link decision requires targetMassTypeId');
      if (payload.decision === 'remain_unlinked' && payload.targetMassTypeId !== undefined && payload.targetMassTypeId !== null) invalid('remain_unlinked cannot include a target');
      return {
        entryId: uuid(payload.entryId, 'entryId'), decision: payload.decision,
        targetMassTypeId: payload.decision === 'link' ? uuid(payload.targetMassTypeId, 'targetMassTypeId') : null,
        rationale: rationale(payload.rationale),
      };
    case 'batch.apply':
      exactKeys(payload, ['limit', 'rollbackOperatorUserId']);
      if (!Number.isSafeInteger(payload.limit) || payload.limit < 1 || payload.limit > 50) invalid('limit must be between 1 and 50');
      return { limit: payload.limit, rollbackOperatorUserId: uuid(payload.rollbackOperatorUserId, 'rollbackOperatorUserId') };
    case 'batch.rollback':
      exactKeys(payload, ['limit', 'rationale']);
      if (!Number.isSafeInteger(payload.limit) || payload.limit < 1 || payload.limit > 50) invalid('limit must be between 1 and 50');
      return { limit: payload.limit, rationale: rationale(payload.rationale) };
    default:
      invalid('Unknown reconciliation operation');
  }
}

export function parseReconciliationOperation(value) {
  exactKeys(value,
    ['operationId', 'canonicalizationVersion', 'operation', 'parishId', 'batchId', 'batchVersion', 'payload'],
    ['operationId', 'canonicalizationVersion', 'operation', 'parishId', 'payload']);
  const operation = value.operation;
  if (typeof operation !== 'string' || !OPERATIONS.has(operation)) invalid('Unknown reconciliation operation');
  if (value.canonicalizationVersion !== 1) invalid('Unsupported canonicalizationVersion');
  const parsed = {
    operationId: uuid(value.operationId, 'operationId'),
    canonicalizationVersion: 1,
    operation,
    parishId: uuid(value.parishId, 'parishId'),
    payload: parsePayload(operation, value.payload),
  };
  if (batchScope(operation)) {
    parsed.batchId = uuid(value.batchId, 'batchId');
    if (!Number.isSafeInteger(value.batchVersion) || value.batchVersion < 1) invalid('batchVersion must be a positive integer');
    parsed.batchVersion = value.batchVersion;
  } else if (value.batchId !== undefined || value.batchVersion !== undefined) {
    invalid('Unexpected batch scope');
  }
  return parsed;
}

export function parseInventoryQuery(query) {
  exactKeys(query, ['parishId', 'cursor', 'limit'], []);
  const result = {};
  if (query.parishId !== undefined) result.parishId = uuid(query.parishId, 'parishId');
  if (query.cursor !== undefined) result.cursor = uuid(query.cursor, 'cursor');
  if (query.limit !== undefined) {
    if (typeof query.limit !== 'string' || !/^[1-9][0-9]*$/.test(query.limit)) invalid('limit must be an integer');
    const limit = Number(query.limit);
    if (!Number.isSafeInteger(limit) || limit < 1 || limit > 100) invalid('limit must be between 1 and 100');
    result.limit = limit;
  }
  return result;
}

export function parseBatchStatusParams(params, query) {
  exactKeys(params, ['batchId', 'batchVersion']);
  exactKeys(query, ['parishId'], []);
  return {
    batchId: uuid(params.batchId, 'batchId'),
    batchVersion: typeof params.batchVersion === 'string' && /^[1-9][0-9]*$/.test(params.batchVersion)
      && Number.isSafeInteger(Number(params.batchVersion)) && Number(params.batchVersion) > 0
      ? Number(params.batchVersion) : invalid('batchVersion must be a positive integer'),
    parishId: query.parishId === undefined ? null : uuid(query.parishId, 'parishId'),
  };
}

export function isReconciliationOperation(value) {
  return OPERATIONS.has(value);
}

export function isSnapshotHash(value) {
  return typeof value === 'string' && HASH.test(value);
}
