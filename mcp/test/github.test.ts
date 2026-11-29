import { readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { describe, expect, test } from 'vitest';
import { GitHubSource, MAX_CONCURRENT_REQUESTS, TREE_TTL_MS } from '../src/sources/github.js';
import { connectSource, errorCode, EXPORT_V1, FIXTURES, MCP_ROOT, type ToolCall } from './helpers.js';
import { FAKE_REPO, FAKE_TOKEN, type FakeGitHub, fakeGitHub } from './githubFake.js';

const RUN = '00000000-0000-4000-8000-0000000000A1';
const RIDE = '00000000-0000-4000-8000-0000000000B2';
const LIFT = '00000000-0000-4000-8000-0000000000C3';
const FULL = { start_date: '2026-05-01', end_date: '2026-05-14' };

const GOLDEN_CALLS: [string, string, Record<string, unknown>][] = [
  ['overview', 'get_overview', {}],
  ['day-2026-05-06', 'get_day', { date: '2026-05-06' }],
  ['day-2026-05-14', 'get_day', { date: '2026-05-14' }],
  ['day-2026-05-06-markdown', 'get_day', { date: '2026-05-06', format: 'markdown' }],
  ['daily-day', 'get_daily_metrics', { metrics: ['steps.total', 'sleep.duration_minutes', 'sleep.sleep_start', 'vo2_max.value'], ...FULL }],
  ['daily-week', 'get_daily_metrics', { metrics: ['steps.total', 'heart_rate.avg', 'nutrition.protein_g'], ...FULL, granularity: 'week' }],
  ['list-workouts', 'list_workouts', FULL],
  ['workout-ride', 'get_workout', { id: RIDE }],
  ['workout-run', 'get_workout', { id: RUN }],
  ['workout-lift', 'get_workout', { id: LIFT }],
  ['samples-heart-rate-hour', 'get_samples', { category: 'heart_rate', date: '2026-05-06', bucket: 'hour' }],
  ['samples-steps-ny', 'get_samples', { category: 'steps', date: '2026-05-12' }],
  ['samples-sleep-range', 'get_samples', { category: 'sleep', date: '2026-05-11', end_date: '2026-05-12' }],
  ['samples-nutrition', 'get_samples', { category: 'nutrition', date: '2026-05-02' }],
  ['samples-activity-rings-hour', 'get_samples', { category: 'activity_rings', date: '2026-05-03', bucket: 'hour' }],
  ['samples-state-of-mind', 'get_samples', { category: 'state_of_mind', date: '2026-05-14' }],
];

const EXTRA_CALLS: [string, Record<string, unknown>][] = [
  ['get_day', {}],
  ['get_day', { date: '2026-05-08' }],
  ['get_daily_metrics', { metrics: ['heart_rate.avg'], granularity: 'month', days: 400 }],
  ['get_workout', { id: '00000000' }],
  ['get_samples', { category: 'workouts', date: '2026-05-03' }],
  ['get_samples', { category: 'vo2_max', date: '2026-05-01' }],
  ['get_samples', { category: '../summary', date: '2026-05-01' }],
];

function pretty(value: unknown): string {
  return `${JSON.stringify(value, null, 2)}\n`;
}

function golden(name: string): string {
  return readFileSync(path.join(MCP_ROOT, 'test', 'golden', `${name}.json`), 'utf8');
}

function source(fake: FakeGitHub, extra: { ref?: string; subdir?: string; now?: () => number } = {}): GitHubSource {
  return new GitHubSource({ repo: FAKE_REPO, token: FAKE_TOKEN, fetch: fake.fetch, ...extra });
}

function status(code: number, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify({ message: 'nope' }), { status: code, headers });
}

