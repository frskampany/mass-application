import dotenv from 'dotenv';
import { createPrivateKey, createPublicKey } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { isAbsolute } from 'node:path';
import { z } from 'zod';
import { JWT_CLOCK_TOLERANCE_SECONDS } from '../utils/jwt.js';
import { loadReconciliationClientConfig } from './reconciliation-client.js';

const KID_PATTERN = /^[A-Za-z0-9._-]{1,64}$/;
const UTC_DEADLINE_PATTERN = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/;

function isCanonicalUtcDeadline(value) {
  if (typeof value !== 'string' || !UTC_DEADLINE_PATTERN.test(value)) return false;
  const timestamp = Date.parse(value);
  return Number.isFinite(timestamp) && new Date(timestamp).toISOString() === value;
}

function readKeyFile(filePath) {
  try {
    if (typeof filePath !== 'string' || filePath.trim() === '' || !isAbsolute(filePath)) throw new Error();
    return readFileSync(filePath, 'utf8');
  } catch {
    throw new Error('JWT key configuration could not be loaded');
  }
}

function loadJwtKeys(rawEnv, required) {
  const privateKeyPath = rawEnv.JWT_PRIVATE_KEY_FILE;
  const activeKid = rawEnv.JWT_ACTIVE_KID;
  const publicFilesRaw = rawEnv.JWT_PUBLIC_KEY_FILES;
  if (!privateKeyPath && !activeKid && !publicFilesRaw && !required) {
    return { jwtPrivateKey: null, jwtActiveKid: null, jwtPublicKeys: Object.freeze({}) };
  }
  if (
    typeof privateKeyPath !== 'string' || privateKeyPath.trim() === '' ||
    typeof activeKid !== 'string' || !KID_PATTERN.test(activeKid) ||
    typeof publicFilesRaw !== 'string' || publicFilesRaw.trim() === ''
  ) {
    if (required || privateKeyPath || activeKid || publicFilesRaw) {
      throw new Error('JWT RS256 signing and public-key verification must be configured together');
    }
    return { jwtPrivateKey: null, jwtActiveKid: null, jwtPublicKeys: Object.freeze({}) };
  }

  let fileMap;
  try {
    fileMap = JSON.parse(publicFilesRaw);
  } catch {
    throw new Error('JWT public-key ring configuration is invalid');
  }
  if (!fileMap || Array.isArray(fileMap) || typeof fileMap !== 'object') {
    throw new Error('JWT public-key ring configuration is invalid');
  }

  const privateKeyPem = readKeyFile(privateKeyPath);
  const publicKeys = Object.create(null);
  try {
    if (!privateKeyPem.includes('-----BEGIN PRIVATE KEY-----')) throw new Error();
    const privateKey = createPrivateKey(privateKeyPem);
    if (privateKey.asymmetricKeyType !== 'rsa' || (privateKey.asymmetricKeyDetails?.modulusLength ?? 0) < 3072) {
      throw new Error();
    }
    for (const [kid, keyPath] of Object.entries(fileMap)) {
      if (!KID_PATTERN.test(kid) || typeof keyPath !== 'string' || !keyPath.trim() || !isAbsolute(keyPath)) throw new Error();
      const publicPem = readKeyFile(keyPath);
      if (!publicPem.includes('-----BEGIN PUBLIC KEY-----')) throw new Error();
      const publicKey = createPublicKey(publicPem);
      if (publicKey.asymmetricKeyType !== 'rsa' || (publicKey.asymmetricKeyDetails?.modulusLength ?? 0) < 3072) {
        throw new Error();
      }
      publicKeys[kid] = publicKey.export({ type: 'spki', format: 'pem' }).toString();
    }
    if (typeof publicKeys[activeKid] !== 'string') throw new Error();
    const derived = createPublicKey(privateKey).export({ type: 'spki', format: 'der' });
    const configured = createPublicKey(publicKeys[activeKid]).export({ type: 'spki', format: 'der' });
    if (!derived.equals(configured)) throw new Error();
  } catch {
    throw new Error('JWT key configuration is invalid or the active key pair does not match');
  }

  return {
    jwtPrivateKey: privateKeyPem,
    jwtActiveKid: activeKid,
    jwtPublicKeys: Object.freeze(publicKeys),
  };
}

const postgresUrlSchema = z
  .string()
  .trim()
  .refine(
    (val) => {
      try {
        const parsed = new URL(val);
        return parsed.protocol === 'postgres:' || parsed.protocol === 'postgresql:';
      } catch {
        return false;
      }
    },
    { message: 'DATABASE_URL must be a valid postgres:// or postgresql:// URL' }
  );

const httpUrlSchema = z
  .string()
  .trim()
  .refine(
    (val) => {
      try {
        const parsed = new URL(val);
        return parsed.protocol === 'http:' || parsed.protocol === 'https:';
      } catch {
        return false;
      }
    },
    { message: 'URL must use http:// or https://' }
  );

