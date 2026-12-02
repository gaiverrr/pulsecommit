import { execFileSync } from 'node:child_process';
import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { GitHubSource } from '../src/sources/github.js';
import { LocalSource } from '../src/sources/local.js';
import { MAX_WORKOUT_FILE_BYTES } from '../src/sources/source.js';
import { column, connect, connectSource, copyExport, editSummary, errorCode, EXPORT_V1, type Harness, tempDir } from './helpers.js';
import { FAKE_REPO, FAKE_TOKEN, fakeGitHub } from './githubFake.js';

const RUN = '00000000-0000-4000-8000-0000000000A1';
const RIDE = '00000000-0000-4000-8000-0000000000B2';
const LIFT = '00000000-0000-4000-8000-0000000000C3';
const EXTRA_1 = '00000000-0000-4000-8000-0000000000D1';
const EXTRA_2 = '00000000-0000-4000-8000-0000000000D2';
const FULL = { start_date: '2026-05-01', end_date: '2026-05-14' };
const RUN_FILE = `${RUN}-outdoor-run.json`;
const MARKERS = ['12.3456789', '98.7654321', 'Fixture Watch Marker', 'polyline_marker', '"lat"', '"lon"', 'latitude', 'longitude', '"coordinates"', '"route"', 'polyline'];

const dirs: string[] = [];

function hasMkfifo(): boolean {
  if (process.platform === 'win32') return false;
  try {
    execFileSync('which', ['mkfifo'], { stdio: 'ignore' });
    return true;
  } catch {
    return false;
  }
}

async function stripTimes(root: string): Promise<void> {
  for (const date of ['2026-05-03', '2026-05-06', '2026-05-10']) {
    await editSummary(path.join(root, date), (summary) => {
      for (const w of summary.workouts as Record<string, unknown>[]) {
        delete w.start_date;
        delete w.end_date;
        delete w.duration_seconds;
      }
    });
  }
}

async function oldExport(): Promise<string> {
  const root = await copyExport(path.join(await tempDir(), 'export'));
  dirs.push(path.dirname(root));
  await stripTimes(root);
  return root;
}

async function writeWorkout(root: string, date: string, file: string, content: unknown): Promise<void> {
  await fs.writeFile(path.join(root, date, 'workouts', file), typeof content === 'string' ? content : JSON.stringify(content, null, 2));
}

function github(root: string, options: { omitSizes?: boolean; truncated?: boolean } = {}) {
  const fake = fakeGitHub(root, options);
  return { fake, source: new GitHubSource({ repo: FAKE_REPO, token: FAKE_TOKEN, fetch: fake.fetch }) };
}

function runStart(table: any): unknown {
  return table.rows.find((r: unknown[]) => r[table.columns.indexOf('id')] === RUN)[table.columns.indexOf('start')];
}

let original: Harness;

beforeAll(async () => {
  original = await connect(EXPORT_V1);
});

afterAll(async () => {
  await original.close();
  for (const dir of dirs) await fs.rm(dir, { recursive: true, force: true });
});

