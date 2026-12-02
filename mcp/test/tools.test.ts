import { readFileSync } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { cell, column, connect, EXPORT_V1, type Harness, STALE_V1, type Table } from './helpers.js';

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

function summary(date: string): Record<string, unknown> {
  return JSON.parse(readFileSync(path.join(EXPORT_V1, date, 'summary.json'), 'utf8')) as Record<string, unknown>;
}

describe('get_overview', () => {
  test('golden', async () => {
    const r = await h.call('get_overview');
    expect(r.isError).toBe(false);
    await expect(pretty(r.json)).toMatchFileSnapshot(golden('overview'));
  });

  test('span, gap, timezones, partial latest and sample categories', async () => {
    const r = (await h.call('get_overview')).json as Record<string, any>;
    expect(r.days).toEqual({ first: '2026-05-01', last: '2026-05-14', count: 13, missing_in_span: 1 });
    expect(r.latest).toMatchObject({ date: '2026-05-14', partial: true, generated_at: '2026-05-14T18:30:00+02:00' });
    expect(r.timezones).toEqual(['Europe/Berlin', 'America/New_York']);
    expect(r.sample_categories).not.toContain('workouts');
    expect(r.workouts).toEqual({ count: 3, by_type: { indoor_cycling: 1, outdoor_run: 1, traditional_strength_training: 1 } });
    expect(r).not.toHaveProperty('routes');
    const rows = (r.metrics as Table).rows;
    expect(rows.find((row) => row[0] === 'heart_rate.avg')?.[1]).toBe('bpm');
    expect(rows.find((row) => row[0] === 'respiratory_rate.sleep_avg')?.[1]).toBe('breaths/min');
    expect(rows.find((row) => row[0] === 'sleep.sleep_start')?.slice(1, 3)).toEqual([null, 'timestamp']);
  });
});

describe('get_day', () => {
  test('golden for a workout day, the partial day and markdown', async () => {
    const workoutDay = await h.call('get_day', { date: '2026-05-06' });
    await expect(pretty(workoutDay.json)).toMatchFileSnapshot(golden('day-2026-05-06'));
    const partialDay = await h.call('get_day', { date: '2026-05-14' });
    await expect(pretty(partialDay.json)).toMatchFileSnapshot(golden('day-2026-05-14'));
    const markdown = await h.call('get_day', { date: '2026-05-06', format: 'markdown' });
    await expect(pretty(markdown.json)).toMatchFileSnapshot(golden('day-2026-05-06-markdown'));
  });

  test('defaults to the latest day and flags it partial', async () => {
    const r = (await h.call('get_day')).json as Record<string, any>;
    expect(r.date).toBe('2026-05-14');
    expect(r.partial).toBe(true);
    expect(r.metrics.steps.total).toEqual({ value: (summary('2026-05-14').metrics as any).steps.total, unit: 'count' });
  });

  test('2026-05-11 exported at 00:10 local next day is not partial', async () => {
    const r = (await h.call('get_day', { date: '2026-05-11' })).json as Record<string, any>;
    expect(r.partial).toBe(false);
  });

  test('units are keyed by category and timestamps carry the day offset', async () => {
    const r = (await h.call('get_day', { date: '2026-05-12' })).json as Record<string, any>;
    expect(r.timezone).toBe('America/New_York');
    expect(r.metrics.heart_rate.avg.unit).toBe('bpm');
    expect(r.metrics.respiratory_rate.sleep_avg.unit).toBe('breaths/min');
    expect(r.metrics.sleep.sleep_start.value).toMatch(/-04:00$/);
    expect(r.generated_at).toBe('2026-05-13T01:00:00-04:00');
  });

  test('workout rows come from summary.json with full ids', async () => {
    const r = (await h.call('get_day', { date: '2026-05-03' })).json as Record<string, any>;
    const workouts = r.workouts as Table;
    expect(workouts.rows).toHaveLength(1);
    const id = (summary('2026-05-03').workouts as { id: string }[])[0]?.id;
    expect(column(workouts, 'id')).toEqual([id]);
    expect(column(workouts, 'has_route')).toEqual([true]);
    expect(r.sample_files).not.toContain('workouts');
  });

  test('state of mind entries carry local time and labels', async () => {
    const r = (await h.call('get_day', { date: '2026-05-05' })).json as Record<string, any>;
    expect(r.state_of_mind).toEqual([{ time: '2026-05-05T21:00:00+02:00', valence: 0.45, unit: 'valence', labels: ['label_3', 'label_12'] }]);
  });

  test('no result contains a coordinate', async () => {
    for (const date of ['2026-05-03', '2026-05-06', '2026-05-10']) {
      const r = await h.call('get_day', { date });
      expect(r.text).not.toMatch(/"lat"|"lon"|trkpt/);
    }
  });
});

