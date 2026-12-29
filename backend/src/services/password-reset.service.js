import { createHash, randomBytes } from 'node:crypto';
import bcrypt from 'bcryptjs';
import { getPool } from '../config/database.js';
import { ApiError } from '../utils/apiError.js';

const RESET_TOKEN_BYTES = 32;
const RESET_TOKEN_TTL_MINUTES = 15;
const GENERIC_MESSAGE = 'If an account exists for that email, a password reset link has been sent.';

function escapeHtml(value) {
  return String(value).replace(/[&<>\"']/g, (character) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '\"': '&quot;', "'": '&#39;' })[character]);
}

function resolveDb(override) {
  const db = override ?? getPool();
  if (!db) throw new ApiError(503, 'Database is not available', 'DATABASE_UNAVAILABLE');
  return db;
}

function hashResetToken(token) {
  return createHash('sha256').update(token, 'utf8').digest('hex');
}

function getResetUrl(token) {
  const configured = process.env.PASSWORD_RESET_URL;
  const base = configured || (process.env.FRONTEND_URL ? process.env.FRONTEND_URL.split(',')[0].trim().replace(/\/$/, '') + '/reset-password' : null);
  if (!base) throw new ApiError(503, 'Password reset is temporarily unavailable', 'PASSWORD_RESET_UNAVAILABLE');
  const url = new URL(base);
  if (url.protocol !== 'https:' && process.env.NODE_ENV === 'production') {
    throw new ApiError(503, 'Password reset is temporarily unavailable', 'PASSWORD_RESET_UNAVAILABLE');
  }
  url.searchParams.set('token', token);
  return url.toString();
}

async function sendResetEmail({ email, name, token }) {
  const apiKey = process.env.RESEND_API_KEY;
  const from = process.env.RESEND_FROM_EMAIL;
  if (!apiKey || !from) throw new ApiError(503, 'Password reset email is not configured', 'PASSWORD_RESET_UNAVAILABLE');

  const resetUrl = getResetUrl(token);
  const plainName = String(name || 'there').replace(/[\r\n]/g, ' ');
  const safeName = escapeHtml(plainName);
  const response = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${apiKey}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      from,
      to: [email],
      subject: 'Reset your Mass Register password',
      text: `Hello ${plainName},\n\nWe received a request to reset your Mass Register password. This link expires in ${RESET_TOKEN_TTL_MINUTES} minutes:\n\n${resetUrl}\n\nIf you did not request this, you can ignore this email.\n`,
      html: `<p>Hello ${safeName},</p><p>We received a request to reset your Mass Register password.</p><p><a href="${resetUrl}">Reset your password</a></p><p>This link expires in ${RESET_TOKEN_TTL_MINUTES} minutes. If you did not request this, you can ignore this email.</p>`,
    }),
    signal: AbortSignal.timeout(10_000),
  });
  if (!response.ok) {
    // Do not log the provider response, recipient, token, or API key.
    throw new ApiError(503, 'Password reset email could not be sent', 'PASSWORD_RESET_DELIVERY_FAILED');
  }
}

export async function requestPasswordReset(email, dbOverride = null) {
  const db = resolveDb(dbOverride);
  const token = randomBytes(RESET_TOKEN_BYTES).toString('base64url');
  const tokenHash = hashResetToken(token);
  if (!process.env.RESEND_API_KEY || !process.env.RESEND_FROM_EMAIL) {
    throw new ApiError(503, 'Password reset email is not configured', 'PASSWORD_RESET_UNAVAILABLE');
  }
  const result = await db.query(
    'SELECT * FROM public.protected_create_password_reset_token($1, $2)',
    [email, tokenHash],
  );
  const account = result.rows[0];
  if (account) {
    try {
      await sendResetEmail({ email: account.user_email, name: account.user_name, token });
    } catch {
      // Keep the response identical for known and unknown addresses.
      console.error('[auth] password reset email delivery failed');
    }
  }
  return { message: GENERIC_MESSAGE };
}

export async function confirmPasswordReset({ token, password }, dbOverride = null) {
  const db = resolveDb(dbOverride);
  const passwordHash = await bcrypt.hash(password, 12);
  const tokenHash = hashResetToken(token);
  const result = await db.query(
    'SELECT public.protected_consume_password_reset_token($1, $2) AS consumed',
    [tokenHash, passwordHash],
  );
  if (result.rows[0]?.consumed !== true) {
    throw new ApiError(400, 'This password reset link is invalid or has expired. Request a new link.', 'PASSWORD_RESET_TOKEN_INVALID');
  }
  return { message: 'Password updated successfully. Please sign in again.' };
}
