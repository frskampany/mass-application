import { Router } from 'express';
import { createMassTypeController } from '../controllers/massType.controller.js';
import { authenticate, requireParishMembership } from '../middleware/auth.js';
import { authorize } from '../middleware/auth.js';

import { massTypeSchema, massTypeIdParamSchema } from '../validators/massType.validator.js';

export function createMassTypeRouter(config, { db = null } = {}) {
  const router = Router();
  const controller = createMassTypeController({ db });

  // All routes require authentication
  router.use(authenticate(config, { db }), requireParishMembership);

  // GET all mass types – any authenticated user
  router.get('/', controller.list);

  // Admin‑only routes
  router.post('/', authorize('admin'), controller.create);
  router.put('/:id', authorize('admin'), controller.update);
  router.delete('/:id', authorize('admin'), controller.remove);

  return router;
}