describe('workout start from workouts/*.json when summary.json has none', () => {
  test('list_workouts, get_workout and get_day fill start, end and duration from the file', async () => {
    const root = await oldExport();
    const h = await connect(root);
    const expected = (await original.call('list_workouts', FULL)).json as any;
    const list = (await h.call('list_workouts', FULL)).json as any;
    expect(column(list, 'start')).toEqual(column(expected, 'start'));
    expect(column(list, 'start').every((s) => typeof s === 'string')).toBe(true);
    expect(list.warnings).toEqual(expected.warnings);

    for (const id of [RUN, RIDE, LIFT]) {
      const want = (await original.call('get_workout', { id })).json as any;
      const got = (await h.call('get_workout', { id })).json as any;
      expect(got.start).toBe(want.start);
      expect(got.end).toBe(want.end);
      expect(got.duration).toEqual(want.duration);
      expect(got.notes.some((n: string) => n.includes(`/workouts/${id}-`))).toBe(true);
    }

    const day = (await h.call('get_day', { date: '2026-05-03' })).json as any;
    const wantDay = (await original.call('get_day', { date: '2026-05-03' })).json as any;
    expect(day.workouts).toEqual(wantDay.workouts);
    expect(day.notes.some((n: string) => n.includes('workouts/*.json'))).toBe(true);
    await h.close();
  });

  test('a summary start wins over the file', async () => {
    const root = await copyExport(path.join(await tempDir(), 'export'));
    dirs.push(path.dirname(root));
    await writeWorkout(root, '2026-05-03', RUN_FILE, { id: RUN, start_date: '2026-05-03T01:00:00Z', end_date: '2026-05-03T02:00:00Z', duration_seconds: 1 });
    const h = await connect(root);
    const got = (await h.call('get_workout', { id: RUN })).json as any;
    const want = (await original.call('get_workout', { id: RUN })).json as any;
    expect(got).toEqual(want);
    await h.close();
  });

  test('only start_date, end_date and duration_seconds are taken from the file', async () => {
    const root = await oldExport();
    await writeWorkout(root, '2026-05-03', RUN_FILE, {
      id: RUN,
      type: 'outdoor_run',
      start_date: '2026-05-03T05:30:00Z',
      end_date: '2026-05-03T06:08:00Z',
      duration_seconds: 2280,
      avg_hr: 999,
      device: 'Fixture Watch Marker',
      route: [{ lat: 12.3456789, lon: 98.7654321 }],
      latitude: 12.3456789,
      longitude: 98.7654321,
      coordinates: [[98.7654321, 12.3456789]],
      polyline: 'polyline_marker',
    });
    const h = await connect(root);
    const texts = [
      (await h.call('get_workout', { id: RUN, include_intervals: true })).text,
      (await h.call('list_workouts', FULL)).text,
      (await h.call('get_day', { date: '2026-05-03' })).text,
    ];
    for (const text of texts) for (const marker of [...MARKERS, '999']) expect(text).not.toContain(marker);
    const w = (await h.call('get_workout', { id: RUN })).json as any;
    expect(w.start).toBe('2026-05-03T07:30:00+02:00');
    expect(w.heart_rate.avg).toBe(152);
    await h.close();
  });

  test('oversized, malformed and mismatched files leave start null with a warning', async () => {
    const root = await oldExport();
    const big = { id: RUN, start_date: '2026-05-03T05:30:00Z', padding: 'x'.repeat(MAX_WORKOUT_FILE_BYTES) };
    await writeWorkout(root, '2026-05-03', RUN_FILE, big);
    await writeWorkout(root, '2026-05-06', `${RIDE}-indoor-cycling.json`, '{"start_date": "2026-05-06T15:00:00Z",');
    await writeWorkout(root, '2026-05-10', `${LIFT}-traditional-strength-training.json`, { id: RUN, start_date: '2026-05-10T16:00:00Z' });
    const h = await connect(root);
    const list = (await h.call('list_workouts', FULL)).json as any;
    expect(column(list, 'start')).toEqual([null, null, null]);
    const fileProblems = [
      `2026-05-10/workouts/${LIFT}-traditional-strength-training.json cannot be read (its id does not match the summary); the workout start is null.`,
      `2026-05-06/workouts/${RIDE}-indoor-cycling.json cannot be read (not valid JSON); the workout start is null.`,
      `2026-05-03/workouts/${RUN_FILE} cannot be read (larger than 1 MiB); the workout start is null.`,
    ];
    const baseline = ((await original.call('list_workouts', FULL)).json as any).warnings as string[];
    expect(list.warnings).toEqual([...fileProblems, ...baseline]);
    const w = (await h.call('get_workout', { id: RUN })).json as any;
    expect(w.start).toBeNull();
    expect(w.warnings.some((x: string) => x.includes('larger than 1 MiB'))).toBe(true);
    expect((await h.call('get_day', { date: '2026-05-06' })).json.warnings).toEqual(
      expect.arrayContaining([expect.stringContaining('not valid JSON')]),
    );
    await h.close();
  });

  test('a summary end_date or duration_seconds wins and the note lists only the fields taken from the file', async () => {
    const root = await oldExport();
    await editSummary(path.join(root, '2026-05-03'), (summary) => {
      (summary.workouts as Record<string, unknown>[])[0]!.end_date = '2026-05-03T06:10:00Z';
    });
    await editSummary(path.join(root, '2026-05-06'), (summary) => {
      (summary.workouts as Record<string, unknown>[])[0]!.duration_seconds = 3500;
    });
    const h = await connect(root);
    const run = (await h.call('get_workout', { id: RUN })).json as any;
    expect(run.start).toBe('2026-05-03T07:30:00+02:00');
    expect(run.end).toBe('2026-05-03T08:10:00+02:00');
    expect(run.duration).toEqual({ value: 2280, unit: 's' });
    expect(run.notes).toContain(`summary.json has no start time for this workout; start_date, duration_seconds come from 2026-05-03/workouts/${RUN_FILE}.`);
    const ride = (await h.call('get_workout', { id: RIDE })).json as any;
    expect(ride.duration).toEqual({ value: 3500, unit: 's' });
    expect(ride.end).toBe('2026-05-06T18:00:00+02:00');
    expect(ride.notes).toContain(`summary.json has no start time for this workout; start_date, end_date come from 2026-05-06/workouts/${RIDE}-indoor-cycling.json.`);
    await writeWorkout(root, '2026-05-10', `${LIFT}-traditional-strength-training.json`, { id: LIFT, start_date: '2026-05-10T16:00:00Z' });
    const lift = (await h.call('get_workout', { id: LIFT })).json as any;
    expect(lift.notes).toContain(`summary.json has no start time for this workout; start_date comes from 2026-05-10/workouts/${LIFT}-traditional-strength-training.json.`);
    await h.close();
  });

  test.skipIf(!hasMkfifo())('a FIFO at the workout or summary.md path is treated as missing instead of blocking', async () => {
    const root = await oldExport();
    const file = path.join(root, '2026-05-03', 'workouts', RUN_FILE);
    await fs.rm(file);
    execFileSync('mkfifo', [file]);
    const markdown = path.join(root, '2026-05-03', 'summary.md');
    await fs.rm(markdown);
    execFileSync('mkfifo', [markdown]);
    const h = await connect(root);
    const w = (await h.call('get_workout', { id: RUN })).json as any;
    expect(w.start).toBeNull();
    expect(errorCode(await h.call('get_day', { date: '2026-05-03', format: 'markdown' }))).toBe('invalid_export_file');
    await h.close();
  }, 5000);

  test('a missing file leaves start null without a warning', async () => {
    const root = await oldExport();
    await fs.rm(path.join(root, '2026-05-03', 'workouts', RUN_FILE));
    const h = await connect(root);
    const w = (await h.call('get_workout', { id: RUN })).json as any;
    expect(w.start).toBeNull();
    expect(w.warnings).toEqual([]);
    await h.close();
  });

  test('a symlinked workout file is not followed', async () => {
    const root = await oldExport();
    const outside = path.join(path.dirname(root), 'outside.json');
    const file = path.join(root, '2026-05-03', 'workouts', RUN_FILE);
    await fs.rename(file, outside);
    await fs.symlink(outside, file);
    const source = new LocalSource(root);
    expect(await source.readWorkoutTimes('2026-05-03', RUN, 'outdoor_run')).toEqual({ kind: 'missing' });
    const h = await connect(root);
    expect(((await h.call('get_workout', { id: RUN })).json as any).start).toBeNull();
    await h.close();
  });

  test('ids and types that do not fit the file name pattern are never read', async () => {
    const source = new LocalSource(EXPORT_V1);
    for (const [id, type] of [['../summary', 'outdoor_run'], [RUN, '../x'], [RUN, 'Outdoor'], ['', 'outdoor_run']]) {
      expect(await source.readWorkoutTimes('2026-05-03', id as string, type as string)).toEqual({ kind: 'missing' });
    }
  });
});

