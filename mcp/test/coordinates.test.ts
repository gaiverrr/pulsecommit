import { promises as fs } from 'node:fs';
import path from 'node:path';
import { describe, expect, test } from 'vitest';
import { connect, EXPORT_V1, STALE_V1, type ToolCall } from './helpers.js';

const FORBIDDEN_KEYS = new Set(['lat', 'lon', 'latitude', 'longitude', 'route']);
const FORBIDDEN_TEXT = /"(lat|lon|latitude|longitude|route)"|trkpt/i;
const BUCKETS = ['raw', '5min', '15min', 'hour'];

function forbiddenKeys(value: unknown, at = '$'): string[] {
  if (Array.isArray(value)) return value.flatMap((v, i) => forbiddenKeys(v, `${at}[${i}]`));
  if (typeof value !== 'object' || value === null) return [];
  return Object.entries(value).flatMap(([key, v]) => [
    ...(FORBIDDEN_KEYS.has(key.toLowerCase()) ? [`${at}.${key}`] : []),
    ...forbiddenKeys(v, `${at}.${key}`),
  ]);
}

async function dayFolders(root: string): Promise<string[]> {
  return (await fs.readdir(root)).filter((d) => /^\d{4}-\d{2}-\d{2}$/.test(d)).sort();
}

async function sampleFiles(root: string, date: string): Promise<string[]> {
  const dir = path.join(root, date, 'samples');
  return (await fs.readdir(dir)).filter((f) => f.endsWith('.json')).map((f) => f.slice(0, -5));
}

describe('no coordinates in any tool output', () => {
  for (const root of [EXPORT_V1, STALE_V1]) {
    test(`every tool on every day of ${path.basename(root)}`, async () => {
      const h = await connect(root);
      const days = await dayFolders(root);
      const results: [string, ToolCall][] = [];
      const call = async (name: string, args: Record<string, unknown>) => {
        results.push([`${name} ${JSON.stringify(args)}`, await h.call(name, args)]);
      };
      await call('get_overview', {});
      await call('list_workouts', { start_date: days[0], end_date: days[days.length - 1] });
      await call('get_daily_metrics', { metrics: ['workouts.count', 'steps.total'], start_date: days[0], end_date: days[days.length - 1] });
      for (const date of days) {
        await call('get_day', { date });
        await call('get_day', { date, format: 'markdown' });
        await call('list_workouts', { start_date: date, end_date: date });
        const summary = JSON.parse(await fs.readFile(path.join(root, date, 'summary.json'), 'utf8'));
        const ids: string[] = summary.workouts.map((w: { id: string }) => w.id);
        const workoutFiles = await fs.readdir(path.join(root, date, 'workouts')).catch(() => [] as string[]);
        ids.push(...workoutFiles.map((f) => f.slice(0, 36)));
        for (const id of new Set(ids)) {
          await call('get_workout', { id });
          await call('get_workout', { id: id.slice(0, 8), date });
          await call('get_workout', { id, include_intervals: false });
        }
        for (const category of await sampleFiles(root, date)) {
          for (const bucket of BUCKETS) await call('get_samples', { category, date, bucket, limit: 1000 });
        }
        await call('get_samples', { category: 'workouts', date });
      }
      expect(results.length).toBeGreaterThan(days.length * 10);
      expect(results.some(([, r]) => r.text.includes('"has_route":true'))).toBe(root === EXPORT_V1);
      for (const [label, r] of results) {
        expect(r.text.length, label).toBeGreaterThan(0);
        expect(forbiddenKeys(r.json), label).toEqual([]);
        expect(r.text, label).not.toMatch(FORBIDDEN_TEXT);
      }
      await h.close();
    });
  }

  test('the fixture itself has coordinates, so the check above is not vacuous', async () => {
    const workouts = await fs.readFile(path.join(EXPORT_V1, '2026-05-03', 'samples', 'workouts.json'), 'utf8');
    expect(workouts).toMatch(/"lat"/);
    expect(forbiddenKeys(JSON.parse(workouts)).length).toBeGreaterThan(0);
  });
});
