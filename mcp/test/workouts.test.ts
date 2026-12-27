import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { WORKOUT_TYPES } from '../src/schema/catalog.js';
import { column, connect, copyExport, editSummary, errorCode, EXPORT_V1, type Harness, MCP_ROOT, STALE_V1, type Table, tempDir } from './helpers.js';

const RUN = '00000000-0000-4000-8000-0000000000A1';
const RIDE = '00000000-0000-4000-8000-0000000000B2';
const LIFT = '00000000-0000-4000-8000-0000000000C3';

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

const FULL = { start_date: '2026-05-01', end_date: '2026-05-14' };

describe('list_workouts', () => {
  test('golden', async () => {
    const r = await h.call('list_workouts', FULL);
    expect(r.isError).toBe(false);
    await expect(pretty(r.json)).toMatchFileSnapshot(golden('list-workouts'));
  });

  test('newest first, full ids, units and null for a missing distance', async () => {
    const r = (await h.call('list_workouts', FULL)).json as any;
    expect(column(r, 'id')).toEqual([LIFT, RIDE, RUN]);
    expect(column(r, 'date')).toEqual(['2026-05-10', '2026-05-06', '2026-05-03']);
    expect(r.units[r.columns.indexOf('avg_hr')]).toBe('bpm');
    expect(r.rows[0][r.columns.indexOf('distance_km')]).toBeNull();
    expect(r.rows[0][r.columns.indexOf('pace_s_per_km')]).toBeNull();
    expect(r.coverage.partial_days).toEqual([['2026-05-14', '2026-05-14']]);
    expect(r.coverage.days_partial).toBe(1);
    expect(r).toMatchObject({ total: 3, returned: 3, truncated: false, next_offset: null });
  });

  test('paging returns each workout exactly once and totals cover the whole range', async () => {
    const first = (await h.call('list_workouts', FULL)).json as any;
    const seen: unknown[] = [];
    let offset: number | null = 0;
    let pages = 0;
    while (offset !== null) {
      const r = (await h.call('list_workouts', { ...FULL, limit: 1, offset })).json as any;
      expect(r.total).toBe(3);
      expect(r.returned).toBe(1);
      expect(r.totals_by_type).toEqual(first.totals_by_type);
      seen.push(...column(r, 'id'));
      offset = r.next_offset;
      expect(r.truncated).toBe(offset !== null);
      pages += 1;
    }
    expect(pages).toBe(3);
    expect(seen).toEqual(column(first, 'id'));
    expect(new Set(seen).size).toBe(3);
    const beyond = (await h.call('list_workouts', { ...FULL, offset: 10 })).json as any;
    expect(beyond).toMatchObject({ rows: [], total: 3, returned: 0, truncated: false, next_offset: null });
  });

  test('type filter, a known type with no workouts and an unknown type', async () => {
    const runs = (await h.call('list_workouts', { ...FULL, type: 'outdoor_run' })).json as any;
    expect(column(runs, 'id')).toEqual([RUN]);
    expect(runs.totals_by_type.rows).toEqual([['outdoor_run', 1, 38, 6.2, 410]]);
    const yoga = await h.call('list_workouts', { ...FULL, type: 'yoga' });
    expect(yoga.isError).toBe(false);
    expect((yoga.json as any).total).toBe(0);
    const unknown = await h.call('list_workouts', { ...FULL, type: 'kitesurfing' });
    expect(errorCode(unknown)).toBe('unknown_workout_type');
    expect((unknown.json.error as any).hint).toBe('Types in this export: indoor_cycling, outdoor_run, traditional_strength_training.');
  });

  test('a basketball workout is listed and filterable, and a type the catalog does not know still filters', async () => {
    const dir = await copyExport(await tempDir());
    const HOOPS = '00000000-0000-4000-8000-0000000000D4';
    const FUTURE = '00000000-0000-4000-8000-0000000000E5';
    await editSummary(path.join(dir, '2026-05-07'), (s) => {
      (s.workouts as unknown[]).push(
        { id: HOOPS, type: 'basketball', start_date: '2026-05-07T17:00:00Z', end_date: '2026-05-07T18:00:00Z', duration_minutes: 60 },
        { id: FUTURE, type: 'future_sport', start_date: '2026-05-07T19:00:00Z', end_date: '2026-05-07T19:30:00Z', duration_minutes: 30 },
      );
    });
    const local = await connect(dir);
    const all = (await local.call('list_workouts', FULL)).json as any;
    expect(column(all, 'id')).toEqual([LIFT, FUTURE, HOOPS, RIDE, RUN]);
    expect(column(all, 'type')).toContain('basketball');
    const hoops = await local.call('list_workouts', { ...FULL, type: 'basketball' });
    expect(hoops.isError).toBe(false);
    expect(column(hoops.json as any, 'id')).toEqual([HOOPS]);
    expect((hoops.json as any).totals_by_type.rows).toEqual([['basketball', 1, 60, null, null]]);
    const future = await local.call('list_workouts', { ...FULL, type: 'future_sport' });
    expect(future.isError).toBe(false);
    expect(column(future.json as any, 'id')).toEqual([FUTURE]);
    const pickleball = await local.call('list_workouts', { ...FULL, type: 'pickleball' });
    expect(pickleball.isError).toBe(false);
    expect((pickleball.json as any).total).toBe(0);
    await local.close();
    await fs.rm(dir, { recursive: true, force: true });
  });

  test('the catalog lists every type the app exports', async () => {
    const swift = await fs.readFile(
      path.join(MCP_ROOT, '..', 'Packages/HealthCore/Sources/HealthCore/DTOs/WorkoutDTO.swift'),
      'utf8',
    );
    const block = swift.slice(swift.indexOf('enum WorkoutType'), swift.indexOf('init(from decoder'));
    const raws = [...block.matchAll(/case \w+ = "([a-z_]+)"/g)].map((m) => m[1]);
    expect(raws.length).toBe(83);
    expect([...WORKOUT_TYPES].sort()).toEqual([...raws].sort());
  });

  test('date rules follow get_daily_metrics', async () => {
    const lookBack = (await h.call('list_workouts', { days: 7 })).json as any;
    expect(lookBack.range).toEqual({ start: '2026-05-08', end: '2026-05-14', days: 7 });
    expect(column(lookBack, 'id')).toEqual([LIFT]);
    const both = (await h.call('list_workouts', { ...FULL, days: 2 })).json as any;
    expect(both.notes).toContain('days was ignored because start_date and end_date were both given.');
    const reversed = await h.call('list_workouts', { start_date: '2026-05-10', end_date: '2026-05-01' });
    expect(errorCode(reversed)).toBe('invalid_date');
    const huge = await h.call('list_workouts', { start_date: '2000-01-01', end_date: '2026-05-14' });
    expect(errorCode(huge)).toBe('range_too_large');
  });

  test('workouts without start_date are ordered by date, then start, then id', async () => {
    const dir = await copyExport(await tempDir());
    const id = (n: number) => `00000000-0000-4000-8000-00000000000${n}`;
    const added: Record<string, Record<string, unknown>[]> = {
      '2026-05-13': [{ id: id(1), start_date: '2026-05-13T06:00:00Z' }],
      '2026-05-12': [{ id: id(5) }, { id: id(9), start_date: '2026-05-12T06:00:00Z' }],
      '2026-05-11': [{ id: id(7) }, { id: id(6) }],
      '2026-05-05': [{ id: id(3) }],
      '2026-05-02': [{ id: id(2) }],
    };
    for (const [date, workouts] of Object.entries(added)) {
      await editSummary(path.join(dir, date), (s) => {
        (s.workouts as unknown[]).push(...workouts.map((w) => ({ ...w, type: 'outdoor_run', duration_minutes: 30 })));
      });
    }
    for (const date of ['2026-05-03', '2026-05-06', '2026-05-10']) {
      await editSummary(path.join(dir, date), (s) => {
        for (const workout of s.workouts as Record<string, unknown>[]) delete workout.start_date;
      });
    }
    const local = await connect(dir);
    const r = (await local.call('list_workouts', FULL)).json as any;
    expect(column(r, 'id')).toEqual([id(1), id(9), id(5), id(6), id(7), LIFT, RIDE, id(3), RUN, id(2)]);
    expect(column(r, 'date')).toEqual([
      '2026-05-13',
      '2026-05-12',
      '2026-05-12',
      '2026-05-11',
      '2026-05-11',
      '2026-05-10',
      '2026-05-06',
      '2026-05-05',
      '2026-05-03',
      '2026-05-02',
    ]);
    await local.close();
    await fs.rm(dir, { recursive: true, force: true });
  });

  test('a stale workout file whose id is not in the summary is ignored', async () => {
    const stale = await connect(STALE_V1);
    const r = (await stale.call('list_workouts', { start_date: '2026-05-09', end_date: '2026-05-09' })).json as any;
    expect(r.total).toBe(0);
    const byId = await stale.call('get_workout', { id: '00000000-0000-4000-8000-0000000000FF' });
    expect(errorCode(byId)).toBe('workout_not_found');
    await stale.close();
  });
});

