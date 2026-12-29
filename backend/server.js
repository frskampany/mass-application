import { loadEnv } from './src/config/env.js';
import { closePool, initPool, preWarmPool } from './src/config/database.js';
import { createApp } from './src/app.js';

const env = loadEnv();

initPool(env.databaseUrl, env.nodeEnv);

const app = createApp(env);

const server = app.listen(env.port, '0.0.0.0', () => {
  console.log(
    `[server] Mass Register API v2.0.0 listening on port ${env.port} (${env.nodeEnv})`
  );
  if (!env.databaseUrl) {
    console.warn(
      '[server] DATABASE_URL is not set; PostgreSQL health check will report not_configured.'
    );
  } else {
    // Pre-warm one pool connection in the background (non-fatal).
    // This amortises the Neon cold-start cost before the first real mobile request.
    preWarmPool(initPool(env.databaseUrl, env.nodeEnv)).catch(() => {});
  }
});

let isShuttingDown = false;

async function shutdown(signal) {
  if (isShuttingDown) {
    return;
  }
  isShuttingDown = true;
  console.log(`[server] Received ${signal}. Shutting down gracefully...`);

  server.close(async (err) => {
    if (err) {
      console.error('[server] Error closing HTTP server:', err.message);
    }
    try {
      await closePool();
      console.log('[server] Database pool closed.');
      process.exit(err ? 1 : 0);
    } catch (poolErr) {
      console.error('[server] Error closing database pool:', poolErr.message);
      process.exit(1);
    }
  });

  // Force exit if graceful shutdown stalls
  setTimeout(() => {
    console.error('[server] Graceful shutdown timed out. Exiting.');
    process.exit(1);
  }, 10_000).unref();
}

process.on('SIGINT', () => shutdown('SIGINT'));
process.on('SIGTERM', () => shutdown('SIGTERM'));