describe('list_workouts paging with file starts', () => {
  async function busyDay(): Promise<string> {
    const root = await oldExport();
    await editSummary(path.join(root, '2026-05-06'), (summary) => {
      const ride = (summary.workouts as Record<string, unknown>[])[0] as Record<string, unknown>;
      summary.workouts = [ride, { ...ride, id: EXTRA_1 }, { ...ride, id: EXTRA_2 }];
    });
    await writeWorkout(root, '2026-05-06', `${EXTRA_1}-indoor-cycling.json`, { id: EXTRA_1, start_date: '2026-05-06T18:00:00Z' });
    await writeWorkout(root, '2026-05-06', `${EXTRA_2}-indoor-cycling.json`, { id: EXTRA_2, start_date: '2026-05-06T06:00:00Z' });
    return root;
  }

  test('each workout appears exactly once, ordered by file start within the day', async () => {
    const root = await busyDay();
    const h = await connect(root);
    const ids: unknown[] = [];
    let offset: number | null = 0;
    while (offset !== null) {
      const r = (await h.call('list_workouts', { ...FULL, limit: 1, offset })).json as any;
      expect(r.total).toBe(5);
      ids.push(...column(r, 'id'));
      offset = r.next_offset;
    }
    expect(ids).toEqual([LIFT, EXTRA_1, RIDE, EXTRA_2, RUN]);
    const all = (await h.call('list_workouts', FULL)).json as any;
    expect(column(all, 'id')).toEqual(ids);
    await h.close();
  });

  test('GitHub reads only the workout files of days on the page and caches them', async () => {
    const root = await busyDay();
    const baseline = github(EXPORT_V1);
    const b = await connectSource(baseline.source);
    await b.call('list_workouts', { ...FULL, limit: 1 });
    const summaryBlobs = baseline.fake.count('blob');
    await b.close();

    const { fake, source } = github(root);
    const h = await connectSource(source);
    await h.call('list_workouts', { ...FULL, limit: 1 });
    expect(fake.count('blob')).toBe(summaryBlobs + 1);
    fake.reset();
    await h.call('list_workouts', { ...FULL, limit: 1 });
    expect(fake.count('blob')).toBe(0);
    await h.call('list_workouts', { ...FULL, limit: 1, offset: 1 });
    expect(fake.count('blob')).toBe(3);
    fake.reset();
    await h.call('list_workouts', { ...FULL, limit: 1, offset: 2 });
    expect(fake.count('blob')).toBe(0);
    expect(fake.requests.every((r) => r.method === 'GET')).toBe(true);
    await h.close();
  });
});

