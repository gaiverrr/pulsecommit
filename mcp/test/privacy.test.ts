import net from 'node:net';
import { afterEach, beforeEach, describe, expect, test } from 'vitest';
import { connect, EXPORT_V1 } from './helpers.js';

const originalFetch = globalThis.fetch;
const originalConnect = net.Socket.prototype.connect;
let attempts: string[] = [];

beforeEach(() => {
  attempts = [];
  globalThis.fetch = ((input: unknown) => {
    attempts.push(`fetch ${String(input)}`);
    throw new Error('network access is not allowed');
  }) as typeof fetch;
  net.Socket.prototype.connect = function blocked(...args: unknown[]) {
    attempts.push(`socket ${JSON.stringify(args[0])}`);
    throw new Error('network access is not allowed');
  } as typeof net.Socket.prototype.connect;
});

afterEach(() => {
  globalThis.fetch = originalFetch;
  net.Socket.prototype.connect = originalConnect;
});

describe('local source makes no network requests', () => {
  test('every tool and the resource work with network access replaced by a throwing stub', async () => {
    const h = await connect(EXPORT_V1);
    const calls: [string, Record<string, unknown>][] = [
      ['get_overview', {}],
      ['get_day', {}],
      ['get_day', { date: '2026-05-03' }],
      ['get_day', { date: '2026-05-06', format: 'markdown' }],
      ['get_day', { date: '2026-05-08' }],
      ['get_daily_metrics', { metrics: ['steps.total', 'sleep.sleep_start'] }],
      ['get_daily_metrics', { metrics: ['heart_rate.avg'], granularity: 'month', days: 400 }],
      ['list_workouts', { days: 3660 }],
      ['get_workout', { id: '00000000-0000-4000-8000-0000000000B2' }],
      ['get_workout', { id: '00000000' }],
      ['get_samples', { category: 'sleep', date: '2026-05-11', end_date: '2026-05-12' }],
      ['get_samples', { category: 'steps', date: 'latest', bucket: 'hour' }],
      ['get_samples', { category: 'workouts', date: '2026-05-03' }],
    ];
    for (const [name, args] of calls) {
      const r = await h.call(name, args);
      expect(r.text.length).toBeGreaterThan(0);
    }
    const resource = await h.client.readResource({ uri: 'pulsecommit://schema' });
    expect(resource.contents).toHaveLength(1);
    expect(attempts).toEqual([]);
    await h.close();
  });

  test('log lines carry tool names, durations and codes only', async () => {
    const h = await connect(EXPORT_V1);
    await h.call('get_day', { date: '2026-05-03' });
    await h.call('get_day', { date: '2026-05-08' });
    await h.call('get_daily_metrics', { metrics: ['steps.total'] });
    expect(h.logs).toHaveLength(3);
    for (const line of h.logs) expect(line).toMatch(/^tool=[a-z_]+ ms=\d+ result=[a-z_]+$/);
    expect(h.logs[1]).toContain('result=day_not_found');
    await h.close();
  });
});
