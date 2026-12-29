import { ApiError } from '../utils/apiError.js';
import { createReconciliationDatabaseClient } from './reconciliation-database-client.js';

function assertParishScope(actor, parishId) {
  // Parish members cannot select another tenant. A platform operator has no
  // parish membership and may select a target only for database revalidation.
  if (actor.role === 'platform_operator') return;
  if (!actor.parishId || actor.parishId !== parishId) {
    throw new ApiError(403, 'The requested parish is unavailable', 'PARISH_SCOPE_FORBIDDEN');
  }
}

export function createReconciliationWorkerOperations(db) {
  const database = createReconciliationDatabaseClient(db);
  return Object.freeze({
    async execute(actor, operation) {
      assertParishScope(actor, operation.parishId);
      return database.executeOperation(actor, operation);
    },
    async inventory(actor, query) {
      const parishId = query.parishId ?? actor.parishId;
      if (!parishId) throw new ApiError(400, 'parishId is required for platform-operator inventory', 'VALIDATION_ERROR');
      assertParishScope(actor, parishId);
      return database.inventory(actor, parishId, query.cursor ?? null, query.limit ?? 50);
    },
    async catalogue(actor, query) {
      const parishId = query.parishId ?? actor.parishId;
      if (!parishId) throw new ApiError(400, 'parishId is required for platform-operator catalogue access', 'VALIDATION_ERROR');
      assertParishScope(actor, parishId);
      return database.catalogue(actor, parishId, query.cursor ?? null, query.limit ?? 50);
    },
    async batchStatus(actor, scope) {
      const parishId = scope.parishId ?? actor.parishId;
      if (!parishId) throw new ApiError(400, 'parishId is required for platform-operator batch access', 'VALIDATION_ERROR');
      assertParishScope(actor, parishId);
      return database.batchStatus(actor, parishId, scope.batchId, scope.batchVersion);
    },
  });
}
