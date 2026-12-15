import { promises as fs, readFileSync } from 'node:fs';
import path from 'node:path';
import { afterEach, describe, expect, test } from 'vitest';
import { schemaMarkdown } from '../src/schema/resource.js';
import { GitHubSource } from '../src/sources/github.js';
import { LocalSource } from '../src/sources/local.js';
import type { ExportSource } from '../src/sources/source.js';
import { FAKE_REPO, FAKE_TOKEN, type FakeGitHub, fakeGitHub } from './githubFake.js';
import { connectSource, copyExport, EXPORT_V1, MCP_ROOT, tempDir } from './helpers.js';

const ROOT_FILES = ['latest.json', 'index.json', 'daily.csv', 'README.md'];
const cleanup: string[] = [];

afterEach(async () => {
  for (const dir of cleanup.splice(0)) await fs.rm(dir, { recursive: true, force: true });
});

async function scratch(): Promise<string> {
  const dir = await tempDir();
  cleanup.push(dir);
  return dir;
}

function github(fake: FakeGitHub): GitHubSource {
  return new GitHubSource({ repo: FAKE_REPO, token: FAKE_TOKEN, fetch: fake.fetch });
}

function golden(name: string): string {
  return readFileSync(path.join(MCP_ROOT, 'test', 'golden', `${name}.json`), 'utf8');
}

async function overview(source: ExportSource): Promise<string> {
  const h = await connectSource(source);
  const r = await h.call('get_overview', {});
  await h.close();
  expect(r.isError).toBe(false);
  return `${JSON.stringify(r.json, null, 2)}\n`.replace('"source": "github"', '"source": "local"');
}

async function corruptRootFiles(dir: string): Promise<void> {
  await fs.writeFile(path.join(dir, 'latest.json'), '{"schema_version":"9.0","date":"2031-01-01","path":"../../etc/passwd"');
  await fs.writeFile(path.join(dir, 'index.json'), '{"schema_version":"1.0","days":[{"date":"2031-01-01","partial":false,"categories":[],"workouts":0}]}');
  await fs.writeFile(path.join(dir, 'daily.csv'), Buffer.from([0xff, 0xfe, 0x00, 0x2c]));
  await fs.writeFile(path.join(dir, 'README.md'), '2031-01-01/summary.json');
}