describe('GitHub source matches the local goldens', () => {
  test('the parity list covers every golden file', () => {
    const files = readdirSync(path.join(MCP_ROOT, 'test', 'golden')).map((f) => f.replace(/\.json$/, '')).sort();
    expect(GOLDEN_CALLS.map(([name]) => name).sort()).toEqual(files);
  });

  for (const truncated of [false, true]) {
    test(`every golden is identical${truncated ? ' with a truncated tree' : ''}`, async () => {
      const fake = fakeGitHub(EXPORT_V1, { truncated });
      const h = await connectSource(source(fake));
      for (const [name, tool, args] of GOLDEN_CALLS) {
        const r = await h.call(tool, args);
        expect(r.isError, name).toBe(false);
        const expected = name === 'overview' ? golden(name).replace('"source": "local"', '"source": "github"') : golden(name);
        expect(pretty(r.json), name).toBe(expected);
      }
      if (truncated) expect(fake.count('subtree')).toBeGreaterThan(0);
      await h.close();
    });
  }

  test('errors and edge calls match the local source', async () => {
    const local = await connectSource(new (await import('../src/sources/local.js')).LocalSource(EXPORT_V1));
    const remote = await connectSource(source(fakeGitHub(EXPORT_V1)));
    for (const [tool, args] of EXTRA_CALLS) {
      const a = await local.call(tool, args);
      const b = await remote.call(tool, args);
      expect(b.text, `${tool} ${JSON.stringify(args)}`).toBe(a.text);
    }
    await local.close();
    await remote.close();
  });

  test('tools/list marks the GitHub source as open world', async () => {
    const h = await connectSource(source(fakeGitHub(EXPORT_V1)));
    const { tools } = await h.client.listTools();
    for (const tool of tools) expect(tool.annotations).toMatchObject({ readOnlyHint: true, openWorldHint: true });
    await h.close();
  });
});

describe('requests', () => {
  test('every request is a GET to api.github.com with the token only in the Authorization header', async () => {
    const fake = fakeGitHub(EXPORT_V1);
    const h = await connectSource(source(fake));
    for (const [, tool, args] of GOLDEN_CALLS) await h.call(tool, args);
    expect(fake.requests.length).toBeGreaterThan(0);
    for (const r of fake.requests) {
      expect(r.method).toBe('GET');
      expect(new URL(r.url).origin).toBe('https://api.github.com');
      expect(r.url).not.toContain(FAKE_TOKEN);
      expect(r.redirect).toBe('error');
      expect(r.headers.Authorization).toBe(`Bearer ${FAKE_TOKEN}`);
      const others = Object.entries(r.headers).filter(([k]) => k !== 'Authorization');
      expect(JSON.stringify(others)).not.toContain(FAKE_TOKEN);
    }
    await h.close();
  });

  test('one repository lookup, one tree per 60 seconds, and a repeated call makes no blob requests', async () => {
    let clock = 1_000_000;
    const fake = fakeGitHub(EXPORT_V1);
    const h = await connectSource(source(fake, { now: () => clock }));
    const args = { metrics: ['steps.total', 'heart_rate.avg'], ...FULL };
    const first = await h.call('get_daily_metrics', args);
    expect(fake.count('repo')).toBe(1);
    expect(fake.count('tree')).toBe(1);
    expect(fake.count('blob')).toBe(13);
    fake.reset();
    const second = await h.call('get_daily_metrics', args);
    expect(second.text).toBe(first.text);
    expect(fake.requests).toEqual([]);
    clock += TREE_TTL_MS + 1;
    const third = await h.call('get_daily_metrics', args);
    expect(third.text).toBe(first.text);
    expect(fake.count('tree')).toBe(1);
    expect(fake.count('blob')).toBe(0);
    expect(fake.requests.find((r) => r.url.includes('recursive=1'))?.headers['If-None-Match']).toBe(`"${fake.rootSha}"`);
    await h.close();
  });

  test('a configured ref skips the repository lookup', async () => {
    const fake = fakeGitHub(EXPORT_V1, { defaultBranch: 'health/data' });
    const s = source(fake, { ref: 'health/data' });
    expect(await s.listDays()).toHaveLength(13);
    expect(fake.count('repo')).toBe(0);
    expect(fake.requests[0]?.url).toContain('/git/trees/health%2Fdata?recursive=1');
    expect(await s.describe()).toBe(`${FAKE_REPO}@health/data`);
  });

  test(`at most ${MAX_CONCURRENT_REQUESTS} requests run at once`, async () => {
    const fake = fakeGitHub(EXPORT_V1);
    let active = 0;
    let peak = 0;
    const inner = fake.fetch;
    const slow = (async (input: string | URL | Request, init?: RequestInit) => {
      active++;
      peak = Math.max(peak, active);
      await new Promise((resolve) => setTimeout(resolve, 5));
      try {
        return await inner(input, init);
      } finally {
        active--;
      }
    }) as typeof fetch;
    const s = new GitHubSource({ repo: FAKE_REPO, token: FAKE_TOKEN, fetch: slow });
    const days = await s.listDays();
    const reads = await Promise.all(days.flatMap((d) => [s.readJson(d, 'summary.json'), s.readText(d, 'summary.md')]));
    expect(reads.filter((r) => r !== undefined)).toHaveLength(26);
    expect(peak).toBe(MAX_CONCURRENT_REQUESTS);
  });

  test('concurrent reads of one blob share a request', async () => {
    const fake = fakeGitHub(EXPORT_V1);
    const s = source(fake);
    await s.listDays();
    fake.reset();
    await Promise.all([1, 2, 3].map(() => s.readJson('2026-05-01', 'summary.json')));
    expect(fake.count('blob')).toBe(1);
  });
});

