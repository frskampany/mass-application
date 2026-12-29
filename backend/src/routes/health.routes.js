import { Router } from 'express';
import { createHealthController } from '../controllers/health.controller.js';

export function createHealthRouter(config) {
  const router = Router();
  const controller = createHealthController(config);

  router.get('/health', controller.getHealth);
  router.get('/health/db', controller.getDbHealth);

  return router;
}
