import { Router } from 'express';
import { createParishController } from '../controllers/parish.controller.js';
import { authenticate, authorize } from '../middleware/auth.js';

export function createParishRouter(config, { db = null } = {}) {
  const router = Router();
  const controller = createParishController({ db });
  router.use(authenticate(config, { db }));
  router.use(authorize('platform_operator'));

  router.get('/', controller.list);
  router.post('/', controller.create);
  router.put('/:parishId', controller.update);
  router.post('/:parishId/first-admin-invitation', controller.firstAdminInvitation);

  return router;
}

export function createInvitationRouter(config, { db = null } = {}) {
  const router = Router();
  const controller = createParishController({ db });
  router.post('/', authenticate(config, { db }), authorize('admin'), controller.memberInvitation);
  router.delete(
    '/:id',
    authenticate(config, { db }),
    authorize('platform_operator', 'admin'),
    controller.revoke
  );
  return router;
}
