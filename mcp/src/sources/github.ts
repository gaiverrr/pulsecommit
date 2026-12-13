import { ToolError } from '../errors.js';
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

export const GITHUB_API = 'https://api.github.com';
export const TREE_TTL_MS = 60_000;
export const MAX_CONCURRENT_REQUESTS = 6;
export const BLOB_CACHE_BYTES = 64 * 1024 * 1024;
export const MAX_CACHED_SUBTREES = 2048;

export function isValidGitHubRepo(value: string): boolean {
  const match = /^([A-Za-z0-9-]+)\/([A-Za-z0-9._-]+)$/.exec(value);
  return match !== null && match[2] !== '.' && match[2] !== '..';
}

export function isValidGitHubRef(value: string): boolean {
  if (!/^[A-Za-z0-9._/-]+$/.test(value) || value.includes('..')) return false;
  return value.split('/').every((segment) => segment !== '' && segment !== '.');
}

const DAY_NAME = /^\d{4}-\d{2}-\d{2}$/;
const CATEGORY_FILE = /^([a-z0-9_]+)\.json$/;
const SAMPLE_CATEGORY = /^[a-z0-9_]+$/;
const SAMPLE_FILE = /^samples\/[a-z0-9_]+\.json$/;
const ALLOWED_FILES = new Set(['summary.json', 'summary.md']);
const OBJECT_SHA = /^[0-9a-f]{40}(?:[0-9a-f]{24})?$/;
const SYMLINK_MODE = '120000';
const MAX_DETECT_DEPTH = 2;

export interface GitHubSourceOptions {
  repo: string;
  token: string;
  ref?: string;
  subdir?: string;
  fetch?: typeof fetch;
  now?: () => number;
  blobCacheBytes?: number;
  maxSubtrees?: number;
}

interface Entry {
  type: 'blob' | 'tree';
  sha: string;
  size?: number;
}

type Dir = Map<string, Entry>;

interface Snapshot {
  etag?: string;
  rootSha: string;
  dirs?: Map<string, Dir>;
  fetchedAt: number;
}

interface ApiResponse {
  status: number;
  etag?: string;
  body: unknown;
}

interface TreeItem {
  path?: unknown;
  mode?: unknown;
  type?: unknown;
  sha?: unknown;
  size?: unknown;
}

class Limiter {
  private active = 0;
  private readonly waiting: (() => void)[] = [];

  constructor(private readonly max: number) {}

  async run<T>(task: () => Promise<T>): Promise<T> {
    if (this.active < this.max) this.active++;
    else await new Promise<void>((resolve) => this.waiting.push(resolve));
    try {
      return await task();
    } finally {
      const next = this.waiting.shift();
      if (next) next();
      else this.active--;
    }
  }
}

export class GitHubSource implements ExportSource {
  readonly kind = 'github' as const;
  readonly openWorld = true;

  private readonly repo: string;
  private readonly token: string;
  private readonly subdir?: string;
  private readonly fetchImpl: typeof fetch;
  private readonly now: () => number;
  private readonly limiter = new Limiter(MAX_CONCURRENT_REQUESTS);
  private readonly blobCacheBytes: number;
  private readonly maxSubtrees: number;
  private ref?: string;
  private refRequest?: Promise<string>;
  private snapshotRequest?: Promise<Snapshot>;
  private current?: Snapshot;
  private root?: { rootSha: string; path: string };
  private index?: { rootSha: string; days: string[] };
  private readonly subtrees = new Map<string, Promise<Dir>>();
  private readonly blobs = new Map<string, string>();
  private readonly pendingBlobs = new Map<string, Promise<string>>();
  private blobBytes = 0;

  constructor(options: GitHubSourceOptions) {
    if (!isValidGitHubRepo(options.repo)) throw new Error('Invalid GitHub repository name.');
    if (options.ref !== undefined && !isValidGitHubRef(options.ref)) throw new Error('Invalid GitHub ref.');
    this.repo = options.repo;
    this.token = options.token;
    this.ref = options.ref;
    this.subdir = options.subdir;
    this.fetchImpl = options.fetch ?? globalThis.fetch;
    this.now = options.now ?? Date.now;
    this.blobCacheBytes = options.blobCacheBytes ?? BLOB_CACHE_BYTES;
    this.maxSubtrees = options.maxSubtrees ?? MAX_CACHED_SUBTREES;
  }

