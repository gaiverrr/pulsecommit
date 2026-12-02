import { promises as fs, readFileSync } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { bucketStartUtcMs } from '../src/bucket.js';
import { LocalSource } from '../src/sources/local.js';
import type { ExportSource } from '../src/sources/source.js';
import { getSamples } from '../src/tools/samples.js';
import { column, connect, copyExport, editSummary, errorCode, EXPORT_V1, type Harness, STALE_V1, tempDir } from './helpers.js';

let h: Harness;

beforeAll(async () => {
  h = await connect(EXPORT_V1);
});

afterAll(async () => {
  await h.close();
});

function golden(name: string): string {
  return path.join('golden', `${name}.json`);
}

function pretty(value: unknown): string {
  return `${JSON.stringify(value, null, 2)}\n`;
}

function rawSamples(date: string, category: string): Record<string, any>[] {
  return (JSON.parse(readFileSync(path.join(EXPORT_V1, date, 'samples', `${category}.json`), 'utf8')) as { samples: Record<string, any>[] }).samples;
}

describe('get_samples goldens', () => {
  const cases: [string, Record<string, unknown>][] = [
    ['samples-heart-rate-hour', { category: 'heart_rate', date: '2026-05-06', bucket: 'hour' }],
    ['samples-steps-ny', { category: 'steps', date: '2026-05-12' }],
    ['samples-sleep-range', { category: 'sleep', date: '2026-05-11', end_date: '2026-05-12' }],
    ['samples-nutrition', { category: 'nutrition', date: '2026-05-02' }],
    ['samples-activity-rings-hour', { category: 'activity_rings', date: '2026-05-03', bucket: 'hour' }],
    ['samples-state-of-mind', { category: 'state_of_mind', date: '2026-05-14' }],
  ];
  for (const [name, args] of cases) {
    test(name, async () => {
      const r = await h.call('get_samples', args);
      expect(r.isError).toBe(false);
      await expect(pretty(r.json)).toMatchFileSnapshot(golden(name));
    });
  }
});

describe('get_samples rows', () => {
  test('raw heart rate omits end, reports bpm and keeps exported values', async () => {
    const r = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-12' })).json as any;
    expect(r.columns).toEqual(['start', 'value', 'source']);
    expect(r.unit).toBe('bpm');
    expect(r.units).toEqual([null, 'bpm', null]);
    expect(column(r, 'value')).toEqual(rawSamples('2026-05-12', 'heart_rate').map((s) => s.value));
    expect(r.timezones).toEqual(['America/New_York']);
    expect(column(r, 'start')[0]).toBe('2026-05-12T08:15:00-04:00');
  });

  test('units are keyed by category, not by the exported unit string', async () => {
    const unit = async (category: string, date = '2026-05-03') => ((await h.call('get_samples', { category, date })).json as any).unit;
    expect(await unit('respiratory_rate')).toBe('breaths/min');
    expect(await unit('resting_heart_rate')).toBe('bpm');
    expect(await unit('vo2_max')).toBe('ml/kg·min');
    expect(await unit('wrist_temperature')).toBe('degC');
    expect(await unit('body_mass', '2026-05-01')).toBe('kg');
  });

  test('sleep stages are decoded and minutes computed', async () => {
    const r = (await h.call('get_samples', { category: 'sleep', date: '2026-05-13' })).json as any;
    expect(r.columns).toEqual(['start', 'end', 'stage', 'minutes', 'source']);
    expect(r.rows).toEqual([
      ['2026-05-13T23:10:00+02:00', '2026-05-14T07:00:00+02:00', 'in_bed', 470, 'Fixture iPhone'],
      ['2026-05-13T23:20:00+02:00', '2026-05-14T00:45:00+02:00', 'core', 85, 'Fixture Watch'],
    ]);
    expect(r.notes.join(' ')).toContain("stages that start before midnight are in the previous day's file");
    expect(r.notes.join(' ')).toContain('end_date');
    const stages = new Set(column((await h.call('get_samples', { category: 'sleep', date: '2026-05-01', end_date: '2026-05-07' })).json as any, 'stage'));
    expect([...stages].sort()).toEqual(['awake', 'core', 'deep', 'in_bed', 'rem']);
  });

  test('an unknown sleep value is returned as unknown(n)', async () => {
    const dir = await copyExport(await tempDir());
    const file = path.join(dir, '2026-05-12', 'samples', 'sleep.json');
    const data = JSON.parse(await fs.readFile(file, 'utf8'));
    data.samples[0].value = 9;
    data.samples[1].value = 1;
    await fs.writeFile(file, JSON.stringify(data));
    const t = await connect(dir);
    const r = (await t.call('get_samples', { category: 'sleep', date: '2026-05-12' })).json as any;
    expect(column(r, 'stage').slice(0, 2)).toEqual(['unknown(9)', 'asleep_unspecified']);
    await t.close();
    await fs.rm(dir, { recursive: true, force: true });
  });

  test('activity_rings and nutrition carry sub ids and a unit per row', async () => {
    const rings = (await h.call('get_samples', { category: 'activity_rings', date: '2026-05-03' })).json as any;
    expect(rings.columns).toEqual(['start', 'end', 'sub', 'value', 'unit', 'source']);
    expect(rings.unit).toBeNull();
    expect(new Set(column(rings, 'sub'))).toEqual(new Set(['stand', 'exercise']));
    expect(new Set(column(rings, 'unit'))).toEqual(new Set(['min']));
    const food = (await h.call('get_samples', { category: 'nutrition', date: '2026-05-02', limit: 1000 })).json as any;
    const unitOf = Object.fromEntries(food.rows.map((row: unknown[]) => [row[food.columns.indexOf('sub')], row[food.columns.indexOf('unit')]]));
    expect(unitOf).toEqual({ energy: 'kcal', protein: 'g', carbs: 'g', fat: 'g', fiber: 'g', sugar: 'g', water: 'mL', caffeine: 'mg' });
    expect(food.total).toBe(rawSamples('2026-05-02', 'nutrition').length);
  });

  test('state of mind rows are time, valence, labels', async () => {
    const r = (await h.call('get_samples', { category: 'state_of_mind', date: '2026-05-05' })).json as any;
    expect(r.columns).toEqual(['time', 'valence', 'labels', 'source']);
    expect(r.rows).toEqual([['2026-05-05T21:00:00+02:00', 0.45, ['label_3', 'label_12'], 'Fixture iPhone']]);
  });

  test('the partial day is flagged', async () => {
    const r = (await h.call('get_samples', { category: 'steps', date: 'latest' })).json as any;
    expect(r.range.start).toBe('2026-05-14');
    expect(r.coverage.partial_days).toEqual([['2026-05-14', '2026-05-14']]);
    expect(r.coverage.days_partial).toBe(1);
    expect(r.notes.join(' ')).toContain('exported before the day ended');
  });
});

