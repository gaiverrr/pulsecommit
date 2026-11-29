import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { addDays } from '../src/time.js';
import { connect, errorCode, EXPORT_V1, tempDir } from './helpers.js';

const FIRST = '2025-01-01';
const DAYS = 365;
const LAST = addDays(FIRST, DAYS - 1);
const EIGHT = [
  'steps.total',
  'active_energy.total',
  'distance_walking_running.total',
  'heart_rate.avg',
  'resting_heart_rate.value',
  'hrv_sdnn.avg',
  'sleep.duration_minutes',
  'body_mass.value',
];

let root: string;

beforeAll(async () => {
  root = await tempDir('pulsecommit-mcp-365-');
  const sources = (await fs.readdir(EXPORT_V1)).filter((d) => /^\d{4}-\d{2}-\d{2}$/.test(d)).sort();
  for (let i = 0; i < DAYS; i++) {
    const date = addDays(FIRST, i);
    const from = path.join(EXPORT_V1, sources[i % sources.length] as string);
    const to = path.join(root, date);
    await fs.cp(from, to, { recursive: true });
    const file = path.join(to, 'summary.json');
    const summary = JSON.parse(await fs.readFile(file, 'utf8'));
    summary.date = date;
    summary.generated_at = `${addDays(date, 1)}T05:30:00Z`;
    await fs.writeFile(file, JSON.stringify(summary, null, 2));
  }
});

afterAll(async () => {
  await fs.rm(root, { recursive: true, force: true });
});

describe('365-day export', () => {
  test('cold get_daily_metrics under 1 s, warm under 100 ms', async () => {
    const h = await connect(root);
    const args = { metrics: EIGHT, start_date: FIRST, end_date: LAST };
    const coldStart = performance.now();
    const cold = await h.call('get_daily_metrics', args);
    const coldMs = performance.now() - coldStart;
    const warmStart = performance.now();
    const warm = await h.call('get_daily_metrics', args);
    const warmMs = performance.now() - warmStart;
    console.error(`365-day get_daily_metrics, 8 metrics: cold ${coldMs.toFixed(1)} ms, warm ${warmMs.toFixed(1)} ms, ${cold.text.length} chars`);
    expect(cold.isError).toBe(false);
    expect((cold.json.rows as unknown[]).length).toBe(DAYS);
    expect(cold.text.length).toBeLessThanOrEqual(40_000);
    expect(warm.text).toBe(cold.text);
    expect(coldMs).toBeLessThan(1000);
    expect(warmMs).toBeLessThan(100);
    await h.close();
  });

  test('overview stays within the budget', async () => {
    const h = await connect(root);
    const r = await h.call('get_overview');
    expect(r.isError).toBe(false);
    expect((r.json.days as { count: number }).count).toBe(DAYS);
    expect(r.text.length).toBeLessThanOrEqual(40_000);
    await h.close();
  });

  test('366 day rows pass, 367 return range_too_large, week granularity covers the rest', async () => {
    const h = await connect(root);
    const ok = await h.call('get_daily_metrics', { metrics: ['steps.total'], end_date: LAST, days: 366 });
    expect(ok.isError).toBe(false);
    expect((ok.json.rows as unknown[]).length).toBe(366);
    expect(errorCode(await h.call('get_daily_metrics', { metrics: ['steps.total'], end_date: LAST, days: 367 }))).toBe('range_too_large');
    const weeks = await h.call('get_daily_metrics', { metrics: EIGHT, end_date: LAST, days: 365, granularity: 'week' });
    expect(weeks.isError).toBe(false);
    expect((weeks.json.rows as unknown[]).length).toBe(53);
    await h.close();
  });

  test('an oversized answer is result_too_large at the default budget', async () => {
    const h = await connect(root);
    const r = await h.call('get_daily_metrics', { metrics: EIGHT, end_date: LAST, days: 3660, granularity: 'week' });
    expect(errorCode(r)).toBe('result_too_large');
    expect((r.json.error as { hint: string }).hint).toMatch(/fewer metrics|month|shorter/);
    expect(r.text.length).toBeLessThan(1000);
    await h.close();
  });
});
