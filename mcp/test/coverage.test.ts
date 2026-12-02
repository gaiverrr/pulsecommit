import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { MAX_COVERAGE_RANGES, RANGES_TRUNCATED_NOTE } from '../src/output.js';
import { addDays } from '../src/time.js';
import { connect, EXPORT_V1, tempDir } from './helpers.js';

const FIRST = '2016-01-01';
const DAYS = 3660;
const LAST = addDays(FIRST, DAYS - 1);

let root: string;

beforeAll(async () => {
  root = await tempDir('pulsecommit-mcp-alternate-');
  const template = JSON.parse(await fs.readFile(path.join(EXPORT_V1, '2026-05-09', 'summary.json'), 'utf8'));
  for (let i = 0; i < DAYS; i += 2) {
    const date = addDays(FIRST, i);
    const dir = path.join(root, date);
    await fs.mkdir(dir);
    const partial = (i / 2) % 2 === 0;
    const summary = { ...template, date, generated_at: partial ? `${date}T12:00:00Z` : `${addDays(date, 1)}T05:30:00Z` };
    await fs.writeFile(path.join(dir, 'summary.json'), JSON.stringify(summary));
  }
}, 60_000);

afterAll(async () => {
  await fs.rm(root, { recursive: true, force: true });
});

describe('coverage ranges on a long alternate-day export', () => {
  test('days: 3660 by month fits the budget, keeps exact counts and caps every range list', async () => {
    const h = await connect(root);
    const r = await h.call('get_daily_metrics', { metrics: ['active_energy.total', 'vo2_max.value'], end_date: LAST, days: DAYS, granularity: 'month' });
    expect(r.isError).toBe(false);
    expect(r.text.length).toBeLessThanOrEqual(40_000);
    const coverage = (r.json as any).coverage;
    expect(coverage).toMatchObject({ days_expected: DAYS, days_exported: DAYS / 2, days_missing: DAYS / 2, days_partial: DAYS / 4, ranges_truncated: true });
    expect(coverage.missing_days).toHaveLength(MAX_COVERAGE_RANGES);
    expect(coverage.missing_days.at(-1)).toEqual([LAST, LAST]);
    expect(coverage.partial_days).toHaveLength(MAX_COVERAGE_RANGES);
    expect((r.json as any).notes).toContain(RANGES_TRUNCATED_NOTE);
    await h.close();
  }, 30_000);

  test('a category unavailable on every exported day is listed as capped ranges', async () => {
    const h = await connect(root);
    const r = await h.call('get_daily_metrics', { metrics: ['vo2_max.value'], end_date: LAST, days: DAYS, granularity: 'month' });
    expect(r.isError).toBe(false);
    expect(r.text.length).toBeLessThanOrEqual(40_000);
    const unavailable = (r.json as any).coverage.unavailable;
    expect(Object.keys(unavailable).sort()).toEqual(['vo2_max']);
    expect(unavailable.vo2_max).toHaveLength(MAX_COVERAGE_RANGES);
    expect(unavailable.vo2_max.at(-1)).toEqual([addDays(LAST, -1), addDays(LAST, -1)]);
    await h.close();
  }, 30_000);

  test('list_workouts caps partial_days and keeps the exact count', async () => {
    const h = await connect(root);
    const r = await h.call('list_workouts', { end_date: LAST, days: DAYS });
    expect(r.isError).toBe(false);
    const coverage = (r.json as any).coverage;
    expect(coverage).toMatchObject({ days_partial: DAYS / 4, ranges_truncated: true });
    expect(coverage.partial_days).toHaveLength(MAX_COVERAGE_RANGES);
    await h.close();
  }, 30_000);

  test('short ranges have no ranges_truncated key', async () => {
    const h = await connect(EXPORT_V1);
    const r = await h.call('get_daily_metrics', { metrics: ['steps.total'], days: 30 });
    expect((r.json as any).coverage).not.toHaveProperty('ranges_truncated');
    expect((r.json as any).notes).not.toContain(RANGES_TRUNCATED_NOTE);
    await h.close();
  });
});
