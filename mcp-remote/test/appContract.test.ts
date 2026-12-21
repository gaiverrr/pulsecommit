import { describe, expect, test } from 'vitest';
import fixtureJson from './fixtures/app-workout-event.json';
import { fireAlarm, harness, ingest, installHarness, obtainToken, rpc, subscribeParams, subscriber } from './helpers';

installHarness();

const fixture = fixtureJson as Record<string, any>;

describe('app workout event contract', () => {
  test('the fixture produced by the app encoder is accepted and delivered as workout.finished', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const subscribed = await rpc(token, 'events/subscribe', subscribeParams({ name: 'workout.finished' }, { url: 'https://receiver.example.com/mcp-events/callback_1/workouts' }));
    expect(subscribed.status).toBe(200);

    const first = await ingest(fixture);
    expect(first.status).toBe(200);
    expect(await first.json()).toEqual({ ok: true, duplicate: false });
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    const { name, data } = JSON.parse(seen.events[0]!.body);
    expect(name).toBe('workout.finished');
    expect(data.workout).toEqual(fixture.workout);
    expect(data.workout_text).toBe(fixture.workout_text);
    expect(data.date).toBe(fixture.date);
    expect(data.idempotency_key).toBe(fixture.idempotency_key);

    const second = await ingest(fixture);
    expect(second.status).toBe(200);
    expect(await second.json()).toEqual({ ok: true, duplicate: true });
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect(harness.calls.filter((call) => !call.body.includes('verification'))).toHaveLength(1);
  });
});