describe('multi-source warning', () => {
  test('steps from two sources warn and leave sum null; one-source active energy sums', async () => {
    const steps = (await h.call('get_samples', { category: 'steps', date: '2026-05-06', bucket: 'hour' })).json as any;
    expect(steps.notes.join(' ')).toContain('steps has samples from more than one source (Fixture Watch, Fixture iPhone) on 2026-05-06.');
    expect(steps.notes.join(' ')).toContain('double counts');
    expect(new Set(column(steps, 'sum'))).toEqual(new Set([null]));
    const raw = (await h.call('get_samples', { category: 'steps', date: '2026-05-06' })).json as any;
    expect(raw.notes.join(' ')).toContain('double counts');
    const energy = (await h.call('get_samples', { category: 'active_energy', date: '2026-05-06', bucket: 'hour' })).json as any;
    expect(energy.notes.join(' ')).not.toContain('double counts');
    const sums = column(energy, 'sum') as number[];
    expect(sums.every((v) => typeof v === 'number')).toBe(true);
    const total = rawSamples('2026-05-06', 'active_energy').reduce((a, s) => a + s.value, 0);
    expect(sums.reduce((a, b) => a + b, 0)).toBeCloseTo(total, 6);
  });

  test('heart rate is not additive and has no sum column', async () => {
    const r = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-06', bucket: '15min' })).json as any;
    expect(r.columns).toEqual(['start', 'n', 'avg', 'min', 'max']);
    expect(r.units).toEqual([null, 'samples', 'bpm', 'bpm', 'bpm']);
  });
});

