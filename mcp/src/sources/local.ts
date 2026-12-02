import { constants as fsConstants, promises as fs } from 'node:fs';
import type { Dirent } from 'node:fs';
import path from 'node:path';
import { isCalendarDate } from '../time.js';
import {
  type ExportSource,
  type JsonRead,
  MAX_WORKOUT_FILE_BYTES,
  pickWorkoutTimes,
  SourceError,
  WORKOUT_FILE,
  WORKOUT_FILE_TOO_LARGE,
  workoutFilePath,
  type WorkoutTimesRead,
} from './source.js';

const DAY_NAME = /^\d{4}-\d{2}-\d{2}$/;
const CATEGORY_FILE = /^([a-z0-9_]+)\.json$/;
const SAMPLE_CATEGORY = /^[a-z0-9_]+$/;
const SAMPLE_FILE = /^samples\/[a-z0-9_]+\.json$/;
const ALLOWED_FILES = new Set(['summary.json', 'summary.md']);
const MAX_DETECT_DEPTH = 2;

interface CachedJson {
  size: number;
  mtimeMs: number;
  read: JsonRead;
}

export class LocalSource implements ExportSource {
  readonly kind = 'local' as const;
  readonly openWorld = false;

  private dataRoot?: string;
  private index?: { mtimeMs: number; days: string[] };
  private readonly jsonCache = new Map<string, CachedJson>();

  constructor(
    private readonly configuredPath: string,
    private readonly subdir?: string,
  ) {}

  async describe(): Promise<string> {
    return this.resolveDataRoot();
  }

  async listDays(): Promise<string[]> {
    const root = await this.resolveDataRoot();
    const stat = await this.statOrThrow(root);
    if (this.index && this.index.mtimeMs === stat.mtimeMs) return this.index.days;
    const entries = await this.readDirOrThrow(root);
    const days: string[] = [];
    for (const entry of entries) {
      if (!entry.isDirectory() || !DAY_NAME.test(entry.name) || !isCalendarDate(entry.name)) continue;
      if (await isRegularFile(path.join(root, entry.name, 'summary.json'))) days.push(entry.name);
    }
    days.sort();
    this.index = { mtimeMs: stat.mtimeMs, days };
    return days;
  }

  async readJson(date: string, file: 'summary.json'): Promise<JsonRead> {
    const filePath = await this.safePath(date, file);
    if (!filePath) return { kind: 'missing' };
    let stat;
    try {
      stat = await fs.stat(filePath);
    } catch {
      return { kind: 'missing' };
    }
    const cached = this.jsonCache.get(filePath);
    if (!stat.isFile()) return { kind: 'missing' };
    if (cached && cached.size === stat.size && cached.mtimeMs === stat.mtimeMs) return cached.read;
    let read: JsonRead;
    try {
      const text = await readRegularFile(filePath);
      read = text === undefined ? { kind: 'missing' } : { kind: 'ok', value: JSON.parse(text) };
    } catch (error) {
      read = { kind: 'invalid', reason: error instanceof SyntaxError ? 'not valid JSON' : 'unreadable' };
    }
    this.jsonCache.set(filePath, { size: stat.size, mtimeMs: stat.mtimeMs, read });
    return read;
  }

  async readText(date: string, file: 'summary.md'): Promise<string | undefined> {
    const filePath = await this.safePath(date, file);
    if (!filePath) return undefined;
    try {
      return await readRegularFile(filePath);
    } catch {
      return undefined;
    }
  }

  async listSampleCategories(date: string): Promise<string[]> {
    const dir = await this.safePath(date, 'samples');
    if (!dir) return [];
    let entries: Dirent[];
    try {
      entries = await fs.readdir(dir, { withFileTypes: true });
    } catch {
      return [];
    }
    return entries
      .filter((e) => e.isFile())
      .map((e) => CATEGORY_FILE.exec(e.name)?.[1])
      .filter((c): c is string => c !== undefined)
      .sort();
  }

  async readSamples(date: string, category: string): Promise<JsonRead> {
    if (!SAMPLE_CATEGORY.test(category) || category === 'workouts') {
      throw new Error(`Refusing sample category: ${JSON.stringify(category)}`);
    }
    const filePath = await this.safePath(date, `samples/${category}.json`);
    if (!filePath) return { kind: 'missing' };
    try {
      if (!(await fs.stat(filePath)).isFile()) return { kind: 'missing' };
      return { kind: 'ok', value: JSON.parse(await fs.readFile(filePath, 'utf8')) };
    } catch (error) {
      return { kind: 'invalid', reason: error instanceof SyntaxError ? 'not valid JSON' : 'unreadable' };
    }
  }

  async readWorkoutTimes(date: string, id: string, type: string): Promise<WorkoutTimesRead> {
    const relative = workoutFilePath(id, type);
    if (!relative) return { kind: 'missing' };
    const filePath = await this.safePath(date, relative);
    if (!filePath) return { kind: 'missing' };
    let handle;
    try {
      handle = await fs.open(filePath, OPEN_FLAGS);
    } catch {
      return { kind: 'missing' };
    }
    try {
      const stat = await handle.stat();
      if (!stat.isFile()) return { kind: 'missing' };
      if (stat.size > MAX_WORKOUT_FILE_BYTES) return WORKOUT_FILE_TOO_LARGE;
      const buffer = Buffer.alloc(Math.min(stat.size, MAX_WORKOUT_FILE_BYTES) + 1);
      const { bytesRead } = await handle.read(buffer, 0, buffer.length, 0);
      if (bytesRead > MAX_WORKOUT_FILE_BYTES) return WORKOUT_FILE_TOO_LARGE;
      return pickWorkoutTimes(buffer.subarray(0, bytesRead).toString('utf8'), id);
    } catch {
      return { kind: 'invalid', reason: 'unreadable' };
    } finally {
      await handle.close();
    }
  }