describe('get_daily_metrics', () => {
  test('golden day and week tables', async () => {
    const day = await h.call('get_daily_metrics', {
      metrics: ['steps.total', 'sleep.duration_minutes', 'sleep.sleep_start', 'vo2_max.value'],
      start_date: '2026-05-01',
      end_date: '2026-05-14',
    });
    await expect(pretty(day.json)).toMatchFileSnapshot(golden('daily-day'));
    const week = await h.call('get_daily_metrics', {
      metrics: ['steps.total', 'heart_rate.avg', 'nutrition.protein_g'],
      start_date: '2026-05-01',
      end_date: '2026-05-14',
      granularity: 'week',
    });
    await expect(pretty(week.json)).toMatchFileSnapshot(golden('daily-week'));
  });

  test('one row per calendar day with a null row for the gap', async () => {
    const r = (await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-01', end_date: '2026-05-14' })).json as any;
    const table = r as Table;
    expect(table.rows).toHaveLength(14);
    expect(column(table, 'date')[7]).toBe('2026-05-08');
    expect(cell(table, '2026-05-08', 'steps.total')).toBeNull();
    expect(cell(table, '2026-05-08', 'partial')).toBeNull();
    expect(cell(table, '2026-05-14', 'partial')).toBe(true);
    expect(r.coverage.missing_days).toEqual([['2026-05-08', '2026-05-08']]);
    expect(r.coverage.days_missing).toBe(1);
    expect(r.coverage.days_expected).toBe(14);
    expect(r.coverage.days_exported).toBe(13);
    expect(r.units).toEqual([null, 'count', null]);
  });

  test('unavailable category is null and listed, not zero', async () => {
    const r = (await h.call('get_daily_metrics', { metrics: ['vo2_max.value', 'state_of_mind.count'], start_date: '2026-05-01', end_date: '2026-05-14' })).json as any;
    expect(cell(r, '2026-05-09', 'vo2_max.value')).toBeNull();
    expect(r.coverage.unavailable).toEqual({ vo2_max: [['2026-05-09', '2026-05-09']], state_of_mind: [['2026-05-09', '2026-05-09']] });
  });

  test('a night with no sleep is null but not unavailable', async () => {
    const r = (await h.call('get_daily_metrics', { metrics: ['sleep.duration_minutes'], start_date: '2026-05-12', end_date: '2026-05-14' })).json as any;
    expect(cell(r, '2026-05-13', 'sleep.duration_minutes')).toBeNull();
    expect(r.coverage.unavailable).toEqual({});
    expect(r.notes.join(' ')).toContain('does not tell these apart');
    expect(r.notes.join(' ')).toContain('wake time');
  });

  test('partial day counts in stats by default and is excluded with exclude_partial', async () => {
    const steps = (date: string) => (summary(date).metrics as any).steps.total as number;
    const dates = ['2026-05-12', '2026-05-13', '2026-05-14'];
    const included = (await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: dates[0], end_date: dates[2] })).json as any;
    const excluded = (await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: dates[0], end_date: dates[2], exclude_partial: true })).json as any;
    const statsRow = (r: any) => r.stats.rows[0] as unknown[];
    expect(statsRow(included)[3]).toBe(3);
    expect(statsRow(included)[7]).toBe(dates.map(steps).reduce((a, b) => a + b, 0));
    expect(statsRow(excluded)[3]).toBe(2);
    expect(statsRow(excluded)[7]).toBe(steps('2026-05-12') + steps('2026-05-13'));
    expect(cell(excluded, '2026-05-14', 'steps.total')).toBe(steps('2026-05-14'));
    expect(included.coverage.partial_days).toEqual([['2026-05-14', '2026-05-14']]);
    expect(included.coverage.days_partial).toBe(1);
  });

  test('week and month buckets sum additive metrics, average the rest, and count days_present', async () => {
    const metric = (date: string, category: string, key: string) => ((summary(date).metrics as any)[category]?.[key] as number | undefined);
    const week19 = ['2026-05-04', '2026-05-05', '2026-05-06', '2026-05-07', '2026-05-09', '2026-05-10'];
    const r = (await h.call('get_daily_metrics', { metrics: ['steps.total', 'heart_rate.avg', 'body_mass.value'], start_date: '2026-05-01', end_date: '2026-05-14', granularity: 'week' })).json as any;
    expect(column(r, 'period')).toEqual(['2026-W18', '2026-W19', '2026-W20']);
    expect(cell(r, '2026-W19', 'start')).toBe('2026-05-04');
    expect(cell(r, '2026-W19', 'end')).toBe('2026-05-10');
    expect(cell(r, '2026-W19', 'steps.total')).toBe(week19.map((d) => metric(d, 'steps', 'total') as number).reduce((a, b) => a + b, 0));
    const hr = week19.map((d) => metric(d, 'heart_rate', 'avg') as number);
    expect(cell(r, '2026-W19', 'heart_rate.avg')).toBeCloseTo(hr.reduce((a, b) => a + b, 0) / hr.length, 2);
    expect(cell(r, '2026-W19', 'steps.total.days_present')).toBe(6);
    const bodyMass = week19.filter((d) => metric(d, 'body_mass', 'value') !== undefined);
    expect(cell(r, '2026-W19', 'body_mass.value.days_present')).toBe(bodyMass.length);
    expect(cell(r, '2026-W20', 'partial_days')).toBe(1);

    const month = (await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-01', end_date: '2026-05-14', granularity: 'month' })).json as any;
    expect(month.rows).toEqual([['2026-05', '2026-05-01', '2026-05-14', month.stats.rows[0][7], 13, 1]]);
  });

  test('sleep start returns local HH:MM per day and no stats', async () => {
    const r = (await h.call('get_daily_metrics', { metrics: ['sleep.sleep_start'], start_date: '2026-05-11', end_date: '2026-05-13' })).json as any;
    expect(column(r, 'sleep.sleep_start')).toEqual([expect.stringMatching(/^\d{2}:\d{2}$/), expect.stringMatching(/^\d{2}:\d{2}$/), null]);
    expect(r.stats.rows).toEqual([]);
  });

  test('date rules: latest, look-back, start-only and the days note', async () => {
    const lookBack = (await h.call('get_daily_metrics', { metrics: ['steps.total'], days: 7 })).json as any;
    expect(lookBack.range).toEqual({ start: '2026-05-08', end: '2026-05-14', days: 7 });
    const latest = (await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-10', end_date: 'latest' })).json as any;
    expect(latest.range).toEqual({ start: '2026-05-10', end: '2026-05-14', days: 5 });
    const startOnly = (await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-02', days: 3 })).json as any;
    expect(startOnly.range).toEqual({ start: '2026-05-02', end: '2026-05-04', days: 3 });
    const all = (await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-01', end_date: '2026-05-03', days: 30 })).json as any;
    expect(all.range.days).toBe(3);
    expect(all.notes).toContain('days was ignored because start_date and end_date were both given.');
    const defaults = (await h.call('get_daily_metrics', { metrics: ['steps.total'] })).json as any;
    expect(defaults.range).toEqual({ start: '2026-04-15', end: '2026-05-14', days: 30 });
    expect(defaults.coverage.missing_days).toEqual([['2026-04-15', '2026-04-30'], ['2026-05-08', '2026-05-08']]);
    expect(defaults.coverage.days_missing).toBe(17);
  });

  test('whole-history month range fits the budget and reports missing days as ranges', async () => {
    const r = await h.call('get_daily_metrics', { metrics: ['steps.total'], days: 3660, granularity: 'month' });
    expect(r.isError).toBe(false);
    const json = r.json as any;
    expect(json.range).toEqual({ start: '2016-05-07', end: '2026-05-14', days: 3660 });
    expect(json.coverage.missing_days).toEqual([['2016-05-07', '2026-04-30'], ['2026-05-08', '2026-05-08']]);
    expect(json.coverage.days_missing).toBe(3647);
    expect(json.coverage.days_exported).toBe(13);
    expect(json.coverage.partial_days).toEqual([['2026-05-14', '2026-05-14']]);
  });

  test('result_too_large hint does not repeat the granularity already used', async () => {
    const small = await connect(EXPORT_V1, { maxResultChars: 500 });
    const hint = async (granularity: string) => {
      const r = await small.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-01', end_date: '2026-05-14', granularity });
      expect(r.isError).toBe(true);
      return (r.json.error as { hint: string }).hint;
    };
    expect(await hint('day')).toContain('"week" or "month"');
    expect(await hint('week')).toContain('"month"');
    expect(await hint('week')).not.toContain('"week"');
    expect(await hint('month')).not.toContain('granularity');
    await small.close();
  });
});

describe('stale files', () => {
  test('a sample file for an unavailable category and stale workout files are ignored', async () => {
    const stale = await connect(STALE_V1);
    const day = (await stale.call('get_day', { date: '2026-05-09' })).json as any;
    expect(day.sample_files).not.toContain('vo2_max');
    expect(day.workouts.rows).toEqual([]);
    expect(day.unavailable_categories).toEqual(['vo2_max', 'state_of_mind']);
    const overview = (await stale.call('get_overview')).json as any;
    expect(overview.sample_categories).not.toContain('vo2_max');
    expect(overview.workouts.count).toBe(0);
    await stale.close();
  });
});
