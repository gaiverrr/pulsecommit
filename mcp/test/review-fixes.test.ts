import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { formatLocal } from '../src/time.js';
import { column, connect, copyExport, editSummary, errorCode, EXPORT_V1, type Harness, tempDir } from './helpers.js';

const RIDE = '00000000-0000-4000-8000-0000000000B2';
const LIFT = '00000000-0000-4000-8000-0000000000C3';

let h: Harness;
let dir: string;
let t: Harness;

async function editSamples(date: string, category: string, edit: (samples: Record<string, any>[]) => void): Promise<void> {
  const file = path.join(dir, date, 'samples', `${category}.json`);
  const data = JSON.parse(await fs.readFile(file, 'utf8'));
  edit(data.samples);
  await fs.writeFile(file, JSON.stringify(data, null, 2));
}

beforeAll(async () => {
  h = await connect(EXPORT_V1);
  dir = await copyExport(await tempDir());
  await editSamples('2026-05-03', 'activity_rings', (samples) => {
    const stand = samples.find((s) => s.categoryId === 'activity_rings.stand' && s.startDate === '2026-05-03T08:50:00Z');
    samples.push({ ...stand, sourceName: 'Fixture iPhone', sourceBundleId: 'app.pulsecommit.fixture.iphone', value: 3 });
  });
  const lift = JSON.parse(await fs.readFile(path.join(dir, '2026-05-10', 'summary.json'), 'utf8')).workouts[0];
  await editSummary(path.join(dir, '2026-05-11'), (s) => {
    (s.workouts as unknown[]).push(lift);
  });
  await editSummary(path.join(dir, '2026-05-06'), (s) => {
    const ride = (s.workouts as Record<string, any>[])[0]!;
    ride.recorded_intervals = Array.from({ length: 105 }, (_, i) => ({
      kind: 'lap',
      start_date: `2026-05-06T15:${String(Math.floor(i / 2)).padStart(2, '0')}:${i % 2 ? '30' : '00'}Z`,
      end_date: `2026-05-06T15:${String(Math.floor(i / 2)).padStart(2, '0')}:${i % 2 ? '59' : '29'}Z`,
      duration_seconds: 30,
    }));
  });
  await editSummary(path.join(dir, '2026-05-07'), (s) => {
    s.latest_sample_at = 'yesterday evening';
    (s.metrics as any).sleep.sleep_start = '23:10';
  });
  await editSummary(path.join(dir, '2026-05-10'), (s) => {
    (s.workouts as Record<string, any>[])[0]!.start_date = '<script>';
  });
  await editSamples('2026-05-12', 'heart_rate', (samples) => {
    samples[0]!.startDate = 'not a time';
  });
  t = await connect(dir);
});

afterAll(async () => {
  await h.close();
  await t.close();
  await fs.rm(dir, { recursive: true, force: true });
});

describe('multi-source is decided per sub id and per day', () => {
  test('only the sub and day with two sources get a null sum and the note', async () => {
    const r = (await t.call('get_samples', { category: 'activity_rings', date: '2026-05-03', end_date: '2026-05-04', bucket: 'hour' })).json as any;
    const sumAt = (start: string, sub: string) => r.rows.find((row: unknown[]) => row[0] === start && row[1] === sub)?.[r.columns.indexOf('sum')];
    expect(sumAt('2026-05-03T10:00:00+02:00', 'stand')).toBeNull();
    expect(sumAt('2026-05-03T12:00:00+02:00', 'stand')).toBeNull();
    expect(sumAt('2026-05-03T07:00:00+02:00', 'exercise')).toBe(38);
    expect(sumAt('2026-05-04T10:00:00+02:00', 'stand')).toBe(5);
    const multi = r.notes.filter((n: string) => n.includes('more than one source'));
    expect(multi).toEqual([
      'activity_rings.stand has samples from more than one source (Fixture Watch, Fixture iPhone) on 2026-05-03. They overlap, so adding them up double counts; no cross-source total is computed and sum is null for those buckets. get_day has the deduplicated total.',
    ]);
  });

  test('a range of single-source days has no note and keeps every sum', async () => {
    const r = (await h.call('get_samples', { category: 'activity_rings', date: '2026-05-03', end_date: '2026-05-04', bucket: 'hour' })).json as any;
    expect(r.notes.join(' ')).not.toContain('more than one source');
    expect(column(r, 'sum').every((v) => typeof v === 'number')).toBe(true);
  });

  test('steps lists every day that has two sources', async () => {
    const r = (await h.call('get_samples', { category: 'steps', date: '2026-05-11', end_date: '2026-05-13' })).json as any;
    expect(r.notes.join(' ')).toContain('on 2026-05-11, 2026-05-12, 2026-05-13.');
  });
});

