import { promises as fs, readFileSync } from 'node:fs';
import path from 'node:path';
import { afterAll, afterEach, beforeAll, describe, expect, test } from 'vitest';
import { LocalSource } from '../src/sources/local.js';
import type { ExportSource } from '../src/sources/source.js';
import { getDailyMetrics } from '../src/tools/dailyMetrics.js';
import { cell, connect, copyExport, EXPORT_V1, type Harness, MCP_ROOT, tempDir } from './helpers.js';

const cleanup: string[] = [];
let h: Harness;

beforeAll(async () => {
  h = await connect(EXPORT_V1);
});

afterAll(async () => {
  await h.close();
});

afterEach(async () => {
  for (const dir of cleanup.splice(0)) await fs.rm(dir, { recursive: true, force: true });
});

async function exportCopy(): Promise<string> {
  const dir = await tempDir();
  cleanup.push(dir);
  return copyExport(dir);
}

function summary(date: string): Record<string, any> {
  return JSON.parse(readFileSync(path.join(EXPORT_V1, date, 'summary.json'), 'utf8')) as Record<string, any>;
}

describe('symlinks inside the root', () => {
  test('a summary.md symlinked to a sample file inside the root is not served', async () => {
    const root = await exportCopy();
    const target = path.join(root, '2026-05-03', 'summary.md');
    await fs.rm(target);
    await fs.symlink(path.join(root, '2026-05-03', 'samples', 'workouts.json'), target);
    const t = await connect(root);
    const r = await t.call('get_day', { date: '2026-05-03', format: 'markdown' });
    expect((r.json.error as any).code).toBe('invalid_export_file');
    expect(r.text).not.toMatch(/lat|lon/);
    await t.close();
  });

  test('a summary.json symlinked to another day inside the root is not served', async () => {
    const root = await exportCopy();
    const target = path.join(root, '2026-05-04', 'summary.json');
    await fs.rm(target);
    await fs.symlink(path.join(root, '2026-05-03', 'summary.json'), target);
    const source = new LocalSource(root);
    expect(await source.listDays()).not.toContain('2026-05-04');
    expect(await source.readJson('2026-05-04', 'summary.json')).toEqual({ kind: 'missing' });
  });

  test('a symlinked samples folder is not listed', async () => {
    const root = await exportCopy();
    const target = path.join(root, '2026-05-04', 'samples');
    await fs.rm(target, { recursive: true });
    await fs.symlink(path.join(root, '2026-05-03', 'samples'), target);
    expect(await new LocalSource(root).listSampleCategories('2026-05-04')).toEqual([]);
  });

  test('a regular summary.json whose date field differs from its folder is invalid_export_file', async () => {
    const root = await exportCopy();
    await fs.copyFile(path.join(root, '2026-05-03', 'summary.json'), path.join(root, '2026-05-04', 'summary.json'));
    const t = await connect(root);
    const day = await t.call('get_day', { date: '2026-05-04' });
    expect((day.json.error as any).code).toBe('invalid_export_file');
    expect((day.json.error as any).message).toContain('does not match the folder name');
    const range = (await t.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-03', end_date: '2026-05-05' })).json as any;
    expect(range.coverage.unsupported_schema).toEqual([['2026-05-04', '2026-05-04']]);
    expect(range.warnings.some((w: string) => w.includes('2026-05-04/summary.json'))).toBe(true);
    await t.close();
  });
});

describe('bucket and range rules', () => {
  test('heart_rate.max buckets take the max of daily maxima', async () => {
    const week19 = ['2026-05-04', '2026-05-05', '2026-05-06', '2026-05-07', '2026-05-09', '2026-05-10'];
    const maxima = week19.map((d) => summary(d).metrics.heart_rate.max as number);
    const r = (await h.call('get_daily_metrics', { metrics: ['heart_rate.max'], start_date: '2026-05-01', end_date: '2026-05-14', granularity: 'week' })).json as any;
    expect(cell(r, '2026-W19', 'heart_rate.max')).toBe(Math.max(...maxima));
    expect(r.stats.rows[0][2]).toBe('max');
    expect(r.stats.rows[0][7]).toBeNull();
  });

  test('timestamp metrics count days_present in buckets', async () => {
    const r = (await h.call('get_daily_metrics', { metrics: ['sleep.sleep_start'], start_date: '2026-05-11', end_date: '2026-05-14', granularity: 'month' })).json as any;
    expect(cell(r, '2026-05', 'sleep.sleep_start')).toBeNull();
    expect(cell(r, '2026-05', 'sleep.sleep_start.days_present')).toBe(3);
  });

  test('start_date alone past the latest day is worded from the caller arguments', async () => {
    const r = await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-06-01' });
    expect((r.json.error as any).code).toBe('invalid_date');
    expect((r.json.error as any).message).toBe('start_date 2026-06-01 is after the latest exported day 2026-05-14.');
  });

  test('a day that disappears between listing and reading gets a warning', async () => {
    const vanishing: ExportSource = {
      kind: 'local',
      openWorld: false,
      describe: async () => 'stub',
      listDays: async () => ['2026-05-01'],
      readJson: async () => ({ kind: 'missing' }),
      readText: async () => undefined,
      listSampleCategories: async () => [],
      readSamples: async () => ({ kind: 'missing' }),
      readWorkoutTimes: async () => ({ kind: 'missing' }),
    };
    const r = (await getDailyMetrics(
      { source: vanishing, serverVersion: 't', maxResultChars: 40_000 },
      { metrics: ['steps.total'], start_date: '2026-05-01', end_date: '2026-05-01', granularity: 'day', exclude_partial: false },
    )) as any;
    expect(r.coverage.unsupported_schema).toEqual([['2026-05-01', '2026-05-01']]);
    expect(r.warnings).toEqual(['2026-05-01/summary.json disappeared while it was being read.']);
  });
});

describe('hints and CI', () => {
  test('overview result_too_large names the budget setting', async () => {
    const small = await connect(EXPORT_V1, { maxResultChars: 500 });
    const r = await small.call('get_overview');
    expect((r.json.error as any).hint).toContain('PULSECOMMIT_MAX_RESULT_CHARS');
    await small.close();
  });

  test('the CI workflow grants read-only contents permission', () => {
    const workflow = readFileSync(path.join(MCP_ROOT, '..', '.github', 'workflows', 'ci.yml'), 'utf8');
    expect(workflow).toMatch(/^permissions:\n {2}contents: read\n/m);
  });

  test('the release workflow publishes with provenance only after the private guard, build and tests', () => {
    const workflow = readFileSync(path.join(MCP_ROOT, '..', '.github', 'workflows', 'mcp-release.yml'), 'utf8');
    expect(workflow).toMatch(/^permissions:\n {2}contents: read\n {2}id-token: write\n/m);
    expect(workflow).toContain("- 'mcp-v*'");
    expect(workflow).not.toMatch(/cache:/);
    const onMain = workflow.indexOf('git merge-base --is-ancestor "$GITHUB_SHA" origin/main');
    const guard = workflow.indexOf('pkg.private === true');
    expect(onMain).toBeGreaterThan(0);
    expect(guard).toBeGreaterThan(onMain);
    const test = workflow.indexOf('run: npm test');
    const publish = workflow.indexOf('run: npm publish --provenance --access public');
    expect(guard).toBeGreaterThan(0);
    expect(test).toBeGreaterThan(guard);
    expect(publish).toBeGreaterThan(test);
  });
});
