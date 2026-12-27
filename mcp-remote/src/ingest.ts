import { isCalendarDate } from '../../mcp/src/time.js';
import { readRequestLimited } from './body.js';
import { equalConstantTime } from './crypto.js';
import { type Env, stateStub } from './env.js';
import { WORKOUT_KEY_PATTERN } from './events/catalog.js';
import { ConfigurationError, sourceConfig, warmConfig } from './mcp.js';

export const MAX_INGEST_BYTES = 1024 * 1024;
export const RECEIVER = 'pulsecommit-relay';
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const KEY = /^[\x21-\x7e]{1,200}$/;
const WORKOUT_KEY = new RegExp(WORKOUT_KEY_PATTERN);
const WORKOUT_REQUIRED = ['type', 'start_date', 'end_date'];
const ISO_INSTANT = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$/;
export const MAX_WORKOUT_DEPTH = 8;
export const MAX_SUMMARY_DEPTH = 12;

function deeperThan(value: unknown, limit: number): boolean {
  if (typeof value !== 'object' || value === null) return false;
  if (limit === 0) return true;
  for (const child of Array.isArray(value) ? value : Object.values(value)) {
    if (deeperThan(child, limit - 1)) return true;
  }
  return false;
}

const SCHEMA_VERSION = /^1\.\d{1,4}$/;

function reply(status: number, body: Record<string, unknown>): Response {
  return Response.json(body, { status, headers: { 'Cache-Control': 'no-store' } });
}

function bearer(request: Request): string | undefined {
  const match = /^Bearer ([\x21-\x7e]+)$/.exec(request.headers.get('authorization') ?? '');
  return match?.[1];
}

function summaryText(summary: unknown): string | undefined {
  if (typeof summary !== 'object' || summary === null || Array.isArray(summary) || deeperThan(summary, MAX_SUMMARY_DEPTH)) return undefined;
  return JSON.stringify(summary);
}

function historyReport(env: Env): { history_source: 'demo' | 'github' } | { history_configuration: 'unavailable' } {
  try {
    return { history_source: sourceConfig(env).demo ? 'demo' : 'github' };
  } catch (error) {
    if (error instanceof ConfigurationError) return { history_configuration: 'unavailable' };
    throw error;
  }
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
  const text = await readRequestLimited(request, MAX_INGEST_BYTES);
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
  if (type === 'test') {
    const subscriptions = await stateStub(env).subscriptionReport();
    return reply(200, { ok: true, test: true, receiver: RECEIVER, subscriptions, ...historyReport(env) });
  }
  if (type !== 'daily_export' && type !== 'workout') return reply(200, { ok: true, ignored: true });
  if (typeof date !== 'string' || !DATE.test(date) || !isCalendarDate(date)) return reply(400, { error: 'invalid_date' });
  if (type === 'workout') {
    if (typeof key !== 'string' || !WORKOUT_KEY.test(key)) return reply(400, { error: 'invalid_idempotency_key' });
    const { workout, workout_text: workoutText } = envelope as Record<string, unknown>;
    if (typeof workout !== 'object' || workout === null || Array.isArray(workout)) return reply(400, { error: 'invalid_workout' });
    const fields = workout as Record<string, unknown>;
    if (WORKOUT_REQUIRED.some((name) => typeof fields[name] !== 'string' || fields[name] === '')) return reply(400, { error: 'invalid_workout' });
    if (typeof workoutText !== 'string') return reply(400, { error: 'invalid_workout_text' });
    if (!ISO_INSTANT.test(fields.start_date as string) || !ISO_INSTANT.test(fields.end_date as string)) return reply(400, { error: 'invalid_workout' });
    if (Number.isNaN(Date.parse(fields.start_date as string)) || Number.isNaN(Date.parse(fields.end_date as string))) return reply(400, { error: 'invalid_workout' });
    if (deeperThan(fields, MAX_WORKOUT_DEPTH)) return reply(400, { error: 'invalid_workout' });
    const outcome = await stateStub(env).ingestWorkout(key, date, fields, workoutText);
    if (outcome.retryAfterSeconds !== undefined) {
      return new Response(JSON.stringify({ error: 'too_many_workout_events' }), {
        status: 429,
        headers: { 'Content-Type': 'application/json', 'Retry-After': String(outcome.retryAfterSeconds), 'Cache-Control': 'no-store' },
      });
    }
    return reply(200, outcome.dropped ? { ok: true, duplicate: false, delivered: false } : { ok: true, duplicate: outcome.duplicate });
  }
  if (typeof key !== 'string' || !KEY.test(key)) return reply(400, { error: 'invalid_idempotency_key' });
  const { duplicate } = await stateStub(env).ingest(key, date, warmConfig(env), summaryText((envelope as Record<string, unknown>).summary));
  return reply(200, { ok: true, duplicate });
}
