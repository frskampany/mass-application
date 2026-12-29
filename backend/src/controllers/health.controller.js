import { asyncHandler } from '../utils/asyncHandler.js';
import { getDatabaseHealth, getSystemHealth } from '../services/health.service.js';

export function createHealthController(config) {
  const getHealth = asyncHandler(async (_req, res) => {
    const payload = await getSystemHealth(config.nodeEnv);
    res.status(200).json(payload);
  });

  const getDbHealth = asyncHandler(async (_req, res) => {
    const payload = await getDatabaseHealth();
    const statusCode = payload.database.connected ? 200 : 503;
    res.status(statusCode).json(payload);
  });

  return {
    getHealth,
    getDbHealth,
  };
}