describe('sample files are gated by unavailable_categories only', () => {
  test('2026-05-13 has no sleep or wrist temperature summary but its raw samples are returned', async () => {
    for (const category of ['sleep', 'wrist_temperature']) {
      const r = await h.call('get_samples', { category, date: '2026-05-13' });
      expect(r.isError).toBe(false);
      expect((r.json as any).total).toBeGreaterThan(0);
    }
  });
});

describe('list_workouts note for a known type absent from the range', () => {
  test('names the types that are there', async () => {
    const r = (await h.call('list_workouts', { start_date: '2026-05-01', end_date: '2026-05-14', type: 'yoga' })).json as any;
    expect(r.total).toBe(0);
    expect(r.notes).toContain('No yoga workouts from 2026-05-01 to 2026-05-14. Types in this range: indoor_cycling, outdoor_run, traditional_strength_training.');
    const empty = (await h.call('list_workouts', { start_date: '2026-05-11', end_date: '2026-05-14', type: 'yoga' })).json as any;
    expect(empty.notes).toContain('No yoga workouts from 2026-05-11 to 2026-05-14, and no workouts of any type in this range.');
  });
});

describe('get_workout', () => {
  test('the same full id in two day folders asks for date', async () => {
    const r = await t.call('get_workout', { id: LIFT });
    expect(errorCode(r)).toBe('workout_not_found');
    expect((r.json.error as any).message).toContain('2026-05-10, 2026-05-11');
    expect((r.json.error as any).hint).toContain('Pass date');
    expect((r.json.error as any).hint).not.toContain('longer prefix');
    const picked = (await t.call('get_workout', { id: LIFT, date: '2026-05-11' })).json as any;
    expect(picked.date).toBe('2026-05-11');
  });

  test('more than 100 intervals says how many were omitted', async () => {
    const r = (await t.call('get_workout', { id: RIDE })).json as any;
    expect(r.intervals).toMatchObject({ total: 105, returned: 100, truncated: true });
    expect(r.notes).toContain('Only the first 100 of 105 laps and segments are returned; 5 are omitted.');
  });
});

describe('unparseable timestamps', () => {
  test('formatLocal returns null instead of the input', () => {
    expect(formatLocal('<script>', 'UTC')).toBeNull();
    expect(formatLocal('yesterday evening', 'Europe/Berlin')).toBeNull();
  });

  test('summary timestamps become null with a warning in every tool', async () => {
    const day = (await t.call('get_day', { date: '2026-05-07' })).json as any;
    expect(day.latest_sample_at).toBeNull();
    expect(day.metrics.sleep.sleep_start.value).toBeNull();
    expect(day.warnings).toContain('2026-05-07: summary.json has 2 timestamps that are not ISO 8601; shown as null.');
    expect(JSON.stringify(day)).not.toContain('yesterday evening');

    const list = (await t.call('list_workouts', { start_date: '2026-05-10', end_date: '2026-05-10' })).json as any;
    expect(column(list, 'start')).toEqual([null]);
    expect(list.warnings).toContain('2026-05-10: summary.json has 1 timestamp that is not ISO 8601; shown as null.');
    const workout = await t.call('get_workout', { id: LIFT, date: '2026-05-10' });
    expect((workout.json as any).start).toBeNull();
    expect(workout.text).not.toContain('<script>');
    expect((workout.json as any).warnings.length).toBe(1);
  });

  test('sample timestamps become null with a warning', async () => {
    const r = (await t.call('get_samples', { category: 'heart_rate', date: '2026-05-12' })).json as any;
    expect(column(r, 'start')).toContain(null);
    expect(r.warnings).toContain('1 sample has timestamps that are not ISO 8601; their times are shown as null.');
    expect(JSON.stringify(r)).not.toContain('not a time');
  });
});

describe('interval samples in buckets', () => {
  test('a note when samples span an interval, none for instant samples', async () => {
    const steps = (await h.call('get_samples', { category: 'steps', date: '2026-05-06', bucket: '15min' })).json as any;
    expect(steps.notes).toContain('A sample that spans an interval is counted wholly in the bucket where it starts.');
    const hr = (await h.call('get_samples', { category: 'heart_rate', date: '2026-05-06', bucket: '15min' })).json as any;
    expect(hr.notes.join(' ')).not.toContain('spans an interval');
    const raw = (await h.call('get_samples', { category: 'steps', date: '2026-05-06' })).json as any;
    expect(raw.notes.join(' ')).not.toContain('spans an interval');
  });
});