  async describe(): Promise<string> {
    const snapshot = await this.snapshot();
    const root = await this.dataRoot(snapshot);
    return `${this.repo}@${this.ref}${root === '' ? '' : `/${root}`}`;
  }

  async revision(): Promise<string> {
    return (await this.snapshot()).rootSha;
  }

  async listDays(): Promise<string[]> {
    const snapshot = await this.snapshot();
    if (this.index && this.index.rootSha === snapshot.rootSha) return this.index.days;
    const root = await this.dataRoot(snapshot);
    const entries = (await this.dir(snapshot, root)) ?? new Map<string, Entry>();
    const candidates = [...entries]
      .filter(([name, entry]) => entry.type === 'tree' && DAY_NAME.test(name) && isCalendarDate(name))
      .map(([name]) => name);
    const present = await Promise.all(
      candidates.map(async (name) => (await this.dir(snapshot, join(root, name)))?.get('summary.json')?.type === 'blob'),
    );
    const days = candidates.filter((_, i) => present[i]).sort();
    this.index = { rootSha: snapshot.rootSha, days };
    return days;
  }

  async readJson(date: string, file: 'summary.json'): Promise<JsonRead> {
    const entry = await this.fileEntry(date, file);
    if (!entry) return { kind: 'missing' };
    return parseJson(await this.blob(entry.sha));
  }

  async readText(date: string, file: 'summary.md'): Promise<string | undefined> {
    const entry = await this.fileEntry(date, file);
    return entry ? this.blob(entry.sha) : undefined;
  }

  async listSampleCategories(date: string): Promise<string[]> {
    checkPath(date, 'samples');
    const snapshot = await this.snapshot();
    const root = await this.dataRoot(snapshot);
    const dir = await this.dir(snapshot, join(root, date, 'samples'));
    if (!dir) return [];
    return [...dir]
      .filter(([, entry]) => entry.type === 'blob')
      .map(([name]) => CATEGORY_FILE.exec(name)?.[1])
      .filter((c): c is string => c !== undefined)
      .sort();
  }

  async readSamples(date: string, category: string): Promise<JsonRead> {
    if (!SAMPLE_CATEGORY.test(category) || category === 'workouts') {
      throw new Error(`Refusing sample category: ${JSON.stringify(category)}`);
    }
    const entry = await this.fileEntry(date, `samples/${category}.json`);
    if (!entry) return { kind: 'missing' };
    return parseJson(await this.blob(entry.sha));
  }

  async readWorkoutTimes(date: string, id: string, type: string): Promise<WorkoutTimesRead> {
    const relative = workoutFilePath(id, type);
    if (!relative) return { kind: 'missing' };
    const entry = await this.fileEntry(date, relative);
    if (!entry) return { kind: 'missing' };
    if (entry.size !== undefined && entry.size > MAX_WORKOUT_FILE_BYTES) return WORKOUT_FILE_TOO_LARGE;
    const text = await this.boundedBlob(entry.sha, MAX_WORKOUT_FILE_BYTES);
    return text === undefined ? WORKOUT_FILE_TOO_LARGE : pickWorkoutTimes(text, id);
  }

  private async fileEntry(date: string, relative: string): Promise<Entry | undefined> {
    checkPath(date, relative);
    const snapshot = await this.snapshot();
    const root = await this.dataRoot(snapshot);
    const parts = relative.split('/');
    const name = parts.pop() as string;
    const dir = await this.dir(snapshot, join(root, date, ...parts));
    const entry = dir?.get(name);
    return entry?.type === 'blob' ? entry : undefined;
  }

  private async snapshot(): Promise<Snapshot> {
    if (this.current && this.now() - this.current.fetchedAt < TREE_TTL_MS) return this.current;
    if (!this.snapshotRequest) {
      this.snapshotRequest = this.loadSnapshot().finally(() => {
        this.snapshotRequest = undefined;
      });
    }
    return this.snapshotRequest;
  }

  private async loadSnapshot(): Promise<Snapshot> {
    const ref = await this.resolveRef();
    const previous = this.current;
    const response = await this.get(
      `/repos/${this.repoPath()}/git/trees/${encodeURIComponent(ref)}?recursive=1`,
      previous?.etag ? { 'If-None-Match': previous.etag } : {},
    );
    const fetchedAt = this.now();
    if (response.status === 304 && previous) {
      this.current = { ...previous, fetchedAt };
      return this.current;
    }
    const body = response.body as { sha?: unknown; tree?: unknown; truncated?: unknown };
    if (typeof body?.sha !== 'string' || !OBJECT_SHA.test(body.sha) || !Array.isArray(body.tree)) {
      throw this.unexpectedResponse();
    }
    this.current = {
      etag: response.etag,
      rootSha: body.sha,
      dirs: body.truncated === true ? undefined : buildDirs(body.tree as TreeItem[]),
      fetchedAt,
    };
    return this.current;
  }

