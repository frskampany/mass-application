import assert from 'node:assert/strict';
import { generateKeyPairSync, randomUUID } from 'node:crypto';
import { describe, it } from 'node:test';
import jwt from 'jsonwebtoken';
import {
  JWT_AUDIENCE,
  JWT_ISSUER,
  signAccessToken,
  verifyAccessToken,
  verifyWorkerAccessToken,
} from '../src/utils/jwt.js';
import { createTestJwtConfig } from './helpers/testJwtConfig.js';

const config = createTestJwtConfig();
const user = { id: randomUUID(), role: 'admin', email: 'not-real@example.test' };
const sid = randomUUID();

function makeRsToken(claims = {}, options = {}) {
  return jwt.sign(
    { sub: user.id, iat: Math.floor(Date.now() / 1000), exp: Math.floor(Date.now() / 1000) + 900, sid, ...claims },
    options.privateKey ?? config.jwtPrivateKey,
    {
      algorithm: options.algorithm ?? 'RS256',
      keyid: options.kid ?? config.jwtActiveKid,
      issuer: options.issuer ?? JWT_ISSUER,
      audience: options.audience ?? JWT_AUDIENCE,
    }
  );
}

describe('asymmetric access token security', () => {
  it('issues and verifies a 15-minute RS256 token with a key ID and session ID', () => {
    const token = signAccessToken(user, config, sid);
    const header = jwt.decode(token, { complete: true }).header;
    assert.equal(header.alg, 'RS256');
    assert.equal(header.kid, config.jwtActiveKid);
    assert.equal(verifyAccessToken(token, config).sid, sid);
  });

  it('rejects invalid signatures and altered payloads', () => {
    const otherPrivateKey = generateKeyPairSync('rsa', { modulusLength: 3072 }).privateKey
      .export({ type: 'pkcs8', format: 'pem' }).toString();
    assert.throws(() => verifyAccessToken(makeRsToken({}, { privateKey: otherPrivateKey }), config));
    const token = signAccessToken(user, config, sid);
    const parts = token.split('.');
    const alteredClaims = JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8'));
    alteredClaims.email = 'altered@example.test';
    parts[1] = Buffer.from(JSON.stringify(alteredClaims)).toString('base64url');
    assert.throws(() => verifyAccessToken(parts.join('.'), config));
  });

  it('rejects expiry, future iat, wrong issuer and wrong audience', () => {
    const now = Math.floor(Date.now() / 1000);
    assert.throws(() => verifyAccessToken(makeRsToken({ iat: now - 1200, exp: now - 300 }), config));
    assert.throws(() => verifyAccessToken(makeRsToken({ iat: now + 90, exp: now + 900 }), config));
    assert.throws(() => verifyAccessToken(makeRsToken({ iat: -1, exp: now + 900 }), config));
    assert.throws(() => verifyAccessToken(makeRsToken({}, { issuer: 'other-issuer' }), config));
    assert.throws(() => verifyAccessToken(makeRsToken({}, { audience: 'other-client' }), config));
  });

  it('rejects missing required claims, missing sid and unknown kid', () => {
    const noSid = jwt.sign(
      { sub: user.id }, config.jwtPrivateKey,
      { algorithm: 'RS256', keyid: config.jwtActiveKid, issuer: JWT_ISSUER, audience: JWT_AUDIENCE, expiresIn: '15m' }
    );
    assert.throws(() => verifyAccessToken(noSid, config));
    assert.throws(() => verifyAccessToken(makeRsToken({}, { kid: 'unknown-key' }), config));
    const noSub = jwt.sign(
      { sid }, config.jwtPrivateKey,
      { algorithm: 'RS256', keyid: config.jwtActiveKid, issuer: JWT_ISSUER, audience: JWT_AUDIENCE, expiresIn: '15m' }
    );
    assert.throws(() => verifyAccessToken(noSub, config));
  });

  it('accepts HS256 only on the normal API transition path and rejects it in the worker', () => {
    const legacy = jwt.sign(
      { sub: user.id }, config.jwtSecret,
      { algorithm: 'HS256', expiresIn: '15m', issuer: JWT_ISSUER, audience: JWT_AUDIENCE }
    );
    assert.equal(verifyAccessToken(legacy, config).sub, user.id);
    assert.throws(() => verifyWorkerAccessToken(legacy, config), { code: 'LEGACY_TOKEN_REAUTH_REQUIRED' });
    assert.throws(() => verifyAccessToken(legacy, { ...config, jwtLegacyHs256Enabled: false }));
    assert.throws(() => verifyAccessToken(legacy, {
      ...config,
      jwtLegacyHs256Enabled: true,
      jwtLegacyHs256RetirementAt: Date.now() - 1,
    }));
    assert.throws(() => verifyAccessToken(legacy, {
      ...config,
      jwtLegacyHs256Enabled: true,
      jwtLegacyHs256RetirementAt: null,
    }));
  });

  it('does not fall back to HS256 when an RS256 token has an unknown kid', () => {
    const unknown = makeRsToken({}, { kid: 'not-in-ring' });
    assert.throws(() => verifyAccessToken(unknown, config));
  });

  it('rejects disallowed algorithms', () => {
    const none = `${Buffer.from(JSON.stringify({ alg: 'none', typ: 'JWT' })).toString('base64url')}.${Buffer.from(JSON.stringify({ sub: user.id })).toString('base64url')}.`;
    assert.throws(() => verifyAccessToken(none, config));
  });
});
