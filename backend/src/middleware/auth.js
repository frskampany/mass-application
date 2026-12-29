import { ApiError } from '../utils/apiError.js';
import { isLegacyAccessToken, verifyAccessToken } from '../utils/jwt.js';
import { getPool, queryWithRetry } from '../config/database.js';
import { assertTenantSchema } from '../utils/tenantSchema.js';

/**
 * Express middleware that requires a valid Bearer JWT access token.
 *
 * @param {{ jwtSecret?: string, jwtLegacyHs256Enabled?: boolean, jwtPublicKeys?: object, jwtClockToleranceSeconds?: number }} config
 */
export function authenticate(config, { db = null } = {}) {
  return async (req, _res, next) => {
    try {
      const authHeader = req.headers.authorization;
      if (!authHeader || !authHeader.startsWith('Bearer ')) {
        return next(new ApiError(401, 'Authentication required', 'UNAUTHORIZED'));
      }

      const token = authHeader.slice('Bearer '.length).trim();
      if (!token) {
        return next(new ApiError(401, 'Authentication required', 'UNAUTHORIZED'));
      }

      const payload = verifyAccessToken(token, config, { allowLegacy: true });
      const database = db ?? getPool();
      if (!database) {
        return next(new ApiError(503, 'Database is not available', 'DATABASE_UNAVAILABLE'));
      }
      await assertTenantSchema(database);
      const membershipResult = await queryWithRetry(
        database,
        `SELECT u.id, u.email, u.role, u.parish_id,
                p.name AS parish_name, p.status AS parish_status,
                rt.id AS active_session_id
         FROM public.users u
         LEFT JOIN public.parishes p ON p.id = u.parish_id
         LEFT JOIN public.refresh_tokens rt
           ON rt.id = $2 AND rt.user_id = u.id
          AND rt.revoked_at IS NULL AND rt.expires_at > pg_catalog.now()
         WHERE u.id = $1
         LIMIT 1`,
        [payload.sub, payload.sid ?? null]
      );
      const membership = membershipResult.rows[0];
      if (!membership) {
        return next(new ApiError(401, 'Invalid or expired access token', 'INVALID_TOKEN'));
      }
      // New RS256 tokens, and any legacy token carrying sid, are invalid as soon
      // as their exact refresh-token row is rotated, revoked, expired or missing.
      // Old HS256 tokens without sid are accepted only during the short legacy
      // overlap and cannot be session-bound; the worker rejects them entirely.
      if ((!isLegacyAccessToken(payload) || payload.sid) && !membership.active_session_id) {
        return next(new ApiError(401, 'Invalid or expired access token', 'INVALID_TOKEN'));
      }
      if (
        !['platform_operator', 'admin', 'user'].includes(membership.role) ||
        (membership.role === 'platform_operator' && membership.parish_id !== null) ||
        (membership.role !== 'platform_operator' &&
          (!membership.parish_id || membership.parish_status !== 'active'))
      ) {
        return next(new ApiError(403, 'Account membership is unavailable', 'ACCOUNT_UNAVAILABLE'));
      }

      // The token proves identity only. Current role and parish membership always
      // come from the database so role changes, deletion and parish deactivation take effect.
      req.auth = {
        userId: membership.id,
        // Preserve only the sid that was verified against this exact live
        // refresh-token row above. Legacy sid-less tokens remain read-only for
        // mutations that require a session-bound database authorization.
        sessionId: payload.sid ?? null,
        role: membership.role,
        email: membership.email,
        parishId: membership.parish_id,
        parishName: membership.parish_name,
      };

      return next();
    } catch (err) {
      return next(err);
    }
  };
}

/**
 * Express middleware that restricts access to users with one of the allowed roles.
 * Must be mounted after authenticate().
 *
 * @param {...string} allowedRoles
 */
export function authorize(...allowedRoles) {
  return (req, _res, next) => {
    if (!req.auth) {
      return next(new ApiError(401, 'Authentication required', 'UNAUTHORIZED'));
    }
    if (!allowedRoles.includes(req.auth.role)) {
      return next(new ApiError(403, 'Insufficient permissions', 'FORBIDDEN'));
    }
    return next();
  };
}

/** Blocks parish-scoped routes for platform operators and unassigned accounts. */
export function requireParishMembership(req, _res, next) {
  if (!req.auth?.parishId || req.auth.role === 'platform_operator') {
    return next(new ApiError(403, 'A parish membership is required for this operation', 'PARISH_MEMBERSHIP_REQUIRED'));
  }
  return next();
}
