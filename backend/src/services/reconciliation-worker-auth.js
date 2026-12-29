import { ApiError } from '../utils/apiError.js';
import { verifyWorkerAccessToken } from '../utils/jwt.js';

export function createReconciliationWorkerAuth(config, db) {
  if (!config || !db || typeof db.query !== 'function') {
    throw new Error('Reconciliation worker authentication dependencies are unavailable');
  }
  return async (req, _res, next) => {
    try {
      const values = req.rawHeaders ?? [];
      let authorizationCount = 0;
      for (let index = 0; index < values.length; index += 2) {
        if (String(values[index]).toLowerCase() === 'authorization') authorizationCount += 1;
      }
      const authorization = req.headers.authorization;
      if (
        authorizationCount !== 1 || typeof authorization !== 'string' ||
        !/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(authorization)
      ) {
        return next(new ApiError(401, 'Authentication required', 'UNAUTHORIZED'));
      }

      const token = authorization.slice('Bearer '.length);
      const claims = verifyWorkerAccessToken(token, config);
      const result = await db.query(
        `SELECT u.id, u.role, u.parish_id, p.status AS parish_status, rt.id AS active_session_id
         FROM public.refresh_tokens rt
         INNER JOIN public.users u ON u.id = rt.user_id
         LEFT JOIN public.parishes p ON p.id = u.parish_id
         WHERE rt.id = $1 AND rt.user_id = $2
           AND rt.revoked_at IS NULL AND rt.expires_at > pg_catalog.now()
         LIMIT 1`,
        [claims.sid, claims.sub]
      );
      const current = result.rows[0];
      if (!current || current.active_session_id !== claims.sid) {
        return next(new ApiError(401, 'Invalid or expired access token', 'INVALID_TOKEN'));
      }
      if (
        !['platform_operator', 'admin', 'user'].includes(current.role) ||
        (current.role === 'platform_operator' && current.parish_id !== null) ||
        (current.role !== 'platform_operator' &&
          (!current.parish_id || current.parish_status !== 'active'))
      ) {
        return next(new ApiError(403, 'Account membership is unavailable', 'ACCOUNT_UNAVAILABLE'));
      }

      // Only database-derived identity is placed in request context. JWT role,
      // parish, X-Actor-ID and request-body identity fields are never consulted.
      req.auth = Object.freeze({
        userId: current.id,
        role: current.role,
        parishId: current.parish_id,
        // Preserve the exact sid whose refresh-token row was just verified.
        // Database operation functions revalidate this same session; no body
        // field or forwarded actor header is authoritative.
        sessionId: claims.sid,
      });
      return next();
    } catch (error) {
      return next(error);
    }
  };
}

export function requireWorkerRoles(...roles) {
  return (req, _res, next) => {
    if (!req.auth) return next(new ApiError(401, 'Authentication required', 'UNAUTHORIZED'));
    if (!roles.includes(req.auth.role)) {
      return next(new ApiError(403, 'Insufficient permissions', 'FORBIDDEN'));
    }
    return next();
  };
}