  private async resolveRef(): Promise<string> {
    if (this.ref !== undefined) return this.ref;
    if (!this.refRequest) {
      this.refRequest = this.get(`/repos/${this.repoPath()}`).then((response) => {
        const branch = (response.body as { default_branch?: unknown })?.default_branch;
        if (typeof branch !== 'string' || !isValidGitHubRef(branch)) throw this.unexpectedResponse();
        this.ref = branch;
        return branch;
      });
      this.refRequest.catch(() => {
        this.refRequest = undefined;
      });
    }
    return this.refRequest;
  }

  private async dir(snapshot: Snapshot, dirPath: string): Promise<Dir | undefined> {
    if (snapshot.dirs) return snapshot.dirs.get(dirPath);
    let current = await this.subtree(snapshot.rootSha);
    if (dirPath === '') return current;
    for (const name of dirPath.split('/')) {
      const entry = current.get(name);
      if (entry?.type !== 'tree') return undefined;
      current = await this.subtree(entry.sha);
    }
    return current;
  }

  private subtree(sha: string): Promise<Dir> {
    const cached = this.subtrees.get(sha);
    if (cached) {
      this.subtrees.delete(sha);
      this.subtrees.set(sha, cached);
      return cached;
    }
    const request = this.get(`/repos/${this.repoPath()}/git/trees/${sha}`).then((response) => {
      const tree = (response.body as { tree?: unknown })?.tree;
      if (!Array.isArray(tree)) throw this.unexpectedResponse();
      return buildDirs(tree as TreeItem[]).get('') ?? new Map<string, Entry>();
    });
    this.subtrees.set(sha, request);
    request.catch(() => this.subtrees.delete(sha));
    for (const oldest of this.subtrees.keys()) {
      if (this.subtrees.size <= this.maxSubtrees) break;
      this.subtrees.delete(oldest);
    }
    return request;
  }

  private async dataRoot(snapshot: Snapshot): Promise<string> {
    if (this.root && this.root.rootSha === snapshot.rootSha) return this.root.path;
    const path = this.subdir !== undefined ? await this.checkSubdir(snapshot, this.subdir) : await this.detectDataRoot(snapshot);
    this.root = { rootSha: snapshot.rootSha, path };
    return path;
  }

  private async checkSubdir(snapshot: Snapshot, subdir: string): Promise<string> {
    const parts = subdir.split('/').filter((p) => p !== '' && p !== '.');
    if (parts.includes('..')) {
      throw new SourceError(`The subfolder ${subdir} is outside ${this.repo}.`, 'Set PULSECOMMIT_SUBDIR to a folder inside the repository.');
    }
    const path = parts.join('/');
    if (!(await this.dir(snapshot, path))) {
      throw new SourceError(`The subfolder ${subdir} does not exist in ${this.repo}@${this.ref}.`, `Check PULSECOMMIT_SUBDIR (currently ${subdir}).`);
    }
    return path;
  }

  private async holdsDayFolders(snapshot: Snapshot, dirPath: string, entries: Dir): Promise<boolean> {
    for (const [name, entry] of entries) {
      if (entry.type !== 'tree' || !DAY_NAME.test(name)) continue;
      if ((await this.dir(snapshot, join(dirPath, name)))?.get('summary.json')?.type === 'blob') return true;
    }
    return false;
  }

