import { ToolError } from '../../../mcp/src/errors.js';
import { runtime } from '../runtime.js';
import type { CachedObject, CacheReply } from '../state.js';
import { decodeBlobEnvelope, summaryShas, treeTruncated, type WarmConfig } from './github-objects.js';

export const DEFAULT_SUBREQUEST_BUDGET = 40;
export const MIN_SUBREQUEST_BUDGET = 5;
export const MAX_SUBREQUEST_BUDGET = 900;
const LOOKUP_CHUNK = 100;
async function getAll(cache: BlobCache, shas: string[]): Promise<Record<string, CachedObject>> {
  const found: Record<string, CachedObject> = {};
  let pending = shas;
  while (pending.length > 0) {
    let reply: CacheReply;
    try {
      reply = await cache.cacheGet(pending);
    } catch {
      return found;
    }
    Object.assign(found, reply.found);
    if (reply.deferred.length >= pending.length) return found;
    pending = reply.deferred;
  }
  return found;
}

const IMMUTABLE_OBJECT = /\/git\/(blobs|trees)\/([0-9a-f]{40}(?:[0-9a-f]{24})?)$/;
const REF_TREE = /\/git\/trees\/[^/?]+\?recursive=1$/;

export interface BlobCache {
  cacheGet(shas: string[]): Promise<CacheReply>;
  cachePut(sha: string, kind: 'blob' | 'tree', text: string): Promise<boolean>;
  cacheMissing(shas: string[]): Promise<number>;
  requestWarm(config: WarmConfig): Promise<void>;
}

export interface ReadBudget {
  limit: number;
  used: number;
  overhead: number;
  cacheHits: number;
  stored: number;
  exhausted: boolean;
}

export interface CachingOptions {
  prefetchSummaries?: boolean;
  subdir?: string;
  warm?: WarmConfig;
}

export function parseBudget(value: string | undefined): number {
  const parsed = Number(value);
  if (value === undefined || !Number.isInteger(parsed) || parsed < 1) return DEFAULT_SUBREQUEST_BUDGET;
  return Math.min(Math.max(parsed, MIN_SUBREQUEST_BUDGET), MAX_SUBREQUEST_BUDGET);
}

export function newBudget(limit: number): ReadBudget {
  return { limit, used: 0, overhead: 0, cacheHits: 0, stored: 0, exhausted: false };
}

class LookupBatcher {
  private waiting: { sha: string; resolve: (found: CachedObject | undefined) => void }[] = [];
  private scheduled = false;

  constructor(private readonly cache: BlobCache) {}

  get(sha: string): Promise<CachedObject | undefined> {
    return new Promise((resolve) => {
      this.waiting.push({ sha, resolve });
      if (this.scheduled) return;
      this.scheduled = true;
      setTimeout(() => void this.flush(), 0);
    });
  }

  private async flush(): Promise<void> {
    const batch = this.waiting;
    this.waiting = [];
    this.scheduled = false;
    const found = await getAll(this.cache, [...new Set(batch.map((entry) => entry.sha))]);
    for (const entry of batch) entry.resolve(found[entry.sha]);
  }
}

function blobResponse(text: string): Response {
  const envelope = { encoding: 'utf-8', content: text };
  return {
    status: 200,
    ok: true,
    type: 'default',
    headers: new Headers(),
    json: async () => envelope,
    text: async () => JSON.stringify(envelope),
  } as unknown as Response;
}

function replay(found: CachedObject): Response {
  return found.kind === 'blob' ? blobResponse(found.text) : new Response(found.text, { status: 200, headers: { 'content-type': 'application/json' } });
}

