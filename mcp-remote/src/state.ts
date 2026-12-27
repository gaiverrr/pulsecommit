import { DurableObject } from 'cloudflare:workers';
import { readLimited } from './body.js';
import { canonicalJson, equalConstantTime, randomId, sha256Hex } from './crypto.js';
import type { Env } from './env.js';
import {
  ERROR_CALLBACK_ENDPOINT,
  ERROR_INVALID_PARAMS,
  ERROR_LIMIT,
  EVENT_NAME,
  EVENT_NAMES,
  MAX_EVENT_BYTES,
  WORKOUT_EVENT_NAME,
  WORKOUT_TYPE_SET,
  failure,
  MAX_EVENT_DATES,
  type RpcOutcome,
} from './events/catalog.js';
import { secretKey, signedHeaders } from './events/sign.js';
import { checkCallbackUrl } from './events/url.js';
import { logEvent, runtime } from './runtime.js';
import {
  decodeBlobEnvelope,
  GITHUB_API,
  githubHeaders,
  repoPath,
  sourceFingerprint,
  summaryShas,
  treeTruncated,
  type WarmConfig,
} from './sources/github-objects.js';

const SECOND = 1000;
const MINUTE = 60 * SECOND;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

export const COALESCE_QUIET_MS = 30 * SECOND;
export const COALESCE_MAX_MS = 5 * MINUTE;
export const IDEMPOTENCY_TTL_MS = 7 * DAY;
export const DEFAULT_TTL_MS = 30 * DAY;
export const MIN_TTL_MS = HOUR;
export const MAX_TTL_MS = 30 * DAY;
export const SECRET_OVERLAP_MS = 10 * MINUTE;
export const VERIFICATION_TTL_MS = DAY;
export const MAX_PENDING_DELIVERIES = 200;
export const MAX_PENDING_BYTES = 16 * 1024 * 1024;
export const MAX_PENDING_SUMMARY_BYTES = 224 * 1024;
export const PENDING_MAX_AGE_MS = 15 * MINUTE;
export const MAX_SUBSCRIPTIONS = 25;
export const MAX_SUBSCRIPTIONS_PER_CLIENT = 5;
export const MAX_RETRIES = 3;
export const RETRY_DELAYS_MS = [30 * SECOND, 2 * MINUTE, 8 * MINUTE];
export const LEDGER_TTL_MS = 7 * DAY;
export const CACHE_ENTRY_MAX_BYTES = 1_500_000;
export const CACHE_TTL_MS = 30 * DAY;
export const CACHE_TOUCH_INTERVAL_MS = DAY;
export const CONSENT_TTL_MS = 10 * MINUTE;
export const MAX_CALLBACK_RESPONSE_BYTES = 64 * 1024;
export const WARM_STEP_DELAY_MS = 2 * SECOND;
export const WARM_MAX_REQUESTS = 40;
const WARM_CONCURRENCY = 6;
const WARM_RESPONSE_MAX_BYTES = 16 * 1024 * 1024;
const ATTEMPTS_PER_ALARM = 40;

export type RateBucket = 'login' | 'register' | 'authorize' | 'verify_fail' | 'workout';

interface RateRule {
  limit: number;
  windowMs: number;
}

export const RATE_RULES: Record<RateBucket, { subject: RateRule[]; global?: RateRule }> = {
  login: { subject: [{ limit: 5, windowMs: 15 * MINUTE }], global: { limit: 300, windowMs: HOUR } },
  register: {
    subject: [
      { limit: 10, windowMs: HOUR },
      { limit: 20, windowMs: DAY },
    ],
    global: { limit: 100, windowMs: DAY },
  },
  authorize: {
    subject: [
      { limit: 30, windowMs: HOUR },
      { limit: 60, windowMs: DAY },
    ],
    global: { limit: 500, windowMs: DAY },
  },
  verify_fail: { subject: [{ limit: 10, windowMs: HOUR }] },
  workout: { subject: [{ limit: 60, windowMs: HOUR }] },
};

interface SubscriptionRow extends Record<string, SqlStorageValue> {
  id: string;
  principal: string;
  name: string;
  arguments: string;
  url: string;
  secret: string;
  previous_secret: string | null;
  previous_secret_until: number | null;
  expires_at: number;
}

interface DeliveryRow extends Record<string, SqlStorageValue> {
  event_id: string;
  subscription_id: string;
  body: string;
  attempts: number;
}

export interface RateReservation {
  allowed: boolean;
  id?: number;
  retryAfterSeconds?: number;
}

export interface WorkoutIngest {
  duplicate: boolean;
  retryAfterSeconds?: number;
  dropped?: boolean;
}

export interface SubscriptionReport {
  daily_export: { count: number };
  workout: { count: number; workout_types?: string[] | null };
}

const EVENT_ENVELOPE_BYTES = 256;
const SUMMARY_ENTRY_BYTES = 40;

function fitWorkout(
  key: string,
  date: string,
  workout: Record<string, unknown>,
  workoutText: string,
  timestamp: string,
): { data: Record<string, unknown>; bytes: number } | undefined {
  const build = (shape: Record<string, unknown>, text: string): { data: Record<string, unknown>; bytes: number } => {
    const data = { date, idempotency_key: key, workout: shape, workout_text: text, received_at: timestamp };
    return { data, bytes: Buffer.byteLength(JSON.stringify(data)) + EVENT_ENVELOPE_BYTES };
  };
  const full = build(workout, workoutText);
  if (full.bytes <= MAX_EVENT_BYTES) return full;
  const { recorded_intervals: intervals, ...rest } = workout;
  const trimmed: Record<string, unknown> = Array.isArray(intervals) ? { ...rest, recorded_intervals_omitted: intervals.length } : { ...workout };
  const withoutIntervals = build(trimmed, workoutText);
  if (withoutIntervals.bytes <= MAX_EVENT_BYTES) return withoutIntervals;
  const withoutText = build({ ...trimmed, workout_text_omitted: true }, '');
  return withoutText.bytes <= MAX_EVENT_BYTES ? withoutText : undefined;
}

export interface CachedObject {
  kind: 'blob' | 'tree';
  text: string;
}

export interface CacheReply {
  found: Record<string, CachedObject>;
  deferred: string[];
}