  private async safePath(date: string, relative: string): Promise<string | undefined> {
    if (!DAY_NAME.test(date) || !(ALLOWED_FILES.has(relative) || relative === 'samples' || SAMPLE_FILE.test(relative) || WORKOUT_FILE.test(relative))) {
      throw new Error(`Refusing unsafe path component: ${JSON.stringify(date)}/${JSON.stringify(relative)}`);
    }
    const root = await this.resolveDataRoot();
    const candidate = path.join(root, date, relative);
    let real: string;
    try {
      real = await fs.realpath(candidate);
    } catch {
      return undefined;
    }
    return real === candidate && isInside(root, real) ? real : undefined;
  }

  private async resolveDataRoot(): Promise<string> {
    if (this.dataRoot) return this.dataRoot;
    const base = await this.realDirOrThrow(this.configuredPath);
    let dataRoot: string;
    if (this.subdir !== undefined) {
      const joined = path.resolve(base, this.subdir);
      if (!isInside(base, joined) && joined !== base) {
        throw new SourceError(
          `The subfolder ${this.subdir} is outside ${this.configuredPath}.`,
          'Set PULSECOMMIT_SUBDIR to a folder inside PULSECOMMIT_PATH.',
        );
      }
      dataRoot = await this.realDirOrThrow(joined);
      if (!isInside(base, dataRoot) && dataRoot !== base) {
        throw new SourceError(
          `The subfolder ${this.subdir} resolves outside ${this.configuredPath}.`,
          'Set PULSECOMMIT_SUBDIR to a folder inside PULSECOMMIT_PATH.',
        );
      }
    } else {
      dataRoot = await detectDataRoot(base, this.configuredPath);
    }
    this.dataRoot = dataRoot;
    return dataRoot;
  }

  private async realDirOrThrow(target: string): Promise<string> {
    const real = await fs.realpath(target).catch(() => undefined);
    const stat = real ? await fs.stat(real).catch(() => undefined) : undefined;
    if (real && stat?.isDirectory()) return real;
    throw new SourceError(
      `The export folder ${target} does not exist or cannot be read.`,
      `Check PULSECOMMIT_PATH (currently ${this.configuredPath}).`,
    );
  }

  private async statOrThrow(target: string) {
    try {
      return await fs.stat(target);
    } catch {
      this.dataRoot = undefined;
      throw new SourceError(
        `The export folder ${target} can no longer be read.`,
        `Check PULSECOMMIT_PATH (currently ${this.configuredPath}).`,
      );
    }
  }

  private async readDirOrThrow(target: string): Promise<Dirent[]> {
    try {
      return await fs.readdir(target, { withFileTypes: true });
    } catch {
      throw new SourceError(
        `The export folder ${target} cannot be listed.`,
        `Check PULSECOMMIT_PATH (currently ${this.configuredPath}).`,
      );
    }
  }
}

const OPEN_FLAGS = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);

async function readRegularFile(filePath: string): Promise<string | undefined> {
  const handle = await fs.open(filePath, OPEN_FLAGS);
  try {
    if (!(await handle.stat()).isFile()) return undefined;
    return await handle.readFile('utf8');
  } finally {
    await handle.close();
  }
}

function isInside(root: string, candidate: string): boolean {
  const relative = path.relative(root, candidate);
  return relative !== '' && !relative.startsWith('..') && !path.isAbsolute(relative);
}

async function isRegularFile(target: string): Promise<boolean> {
  try {
    return (await fs.lstat(target)).isFile();
  } catch {
    return false;
  }
}

async function holdsDayFolders(dir: string, entries: Dirent[]): Promise<boolean> {
  for (const entry of entries) {
    if (entry.isDirectory() && DAY_NAME.test(entry.name)) {
      if (await isRegularFile(path.join(dir, entry.name, 'summary.json'))) return true;
    }
  }
  return false;
}

async function detectDataRoot(base: string, configuredPath: string): Promise<string> {
  const found: string[] = [];
  let level = [base];
  for (let depth = 0; depth <= MAX_DETECT_DEPTH && level.length > 0; depth++) {
    const next: string[] = [];
    for (const dir of level) {
      let entries: Dirent[];
      try {
        entries = await fs.readdir(dir, { withFileTypes: true });
      } catch {
        continue;
      }
      if (await holdsDayFolders(dir, entries)) {
        found.push(dir);
        continue;
      }
      for (const entry of entries) {
        if (!entry.isDirectory() || entry.name.startsWith('.') || entry.name === 'node_modules') continue;
        next.push(path.join(dir, entry.name));
      }
    }
    level = next;
  }
  if (found.length === 1) return found[0] as string;
  if (found.length === 0) {
    throw new SourceError(
      `No YYYY-MM-DD folders with a summary.json were found in ${configuredPath} or two levels below it.`,
      'Point PULSECOMMIT_PATH at a clone of the export repository, or set PULSECOMMIT_SUBDIR.',
    );
  }
  const candidates = found.map((dir) => path.relative(base, dir) || '.').sort();
  throw new SourceError(
    `More than one folder in ${configuredPath} holds exported days: ${candidates.join(', ')}.`,
    `Set PULSECOMMIT_SUBDIR to one of: ${candidates.join(', ')}.`,
  );
}
