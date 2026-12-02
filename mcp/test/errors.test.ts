import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { ToolError } from '../src/errors.js';
import { getDailyMetrics } from '../src/tools/dailyMetrics.js';
import { getDay } from '../src/tools/day.js';
import type { ExportSource } from '../src/sources/source.js';
import { connect, copyExport, editSummary, errorCode, EXPORT_V1, type Harness, tempDir } from './helpers.js';

let h: Harness;

beforeAll(async () => {
  h = await connect(EXPORT_V1);
});

afterAll(async () => {
  await h.close();
});

function expectErrorBody(json: Record<string, unknown>, code: string): void {
  const error = json.error as Record<string, unknown>;
  expect(Object.keys(json)).toEqual(['error']);
  expect(error.code).toBe(code);
  expect(typeof error.message).toBe('string');
  expect(typeof error.hint).toBe('string');
  expect((error.hint as string).length).toBeGreaterThan(0);
}

describe('error codes', () => {
  test('day_not_found names the nearest exported days', async () => {
    const r = await h.call('get_day', { date: '2026-05-08' });
    expect(r.isError).toBe(true);
    expectErrorBody(r.json, 'day_not_found');
    expect((r.json.error as any).hint).toBe('Nearest exported days: 2026-05-07, 2026-05-09.');
  });

  test('invalid_date for impossible dates, bad formats and reversed ranges', async () => {
    for (const date of ['2026-02-30', '2026-5-1', 'yesterday', '']) {
      const r = await h.call('get_day', { date });
      expectErrorBody(r.json, 'invalid_date');
    }
    const reversed = await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-10', end_date: '2026-05-01' });
    expectErrorBody(reversed.json, 'invalid_date');
    const badEnd = await h.call('get_daily_metrics', { metrics: ['steps.total'], end_date: '2026-13-01' });
    expectErrorBody(badEnd.json, 'invalid_date');
  });

  test('unknown_metric suggests close names', async () => {
    const r = await h.call('get_daily_metrics', { metrics: ['steps.totl'] });
    expectErrorBody(r.json, 'unknown_metric');
    expect((r.json.error as any).hint).toContain('steps.total');
    const noKey = await h.call('get_daily_metrics', { metrics: ['steps'] });
    expectErrorBody(noKey.json, 'unknown_metric');
  });

  test('metric_not_numeric for text keys', async () => {
    const r = await h.call('get_daily_metrics', { metrics: ['wrist_temperature.source_name'] });
    expectErrorBody(r.json, 'metric_not_numeric');
  });

  test('range_too_large above 366 day rows and above 3660 days', async () => {
    const day = await h.call('get_daily_metrics', { metrics: ['steps.total'], days: 367 });
    expectErrorBody(day.json, 'range_too_large');
    expect((day.json.error as any).hint).toContain('week');
    const ok = await h.call('get_daily_metrics', { metrics: ['steps.total'], days: 367, granularity: 'week' });
    expect(ok.isError).toBe(false);
    const huge = await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2010-01-01', end_date: '2026-05-14', granularity: 'month' });
    expectErrorBody(huge.json, 'range_too_large');
  });

  test('result_too_large instead of cut JSON', async () => {
    const small = await connect(EXPORT_V1, { maxResultChars: 500 });
    const r = await small.call('get_day', { date: '2026-05-03' });
    expectErrorBody(r.json, 'result_too_large');
    expect(r.text.length).toBeLessThan(500);
    const overview = await small.call('get_overview');
    expectErrorBody(overview.json, 'result_too_large');
    const markdown = await small.call('get_day', { date: '2026-05-06', format: 'markdown' });
    expectErrorBody(markdown.json, 'result_too_large');
    await small.close();
  });

  test('source_unreachable for a missing folder', async () => {
    const missing = await connect('/nonexistent/pulsecommit-export');
    for (const [tool, args] of [
      ['get_overview', {}],
      ['get_day', {}],
      ['get_daily_metrics', { metrics: ['steps.total'] }],
    ] as const) {
      const r = await missing.call(tool, args);
      expectErrorBody(r.json, 'source_unreachable');
      expect((r.json.error as any).hint).toContain('/nonexistent/pulsecommit-export');
    }
    await missing.close();
  });

  test('schema_major_unsupported and invalid_export_file from get_day', async () => {
    const dir = await copyExport(await tempDir());
    await editSummary(path.join(dir, '2026-05-02'), (s) => {
      s.schema_version = '2.0';
    });
    await fs.writeFile(path.join(dir, '2026-05-03', 'summary.json'), '{ not json');
    await editSummary(path.join(dir, '2026-05-04'), (s) => {
      delete s.schema_version;
    });
    const t = await connect(dir);
    const unsupported = await t.call('get_day', { date: '2026-05-02' });
    expectErrorBody(unsupported.json, 'schema_major_unsupported');
    expect((unsupported.json.error as any).message).toContain('2.0');
    expect((unsupported.json.error as any).hint).toContain('0.0.0-test');
    const broken = await t.call('get_day', { date: '2026-05-03' });
    expectErrorBody(broken.json, 'invalid_export_file');
    expect((broken.json.error as any).message).toContain('2026-05-03/summary.json');
    const noVersion = await t.call('get_day', { date: '2026-05-04' });
    expectErrorBody(noVersion.json, 'invalid_export_file');
    await fs.rm(path.join(dir, '2026-05-05', 'summary.md'));
    const noMarkdown = await t.call('get_day', { date: '2026-05-05', format: 'markdown' });
    expectErrorBody(noMarkdown.json, 'invalid_export_file');
    await t.close();
    await fs.rm(dir, { recursive: true, force: true });
  });
});

