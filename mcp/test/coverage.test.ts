import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { boundedWarnings, DAILY_RANGES_TRUNCATED_NOTE, MAX_COVERAGE_RANGES, MAX_WARNINGS, RANGES_TRUNCATED_NOTE, sharedRangeLists } from '../src/output.js';
import { addDays } from '../src/time.js';
import { connect, EXPORT_V1, tempDir } from './helpers.js';

const FIRST = '2016-01-01';
const DAYS = 3660;
const LAST = addDays(FIRST, DAYS - 1);

const EIGHT = [
  'steps.total',
  'active_energy.total',
  'distance_walking_running.total',
  'heart_rate.avg',
  'resting_heart_rate.value',
  'hrv_sdnn.avg',
  'sleep.duration_minutes',
  'respiratory_rate.sleep_avg',
];
const CATEGORIES = EIGHT.map((m) => m.split('.')[0] as string);

let root: string;
let worst: string;
const worstCounts = { exported: 0, unsupported: 0, partial: 0, unavailable: {} as Record<string, number> };
let lastUnsupported = '';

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

  worst = await tempDir('pulsecommit-mcp-worst-');
  for (let i = 0; i < DAYS; i += 2) {
    const k = i / 2;
    const date = addDays(FIRST, i);
    const dir = path.join(worst, date);
    await fs.mkdir(dir);
    worstCounts.exported += 1;
    const partial = k % 5 === 0;
    const summary: Record<string, unknown> = { ...template, date, generated_at: partial ? `${date}T12:00:00Z` : `${addDays(date, 1)}T05:30:00Z` };
    if (k % 3 === 0) {
      summary.schema_version = k % 6 === 0 ? '2.0' : '3.1';
      worstCounts.unsupported += 1;
      lastUnsupported = date;
    } else {
      if (partial) worstCounts.partial += 1;
      const unavailable = [CATEGORIES[k % 8], CATEGORIES[(k + 3) % 8], CATEGORIES[(k + 5) % 8]] as string[];
      summary.unavailable_categories = unavailable;
      for (const c of unavailable) worstCounts.unavailable[c] = (worstCounts.unavailable[c] ?? 0) + 1;
    }
    await fs.writeFile(path.join(dir, 'summary.json'), JSON.stringify(summary));
  }
}, 60_000);

afterAll(async () => {
  await fs.rm(root, { recursive: true, force: true });
  await fs.rm(worst, { recursive: true, force: true });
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
    expect((r.json as any).notes).toContain(DAILY_RANGES_TRUNCATED_NOTE);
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
    expect((r.json as any).notes).toContain(RANGES_TRUNCATED_NOTE);
    await h.close();
  }, 30_000);

  test('short ranges have no ranges_truncated key', async () => {
    const h = await connect(EXPORT_V1);
    const r = await h.call('get_daily_metrics', { metrics: ['steps.total'], days: 30 });
    expect((r.json as any).coverage).not.toHaveProperty('ranges_truncated');
    expect((r.json as any).notes).not.toContain(DAILY_RANGES_TRUNCATED_NOTE);
    await h.close();
  });
});

