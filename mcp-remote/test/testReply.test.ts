import { describe, expect, test } from 'vitest';
import { alarmAt, app, CALLBACK, dumpState, harness, ingest, INGEST_TOKEN, installHarness, obtainToken, ORIGIN, rpc, subscribeParams, subscriber } from './helpers';
import type { Env } from '../src/env';

installHarness();

type Overrides = Partial<Record<keyof Env, unknown>>;

const GITHUB: Overrides = { GITHUB_REPO: 'octo-synthetic/health-export', GITHUB_TOKEN: 'github_pat_SYNTHETIC', GITHUB_REF: 'main' };
const TEST_EVENT = { schema_version: '1.0', event_type: 'test', sent_at: '2026-05-14T21:00:00Z', app_version: '1.2.0', message: 'Test request' };
const FROZEN_REPLY = `{
  "ok": true,
  "test": true,
  "receiver": "pulsecommit-relay",
  "subscriptions": {
    "daily_export": { "count": 1 },
    "workout": { "count": 1, "workout_types": ["outdoor_run"] }
  },
  "history_source": "github"
}`;

async function subscribe(token: string, name: string, args: unknown, path: string, extra: Record<string, unknown> = {}): Promise<string> {
  const response = await rpc(token, 'events/subscribe', subscribeParams({ name, arguments: args, ...extra }, { url: `${CALLBACK}/${path}` }));
  expect(response.body.error).toBeUndefined();
  return response.body.result.id as string;
}

async function reply(overrides: Overrides = {}): Promise<any> {
  const response = await ingest(TEST_EVENT, { overrides });
  expect(response.status).toBe(200);
  return response.json();
}

describe('the reply to a test event', () => {
  test('no subscriptions, demo source', async () => {
    expect(await reply()).toEqual({
      ok: true,
      test: true,
      receiver: 'pulsecommit-relay',
      subscriptions: { daily_export: { count: 0 }, workout: { count: 0 } },
      history_source: 'demo',
    });
  });

  test('a day subscription only', async () => {
    subscriber();
    await subscribe(await obtainToken(), 'day.exported', {}, 'day');
    expect((await reply()).subscriptions).toEqual({ daily_export: { count: 1 }, workout: { count: 0 } });
  });

  test('a day and a filtered workout subscription with a GitHub source give the frozen reply', async () => {
    subscriber();
    const token = await obtainToken();
    await subscribe(token, 'day.exported', {}, 'day');
    await subscribe(token, 'workout.finished', { workout_types: ['outdoor_run'] }, 'run');
    expect(await reply(GITHUB)).toEqual(JSON.parse(FROZEN_REPLY));
  });

  test('two filters are reported as one sorted union', async () => {
    subscriber();
    const token = await obtainToken();
    await subscribe(token, 'workout.finished', { workout_types: ['yoga', 'outdoor_run'] }, 'a');
    await subscribe(token, 'workout.finished', { workout_types: ['swimming', 'outdoor_run'] }, 'b');
    expect((await reply()).subscriptions.workout).toEqual({ count: 2, workout_types: ['outdoor_run', 'swimming', 'yoga'] });
  });

  test('a subscription without a filter next to a filtered one gives null', async () => {
    subscriber();
    const token = await obtainToken();
    await subscribe(token, 'workout.finished', { workout_types: ['outdoor_run'] }, 'run');
    await subscribe(token, 'workout.finished', {}, 'all');
    expect((await reply()).subscriptions.workout).toEqual({ count: 2, workout_types: null });
  });

  test('an expired subscription is not counted and nothing in storage changes', async () => {
    subscriber();
    const token = await obtainToken();
    await subscribe(token, 'day.exported', {}, 'day', { ttlMs: 3_600_000 });
    await subscribe(token, 'workout.finished', { workout_types: ['outdoor_run'] }, 'run', { ttlMs: 3_600_000 });
    await subscribe(token, 'workout.finished', { workout_types: ['yoga'] }, 'yoga', { ttlMs: 7_200_000 });
    harness.clock.now += 3_600_000;
    const before = await dumpState();
    const alarmBefore = await alarmAt();
    expect(JSON.parse(before).subscriptions).toHaveLength(3);
    expect((await reply()).subscriptions).toEqual({ daily_export: { count: 0 }, workout: { count: 1, workout_types: ['yoga'] } });
    expect(await dumpState()).toBe(before);
    expect(await alarmAt()).toBe(alarmBefore);
  });

  test('sends no callback and carries no address, id, client, repository or secret', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const ids = [await subscribe(token, 'day.exported', {}, 'day'), await subscribe(token, 'workout.finished', {}, 'all')];
    const stored = JSON.parse(await dumpState()).subscriptions as { principal: string; secret: string }[];
    harness.calls = [];
    seen.events.length = 0;
    const text = JSON.stringify(await reply(GITHUB));
    expect(harness.calls).toEqual([]);
    expect(seen.events).toEqual([]);
    expect(text).not.toContain('://');
    expect(text).not.toContain('example.com');
    for (const hidden of [...ids, ...stored.flatMap((row) => [row.principal, row.secret]), 'Synthetic Test Client', 'octo-synthetic', 'health-export', 'SYNTHETIC', INGEST_TOKEN]) {
      expect(text).not.toContain(hidden);
    }
  });

  test.each([
    ['a repository without a token', { GITHUB_REPO: 'octo-synthetic/health-export' }],
    ['a token without a repository', { GITHUB_TOKEN: 'github_pat_SYNTHETIC' }],
    ['an invalid repository', { ...GITHUB, GITHUB_REPO: 'octo-synthetic' }],
    ['an invalid ref', { ...GITHUB, GITHUB_REF: 'octo synthetic..ref' }],
  ])('%s is reported as unavailable history without details', async (_label, overrides) => {
    expect(await reply(overrides)).toEqual({
      ok: true,
      test: true,
      receiver: 'pulsecommit-relay',
      subscriptions: { daily_export: { count: 0 }, workout: { count: 0 } },
      history_configuration: 'unavailable',
    });
  });

  test('a wrong or missing token gives 401 with none of the new fields', async () => {
    for (const token of ['wrong-token', null]) {
      const response = await ingest(TEST_EVENT, { token });
      expect(response.status).toBe(401);
      expect(await response.json()).toEqual({ error: 'unauthorized' });
    }
  });
});

describe.each(['/', '/healthz'])('the status route %s', (path) => {
  test.each(['POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS'])('%s is 405 with JSON and no secrets', async (method) => {
    const response = await app(new Request(`${ORIGIN}${path}`, { method, headers: { Authorization: `Bearer ${INGEST_TOKEN}` } }), GITHUB);
    expect(response.status).toBe(405);
    expect(response.headers.get('Allow')).toBe('GET, HEAD');
    expect(await response.json()).toEqual({ error: 'method_not_allowed', receiver: 'pulsecommit-relay' });
  });

  test('GET and HEAD keep the plain-text answer', async () => {
    const get = await app(new Request(`${ORIGIN}${path}`));
    expect(get.status).toBe(200);
    expect(get.headers.get('Content-Type')).toBe('text/plain; charset=utf-8');
    expect(await get.text()).toBe(path === '/' ? 'pulsecommit-mcp remote, see /mcp\n' : 'ok\n');
    expect((await app(new Request(`${ORIGIN}${path}`, { method: 'HEAD' }))).status).toBe(200);
  });
});
