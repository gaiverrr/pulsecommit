import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { schemaMarkdown } from '../src/schema/resource.js';
import { checkSchemaVersion } from '../src/schema/version.js';
import { cell, connect, copyExport, editSummary, type Harness, tempDir } from './helpers.js';

let dir: string;
let h: Harness;

beforeAll(async () => {
  dir = await copyExport(await tempDir());
  await editSummary(path.join(dir, '2026-05-02'), (s) => {
    s.schema_version = '1.7';
    s.future_field = { anything: true };
    (s.metrics as Record<string, Record<string, unknown>>).steps!.floors_climbed = 12;
    (s.metrics as Record<string, unknown>).blood_glucose = { avg: 5.4, unit: 'mmol/L' };
  });
  await editSummary(path.join(dir, '2026-05-04'), (s) => {
    s.schema_version = '2.0';
  });
  await fs.writeFile(path.join(dir, '2026-05-05', 'summary.json'), '[]');
  h = await connect(dir);
});

afterAll(async () => {
  await h.close();
  await fs.rm(dir, { recursive: true, force: true });
});

describe('schema version checks', () => {
  test('classifies versions', () => {
    expect(checkSchemaVersion('1.0')).toEqual({ status: 'ok', version: '1.0', newerMinor: false });
    expect(checkSchemaVersion('1.7')).toEqual({ status: 'ok', version: '1.7', newerMinor: true });
    expect(checkSchemaVersion('2.0')).toEqual({ status: 'unsupported', version: '2.0' });
    expect(checkSchemaVersion(1)).toMatchObject({ status: 'invalid' });
    expect(checkSchemaVersion('1')).toMatchObject({ status: 'invalid' });
  });
});

describe('1.7 day', () => {
  test('is read with a warning and unknown keys are accepted', async () => {
    const day = (await h.call('get_day', { date: '2026-05-02' })).json as any;
    expect(day.schema_version).toBe('1.7');
    expect(day.warnings[0]).toContain('1.7');
    expect(day.metrics.steps.floors_climbed).toEqual({ value: 12, unit: 'count' });
    expect(day.metrics.blood_glucose.avg).toEqual({ value: 5.4, unit: 'mmol/L' });
    expect(day).not.toHaveProperty('future_field');
  });

  test('overview lists the version and warns', async () => {
    const overview = (await h.call('get_overview')).json as any;
    expect(overview.schema_versions).toEqual(['1.0', '1.7', '2.0']);
    expect(overview.warnings.some((w: string) => w.includes('1.7'))).toBe(true);
    expect(overview.metrics.rows.find((r: unknown[]) => r[0] === 'steps.floors_climbed')).toEqual(['steps.floors_climbed', 'count', 'number', 1, '2026-05-02', '2026-05-02', 'mean']);
  });

  test('an unknown numeric key works in range tools as mean-type with a note', async () => {
    const r = (await h.call('get_daily_metrics', { metrics: ['steps.floors_climbed', 'blood_glucose.avg'], start_date: '2026-05-01', end_date: '2026-05-03' })).json as any;
    expect(cell(r, '2026-05-02', 'steps.floors_climbed')).toBe(12);
    expect(r.units).toEqual([null, 'count', 'mmol/L', null]);
    expect(r.stats.rows[0][2]).toBe('mean');
    expect(r.notes.some((n: string) => n.includes('steps.floors_climbed is not in this server'))).toBe(true);
    expect(r.warnings.some((w: string) => w.includes('1.7'))).toBe(true);
  });
});

describe('2.0 and unreadable days', () => {
  test('single-day tool returns schema_major_unsupported', async () => {
    const r = await h.call('get_day', { date: '2026-05-04' });
    expect((r.json.error as any).code).toBe('schema_major_unsupported');
  });

  test('range tool returns null rows and lists them under unsupported_schema', async () => {
    const r = (await h.call('get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-03', end_date: '2026-05-06' })).json as any;
    expect(cell(r, '2026-05-04', 'steps.total')).toBeNull();
    expect(cell(r, '2026-05-05', 'steps.total')).toBeNull();
    expect(cell(r, '2026-05-06', 'steps.total')).toEqual(expect.any(Number));
    expect(r.coverage.unsupported_schema).toEqual([['2026-05-04', '2026-05-05']]);
    expect(r.stats.rows[0][3]).toBe(2);
  });

  test('overview still answers and warns', async () => {
    const r = await h.call('get_overview');
    expect(r.isError).toBe(false);
    const warnings = (r.json as any).warnings as string[];
    expect(warnings.some((w) => w.includes('2026-05-04') && w.includes('2.0'))).toBe(true);
    expect(warnings.some((w) => w.includes('2026-05-05/summary.json'))).toBe(true);
  });
});

describe('schema resource', () => {
  test('is generated from the catalog and stays under 6 KB', () => {
    const text = schemaMarkdown();
    expect(text.length).toBeLessThan(6000);
    expect(text).toContain('| `heart_rate.avg` | bpm | number | mean |');
    expect(text).toContain('| `respiratory_rate.sleep_avg` | breaths/min | number | mean |');
    expect(text).toContain('dated by wake time');
    expect(text).toContain('1.x');
  });
});
