import { Router } from 'express';
import rateLimit from 'express-rate-limit';
import { createAuthController } from '../controllers/auth.controller.js';
import { authenticate } from '../middleware/auth.js';

function createAuthRateLimiter(maxRequests) {
  return rateLimit({
    windowMs: 15 * 60 * 1000,
    max: maxRequests,
    standardHeaders: true,
    legacyHeaders: false,
    message: {
      success: false,
      error: {
        code: 'RATE_LIMIT_EXCEEDED',
        message: 'Too many authentication attempts, please try again later.',
      },
    },
  });
}

export function createAuthRouter(config, { db = null } = {}) {
  const router = Router();
  const controller = createAuthController(config, { db });

  const registerLimiter = createAuthRateLimiter(10);
  const loginLimiter = createAuthRateLimiter(15);

  router.post('/register', registerLimiter, controller.register);
  router.post('/login', loginLimiter, controller.login);
  router.post('/refresh', loginLimiter, controller.refresh);
  router.post('/logout', authenticate(config, { db }), controller.logout);
  router.get('/me', authenticate(config, { db }), controller.me);

  return router;
}
