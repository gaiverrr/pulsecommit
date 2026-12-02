import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { MAX_WARNINGS } from '../src/output.js';
import { LocalSource } from '../src/sources/local.js';
import type { ExportSource } from '../src/sources/source.js';
import { addDays } from '../src/time.js';
import { connect, connectSource, copyExport, EXPORT_V1, tempDir } from './helpers.js';

const FIRST = '2016-01-01';
const DAYS = 3660;
const LAST = addDays(FIRST, DAYS - 1);
const MINORS = ['1.1', '1.2', '1.3', '1.4', '1.5'];
const ZONES = ['Synthetic/A', 'Synthetic/B', 'Synthetic/C', 'Synthetic/D', 'Synthetic/E'];

let newer: string;
let broken: string;
let copy: string;
const counts = { zones: 0, badTimes: 0 };

beforeAll(async () => {
  const template = JSON.parse(await fs.readFile(path.join(EXPORT_V1, '2026-05-09', 'summary.json'), 'utf8'));
  newer = await tempDir('pulsecommit-mcp-newer-');
  for (let i = 0; i < DAYS; i++) {
    const date = addDays(FIRST, i);
    const dir = path.join(newer, date);
    await fs.mkdir(dir);
    if (date === LAST) {
      await fs.writeFile(path.join(dir, 'summary.json'), '{ not json');
      continue;
    }
    const summary: Record<string, unknown> = { ...template, date, schema_version: MINORS[i % MINORS.length], generated_at: `${addDays(date, 1)}T05:30:00Z` };
    if (i % 7 === 0) {
      summary.timezone = ZONES[i % ZONES.length];
      counts.zones += 1;
    }
    if (i % 11 === 0) {
      summary.generated_at = 'not a time';
      counts.badTimes += 1;
    }
    await fs.writeFile(path.join(dir, 'summary.json'), JSON.stringify(summary));
  }

  broken = await tempDir('pulsecommit-mcp-broken-');
  for (let i = 0; i < 30; i++) {
    const dir = path.join(broken, addDays(FIRST, i));
    await fs.mkdir(dir);
    await fs.writeFile(path.join(dir, 'summary.json'), '{ not json');
  }

  copy = await copyExport(await tempDir('pulsecommit-mcp-v2-'));
  for (const [date, version] of [['2026-05-02', '2.0'], ['2026-05-03', '2.1']] as const) {
    const file = path.join(copy, date, 'summary.json');
    const summary = JSON.parse(await fs.readFile(file, 'utf8'));
    summary.schema_version = version;
    await fs.writeFile(file, JSON.stringify(summary));
  }
}, 60_000);

afterAll(async () => {
  for (const dir of [newer, broken, copy]) await fs.rm(dir, { recursive: true, force: true });
});

function expectCollapsed(warnings: string[], days: number): void {
  expect(warnings).toHaveLength(4);
  expect(warnings[0]).toMatch(new RegExp(`^${LAST}/summary\\.json cannot be read`));
  expect(warnings[1]).toBe(`${days - 1} days have schema_version 1.1, 1.2, 1.3 and 2 more, newer than 1.0; fields this server does not know are ignored.`);
  expect(warnings[2]).toMatch(/days have an unknown timezone \("Synthetic\/A", "Synthetic\/B", "Synthetic\/C" and 2 more\); their times are shown in UTC\.$/);
  expect(warnings[3]).toMatch(/days have summary\.json timestamps that are not ISO 8601 \(\d+ in all\); they are shown as null\.$/);
}

