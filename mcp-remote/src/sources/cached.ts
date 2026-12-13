import { ToolError } from '../../../mcp/src/errors.js';
import { runtime } from '../runtime.js';

export const DEFAULT_SUBREQUEST_BUDGET = 40;
export const MAX_SUBREQUEST_BUDGET = 900;
const IMMUTABLE_OBJECT = /\/git\/(?:blobs|trees)\/([0-9a-f]{40}(?:[0-9a-f]{24})?)$/;

export interface BlobCache {
  cacheGet(shas: string[]): Promise<Record<string, string>>;
  cachePut(sha: string, body: string): Promise<boolean>;
}

export interface ReadBudget {
  limit: number;
  used: number;
  cacheHits: number;
  stored: number;
  exhausted: boolean;
}

export function parseBudget(value: string | undefined): number {
  const parsed = Number(value);
  if (value === undefined || !Number.isInteger(parsed) || parsed < 1) return DEFAULT_SUBREQUEST_BUDGET;
  return Math.min(parsed, MAX_SUBREQUEST_BUDGET);
}

export function newBudget(limit: number): ReadBudget {
  return { limit, used: 0, cacheHits: 0, stored: 0, exhausted: false };
}

class LookupBatcher {
  private waiting: { sha: string; resolve: (body: string | undefined) => void }[] = [];
  private scheduled = false;

  constructor(private readonly cache: BlobCache) {}

  get(sha: string): Promise<string | undefined> {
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
    let found: Record<string, string> = {};
    try {
      found = await this.cache.cacheGet([...new Set(batch.map((entry) => entry.sha))]);
    } catch {
      found = {};
    }
    for (const entry of batch) entry.resolve(found[entry.sha]);
  }
}

export function cachingFetch(cache: BlobCache, budget: ReadBudget): typeof fetch {
  const lookups = new LookupBatcher(cache);
  return async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url;
    const sha = IMMUTABLE_OBJECT.exec(url)?.[1];
    if (sha !== undefined) {
      const cached = await lookups.get(sha);
      if (cached !== undefined) {
        budget.cacheHits += 1;
        return new Response(cached, { status: 200, headers: { 'content-type': 'application/json' } });
      }
    }
    if (budget.used >= budget.limit) {
      budget.exhausted = true;
      throw new ToolError(
        'read_budget_exhausted',
        `This call used its budget of ${budget.limit} GitHub requests before it could finish. ${budget.stored} files read so far are cached.`,
        'Repeat the same call now. Cached files are not requested again, so each repeat gets further until the call completes.',
      );
    }
    budget.used += 1;
    const response = await runtime.fetch(input, init);
    if (sha === undefined || response.status !== 200) return response;
    const body = await response.text();
    try {
      if (await cache.cachePut(sha, body)) budget.stored += 1;
    } catch {
      // The cache is an optimisation; a failed write must not fail the read.
    }
    return new Response(body, { status: 200, headers: response.headers });
  };
}
