import { generateKeyPairSync, randomUUID } from 'node:crypto';
import jwt from 'jsonwebtoken';
import { JWT_AUDIENCE, JWT_ISSUER, signAccessToken } from '../../src/utils/jwt.js';

let cachedKeys;

function getKeys() {
  if (!cachedKeys) {
    const pair = generateKeyPairSync('rsa', { modulusLength: 3072 });
    cachedKeys = {
      privatePem: pair.privateKey.export({ type: 'pkcs8', format: 'pem' }).toString(),
      publicPem: pair.publicKey.export({ type: 'spki', format: 'pem' }).toString(),
    };
  }
  return cachedKeys;
}

export function createTestJwtConfig(overrides = {}) {
  const { privatePem, publicPem } = getKeys();
  return {
    jwtSecret: 'test-only-legacy-jwt-secret-value-not-used-outside-tests',
    jwtLegacyHs256Enabled: true,
    jwtLegacyHs256RetirementAt: Date.parse('2099-01-01T00:00:00.000Z'),
    jwtPrivateKey: privatePem,
    jwtActiveKid: 'test-key-1',
    jwtPublicKeys: { 'test-key-1': publicPem },
    jwtClockToleranceSeconds: 30,
    ...overrides,
  };
}

export function signTestAccessToken(user, config, sessionId = randomUUID()) {
  return signAccessToken(user, config, sessionId);
}

/** Only for old API integration fixtures that intentionally cover HS256 overlap. */
export function signLegacyTestAccessToken(user, secret) {
  return jwt.sign(
    { sub: user.id, role: user.role, email: user.email },
    secret,
    { algorithm: 'HS256', expiresIn: '15m', issuer: JWT_ISSUER, audience: JWT_AUDIENCE }
  );
}
