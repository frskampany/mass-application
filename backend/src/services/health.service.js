import { checkDatabaseConnection } from '../config/database.js';

const API_VERSION = '2.0.0';

export async function getSystemHealth(nodeEnv) {
  const db = await checkDatabaseConnection();

  return {
    status: 'ok',
    version: API_VERSION,
    environment: nodeEnv,
    database: {
      status: db.status,
      connected: db.connected,
    },
    timestamp: new Date().toISOString(),
  };
}

export async function getDatabaseHealth() {
  const db = await checkDatabaseConnection();

  return {
    status: db.connected ? 'ok' : 'unavailable',
    database: {
      configured: db.configured,
      connected: db.connected,
      status: db.status,
      ...(db.latencyMs !== undefined ? { latencyMs: db.latencyMs } : {}),
    },
    timestamp: new Date().toISOString(),
  };
}