describe('per-day notices on a long export with a newer minor schema', () => {
  test('get_daily_metrics collapses them and keeps the unreadable newest day first', async () => {
    const h = await connect(newer);
    const r = await h.call('get_daily_metrics', { metrics: ['steps.total'], end_date: LAST, days: DAYS, granularity: 'month' });
    expect(r.isError).toBe(false);
    const warnings = (r.json as any).warnings as string[];
    expectCollapsed(warnings, DAYS);
    expect(warnings[2]).toMatch(new RegExp(`^${counts.zones} days`));
    expect(warnings[3]).toMatch(new RegExp(`^${counts.badTimes} days .*\\(${counts.badTimes} in all\\)`));
    await h.close();
  }, 30_000);

  test('the default 30-day get_daily_metrics range shows the unreadable day', async () => {
    const h = await connect(newer);
    const r = await h.call('get_daily_metrics', { metrics: ['steps.total'], end_date: LAST });
    expect(r.isError).toBe(false);
    const warnings = (r.json as any).warnings as string[];
    expect(warnings[0]).toMatch(new RegExp(`^${LAST}/summary\\.json cannot be read`));
    expect(warnings.length).toBeLessThanOrEqual(4);
    await h.close();
  });

  test('list_workouts collapses them the same way', async () => {
    const h = await connect(newer);
    const r = await h.call('list_workouts', { end_date: LAST, days: DAYS });
    expect(r.isError).toBe(false);
    expectCollapsed((r.json as any).warnings, DAYS);
    const short = await h.call('list_workouts', { end_date: LAST });
    expect(((short.json as any).warnings as string[])[0]).toMatch(new RegExp(`^${LAST}/summary\\.json cannot be read`));
    await h.close();
  }, 30_000);
});

describe('warning cap through a tool', () => {
  test('list_workouts with 30 unreadable days returns the first lines and a count', async () => {
    const h = await connect(broken);
    const r = await h.call('list_workouts', { start_date: FIRST, end_date: addDays(FIRST, 29) });
    expect(r.isError).toBe(false);
    const json = r.json as any;
    expect(json.coverage.days_unsupported).toBe(30);
    expect(json.warnings).toHaveLength(MAX_WARNINGS);
    expect(json.warnings[0]).toMatch(new RegExp(`^${FIRST}/summary\\.json cannot be read`));
    expect(json.warnings.at(-1)).toBe(`${30 - MAX_WARNINGS + 1} more warnings are not shown.`);
    await h.close();
  });
});

describe('get_samples warnings', () => {
  test('unsupported days collapse into one warning with an exact count', async () => {
    const h = await connect(copy);
    const r = await h.call('get_samples', { category: 'steps', date: '2026-05-01', end_date: '2026-05-04', limit: 1000 });
    expect(r.isError).toBe(false);
    const json = r.json as any;
    expect(json.coverage.days_unsupported).toBe(2);
    expect(json.coverage.unsupported_schema).toEqual([['2026-05-02', '2026-05-03']]);
    expect(json.warnings).toEqual(['2 days have export schema 2.0, 2.1 (this server reads 1.x) and are left out; see coverage.unsupported_schema.']);
    await h.close();
  });
});

describe('a summary.json that disappears during the read', () => {
  const local = new LocalSource(EXPORT_V1);
  const vanishing: ExportSource = {
    kind: 'local',
    openWorld: false,
    describe: () => local.describe(),
    listDays: () => local.listDays(),
    readJson: async (date, file) => (date === '2026-05-03' ? { kind: 'missing' } : local.readJson(date, file)),
    readText: (date, file) => local.readText(date, file),
    listSampleCategories: (date) => local.listSampleCategories(date),
    readSamples: (date, category) => local.readSamples(date, category),
    readWorkoutTimes: (date, id, type) => local.readWorkoutTimes(date, id, type),
  };
  const message = '2026-05-03/summary.json disappeared while it was being read.';

  test('get_samples and list_workouts say so and count the day', async () => {
    const h = await connectSource(vanishing);
    const samples = await h.call('get_samples', { category: 'steps', date: '2026-05-01', end_date: '2026-05-04', limit: 1000 });
    expect(samples.isError).toBe(false);
    expect((samples.json as any).warnings).toContain(message);
    expect((samples.json as any).coverage.days_unsupported).toBe(1);
    const workouts = await h.call('list_workouts', { start_date: '2026-05-01', end_date: '2026-05-04' });
    expect(workouts.isError).toBe(false);
    expect((workouts.json as any).warnings).toContain(message);
    expect((workouts.json as any).coverage.days_unsupported).toBe(1);
    await h.close();
  });
});
