import { DurableObject } from 'cloudflare:workers';
import { canonicalJson, equalConstantTime, randomId, sha256Hex } from './crypto.js';
import type { Env } from './env.js';
import {
  ERROR_CALLBACK_ENDPOINT,
  ERROR_INVALID_PARAMS,
  ERROR_LIMIT,
  EVENT_NAME,
  failure,
  MAX_EVENT_DATES,
  type RpcOutcome,
} from './events/catalog.js';
import { secretKey, signedHeaders } from './events/sign.js';
import { checkCallbackUrl } from './events/url.js';
import { logEvent, runtime } from './runtime.js';

const SECOND = 1000;
const MINUTE = 60 * SECOND;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

export const COALESCE_QUIET_MS = 30 * SECOND;
export const COALESCE_MAX_MS = 5 * MINUTE;
export const IDEMPOTENCY_TTL_MS = 7 * DAY;
export const DEFAULT_TTL_MS = 7 * DAY;
export const MIN_TTL_MS = HOUR;
export const MAX_TTL_MS = 30 * DAY;
export const SECRET_OVERLAP_MS = 10 * MINUTE;
export const VERIFICATION_TTL_MS = DAY;
export const MAX_SUBSCRIPTIONS = 25;
export const MAX_RETRIES = 3;
export const RETRY_DELAYS_MS = [30 * SECOND, 2 * MINUTE, 8 * MINUTE];
export const MAX_EVENT_BYTES = 256 * 1024;
export const LEDGER_TTL_MS = 7 * DAY;
export const LOGIN_IP_LIMIT = 5;
export const LOGIN_IP_WINDOW_MS = 15 * MINUTE;
export const LOGIN_GLOBAL_LIMIT = 20;
export const LOGIN_GLOBAL_WINDOW_MS = HOUR;
export const CACHE_ENTRY_MAX_CHARS = 1_500_000;
export const CACHE_TOTAL_MAX_BYTES = 200 * 1024 * 1024;
export const CACHE_TTL_MS = 30 * DAY;
const ATTEMPTS_PER_ALARM = 40;
const MAX_CHALLENGE_RESPONSE_CHARS = 64 * 1024;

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