export function cachingFetch(cache: BlobCache, budget: ReadBudget, options: CachingOptions = {}): typeof fetch {
  const lookups = new LookupBatcher(cache);
  const local = new Map<string, CachedObject>();
  let summaries: string[] | undefined;
  let summarySet = new Set<string>();
  let prefetch: Promise<void> | undefined;
  let exhaustion: Promise<ToolError> | undefined;
  const inFlight = new Set<Promise<void>>();

  async function loadSummaries(shas: string[]): Promise<void> {
    for (let start = 0; start < shas.length; start += LOOKUP_CHUNK) {
      const found = await getAll(cache, shas.slice(start, start + LOOKUP_CHUNK));
      for (const [sha, object] of Object.entries(found)) local.set(sha, object);
    }
  }

  async function lookup(sha: string): Promise<CachedObject | undefined> {
    if (options.prefetchSummaries && summaries && summarySet.has(sha)) {
      prefetch ??= loadSummaries(summaries);
      await prefetch;
      return local.get(sha);
    }
    return lookups.get(sha);
  }

  async function describeExhaustion(): Promise<ToolError> {
    if (options.warm) await cache.requestWarm(options.warm).catch(() => {});
    await Promise.allSettled([...inFlight]);
    if (budget.stored === 0 && budget.cacheHits === 0) {
      return new ToolError(
        'read_budget_exhausted',
        `This call used its budget of ${budget.limit} GitHub requests before any file could be read or cached.`,
        `Repeating the call will not get further. Raise SUBREQUEST_BUDGET on the Worker (now ${budget.limit}), or report this as a bug.`,
      );
    }
    let estimate = '';
    if (summaries) {
      const missing = await cache.cacheMissing(summaries).catch(() => undefined);
      if (missing !== undefined) {
        const perCall = Math.max(1, budget.limit - Math.max(1, budget.overhead));
        const calls = Math.max(1, Math.ceil(missing / perCall));
        estimate = ` ${missing} of ${summaries.length} day summaries are not cached yet: about ${calls} more ${calls === 1 ? 'call' : 'calls'} to read every day.`;
      }
    }
    return new ToolError(
      'read_budget_exhausted',
      `This call used its budget of ${budget.limit} GitHub requests before it could finish. ${budget.stored} files read in this call are cached.${estimate}`,
      `Repeat the same call now. Cached files are not requested again, so each repeat gets further until the call completes.${
        options.warm ? ' The Worker also keeps filling the cache in the background, so a repeat after a minute needs fewer calls.' : ''
      }`,
    );
  }

  async function read(input: RequestInfo | URL, init: RequestInit | undefined): Promise<Response> {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url;
    const immutable = IMMUTABLE_OBJECT.exec(url);
    const kind = immutable?.[1] === 'blobs' ? 'blob' : 'tree';
    const sha = immutable?.[2];
    if (sha !== undefined) {
      const cached = await lookup(sha);
      if (cached !== undefined) {
        budget.cacheHits += 1;
        return replay(cached);
      }
    }
    if (budget.used >= budget.limit) {
      budget.exhausted = true;
      exhaustion ??= describeExhaustion();
      throw await exhaustion;
    }
    budget.used += 1;
    if (sha === undefined) budget.overhead += 1;
    let release: () => void = () => {};
    const marker = new Promise<void>((resolve) => {
      release = resolve;
    });
    inFlight.add(marker);
    try {
      return await fetchAndStore(input, init, url, sha, kind);
    } finally {
      release();
      inFlight.delete(marker);
    }
  }

  async function fetchAndStore(
    input: RequestInfo | URL,
    init: RequestInit | undefined,
    url: string,
    sha: string | undefined,
    kind: 'blob' | 'tree',
  ): Promise<Response> {
    const response = await runtime.fetch(input, init);
    if (response.status !== 200) return response;
    if (sha === undefined) {
      if (!REF_TREE.test(url)) return response;
      const tree = await response.text();
      if (!treeTruncated(tree)) {
        summaries = summaryShas(tree, options.subdir);
        summarySet = new Set(summaries);
      }
      return new Response(tree, { status: 200, headers: response.headers });
    }
    const body = await response.text();
    const text = kind === 'blob' ? decodeBlobEnvelope(body) : body;
    if (text === undefined) return new Response(body, { status: 200, headers: response.headers });
    try {
      if (await cache.cachePut(sha, kind, text)) budget.stored += 1;
    } catch {
      // The cache is an optimisation; a failed write must not fail the read.
    }
    return kind === 'blob' ? blobResponse(text) : new Response(body, { status: 200, headers: response.headers });
  }

  return read;
}
