import { runInDurableObject } from 'cloudflare:test';
import { describe, expect, test } from 'vitest';
import { MAX_EVENT_BYTES } from '../src/events/catalog';
import { MAX_PENDING_SUMMARY_BYTES } from '../src/state';
import { dailyExport, dumpState, fireAlarm, harness, ingest, installHarness, obtainToken, rpc, state, subscribeParams, subscriber, type Subscriber } from './helpers';

installHarness();

async function setUp(): Promise<Subscriber> {
  const seen = subscriber();
  const { body } = await rpc(await obtainToken(), 'events/subscribe', subscribeParams());
  expect(body.error).toBeUndefined();
  return seen;
}

async function flush(): Promise<void> {
  harness.clock.now += 31_000;
  await fireAlarm();
}

function dataOf(seen: Subscriber, index = 0): any {
  return JSON.parse(seen.events[index]!.body).data;
}

async function held(): Promise<{ date: string }[]> {
  return JSON.parse(await dumpState()).pending_summaries;
}

describe('day.exported summaries', () => {
  test('nothing is held when nobody subscribes to day.exported', async () => {
    const seen = subscriber();
    await rpc(await obtainToken(), 'events/subscribe', subscribeParams({ name: 'workout.finished' }));
    await ingest(dailyExport('2026-05-14'));
    expect(await dumpState()).not.toContain('424242');
    await flush();
    expect(seen.events).toHaveLength(0);
  });

  test('a summary is held for the window only and erased after delivery', async () => {
    const seen = await setUp();
    await ingest(dailyExport('2026-05-14'));
    expect(await held()).toHaveLength(1);
    expect(await dumpState()).not.toContain('CANARY');
    await flush();
    expect(dataOf(seen).summaries).toEqual([{ date: '2026-05-14', summary: dailyExport('2026-05-14').summary }]);
    expect(await dumpState()).not.toContain('424242');
    expect(harness.logs.join('\n')).not.toContain('424242');
  });

  test('the later export of one day wins inside the window', async () => {
    const seen = await setUp();
    await ingest(dailyExport('2026-05-14', 'first'));
    await ingest({ ...dailyExport('2026-05-14', 'second'), summary: { steps: 7 } });
    await flush();
    expect(dataOf(seen).dates).toEqual(['2026-05-14']);
    expect(dataOf(seen).summaries).toEqual([{ date: '2026-05-14', summary: { steps: 7 } }]);
  });

  test.each([
    ['missing', undefined],
    ['null', null],
    ['an array', [1]],
    ['text', 'steps 1'],
    ['too deep', JSON.parse(`${'{"a":'.repeat(20)}1${'}'.repeat(20)}`)],
    ['too large', { text: 'x'.repeat(MAX_PENDING_SUMMARY_BYTES) }],
  ])('a summary that is %s still delivers the date', async (_label, summary) => {
    const seen = await setUp();
    expect((await ingest({ ...dailyExport('2026-05-14'), summary })).status).toBe(200);
    await flush();
    expect(dataOf(seen).dates).toEqual(['2026-05-14']);
    expect(dataOf(seen).summaries).toEqual([]);
  });

  test('a large backfill keeps every date, the newest summaries and the event limit', async () => {
    const seen = await setUp();
    const dates = ['2026-05-10', '2026-05-11', '2026-05-12', '2026-05-13'];
    for (const date of [...dates].reverse()) await ingest({ ...dailyExport(date), summary: { text: 'й'.repeat(45_000) } });
    await flush();
    expect(dataOf(seen).dates).toEqual(dates);
    expect(dataOf(seen).summaries.map((entry: { date: string }) => entry.date)).toEqual(['2026-05-12', '2026-05-13']);
    expect(new TextEncoder().encode(seen.events[0]!.body).byteLength).toBeLessThanOrEqual(MAX_EVENT_BYTES);
  });

  test('400 days filled to the summary limit still fit one event', async () => {
    const seen = await setUp();
    const size = Math.floor(MAX_PENDING_SUMMARY_BYTES / 400) - 40;
    const summary = JSON.stringify({ t: 'x'.repeat(size - 8) });
    for (let i = 0; i < 400; i++) await state().ingest(`key-${i}`, new Date(Date.UTC(2025, 0, 1 + i)).toISOString().slice(0, 10), undefined, summary);
    await flush();
    expect(dataOf(seen).summaries).toHaveLength(400);
    expect(new TextEncoder().encode(seen.events[0]!.body).byteLength).toBeLessThanOrEqual(MAX_EVENT_BYTES);
  });

  test('a full delivery queue sends dates without summaries', async () => {
    const seen = await setUp();
    await runInDurableObject(state(), (_instance, durable) => {
      const { id } = durable.storage.sql.exec<{ id: string }>('SELECT id FROM subscriptions').one();
      for (let i = 0; i < 16; i++) {
        durable.storage.sql.exec(
          "INSERT INTO deliveries (event_id, subscription_id, body, attempts, next_attempt_at, status, created_at, updated_at) VALUES (?, ?, ?, 0, ?, 'pending', ?, ?)",
          `evt_filler_${i}`, id, JSON.stringify({ filler: 'x'.repeat(1024 * 1024) }), harness.clock.now + 600_000, harness.clock.now, harness.clock.now,
        );
      }
    });
    await ingest(dailyExport('2026-05-14'));
    await flush();
    expect(dataOf(seen).dates).toEqual(['2026-05-14']);
    expect(dataOf(seen).summaries).toEqual([]);
  });

  test('a summary left behind is erased after 15 minutes', async () => {
    await setUp();
    await ingest(dailyExport('2026-05-14'));
    await runInDurableObject(state(), (_instance, durable) => {
      durable.storage.sql.exec("DELETE FROM meta WHERE key IN ('window_first', 'window_last')");
    });
    harness.clock.now += 15 * 60_000 + 1000;
    await fireAlarm();
    expect(await held()).toEqual([]);
  });
});