describe('GitHub source parity for file starts', () => {
  test('list_workouts, get_workout and get_day match the local source', async () => {
    const root = await oldExport();
    await writeWorkout(root, '2026-05-06', `${RIDE}-indoor-cycling.json`, 'not json');
    const local = await connect(root);
    for (const options of [{}, { omitSizes: true }, { truncated: true }]) {
      const { source } = github(root, options);
      const remote = await connectSource(source);
      const calls: [string, Record<string, unknown>][] = [
        ['list_workouts', FULL],
        ['list_workouts', { ...FULL, limit: 1, offset: 2 }],
        ['get_workout', { id: RUN }],
        ['get_workout', { id: RIDE }],
        ['get_day', { date: '2026-05-10' }],
      ];
      for (const [name, args] of calls) {
        expect((await remote.call(name, args)).json, `${name} ${JSON.stringify(args)}`).toEqual((await local.call(name, args)).json);
      }
      await remote.close();
    }
    await local.close();
  });

  test('an oversized file is not downloaded when the tree reports its size', async () => {
    const root = await oldExport();
    await writeWorkout(root, '2026-05-03', RUN_FILE, { id: RUN, start_date: '2026-05-03T05:30:00Z', padding: 'x'.repeat(MAX_WORKOUT_FILE_BYTES) });
    const sized = github(root);
    const h = await connectSource(sized.source);
    const w = (await h.call('get_workout', { id: RUN, date: '2026-05-03' })).json as any;
    expect(w.start).toBeNull();
    expect(w.warnings.some((x: string) => x.includes('larger than 1 MiB'))).toBe(true);
    expect(sized.fake.count('blob')).toBe(1);
    await h.close();

    const unsized = github(root, { omitSizes: true });
    const u = await connectSource(unsized.source);
    const uw = (await u.call('get_workout', { id: RUN, date: '2026-05-03' })).json as any;
    expect(uw.start).toBeNull();
    expect(uw.warnings).toEqual(w.warnings);
    expect(unsized.fake.count('blob')).toBe(2);
    await u.call('get_workout', { id: RUN, date: '2026-05-03' });
    expect(unsized.fake.count('blob')).toBe(3);
    await u.close();
  });

  test('the routed run never returns coordinates from either source', async () => {
    const root = await oldExport();
    await writeWorkout(root, '2026-05-03', RUN_FILE, { id: RUN, start_date: '2026-05-03T05:30:00Z', route: [{ lat: 12.3456789, lon: 98.7654321 }] });
    const { source } = github(root);
    const h = await connectSource(source);
    for (const [name, args] of [['get_workout', { id: RUN }], ['list_workouts', FULL], ['get_day', { date: '2026-05-03' }]] as const) {
      const text = (await h.call(name, args)).text;
      for (const marker of MARKERS) expect(text).not.toContain(marker);
    }
    expect(runStart((await h.call('list_workouts', FULL)).json)).toBe('2026-05-03T07:30:00+02:00');
    await h.close();
  });
});
