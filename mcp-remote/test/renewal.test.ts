import { describe, expect, test } from 'vitest';
import { dailyExport, fireAlarm, harness, ingest, installHarness, obtainToken, rpc, state, subscribeParams, subscriber } from './helpers';

installHarness();

const HOUR = 3600 * 1000;
const DAY = 24 * HOUR;

async function deliver(date: string): Promise<void> {
  await ingest(dailyExport(date));
  harness.clock.now += 31_000;
  await fireAlarm();
}

async function expiresAt(): Promise<number | undefined> {
  return (await state().listSubscriptions())[0]?.expiresAt;
}

describe('subscription renewal', () => {
  test('accepted deliveries keep a subscription alive past 30 days', async () => {
    const seen = subscriber();
    await rpc(await obtainToken(), 'events/subscribe', subscribeParams());
    for (let i = 0; i < 4; i++) {
      await deliver(`2026-05-0${i + 1}`);
      expect(await expiresAt()).toBe(harness.clock.now + 30 * DAY);
      harness.clock.now += 20 * DAY;
    }
    expect(seen.events).toHaveLength(4);
  });

  test('an accepted delivery extends a short ttlMs', async () => {
    subscriber();
    await rpc(await obtainToken(), 'events/subscribe', subscribeParams({ ttlMs: HOUR }));
    await deliver('2026-05-01');
    expect(await expiresAt()).toBe(harness.clock.now + 30 * DAY);
  });

  test('a failed delivery does not extend, and the subscription ends', async () => {
    const seen = subscriber();
    await rpc(await obtainToken(), 'events/subscribe', subscribeParams());
    const granted = await expiresAt();
    seen.status = 500;
    await deliver('2026-05-01');
    expect(seen.events).toHaveLength(1);
    expect(await expiresAt()).toBe(granted);
    harness.clock.now += 30 * DAY;
    await fireAlarm();
    expect(await state().listSubscriptions()).toEqual([]);
  });
});