describe('buckets aligned to local time', () => {
  test('hour buckets on the New York day start on the local hour and keep every sample', async () => {
    const r = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-12', bucket: 'hour' })).json as any;
    for (const start of column(r, 'start') as string[]) expect(start).toMatch(/^2026-05-12T\d{2}:00:00-04:00$/);
    expect((column(r, 'n') as number[]).reduce((a, b) => a + b, 0)).toBe(rawSamples('2026-05-12', 'heart_rate').length);
  });

  test('at most 24 hour rows per day with n, avg, min and max', async () => {
    const r = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-06', bucket: 'hour', limit: 1000 })).json as any;
    expect(r.rows.length).toBeLessThanOrEqual(24);
    expect(r.columns).toEqual(['start', 'n', 'avg', 'min', 'max']);
    const workoutHour = r.rows.find((row: unknown[]) => row[0] === '2026-05-06T17:00:00+02:00');
    const inHour = rawSamples('2026-05-06', 'heart_rate')
      .filter((s) => s.startDate >= '2026-05-06T15:00:00Z' && s.startDate < '2026-05-06T16:00:00Z')
      .map((s) => s.value as number);
    expect(workoutHour.slice(1)).toEqual([inHour.length, Math.round((inHour.reduce((a, b) => a + b, 0) / inHour.length) * 100) / 100, Math.min(...inHour), Math.max(...inHour)]);
  });

  test('a half-hour offset day buckets on local hours, not UTC hours', async () => {
    const dir = await copyExport(await tempDir());
    await editSummary(path.join(dir, '2026-05-06'), (s) => {
      s.timezone = 'Asia/Kolkata';
    });
    const t = await connect(dir);
    const r = (await t.call('get_samples', { category: 'heart_rate', date: '2026-05-06', bucket: 'hour' })).json as any;
    for (const start of column(r, 'start') as string[]) expect(start).toMatch(/T\d{2}:00:00\+05:30$/);
    expect(column(r, 'start')).toContain('2026-05-06T20:00:00+05:30');
    await t.close();
    await fs.rm(dir, { recursive: true, force: true });
  });

  test('bucketStartUtcMs floors in local time', () => {
    const at = Date.parse('2026-05-06T15:10:00Z');
    expect(new Date(bucketStartUtcMs(at, 'hour', 'Asia/Kolkata')).toISOString()).toBe('2026-05-06T14:30:00.000Z');
    expect(new Date(bucketStartUtcMs(at, 'hour', 'Asia/Kathmandu')).toISOString()).toBe('2026-05-06T14:15:00.000Z');
    expect(new Date(bucketStartUtcMs(at, 'hour', 'America/New_York')).toISOString()).toBe('2026-05-06T15:00:00.000Z');
    expect(new Date(bucketStartUtcMs(at, '15min', 'UTC')).toISOString()).toBe('2026-05-06T15:00:00.000Z');
    expect(new Date(bucketStartUtcMs(at, '5min', 'UTC')).toISOString()).toBe('2026-05-06T15:10:00.000Z');
  });

  test('sleep and state of mind ignore bucket with a note', async () => {
    const r = (await h.call('get_samples', { category: 'sleep', date: '2026-05-12', bucket: 'hour' })).json as any;
    expect(r.bucket).toBe('raw');
    expect(r.columns).toEqual(['start', 'end', 'stage', 'minutes', 'source']);
    expect(r.notes.join(' ')).toContain('sleep is returned raw');
  });
});

describe('ranges and paging', () => {
  test('a range across two timezones returns every day in its own offset', async () => {
    const r = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-11', end_date: '2026-05-13', limit: 1000 })).json as any;
    expect(r.timezones).toEqual(['Europe/Berlin', 'America/New_York']);
    const starts = column(r, 'start') as string[];
    expect(starts.filter((s) => s.startsWith('2026-05-12')).every((s) => s.endsWith('-04:00'))).toBe(true);
    expect(starts.filter((s) => s.startsWith('2026-05-13')).every((s) => s.endsWith('+02:00'))).toBe(true);
    expect(r.total).toBe(['2026-05-11', '2026-05-12', '2026-05-13'].reduce((a, d) => a + rawSamples(d, 'heart_rate').length, 0));
  });

  test('paging returns each row exactly once across days and timezones', async () => {
    const args = { category: 'steps', date: '2026-05-11', end_date: '2026-05-13' };
    const all = (await h.call('get_samples', { ...args, limit: 1000 })).json as any;
    const paged: unknown[][] = [];
    let offset: number | null = 0;
    while (offset !== null) {
      const r = (await h.call('get_samples', { ...args, limit: 7, offset })).json as any;
      expect(r.total).toBe(all.total);
      expect(r.returned).toBe(r.rows.length);
      paged.push(...r.rows);
      offset = r.next_offset;
      expect(r.truncated).toBe(offset !== null);
    }
    expect(paged).toEqual(all.rows);
    expect(new Set(paged.map((row) => JSON.stringify(row))).size).toBe(paged.length);
    expect(all.total).toBe(['2026-05-11', '2026-05-12', '2026-05-13'].reduce((a, d) => a + rawSamples(d, 'steps').length, 0));
  });

  test('paging over buckets', async () => {
    const all = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-06', bucket: '5min', limit: 1000 })).json as any;
    const first = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-06', bucket: '5min', limit: 5 })).json as any;
    const rest = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-06', bucket: '5min', limit: 1000, offset: 5 })).json as any;
    expect([...first.rows, ...rest.rows]).toEqual(all.rows);
    expect(first).toMatchObject({ returned: 5, truncated: true, next_offset: 5 });
  });

  test('seven days pass, eight return range_too_large', async () => {
    const seven = await h.call('get_samples', { category: 'heart_rate', date: '2026-05-01', end_date: '2026-05-07', limit: 1000 });
    expect(seven.isError).toBe(false);
    expect((seven.json as any).range.days).toBe(7);
    const eight = await h.call('get_samples', { category: 'heart_rate', date: '2026-05-01', end_date: '2026-05-08' });
    expect(errorCode(eight)).toBe('range_too_large');
  });

  test('a range lists the gap, unavailable days and days without the file', async () => {
    const gap = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-07', end_date: '2026-05-09' })).json as any;
    expect(gap.coverage.missing_days).toEqual([['2026-05-08', '2026-05-08']]);
    expect(gap.coverage.days_missing).toBe(1);
    expect(gap.coverage.days_with_samples).toEqual(['2026-05-07', '2026-05-09']);
    const vo2 = (await h.call('get_samples', { category: 'vo2_max', date: '2026-05-08', end_date: '2026-05-11' })).json as any;
    expect(vo2.coverage.unavailable_days).toEqual(['2026-05-09']);
    expect(vo2.coverage.days_without_file).toEqual(['2026-05-11']);
    expect(vo2.coverage.days_with_samples).toEqual(['2026-05-10']);
  });
});