describe('get_workout', () => {
  test('golden for the three fixture workouts', async () => {
    for (const [name, id] of [['ride', RIDE], ['run', RUN], ['lift', LIFT]] as const) {
      const r = await h.call('get_workout', { id });
      expect(r.isError).toBe(false);
      await expect(pretty(r.json)).toMatchFileSnapshot(golden(`workout-${name}`));
    }
  });

  test('zones line up with the lower bounds and every number carries a unit', async () => {
    const r = (await h.call('get_workout', { id: RIDE })).json as any;
    expect(r.heart_rate_zones.rows).toEqual([
      [1, null, 110, 360],
      [2, 110, 130, 1080],
      [3, 130, 150, 1080],
      [4, 150, 170, 1080],
      [5, 170, null, 0],
    ]);
    expect(r.heart_rate_zones.units).toEqual([null, 'bpm', 'bpm', 's']);
    expect(r.duration).toEqual({ value: 3600, unit: 's' });
    expect(r.distance).toEqual({ value: 24500, unit: 'm' });
    expect(r.average_speed).toEqual({ value: 24.5, unit: 'km/h' });
    expect(r.average_pace).toBeNull();
    expect(r.intervals.rows).toEqual([
      ['segment', '2026-05-06T17:00:00+02:00', '2026-05-06T17:30:00+02:00', 1800],
      ['segment', '2026-05-06T17:30:00+02:00', '2026-05-06T18:00:00+02:00', 1800],
    ]);
    expect(r.partial).toBe(false);
  });

  test('the run has a route flag and laps but no route field', async () => {
    const r = (await h.call('get_workout', { id: RUN })).json as any;
    expect(r.has_route).toBe(true);
    expect(r).not.toHaveProperty('route');
    expect(r.intervals).toMatchObject({ total: 6, returned: 6, truncated: false });
    expect(r.notes.join(' ')).toContain('route coordinates are not available');
    const noIntervals = (await h.call('get_workout', { id: RUN, include_intervals: false })).json as any;
    expect(noIntervals.intervals).toBeNull();
  });

  test('full id, lowercase id and date hint', async () => {
    expect(((await h.call('get_workout', { id: LIFT.toLowerCase() })).json as any).id).toBe(LIFT);
    const hinted = (await h.call('get_workout', { id: LIFT, date: '2026-05-10' })).json as any;
    expect(hinted.notes).toEqual(['No laps or segments were recorded for this workout.']);
    const wrongHint = (await h.call('get_workout', { id: LIFT, date: '2026-05-03' })).json as any;
    expect(wrongHint.id).toBe(LIFT);
    expect(wrongHint.notes).toContain('No workout with this id on 2026-05-03; all days were searched.');
  });

  test('an 8-character prefix shared by every fixture id is ambiguous and lists candidates', async () => {
    const r = await h.call('get_workout', { id: '00000000' });
    expect(errorCode(r)).toBe('workout_not_found');
    const hint = (r.json.error as any).hint as string;
    for (const id of [RUN, RIDE, LIFT]) expect(hint).toContain(id);
    const longer = (await h.call('get_workout', { id: '00000000-0000-4000-8000-0000000000B' })).json as any;
    expect(longer.id).toBe(RIDE);
  });

  test('a unique 8-character prefix resolves', async () => {
    const dir = await copyExport(await tempDir());
    await editSummary(path.join(dir, '2026-05-06'), (s) => {
      (s.workouts as { id: string }[])[0]!.id = 'B9E9A3ED-1111-4000-8000-000000000001';
    });
    const t = await connect(dir);
    const r = (await t.call('get_workout', { id: 'b9e9a3ed' })).json as any;
    expect(r.id).toBe('B9E9A3ED-1111-4000-8000-000000000001');
    expect(r.date).toBe('2026-05-06');
    await t.close();
    await fs.rm(dir, { recursive: true, force: true });
  });

  test('short, malformed and unknown ids return workout_not_found', async () => {
    for (const id of ['0000000', '../2026-05-03', 'ZZZZZZZZ', '00000000-0000-4000-8000-0000000000A1X']) {
      const r = await h.call('get_workout', { id });
      expect(errorCode(r)).toBe('workout_not_found');
    }
  });

  test('a list_workouts row has the same values as get_workout', async () => {
    const list = (await h.call('list_workouts', FULL)).json as unknown as Table;
    const run = list.rows.find((row) => row[1] === RUN)!;
    const detail = (await h.call('get_workout', { id: RUN })).json as any;
    expect(run[list.columns.indexOf('start')]).toBe(detail.start);
    expect(run[list.columns.indexOf('avg_hr')]).toBe(detail.heart_rate.avg);
    expect(run[list.columns.indexOf('pace_s_per_km')]).toBe(detail.average_pace.value);
  });
});