type PostOutcome = { kind: 'response'; status: number; text?: string; overflow: boolean } | { kind: 'error'; reason: string };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function iso(ms: number): string {
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

export function subscriptionId(principal: string, url: string, name: string, args: unknown): string {
  return `sub_${sha256Hex(canonicalJson([principal, url, name, args])).slice(0, 32)}`;
}

function truncated(values: unknown[]): unknown[] {
  return values.slice(0, 10).map((value) => (typeof value === 'string' ? value.slice(0, 64) : typeof value));
}

type NormalizedArguments = { ok: true; args: Record<string, unknown> } | { ok: false; outcome: RpcOutcome };

function normalizeArguments(name: string, args: Record<string, unknown>): NormalizedArguments {
  const allowed = name === WORKOUT_EVENT_NAME ? ['workout_types'] : [];
  const unknown = Object.keys(args).filter((key) => !allowed.includes(key));
  if (unknown.length > 0) {
    const message = allowed.length === 0 ? `${name} takes no arguments` : `${name} does not take these arguments`;
    return { ok: false, outcome: failure(ERROR_INVALID_PARAMS, message, { unknown: truncated(unknown) }) };
  }
  if (args.workout_types === undefined) return { ok: true, args: {} };
  const list = args.workout_types;
  if (!Array.isArray(list)) return { ok: false, outcome: failure(ERROR_INVALID_PARAMS, 'workout_types must be an array of strings', { invalid: truncated([list]) }) };
  const bad = list.filter((item) => typeof item !== 'string' || !WORKOUT_TYPE_SET.has(item));
  if (bad.length > 0) return { ok: false, outcome: failure(ERROR_INVALID_PARAMS, 'workout_types contains unknown workout types', { invalid: truncated(bad) }) };
  const types = [...new Set(list as string[])].sort();
  return { ok: true, args: types.length === 0 ? {} : { workout_types: types } };
}

function unsubscribeArguments(name: string, args: Record<string, unknown>): Record<string, unknown> {
  const normalized = normalizeArguments(name, args);
  return normalized.ok ? normalized.args : args;
}

function workoutFilter(argumentsJson: string): string[] | undefined {
  return (JSON.parse(argumentsJson) as { workout_types?: string[] }).workout_types;
}

function wantsWorkout(argumentsJson: string, type: unknown): boolean {
  const types = workoutFilter(argumentsJson);
  return types === undefined || (typeof type === 'string' && types.includes(type));
}

export function grantedTtlMs(ttlMs: unknown): number | undefined {
  if (ttlMs === undefined) return DEFAULT_TTL_MS;
  if (ttlMs === null) return MAX_TTL_MS;
  if (typeof ttlMs !== 'number' || !Number.isFinite(ttlMs)) return undefined;
  return Math.min(Math.max(ttlMs, MIN_TTL_MS), MAX_TTL_MS);
}

export class PulseState extends DurableObject<Env> {
  private readonly sql: SqlStorage;
  private warmOverride?: WarmConfig;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS subscriptions (
        id TEXT PRIMARY KEY, principal TEXT NOT NULL, name TEXT NOT NULL, arguments TEXT NOT NULL, url TEXT NOT NULL,
        secret TEXT NOT NULL, previous_secret TEXT, previous_secret_until INTEGER,
        expires_at INTEGER NOT NULL, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS verified_callbacks (
        principal TEXT NOT NULL, url TEXT NOT NULL, verified_at INTEGER NOT NULL, PRIMARY KEY (principal, url));
      CREATE TABLE IF NOT EXISTS ingest_keys (key TEXT PRIMARY KEY, date TEXT NOT NULL, received_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS pending_dates (date TEXT PRIMARY KEY);
      CREATE TABLE IF NOT EXISTS pending_summaries (
        date TEXT PRIMARY KEY, bytes INTEGER NOT NULL, received_at INTEGER NOT NULL, body TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS deliveries (
        event_id TEXT PRIMARY KEY, subscription_id TEXT NOT NULL, body TEXT NOT NULL, attempts INTEGER NOT NULL,
        next_attempt_at INTEGER, status TEXT NOT NULL, last_result TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS rate_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT, bucket TEXT NOT NULL, subject TEXT NOT NULL, at INTEGER NOT NULL, expires_at INTEGER NOT NULL);
      CREATE INDEX IF NOT EXISTS rate_events_bucket ON rate_events (bucket, at);
      CREATE TABLE IF NOT EXISTS consents (
        handle_hash TEXT PRIMARY KEY, cookie_hash TEXT NOT NULL, description TEXT NOT NULL, expires_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS blob_cache (
        sha TEXT PRIMARY KEY, bytes INTEGER NOT NULL, touched_at INTEGER NOT NULL, kind TEXT NOT NULL, body TEXT NOT NULL);
      CREATE INDEX IF NOT EXISTS blob_cache_touched ON blob_cache (touched_at);
      CREATE TABLE IF NOT EXISTS derived (key TEXT PRIMARY KEY, touched_at INTEGER NOT NULL, value TEXT NOT NULL);
    `);
  }

  private meta(key: string): number | undefined {
    const row = this.sql.exec<{ value: number }>('SELECT value FROM meta WHERE key = ?', key).toArray()[0];
    return row?.value;
  }

  private setMeta(key: string, value: number): void {
    this.sql.exec('INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value', key, value);
  }

  private clearMeta(key: string): void {
    this.sql.exec('DELETE FROM meta WHERE key = ?', key);
  }

  async ingest(key: string, date: string, warm?: WarmConfig, summary?: string): Promise<{ duplicate: boolean }> {
    const now = runtime.now();
    this.warmOverride = warm;
    this.sql.exec('DELETE FROM ingest_keys WHERE received_at <= ?', now - IDEMPOTENCY_TTL_MS);
    const stored = `daily:${key}`;
    const seen = this.sql.exec('SELECT 1 FROM ingest_keys WHERE key = ?', stored).toArray().length > 0;
    if (seen) return { duplicate: true };
    this.sql.exec('INSERT INTO ingest_keys (key, date, received_at) VALUES (?, ?, ?)', stored, date, now);
    this.sql.exec('INSERT OR IGNORE INTO pending_dates (date) VALUES (?)', date);
    this.holdSummary(date, summary, now);
    if (this.meta('window_first') === undefined) this.setMeta('window_first', now);
    this.setMeta('window_last', now);
    await this.scheduleAlarm();
    return { duplicate: false };
  }

  private holdSummary(date: string, summary: string | undefined, now: number): void {
    this.sql.exec('DELETE FROM pending_summaries WHERE date = ?', date);
    if (summary === undefined) return;
    const bytes = Buffer.byteLength(summary) + SUMMARY_ENTRY_BYTES;
    if (bytes > MAX_PENDING_SUMMARY_BYTES) return;
    const wanted = this.sql.exec('SELECT 1 FROM subscriptions WHERE name = ? AND expires_at > ? LIMIT 1', EVENT_NAME, now).toArray().length > 0;
    if (!wanted) return;
    this.sql.exec('INSERT INTO pending_summaries (date, bytes, received_at, body) VALUES (?, ?, ?, ?)', date, bytes, now, summary);
    let total = 0;
    for (const row of this.sql.exec<{ date: string; bytes: number }>('SELECT date, bytes FROM pending_summaries ORDER BY date DESC').toArray()) {
      total += row.bytes;
      if (total > MAX_PENDING_SUMMARY_BYTES) {
        this.sql.exec('DELETE FROM pending_summaries WHERE date <= ?', row.date);
        return;
      }
    }
  }

  async ingestWorkout(key: string, date: string, workout: Record<string, unknown>, workoutText: string): Promise<WorkoutIngest> {
    const now = runtime.now();
    this.purge(now);
    const stored = `workout:${key}`;
    if (this.sql.exec('SELECT 1 FROM ingest_keys WHERE key = ?', stored).toArray().length > 0) return { duplicate: true };
    const retryAt = this.rateRetryAt('workout', 'all', now);
    if (retryAt > 0) return { duplicate: false, retryAfterSeconds: Math.max(1, Math.ceil((retryAt - now) / SECOND)) };
    const subscriptions = this.sql
      .exec<SubscriptionRow>('SELECT * FROM subscriptions WHERE name = ? AND expires_at > ? ORDER BY id', WORKOUT_EVENT_NAME, now)
      .toArray()
      .filter((row) => wantsWorkout(row.arguments, workout.type));
    const timestamp = iso(now);
    let data: Record<string, unknown> | undefined;
    let bytes = 0;
    if (subscriptions.length > 0) {
      const fitted = fitWorkout(key, date, workout, workoutText, timestamp);
      data = fitted?.data;
      bytes = fitted?.bytes ?? 0;
      const pending = this.sql.exec<{ n: number; bytes: number | null }>("SELECT COUNT(*) AS n, SUM(LENGTH(body)) AS bytes FROM deliveries WHERE status = 'pending'").one();
      if (pending.n + subscriptions.length > MAX_PENDING_DELIVERIES || (pending.bytes ?? 0) + bytes * subscriptions.length > MAX_PENDING_BYTES) {
        return { duplicate: false, retryAfterSeconds: 60 };
      }
    }
    this.sql.exec('INSERT INTO ingest_keys (key, date, received_at) VALUES (?, ?, ?)', stored, date, now);
    this.rateRecord('workout', 'all', now);
    if (data) {
      for (const subscription of subscriptions) {
        const eventId = `evt_${sha256Hex(`workout|${key}|${now}|${subscription.id}`).slice(0, 32)}`;
        this.sql.exec(
          "INSERT OR IGNORE INTO deliveries (event_id, subscription_id, body, attempts, next_attempt_at, status, created_at, updated_at) VALUES (?, ?, ?, 0, ?, 'pending', ?, ?)",
          eventId,
          subscription.id,
          JSON.stringify({ eventId, name: WORKOUT_EVENT_NAME, timestamp, data, cursor: null }),
          now,
          now,
          now,
        );
      }
    }
    logEvent({ event: 'workout', subscriptions: subscriptions.length, result: subscriptions.length > 0 && !data ? 'too_large' : 'ok' });
    await this.scheduleAlarm();
    return { duplicate: false, dropped: subscriptions.length > 0 && !data };
  }

  private rateRetryAt(bucket: RateBucket, subject: string, now: number): number {
    const rules = RATE_RULES[bucket];
    let retryAt = 0;
    for (const rule of rules.subject) {
      const own = this.sql
        .exec<{ at: number }>('SELECT at FROM rate_events WHERE bucket = ? AND subject = ? AND at > ? ORDER BY at', bucket, subject, now - rule.windowMs)
        .toArray();
      if (own.length >= rule.limit) retryAt = Math.max(retryAt, (own[own.length - rule.limit] as { at: number }).at + rule.windowMs);
    }
    if (rules.global) {
      const all = this.sql
        .exec<{ at: number }>('SELECT at FROM rate_events WHERE bucket = ? AND at > ? ORDER BY at', bucket, now - rules.global.windowMs)
        .toArray();
      if (all.length >= rules.global.limit) {
        retryAt = Math.max(retryAt, (all[all.length - rules.global.limit] as { at: number }).at + rules.global.windowMs);
      }
    }
    return retryAt;
  }

  private rateRecord(bucket: RateBucket, subject: string, now: number): number {
    const rules = RATE_RULES[bucket];
    const ttl = Math.max(...rules.subject.map((rule) => rule.windowMs), rules.global?.windowMs ?? 0);
    return this.sql
      .exec<{ id: number }>('INSERT INTO rate_events (bucket, subject, at, expires_at) VALUES (?, ?, ?, ?) RETURNING id', bucket, subject, now, now + ttl)
      .one().id;
  }

  async takeRate(bucket: RateBucket, subject: string): Promise<RateReservation> {
    const now = runtime.now();
    this.sql.exec('DELETE FROM rate_events WHERE expires_at <= ?', now);
    const retryAt = this.rateRetryAt(bucket, subject, now);
    if (retryAt > 0) return { allowed: false, retryAfterSeconds: Math.max(1, Math.ceil((retryAt - now) / SECOND)) };
    const id = this.rateRecord(bucket, subject, now);
    await this.scheduleAlarm();
    return { allowed: true, id };
  }

  async releaseRate(id: number): Promise<void> {
    this.sql.exec('DELETE FROM rate_events WHERE id = ?', id);
    await this.scheduleAlarm();
  }

  async consentBegin(handleHash: string, cookieHash: string, description: string): Promise<void> {
    const now = runtime.now();
    this.sql.exec('DELETE FROM consents WHERE expires_at <= ?', now);
    this.sql.exec(
      'INSERT OR REPLACE INTO consents (handle_hash, cookie_hash, description, expires_at) VALUES (?, ?, ?, ?)',
      handleHash,
      cookieHash,
      description,
      now + CONSENT_TTL_MS,
    );
    await this.scheduleAlarm();
  }

  async consentLookup(handleHash: string, cookieHashes: string[]): Promise<string | null> {
    const row = this.sql
      .exec<{ cookie_hash: string; description: string }>('SELECT cookie_hash, description FROM consents WHERE handle_hash = ? AND expires_at > ?', handleHash, runtime.now())
      .toArray()[0];
    if (!row) return null;
    return cookieHashes.some((candidate) => equalConstantTime(candidate, row.cookie_hash)) ? row.description : null;
  }

  async consentEnd(handleHash: string): Promise<void> {
    this.sql.exec('DELETE FROM consents WHERE handle_hash = ?', handleHash);
  }

  async cacheScope(fingerprint: string): Promise<{ wiped: boolean }> {
    const wiped = this.applyScope(fingerprint);
    if (wiped) {
      this.clearMeta('warm_at');
      await this.scheduleAlarm();
    }
    return { wiped };
  }

  private applyScope(fingerprint: string): boolean {
    const current = this.sql.exec<{ value: string }>("SELECT value FROM settings WHERE key = 'cache_scope'").toArray()[0]?.value;
    if (current === fingerprint) return false;
    const had = this.sql.exec<{ n: number }>('SELECT (SELECT COUNT(*) FROM blob_cache) + (SELECT COUNT(*) FROM derived) AS n').one().n;
    this.sql.exec('DELETE FROM blob_cache');
    this.sql.exec('DELETE FROM derived');
    this.setMeta('cache_bytes', 0);
    this.sql.exec("INSERT INTO settings (key, value) VALUES ('cache_scope', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", fingerprint);
    return had > 0;
  }

  async cacheGet(shas: string[]): Promise<CacheReply> {
    const found: Record<string, CachedObject> = {};
    const now = runtime.now();
    let bytes = 0;
    for (const [index, sha] of shas.entries()) {
      const row = this.sql
        .exec<{ kind: string; body: string; bytes: number; touched_at: number }>(
          'SELECT kind, body, bytes, touched_at FROM blob_cache WHERE sha = ? AND touched_at > ?',
          sha,
          now - CACHE_TTL_MS,
        )
        .toArray()[0];
      if (!row) continue;
      if (bytes + row.bytes > runtime.cacheReplyMaxBytes && bytes > 0) return { found, deferred: shas.slice(index) };
      bytes += row.bytes;
      found[sha] = { kind: row.kind === 'tree' ? 'tree' : 'blob', text: row.body };
      if (row.touched_at <= now - CACHE_TOUCH_INTERVAL_MS) this.sql.exec('UPDATE blob_cache SET touched_at = ? WHERE sha = ?', now, sha);
    }
    return { found, deferred: [] };
  }

  async cacheMissing(shas: string[]): Promise<number> {
    const cutoff = runtime.now() - CACHE_TTL_MS;
    let missing = 0;
    for (const sha of shas) {
      if (this.sql.exec('SELECT 1 FROM blob_cache WHERE sha = ? AND touched_at > ?', sha, cutoff).toArray().length === 0) missing += 1;
    }
    return missing;
  }

  async cachePut(sha: string, kind: 'blob' | 'tree', text: string): Promise<boolean> {
    const stored = this.store(sha, kind, text);
    if (stored) await this.scheduleAlarm();
    return stored;
  }

  private store(sha: string, kind: 'blob' | 'tree', text: string): boolean {
    if (!/^[0-9a-f]{40}(?:[0-9a-f]{24})?$/.test(sha)) return false;
    const bytes = Buffer.byteLength(text);
    if (bytes > CACHE_ENTRY_MAX_BYTES) return false;
    const now = runtime.now();
    const previous = this.sql.exec<{ bytes: number }>('SELECT bytes FROM blob_cache WHERE sha = ?', sha).toArray()[0]?.bytes ?? 0;
    this.sql.exec('INSERT OR REPLACE INTO blob_cache (sha, bytes, touched_at, kind, body) VALUES (?, ?, ?, ?, ?)', sha, bytes, now, kind, text);
    let total = (this.meta('cache_bytes') ?? 0) - previous + bytes;
    if (total > runtime.cacheMaxBytes) {
      for (const row of this.sql.exec<{ sha: string; bytes: number }>('SELECT sha, bytes FROM blob_cache ORDER BY touched_at, sha').toArray()) {
        if (total <= runtime.cacheMaxBytes) break;
        if (row.sha === sha) continue;
        this.sql.exec('DELETE FROM blob_cache WHERE sha = ?', row.sha);
        total -= row.bytes;
      }
    }
    this.setMeta('cache_bytes', total);
    return true;
  }

  async cacheStats(): Promise<{ entries: number; bytes: number; trackedBytes: number }> {
    const row = this.sql.exec<{ entries: number; bytes: number | null }>('SELECT COUNT(*) AS entries, SUM(bytes) AS bytes FROM blob_cache').one();
    return { entries: row.entries, bytes: row.bytes ?? 0, trackedBytes: this.meta('cache_bytes') ?? 0 };
  }

  async derivedGet(key: string): Promise<string | null> {
    const now = runtime.now();
    const row = this.sql
      .exec<{ value: string; touched_at: number }>('SELECT value, touched_at FROM derived WHERE key = ? AND touched_at > ?', key, now - CACHE_TTL_MS)
      .toArray()[0];
    if (!row) return null;
    if (row.touched_at <= now - CACHE_TOUCH_INTERVAL_MS) {
      this.sql.exec('UPDATE derived SET touched_at = ? WHERE key = ?', now, key);
      await this.scheduleAlarm();
    }
    return row.value;
  }

  async derivedPut(key: string, value: string): Promise<void> {
    if (Buffer.byteLength(value) > CACHE_ENTRY_MAX_BYTES) return;
    const prefix = key.split(':')[0] ?? '';
    this.sql.exec("DELETE FROM derived WHERE key LIKE ? || ':%'", prefix);
    this.sql.exec('INSERT OR REPLACE INTO derived (key, touched_at, value) VALUES (?, ?, ?)', key, runtime.now(), value);
    await this.scheduleAlarm();
  }

  async requestWarm(config: WarmConfig): Promise<void> {
    this.warmOverride = config;
    if (this.meta('warm_at') === undefined) this.setMeta('warm_at', runtime.now());
    await this.scheduleAlarm();
  }

  private warmConfig(): WarmConfig | undefined {
    if (this.warmOverride) return this.warmOverride;
    const repo = this.env.GITHUB_REPO?.trim();
    const token = this.env.GITHUB_TOKEN?.trim();
    if (!repo || !token) return undefined;
    return { repo, token, ref: this.env.GITHUB_REF?.trim() || undefined, subdir: this.env.SUBDIR?.trim() || undefined, budget: WARM_MAX_REQUESTS };
  }

  private async warmGet(config: WarmConfig, path: string, signal: AbortSignal): Promise<string | undefined> {
    if (signal.aborted) return undefined;
    try {
      const response = await runtime.fetch(`${GITHUB_API}${path}`, { method: 'GET', redirect: 'manual', signal, headers: githubHeaders(config.token) });
      if (response.status !== 200) {
        await response.body?.cancel().catch(() => {});
        return undefined;
      }
      return await readLimited(response.body, WARM_RESPONSE_MAX_BYTES, signal);
    } catch {
      return undefined;
    }
  }

  private async warmStep(): Promise<void> {
    this.clearMeta('warm_at');
    const config = this.warmConfig();
    if (!config) return;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), runtime.warmTimeoutMs);
    try {
      const outcome = await this.warmRead(config, controller.signal);
      if (!outcome) return;
      const stalled = controller.signal.aborted;
      logEvent({ event: 'warm', stored: outcome.stored, left: outcome.missing - outcome.stored, result: stalled ? 'timeout' : 'ok' });
      if (!stalled && outcome.stored > 0 && outcome.missing > outcome.stored) this.setMeta('warm_at', runtime.now() + WARM_STEP_DELAY_MS);
    } finally {
      clearTimeout(timer);
    }
  }

  private async warmRead(config: WarmConfig, signal: AbortSignal): Promise<{ stored: number; missing: number } | undefined> {
    this.applyScope(sourceFingerprint(config.repo, config.ref, config.subdir));
    let left = Math.max(3, Math.min(config.budget, WARM_MAX_REQUESTS));
    let ref = config.ref;
    if (ref === undefined) {
      left -= 1;
      const repo = await this.warmGet(config, `/repos/${repoPath(config.repo)}`, signal);
      try {
        const branch = repo === undefined ? undefined : (JSON.parse(repo) as { default_branch?: unknown }).default_branch;
        if (typeof branch === 'string' && /^[A-Za-z0-9._/-]+$/.test(branch)) ref = branch;
      } catch {
        ref = undefined;
      }
      if (ref === undefined) return undefined;
    }
    left -= 1;
    const tree = await this.warmGet(config, `/repos/${repoPath(config.repo)}/git/trees/${encodeURIComponent(ref)}?recursive=1`, signal);
    if (tree === undefined || treeTruncated(tree)) return undefined;
    const cutoff = runtime.now() - CACHE_TTL_MS;
    const missing = summaryShas(tree, config.subdir).filter(
      (sha) => this.sql.exec('SELECT 1 FROM blob_cache WHERE sha = ? AND touched_at > ?', sha, cutoff).toArray().length === 0,
    );
    const batch = missing.slice(0, left);
    let stored = 0;
    let next = 0;
    const worker = async (): Promise<void> => {
      while (next < batch.length && !signal.aborted) {
        const sha = batch[next++] as string;
        const envelope = await this.warmGet(config, `/repos/${repoPath(config.repo)}/git/blobs/${sha}`, signal);
        const text = envelope === undefined ? undefined : decodeBlobEnvelope(envelope);
        if (text !== undefined && this.store(sha, 'blob', text)) stored += 1;
      }
    };
    await Promise.all(Array.from({ length: Math.min(WARM_CONCURRENCY, batch.length) }, worker));
    return { stored, missing: missing.length };
  }

  async subscribe(principal: string, params: unknown): Promise<RpcOutcome> {
    if (!isRecord(params)) return failure(ERROR_INVALID_PARAMS, 'params must be an object');
    const name = params.name;
    if (typeof name !== 'string' || !EVENT_NAMES.has(name)) return failure(ERROR_INVALID_PARAMS, 'Unknown event name', { kind: 'event' });
    const args = params.arguments === undefined ? {} : params.arguments;
    if (!isRecord(args)) return failure(ERROR_INVALID_PARAMS, 'arguments must be an object');
    const normalized = normalizeArguments(name, args);
    if (!normalized.ok) return normalized.outcome;
    const delivery = params.delivery;
    if (!isRecord(delivery) || delivery.mode !== 'webhook') {
      return failure(ERROR_INVALID_PARAMS, 'delivery.mode must be "webhook"', { feature: 'deliveryMode' });
    }
    const secret = delivery.secret;
    if (typeof secret !== 'string' || !secretKey(secret)) {
      return failure(ERROR_INVALID_PARAMS, 'delivery.secret must be whsec_ followed by base64 of 24 to 64 bytes');
    }
    if (params.cursor !== undefined && params.cursor !== null && typeof params.cursor !== 'string') {
      return failure(ERROR_INVALID_PARAMS, 'cursor must be a string or null');
    }
    const ttl = grantedTtlMs(params.ttlMs);
    if (ttl === undefined) return failure(ERROR_INVALID_PARAMS, 'ttlMs must be a number of milliseconds or null');
    const checked = checkCallbackUrl(delivery.url);
    if (!checked.ok) return failure(ERROR_CALLBACK_ENDPOINT, 'CallbackEndpointError', { reason: checked.reason });
    const url = checked.href;
    const id = subscriptionId(principal, url, name, normalized.args);

    this.purge(runtime.now());
    if (!this.subscription(id)) {
      const refused = this.capReached(principal);
      if (refused) return refused;
    }

    if (!this.recentlyVerified(principal, url)) {
      const started = runtime.now();
      const retryAt = this.rateRetryAt('verify_fail', principal, started);
      if (retryAt > 0) {
        return failure(ERROR_LIMIT, 'Too many failed callback verifications', {
          limit: 'callback_verifications',
          max: (RATE_RULES.verify_fail.subject[0] as RateRule).limit,
          retryAfterSeconds: Math.max(1, Math.ceil((retryAt - started) / SECOND)),
        });
      }
      const reason = await this.verifyCallback(id, url, secret);
      if (reason !== undefined) {
        this.rateRecord('verify_fail', principal, runtime.now());
        await this.scheduleAlarm();
        logEvent({ event: 'subscribe', result: 'callback_error', reason });
        return failure(ERROR_CALLBACK_ENDPOINT, 'CallbackEndpointError', { reason });
      }
      this.sql.exec(
        'INSERT INTO verified_callbacks (principal, url, verified_at) VALUES (?, ?, ?) ON CONFLICT(principal, url) DO UPDATE SET verified_at = excluded.verified_at',
        principal,
        url,
        runtime.now(),
      );
    }

    const now = runtime.now();
    const expiresAt = now + ttl;
    const current = this.subscription(id);
    if (current) {
      const rotated = !equalConstantTime(current.secret, secret);
      this.sql.exec(
        'UPDATE subscriptions SET secret = ?, previous_secret = ?, previous_secret_until = ?, expires_at = ?, updated_at = ? WHERE id = ?',
        secret,
        rotated ? current.secret : current.previous_secret,
        rotated ? now + SECRET_OVERLAP_MS : current.previous_secret_until,
        expiresAt,
        now,
        id,
      );
    } else {
      const refused = this.capReached(principal);
      if (refused) return refused;
      this.sql.exec(
        'INSERT INTO subscriptions (id, principal, name, arguments, url, secret, expires_at, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
        id,
        principal,
        name,
        canonicalJson(normalized.args),
        url,
        secret,
        expiresAt,
        now,
        now,
      );
    }
    await this.scheduleAlarm();
    logEvent({ event: 'subscribe', result: current ? 'refreshed' : 'created' });
    return { ok: true, result: { id, refreshBefore: iso(expiresAt), cursor: null, truncated: false } };
  }

  private capReached(principal: string): RpcOutcome | undefined {
    const own = this.sql.exec<{ n: number }>('SELECT COUNT(*) AS n FROM subscriptions WHERE principal = ?', principal).one().n;
    if (own >= MAX_SUBSCRIPTIONS_PER_CLIENT) {
      return failure(ERROR_LIMIT, 'Subscription limit reached for this client', { limit: 'subscriptions_per_client', max: MAX_SUBSCRIPTIONS_PER_CLIENT });
    }
    const all = this.sql.exec<{ n: number }>('SELECT COUNT(*) AS n FROM subscriptions').one().n;
    if (all >= MAX_SUBSCRIPTIONS) return failure(ERROR_LIMIT, 'Subscription limit reached', { limit: 'subscriptions', max: MAX_SUBSCRIPTIONS });
    return undefined;
  }

  async unsubscribe(principal: string, params: unknown): Promise<RpcOutcome> {
    if (!isRecord(params)) return failure(ERROR_INVALID_PARAMS, 'params must be an object');
    if (typeof params.name !== 'string') return failure(ERROR_INVALID_PARAMS, 'name must be a string');
    const args = params.arguments === undefined ? {} : params.arguments;
    if (!isRecord(args)) return failure(ERROR_INVALID_PARAMS, 'arguments must be an object');
    const delivery = params.delivery;
    if (!isRecord(delivery) || typeof delivery.url !== 'string') return failure(ERROR_INVALID_PARAMS, 'delivery.url must be a string');
    const checked = checkCallbackUrl(delivery.url);
    if (checked.ok) this.removeSubscription(subscriptionId(principal, checked.href, params.name, unsubscribeArguments(params.name, args)));
    await this.scheduleAlarm();
    logEvent({ event: 'unsubscribe', result: 'ok' });
    return { ok: true, result: {} };
  }

  async subscriptionReport(): Promise<SubscriptionReport> {
    const rows = this.sql
      .exec<{ name: string; arguments: string }>('SELECT name, arguments FROM subscriptions WHERE expires_at > ?', runtime.now())
      .toArray();
    const days = rows.filter((row) => row.name === EVENT_NAME).length;
    const filters = rows.filter((row) => row.name === WORKOUT_EVENT_NAME).map((row) => workoutFilter(row.arguments));
    const workout: SubscriptionReport['workout'] = { count: filters.length };
    if (filters.length > 0) workout.workout_types = filters.includes(undefined) ? null : [...new Set(filters.flatMap((types) => types ?? []))].sort();
    return { daily_export: { count: days }, workout };
  }

  async listSubscriptions(): Promise<{ id: string; principal: string; expiresAt: number; hasPreviousSecret: boolean }[]> {
    return this.sql
      .exec<SubscriptionRow>('SELECT * FROM subscriptions ORDER BY id')
      .toArray()
      .map((row) => ({ id: row.id, principal: row.principal, expiresAt: row.expires_at, hasPreviousSecret: row.previous_secret !== null }));
  }

  async listDeliveries(): Promise<{ eventId: string; subscriptionId: string; status: string; attempts: number; lastResult: string | null }[]> {
    return this.sql
      .exec<{ event_id: string; subscription_id: string; status: string; attempts: number; last_result: string | null }>(
        'SELECT event_id, subscription_id, status, attempts, last_result FROM deliveries ORDER BY created_at, event_id',
      )
      .toArray()
      .map((row) => ({ eventId: row.event_id, subscriptionId: row.subscription_id, status: row.status, attempts: row.attempts, lastResult: row.last_result }));
  }

  private subscription(id: string): SubscriptionRow | undefined {
    return this.sql.exec<SubscriptionRow>('SELECT * FROM subscriptions WHERE id = ?', id).toArray()[0];
  }

  private removeSubscription(id: string): void {
    this.sql.exec('DELETE FROM subscriptions WHERE id = ?', id);
    this.sql.exec("DELETE FROM deliveries WHERE subscription_id = ? AND status = 'pending'", id);
  }

  private recentlyVerified(principal: string, url: string): boolean {
    const row = this.sql.exec<{ verified_at: number }>('SELECT verified_at FROM verified_callbacks WHERE principal = ? AND url = ?', principal, url).toArray()[0];
    return row !== undefined && row.verified_at > runtime.now() - VERIFICATION_TTL_MS;
  }

  private async verifyCallback(id: string, url: string, secret: string): Promise<string | undefined> {
    const challenge = randomId(32);
    const body = JSON.stringify({ type: 'verification', challenge });
    const outcome = await this.post(url, body, { id: `msg_verification_${randomId(16)}`, subscriptionId: id, secrets: [secret] }, true);
    if (outcome.kind === 'error') return outcome.reason;
    if (outcome.status < 200 || outcome.status > 299) return statusReason(outcome.status);
    if (outcome.overflow || outcome.text === undefined) return 'challenge_failed';
    let echoed: unknown;
    try {
      echoed = (JSON.parse(outcome.text) as { challenge?: unknown })?.challenge;
    } catch {
      return 'challenge_failed';
    }
    return typeof echoed === 'string' && equalConstantTime(echoed, challenge) ? undefined : 'challenge_failed';
  }

  private async post(
    url: string,
    body: string,
    signing: { id: string; subscriptionId: string; secrets: string[] },
    capture: boolean,
  ): Promise<PostOutcome> {
    if (!checkCallbackUrl(url).ok) return { kind: 'error', reason: 'private_address' };
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), runtime.callbackTimeoutMs);
    try {
      const response = await runtime.fetch(url, {
        method: 'POST',
        redirect: 'manual',
        signal: controller.signal,
        headers: signedHeaders({ ...signing, timestampSeconds: Math.floor(runtime.now() / SECOND), body }),
        body,
      });
      if (!capture || response.status < 200 || response.status > 299) {
        await response.body?.cancel().catch(() => {});
        return { kind: 'response', status: response.status, overflow: false };
      }
      const text = await readLimited(response.body, MAX_CALLBACK_RESPONSE_BYTES, controller.signal);
      return { kind: 'response', status: response.status, text, overflow: text === undefined };
    } catch {
      return { kind: 'error', reason: controller.signal.aborted ? 'timeout' : 'connection_refused' };
    } finally {
      clearTimeout(timer);
    }
  }

  private purge(now: number): void {
    this.sql.exec('DELETE FROM subscriptions WHERE expires_at <= ?', now);
    this.sql.exec("DELETE FROM deliveries WHERE status = 'pending' AND subscription_id NOT IN (SELECT id FROM subscriptions)");
    this.sql.exec("DELETE FROM deliveries WHERE status != 'pending' AND updated_at <= ?", now - LEDGER_TTL_MS);
    this.sql.exec(
      "UPDATE deliveries SET status = 'failed', body = '', next_attempt_at = NULL, last_result = 'expired', updated_at = ? WHERE status = 'pending' AND created_at <= ?",
      now,
      now - PENDING_MAX_AGE_MS,
    );
    this.sql.exec('DELETE FROM pending_summaries WHERE received_at <= ?', now - PENDING_MAX_AGE_MS);
    this.sql.exec('UPDATE subscriptions SET previous_secret = NULL, previous_secret_until = NULL WHERE previous_secret_until <= ?', now);
    this.sql.exec('DELETE FROM verified_callbacks WHERE verified_at <= ?', now - VERIFICATION_TTL_MS);
    this.sql.exec('DELETE FROM ingest_keys WHERE received_at <= ?', now - IDEMPOTENCY_TTL_MS);
    this.sql.exec('DELETE FROM rate_events WHERE expires_at <= ?', now);
    this.sql.exec('DELETE FROM consents WHERE expires_at <= ?', now);
    this.sql.exec('DELETE FROM derived WHERE touched_at <= ?', now - CACHE_TTL_MS);
    const expired = this.sql.exec<{ n: number; bytes: number | null }>('SELECT COUNT(*) AS n, SUM(bytes) AS bytes FROM blob_cache WHERE touched_at <= ?', now - CACHE_TTL_MS).one();
    if (expired.n > 0) {
      this.sql.exec('DELETE FROM blob_cache WHERE touched_at <= ?', now - CACHE_TTL_MS);
      this.setMeta('cache_bytes', Math.max(0, (this.meta('cache_bytes') ?? 0) - (expired.bytes ?? 0)));
    }
  }

  private windowDue(): number | undefined {
    const first = this.meta('window_first');
    const last = this.meta('window_last');
    if (first === undefined || last === undefined) return undefined;
    return Math.min(last + COALESCE_QUIET_MS, first + COALESCE_MAX_MS);
  }

  private flushWindow(now: number): void {
    const due = this.windowDue();
    if (due === undefined || now < due) return;
    const first = this.meta('window_first') as number;
    const last = this.meta('window_last') as number;
    const all = this.sql.exec<{ date: string }>('SELECT date FROM pending_dates ORDER BY date').toArray().map((row) => row.date);
    const held = this.sql.exec<{ date: string; body: string }>('SELECT date, body FROM pending_summaries ORDER BY date').toArray();
    this.sql.exec('DELETE FROM pending_dates');
    this.sql.exec('DELETE FROM pending_summaries');
    this.sql.exec("DELETE FROM meta WHERE key IN ('window_first', 'window_last')");
    const dates = all.slice(-MAX_EVENT_DATES);
    if (dates.length === 0) return;
    if (this.warmConfig() && this.meta('warm_at') === undefined) this.setMeta('warm_at', now);
    const batch = sha256Hex(`${first}|${dates.join(',')}`).slice(0, 24);
    const timestamp = iso(last);
    const subscriptions = this.sql.exec<SubscriptionRow>('SELECT * FROM subscriptions WHERE name = ? AND expires_at > ? ORDER BY id', EVENT_NAME, now).toArray();
    const kept = new Set(dates);
    const summaries = held.filter((row) => kept.has(row.date)).map((row) => ({ date: row.date, summary: JSON.parse(row.body) as Record<string, unknown> }));
    const pending = this.sql.exec<{ bytes: number | null }>("SELECT SUM(LENGTH(body)) AS bytes FROM deliveries WHERE status = 'pending'").one().bytes ?? 0;
    const fits = pending + MAX_EVENT_BYTES * subscriptions.length <= MAX_PENDING_BYTES;
    for (const subscription of subscriptions) {
      const eventId = `evt_${sha256Hex(`${batch}|${subscription.id}`).slice(0, 32)}`;
      const body = JSON.stringify({
        eventId,
        name: EVENT_NAME,
        timestamp,
        data: { dates, latest_date: dates[dates.length - 1], days: dates.length, summaries: fits ? summaries : [], received_at: timestamp },
        cursor: null,
      });
      if (new TextEncoder().encode(body).byteLength > MAX_EVENT_BYTES) continue;
      this.sql.exec(
        "INSERT OR IGNORE INTO deliveries (event_id, subscription_id, body, attempts, next_attempt_at, status, created_at, updated_at) VALUES (?, ?, ?, 0, ?, 'pending', ?, ?)",
        eventId,
        subscription.id,
        body,
        now,
        now,
        now,
      );
    }
    logEvent({ event: 'flush', days: dates.length, subscriptions: subscriptions.length });
  }

  private async attemptDue(now: number): Promise<number> {
    const due = this.sql
      .exec<DeliveryRow>(
        "SELECT event_id, subscription_id, body, attempts FROM deliveries WHERE status = 'pending' AND next_attempt_at <= ? ORDER BY next_attempt_at LIMIT ?",
        now,
        ATTEMPTS_PER_ALARM,
      )
      .toArray();
    await Promise.all(due.map((delivery) => this.attempt(delivery)));
    return due.length;
  }

  private async attempt(delivery: DeliveryRow): Promise<void> {
    const subscription = this.subscription(delivery.subscription_id);
    const started = runtime.now();
    if (!subscription || subscription.expires_at <= started) {
      this.sql.exec('DELETE FROM deliveries WHERE event_id = ?', delivery.event_id);
      return;
    }
    const secrets = [subscription.secret];
    if (subscription.previous_secret !== null && (subscription.previous_secret_until ?? 0) > started) secrets.push(subscription.previous_secret);
    const outcome = await this.post(subscription.url, delivery.body, { id: delivery.event_id, subscriptionId: subscription.id, secrets }, false);
    const now = runtime.now();
    const attempts = delivery.attempts + 1;
    const result = outcome.kind === 'error' ? outcome.reason : outcome.status >= 200 && outcome.status <= 299 ? 'delivered' : `http_${outcome.status}`;
    const redirected = outcome.kind === 'response' && outcome.status >= 300 && outcome.status <= 399;
    if (result === 'delivered') {
      this.finish(delivery.event_id, 'delivered', attempts, result, now);
      this.sql.exec('UPDATE subscriptions SET expires_at = MAX(expires_at, ?) WHERE id = ?', now + MAX_TTL_MS, subscription.id);
    } else if (result === 'http_410') {
      this.removeSubscription(subscription.id);
      this.sql.exec('DELETE FROM deliveries WHERE event_id = ?', delivery.event_id);
    } else if (result === 'http_413' || redirected || attempts > MAX_RETRIES) {
      this.finish(delivery.event_id, 'failed', attempts, result, now);
    } else {
      this.sql.exec(
        'UPDATE deliveries SET attempts = ?, next_attempt_at = ?, last_result = ?, updated_at = ? WHERE event_id = ?',
        attempts,
        now + (RETRY_DELAYS_MS[attempts - 1] ?? (RETRY_DELAYS_MS[RETRY_DELAYS_MS.length - 1] as number)),
        result,
        now,
        delivery.event_id,
      );
    }
    logEvent({ event: 'delivery', attempt: attempts, result });
  }

  private finish(eventId: string, status: string, attempts: number, result: string, now: number): void {
    this.sql.exec(
      'UPDATE deliveries SET status = ?, attempts = ?, next_attempt_at = NULL, last_result = ?, body = ?, updated_at = ? WHERE event_id = ?',
      status,
      attempts,
      result,
      '',
      now,
      eventId,
    );
  }

  private async scheduleAlarm(): Promise<void> {
    const times: number[] = [];
    const window = this.windowDue();
    if (window !== undefined) times.push(window);
    const warm = this.meta('warm_at');
    if (warm !== undefined) times.push(warm);
    const retry = this.sql.exec<{ next: number | null }>("SELECT MIN(next_attempt_at) AS next FROM deliveries WHERE status = 'pending'").one().next;
    if (retry !== null) times.push(retry);
    const expiries: [string, number][] = [
      ['SELECT MIN(touched_at) AS t FROM blob_cache', CACHE_TTL_MS],
      ['SELECT MIN(touched_at) AS t FROM derived', CACHE_TTL_MS],
      ['SELECT MIN(expires_at) AS t FROM rate_events', 0],
      ['SELECT MIN(expires_at) AS t FROM consents', 0],
      ['SELECT MIN(expires_at) AS t FROM subscriptions', 0],
      ['SELECT MIN(previous_secret_until) AS t FROM subscriptions', 0],
      ['SELECT MIN(verified_at) AS t FROM verified_callbacks', VERIFICATION_TTL_MS],
      ['SELECT MIN(received_at) AS t FROM ingest_keys', IDEMPOTENCY_TTL_MS],
      ["SELECT MIN(updated_at) AS t FROM deliveries WHERE status != 'pending'", LEDGER_TTL_MS],
      ["SELECT MIN(created_at) AS t FROM deliveries WHERE status = 'pending'", PENDING_MAX_AGE_MS],
      ['SELECT MIN(received_at) AS t FROM pending_summaries', PENDING_MAX_AGE_MS],
    ];
    for (const [query, ttl] of expiries) {
      const oldest = this.sql.exec<{ t: number | null }>(query).one().t;
      if (oldest !== null) times.push(oldest + ttl);
    }
    if (times.length === 0) {
      await this.ctx.storage.deleteAlarm();
      return;
    }
    await this.ctx.storage.setAlarm(Math.max(Math.min(...times), Date.now() + 1));
  }

  override async alarm(): Promise<void> {
    const now = runtime.now();
    this.purge(now);
    this.flushWindow(now);
    const attempted = await this.attemptDue(now);
    const warm = this.meta('warm_at');
    if (warm !== undefined && warm <= now) {
      if (attempted === 0) await this.warmStep();
      else this.setMeta('warm_at', now + SECOND);
    }
    await this.scheduleAlarm();
  }
}

function statusReason(status: number): string {
  if (status >= 300 && status <= 399) return 'redirect';
  if (status >= 400 && status <= 499) return 'http_4xx';
  if (status >= 500 && status <= 599) return 'http_5xx';
  return 'challenge_failed';
}
