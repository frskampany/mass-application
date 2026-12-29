import cors from 'cors';
import express from 'express';
import rateLimit from 'express-rate-limit';
import helmet from 'helmet';
import { errorHandler } from './middleware/errorHandler.js';
import { notFoundHandler } from './middleware/notFound.js';
import { createAuthRouter } from './routes/auth.routes.js';
import { createEntryRouter } from './routes/entry.routes.js';
import { createHealthRouter } from './routes/health.routes.js';
import { createMassTypeRouter } from './routes/mass-type.routes.js';
import { createInvitationRouter, createParishRouter } from './routes/parish.routes.js';
import { createReconciliationRouter } from './routes/reconciliation.routes.js';

/**
 * Creates and configures the Express application.
 *
 * @param {{ nodeEnv: string, frontendUrls: string[], jwtSecret?: string, jwtPrivateKey?: string, jwtActiveKid?: string, jwtPublicKeys?: object, jwtClockToleranceSeconds?: number, reconciliationClient?: object }} config
 * @param {{ db?: object | null }} [options]
 */
export function createApp(config, options = {}) {
  const app = express();

  app.set('trust proxy', 1);
  app.disable('x-powered-by');

  // Security headers
  app.use(helmet());

  // Configurable CORS
  const allowedOrigins = config.frontendUrls ?? [];
  app.use(
    cors({
      origin(origin, callback) {
        // Allow non-browser / same-origin requests (e.g. curl, health checks, mobile apps)
        if (!origin) {
          return callback(null, true);
        }
        if (allowedOrigins.length === 0) {
          return callback(null, config.nodeEnv !== 'production');
        }
        if (allowedOrigins.includes(origin)) {
          return callback(null, true);
        }
        return callback(new Error('CORS origin not allowed'));
      },
      credentials: true,
    })
  );

  // Rate limiting for /api routes
  const apiLimiter = rateLimit({
    windowMs: 15 * 60 * 1000,
    max: 100,
    standardHeaders: true,
    legacyHeaders: false,
    message: {
      success: false,
      error: {
        code: 'RATE_LIMIT_EXCEEDED',
        message: 'Too many requests, please try again later.',
      },
    },
  });

  app.use('/api/reconciliation', express.json({
    limit: config.reconciliationClient?.requestLimitBytes ?? 64 * 1024,
    strict: true,
  }));
  app.use(express.json({ limit: '100kb' }));
  app.use(express.urlencoded({ extended: false, limit: '100kb' }));

  app.use('/api', apiLimiter);
  app.use('/api', createHealthRouter(config));
  app.use('/api/reconciliation', createReconciliationRouter(config, { db: options.db ?? null }));
  app.use('/api/auth', createAuthRouter(config, { db: options.db ?? null }));
  app.use('/api/parishes', createParishRouter(config, { db: options.db ?? null }));
  app.use('/api/invitations', createInvitationRouter(config, { db: options.db ?? null }));
  app.use('/api/entries', createEntryRouter(config, { db: options.db ?? null }));
app.use('/api/mass-types', createMassTypeRouter(config, { db: options.db ?? null }));

  // 404 & centralized error handling
  app.use(notFoundHandler);
  app.use(errorHandler);

  return app;
}