describe('data root', () => {
  test('auto-detects a nested folder and honours PULSECOMMIT_SUBDIR', async () => {
    const fake = fakeGitHub(EXPORT_V1, { mount: 'exports/health' });
    expect(await source(fake).describe()).toBe(`${FAKE_REPO}@main/exports/health`);
    expect(await source(fake, { subdir: 'exports/health' }).listDays()).toHaveLength(13);
  });

  test('two candidate folders, a missing subfolder and an escaping subfolder are source errors', async () => {
    const fake = fakeGitHub(FIXTURES);
    const h = await connectSource(source(fake));
    const ambiguous = await h.call('get_overview');
    expect(errorCode(ambiguous)).toBe('source_unreachable');
    expect((ambiguous.json.error as any).hint).toBe('Set PULSECOMMIT_SUBDIR to one of: export-v1, stale-v1.');
    await h.close();
    for (const subdir of ['nope', '../other']) {
      const s = await connectSource(source(fakeGitHub(EXPORT_V1), { subdir }));
      expect(errorCode(await s.call('get_overview'))).toBe('source_unreachable');
      await s.close();
    }
  });

  test('path components are refused before any request', async () => {
    const fake = fakeGitHub(EXPORT_V1);
    const s = source(fake);
    await expect(s.readSamples('2026-05-01', 'workouts')).rejects.toThrow(/Refusing/);
    await expect(s.readSamples('2026-05-01', '../x')).rejects.toThrow(/Refusing/);
    await expect(s.readJson('../2026-05-01' as string, 'summary.json')).rejects.toThrow(/Refusing/);
    expect(fake.requests).toEqual([]);
  });
});

