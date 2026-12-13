import { isCalendarDate } from '../../mcp/src/time.js';
import { equalConstantTime } from './crypto.js';
import { type Env, stateStub } from './env.js';

export const MAX_INGEST_BYTES = 1024 * 1024;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const KEY = /^[\x21-\x7e]{1,200}$/;
const SCHEMA_VERSION = /^1\.\d{1,4}$/;

function reply(status: number, body: Record<string, unknown>): Response {
  return Response.json(body, { status, headers: { 'Cache-Control': 'no-store' } });
}

function bearer(request: Request): string | undefined {
  const match = /^Bearer ([\x21-\x7e]+)$/.exec(request.headers.get('authorization') ?? '');
  return match?.[1];
}

async function readLimited(request: Request, limit: number): Promise<string | undefined> {
  if (Number(request.headers.get('content-length') ?? '0') > limit) return undefined;
  if (!request.body) return '';
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > limit) {
      await reader.cancel().catch(() => {});
      return undefined;
    }
    chunks.push(value);
  }
  const all = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    all.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return new TextDecoder().decode(all);
}

export async function handleIngest(request: Request, env: Env): Promise<Response> {
  if (request.method !== 'POST') return reply(405, { error: 'method_not_allowed' });
  const expected = env.INGEST_TOKEN?.trim();
  const presented = bearer(request);
  if (!expected || presented === undefined || !equalConstantTime(presented, expected)) {
    return new Response(JSON.stringify({ error: 'unauthorized' }), {
      status: 401,
      headers: { 'Content-Type': 'application/json', 'WWW-Authenticate': 'Bearer', 'Cache-Control': 'no-store' },
    });
  }
  const text = await readLimited(request, MAX_INGEST_BYTES);
  if (text === undefined) return reply(413, { error: 'payload_too_large' });
  let envelope: unknown;
  try {
    envelope = JSON.parse(text);
  } catch {
    return reply(400, { error: 'invalid_json' });
  }
  if (typeof envelope !== 'object' || envelope === null || Array.isArray(envelope)) return reply(400, { error: 'invalid_envelope' });
  const { schema_version: version, event_type: type, date, idempotency_key: key } = envelope as Record<string, unknown>;
  if (typeof version !== 'string' || !SCHEMA_VERSION.test(version)) return reply(400, { error: 'unsupported_schema_version' });
  if (type === 'test') return reply(200, { ok: true, test: true });
  if (type !== 'daily_export') return reply(400, { error: 'unsupported_event_type' });
  if (typeof date !== 'string' || !DATE.test(date) || !isCalendarDate(date)) return reply(400, { error: 'invalid_date' });
  if (typeof key !== 'string' || !KEY.test(key)) return reply(400, { error: 'invalid_idempotency_key' });
  const { duplicate } = await stateStub(env).ingest(key, date);
  return reply(200, { ok: true, duplicate });
}