describe('get_samples errors', () => {
  test('workouts is refused', async () => {
    const r = await h.call('get_samples', { category: 'workouts', date: '2026-05-03' });
    expect(errorCode(r)).toBe('use_workout_tools');
    expect(r.text).not.toMatch(/"(lat|lon)"/);
  });

  test('category_not_in_day lists what the day has', async () => {
    const r = await h.call('get_samples', { category: 'wrist_temperature', date: '2026-05-11' });
    expect(errorCode(r)).toBe('category_not_in_day');
    expect((r.json.error as any).hint).toContain('heart_rate');
    expect((r.json.error as any).hint).not.toContain('workouts');
    const range = await h.call('get_samples', { category: 'nutrition', date: '2026-05-12', end_date: '2026-05-14' });
    expect(errorCode(range)).toBe('category_not_in_day');
  });

  test('category_unavailable, also for a stale file left in the folder', async () => {
    expect(errorCode(await h.call('get_samples', { category: 'vo2_max', date: '2026-05-09' }))).toBe('category_unavailable');
    const stale = await connect(STALE_V1);
    expect(errorCode(await stale.call('get_samples', { category: 'vo2_max', date: '2026-05-09' }))).toBe('category_unavailable');
    await stale.close();
  });

  test('day_not_found, invalid_date', async () => {
    const gap = await h.call('get_samples', { category: 'steps', date: '2026-05-08' });
    expect(errorCode(gap)).toBe('day_not_found');
    expect((gap.json.error as any).hint).toBe('Nearest exported days: 2026-05-07, 2026-05-09.');
    expect(errorCode(await h.call('get_samples', { category: 'steps', date: '2026-05-10', end_date: '2026-05-09' }))).toBe('invalid_date');
    expect(errorCode(await h.call('get_samples', { category: 'steps', date: '2026-02-30' }))).toBe('invalid_date');
  });

  test('schema_major_unsupported and invalid_export_file for sample files', async () => {
    const dir = await copyExport(await tempDir());
    const file = (date: string, category: string) => path.join(dir, date, 'samples', `${category}.json`);
    const v2 = JSON.parse(await fs.readFile(file('2026-05-02', 'steps'), 'utf8'));
    v2.schema_version = '2.0';
    await fs.writeFile(file('2026-05-02', 'steps'), JSON.stringify(v2));
    await fs.writeFile(file('2026-05-03', 'steps'), '{ not json');
    const v17 = JSON.parse(await fs.readFile(file('2026-05-04', 'steps'), 'utf8'));
    v17.schema_version = '1.7';
    v17.extra = { anything: true };
    await fs.writeFile(file('2026-05-04', 'steps'), JSON.stringify(v17));
    const t = await connect(dir);
    expect(errorCode(await t.call('get_samples', { category: 'steps', date: '2026-05-02' }))).toBe('schema_major_unsupported');
    const broken = await t.call('get_samples', { category: 'steps', date: '2026-05-03' });
    expect(errorCode(broken)).toBe('invalid_export_file');
    expect((broken.json.error as any).message).toContain('2026-05-03/samples/steps.json');
    const newer = (await t.call('get_samples', { category: 'steps', date: '2026-05-04' })).json as any;
    expect(newer.total).toBe(rawSamples('2026-05-04', 'steps').length);
    expect(newer.warnings.join(' ')).toContain('1.7');
    const range = (await t.call('get_samples', { category: 'steps', date: '2026-05-01', end_date: '2026-05-04', limit: 1000 })).json as any;
    expect(range.coverage.unsupported_schema).toEqual([['2026-05-02', '2026-05-03']]);
    expect(range.coverage.days_with_samples).toEqual(['2026-05-01', '2026-05-04']);
    await t.close();
    await fs.rm(dir, { recursive: true, force: true });
  });
});