describe('argument validation', () => {
  test('unknown keys and wrong types are rejected by the SDK with isError and plain text', async () => {
    const extra = await h.client.callTool({ name: 'get_day', arguments: { date: 'latest', extra: 1 } });
    expect(extra.isError).toBe(true);
    expect((extra.content as { text: string }[])[0]?.text).toContain('extra');
    const wrongType = await h.client.callTool({ name: 'get_daily_metrics', arguments: { metrics: 'steps.total' } });
    expect(wrongType.isError).toBe(true);
    const tooMany = await h.client.callTool({ name: 'get_daily_metrics', arguments: { metrics: Array(9).fill('steps.total') } });
    expect(tooMany.isError).toBe(true);
    const overviewArgs = await h.client.callTool({ name: 'get_overview', arguments: { days: 3 } });
    expect(overviewArgs.isError).toBe(true);
  });
});

describe('path traversal', () => {
  const throwingSource: ExportSource = {
    kind: 'local',
    openWorld: false,
    describe: () => Promise.reject(new Error('touched')),
    listDays: async () => ['2026-05-01'],
    readJson: () => Promise.reject(new Error('file access')),
    readText: () => Promise.reject(new Error('file access')),
    listSampleCategories: () => Promise.reject(new Error('file access')),
    readSamples: () => Promise.reject(new Error('file access')),
    readWorkoutTimes: () => Promise.reject(new Error('file access')),
  };
  const ctx = { source: throwingSource, serverVersion: 't', maxResultChars: 40_000 };

  test('date arguments are rejected before any file access', async () => {
    for (const date of ['../2026-05-01', '2026-05-01/../../etc', '..', '/etc/passwd', '2026-05-01\u0000', '..%2F2026-05-01']) {
      await expect(getDay(ctx, { date, format: 'json' })).rejects.toMatchObject({ code: 'invalid_date' });
      await expect(
        getDailyMetrics(ctx, { metrics: ['steps.total'], start_date: date, end_date: '2026-05-01', granularity: 'day', exclude_partial: false }),
      ).rejects.toBeInstanceOf(ToolError);
    }
  });

  test('metric names never reach the file system', async () => {
    const r = await h.call('get_daily_metrics', { metrics: ['../../etc.passwd'] });
    expect(errorCode(r)).toBe('unknown_metric');
  });

  test('traversal through the protocol returns invalid_date', async () => {
    const r = await h.call('get_day', { date: '../stale-v1/2026-05-09' });
    expect(errorCode(r)).toBe('invalid_date');
  });
});
