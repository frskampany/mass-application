import { Router } from 'express';
import { createReconciliationController } from '../controllers/reconciliation.controller.js';
import { authenticate } from '../middleware/auth.js';

export function createReconciliationRouter(config, { db = null } = {}) {
  const router = Router();
  const controller = createReconciliationController(config);

  // Express authenticates first; the worker independently verifies the same
  // original bearer token and active session on every protected route.
  router.get('/worker-health', authenticate(config, { db }), controller.workerHealth);
  router.post('/operations', authenticate(config, { db }), controller.operation);
  router.get('/inventory', authenticate(config, { db }), controller.inventory);
  router.get('/mass-types', authenticate(config, { db }), controller.catalogue);
  router.get('/batches/:batchId/:batchVersion', authenticate(config, { db }), controller.batchStatus);
  return router;
}
