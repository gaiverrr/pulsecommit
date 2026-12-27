import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { CATALOG, SOURCE_TOTALS_MEANING } from '../src/schema/catalog.js';
import { schemaMarkdown } from '../src/schema/resource.js';
import { cell, column, connect, copyExport, editSummary, EXPORT_V1, type Harness, type Table, tempDir } from './helpers.js';

let h: Harness;

beforeAll(async () => {
  h = await connect(EXPORT_V1);
});

afterAll(async () => {
  await h.close();
});

function pretty(value: unknown): string {
  return `${JSON.stringify(value, null, 2)}\n`;
}

const RUN = '00000000-0000-4000-8000-0000000000A1';
const RIDE = '00000000-0000-4000-8000-0000000000B2';
const LIFT = '00000000-0000-4000-8000-0000000000C3';

describe('1.1 catalog', () => {
  test('new categories and keys carry units and aggregations', () => {
    expect(CATALOG.basal_energy?.keys.total).toEqual({ unit: 'kcal', type: 'number', aggregation: 'sum' });
    expect(CATALOG.time_in_daylight?.keys.total).toEqual({ unit: 'min', type: 'number', aggregation: 'sum' });
    expect(CATALOG.sleep_heart_rate?.wakeDated).toBe(true);
    expect(CATALOG.sleep_heart_rate?.keys.min).toEqual({ unit: 'bpm', type: 'number', aggregation: 'min' });
    expect(CATALOG.sleep_heart_rate?.keys.min_at?.type).toBe('timestamp');
    expect(CATALOG.body_composition?.keys.body_fat_percent).toEqual({ unit: '%', type: 'number', aggregation: 'mean' });
    expect(CATALOG.vo2_max?.keys.latest_value?.aggregation).toBe('last');
    expect(CATALOG.vo2_max?.keys.latest_age_days).toEqual({ unit: 'days', type: 'number', aggregation: 'last' });
    for (const category of ['resting_heart_rate', 'hrv_sdnn', 'body_mass']) {
      expect(CATALOG[category]?.keys.baseline_history_limited).toEqual({ unit: null, type: 'number', aggregation: 'max' });
      expect(CATALOG[category]?.keys.baseline_method?.type).toBe('string');
    }
    expect(CATALOG.vo2_max?.keys.latest_history_limited).toEqual({ unit: null, type: 'number', aggregation: 'max' });
    expect(CATALOG.body_mass?.keys.measured_at?.type).toBe('timestamp');
  });

  test('every metric key in the fixture export is in the catalog', async () => {
    const overview = (await h.call('get_overview')).json as any;
    expect(JSON.stringify(overview)).not.toContain('not in this server');
  });

  test('schema resource explains the new keys and stays under 6 KB', () => {
    const text = schemaMarkdown();
    expect(text.length).toBeLessThan(6000);
    expect(text).toContain('`vo2_max.value` for trends');
    expect(text).toContain("Pulse Commit's arithmetic");
    expect(text).toContain('`*_history_limited` is `1`');
    expect(text).toContain(SOURCE_TOTALS_MEANING);
    expect(text).toContain('| `{resting_heart_rate,hrv_sdnn,body_mass}.baseline_history_limited` | - | number | max |');
    expect(text).toContain('| `vo2_max.latest_value` | ml/kg·min | number | last |');
  });
});

describe('get_daily_metrics with 1.1 metrics', () => {
  test('golden week table with last, min, max and sum aggregations', async () => {
    const week = await h.call('get_daily_metrics', {
      metrics: [
        'basal_energy.total',
        'time_in_daylight.total',
        'sleep_heart_rate.min',
        'resting_heart_rate.baseline_bpm',
        'resting_heart_rate.baseline_history_limited',
        'vo2_max.latest_value',
        'vo2_max.latest_age_days',
        'body_composition.body_fat_percent',
      ],
      start_date: '2026-05-01',
      end_date: '2026-05-14',
      granularity: 'week',
    });
    await expect(pretty(week.json)).toMatchFileSnapshot(path.join('golden', 'daily-week-1-1.json'));
  });

  test('last takes the latest day in the bucket', async () => {
    const day = (await h.call('get_daily_metrics', { metrics: ['vo2_max.latest_age_days'], start_date: '2026-05-11', end_date: '2026-05-14' })).json as unknown as Table;
    const values = column(day, 'vo2_max.latest_age_days').filter((v) => v !== null);
    const week = (await h.call('get_daily_metrics', { metrics: ['vo2_max.latest_age_days'], start_date: '2026-05-11', end_date: '2026-05-14', granularity: 'week' })).json as unknown as Table;
    expect(cell(week, '2026-W20', 'vo2_max.latest_age_days')).toBe(values[values.length - 1]);
  });

  test('the limited-history flag is 1 or null', async () => {
    const day = (await h.call('get_daily_metrics', { metrics: ['body_mass.baseline_history_limited'], start_date: '2026-05-01', end_date: '2026-05-14' })).json as unknown as Table;
    const values = column(day, 'body_mass.baseline_history_limited');
    expect(values).toContain(1);
    expect(new Set(values.filter((v) => v !== null))).toEqual(new Set([1]));
  });
});