const envSchema = z
  .object({
    PORT: z.preprocess(
      (val) => (val === undefined || val === '' ? 5000 : Number(val)),
      z
        .number({ error: 'PORT must be a number' })
        .int('PORT must be an integer')
        .min(1, 'PORT must be between 1 and 65535')
        .max(65535, 'PORT must be between 1 and 65535')
    ),
    NODE_ENV: z.preprocess(
      (val) => (val === undefined || val === '' ? 'development' : val),
      z.enum(['development', 'test', 'production'])
    ),
    DATABASE_URL: z.preprocess(
      (val) => (typeof val === 'string' && val.trim() === '' ? undefined : val),
      postgresUrlSchema.optional()
    ),
    JWT_SECRET: z.preprocess(
      (val) => (typeof val === 'string' && val.trim() === '' ? undefined : val),
      z.string().trim().min(32, 'JWT_SECRET must be at least 32 characters long').optional()
    ),
    JWT_LEGACY_HS256_ENABLED: z.preprocess(
      (val) => {
        if (val === undefined || val === '') return false;
        if (val === true || val === 'true') return true;
        if (val === false || val === 'false') return false;
        return val;
      },
      z.boolean()
    ),
    JWT_LEGACY_HS256_RETIREMENT_AT: z.preprocess(
      (val) => (typeof val === 'string' && val.trim() === '' ? undefined : val),
      z.string().refine(isCanonicalUtcDeadline, {
        message: 'JWT_LEGACY_HS256_RETIREMENT_AT must be a canonical UTC timestamp such as YYYY-MM-DDTHH:mm:ss.sssZ',
      }).optional()
    ),
    RECONCILIATION_WORKER_ENABLED: z.preprocess((val) => {
      if (val === undefined || val === '') return true;
      if (val === true || val === 'true') return true;
      if (val === false || val === 'false') return false;
      return val;
    }, z.boolean()),
    JWT_PRIVATE_KEY_FILE: z.string().trim().optional(),
    JWT_ACTIVE_KID: z.string().trim().optional(),
    JWT_PUBLIC_KEY_FILES: z.string().optional(),
    JWT_CLOCK_TOLERANCE_SECONDS: z.preprocess(
      (val) => (val === undefined || val === '' ? JWT_CLOCK_TOLERANCE_SECONDS : Number(val)),
      z.number().int().min(0).max(120)
    ),
    FRONTEND_URL: z.preprocess(
      (val) => (typeof val === 'string' && val.trim() === '' ? undefined : val),
      z
        .string()
        .refine(
          (val) => val.split(',').every((origin) => httpUrlSchema.safeParse(origin.trim()).success),
          { message: 'FRONTEND_URL must be a valid http(s) URL or comma-separated list of URLs' }
        )
        .optional()
    ),
  })
  .superRefine((data, ctx) => {
    if (data.JWT_LEGACY_HS256_ENABLED && !data.JWT_SECRET) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['JWT_SECRET'],
        message: 'JWT_SECRET is required while legacy HS256 verification is enabled',
      });
    }
    if (data.JWT_LEGACY_HS256_ENABLED && !data.JWT_LEGACY_HS256_RETIREMENT_AT) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['JWT_LEGACY_HS256_RETIREMENT_AT'],
        message: 'A UTC retirement deadline is required while legacy HS256 verification is enabled',
      });
    } else if (
      data.JWT_LEGACY_HS256_ENABLED && data.JWT_LEGACY_HS256_RETIREMENT_AT &&
      Date.parse(data.JWT_LEGACY_HS256_RETIREMENT_AT) <= Date.now()
    ) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['JWT_LEGACY_HS256_RETIREMENT_AT'],
        message: 'The legacy HS256 retirement deadline must be in the future while legacy verification is enabled',
      });
    }
    if (data.NODE_ENV === 'production' && !data.DATABASE_URL) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['DATABASE_URL'],
        message: 'DATABASE_URL is required in production',
      });
    }
  });

/**
 * Validates an environment object against the backend configuration schema.
 * Throws an Error with human-readable details if validation fails.
 *
 * @param {Record<string, string | undefined>} rawEnv
 */
export function validateEnv(rawEnv = process.env, { requireJwtSigning = false, requireWorkerTransport = false } = {}) {
  const result = envSchema.safeParse(rawEnv);

  if (!result.success) {
    const details = result.error.issues
      .map((issue) => `${issue.path.join('.') || 'env'}: ${issue.message}`)
      .join('; ');
    throw new Error(`Invalid environment configuration: ${details}`);
  }

  const jwtKeys = loadJwtKeys(rawEnv, requireJwtSigning);
  const reconciliationClient = requireWorkerTransport && result.data.RECONCILIATION_WORKER_ENABLED
    ? loadReconciliationClientConfig(rawEnv)
    : null;
  return Object.freeze({
    port: result.data.PORT,
    nodeEnv: result.data.NODE_ENV,
    databaseUrl: result.data.DATABASE_URL ?? null,
    jwtSecret: result.data.JWT_SECRET ?? null,
    jwtLegacyHs256Enabled: result.data.JWT_LEGACY_HS256_ENABLED,
    jwtLegacyHs256RetirementAt: result.data.JWT_LEGACY_HS256_RETIREMENT_AT
      ? Date.parse(result.data.JWT_LEGACY_HS256_RETIREMENT_AT)
      : null,
    ...jwtKeys,
    jwtClockToleranceSeconds: result.data.JWT_CLOCK_TOLERANCE_SECONDS,
    reconciliationWorkerEnabled: result.data.RECONCILIATION_WORKER_ENABLED,
    reconciliationClient,
    frontendUrls: result.data.FRONTEND_URL
      ? result.data.FRONTEND_URL.split(',').map((u) => u.trim())
      : [],
  });
}

let cachedEnv = null;

/**
 * Loads .env (if present) and validates process.env once.
 */
export function loadEnv() {
  if (cachedEnv) {
    return cachedEnv;
  }
  dotenv.config();
  cachedEnv = validateEnv(process.env, { requireJwtSigning: true, requireWorkerTransport: true });
  return cachedEnv;
}