describe('worst-case coverage: unsupported days and several unavailable categories', () => {
  test('8 metrics over days: 3660 by month fits the budget with exact counts', async () => {
    const h = await connect(worst);
    const r = await h.call('get_daily_metrics', { metrics: EIGHT, end_date: LAST, days: DAYS, granularity: 'month' });
    console.error(`worst-case get_daily_metrics, 8 metrics by month over ${DAYS} days: ${r.text.length} chars`);
    expect(r.isError).toBe(false);
    expect(r.text.length).toBeLessThanOrEqual(40_000);
    const json = r.json as any;
    const coverage = json.coverage;
    expect(coverage).toMatchObject({
      days_expected: DAYS,
      days_exported: worstCounts.exported,
      days_missing: DAYS - worstCounts.exported,
      days_partial: worstCounts.partial,
      days_unsupported: worstCounts.unsupported,
      days_unavailable: worstCounts.unavailable,
      ranges_truncated: true,
    });
    expect(coverage.unsupported_schema).toHaveLength(MAX_COVERAGE_RANGES);
    expect(coverage.unsupported_schema.at(-1)).toEqual([lastUnsupported, lastUnsupported]);
    expect(Object.keys(coverage.unavailable).sort()).toEqual([...CATEGORIES].sort());
    const kept = Object.values(coverage.unavailable as Record<string, unknown[]>).reduce((n, list) => n + list.length, 0);
    expect(kept).toBe(MAX_COVERAGE_RANGES);
    expect(json.notes).toContain(DAILY_RANGES_TRUNCATED_NOTE);
    expect(json.warnings).toEqual([`${worstCounts.unsupported} days have export schema 2.0, 3.1 (this server reads 1.x) and are left out; see coverage.unsupported_schema.`]);
    await h.close();
  }, 30_000);

  test('list_workouts collapses the schema warnings and caps unsupported_schema', async () => {
    const h = await connect(worst);
    const r = await h.call('list_workouts', { end_date: LAST, days: DAYS });
    expect(r.isError).toBe(false);
    const json = r.json as any;
    expect(json.coverage).toMatchObject({ days_unsupported: worstCounts.unsupported, ranges_truncated: true });
    expect(json.coverage.unsupported_schema).toHaveLength(MAX_COVERAGE_RANGES);
    expect(json.coverage.unsupported_schema.at(-1)).toEqual([lastUnsupported, lastUnsupported]);
    expect(json.warnings).toHaveLength(1);
    expect(json.warnings[0]).toContain('coverage.unsupported_schema');
    await h.close();
  }, 30_000);
});

describe('short ranges in list_workouts and get_samples', () => {
  test('have no ranges_truncated key or note', async () => {
    const h = await connect(EXPORT_V1);
    const listed = await h.call('list_workouts', { days: 30 });
    expect(listed.isError).toBe(false);
    const workouts = listed.json as any;
    expect(workouts.coverage).not.toHaveProperty('ranges_truncated');
    expect(workouts.notes).not.toContain(RANGES_TRUNCATED_NOTE);
    const sampled = await h.call('get_samples', { category: 'steps', date: '2026-05-08', end_date: '2026-05-14' });
    expect(sampled.isError).toBe(false);
    const samples = sampled.json as any;
    expect(samples.coverage.missing_days).toEqual([['2026-05-08', '2026-05-08']]);
    expect(samples.coverage).not.toHaveProperty('ranges_truncated');
    expect(samples.notes).not.toContain(RANGES_TRUNCATED_NOTE);
    await h.close();
  });
});

describe('output helpers', () => {
  test('sharedRangeLists keeps the newest ranges across all keys and every key', () => {
    const lists = {
      a: Array.from({ length: 80 }, (_, i) => addDays(FIRST, i * 4)),
      b: Array.from({ length: 80 }, (_, i) => addDays(FIRST, i * 4 + 2)),
      c: [FIRST],
    };
    const { ranges, truncated } = sharedRangeLists(lists);
    expect(truncated).toBe(true);
    expect(ranges.a).toHaveLength(50);
    expect(ranges.b).toHaveLength(50);
    expect(ranges.c).toEqual([]);
    expect(ranges.b.at(-1)).toEqual([addDays(FIRST, 318), addDays(FIRST, 318)]);
    expect(ranges.a[0]).toEqual([addDays(FIRST, 120), addDays(FIRST, 120)]);
    expect(sharedRangeLists({ a: [FIRST] }).truncated).toBe(false);
  });

  test('boundedWarnings keeps the first unique lines and counts the rest', () => {
    const lines = Array.from({ length: 50 }, (_, i) => `line ${i}`);
    const bounded = boundedWarnings([...lines, 'line 0']);
    expect(bounded).toHaveLength(MAX_WARNINGS);
    expect(bounded[0]).toBe('line 0');
    expect(bounded.at(-1)).toBe(`${50 - MAX_WARNINGS + 1} more warnings are not shown.`);
    expect(boundedWarnings(['x', 'x'])).toEqual(['x']);
  });
});
