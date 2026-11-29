import { promises as fs } from 'node:fs';
import path from 'node:path';
import { afterEach, describe, expect, test } from 'vitest';
import { LocalSource } from '../src/sources/local.js';
import { SourceError } from '../src/sources/source.js';
import { connect, copyExport, EXPORT_V1, FIXTURES, STALE_V1, tempDir } from './helpers.js';

const cleanup: string[] = [];

afterEach(async () => {
  for (const dir of cleanup.splice(0)) await fs.rm(dir, { recursive: true, force: true });
});

async function scratch(): Promise<string> {
  const dir = await tempDir();
  cleanup.push(dir);
  return dir;
}

describe('subfolder auto-detect', () => {
  test('depth 0', async () => {
    const source = new LocalSource(EXPORT_V1);
    expect(await source.describe()).toBe(await fs.realpath(EXPORT_V1));
    expect(await source.listDays()).toHaveLength(13);
  });

  test('depth 1 and depth 2', async () => {
    const root = await scratch();
    await copyExport(path.join(root, 'health'));
    expect(await new LocalSource(root).describe()).toBe(path.join(root, 'health'));
    const deeper = await scratch();
    await copyExport(path.join(deeper, 'exports', 'health'));
    await fs.mkdir(path.join(deeper, '.git', 'objects'), { recursive: true });
    expect(await new LocalSource(deeper).describe()).toBe(path.join(deeper, 'exports', 'health'));
  });

  test('depth 3 is not searched', async () => {
    const root = await scratch();
    await copyExport(path.join(root, 'a', 'b', 'c'));
    await expect(new LocalSource(root).describe()).rejects.toThrow(/No YYYY-MM-DD folders/);
  });

  test('two qualifying parents fail with the candidates', async () => {
    const error = await new LocalSource(FIXTURES).describe().catch((e: unknown) => e);
    expect(error).toBeInstanceOf(SourceError);
    expect((error as SourceError).message).toContain('export-v1, stale-v1');
    expect((error as SourceError).hint).toContain('PULSECOMMIT_SUBDIR');
  });

  test('explicit subdir wins and may not leave the path', async () => {
    expect(await new LocalSource(FIXTURES, 'stale-v1').listDays()).toEqual(['2026-05-09']);
    await expect(new LocalSource(FIXTURES, '../..').describe()).rejects.toThrow(/outside/);
  });

  test('a folder with no summary.json is not a day', async () => {
    const root = await scratch();
    await copyExport(root);
    await fs.mkdir(path.join(root, '2026-06-01'));
    await fs.mkdir(path.join(root, '2026-02-30'));
    await fs.mkdir(path.join(root, '2026-02-30', 'samples'));
    expect(await new LocalSource(root).listDays()).not.toContain('2026-06-01');
  });
});

describe('index cache', () => {
  test('a new day folder is picked up', async () => {
    const root = await scratch();
    await copyExport(root);
    const source = new LocalSource(root);
    expect(await source.listDays()).toHaveLength(13);
    await fs.cp(path.join(root, '2026-05-07'), path.join(root, '2026-05-08'), { recursive: true });
    const later = new Date(Date.now() + 5000);
    await fs.utimes(root, later, later);
    expect(await source.listDays()).toHaveLength(14);
  });

  test('a rewritten summary is re-read', async () => {
    const root = await scratch();
    await copyExport(root);
    const h = await connect(root);
    const before = (await h.call('get_day', { date: '2026-05-01' })).json as any;
    const file = path.join(root, '2026-05-01', 'summary.json');
    const summary = JSON.parse(await fs.readFile(file, 'utf8'));
    summary.metrics.steps.total = 123456;
    await fs.writeFile(file, JSON.stringify(summary, null, 4));
    const after = (await h.call('get_day', { date: '2026-05-01' })).json as any;
    expect(before.metrics.steps.total.value).not.toBe(123456);
    expect(after.metrics.steps.total.value).toBe(123456);
    await h.close();
  });
});

describe('path safety', () => {
  test('unsafe date or file names are refused by the source itself', async () => {
    const source = new LocalSource(EXPORT_V1);
    await expect(source.readJson('../stale-v1', 'summary.json')).rejects.toThrow(/unsafe/);
    await expect(source.readJson('2026-05-01', '../../package.json' as 'summary.json')).rejects.toThrow(/unsafe/);
    await expect(source.readText('2026-05-01', '../summary.md' as 'summary.md')).rejects.toThrow(/unsafe/);
    await expect(source.listSampleCategories('2026-05-01/..')).rejects.toThrow(/unsafe/);
  });

  test('symlinks that leave the root are not followed', async () => {
    const outside = await scratch();
    await copyExport(outside, STALE_V1);
    const root = await scratch();
    await copyExport(root);
    await fs.symlink(path.join(outside, '2026-05-09'), path.join(root, '2026-05-08'));
    await fs.rm(path.join(root, '2026-05-07', 'summary.json'));
    await fs.symlink(path.join(outside, '2026-05-09', 'summary.json'), path.join(root, '2026-05-07', 'summary.json'));
    const source = new LocalSource(root);
    const days = await source.listDays();
    expect(days).not.toContain('2026-05-08');
    expect(days).not.toContain('2026-05-07');
    expect(await source.readJson('2026-05-08', 'summary.json')).toEqual({ kind: 'missing' });
    expect(await source.readJson('2026-05-07', 'summary.json')).toEqual({ kind: 'missing' });
    expect(await source.listSampleCategories('2026-05-08')).toEqual([]);
    const h = await connect(root);
    expect(((await h.call('get_day', { date: '2026-05-08' })).json.error as any).code).toBe('day_not_found');
    await h.close();
  });

  test('sample listing skips non-category file names', async () => {
    const root = await scratch();
    await copyExport(root);
    await fs.writeFile(path.join(root, '2026-05-01', 'samples', 'Bad Name.json'), '{}');
    await fs.writeFile(path.join(root, '2026-05-01', 'samples', 'notes.txt'), '');
    const categories = await new LocalSource(root).listSampleCategories('2026-05-01');
    expect(categories).not.toContain('Bad Name');
    expect(categories).toContain('steps');
  });
});
