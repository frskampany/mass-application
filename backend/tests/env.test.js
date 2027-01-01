import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { validateEnv } from '../src/config/env.js';

const VALID_SECRET = 'a'.repeat(32);

describe('Environment validation (validateEnv)', () => {
  it('allows demo mode to disable the private worker without weakening other configuration', () => {
    const config = validateEnv({ NODE_ENV: 'production', DATABASE_URL: 'postgresql://user:pass@localhost/db', RECONCILIATION_WORKER_ENABLED: 'false' });
    assert.equal(config.reconciliationWorkerEnabled, false);
    assert.equal(config.reconciliationClient, null);
  });

  it('keeps the private worker enabled by default', () => {
    const config = validateEnv({ NODE_ENV: 'development' });
    assert.equal(config.reconciliationWorkerEnabled, true);
  });

  it('accepts valid development configuration without DATABASE_URL', () => {
    const config = validateEnv({
      PORT: '5000',
      NODE_ENV: 'development',
      JWT_SECRET: VALID_SECRET,
      DATABASE_URL: '',
      FRONTEND_URL: '',
    });

    assert.equal(config.port, 5000);
    assert.equal(config.nodeEnv, 'development');
    assert.equal(config.databaseUrl, null);
    assert.equal(config.jwtSecret, VALID_SECRET);
    assert.deepEqual(config.frontendUrls, []);
  });

  it('accepts valid production configuration with PostgreSQL URL and FRONTEND_URL', () => {
    const config = validateEnv({
      PORT: '8080',
      NODE_ENV: 'production',
      JWT_SECRET: VALID_SECRET,
      DATABASE_URL: 'postgresql://user:pass@ep-cool-db.us-east-2.aws.neon.tech/neondb?sslmode=require',
      FRONTEND_URL: 'https://massregister.example.com',
    });

    assert.equal(config.port, 8080);
    assert.equal(config.nodeEnv, 'production');
    assert.ok(config.databaseUrl.startsWith('postgresql://'));
    assert.deepEqual(config.frontendUrls, ['https://massregister.example.com']);
  });

  it('allows RS256-only configuration without a legacy secret by default', () => {
    const config = validateEnv({ NODE_ENV: 'development' });
    assert.equal(config.jwtLegacyHs256Enabled, false);
    assert.equal(config.jwtLegacyHs256RetirementAt, null);
  });

  it('requires an explicit future UTC deadline and secret for the HS256 transition', () => {
    assert.throws(
      () => validateEnv({ NODE_ENV: 'development', JWT_LEGACY_HS256_ENABLED: 'true', JWT_SECRET: VALID_SECRET }),
      /JWT_LEGACY_HS256_RETIREMENT_AT/
    );
    assert.throws(
      () => validateEnv({
        NODE_ENV: 'development',
        JWT_LEGACY_HS256_ENABLED: 'true',
        JWT_SECRET: VALID_SECRET,
        JWT_LEGACY_HS256_RETIREMENT_AT: '2020-01-01T00:00:00.000Z',
      }),
      /retirement deadline must be in the future/
    );
    assert.throws(
      () => validateEnv({
        NODE_ENV: 'development',
        JWT_LEGACY_HS256_ENABLED: 'true',
        JWT_SECRET: VALID_SECRET,
        JWT_LEGACY_HS256_RETIREMENT_AT: '2030-01-01T00:00:00+00:00',
      }),
      /canonical UTC timestamp/
    );
    assert.throws(
      () => validateEnv({ NODE_ENV: 'development', JWT_LEGACY_HS256_ENABLED: 'true', JWT_SECRET: 'too-short' }),
      /JWT_SECRET/
    );
    const transition = validateEnv({
      NODE_ENV: 'development',
      JWT_LEGACY_HS256_ENABLED: 'true',
      JWT_SECRET: VALID_SECRET,
      JWT_LEGACY_HS256_RETIREMENT_AT: '2099-01-01T00:00:00.000Z',
    });
    assert.equal(transition.jwtLegacyHs256Enabled, true);
    assert.equal(transition.jwtLegacyHs256RetirementAt, Date.parse('2099-01-01T00:00:00.000Z'));
  });

  it('rejects invalid PORT values', () => {
    assert.throws(
      () => validateEnv({ PORT: 'abc', JWT_SECRET: VALID_SECRET }),
      /PORT/
    );
    assert.throws(
      () => validateEnv({ PORT: '70000', JWT_SECRET: VALID_SECRET }),
      /PORT/
    );
  });

  it('rejects invalid NODE_ENV values', () => {
    assert.throws(
      () => validateEnv({ NODE_ENV: 'staging', JWT_SECRET: VALID_SECRET }),
      /NODE_ENV/
    );
  });

  it('rejects malformed DATABASE_URL', () => {
    assert.throws(
      () => validateEnv({ DATABASE_URL: 'mysql://localhost/test', JWT_SECRET: VALID_SECRET }),
      /DATABASE_URL/
    );
    assert.throws(
      () => validateEnv({ DATABASE_URL: 'not-a-url', JWT_SECRET: VALID_SECRET }),
      /DATABASE_URL/
    );
  });

  it('rejects missing DATABASE_URL in production', () => {
    assert.throws(
      () => validateEnv({ NODE_ENV: 'production', JWT_SECRET: VALID_SECRET }),
      /DATABASE_URL is required in production/
    );
  });

  it('rejects invalid FRONTEND_URL', () => {
    assert.throws(
      () => validateEnv({ FRONTEND_URL: 'ftp://invalid.example.com', JWT_SECRET: VALID_SECRET }),
      /FRONTEND_URL/
    );
  });
});
