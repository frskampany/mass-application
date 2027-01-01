import { asyncHandler } from '../utils/asyncHandler.js';
import { ApiError } from '../utils/apiError.js';
import {
  requestWorkerBatchStatus,
  requestWorkerCatalogue,
  requestWorkerHealth,
  requestWorkerInventory,
  requestWorkerOperation,
} from '../services/reconciliation-worker-client.js';
import {
  parseBatchStatusParams,
  parseInventoryQuery,
  parseReconciliationOperation,
} from '../validators/reconciliation-operation.validator.js';

const WORKER_ERROR_MESSAGES = Object.freeze({
  INVALID_TOKEN: 'Please refresh your session or sign in again',
  LEGACY_TOKEN_REAUTH_REQUIRED: 'Please refresh your session or sign in again',
  ACCOUNT_UNAVAILABLE: 'Your account membership is unavailable',
  UNAUTHORIZED: 'Authentication required',
  FORBIDDEN: 'Insufficient permissions',
});

export function createReconciliationController(config) {
  function requireWorker() {
    if (!config.reconciliationClient) {
      throw new ApiError(503, 'Historical reconciliation is disabled on this demo deployment', 'RECONCILIATION_WORKER_DISABLED');
    }
  }
  async function proxyResult(res, result) {
    if (result.status < 200 || result.status >= 300 || result.body?.success !== true) {
      const code = typeof result.body?.error?.code === 'string' && /^[A-Z][A-Z0-9_]{0,63}$/.test(result.body.error.code)
        ? result.body.error.code : 'WORKER_REQUEST_FAILED';
      const status = [400, 401, 403, 404, 409, 422, 429].includes(result.status) ? result.status : 502;
      const error = new ApiError(status,
        Object.hasOwn(WORKER_ERROR_MESSAGES, code) ? WORKER_ERROR_MESSAGES[code] : 'Reconciliation request failed',
        code);
      error.requestId = result.requestId;
      throw error;
    }
    return res.status(result.status).json({ success: true, result: result.body.result, requestId: result.requestId });
  }

  const workerHealth = asyncHandler(async (req, res) => {
    requireWorker();
    const result = await requestWorkerHealth(config.reconciliationClient, req.headers.authorization);
    if (result.status !== 200) {
      const code = typeof result.body?.error?.code === 'string'
        ? result.body.error.code
        : 'WORKER_REQUEST_FAILED';
      const allowedStatus = [401, 403, 404].includes(result.status) ? result.status : 502;
      const error = new ApiError(
        allowedStatus,
        WORKER_ERROR_MESSAGES[code] ?? 'Reconciliation worker request failed',
        Object.hasOwn(WORKER_ERROR_MESSAGES, code) ? code : 'WORKER_REQUEST_FAILED'
      );
      error.requestId = result.requestId;
      throw error;
    }
    if (result.body?.success !== true || result.body?.status !== 'ready') {
      throw new ApiError(502, 'Worker response was invalid', 'WORKER_INVALID_RESPONSE');
    }
    res.status(200).json({ success: true, status: 'ready', requestId: result.requestId });
  });

  const operation = asyncHandler(async (req, res) => {
    requireWorker();
    const parsed = parseReconciliationOperation(req.body);
    return proxyResult(res, await requestWorkerOperation(config.reconciliationClient, req.headers.authorization, parsed));
  });
  const inventory = asyncHandler(async (req, res) => {
    requireWorker();
    const query = parseInventoryQuery(req.query);
    return proxyResult(res, await requestWorkerInventory(config.reconciliationClient, req.headers.authorization, query));
  });
  const catalogue = asyncHandler(async (req, res) => {
    requireWorker();
    const query = parseInventoryQuery(req.query);
    return proxyResult(res, await requestWorkerCatalogue(config.reconciliationClient, req.headers.authorization, query));
  });
  const batchStatus = asyncHandler(async (req, res) => {
    requireWorker();
    const scope = parseBatchStatusParams(req.params, req.query);
    return proxyResult(res, await requestWorkerBatchStatus(config.reconciliationClient,
      req.headers.authorization, scope.batchId, scope.batchVersion, scope.parishId));
  });
  return { workerHealth, operation, inventory, catalogue, batchStatus };
}