describe('errors', () => {
  const cases: [string, () => Response, string, RegExp][] = [
    ['401', () => status(401), 'github_auth', /Contents: Read-only/],
    ['403', () => status(403), 'github_auth', /Contents: Read-only/],
    ['404', () => status(404), 'github_auth', /PULSECOMMIT_GITHUB_REPO/],
    ['403 with an exhausted limit', () => status(403, { 'x-ratelimit-remaining': '0', 'x-ratelimit-reset': '1798761600' }), 'github_rate_limited', /2027-01-01T00:00:00Z/],
    ['429 with retry-after', () => status(429, { 'retry-after': '60' }), 'github_rate_limited', /resets at/],
    ['429 without headers', () => status(429), 'github_rate_limited', /Wait a few minutes/],
    ['403 secondary limit', () => new Response(JSON.stringify({ message: 'You have exceeded a secondary rate limit.' }), { status: 403 }), 'github_rate_limited', /Wait a few minutes/],
    ['500', () => status(500), 'source_unreachable', /Try again/],
    ['409 empty repository', () => status(409), 'source_unreachable', /Run an export/],
  ];
  for (const [name, response, code, hint] of cases) {
    test(`${name} maps to ${code}`, async () => {
      const fake = fakeGitHub(EXPORT_V1);
      fake.respond = () => response();
      const h = await connectSource(source(fake));
      const r = await h.call('get_overview');
      expect(r.isError).toBe(true);
      expect(errorCode(r)).toBe(code);
      expect((r.json.error as any).hint).toMatch(hint);
      expect(fake.requests).toHaveLength(1);
      await h.close();
    });
  }

  test('a failure on a blob after the tree loaded still maps, and the next call retries', async () => {
    const fake = fakeGitHub(EXPORT_V1);
    const h = await connectSource(source(fake));
    await h.call('get_overview');
    fake.respond = (r) => (r.url.includes('/git/blobs/') ? status(403, { 'x-ratelimit-remaining': '0', 'x-ratelimit-reset': '1798761600' }) : undefined);
    const fresh = await connectSource(source(fake));
    expect(errorCode(await fresh.call('get_day', { date: '2026-05-03' }))).toBe('github_rate_limited');
    fake.respond = undefined;
    expect((await fresh.call('get_day', { date: '2026-05-03' })).isError).toBe(false);
    await h.close();
    await fresh.close();
  });

  test('a network failure is source_unreachable', async () => {
    const s = new GitHubSource({
      repo: FAKE_REPO,
      token: FAKE_TOKEN,
      fetch: (async () => {
        throw new TypeError(`fetch failed for Bearer ${FAKE_TOKEN}`);
      }) as typeof fetch,
    });
    const h = await connectSource(s);
    const r = await h.call('get_overview');
    expect(errorCode(r)).toBe('source_unreachable');
    expect(r.text).not.toContain(FAKE_TOKEN);
    await h.close();
  });
});

describe('the token never leaks', () => {
  test('no result, error body, log line or description contains the token', async () => {
    const outputs: string[] = [];
    const record = (call: ToolCall) => outputs.push(call.text);
    const responders: (((r: { url: string }) => Response | undefined) | undefined)[] = [
      undefined,
      () => status(401),
      () => status(403, { 'x-ratelimit-remaining': '0', 'x-ratelimit-reset': '1798761600' }),
      () => status(404),
      () => status(500),
    ];
    for (const respond of responders) {
      const fake = fakeGitHub(EXPORT_V1);
      fake.respond = respond;
      const s = source(fake);
      const h = await connectSource(s);
      for (const [, tool, args] of GOLDEN_CALLS) record(await h.call(tool, args));
      for (const [tool, args] of EXTRA_CALLS) record(await h.call(tool, args));
      outputs.push(...h.logs);
      outputs.push(await s.describe().catch((e: Error) => `${e.message} ${(e as any).hint ?? ''} ${e.stack ?? ''}`));
      await h.close();
    }
    expect(outputs.length).toBeGreaterThan(100);
    for (const line of outputs) expect(line).not.toContain(FAKE_TOKEN);
  });

  test('config errors never echo the token', async () => {
    const { parseConfig } = await import('../src/config.js');
    const attempts: [string[], Record<string, string>][] = [
      [[`--github-token=${FAKE_TOKEN}`], { PULSECOMMIT_GITHUB_REPO: FAKE_REPO }],
      [['--github-token', FAKE_TOKEN], { PULSECOMMIT_GITHUB_REPO: FAKE_REPO }],
      [[], { PULSECOMMIT_GITHUB_REPO: 'not a repo', PULSECOMMIT_GITHUB_TOKEN: FAKE_TOKEN }],
      [[], { PULSECOMMIT_GITHUB_REPO: FAKE_REPO, PULSECOMMIT_GITHUB_TOKEN: FAKE_TOKEN, PULSECOMMIT_PATH: '/a' }],
      [['--github-ref', '../x'], { PULSECOMMIT_GITHUB_REPO: FAKE_REPO, PULSECOMMIT_GITHUB_TOKEN: FAKE_TOKEN }],
    ];
    for (const [argv, env] of attempts) {
      let message = '';
      try {
        parseConfig(argv, env);
      } catch (error) {
        message = (error as Error).message;
      }
      expect(message).not.toBe('');
      expect(message).not.toContain(FAKE_TOKEN);
    }
  });
});