describe('agent files at the export root', () => {
  test('the fixture holds the four files the app writes', async () => {
    for (const name of ROOT_FILES) expect((await fs.stat(path.join(EXPORT_V1, name))).isFile(), name).toBe(true);
    const index = JSON.parse(await fs.readFile(path.join(EXPORT_V1, 'index.json'), 'utf8')) as { days: { date: string }[] };
    const latest = JSON.parse(await fs.readFile(path.join(EXPORT_V1, 'latest.json'), 'utf8')) as { date: string; path: string };
    const csv = (await fs.readFile(path.join(EXPORT_V1, 'daily.csv'), 'utf8')).split('\r\n').filter((line) => line !== '');
    const days = await new LocalSource(EXPORT_V1).listDays();
    expect(index.days.map((d) => d.date)).toEqual(days);
    expect(csv.slice(1).map((row) => row.slice(0, 10))).toEqual(days);
    expect(latest.date).toBe(days[days.length - 1]);
    expect(latest.path).toBe(`${latest.date}/summary.json`);
  });

  test('local: only day folders are days', async () => {
    const source = new LocalSource(EXPORT_V1);
    const days = await source.listDays();
    expect(days).toHaveLength(13);
    expect(days.every((d) => /^\d{4}-\d{2}-\d{2}$/.test(d))).toBe(true);
  });

  test('local: root files alone do not make a data folder', async () => {
    const root = await scratch();
    for (const name of ROOT_FILES) await fs.copyFile(path.join(EXPORT_V1, name), path.join(root, name));
    await expect(new LocalSource(root).describe()).rejects.toThrow(/No YYYY-MM-DD folders/);
  });

  test('local: detection below a repository with its own README', async () => {
    const root = await scratch();
    await copyExport(path.join(root, 'health'));
    await fs.writeFile(path.join(root, 'README.md'), '# mine\n');
    await fs.writeFile(path.join(root, 'index.json'), '{}');
    const source = new LocalSource(root);
    expect(await source.describe()).toBe(path.join(root, 'health'));
    expect(await source.listDays()).toHaveLength(13);
  });

  test('local: a day-named file and day-named root files are not days', async () => {
    const root = await scratch();
    await copyExport(root);
    await fs.writeFile(path.join(root, '2026-06-01'), 'not a folder');
    await fs.writeFile(path.join(root, '2026-06-02.json'), '{}');
    const days = await new LocalSource(root).listDays();
    expect(days).toHaveLength(13);
    expect(days[days.length - 1]).toBe('2026-05-14');
  });

  test('local: broken or misleading root files change no answer', async () => {
    const root = await scratch();
    await copyExport(root);
    await corruptRootFiles(root);
    expect(await overview(new LocalSource(root))).toBe(golden('overview'));
    const h = await connectSource(new LocalSource(root));
    const latest = await h.call('get_day', { date: 'latest' });
    expect((latest.json as { date: string }).date).toBe('2026-05-14');
    await h.close();
  });

  test('local: answers do not depend on the root files being there', async () => {
    const root = await scratch();
    await copyExport(root);
    for (const name of ROOT_FILES) await fs.rm(path.join(root, name));
    expect(await overview(new LocalSource(root))).toBe(golden('overview'));
  });

  for (const truncated of [false, true]) {
    const mode = truncated ? 'truncated tree' : 'full tree';

    test(`github, ${mode}: only day folders are days and root files are never fetched`, async () => {
      const fake = fakeGitHub(EXPORT_V1, { truncated });
      const source = github(fake);
      expect(await source.listDays()).toHaveLength(13);
      expect(await source.describe()).toBe(`${FAKE_REPO}@main`);
      expect(fake.count('blob')).toBe(0);
      expect(await overview(github(fake))).toBe(golden('overview'));
    });

    test(`github, ${mode}: broken or misleading root files change no answer`, async () => {
      const root = await scratch();
      await copyExport(root);
      await corruptRootFiles(root);
      await fs.writeFile(path.join(root, '2026-06-01'), 'not a folder');
      const fake = fakeGitHub(root, { truncated });
      expect(await overview(github(fake))).toBe(golden('overview'));
    });

    test(`github, ${mode}: detection below a repository with its own root files`, async () => {
      const root = await scratch();
      await copyExport(path.join(root, 'exports', 'health'));
      await fs.writeFile(path.join(root, 'README.md'), '# mine\n');
      await fs.writeFile(path.join(root, 'daily.csv'), 'date\r\n');
      const source = github(fakeGitHub(root, { truncated }));
      expect(await source.describe()).toBe(`${FAKE_REPO}@main/exports/health`);
      expect(await source.listDays()).toHaveLength(13);
    });

    test(`github, ${mode}: root files alone do not make a data folder`, async () => {
      const root = await scratch();
      for (const name of ROOT_FILES) await fs.copyFile(path.join(EXPORT_V1, name), path.join(root, name));
      await expect(github(fakeGitHub(root, { truncated })).listDays()).rejects.toThrow(/No YYYY-MM-DD folders/);
    });
  }

  test('daily.csv values and partial equal what get_daily_metrics returns', async () => {
    const lines = (await fs.readFile(path.join(EXPORT_V1, 'daily.csv'), 'utf8')).split('\r\n').filter((line) => line !== '');
    const header = (lines[0] as string).split(',');
    const readme = await fs.readFile(path.join(EXPORT_V1, 'README.md'), 'utf8');
    const sources = new Map<string, string>();
    for (const match of readme.matchAll(/^\| `(\w+)` \| [^|]+ \| `metrics\.([a-z0-9_]+\.[a-z0-9_]+)` \|$/gm)) {
      sources.set(match[1] as string, match[2] as string);
    }
    expect(header).toHaveLength(22);
    expect(sources.size).toBe(19);
    const metricColumns = header.filter((name) => sources.has(name));
    expect(header.filter((name) => !sources.has(name))).toEqual(['date', 'partial', 'workouts_min']);

    const h = await connectSource(new LocalSource(EXPORT_V1));
    const served = new Map<string, Map<string, unknown>>();
    const partial = new Map<string, unknown>();
    for (let start = 0; start < metricColumns.length; start += 8) {
      const names = metricColumns.slice(start, start + 8);
      const r = await h.call('get_daily_metrics', { metrics: names.map((n) => sources.get(n)), start_date: '2026-05-01', end_date: '2026-05-14' });
      expect(r.isError).toBe(false);
      const table = r.json as unknown as { columns: string[]; rows: unknown[][] };
      for (const row of table.rows) {
        const date = row[0] as string;
        const cells = served.get(date) ?? new Map<string, unknown>();
        names.forEach((name) => cells.set(name, row[table.columns.indexOf(sources.get(name) as string)]));
        served.set(date, cells);
        partial.set(date, row[table.columns.indexOf('partial')]);
      }
    }
    await h.close();

    let compared = 0;
    for (const line of lines.slice(1)) {
      const cells = line.split(',');
      const date = cells[0] as string;
      expect(cells[header.indexOf('partial')], date).toBe(String(partial.get(date)));
      for (const name of metricColumns) {
        const cell = cells[header.indexOf(name)] as string;
        const value = served.get(date)?.get(name);
        expect(cell === '' ? null : Number(cell), `${date} ${name}`).toEqual(value);
        compared++;
      }
    }
    expect(compared).toBe(13 * 19);
  });

  test('index.json entries carry the timezone and latest.json carries partial', async () => {
    const index = JSON.parse(await fs.readFile(path.join(EXPORT_V1, 'index.json'), 'utf8')) as { days: Record<string, unknown>[] };
    const latest = JSON.parse(await fs.readFile(path.join(EXPORT_V1, 'latest.json'), 'utf8')) as Record<string, unknown>;
    const h = await connectSource(new LocalSource(EXPORT_V1));
    for (const entry of index.days) {
      const day = (await h.call('get_day', { date: entry.date })).json as { timezone: string; partial: boolean };
      expect(entry.timezone, String(entry.date)).toBe(day.timezone);
      expect(entry.partial, String(entry.date)).toBe(day.partial);
    }
    await h.close();
    expect(latest.partial).toBe(true);
  });

  test('pulsecommit://schema names the root files and says they are not read', () => {
    const schema = schemaMarkdown();
    for (const name of [...ROOT_FILES, 'weekly/']) expect(schema, name).toContain(name);
    expect(schema).toMatch(/does not read/);
  });
});

