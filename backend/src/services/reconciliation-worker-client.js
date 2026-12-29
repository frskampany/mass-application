import https from 'node:https';
import tls from 'node:tls';
import net from 'node:net';
import { randomUUID } from 'node:crypto';
import { ApiError } from '../utils/apiError.js';

const MAX_RESPONSE_BYTES = 64 * 1024;
const MAX_REQUEST_BYTES = 64 * 1024;

function transportError(status, message, code, requestId) {
  const error = new ApiError(status, message, code);
  error.requestId = requestId;
  return error;
}

function validBearer(value) {
  return typeof value === 'string' && /^Bearer [A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+$/.test(value);
}

export function checkWorkerServerIdentity(host, certificate) {
  if (net.isIP(host) === 0 && !/(?:^|,\\s*)DNS:[^,]+/.test(certificate?.subjectaltname ?? '')) {
    return new Error('Worker certificate must contain a DNS Subject Alternative Name');
  }
  return tls.checkServerIdentity(host, certificate);
}

function sendWorkerRequest(config, bearerHeader, method, path, requestBody = null, { requestImpl = https.request } = {}) {
  if (!config) return Promise.reject(new ApiError(503, 'Reconciliation worker is unavailable', 'WORKER_UNAVAILABLE'));
  if (!validBearer(bearerHeader)) return Promise.reject(new ApiError(401, 'Authentication required', 'UNAUTHORIZED'));
  let body = null;
  if (requestBody !== null) {
    body = Buffer.from(JSON.stringify(requestBody), 'utf8');
    const limit = Number.isInteger(config.requestLimitBytes) && config.requestLimitBytes >= 1024 && config.requestLimitBytes <= MAX_REQUEST_BYTES
      ? config.requestLimitBytes : MAX_REQUEST_BYTES;
    if (body.length > limit) return Promise.reject(new ApiError(413, 'Reconciliation request is too large', 'REQUEST_TOO_LARGE'));
  }
  const responseLimitBytes = Number.isInteger(config.responseLimitBytes) &&
    config.responseLimitBytes >= 1024 && config.responseLimitBytes <= MAX_RESPONSE_BYTES
    ? config.responseLimitBytes : MAX_RESPONSE_BYTES;
  const requestId = randomUUID();
  return new Promise((resolve, reject) => {
    let settled = false;
    let request = null;
    const finish = (fn, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(deadline);
      fn(value);
    };
    const deadline = setTimeout(() => {
      request?.destroy();
      finish(reject, transportError(504, 'Worker response could not be confirmed', 'WORKER_TIMEOUT', requestId));
    }, config.timeoutMs);
    try {
      const headers = {
        authorization: bearerHeader,
        accept: 'application/json',
        'x-request-id': requestId,
        connection: 'close',
      };
      if (body) {
        headers['content-type'] = 'application/json';
        headers['content-length'] = body.length;
      }
      request = requestImpl({
        host: config.host,
        port: config.port,
        method,
        path,
        agent: false,
        cert: config.cert,
        key: config.key,
        ca: config.ca,
        rejectUnauthorized: true,
        minVersion: 'TLSv1.2',
        servername: net.isIP(config.host) ? undefined : config.host,
        lookup: config.lookup,
        checkServerIdentity: checkWorkerServerIdentity,
        headers,
      }, (response) => {
        const chunks = [];
        let size = 0;
        response.on('data', (chunk) => {
          size += chunk.length;
          if (size > responseLimitBytes) {
            response.destroy();
            finish(reject, transportError(502, 'Worker response was invalid', 'WORKER_INVALID_RESPONSE', requestId));
            return;
          }
          chunks.push(chunk);
        });
        response.on('end', () => {
          let parsed;
          try { parsed = JSON.parse(Buffer.concat(chunks).toString('utf8')); }
          catch {
            finish(reject, transportError(502, 'Worker response was invalid', 'WORKER_INVALID_RESPONSE', requestId));
            return;
          }
          const responseRequestId = typeof parsed?.requestId === 'string' && /^[0-9a-f-]{36}$/i.test(parsed.requestId)
            ? parsed.requestId : requestId;
          finish(resolve, { status: response.statusCode ?? 502, body: parsed, requestId: responseRequestId });
        });
        response.on('error', () => finish(reject,
          transportError(502, 'Worker response was invalid', 'WORKER_INVALID_RESPONSE', requestId)));
      });
    } catch {
      finish(reject, transportError(503, 'Reconciliation worker is unavailable', 'WORKER_UNAVAILABLE', requestId));
      return;
    }
    request.on('error', () => finish(reject,
      transportError(503, 'Reconciliation worker is unavailable', 'WORKER_UNAVAILABLE', requestId)));
    if (body) request.write(body);
    request.end();
  });
}

export function requestWorkerHealth(config, bearerHeader, options) {
  return sendWorkerRequest(config, bearerHeader, 'GET', '/health', null, options);
}

export function requestWorkerOperation(config, bearerHeader, operation, options) {
  return sendWorkerRequest(config, bearerHeader, 'POST', '/operations', operation, options);
}

function queryPath(path, query) {
  const params = new URLSearchParams();
  for (const [key, value] of Object.entries(query)) {
    if (value !== undefined && value !== null) params.set(key, String(value));
  }
  const suffix = params.toString();
  return suffix ? `${path}?${suffix}` : path;
}

export function requestWorkerInventory(config, bearerHeader, query, options) {
  return sendWorkerRequest(config, bearerHeader, 'GET', queryPath('/inventory', query), null, options);
}

export function requestWorkerCatalogue(config, bearerHeader, query, options) {
  return sendWorkerRequest(config, bearerHeader, 'GET', queryPath('/mass-types', query), null, options);
}

export function requestWorkerBatchStatus(config, bearerHeader, batchId, batchVersion, parishId, options) {
  const path = `/batches/${encodeURIComponent(batchId)}/${encodeURIComponent(batchVersion)}`;
  return sendWorkerRequest(config, bearerHeader, 'GET', queryPath(path, { parishId }), null, options);
}