  private async detectDataRoot(snapshot: Snapshot): Promise<string> {
    const found: string[] = [];
    let level = [''];
    for (let depth = 0; depth <= MAX_DETECT_DEPTH && level.length > 0; depth++) {
      const next: string[] = [];
      for (const dirPath of level) {
        const entries = await this.dir(snapshot, dirPath);
        if (!entries) continue;
        if (await this.holdsDayFolders(snapshot, dirPath, entries)) {
          found.push(dirPath);
          continue;
        }
        for (const [name, entry] of entries) {
          if (entry.type !== 'tree' || name.startsWith('.') || name === 'node_modules') continue;
          next.push(join(dirPath, name));
        }
      }
      level = next;
    }
    if (found.length === 1) return found[0] as string;
    if (found.length === 0) {
      throw new SourceError(
        `No YYYY-MM-DD folders with a summary.json were found in ${this.repo}@${this.ref} or two levels below it.`,
        'Check PULSECOMMIT_GITHUB_REPO and PULSECOMMIT_GITHUB_REF, or set PULSECOMMIT_SUBDIR.',
      );
    }
    const candidates = found.map((dir) => dir || '.').sort();
    throw new SourceError(
      `More than one folder in ${this.repo}@${this.ref} holds exported days: ${candidates.join(', ')}.`,
      `Set PULSECOMMIT_SUBDIR to one of: ${candidates.join(', ')}.`,
    );
  }

  private blob(sha: string): Promise<string> {
    const cached = this.blobs.get(sha);
    if (cached !== undefined) {
      this.blobs.delete(sha);
      this.blobs.set(sha, cached);
      return Promise.resolve(cached);
    }
    const pending = this.pendingBlobs.get(sha);
    if (pending) return pending;
    const request = this.get(`/repos/${this.repoPath()}/git/blobs/${sha}`)
      .then((response) => {
        const text = decodeBlob(response.body);
        if (text === undefined) throw this.unexpectedResponse();
        this.remember(sha, text);
        return text;
      })
      .finally(() => this.pendingBlobs.delete(sha));
    this.pendingBlobs.set(sha, request);
    return request;
  }

  private async boundedBlob(sha: string, maxBytes: number): Promise<string | undefined> {
    const cached = this.blobs.get(sha);
    if (cached !== undefined) return Buffer.byteLength(cached) > maxBytes ? undefined : cached;
    const response = await this.get(`/repos/${this.repoPath()}/git/blobs/${sha}`);
    const body = response.body as { size?: unknown; content?: unknown } | undefined;
    if (typeof body?.size === 'number' && body.size > maxBytes) return undefined;
    if (typeof body?.content === 'string' && body.content.length > maxBytes * 2) return undefined;
    const text = decodeBlob(response.body);
    if (text === undefined) throw this.unexpectedResponse();
    if (Buffer.byteLength(text) > maxBytes) return undefined;
    this.remember(sha, text);
    return text;
  }

  private remember(sha: string, text: string): void {
    const size = Buffer.byteLength(text);
    if (size > this.blobCacheBytes) return;
    this.blobs.set(sha, text);
    this.blobBytes += size;
    for (const [oldSha, oldText] of this.blobs) {
      if (this.blobBytes <= this.blobCacheBytes) break;
      this.blobs.delete(oldSha);
      this.blobBytes -= Buffer.byteLength(oldText);
    }
  }

  private repoPath(): string {
    return this.repo.split('/').map(encodeURIComponent).join('/');
  }

  private get(path: string, extraHeaders: Record<string, string> = {}): Promise<ApiResponse> {
    return this.limiter.run(async () => {
      let response: Response;
      try {
        response = await this.fetchImpl(`${GITHUB_API}${path}`, {
          method: 'GET',
          redirect: 'manual',
          headers: {
            Accept: 'application/vnd.github+json',
            Authorization: `Bearer ${this.token}`,
            'User-Agent': 'pulsecommit-mcp',
            'X-GitHub-Api-Version': '2022-11-28',
            ...extraHeaders,
          },
        });
      } catch (error) {
        if (error instanceof ToolError) throw error;
        throw new SourceError('Cannot reach api.github.com.', 'Check the network connection, then try again.');
      }
      if ((response.type as string) === 'opaqueredirect' || (response.status >= 300 && response.status < 400 && response.status !== 304)) {
        throw new SourceError(
          `GitHub reports that ${this.repo} moved or was renamed.`,
          'Update PULSECOMMIT_GITHUB_REPO to the new owner/repo. The server does not follow redirects.',
        );
      }
      if (response.status === 304) return { status: 304, etag: response.headers.get('etag') ?? undefined, body: undefined };
      if (response.status !== 200) throw this.statusError(response, await response.text().catch(() => ''));
      let body: unknown;
      try {
        body = await response.json();
      } catch {
        throw this.unexpectedResponse();
      }
      return { status: 200, etag: response.headers.get('etag') ?? undefined, body };
    });
  }