const WEEKS = ['2026-W18', '2026-W19', '2026-W20'];

async function breakWeekly(dir: string): Promise<void> {
  const weekly = path.join(dir, 'weekly');
  await fs.writeFile(path.join(weekly, '2026-W20.json'), '{"schema_version":"9.0","week":"2031-W01","days":["2031-01-01"]');
  await fs.writeFile(path.join(weekly, '2026-W19.md'), Buffer.from([0xff, 0xfe, 0x00]));
  await fs.writeFile(path.join(weekly, '2031-W01.json'), '{"schema_version":"1.0","week":"2031-W01","days":["2031-01-01"],"metrics":{"steps_count":{"mean":1}}}');
  await fs.mkdir(path.join(weekly, '2031-01-01'), { recursive: true });
  await fs.copyFile(path.join(EXPORT_V1, '2026-05-14', 'summary.json'), path.join(weekly, '2031-01-01', 'summary.json'));
  await fs.writeFile(path.join(weekly, '2031-01-02'), 'not a folder');
}

function roundHalfAway(value: number): number {
  return (Math.sign(value) * Math.round(Math.abs(value) * 100)) / 100;
}

describe('weekly digests next to the day folders', () => {
  test('the fixture holds the three weeks of its days, as the app writes them', async () => {
    const names = (await fs.readdir(path.join(EXPORT_V1, 'weekly'))).sort();
    expect(names).toEqual(WEEKS.flatMap((week) => [`${week}.json`, `${week}.md`]));
    const days = await new LocalSource(EXPORT_V1).listDays();
    const listed: string[] = [];
    for (const week of WEEKS) {
      const digest = JSON.parse(await fs.readFile(path.join(EXPORT_V1, 'weekly', `${week}.json`), 'utf8')) as { week: string; days: string[]; missing_days: string[]; schema_version: string };
      expect(digest.week).toBe(week);
      expect(digest.schema_version).toBe('1.0');
      expect(digest.days.length + digest.missing_days.length).toBe(7);
      listed.push(...digest.days);
      const markdown = await fs.readFile(path.join(EXPORT_V1, 'weekly', `${week}.md`), 'utf8');
      expect(markdown.startsWith('<!-- pulsecommit:weekly -->\n')).toBe(true);
      expect(Buffer.byteLength(markdown), week).toBeLessThan(1500);
    }
    expect(listed).toEqual(days);
  });

  test('weekly means, extremes and day counts equal what get_daily_metrics returns', async () => {
    const readme = await fs.readFile(path.join(EXPORT_V1, 'README.md'), 'utf8');
    const sources = new Map<string, string>();
    for (const match of readme.matchAll(/^\| `(\w+)` \| [^|]+ \| `metrics\.([a-z0-9_]+\.[a-z0-9_]+)` \|$/gm)) {
      sources.set(match[1] as string, match[2] as string);
    }
    const h = await connectSource(new LocalSource(EXPORT_V1));
    let compared = 0;
    for (const week of WEEKS) {
      const digest = JSON.parse(await fs.readFile(path.join(EXPORT_V1, 'weekly', `${week}.json`), 'utf8')) as {
        start_date: string;
        end_date: string;
        partial: boolean;
        partial_days: string[];
        metrics: Record<string, { value_days: number; mean: number; min: number; max: number; previous_mean?: number; change?: number }>;
        workouts: { date: string; type: string; duration_minutes: number }[];
      };
      const names = Object.keys(digest.metrics);
      expect(names.every((name) => sources.has(name)), week).toBe(true);
      const partialDays = new Set<string>();
      for (let start = 0; start < names.length; start += 8) {
        const chunk = names.slice(start, start + 8);
        const r = await h.call('get_daily_metrics', { metrics: chunk.map((n) => sources.get(n)), start_date: digest.start_date, end_date: digest.end_date });
        expect(r.isError).toBe(false);
        const table = r.json as unknown as { columns: string[]; rows: unknown[][] };
        for (const row of table.rows) if (row[table.columns.indexOf('partial')] === true) partialDays.add(row[0] as string);
        for (const name of chunk) {
          const column = table.columns.indexOf(sources.get(name) as string);
          const values = table.rows.map((row) => row[column]).filter((value): value is number => typeof value === 'number');
          const stat = digest.metrics[name] as { value_days: number; mean: number; min: number; max: number; previous_mean?: number; change?: number };
          expect(stat.value_days, `${week} ${name}`).toBe(values.length);
          if (stat.previous_mean !== undefined) expect(stat.change, `${week} ${name}`).toBe(roundHalfAway(stat.mean - stat.previous_mean));
          expect(stat.min, `${week} ${name}`).toBe(Math.min(...values));
          expect(stat.max, `${week} ${name}`).toBe(Math.max(...values));
          expect(stat.mean, `${week} ${name}`).toBe(roundHalfAway(values.reduce((a, b) => a + b, 0) / values.length));
          compared++;
        }
      }
      expect(digest.partial_days).toEqual([...partialDays].sort());
      const workouts = (await h.call('list_workouts', { start_date: digest.start_date, end_date: digest.end_date })).json as unknown as { workouts?: { date: string; type: string }[]; rows?: unknown[][]; columns?: string[] };
      const served = workouts.workouts
        ? workouts.workouts.map((w) => `${w.date} ${w.type}`)
        : (workouts.rows ?? []).map((row) => `${row[(workouts.columns ?? []).indexOf('date')]} ${row[(workouts.columns ?? []).indexOf('type')]}`);
      expect(digest.workouts.map((w) => `${w.date} ${w.type}`).sort(), week).toEqual(served.sort());
    }
    await h.close();
    expect(compared).toBeGreaterThan(40);
  });

  test('local: the weekly folder is never a day and never a data folder', async () => {
    const source = new LocalSource(EXPORT_V1);
    expect(await source.listDays()).toHaveLength(13);
    expect(await source.describe()).toBe(EXPORT_V1);

    const root = await scratch();
    await fs.cp(path.join(EXPORT_V1, 'weekly'), path.join(root, 'weekly'), { recursive: true });
    for (const name of ROOT_FILES) await fs.copyFile(path.join(EXPORT_V1, name), path.join(root, name));
    await expect(new LocalSource(root).describe()).rejects.toThrow(/No YYYY-MM-DD folders/);
  });

  test('local: answers are the same without the folder and with broken or misleading files in it', async () => {
    const without = await scratch();
    await copyExport(without);
    await fs.rm(path.join(without, 'weekly'), { recursive: true });
    expect(await overview(new LocalSource(without))).toBe(golden('overview'));

    const broken = await scratch();
    await copyExport(broken);
    await breakWeekly(broken);
    const source = new LocalSource(broken);
    expect(await source.describe()).toBe(broken);
    expect(await source.listDays()).toHaveLength(13);
    expect(await overview(new LocalSource(broken))).toBe(golden('overview'));
    const h = await connectSource(new LocalSource(broken));
    expect(((await h.call('get_day', { date: 'latest' })).json as { date: string }).date).toBe('2026-05-14');
    expect((await h.call('get_day', { date: '2031-01-01' })).isError).toBe(true);
    await h.close();
  });

  for (const truncated of [false, true]) {
    const mode = truncated ? 'truncated tree' : 'full tree';

    test(`github, ${mode}: nothing in weekly/ is listed as a day or fetched`, async () => {
      const without = await scratch();
      await copyExport(without);
      await fs.rm(path.join(without, 'weekly'), { recursive: true });
      const plain = fakeGitHub(without, { truncated });
      const fake = fakeGitHub(EXPORT_V1, { truncated });

      expect(await overview(github(plain))).toBe(golden('overview'));
      expect(await overview(github(fake))).toBe(golden('overview'));
      for (const kind of ['repo', 'tree', 'subtree', 'blob'] as const) {
        expect(fake.count(kind), kind).toBe(plain.count(kind));
      }
      expect(fake.count('blob')).toBeGreaterThan(0);
      expect(await github(fake).listDays()).toHaveLength(13);
    });

    test(`github, ${mode}: broken or misleading files in weekly/ change no answer`, async () => {
      const root = await scratch();
      await copyExport(root);
      await breakWeekly(root);
      const fake = fakeGitHub(root, { truncated });
      expect(await overview(github(fake))).toBe(golden('overview'));
      const h = await connectSource(github(fake));
      expect(((await h.call('get_day', { date: 'latest' })).json as { date: string }).date).toBe('2026-05-14');
      expect((await h.call('get_day', { date: '2031-01-01' })).isError).toBe(true);
      await h.close();
    });

    test(`github, ${mode}: the weekly folder alone does not make a data folder`, async () => {
      const root = await scratch();
      await fs.cp(path.join(EXPORT_V1, 'weekly'), path.join(root, 'weekly'), { recursive: true });
      await fs.mkdir(path.join(root, 'weekly', '2031-01-01'), { recursive: true });
      await expect(github(fakeGitHub(root, { truncated })).listDays()).rejects.toThrow(/No YYYY-MM-DD folders/);
    });
  }
});
