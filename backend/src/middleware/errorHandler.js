import { ZodError } from 'zod';
import { ApiError } from '../utils/apiError.js';

function safeErrorCode(value) {
  const code = String(value ?? '');
  return /^[A-Z][A-Z0-9_]{0,31}$/.test(code) || /^[A-Z0-9]{5}$/.test(code)
    ? code
    : 'UNKNOWN';
}

function safePhase(value) {
  const phase = String(value ?? 'app');
  return /^[a-z_]{1,32}$/.test(phase) ? phase : 'app';
}

export function errorHandler(err, req, res, _next) {
  if (err instanceof ApiError) {
    return res.status(err.statusCode).json({
      success: false,
      error: {
        code: err.code,
        message: err.message,
      },
      ...(typeof err.requestId === 'string' && /^[0-9a-f-]{36}$/i.test(err.requestId)
        ? { requestId: err.requestId }
        : {}),
    });
  }

  if (err instanceof ZodError) {
    return res.status(400).json({
      success: false,
      error: {
        code: 'VALIDATION_ERROR',
        message: 'Invalid request payload',
        details: err.issues.map((issue) => ({
          path: issue.path.join('.'),
          message: issue.message,
        })),
      },
    });
  }

  // Handle malformed JSON bodies from express.json()
  if (err instanceof SyntaxError && err.status === 400 && 'body' in err) {
    return res.status(400).json({
      success: false,
      error: {
        code: 'INVALID_JSON',
        message: 'Malformed JSON request body',
      },
    });
  }

  if (err?.type === 'entity.too.large') {
    return res.status(413).json({
      success: false,
      error: { code: 'REQUEST_TOO_LARGE', message: 'Request body exceeds the allowed size' },
    });
  }

  // Handle CORS origin rejection
  if (err && err.message === 'CORS origin not allowed') {
    return res.status(403).json({
      success: false,
      error: {
        code: 'CORS_FORBIDDEN',
        message: 'Origin not allowed by CORS policy',
      },
    });
  }

  console.error(
    `[errorHandler] Unhandled error (phase=${safePhase(err?.dbPhase)}, code=${safeErrorCode(err?.code)})`
  );

  return res.status(500).json({
    success: false,
    error: {
      code: 'INTERNAL_SERVER_ERROR',
      message: 'An unexpected error occurred',
    },
  });
}
