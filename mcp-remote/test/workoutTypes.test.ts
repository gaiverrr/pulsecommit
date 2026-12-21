import { describe, expect, test } from 'vitest';
import { WORKOUT_FINISHED_EVENT } from '../src/events/catalog';
import { WORKOUT_TYPES } from '../../mcp/src/schema/catalog';
import { CALLBACK, dumpState, fireAlarm, harness, ingest, installHarness, obtainToken, rpc, subscribeParams, subscriber } from './helpers';

installHarness();

const URL_A = `${CALLBACK}/a`;
const URL_B = `${CALLBACK}/b`;

function workoutBody(type: string, key: string): Record<string, unknown> {
  return {
    schema_version: '1.0',
    event_type: 'workout',
    date: '2026-11-23',
    idempotency_key: key,
    workout: { type, start_date: '2026-11-23T17:30:00Z', end_date: '2026-11-23T18:05:00Z' },
    workout_text: 'SYNTHETIC-WORKOUT-CANARY',
  };
}

function params(args: unknown, url = URL_A, name = 'workout.finished') {
  return subscribeParams({ name, arguments: args }, { url });
}

async function stored(): Promise<any> {
  return JSON.parse(await dumpState());
}

describe('workout.finished workout_types filter', () => {
  test('the input schema has one optional workout_types array property', () => {
    const schema = WORKOUT_FINISHED_EVENT.inputSchema;
    expect(schema.type).toBe('object');
    expect(schema.additionalProperties).toBe(false);
    expect(Object.keys(schema.properties)).toEqual(['workout_types']);
    expect('required' in schema).toBe(false);
    expect(schema.properties.workout_types.type).toBe('array');
    expect(schema.properties.workout_types.items.type).toBe('string');
    expect(schema.properties.workout_types.items.enum).toEqual([...WORKOUT_TYPES]);
    expect(schema.properties.workout_types.description.length).toBeGreaterThan(0);
  });

  test.each([
    ['an unknown type', { workout_types: ['outdoor_run', 'quidditch'] }, ['quidditch']],
    ['a non-array', { workout_types: 'outdoor_run' }, ['outdoor_run']],
    ['a non-string item', { workout_types: ['outdoor_run', 7] }, ['number']],
    ['an object item', { workout_types: [{}] }, ['object']],
    ['an unknown argument next to a valid one', { workout_types: ['outdoor_run'], type: 'x' }, ['type']],
    ['only an unknown argument', { type: 'outdoor_run' }, ['type']],
  ])('%s is -32602 and subscribes nothing', async (_label, args, offending) => {
    subscriber();
    const token = await obtainToken();
    const response = await rpc(token, 'events/subscribe', params(args));
    expect(response.body.error.code).toBe(-32602);
    const data = response.body.error.data;
    expect([...(data.invalid ?? []), ...(data.unknown ?? [])]).toEqual(offending);
    expect((await stored()).subscriptions).toEqual([]);
    expect(harness.calls).toEqual([]);
  });

  test('offending values are truncated and capped', async () => {
    subscriber();
    const token = await obtainToken();
    const many = Array.from({ length: 30 }, (_, index) => `${'x'.repeat(200)}${index}`);
    const response = await rpc(token, 'events/subscribe', params({ workout_types: many }));
    expect(response.body.error.code).toBe(-32602);
    expect(response.body.error.data.invalid).toHaveLength(10);
    expect(response.body.error.data.invalid.every((value: string) => value.length === 64)).toBe(true);
  });

  test('unknown event names are still refused', async () => {
    subscriber();
    const token = await obtainToken();
    expect((await rpc(token, 'events/subscribe', params({}, URL_A, 'workout.started'))).body.error.code).toBe(-32602);
    expect(harness.calls).toEqual([]);
  });

  test('day.exported still rejects any argument', async () => {
    subscriber();
    const token = await obtainToken();
    for (const args of [{ workout_types: ['outdoor_run'] }, { workout_types: [] }, { anything: 1 }]) {
      const response = await rpc(token, 'events/subscribe', params(args, URL_A, 'day.exported'));
      expect(response.body.error.code).toBe(-32602);
    }
    expect((await rpc(token, 'events/subscribe', params({}, URL_A, 'day.exported'))).body.error).toBeUndefined();
  });

  test('a run subscription receives a run and not a swim, while absent and empty receive both', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    for (const [url, args] of [
      [`${CALLBACK}/run`, { workout_types: ['outdoor_run'] }],
      [`${CALLBACK}/all`, {}],
      [`${CALLBACK}/empty`, { workout_types: [] }],
    ] as const) {
      expect((await rpc(token, 'events/subscribe', params(args, url))).body.error).toBeUndefined();
    }
    seen.events.length = 0;
    expect((await ingest(workoutBody('outdoor_run', 'pc-workout-000000000001'))).status).toBe(200);
    expect((await ingest(workoutBody('swimming', 'pc-workout-000000000002'))).status).toBe(200);
    for (let index = 0; index < 4; index++) await fireAlarm();
    const received = seen.events.map((call) => `${call.url.split('/').pop()}:${JSON.parse(call.body).data.workout.type}`).sort();
    expect(received).toEqual(['all:outdoor_run', 'all:swimming', 'empty:outdoor_run', 'empty:swimming', 'run:outdoor_run']);
  });

  test('reordered, duplicated and differently keyed arguments give one id and one stored subscription', async () => {
    subscriber();
    const token = await obtainToken();
    const ids = new Set<string>();
    for (const args of [
      { workout_types: ['swimming', 'outdoor_run'] },
      { workout_types: ['outdoor_run', 'swimming', 'outdoor_run'] },
      { workout_types: ['outdoor_run', 'swimming'] },
    ]) {
      const response = await rpc(token, 'events/subscribe', params(args));
      ids.add(response.body.result.id);
    }
    expect(ids.size).toBe(1);
    const rows = (await stored()).subscriptions;
    expect(rows).toHaveLength(1);
    expect(rows[0].arguments).toBe('{"workout_types":["outdoor_run","swimming"]}');
    expect(rows[0].id).toBe([...ids][0]);
  });

  test('an empty array is the same subscription as absent arguments', async () => {
    subscriber();
    const token = await obtainToken();
    const empty = await rpc(token, 'events/subscribe', params({ workout_types: [] }));
    const absent = await rpc(token, 'events/subscribe', subscribeParams({ name: 'workout.finished' }, { url: URL_A }));
    expect(empty.body.result.id).toBe(absent.body.result.id);
    const rows = (await stored()).subscriptions;
    expect(rows).toHaveLength(1);
    expect(rows[0].arguments).toBe('{}');
  });

  test('unsubscribe with a reordered list removes the subscription', async () => {
    subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', params({ workout_types: ['swimming', 'outdoor_run'] }));
    expect((await stored()).subscriptions).toHaveLength(1);
    const response = await rpc(token, 'events/unsubscribe', {
      name: 'workout.finished',
      arguments: { workout_types: ['outdoor_run', 'swimming', 'swimming'] },
      delivery: { url: URL_A },
    });
    expect(response.body.error).toBeUndefined();
    expect((await stored()).subscriptions).toEqual([]);
  });

  test('a workout whose subscribers are all filtered out behaves like having no subscriber', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const baseline = await ingest(workoutBody('swimming', 'pc-workout-0000000000aa'));
    const baselineBody = await baseline.json();
    const baselineState = await stored();
    await rpc(token, 'events/subscribe', params({ workout_types: ['outdoor_run'] }, URL_A));
    await rpc(token, 'events/subscribe', params({ workout_types: ['yoga', 'walking'] }, URL_B));
    seen.events.length = 0;
    const filtered = await ingest(workoutBody('swimming', 'pc-workout-0000000000bb'));
    expect(filtered.status).toBe(baseline.status);
    expect(await filtered.json()).toEqual(baselineBody);
    const after = await stored();
    expect(after.deliveries).toEqual(baselineState.deliveries);
    expect(after.deliveries).toEqual([]);
    expect(after.ingest_keys.map((row: { key: string }) => row.key).sort()).toEqual(['workout:pc-workout-0000000000aa', 'workout:pc-workout-0000000000bb']);
    expect(await ingest(workoutBody('swimming', 'pc-workout-0000000000bb')).then((response) => response.json())).toEqual({ ok: true, duplicate: true });
    await fireAlarm();
    expect(seen.events).toEqual([]);
  });
});
