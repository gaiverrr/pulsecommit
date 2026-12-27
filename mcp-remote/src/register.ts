import { clientIp } from './authorize.js';
import { readRequestLimited } from './body.js';
import { type Env, stateStub } from './env.js';
import { logEvent } from './runtime.js';

export const MAX_REGISTRATION_BYTES = 16 * 1024;
export const MAX_CLIENT_NAME_CHARS = 200;
export const MAX_REDIRECT_URIS = 10;
export const MAX_REDIRECT_URI_CHARS = 512;

function refuse(status: number, description: string, extra?: Record<string, string>): Response {
  return Response.json(
    { error: status === 429 ? 'temporarily_unavailable' : 'invalid_client_metadata', error_description: description },
    { status, headers: { 'Cache-Control': 'no-store', ...extra } },
  );
}

export interface GuardedRegistration {
  request: Request;
  slot?: number;
}

export async function guardRegistration(request: Request, env: Env): Promise<GuardedRegistration | Response> {
  const text = await readRequestLimited(request, MAX_REGISTRATION_BYTES);
  if (text === undefined) return refuse(413, `The registration body is limited to ${MAX_REGISTRATION_BYTES} bytes.`);
  let metadata: unknown;
  try {
    metadata = JSON.parse(text);
  } catch {
    return refuse(400, 'The registration body is not JSON.');
  }
  if (typeof metadata !== 'object' || metadata === null || Array.isArray(metadata)) return refuse(400, 'The registration body must be a JSON object.');
  const { client_name: name, redirect_uris: uris } = metadata as Record<string, unknown>;
  if (name !== undefined && (typeof name !== 'string' || name.length > MAX_CLIENT_NAME_CHARS)) {
    return refuse(400, `client_name is limited to ${MAX_CLIENT_NAME_CHARS} characters.`);
  }
  if (!Array.isArray(uris) || uris.length === 0 || uris.length > MAX_REDIRECT_URIS) {
    return refuse(400, `redirect_uris must hold 1 to ${MAX_REDIRECT_URIS} entries.`);
  }
  if (uris.some((uri) => typeof uri !== 'string' || uri.length > MAX_REDIRECT_URI_CHARS)) {
    return refuse(400, `Each redirect URI is limited to ${MAX_REDIRECT_URI_CHARS} characters.`);
  }
  const taken = await stateStub(env).takeRate('register', clientIp(request));
  if (!taken.allowed) {
    logEvent({ event: 'register', result: 'rate_limited' });
    return refuse(429, 'Too many client registrations. Try again later.', { 'Retry-After': String(taken.retryAfterSeconds ?? 60) });
  }
  return { request: new Request(request.url, { method: 'POST', headers: request.headers, body: text }), slot: taken.id };
}