describe('get_samples path safety', () => {
  const touched: string[] = [];
  const source: ExportSource = {
    kind: 'local',
    openWorld: false,
    describe: async () => 'x',
    listDays: async () => ['2026-05-01'],
    readJson: async () => ({ kind: 'ok', value: { schema_version: '1.0', date: '2026-05-01', timezone: 'UTC', metrics: {}, workouts: [], state_of_mind: [] } }),
    readText: async () => undefined,
    listSampleCategories: async () => [],
    readSamples: async (date, category) => {
      touched.push(`${date}/${category}`);
      return { kind: 'missing' };
    },
    readWorkoutTimes: async () => ({ kind: 'missing' }),
  };
  const ctx = { source, serverVersion: 't', maxResultChars: 40_000 };

  test('traversal in category never reaches readSamples', async () => {
    for (const category of ['../summary', 'samples/../../etc', '..', 'Steps', 'steps.json', 'heart rate', '']) {
      await expect(getSamples(ctx, { category, date: '2026-05-01', bucket: 'raw', limit: 10, offset: 0 })).rejects.toMatchObject({ code: 'category_not_in_day' });
    }
    expect(touched).toEqual([]);
  });

  test('traversal in date is rejected before any read', async () => {
    for (const date of ['../2026-05-01', '2026-05-01/../..', '/etc']) {
      await expect(getSamples(ctx, { category: 'steps', date, bucket: 'raw', limit: 10, offset: 0 })).rejects.toMatchObject({ code: 'invalid_date' });
    }
    expect(touched).toEqual([]);
  });

  test('the local source refuses workouts and unsafe categories itself', async () => {
    const local = new LocalSource(EXPORT_V1);
    await expect(local.readSamples('2026-05-03', 'workouts')).rejects.toThrow();
    await expect(local.readSamples('2026-05-03', '../summary')).rejects.toThrow();
    expect((await local.readSamples('2026-05-03', 'steps')).kind).toBe('ok');
  });

  test('a symlinked sample file is not followed', async () => {
    const dir = await copyExport(await tempDir());
    const outside = await tempDir('pulsecommit-mcp-outside-');
    const target = path.join(outside, 'steps.json');
    await fs.copyFile(path.join(dir, '2026-05-03', 'samples', 'steps.json'), target);
    const link = path.join(dir, '2026-05-03', 'samples', 'steps.json');
    await fs.rm(link);
    await fs.symlink(target, link);
    const t = await connect(dir);
    expect(errorCode(await t.call('get_samples', { category: 'steps', date: '2026-05-03' }))).toBe('category_not_in_day');
    await t.close();
    await fs.rm(dir, { recursive: true, force: true });
    await fs.rm(outside, { recursive: true, force: true });
  });
});

describe('get_samples budget', () => {
  test('result_too_large instead of cut JSON, and a smaller page fits', async () => {
    const small = await connect(EXPORT_V1, { maxResultChars: 2000 });
    const big = await small.call('get_samples', { category: 'heart_rate', date: '2026-05-06', limit: 1000 });
    expect(errorCode(big)).toBe('result_too_large');
    expect((big.json.error as any).hint).toContain('limit');
    const fits = await small.call('get_samples', { category: 'heart_rate', date: '2026-05-06', limit: 5 });
    expect(fits.isError).toBe(false);
    expect(fits.text.length).toBeLessThanOrEqual(2000);
    const tiny = await connect(EXPORT_V1, { maxResultChars: 500 });
    expect(errorCode(await tiny.call('list_workouts', { start_date: '2026-05-01', end_date: '2026-05-14' }))).toBe('result_too_large');
    expect(errorCode(await tiny.call('get_workout', { id: '00000000-0000-4000-8000-0000000000B2' }))).toBe('result_too_large');
    await tiny.close();
    await small.close();
  });
});
