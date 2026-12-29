import { Router } from 'express';
import { createEntryController } from '../controllers/entry.controller.js';
import { authenticate, requireParishMembership } from '../middleware/auth.js';

export function createEntryRouter(config, { db = null } = {}) {
  const router = Router();
  const controller = createEntryController({ db });

  // All entry routes require a valid authenticated JWT
  router.use(authenticate(config, { db }), requireParishMembership);

  // /stats must be registered before /:id
  router.get('/stats', controller.stats);
  router.post('/', controller.create);
  router.get('/', controller.list);
  router.get('/:id', controller.getById);
  router.put('/:id', controller.update);
  router.delete('/:id', controller.remove);

  return router;
}
