import crypto from 'node:crypto';
import jwt from 'jsonwebtoken';
import { ApiError } from './apiError.js';

export const ACCESS_TOKEN_EXPIRY = '15m';
export const REFRESH_TOKEN_TTL_DAYS = 30;
export const JWT_ISSUER = 'mass-register-api';
export const JWT_AUDIENCE = 'mass-register-client';
export const JWT_CLOCK_TOLERANCE_SECONDS = 30;

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const KID_PATTERN = /^[A-Za-z0-9._-]{1,64}$/;
const LEGACY_TOKEN = Symbol('legacyHs256Token');

function requiredClaims(payload, requireSession) {
  if (
    !payload ||
    typeof payload.sub !== 'string' || !UUID_PATTERN.test(payload.sub) ||
    !Number.isSafeInteger(payload.iat) || payload.iat < 0 ||
    !Number.isSafeInteger(payload.exp) ||
    (requireSession && (typeof payload.sid !== 'string' || !UUID_PATTERN.test(payload.sid)))
  ) {
    throw new Error('Required claims are missing or invalid');
  }
  if (requireSession && payload.exp <= payload.iat) {
    throw new Error('Token lifetime is invalid');
  }
}

/** Signs new access tokens with the configured RS256 key and refresh-row session ID. */
export function signAccessToken(user, config, sessionId) {
  if (
    !user || typeof user.id !== 'string' || !UUID_PATTERN.test(user.id) ||
    !config || typeof config.jwtPrivateKey !== 'string' ||
    typeof config.jwtActiveKid !== 'string' || !KID_PATTERN.test(config.jwtActiveKid) ||
    typeof sessionId !== 'string' || !UUID_PATTERN.test(sessionId)
  ) {
    throw new Error('RS256 access-token signing is not configured');
  }

  return jwt.sign(
    {
      sub: user.id,
      role: user.role,
      email: user.email,
      sid: sessionId,
    },
    config.jwtPrivateKey,
    {
      algorithm: 'RS256',
      keyid: config.jwtActiveKid,
      expiresIn: ACCESS_TOKEN_EXPIRY,
      issuer: JWT_ISSUER,
      audience: JWT_AUDIENCE,
    }
  );
}

/**
 * Verifies a configured RS256 key-ring token. During transition only, the
 * normal API may additionally accept HS256 tokens with the legacy secret.
 * Algorithm selection is made from the token header and never falls back.
 */
export function verifyAccessToken(token, config, { allowLegacy = true } = {}) {
  try {
    const decoded = jwt.decode(token, { complete: true });
    const header = decoded?.header;
    if (!header || typeof header.alg !== 'string') throw new Error('Invalid token header');

    let key;
    let legacy = false;
    if (header.alg === 'RS256') {
      if (typeof header.kid !== 'string' || !KID_PATTERN.test(header.kid)) {
        throw new Error('Unknown signing key');
      }
      key = config?.jwtPublicKeys?.[header.kid];
      if (typeof key !== 'string' || key.length === 0) throw new Error('Unknown signing key');
    } else if (
      header.alg === 'HS256' && allowLegacy && config?.jwtLegacyHs256Enabled === true &&
      Number.isFinite(config?.jwtLegacyHs256RetirementAt) &&
      Date.now() < config.jwtLegacyHs256RetirementAt &&
      typeof config?.jwtSecret === 'string'
    ) {
      // Legacy verification is API-only. The worker calls with allowLegacy:false.
      if (header.kid !== undefined) throw new Error('Invalid legacy token header');
      key = config.jwtSecret;
      legacy = true;
    } else {
      throw new Error('Disallowed signing algorithm');
    }

    const payload = jwt.verify(token, key, {
      algorithms: [legacy ? 'HS256' : 'RS256'],
      issuer: JWT_ISSUER,
      audience: JWT_AUDIENCE,
      clockTolerance: Number.isInteger(config?.jwtClockToleranceSeconds)
        ? config.jwtClockToleranceSeconds
        : JWT_CLOCK_TOLERANCE_SECONDS,
    });
    requiredClaims(payload, !legacy);
    if (legacy && payload.sid !== undefined &&
      (typeof payload.sid !== 'string' || !UUID_PATTERN.test(payload.sid))) {
      throw new Error('Legacy session claim is invalid');
    }
    if (payload.iss !== JWT_ISSUER || payload.aud !== JWT_AUDIENCE) {
      throw new Error('Issuer or audience is invalid');
    }

    const nowSeconds = Math.floor(Date.now() / 1000);
    const tolerance = Number.isInteger(config?.jwtClockToleranceSeconds)
      ? config.jwtClockToleranceSeconds
      : JWT_CLOCK_TOLERANCE_SECONDS;
    if (payload.iat > nowSeconds + tolerance) throw new Error('Issued-at claim is in the future');

    if (legacy) Object.defineProperty(payload, LEGACY_TOKEN, { value: true });
    return payload;
  } catch {
    throw new ApiError(401, 'Invalid or expired access token', 'INVALID_TOKEN');
  }
}

export function isLegacyAccessToken(payload) {
  return payload?.[LEGACY_TOKEN] === true;
}

/** Worker-only verifier: RS256 only, with no HS256 transition path. */
export function verifyWorkerAccessToken(token, config) {
  const decoded = jwt.decode(token, { complete: true });
  if (decoded?.header?.alg === 'HS256') {
    throw new ApiError(401, 'Please refresh your session or sign in again', 'LEGACY_TOKEN_REAUTH_REQUIRED');
  }
  return verifyAccessToken(token, config, { allowLegacy: false });
}

/** Generates a cryptographically secure random refresh token. */
export function generateRefreshToken() {
  return crypto.randomBytes(48).toString('base64url');
}

/** Computes a deterministic SHA-256 hex hash of a refresh token for database storage. */
export function hashRefreshToken(rawToken) {
  return crypto.createHash('sha256').update(rawToken).digest('hex');
}