  private statusError(response: Response, body: string): Error {
    const { status, headers } = response;
    const remaining = headers.get('x-ratelimit-remaining');
    const retryAfter = headers.get('retry-after');
    if (status === 429 || (status === 403 && (remaining === '0' || retryAfter !== null || /rate limit/i.test(body)))) {
      return new ToolError('github_rate_limited', `GitHub rate limit reached while reading ${this.repo} (HTTP ${status}).`, this.resetHint(headers));
    }
    const tokenHint = `Set PULSECOMMIT_GITHUB_TOKEN to a fine-grained token with Contents: Read-only on ${this.repo}.`;
    if (status === 401) return new ToolError('github_auth', `GitHub rejected the token for ${this.repo} (HTTP 401).`, tokenHint);
    if (status === 403) return new ToolError('github_auth', `GitHub refused access to ${this.repo} (HTTP 403).`, tokenHint);
    if (status === 404) {
      return new ToolError(
        'github_auth',
        `GitHub returned HTTP 404 for ${this.repo}${this.ref === undefined ? '' : `@${this.ref}`}.`,
        `Check PULSECOMMIT_GITHUB_REPO and PULSECOMMIT_GITHUB_REF. ${tokenHint}`,
      );
    }
    if (status === 409) return new SourceError(`${this.repo} has no commits yet.`, 'Run an export from the app, then try again.');
    return new SourceError(`api.github.com answered HTTP ${status}.`, 'Try again in a few minutes.');
  }

  private resetHint(headers: Headers): string {
    const reset = Number(headers.get('x-ratelimit-reset'));
    const retryAfter = Number(headers.get('retry-after'));
    let at: number | undefined;
    if (headers.get('retry-after') !== null && Number.isFinite(retryAfter) && retryAfter >= 0) at = this.now() + retryAfter * 1000;
    else if (headers.get('x-ratelimit-reset') !== null && Number.isFinite(reset) && reset > 0) at = reset * 1000;
    if (at === undefined) return 'Wait a few minutes, then try again. The server does not retry on its own.';
    return `The limit resets at ${new Date(at).toISOString().replace(/\.\d{3}Z$/, 'Z')}. The server does not retry on its own.`;
  }

  private unexpectedResponse(): SourceError {
    return new SourceError('api.github.com sent a response this server cannot read.', 'Try again in a few minutes.');
  }
}

function checkPath(date: string, relative: string): void {
  if (!DAY_NAME.test(date) || !(ALLOWED_FILES.has(relative) || relative === 'samples' || SAMPLE_FILE.test(relative) || WORKOUT_FILE.test(relative))) {
    throw new Error(`Refusing unsafe path component: ${JSON.stringify(date)}/${JSON.stringify(relative)}`);
  }
}

function join(...parts: string[]): string {
  return parts.filter((p) => p !== '').join('/');
}

function parseJson(text: string): JsonRead {
  try {
    return { kind: 'ok', value: JSON.parse(text) };
  } catch {
    return { kind: 'invalid', reason: 'not valid JSON' };
  }
}

function decodeBlob(body: unknown): string | undefined {
  const blob = body as { content?: unknown; encoding?: unknown } | undefined;
  if (typeof blob?.content !== 'string') return undefined;
  if (blob.encoding === 'base64') return Buffer.from(blob.content, 'base64').toString('utf8');
  if (blob.encoding === 'utf-8') return blob.content;
  return undefined;
}

function buildDirs(items: TreeItem[]): Map<string, Dir> {
  const dirs = new Map<string, Dir>([['', new Map()]]);
  const ensure = (dirPath: string): Dir => {
    let dir = dirs.get(dirPath);
    if (!dir) {
      dir = new Map();
      dirs.set(dirPath, dir);
    }
    return dir;
  };
  for (const item of items) {
    if (typeof item.path !== 'string' || typeof item.sha !== 'string' || !OBJECT_SHA.test(item.sha)) continue;
    if (item.type !== 'blob' && item.type !== 'tree') continue;
    if (item.mode === SYMLINK_MODE) continue;
    const parts = item.path.split('/');
    if (parts.some((p) => p === '' || p === '.' || p === '..')) continue;
    const name = parts.pop() as string;
    const size = item.type === 'blob' && typeof item.size === 'number' && Number.isFinite(item.size) ? item.size : undefined;
    ensure(parts.join('/')).set(name, size === undefined ? { type: item.type, sha: item.sha } : { type: item.type, sha: item.sha, size });
    if (item.type === 'tree') ensure(item.path);
  }
  return dirs;
}