export interface LoginReservation {
  allowed: boolean;
  id?: number;
  retryAfterSeconds?: number;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function iso(ms: number): string {
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

export function subscriptionId(principal: string, url: string, name: string, args: unknown): string {
  return `sub_${sha256Hex(canonicalJson([principal, url, name, args])).slice(0, 32)}`;
}

export function grantedTtlMs(ttlMs: unknown): number | undefined {
  if (ttlMs === undefined) return DEFAULT_TTL_MS;
  if (ttlMs === null) return MAX_TTL_MS;
  if (typeof ttlMs !== 'number' || !Number.isFinite(ttlMs)) return undefined;
  return Math.min(Math.max(ttlMs, MIN_TTL_MS), MAX_TTL_MS);
}

export class PulseState extends DurableObject<Env> {
  private readonly sql: SqlStorage;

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
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS deliveries (
        event_id TEXT PRIMARY KEY, subscription_id TEXT NOT NULL, body TEXT NOT NULL, attempts INTEGER NOT NULL,
        next_attempt_at INTEGER, status TEXT NOT NULL, last_result TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS login_attempts (id INTEGER PRIMARY KEY AUTOINCREMENT, ip TEXT NOT NULL, at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS blob_cache (sha TEXT PRIMARY KEY, body TEXT NOT NULL, bytes INTEGER NOT NULL, stored_at INTEGER NOT NULL);
    `);
  }

  private meta(key: string): number | undefined {
    const row = this.sql.exec<{ value: number }>('SELECT value FROM meta WHERE key = ?', key).toArray()[0];
    return row?.value;
  }

  private setMeta(key: string, value: number): void {
    this.sql.exec('INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value', key, value);
  }

  async ingest(key: string, date: string): Promise<{ duplicate: boolean }> {
    const now = runtime.now();
    this.sql.exec('DELETE FROM ingest_keys WHERE received_at <= ?', now - IDEMPOTENCY_TTL_MS);
    const seen = this.sql.exec('SELECT 1 FROM ingest_keys WHERE key = ?', key).toArray().length > 0;
    if (seen) return { duplicate: true };
    this.sql.exec('INSERT INTO ingest_keys (key, date, received_at) VALUES (?, ?, ?)', key, date, now);
    this.sql.exec('INSERT OR IGNORE INTO pending_dates (date) VALUES (?)', date);
    if (this.meta('window_first') === undefined) this.setMeta('window_first', now);
    this.setMeta('window_last', now);
    await this.scheduleAlarm();
    return { duplicate: false };
  }

  async reserveLogin(ip: string): Promise<LoginReservation> {
    const now = runtime.now();
    this.sql.exec('DELETE FROM login_attempts WHERE at <= ?', now - LOGIN_GLOBAL_WINDOW_MS);
    const perIp = this.sql.exec<{ at: number }>('SELECT at FROM login_attempts WHERE ip = ? AND at > ? ORDER BY at', ip, now - LOGIN_IP_WINDOW_MS).toArray();
    const global = this.sql.exec<{ at: number }>('SELECT at FROM login_attempts ORDER BY at').toArray();
    let retryAt = 0;
    if (perIp.length >= LOGIN_IP_LIMIT) retryAt = Math.max(retryAt, (perIp[perIp.length - LOGIN_IP_LIMIT] as { at: number }).at + LOGIN_IP_WINDOW_MS);
    if (global.length >= LOGIN_GLOBAL_LIMIT) {
      retryAt = Math.max(retryAt, (global[global.length - LOGIN_GLOBAL_LIMIT] as { at: number }).at + LOGIN_GLOBAL_WINDOW_MS);
    }
    if (retryAt > 0) return { allowed: false, retryAfterSeconds: Math.max(1, Math.ceil((retryAt - now) / SECOND)) };
    const row = this.sql.exec<{ id: number }>('INSERT INTO login_attempts (ip, at) VALUES (?, ?) RETURNING id', ip, now).one();
    await this.scheduleAlarm();
    return { allowed: true, id: row.id };
  }

  async clearLogin(id: number): Promise<void> {
    this.sql.exec('DELETE FROM login_attempts WHERE id = ?', id);
    await this.scheduleAlarm();
  }

  async cacheGet(shas: string[]): Promise<Record<string, string>> {
    const found: Record<string, string> = {};
    const cutoff = runtime.now() - CACHE_TTL_MS;
    for (const sha of shas.slice(0, 100)) {
      const row = this.sql.exec<{ body: string }>('SELECT body FROM blob_cache WHERE sha = ? AND stored_at > ?', sha, cutoff).toArray()[0];
      if (row) found[sha] = row.body;
    }
    return found;
  }

  async cachePut(sha: string, body: string): Promise<boolean> {
    if (!/^[0-9a-f]{40,64}$/.test(sha) || body.length > CACHE_ENTRY_MAX_CHARS) return false;
    const now = runtime.now();
    this.sql.exec('DELETE FROM blob_cache WHERE stored_at <= ?', now - CACHE_TTL_MS);
    this.sql.exec('INSERT OR REPLACE INTO blob_cache (sha, body, bytes, stored_at) VALUES (?, ?, ?, ?)', sha, body, body.length, now);
    let total = this.sql.exec<{ total: number | null }>('SELECT SUM(bytes) AS total FROM blob_cache').one().total ?? 0;
    if (total > CACHE_TOTAL_MAX_BYTES) {
      for (const row of this.sql.exec<{ sha: string; bytes: number }>('SELECT sha, bytes FROM blob_cache ORDER BY stored_at, sha').toArray()) {
        if (total <= CACHE_TOTAL_MAX_BYTES || row.sha === sha) break;
        this.sql.exec('DELETE FROM blob_cache WHERE sha = ?', row.sha);
        total -= row.bytes;
      }
    }
    await this.scheduleAlarm();
    return true;
  }

  async cacheStats(): Promise<{ entries: number; bytes: number }> {
    const row = this.sql.exec<{ entries: number; bytes: number | null }>('SELECT COUNT(*) AS entries, SUM(bytes) AS bytes FROM blob_cache').one();
    return { entries: row.entries, bytes: row.bytes ?? 0 };
  }

  async subscribe(principal: string, params: unknown): Promise<RpcOutcome> {
    if (!isRecord(params)) return failure(ERROR_INVALID_PARAMS, 'params must be an object');
    if (params.name !== EVENT_NAME) return failure(ERROR_INVALID_PARAMS, 'Unknown event name', { kind: 'event' });
    const args = params.arguments === undefined ? {} : params.arguments;
    if (!isRecord(args)) return failure(ERROR_INVALID_PARAMS, 'arguments must be an object');
    const unknown = Object.keys(args);
    if (unknown.length > 0) return failure(ERROR_INVALID_PARAMS, `${EVENT_NAME} takes no arguments`, { unknown: unknown.slice(0, 10).map((k) => k.slice(0, 64)) });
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
    const id = subscriptionId(principal, url, EVENT_NAME, args);

    this.purge(runtime.now());
    const existing = this.subscription(id);
    if (!existing) {
      const count = this.sql.exec<{ n: number }>('SELECT COUNT(*) AS n FROM subscriptions').one().n;
      if (count >= MAX_SUBSCRIPTIONS) {
        return failure(ERROR_LIMIT, 'Subscription limit reached', { limit: 'subscriptions', max: MAX_SUBSCRIPTIONS });
      }
    }

    if (!this.recentlyVerified(principal, url)) {
      const reason = await this.verifyCallback(id, url, secret);
      if (reason !== undefined) {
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
      const count = this.sql.exec<{ n: number }>('SELECT COUNT(*) AS n FROM subscriptions').one().n;
      if (count >= MAX_SUBSCRIPTIONS) {
        return failure(ERROR_LIMIT, 'Subscription limit reached', { limit: 'subscriptions', max: MAX_SUBSCRIPTIONS });
      }
      this.sql.exec(
        'INSERT INTO subscriptions (id, principal, name, arguments, url, secret, expires_at, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
        id,
        principal,
        EVENT_NAME,
        canonicalJson(args),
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

  async unsubscribe(principal: string, params: unknown): Promise<RpcOutcome> {
    if (!isRecord(params)) return failure(ERROR_INVALID_PARAMS, 'params must be an object');
    if (typeof params.name !== 'string') return failure(ERROR_INVALID_PARAMS, 'name must be a string');
    const args = params.arguments === undefined ? {} : params.arguments;
    if (!isRecord(args)) return failure(ERROR_INVALID_PARAMS, 'arguments must be an object');
    const delivery = params.delivery;
    if (!isRecord(delivery) || typeof delivery.url !== 'string') return failure(ERROR_INVALID_PARAMS, 'delivery.url must be a string');
    const checked = checkCallbackUrl(delivery.url);
    if (checked.ok) this.removeSubscription(subscriptionId(principal, checked.href, params.name, args));
    await this.scheduleAlarm();
    logEvent({ event: 'unsubscribe', result: 'ok' });
    return { ok: true, result: {} };
  }

  async listSubscriptions(): Promise<{ id: string; expiresAt: number; hasPreviousSecret: boolean }[]> {
    return this.sql
      .exec<SubscriptionRow>('SELECT * FROM subscriptions ORDER BY id')
      .toArray()
      .map((row) => ({ id: row.id, expiresAt: row.expires_at, hasPreviousSecret: row.previous_secret !== null }));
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
    const outcome = await this.post(url, body, {
      id: `msg_verification_${randomId(16)}`,
      subscriptionId: id,
      secrets: [secret],
    });
    if (outcome.kind === 'error') return outcome.reason;
    if (outcome.status < 200 || outcome.status > 299) {
      await outcome.response.body?.cancel().catch(() => {});
      return statusReason(outcome.status);
    }
    let echoed: unknown;
    try {
      const text = await outcome.response.text();
      if (text.length > MAX_CHALLENGE_RESPONSE_CHARS) return 'challenge_failed';
      echoed = (JSON.parse(text) as { challenge?: unknown })?.challenge;
    } catch {
      return 'challenge_failed';
    }
    return typeof echoed === 'string' && equalConstantTime(echoed, challenge) ? undefined : 'challenge_failed';
  }

  private async post(
    url: string,
    body: string,
    signing: { id: string; subscriptionId: string; secrets: string[] },
  ): Promise<{ kind: 'response'; status: number; response: Response } | { kind: 'error'; reason: string }> {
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
      return { kind: 'response', status: response.status, response };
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
    this.sql.exec('UPDATE subscriptions SET previous_secret = NULL, previous_secret_until = NULL WHERE previous_secret_until <= ?', now);
    this.sql.exec('DELETE FROM verified_callbacks WHERE verified_at <= ?', now - VERIFICATION_TTL_MS);
    this.sql.exec('DELETE FROM ingest_keys WHERE received_at <= ?', now - IDEMPOTENCY_TTL_MS);
    this.sql.exec('DELETE FROM login_attempts WHERE at <= ?', now - LOGIN_GLOBAL_WINDOW_MS);
    this.sql.exec('DELETE FROM blob_cache WHERE stored_at <= ?', now - CACHE_TTL_MS);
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
    this.sql.exec('DELETE FROM pending_dates');
    this.sql.exec("DELETE FROM meta WHERE key IN ('window_first', 'window_last')");
    const dates = all.slice(-MAX_EVENT_DATES);
    if (dates.length === 0) return;
    const batch = sha256Hex(`${first}|${dates.join(',')}`).slice(0, 24);
    const timestamp = iso(last);
    const subscriptions = this.sql.exec<SubscriptionRow>('SELECT * FROM subscriptions WHERE expires_at > ? ORDER BY id', now).toArray();
    for (const subscription of subscriptions) {
      const eventId = `evt_${sha256Hex(`${batch}|${subscription.id}`).slice(0, 32)}`;
      const body = JSON.stringify({
        eventId,
        name: EVENT_NAME,
        timestamp,
        data: { dates, latest_date: dates[dates.length - 1], days: dates.length, received_at: timestamp },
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

  private async attemptDue(now: number): Promise<void> {
    const due = this.sql
      .exec<DeliveryRow>(
        "SELECT event_id, subscription_id, body, attempts FROM deliveries WHERE status = 'pending' AND next_attempt_at <= ? ORDER BY next_attempt_at LIMIT ?",
        now,
        ATTEMPTS_PER_ALARM,
      )
      .toArray();
    await Promise.all(due.map((delivery) => this.attempt(delivery)));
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
    const outcome = await this.post(subscription.url, delivery.body, { id: delivery.event_id, subscriptionId: subscription.id, secrets });
    const now = runtime.now();
    const attempts = delivery.attempts + 1;
    let result: string;
    if (outcome.kind === 'response') {
      await outcome.response.body?.cancel().catch(() => {});
      result = outcome.status >= 200 && outcome.status <= 299 ? 'delivered' : `http_${outcome.status}`;
    } else {
      result = outcome.reason;
    }
    if (result === 'delivered') {
      this.finish(delivery.event_id, 'delivered', attempts, result, now);
    } else if (result === 'http_410') {
      this.removeSubscription(subscription.id);
      this.sql.exec('DELETE FROM deliveries WHERE event_id = ?', delivery.event_id);
    } else if (result === 'http_413' || attempts > MAX_RETRIES) {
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
    const retry = this.sql.exec<{ next: number | null }>("SELECT MIN(next_attempt_at) AS next FROM deliveries WHERE status = 'pending'").one().next;
    if (retry !== null) times.push(retry);
    const expiries: [string, number][] = [
      ['SELECT MIN(stored_at) AS t FROM blob_cache', CACHE_TTL_MS],
      ['SELECT MIN(at) AS t FROM login_attempts', LOGIN_GLOBAL_WINDOW_MS],
      ['SELECT MIN(expires_at) AS t FROM subscriptions', 0],
      ['SELECT MIN(previous_secret_until) AS t FROM subscriptions', 0],
      ['SELECT MIN(verified_at) AS t FROM verified_callbacks', VERIFICATION_TTL_MS],
      ['SELECT MIN(received_at) AS t FROM ingest_keys', IDEMPOTENCY_TTL_MS],
      ["SELECT MIN(updated_at) AS t FROM deliveries WHERE status != 'pending'", LEDGER_TTL_MS],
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
    await this.attemptDue(now);
    await this.scheduleAlarm();
  }
}

function statusReason(status: number): string {
  if (status >= 300 && status <= 399) return 'redirect';
  if (status >= 400 && status <= 499) return 'http_4xx';
  if (status >= 500 && status <= 599) return 'http_5xx';
  return 'challenge_failed';
}