describe('get_day with 1.1 data', () => {
  test('source_totals table lists every source with unit and the meaning note', async () => {
    const r = (await h.call('get_day', { date: '2026-05-10' })).json as any;
    expect(r.source_totals.columns).toEqual(['category', 'source_name', 'source_bundle_id', 'total', 'unit', 'deduplicated']);
    const basal = r.source_totals.rows.filter((row: unknown[]) => row[0] === 'basal_energy');
    expect(basal).toHaveLength(2);
    expect(basal[0].slice(4)).toEqual(['kcal', false]);
    expect(r.source_totals.notes[0]).toBe(SOURCE_TOTALS_MEANING);
  });

  test('source_totals is null when the day has none and reports omitted sources', async () => {
    const dir = await copyExport(await tempDir());
    await editSummary(path.join(dir, '2026-05-10'), (s) => {
      delete s.source_totals;
    });
    await editSummary(path.join(dir, '2026-05-11'), (s) => {
      (s.source_totals as any).active_energy.omitted_sources = 3;
    });
    const local = await connect(dir);
    expect(((await local.call('get_day', { date: '2026-05-10' })).json as any).source_totals).toBeNull();
    const withOmitted = (await local.call('get_day', { date: '2026-05-11' })).json as any;
    expect(withOmitted.source_totals.notes).toContain('active_energy: 3 more sources were not exported.');
    await local.close();
  });

  test('workout table has source_name and moving_min', async () => {
    const r = (await h.call('get_day', { date: '2026-05-06' })).json as any;
    expect(cell(r.workouts as Table, RIDE, 'source_name')).toBe('Fixture Ride App');
    expect(cell(r.workouts as Table, RIDE, 'moving_min')).toBe(55);
  });
});

describe('workouts with 1.1 fields', () => {
  test('list_workouts adds source_name and moving_min', async () => {
    const r = (await h.call('list_workouts', { start_date: '2026-05-01', end_date: '2026-05-14' })).json as any as Table;
    const ids = column(r, 'id');
    const source = column(r, 'source_name');
    const moving = column(r, 'moving_min');
    expect(source[ids.indexOf(RIDE)]).toBe('Fixture Ride App');
    expect(moving[ids.indexOf(RIDE)]).toBe(55);
    expect(moving[ids.indexOf(RUN)]).toBeNull();
  });

  test('get_workout returns source, elapsed, moving, heart-rate method, effort and recovery', async () => {
    const ride = (await h.call('get_workout', { id: RIDE })).json as any;
    expect(ride.source).toEqual({ name: 'Fixture Ride App', bundle_id: 'app.pulsecommit.fixture.rideapp' });
    expect(ride.elapsed).toEqual({ value: 3600, unit: 's' });
    expect(ride.moving).toEqual({ value: 3300, unit: 's', method: 'workout_events' });
    expect(ride.heart_rate).toMatchObject({ method: 'samples_in_window', sample_count: 120 });
    expect(ride.effort).toEqual({ score: 5, kind: 'estimated' });
    expect(ride.heart_rate_recovery_one_minute_bpm).toBeNull();
    expect(ride.notes.join(' ')).toContain('readings recorded during the workout window');

    const run = (await h.call('get_workout', { id: RUN })).json as any;
    expect(run.moving).toBeNull();
    expect(run.heart_rate.method).toBe('workout_statistics');
    expect(run.effort).toEqual({ score: 6.5, kind: 'rated' });
    expect(run.heart_rate_recovery_one_minute_bpm).toBe(24);

    const lift = (await h.call('get_workout', { id: LIFT })).json as any;
    expect(lift.effort).toBeNull();
  });

  test('an older summary without the new fields returns nulls', async () => {
    const dir = await copyExport(await tempDir());
    await editSummary(path.join(dir, '2026-05-06'), (s) => {
      for (const w of s.workouts as Record<string, unknown>[]) {
        for (const key of ['source_name', 'source_bundle_id', 'elapsed_seconds', 'moving_seconds', 'moving_time_method', 'heart_rate_method', 'heart_rate_sample_count', 'effort_score', 'effort_score_kind']) {
          delete w[key];
        }
      }
    });
    const local = await connect(dir);
    const ride = (await local.call('get_workout', { id: RIDE })).json as any;
    expect(ride.source).toBeNull();
    expect(ride.elapsed).toBeNull();
    expect(ride.moving).toBeNull();
    expect(ride.effort).toBeNull();
    expect(ride.heart_rate).toMatchObject({ method: null, sample_count: null });
    await local.close();
  });
});

describe('get_samples with 1.1 categories', () => {
  test('basal energy is additive in kcal and body composition keeps per-row units', async () => {
    const basal = (await h.call('get_samples', { category: 'basal_energy', date: '2026-05-10', bucket: 'hour' })).json as any;
    expect(basal.unit).toBe('kcal');
    const body = (await h.call('get_samples', { category: 'body_composition', date: '2026-05-14' })).json as any;
    expect(JSON.stringify(body)).toContain('fraction');
    expect(JSON.stringify(body)).toContain('"kg"');
  });
});
