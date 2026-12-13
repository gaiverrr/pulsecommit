import { describe, expect, test } from 'vitest';
import { app, dailyExport, dumpState, fireAlarm, harness, ingest, INGEST_TOKEN, installHarness, obtainToken, ORIGIN, rpc, state, subscribeParams, subscriber } from './helpers';

installHarness();

describe('POST /ingest', () => {
  test('rejects a missing, wrong or malformed token', async () => {
    for (const token of [null, 'wrong-token', `${INGEST_TOKEN}x`, '']) {
      const response = await ingest(dailyExport('2026-05-14'), { token });
      expect(response.status).toBe(401);
    }
    expect(JSON.parse(await dumpState()).ingest_keys).toEqual([]);
  });

  test('rejects everything when INGEST_TOKEN is unset', async () => {
    for (const configured of [undefined, '', '   ']) {
      for (const presented of [INGEST_TOKEN, 'undefined', '']) {
        const response = await app(
          new Request(`${ORIGIN}/ingest`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${presented}` },
            body: JSON.stringify(dailyExport('2026-05-14')),
          }),
          { INGEST_TOKEN: configured },
        );
        expect(response.status).toBe(401);
      }
    }
  });

  test('accepts a valid envelope and stores only the key, date and receive time', async () => {
    const response = await ingest(dailyExport('2026-05-14'));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, duplicate: false });
    const dump = await dumpState();
    const stored = JSON.parse(dump);
    expect(stored.ingest_keys).toEqual([{ key: 'pc-2026-05-14-0123456789ab', date: '2026-05-14', received_at: harness.clock.now }]);
    expect(stored.pending_dates).toEqual([{ date: '2026-05-14' }]);
    expect(dump).not.toContain('CANARY');
    expect(dump).not.toContain('424242');
    expect(dump).not.toContain('samples/steps.json');
  });

  test('a test event returns 200 and triggers nothing', async () => {
    subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    harness.calls = [];
    const response = await ingest({ schema_version: '1.0', event_type: 'test', sent_at: '2026-05-14T21:00:00Z', app_version: '1.1.0', message: 'Test request' });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, test: true });
    expect(await fireAlarm()).toBe(false);
    const stored = JSON.parse(await dumpState());
    expect(stored.ingest_keys).toEqual([]);
    expect(stored.pending_dates).toEqual([]);
    expect(harness.calls).toEqual([]);
  });

  test('a duplicate idempotency key is ignored', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    await ingest(dailyExport('2026-05-14'));
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);

    const repeat = await ingest(dailyExport('2026-05-14'));
    expect(repeat.status).toBe(200);
    expect(await repeat.json()).toEqual({ ok: true, duplicate: true });
    harness.clock.now += 31_000;
    expect(await fireAlarm()).toBe(false);
    expect(seen.events).toHaveLength(1);
  });

  test('an idempotency key is forgotten after 7 days', async () => {
    await ingest(dailyExport('2026-05-14'));
    harness.clock.now += 7 * 24 * 3600 * 1000 + 1000;
    const later = await ingest(dailyExport('2026-05-14'));
    expect(await later.json()).toEqual({ ok: true, duplicate: false });
  });

  test.each([
    ['not json', '{', 'invalid_json'],
    ['an array', '[]', 'invalid_envelope'],
    ['no schema_version', JSON.stringify({ ...dailyExport('2026-05-14'), schema_version: undefined }), 'unsupported_schema_version'],
    ['schema major 2', JSON.stringify({ ...dailyExport('2026-05-14'), schema_version: '2.0' }), 'unsupported_schema_version'],
    ['unknown event_type', JSON.stringify({ ...dailyExport('2026-05-14'), event_type: 'weekly' }), 'unsupported_event_type'],
    ['date with time', JSON.stringify({ ...dailyExport('2026-05-14'), date: '2026-05-14T00:00:00Z' }), 'invalid_date'],
    ['impossible date', JSON.stringify({ ...dailyExport('2026-05-14'), date: '2026-02-30' }), 'invalid_date'],
    ['missing key', JSON.stringify({ ...dailyExport('2026-05-14'), idempotency_key: undefined }), 'invalid_idempotency_key'],
    ['key with spaces', JSON.stringify({ ...dailyExport('2026-05-14'), idempotency_key: 'a b' }), 'invalid_idempotency_key'],
  ])('rejects %s with 400', async (_label, raw, error) => {
    const response = await ingest(undefined, { raw });
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error });
    expect(JSON.parse(await dumpState()).ingest_keys).toEqual([]);
  });

  test('rejects a body over 1 MiB with 413', async () => {
    const big = { ...dailyExport('2026-05-14'), summary_markdown: 'x'.repeat(1024 * 1024) };
    const response = await ingest(big);
    expect(response.status).toBe(413);
    expect(JSON.parse(await dumpState()).ingest_keys).toEqual([]);
  });

  test('accepts schema 1.1 and only POST', async () => {
    expect((await ingest({ ...dailyExport('2026-05-14'), schema_version: '1.1' })).status).toBe(200);
    const response = await app(new Request(`${ORIGIN}/ingest`, { headers: { Authorization: `Bearer ${INGEST_TOKEN}` } }));
    expect(response.status).toBe(405);
  });

  test('a flush with no subscriptions clears the window', async () => {
    await ingest(dailyExport('2026-05-14'));
    harness.clock.now += 31_000;
    expect(await fireAlarm()).toBe(true);
    const stored = JSON.parse(await dumpState());
    expect(stored.pending_dates).toEqual([]);
    expect(stored.deliveries).toEqual([]);
    expect(await state().listSubscriptions()).toEqual([]);
  });
});
