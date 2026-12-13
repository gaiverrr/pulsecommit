import { Webhook } from 'standardwebhooks';
import { describe, expect, test } from 'vitest';
import {
  alarmAt,
  CALLBACK,
  dailyExport,
  dumpState,
  fireAlarm,
  harness,
  ingest,
  installHarness,
  obtainToken,
  obtainTokenFor,
  type Recorded,
  rpc,
  SECRET_A,
  SECRET_B,
  state,
  subscribeParams,
  subscriber,
} from './helpers';

installHarness();

const DAY = 24 * 60 * 60 * 1000;
const WORKOUT_URL = `${CALLBACK}/workouts`;

function workoutEnvelope(extra: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    schema_version: '1.0',
    event_type: 'workout',
    date: '2026-11-23',
    idempotency_key: 'pc-workout-666ff6ccaa5b',
    workout: {
      type: 'outdoor_run',
      start_date: '2026-11-23T17:30:00Z',
      end_date: '2026-11-23T18:05:00Z',
      timezone: 'Europe/Lisbon',
      duration_minutes: 31,
      distance_km: 5.01,
      avg_hr: 151.2,
      recorded_intervals: [{ kind: 'lap', start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T17:35:00Z', duration_seconds: 300 }],
    },
    workout_text: 'SYNTHETIC-WORKOUT-CANARY Outdoor Run 5.01 km',
    ...extra,
  };
}

function subscribeWorkout(token: string, delivery: Record<string, unknown> = {}) {
  return rpc(token, 'events/subscribe', subscribeParams({ name: 'workout.finished' }, { url: WORKOUT_URL, ...delivery }));
}

function verifies(secret: string, call: Recorded): boolean {
  try {
    new Webhook(secret).verify(call.body, {
      'webhook-id': call.headers['webhook-id']!,
      'webhook-timestamp': call.headers['webhook-timestamp']!,
      'webhook-signature': call.headers['webhook-signature']!,
    });
    return true;
  } catch {
    return false;
  }
}

async function stored(): Promise<any> {
  return JSON.parse(await dumpState());
}

describe('unknown event types', () => {
  test('are answered 200 ignored after the token and schema checks, with no state change', async () => {
    subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    await subscribeWorkout(token);
    const before = await dumpState();
    harness.calls = [];
    for (const body of [
      { schema_version: '1.0', event_type: 'weekly' },
      { schema_version: '1.3', event_type: 'sleep_summary', date: 'not-a-date', idempotency_key: 'has spaces' },
      { schema_version: '1.0', event_type: 7 },
      { schema_version: '1.0' },
    ]) {
      const response = await ingest(body);
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({ ok: true, ignored: true });
    }
    expect(await dumpState()).toBe(before);
    expect(harness.calls).toEqual([]);

    expect((await ingest({ schema_version: '1.0', event_type: 'weekly' }, { token: 'wrong-token' })).status).toBe(401);
    expect((await ingest({ schema_version: '2.0', event_type: 'weekly' })).status).toBe(400);
  });
});

describe('events/list with two events', () => {
  test('lists day.exported and workout.finished with an accurate workout schema', async () => {
    const token = await obtainToken();
    const { events } = (await rpc(token, 'events/list', {})).body.result;
    expect(events.map((event: { name: string }) => event.name)).toEqual(['day.exported', 'workout.finished']);
    const workout = events[1];
    expect(workout.delivery).toEqual(['webhook']);
    expect(workout.inputSchema).toEqual({ type: 'object', properties: {}, additionalProperties: false });
    expect(workout.payloadSchema.required).toEqual(['date', 'idempotency_key', 'workout', 'workout_text', 'received_at']);
    expect(workout.payloadSchema.additionalProperties).toBe(false);
    expect(workout.payloadSchema.properties.workout.additionalProperties).toBe(true);
    expect(workout.payloadSchema.properties.workout.required).toEqual(['type', 'start_date', 'end_date']);
    expect(workout.payloadSchema.properties.idempotency_key.pattern).toBe('^pc-workout-[0-9a-f]{12}$');
    expect(workout.description).toContain('before');
  });

  test('workout.finished takes no arguments and unknown names are still refused', async () => {
    subscriber();
    const token = await obtainToken();
    const withArgument = await rpc(token, 'events/subscribe', subscribeParams({ name: 'workout.finished', arguments: { type: 'outdoor_run' } }));
    expect(withArgument.body.error.code).toBe(-32602);
    expect((await rpc(token, 'events/subscribe', subscribeParams({ name: 'workout.started' }))).body.error.code).toBe(-32602);
    expect(harness.calls).toEqual([]);
  });
});

describe('POST /ingest with event_type workout', () => {
  test.each([
    ['a date with time', { date: '2026-11-23T18:05:00Z' }, 'invalid_date'],
    ['an impossible date', { date: '2026-02-30' }, 'invalid_date'],
    ['a missing date', { date: undefined }, 'invalid_date'],
    ['a daily export key', { idempotency_key: 'pc-2026-11-23-0123456789ab' }, 'invalid_idempotency_key'],
    ['a key with 11 hex characters', { idempotency_key: 'pc-workout-666ff6ccaa5' }, 'invalid_idempotency_key'],
    ['a key with upper case hex', { idempotency_key: 'pc-workout-666FF6CCAA5B' }, 'invalid_idempotency_key'],
    ['a missing key', { idempotency_key: undefined }, 'invalid_idempotency_key'],
    ['a workout that is a string', { workout: 'outdoor_run' }, 'invalid_workout'],
    ['a workout that is an array', { workout: [] }, 'invalid_workout'],
    ['a missing workout', { workout: undefined }, 'invalid_workout'],
    ['a workout without type', { workout: { start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T18:05:00Z' } }, 'invalid_workout'],
    ['a workout without end_date', { workout: { type: 'outdoor_run', start_date: '2026-11-23T17:30:00Z' } }, 'invalid_workout'],
    ['a start_date that is not an ISO date-time', { workout: { type: 'outdoor_run', start_date: 'yesterday-ish', end_date: '2026-11-23T18:05:00Z' } }, 'invalid_workout'],
    ['an end_date without a zone', { workout: { type: 'outdoor_run', start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T18:05:00' } }, 'invalid_workout'],
    ['an end_date with month 13', { workout: { type: 'outdoor_run', start_date: '2026-11-23T17:30:00Z', end_date: '2026-13-23T18:05:00Z' } }, 'invalid_workout'],
    [
      'a workout nested 9 levels deep',
      { workout: { type: 'outdoor_run', start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T18:05:00Z', a: { b: { c: { d: { e: { f: { g: { h: { i: 1 } } } } } } } } } },
      'invalid_workout',
    ],
    ['a workout_text that is not a string', { workout_text: 5 }, 'invalid_workout_text'],
    ['a missing workout_text', { workout_text: undefined }, 'invalid_workout_text'],
  ])('refuses %s with 400 and stores nothing', async (_label, extra, error) => {
    subscriber();
    const token = await obtainToken();
    await subscribeWorkout(token);
    harness.calls = [];
    const response = await ingest(workoutEnvelope(extra));
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error });
    const rows = await stored();
    expect(rows.ingest_keys).toEqual([]);
    expect(rows.deliveries).toEqual([]);
    await fireAlarm();
    expect(harness.calls).toEqual([]);
  });

  const laps = (count: number) =>
    Array.from({ length: count }, () => ({ kind: 'lap', start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T17:35:00Z', duration_seconds: 300 }));
  const swim = (count: number, extra: Record<string, unknown> = {}) =>
    workoutEnvelope({ workout: { type: 'pool_swim', start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T18:05:00Z', distance_meters: 2000, recorded_intervals: laps(count) }, ...extra });

  test('a workout nested 8 levels deep is accepted, and very deep nesting is 400, not 500', async () => {
    const deep = (levels: number): unknown => {
      let value: unknown = 1;
      for (let i = 0; i < levels; i++) value = { n: value };
      return value;
    };
    const base = { type: 'outdoor_run', start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T18:05:00Z' };
    expect((await ingest(workoutEnvelope({ workout: { ...base, a: deep(7) } }))).status).toBe(200);
    for (const levels of [8, 1000, 5000]) {
      const response = await ingest(workoutEnvelope({ idempotency_key: 'pc-workout-0000000000aa', workout: { ...base, a: deep(levels) } }));
      expect(response.status).toBe(400);
      expect(await response.json()).toEqual({ error: 'invalid_workout' });
    }
    expect((await stored()).ingest_keys).toHaveLength(1);
  });

  test('a workout whose event would exceed 256 KiB is delivered without its intervals, with their count', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await subscribeWorkout(token);
    const big = swim(2600);
    expect(JSON.stringify(big).length).toBeGreaterThan(256 * 1024);
    for (let attempt = 0; attempt < 3; attempt++) {
      const response = await ingest(big);
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({ ok: true, duplicate: attempt > 0 });
    }
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    const body = seen.events[0]!.body;
    expect(new TextEncoder().encode(body).byteLength).toBeLessThan(256 * 1024);
    const { data } = JSON.parse(body);
    expect(data.workout).toEqual({ type: 'pool_swim', start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T18:05:00Z', distance_meters: 2000, recorded_intervals_omitted: 2600 });
    expect(data.workout_text).toBe('SYNTHETIC-WORKOUT-CANARY Outdoor Run 5.01 km');
    expect(verifies(SECRET_A, seen.events[0]!)).toBe(true);
  });

  test('2000 intervals fit and are delivered in full', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await subscribeWorkout(token);
    expect((await ingest(swim(2000))).status).toBe(200);
    await fireAlarm();
    const { data } = JSON.parse(seen.events[0]!.body);
    expect(data.workout.recorded_intervals).toHaveLength(2000);
    expect('recorded_intervals_omitted' in data.workout).toBe(false);
  });

  test('an oversized text is dropped too, and a workout that still does not fit is accepted and not delivered', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await subscribeWorkout(token);
    const longText = await ingest(swim(10, { workout_text: 't'.repeat(300 * 1024) }));
    expect(await longText.json()).toEqual({ ok: true, duplicate: false });
    await fireAlarm();
    const { data } = JSON.parse(seen.events[0]!.body);
    expect(data.workout_text).toBe('');
    expect(data.workout).toMatchObject({ recorded_intervals_omitted: 10, workout_text_omitted: true });

    const huge = workoutEnvelope({
      idempotency_key: 'pc-workout-0000000000bb',
      workout: { type: 'other', start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T18:05:00Z', note: 'n'.repeat(300 * 1024) },
    });
    const response = await ingest(huge);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, duplicate: false, delivered: false });
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect((await stored()).deliveries).toHaveLength(1);
    expect((await ingest(huge)).status).toBe(200);
  });

  test('with no subscriber an oversized workout is 200, and only a request over 1 MiB is 413', async () => {
    const response = await ingest(swim(2600));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, duplicate: false });
    expect((await ingest(swim(12_000, { idempotency_key: 'pc-workout-0000000000cc' }))).status).toBe(413);
    expect((await stored()).ingest_keys).toHaveLength(1);
  });

  test('a daily export cannot use up a workout key', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await subscribeWorkout(token);
    expect((await ingest(dailyExport('2026-11-23', 'pc-workout-666ff6ccaa5b'))).status).toBe(200);
    const response = await ingest(workoutEnvelope());
    expect(await response.json()).toEqual({ ok: true, duplicate: false });
    await fireAlarm();
    expect(seen.events.map((call) => JSON.parse(call.body).name)).toEqual(['workout.finished']);
    expect((await stored()).ingest_keys.map((row: { key: string }) => row.key).sort()).toEqual(['daily:pc-workout-666ff6ccaa5b', 'workout:pc-workout-666ff6ccaa5b']);
  });

  test('an app-shaped workout without distance or heart rate and with the emoji line is delivered unchanged', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await subscribeWorkout(token);
    const workout = {
      type: 'traditional_strength_training',
      start_date: '2026-11-23T17:30:00Z',
      end_date: '2026-11-23T18:05:00Z',
      timezone: 'Europe/Lisbon',
      duration_minutes: 35,
      duration_seconds: 2100,
      elapsed_seconds: 2100,
      active_energy_kcal: 212.4,
    };
    const text = '\u{1F3C1} Workout finished\nTraditional Strength Training\nTime (Europe/Lisbon): 2026-11-23 17:30\u20132026-11-23 18:05\nDuration: 35 min';
    expect((await ingest(workoutEnvelope({ workout, workout_text: text }))).status).toBe(200);
    await fireAlarm();
    const call = seen.events[0]!;
    const { data } = JSON.parse(call.body);
    expect(data.workout).toEqual(workout);
    expect(data.workout_text).toBe(text);
    expect(data.workout_text.startsWith('\u{1F3C1} Workout finished')).toBe(true);
    expect(verifies(SECRET_A, call)).toBe(true);
  });

  test('delivers one signed workout.finished event right away, without a window, flush or warm-up', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const { result } = (await subscribeWorkout(token)).body;
    const receivedAt = harness.clock.now;
    const response = await ingest(workoutEnvelope(), { overrides: { GITHUB_REPO: 'octo/health', GITHUB_TOKEN: 'github_pat_SYNTHETIC', GITHUB_REF: 'main' } });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, duplicate: false });

    const before = await stored();
    expect(before.pending_dates).toEqual([]);
    expect(before.meta.map((row: { key: string }) => row.key)).not.toContain('window_first');
    expect(before.meta.map((row: { key: string }) => row.key)).not.toContain('window_last');
    expect(before.meta.map((row: { key: string }) => row.key)).not.toContain('warm_at');
    expect(before.ingest_keys).toEqual([{ key: 'workout:pc-workout-666ff6ccaa5b', date: '2026-11-23', received_at: receivedAt }]);
    expect(await alarmAt()).toBe(receivedAt);
    expect(seen.events).toHaveLength(0);

    expect(await fireAlarm()).toBe(true);
    expect(seen.events).toHaveLength(1);
    expect(harness.calls.filter((call) => call.url.includes('api.github.com'))).toEqual([]);
    const call = seen.events[0]!;
    expect(call.url).toBe(WORKOUT_URL);
    expect(call.redirect).toBe('manual');
    const event = JSON.parse(call.body);
    expect(Object.keys(event).sort()).toEqual(['cursor', 'data', 'eventId', 'name', 'timestamp']);
    expect(event.name).toBe('workout.finished');
    expect(event.cursor).toBeNull();
    const iso = new Date(Math.floor(receivedAt / 1000) * 1000).toISOString().replace('.000Z', 'Z');
    expect(event.timestamp).toBe(iso);
    expect(event.data).toEqual({
      date: '2026-11-23',
      idempotency_key: 'pc-workout-666ff6ccaa5b',
      workout: workoutEnvelope().workout,
      workout_text: 'SYNTHETIC-WORKOUT-CANARY Outdoor Run 5.01 km',
      received_at: iso,
    });
    expect(event.eventId).toMatch(/^evt_[0-9a-f]{32}$/);
    expect(call.headers['webhook-id']).toBe(event.eventId);
    expect(call.headers['x-mcp-subscription-id']).toBe(result.id);
    expect(call.headers['content-type']).toBe('application/json');
    expect(verifies(SECRET_A, call)).toBe(true);
    expect(verifies(SECRET_B, call)).toBe(false);
    expect(verifies(SECRET_A, { ...call, body: call.body.replace('5.01', '9.99') })).toBe(false);

    const after = await stored();
    expect(after.pending_dates).toEqual([]);
    expect(after.meta.map((row: { key: string }) => row.key)).not.toContain('warm_at');
  });

  test('a duplicate key is ignored for 7 days', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams({ name: 'workout.finished', ttlMs: null }, { url: WORKOUT_URL }));
    await ingest(workoutEnvelope());
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    const repeat = await ingest(workoutEnvelope({ workout_text: 'changed text' }));
    expect(await repeat.json()).toEqual({ ok: true, duplicate: true });
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect((await stored()).deliveries).toHaveLength(1);

    harness.clock.now += 7 * DAY + 1000;
    expect(await (await ingest(workoutEnvelope())).json()).toEqual({ ok: true, duplicate: false });
    await fireAlarm();
    expect(seen.events).toHaveLength(2);
  });

  test('with no workout subscriber only the dedupe key is stored', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    const response = await ingest(workoutEnvelope());
    expect(await response.json()).toEqual({ ok: true, duplicate: false });
    const dump = await dumpState();
    const rows = JSON.parse(dump);
    expect(rows.ingest_keys).toHaveLength(1);
    expect(rows.deliveries).toEqual([]);
    expect(rows.pending_dates).toEqual([]);
    expect(dump).not.toContain('CANARY');
    expect(dump).not.toContain('outdoor_run');
    expect(dump).not.toContain('151.2');
    await fireAlarm();
    expect(seen.events).toHaveLength(0);
  });
});

describe('workout values are kept only while a delivery is pending', () => {
  async function setUp(status: number) {
    const seen = subscriber();
    seen.status = status;
    const token = await obtainToken();
    await subscribeWorkout(token);
    await ingest(workoutEnvelope());
    const pending = await dumpState();
    expect(pending).toContain('CANARY');
    expect(JSON.parse(pending).deliveries[0].body).toContain('outdoor_run');
    return { seen, token };
  }

  function clean(dump: string): void {
    expect(dump).not.toContain('CANARY');
    expect(dump).not.toContain('outdoor_run');
    expect(dump).not.toContain('151.2');
    expect(dump).not.toContain('Europe/Lisbon');
  }

  test('the body is removed after a 2xx, and the ledger keeps ids, status and times only', async () => {
    await setUp(204);
    await fireAlarm();
    const dump = await dumpState();
    clean(dump);
    const row = JSON.parse(dump).deliveries[0];
    expect(Object.keys(row).sort()).toEqual(['attempts', 'body', 'created_at', 'event_id', 'last_result', 'next_attempt_at', 'status', 'subscription_id', 'updated_at']);
    expect(row).toMatchObject({ body: '', status: 'delivered', attempts: 1, last_result: 'delivered', next_attempt_at: null });
  });

  test('the body stays during retries and is removed when the delivery fails for good', async () => {
    const { seen } = await setUp(500);
    await fireAlarm();
    for (const delay of [30_000, 120_000]) {
      expect(await dumpState()).toContain('CANARY');
      harness.clock.now += delay;
      await fireAlarm();
    }
    expect(await dumpState()).toContain('CANARY');
    harness.clock.now += 480_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(4);
    expect(new Set(seen.events.map((call) => call.headers['webhook-id'])).size).toBe(1);
    const dump = await dumpState();
    clean(dump);
    expect(JSON.parse(dump).deliveries[0]).toMatchObject({ body: '', status: 'failed', attempts: 4, last_result: 'http_500' });
  });

  test('the body is removed at once on 413 and on a redirect', async () => {
    for (const status of [413, 307]) {
      await setUp(status);
      await fireAlarm();
      const dump = await dumpState();
      clean(dump);
      expect(JSON.parse(dump).deliveries.at(-1)).toMatchObject({ body: '', status: 'failed' });
      harness.clock.now += 8 * DAY;
      await fireAlarm();
    }
  });

  test('a 410 removes the subscription and the body with it', async () => {
    await setUp(410);
    await fireAlarm();
    const dump = await dumpState();
    clean(dump);
    expect(JSON.parse(dump).deliveries).toEqual([]);
    expect(await state().listSubscriptions()).toEqual([]);
  });

  test('unsubscribing or expiry while a retry waits removes the body', async () => {
    const { token } = await setUp(500);
    await fireAlarm();
    expect(await dumpState()).toContain('CANARY');
    await rpc(token, 'events/unsubscribe', { name: 'workout.finished', arguments: {}, delivery: { mode: 'webhook', url: WORKOUT_URL } });
    clean(await dumpState());

    const seen = subscriber();
    seen.status = 500;
    await rpc(token, 'events/subscribe', subscribeParams({ name: 'workout.finished', ttlMs: 60 * 60 * 1000 }, { url: WORKOUT_URL }));
    await ingest(workoutEnvelope({ idempotency_key: 'pc-workout-0123456789ab' }));
    await fireAlarm();
    expect(await dumpState()).toContain('CANARY');
    harness.clock.now += 60 * 60 * 1000 + 1000;
    await fireAlarm();
    clean(await dumpState());
    expect((await stored()).deliveries).toEqual([]);
  });

  test('a day.exported body is removed after delivery too', async () => {
    subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    await ingest(dailyExport('2026-05-14'));
    harness.clock.now += 31_000;
    await fireAlarm();
    expect((await stored()).deliveries[0]).toMatchObject({ body: '', status: 'delivered' });
  });

  test('no workout value reaches the logs', async () => {
    await setUp(500);
    await fireAlarm();
    const all = harness.logs.join('\n');
    for (const secret of ['CANARY', 'outdoor_run', '151.2', 'pc-workout-666ff6ccaa5b', 'Europe/Lisbon']) expect(all).not.toContain(secret);
    expect(all).toMatch(/^event=delivery attempt=1 result=http_500$/m);
    expect(all).toMatch(/^route=\/ingest method=POST status=200 ms=\d+$/m);
  });
});

describe('day and workout subscriptions are independent', () => {
  test('each event goes only to its own subscribers', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const day = (await rpc(token, 'events/subscribe', subscribeParams())).body.result;
    const workout = (await subscribeWorkout(token, { secret: SECRET_B })).body.result;
    const sameUrl = (await rpc(token, 'events/subscribe', subscribeParams({ name: 'workout.finished' }))).body.result;
    expect(new Set([day.id, workout.id, sameUrl.id]).size).toBe(3);
    expect(seen.verifications).toHaveLength(2);

    await ingest(workoutEnvelope());
    await fireAlarm();
    expect(seen.events.map((call) => [call.url, JSON.parse(call.body).name]).sort()).toEqual([
      [CALLBACK, 'workout.finished'],
      [WORKOUT_URL, 'workout.finished'],
    ]);
    expect(seen.events.find((call) => call.url === CALLBACK)!.headers['x-mcp-subscription-id']).toBe(sameUrl.id);

    seen.events.length = 0;
    await ingest(dailyExport('2026-11-23'));
    expect(await alarmAt()).toBe(harness.clock.now + 30_000);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect(seen.events[0]!.url).toBe(CALLBACK);
    expect(seen.events[0]!.headers['x-mcp-subscription-id']).toBe(day.id);
    expect(JSON.parse(seen.events[0]!.body).data).toMatchObject({ dates: ['2026-11-23'], days: 1 });

    await rpc(token, 'events/unsubscribe', { name: 'workout.finished', arguments: {}, delivery: { mode: 'webhook', url: CALLBACK } });
    expect((await state().listSubscriptions()).map((row) => row.id).sort()).toEqual([day.id, workout.id].sort());
  });

  test('a workout between two day ingests does not move or flush the day window', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    await subscribeWorkout(token);
    await ingest(dailyExport('2026-11-22'));
    const dayAt = harness.clock.now;
    harness.clock.now += 10_000;
    await ingest(workoutEnvelope());
    await fireAlarm();
    expect(seen.events.map((call) => JSON.parse(call.body).name)).toEqual(['workout.finished']);
    expect(await alarmAt()).toBe(dayAt + 30_000);
    harness.clock.now = dayAt + 30_000;
    await fireAlarm();
    expect(seen.events.map((call) => JSON.parse(call.body).name)).toEqual(['workout.finished', 'day.exported']);
    expect(JSON.parse(seen.events[1]!.body).data.dates).toEqual(['2026-11-22']);
  });

  test('both events share the cap of 5 subscriptions per client', async () => {
    subscriber();
    const token = await obtainToken();
    for (let i = 0; i < 3; i++) await rpc(token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/d${i}` }));
    for (let i = 0; i < 2; i++) await subscribeWorkout(token, { url: `${CALLBACK}/w${i}` });
    const over = await subscribeWorkout(token, { url: `${CALLBACK}/w2` });
    expect(over.body.error.data).toEqual({ limit: 'subscriptions_per_client', max: 5 });
  });
});

describe('workout event limits', () => {
  const keyFor = (index: number) => `pc-workout-${index.toString(16).padStart(12, '0')}`;

  test('60 workout events per hour, then 429 that does not use up the key', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await subscribeWorkout(token);
    for (let i = 0; i < 60; i++) {
      expect((await ingest(workoutEnvelope({ idempotency_key: keyFor(i) }))).status).toBe(200);
      if (i % 20 === 19) await fireAlarm();
    }
    expect(seen.events).toHaveLength(60);
    expect((await ingest(workoutEnvelope({ idempotency_key: keyFor(3) }))).status).toBe(200);
    const blocked = await ingest(workoutEnvelope({ idempotency_key: keyFor(60) }));
    expect(blocked.status).toBe(429);
    expect(Number(blocked.headers.get('Retry-After'))).toBeGreaterThan(0);
    expect((await stored()).ingest_keys).toHaveLength(60);
    await fireAlarm();
    expect(seen.events).toHaveLength(60);
    expect((await ingest(dailyExport('2026-11-23'))).status).toBe(200);

    harness.clock.now += 60 * 60 * 1000 + 1000;
    expect(await (await ingest(workoutEnvelope({ idempotency_key: keyFor(60) }))).json()).toEqual({ ok: true, duplicate: false });
  });

  async function fiveClients(): Promise<void> {
    for (let c = 0; c < 5; c++) {
      const { token } = await obtainTokenFor(`Client ${c}`);
      for (let i = 0; i < 5; i++) await subscribeWorkout(token, { url: `${CALLBACK}/w/${c}/${i}` });
    }
    expect(await state().listSubscriptions()).toHaveLength(25);
  }

  test('at most 200 pending deliveries; beyond that 429 until the queue drains', async () => {
    const seen = subscriber();
    seen.status = 500;
    await fiveClients();
    for (let i = 0; i < 8; i++) expect((await ingest(workoutEnvelope({ idempotency_key: keyFor(i) }))).status).toBe(200);
    expect((await stored()).deliveries).toHaveLength(200);
    const blocked = await ingest(workoutEnvelope({ idempotency_key: keyFor(8) }));
    expect(blocked.status).toBe(429);
    expect(blocked.headers.get('Retry-After')).toBe('60');
    expect((await stored()).ingest_keys).toHaveLength(8);
    expect((await stored()).deliveries).toHaveLength(200);
  });

  test('at most 16 MiB of pending bodies', async () => {
    const seen = subscriber();
    seen.status = 500;
    await fiveClients();
    const text = 't'.repeat(200 * 1024);
    for (let i = 0; i < 3; i++) expect((await ingest(workoutEnvelope({ idempotency_key: keyFor(i), workout_text: text }))).status).toBe(200);
    expect((await ingest(workoutEnvelope({ idempotency_key: keyFor(3), workout_text: text }))).status).toBe(429);
    expect((await ingest(workoutEnvelope({ idempotency_key: keyFor(4) }))).status).toBe(200);
  });

  test('more than 40 due deliveries drain in batches of 40, each alarm re-armed at once', async () => {
    const seen = subscriber();
    await fiveClients();
    for (let i = 0; i < 4; i++) await ingest(workoutEnvelope({ idempotency_key: keyFor(i) }));
    const perAlarm: number[] = [];
    for (let round = 0; round < 6 && seen.events.length < 100; round++) {
      expect(await alarmAt()).toBe(harness.clock.now);
      const before = seen.events.length;
      await fireAlarm();
      perAlarm.push(seen.events.length - before);
    }
    expect(perAlarm).toEqual([40, 40, 20]);
    expect(new Set(seen.events.map((call) => call.headers['webhook-id'])).size).toBe(100);
    expect((await stored()).deliveries.every((row: { status: string; body: string }) => row.status === 'delivered' && row.body === '')).toBe(true);
  });
});

describe('a pending body has a maximum age', () => {
  test('after 15 minutes a pending delivery is failed and blanked, even if no alarm ran', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await subscribeWorkout(token);
    await ingest(workoutEnvelope());
    expect(await dumpState()).toContain('CANARY');
    harness.clock.now += 14 * 60 * 1000;
    await ingest(dailyExport('2026-11-23'));
    expect(await dumpState()).toContain('CANARY');

    harness.clock.now += 60 * 1000 + 1000;
    await ingest(workoutEnvelope({ idempotency_key: 'pc-workout-0000000000dd', workout_text: 'second' }));
    const rows = (await stored()).deliveries as { status: string; body: string; last_result: string | null }[];
    expect(rows).toHaveLength(2);
    expect(rows.find((row) => row.last_result === 'expired')).toMatchObject({ status: 'failed', body: '' });
    expect(await dumpState()).not.toContain('CANARY');
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect(JSON.parse(seen.events[0]!.body).data.workout_text).toBe('second');
  });

  test('the alarm is set for that age when nothing else is due sooner', async () => {
    const seen = subscriber();
    seen.status = 500;
    const token = await obtainToken();
    await subscribeWorkout(token);
    const createdAt = harness.clock.now;
    await ingest(workoutEnvelope());
    await fireAlarm();
    harness.clock.now += 30_000;
    await fireAlarm();
    harness.clock.now += 120_000;
    await fireAlarm();
    expect(await alarmAt()).toBe(harness.clock.now + 480_000);
    expect(harness.clock.now + 480_000).toBeLessThan(createdAt + 15 * 60 * 1000);
  });
});

describe('a workout that arrives while a cache fill step runs', () => {
  test('is accepted at once and delivered on the next alarm', async () => {
    const token = await obtainToken();
    const events: Recorded[] = [];
    let fillDone = false;
    harness.respond = (request) => {
      if (request.url.startsWith('https://api.github.com/')) {
        return new Promise<Response>((resolve) =>
          setTimeout(() => {
            fillDone = true;
            resolve(Response.json({ message: 'Not Found' }, { status: 404 }));
          }, 400),
        );
      }
      const body = JSON.parse(request.body) as { type?: string; challenge?: string };
      if (body.type === 'verification') return Response.json({ challenge: body.challenge });
      events.push(request);
      return new Response(null, { status: 204 });
    };
    await subscribeWorkout(token);
    await state().requestWarm({ repo: 'octo/health', token: 'github_pat_SYNTHETIC', ref: 'main', budget: 40 });
    const running = fireAlarm();
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(harness.calls.filter((call) => call.url.includes('api.github.com'))).toHaveLength(1);

    const response = await ingest(workoutEnvelope());
    expect(response.status).toBe(200);
    expect(events).toHaveLength(0);
    expect(fillDone).toBe(false);
    await running;
    expect(fillDone).toBe(true);
    expect(await alarmAt()).toBe(harness.clock.now);
    await fireAlarm();
    expect(events).toHaveLength(1);
    expect(JSON.parse(events[0]!.body).name).toBe('workout.finished');
  });
});
