import { describe, expect, test } from 'vitest';
import { cachingFetch, newBudget, parseBudget } from '../src/sources/cached';
import { runtime } from '../src/runtime';
import { FAKE_GITHUB_TOKEN, FAKE_REPO, fakeGitHub } from './githubFake';
import { alarmAt, dailyExport, dumpState, fireAlarm, harness, ingest, installHarness, obtainToken, type Recorded, rpc, state, subscribeParams } from './helpers';

installHarness();

const DAY = 24 * 60 * 60 * 1000;
const GITHUB = { GITHUB_REPO: FAKE_REPO, GITHUB_TOKEN: FAKE_GITHUB_TOKEN, GITHUB_REF: 'main' };

async function call(token: string, name: string, args: Record<string, unknown>, overrides: Record<string, unknown>) {
  const response = await rpc(token, 'tools/call', { name, arguments: args }, { overrides });
  const result = response.body.result;
  return { isError: result.isError === true, json: JSON.parse(result.content[0].text) };
}

describe('GitHub source on the Worker', () => {
  test('reads the repository with the configured token and is not marked as demo data', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const overview = await call(token, 'get_overview', {}, GITHUB);
    expect(overview.isError).toBe(false);
    expect(overview.json.source).toBe('github');
    expect(overview.json.source_note).toBeUndefined();
    expect(overview.json.days.count).toBe(13);
    expect(github.count('tree')).toBe(1);
    expect(github.count('blob')).toBe(13);
    expect(github.count('repo')).toBe(0);
    expect(github.requests.every((request) => new URL(request.url).hostname === 'api.github.com')).toBe(true);

    const init = await rpc(token, 'initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 't', version: '0' } }, { overrides: GITHUB });
    expect(init.body.result.instructions).not.toContain('synthetic');
  });

  test('looks up the default branch when GITHUB_REF is unset', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const overview = await call(token, 'get_overview', {}, { ...GITHUB, GITHUB_REF: undefined });
    expect(overview.json.days.count).toBe(13);
    expect(github.count('repo')).toBe(1);
  });

  test('an exhausted budget is a clear tool error, and repeating the call finishes from the cache', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const limited = { ...GITHUB, SUBREQUEST_BUDGET: '10' };

    const first = await call(token, 'get_overview', {}, limited);
    expect(first.isError).toBe(true);
    expect(first.json.error.code).toBe('read_budget_exhausted');
    expect(first.json.error.message).toContain('budget of 10 GitHub requests');
    expect(first.json.error.hint).toMatch(/Repeat the same call/);
    expect(github.requests).toHaveLength(10);
    expect((await state().cacheStats()).entries).toBe(9);

    const second = await call(token, 'get_overview', {}, limited);
    expect(second.isError).toBe(false);
    expect(second.json.days.count).toBe(13);
    expect(github.requests).toHaveLength(10 + 1 + 4);
    expect((await state().cacheStats()).entries).toBe(13);

    const third = await call(token, 'get_overview', {}, limited);
    expect(third.isError).toBe(false);
    expect(github.requests).toHaveLength(10 + 1 + 4 + 1);
    expect(github.count('blob')).toBe(13);
  });

  test('progress survives across calls until a long range completes', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const limited = { ...GITHUB, SUBREQUEST_BUDGET: '4' };
    const args = { metrics: ['steps.total'], start_date: '2026-05-01', end_date: '2026-05-14' };
    let attempts = 0;
    let result = await call(token, 'get_daily_metrics', args, limited);
    while (result.isError) {
      expect(result.json.error.code).toBe('read_budget_exhausted');
      expect(++attempts).toBeLessThan(10);
      result = await call(token, 'get_daily_metrics', args, limited);
    }
    expect(attempts).toBeGreaterThanOrEqual(3);
    expect(JSON.stringify(result.json)).toContain('steps.total');
    expect(github.count('blob')).toBe(13);
  });

  test('the default budget is 40 and bad values fall back to it', () => {
    expect(parseBudget(undefined)).toBe(40);
    expect(parseBudget('abc')).toBe(40);
    expect(parseBudget('0')).toBe(40);
    expect(parseBudget('1')).toBe(5);
    expect(parseBudget('4')).toBe(5);
    expect(parseBudget('12')).toBe(12);
    expect(parseBudget('5000')).toBe(900);
  });

  test('a failed blob read is not cached', async () => {
    const github = fakeGitHub();
    github.failBlobs = 1;
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const failed = await call(token, 'get_day', { date: '2026-05-14' }, GITHUB);
    expect(failed.isError).toBe(true);
    expect((await state().cacheStats()).entries).toBe(0);
    const ok = await call(token, 'get_day', { date: '2026-05-14' }, GITHUB);
    expect(ok.isError).toBe(false);
    expect((await state().cacheStats()).entries).toBeGreaterThan(0);
  });

  test('the tree is read again on every call, so a day exported after an ingest shows up at once', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const before = await call(token, 'get_overview', {}, GITHUB);
    expect(before.json.latest.date).toBe('2026-05-14');
    expect(github.count('tree')).toBe(1);

    github.files['2026-05-15/summary.json'] = (github.files['2026-05-14/summary.json'] as string).replaceAll('2026-05-14', '2026-05-15');
    expect((await ingest(dailyExport('2026-05-15'))).status).toBe(200);

    const after = await call(token, 'get_overview', {}, GITHUB);
    expect(after.json.latest.date).toBe('2026-05-15');
    expect(after.json.days.count).toBe(14);
    expect(github.count('tree')).toBe(2);
    expect(github.count('blob')).toBe(14);
  });

  test('the budget error says how many more calls are needed', async () => {
    const files: Record<string, string> = {};
    const template = fakeGitHub().files['2026-05-14/summary.json'] as string;
    for (let i = 0; i < 100; i++) {
      const date = new Date(Date.UTC(2026, 0, 1) + i * 86_400_000).toISOString().slice(0, 10);
      files[`${date}/summary.json`] = template.replaceAll('2026-05-14', date);
    }
    const github = fakeGitHub(files);
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const first = await call(token, 'get_overview', {}, GITHUB);
    expect(first.json.error.code).toBe('read_budget_exhausted');
    expect(first.json.error.message).toContain('61 of 100 day summaries are not cached yet: about 2 more calls to read every day.');
    const second = await call(token, 'get_overview', {}, GITHUB);
    expect(second.json.error.message).toContain('22 of 100 day summaries are not cached yet: about 1 more call to read every day.');
    const third = await call(token, 'get_overview', {}, GITHUB);
    expect(third.isError).toBe(false);
    expect(third.json.days.count).toBe(100);
  });

  test('a budget below 5 is raised to 5, so a call always makes progress', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const tiny = { ...GITHUB, GITHUB_REF: undefined, SUBREQUEST_BUDGET: '2' };
    let result = await call(token, 'get_overview', {}, tiny);
    let attempts = 0;
    while (result.isError) {
      expect(result.json.error.code).toBe('read_budget_exhausted');
      expect(result.json.error.message).toContain('3 files read in this call are cached');
      expect(result.json.error.hint).toContain('Repeat the same call now');
      expect(++attempts).toBeLessThan(8);
      result = await call(token, 'get_overview', {}, tiny);
    }
    expect(attempts).toBe(4);
    expect(result.json.days.count).toBe(13);
  });

  test('when nothing could be read or cached the error says repeating will not help', async () => {
    const cache = {
      cacheGet: async () => ({ found: {}, deferred: [] }),
      cachePut: async () => false,
      cacheMissing: async (shas: string[]) => shas.length,
      requestWarm: async () => {},
    };
    runtime.fetch = (async () => Response.json({ encoding: 'utf-8', content: 'x' })) as typeof fetch;
    const fetcher = cachingFetch(cache, newBudget(5));
    const blob = (index: number) => fetcher(`https://api.github.com/repos/o/r/git/blobs/${String(index).repeat(40)}`);
    for (let i = 1; i <= 5; i++) await blob(i);
    await expect(blob(6)).rejects.toMatchObject({
      code: 'read_budget_exhausted',
      message: expect.stringContaining('before any file could be read or cached'),
      hint: expect.stringContaining('Repeating the call will not get further'),
    });
  });

  test('all day summaries are fetched from the cache in chunks of 100 before the per-file reads', async () => {
    const lookups: number[] = [];
    const shas = Array.from({ length: 250 }, (_, i) => i.toString(16).padStart(40, '0'));
    const cache = {
      cacheGet: async (asked: string[]) => {
        lookups.push(asked.length);
        return { found: Object.fromEntries(asked.map((sha) => [sha, { kind: 'blob' as const, text: `{"sha":"${sha}"}` }])), deferred: [] };
      },
      cachePut: async () => true,
      cacheMissing: async () => 0,
      requestWarm: async () => {},
    };
    const tree = { sha: 'f'.repeat(40), truncated: false, tree: shas.map((sha, i) => ({ path: `2026-01-01/${i}/2026-01-01/summary.json`, mode: '100644', type: 'blob', sha, size: 10 })) };
    let outbound = 0;
    runtime.fetch = (async () => {
      outbound += 1;
      return Response.json(tree);
    }) as typeof fetch;
    const budget = newBudget(40);
    const fetcher = cachingFetch(cache, budget, { prefetchSummaries: true });
    await fetcher('https://api.github.com/repos/o/r/git/trees/main?recursive=1');
    const bodies = await Promise.all(shas.map(async (sha) => (await fetcher(`https://api.github.com/repos/o/r/git/blobs/${sha}`)).json()));
    expect(lookups).toEqual([100, 100, 50]);
    expect(outbound).toBe(1);
    expect(budget.cacheHits).toBe(250);
    expect(bodies[7]).toEqual({ encoding: 'utf-8', content: `{"sha":"${shas[7]}"}` });
  });

  test('a cache reply cut at its size cap is asked for the rest, not treated as missing', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    await call(token, 'get_overview', {}, GITHUB);
    expect(github.count('blob')).toBe(13);

    runtime.cacheReplyMaxBytes = 6000;
    const shas = (JSON.parse(await dumpState()).blob_cache as { sha: string }[]).map((row) => row.sha);
    const reply = await state().cacheGet(shas);
    expect(Object.keys(reply.found).length).toBeGreaterThan(0);
    expect(Object.keys(reply.found).length).toBeLessThan(13);
    expect(reply.deferred).toEqual(shas.slice(Object.keys(reply.found).length));

    github.files['2026-05-15/summary.json'] = (github.files['2026-05-14/summary.json'] as string).replaceAll('2026-05-14', '2026-05-15');
    const before = github.requests.length;
    const again = await call(token, 'get_overview', {}, GITHUB);
    expect(again.json.days.count).toBe(14);
    expect(github.requests.length - before).toBe(2);
    expect(github.count('blob')).toBe(14);

    const day = await call(token, 'get_daily_metrics', { metrics: ['steps.total'], start_date: '2026-05-01', end_date: '2026-05-15' }, GITHUB);
    expect(day.isError).toBe(false);
    expect(github.count('blob')).toBe(14);
  });

  test('other tools batch their lookups and do not load every summary', async () => {
    const lookups: number[] = [];
    const cache = {
      cacheGet: async (asked: string[]) => {
        lookups.push(asked.length);
        return { found: {}, deferred: [] };
      },
      cachePut: async () => true,
      cacheMissing: async () => 0,
      requestWarm: async () => {},
    };
    runtime.fetch = (async () => Response.json({ encoding: 'base64', content: btoa('{}') })) as typeof fetch;
    const fetcher = cachingFetch(cache, newBudget(40));
    await Promise.all(['a', 'b', 'c', 'd', 'e', 'f'].map((letter) => fetcher(`https://api.github.com/repos/o/r/git/blobs/${letter.repeat(40)}`)));
    expect(lookups).toEqual([6]);
  });

  test('the cache holds decoded file text, not the GitHub envelope', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    await call(token, 'get_day', { date: '2026-05-14' }, GITHUB);
    const rows = JSON.parse(await dumpState()).blob_cache as { kind: string; body: string; bytes: number }[];
    expect(rows.length).toBeGreaterThan(0);
    for (const row of rows) {
      expect(row.kind).toBe('blob');
      expect(Object.values(github.files)).toContain(row.body);
      expect(row.body).not.toContain('"encoding"');
      expect(row.bytes).toBe(new TextEncoder().encode(row.body).byteLength);
    }
    const again = await call(token, 'get_day', { date: '2026-05-14' }, GITHUB);
    expect(again.isError).toBe(false);
    expect(again.json.date).toBe('2026-05-14');
  });

  test('a read keeps a cached file for 30 more days, with at most one write per day', async () => {
    const sha = 'a'.repeat(40);
    const stored = harness.clock.now;
    expect(await state().cachePut(sha, 'blob', 'synthetic')).toBe(true);
    harness.clock.now += 60 * 60 * 1000;
    await state().cacheGet([sha]);
    expect(JSON.parse(await dumpState()).blob_cache[0].touched_at).toBe(stored);

    harness.clock.now = stored + 29 * DAY;
    expect(Object.keys((await state().cacheGet([sha])).found)).toEqual([sha]);
    expect(JSON.parse(await dumpState()).blob_cache[0].touched_at).toBe(stored + 29 * DAY);

    harness.clock.now = stored + 31 * DAY;
    await fireAlarm();
    expect(Object.keys((await state().cacheGet([sha])).found)).toEqual([sha]);

    harness.clock.now = stored + 62 * DAY;
    await fireAlarm();
    expect((await state().cacheGet([sha])).found).toEqual({});
    expect(await state().cacheStats()).toEqual({ entries: 0, bytes: 0, trackedBytes: 0 });
  });

  test('entries over 1.5 MB and malformed SHAs are not stored, and bytes are counted, not characters', async () => {
    expect(await state().cachePut('not-a-sha', 'blob', '{}')).toBe(false);
    expect(await state().cachePut('b'.repeat(40), 'blob', 'x'.repeat(1_500_001))).toBe(false);
    expect(await state().cachePut('c'.repeat(40), 'blob', '\u044f'.repeat(750_001))).toBe(false);
    expect(await state().cachePut('d'.repeat(40), 'blob', '\u044f'.repeat(10))).toBe(true);
    expect(await state().cacheStats()).toEqual({ entries: 1, bytes: 20, trackedBytes: 20 });
  });

  test('the oldest entries are evicted when the cache passes its size limit', async () => {
    runtime.cacheMaxBytes = 100;
    for (const [index, letter] of ['a', 'b', 'c', 'd'].entries()) {
      harness.clock.now += 1000;
      expect(await state().cachePut(letter.repeat(40), 'blob', String(index).repeat(40))).toBe(true);
    }
    expect(Object.keys((await state().cacheGet(['a', 'b', 'c', 'd'].map((letter) => letter.repeat(40)))).found).map((sha) => sha[0])).toEqual(['c', 'd']);
    expect(await state().cacheStats()).toEqual({ entries: 2, bytes: 80, trackedBytes: 80 });
    expect(await state().cachePut('c'.repeat(40), 'blob', 'x'.repeat(60))).toBe(true);
    expect(await state().cacheStats()).toEqual({ entries: 2, bytes: 100, trackedBytes: 100 });
  });

  test('the cache is wiped when the repository, ref or subfolder changes, and in demo mode', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    await call(token, 'get_overview', {}, GITHUB);
    expect((await state().cacheStats()).entries).toBe(13);
    expect(JSON.parse(await dumpState()).derived).toHaveLength(1);

    await call(token, 'get_overview', {}, GITHUB);
    expect((await state().cacheStats()).entries).toBe(13);

    await rpc(token, 'tools/list', undefined, { overrides: { ...GITHUB, GITHUB_REF: 'other-branch' } });
    expect((await state().cacheStats()).entries).toBe(0);
    expect(JSON.parse(await dumpState()).derived).toEqual([]);

    await call(token, 'get_overview', {}, GITHUB);
    expect((await state().cacheStats()).entries).toBe(13);
    const demo = await call(token, 'get_overview', {}, {});
    expect(demo.json.source).toBe('demo');
    expect(await state().cacheStats()).toEqual({ entries: 0, bytes: 0, trackedBytes: 0 });
    expect(harness.logs.filter((line) => line === 'event=cache_wiped')).toHaveLength(2);
  });

  test('a finished overview is stored under the root tree SHA and served again with 1 GitHub request', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const first = await call(token, 'get_overview', {}, GITHUB);
    expect(github.requests).toHaveLength(14);
    const second = await call(token, 'get_overview', {}, GITHUB);
    expect(second.json).toEqual(first.json);
    expect(github.requests).toHaveLength(15);
    expect(github.count('tree')).toBe(2);

    github.files['2026-05-15/summary.json'] = (github.files['2026-05-14/summary.json'] as string).replaceAll('2026-05-14', '2026-05-15');
    const third = await call(token, 'get_overview', {}, GITHUB);
    expect(third.json.days.count).toBe(14);
    const rows = JSON.parse(await dumpState()).derived as { key: string }[];
    expect(rows).toHaveLength(1);
    expect(rows[0]!.key).toMatch(/^overview:1:0\.1\.0:[0-9a-f]{40}$/);
  });

  test('a daily get_overview with no new commit keeps working past 30 days', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    for (let day = 0; day < 45; day++) {
      const result = await call(token, 'get_overview', {}, GITHUB);
      expect(result.isError).toBe(false);
      harness.clock.now += DAY;
      await fireAlarm();
    }
    expect(github.count('blob')).toBe(13);
    expect(github.count('tree')).toBe(45);
    expect(JSON.parse(await dumpState()).derived).toHaveLength(1);
  });
});

describe('cache warming from the alarm', () => {
  test('after a budget error the alarm reads the missing summaries, so the next call needs 1 request', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    const limited = { ...GITHUB, SUBREQUEST_BUDGET: '10' };
    const first = await call(token, 'get_overview', {}, limited);
    expect(first.isError).toBe(true);
    expect(first.json.error.hint).toContain('keeps filling the cache in the background');
    expect(await alarmAt()).toBe(harness.clock.now);
    expect((await state().cacheStats()).entries).toBe(9);

    expect(await fireAlarm()).toBe(true);
    expect((await state().cacheStats()).entries).toBe(13);
    expect(github.count('blob')).toBe(13);
    const before = github.requests.length;
    const second = await call(token, 'get_overview', {}, limited);
    expect(second.isError).toBe(false);
    expect(github.requests.length - before).toBe(1);
    expect(harness.logs).toContain('event=warm stored=4 left=0 result=ok');
  });

  test('warming continues in steps within the budget until every summary is cached', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    await state().requestWarm({ repo: FAKE_REPO, token: FAKE_GITHUB_TOKEN, ref: 'main', budget: 5 });
    const perStep: number[] = [];
    for (let step = 0; step < 10 && (await alarmAt()) !== null; step++) {
      const before = github.requests.length;
      await fireAlarm();
      perStep.push(github.requests.length - before);
      if ((await state().cacheStats()).entries < 13) expect(await alarmAt()).toBe(harness.clock.now + 2000);
      harness.clock.now += 2000;
    }
    expect(perStep.slice(0, 4)).toEqual([5, 5, 5, 2]);
    expect(Math.max(...perStep)).toBeLessThanOrEqual(5);
    expect((await state().cacheStats()).entries).toBe(13);
    expect(await dumpState()).not.toContain(FAKE_GITHUB_TOKEN);
  });

  test('an ingest flush warms the cache for the new day, after deliveries', async () => {
    const github = fakeGitHub();
    const token = await obtainToken();
    const events: Recorded[] = [];
    harness.respond = (request) => {
      if (request.url.startsWith('https://api.github.com/')) return github.respond(request);
      const body = JSON.parse(request.body) as { type?: string; challenge?: string };
      if (body.type === 'verification') return Response.json({ challenge: body.challenge });
      events.push(request);
      return new Response(null, { status: 204 });
    };
    await rpc(token, 'events/subscribe', subscribeParams());
    expect((await ingest(dailyExport('2026-05-14'), { overrides: GITHUB })).status).toBe(200);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(events).toHaveLength(1);
    expect(github.requests).toHaveLength(0);
    expect(await alarmAt()).toBe(harness.clock.now + 1000);

    harness.clock.now += 1000;
    await fireAlarm();
    expect(github.requests).toHaveLength(14);
    expect((await state().cacheStats()).entries).toBe(13);
    const before = github.requests.length;
    const overview = await call(token, 'get_overview', {}, GITHUB);
    expect(overview.isError).toBe(false);
    expect(github.requests.length - before).toBe(1);
  });

  test('a fill whose file reads all fail makes one step and is not re-armed', async () => {
    const github = fakeGitHub();
    github.failBlobs = 1000;
    harness.respond = (request) => github.respond(request);
    await state().requestWarm({ repo: FAKE_REPO, token: FAKE_GITHUB_TOKEN, ref: 'main', budget: 8 });
    await fireAlarm();
    expect(github.requests).toHaveLength(8);
    expect((await state().cacheStats()).entries).toBe(0);
    expect(await alarmAt()).toBeNull();
    harness.clock.now += DAY;
    await fireAlarm();
    expect(github.requests).toHaveLength(8);
    expect(harness.logs).toContain('event=warm stored=0 left=13 result=ok');
  });

  test('a stalled fill is aborted after its time limit and does not hold up deliveries', async () => {
    runtime.warmTimeoutMs = 60;
    const github = fakeGitHub();
    const token = await obtainToken();
    const events: Recorded[] = [];
    let stalledRequests = 0;
    harness.respond = (request) => {
      if (request.url.includes('/git/blobs/')) {
        stalledRequests += 1;
        return new Promise<Response>(() => {});
      }
      if (request.url.startsWith('https://api.github.com/')) return github.respond(request);
      const body = JSON.parse(request.body) as { type?: string; challenge?: string };
      if (body.type === 'verification') return Response.json({ challenge: body.challenge });
      events.push(request);
      return new Response(null, { status: 204 });
    };
    await rpc(token, 'events/subscribe', subscribeParams());
    await state().requestWarm({ repo: FAKE_REPO, token: FAKE_GITHUB_TOKEN, ref: 'main', budget: 40 });
    expect(await fireAlarm()).toBe(true);
    expect(stalledRequests).toBe(6);
    expect(harness.logs).toContain('event=warm stored=0 left=13 result=timeout');
    expect((JSON.parse(await dumpState()).meta as { key: string }[]).map((row) => row.key)).not.toContain('warm_at');

    expect((await ingest(dailyExport('2026-05-14'))).status).toBe(200);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(events).toHaveLength(1);
    expect(stalledRequests).toBe(6);
  });

  test('a fill that stalls on the tree request stops there', async () => {
    runtime.warmTimeoutMs = 60;
    harness.respond = () => new Promise<Response>(() => {});
    await state().requestWarm({ repo: FAKE_REPO, token: FAKE_GITHUB_TOKEN, ref: 'main', budget: 40 });
    expect(await fireAlarm()).toBe(true);
    expect(harness.calls).toHaveLength(1);
    expect(await alarmAt()).toBeNull();
  });

  test('warming stops when GitHub refuses, and does nothing without a GitHub source', async () => {
    harness.respond = () => Response.json({ message: 'Bad credentials' }, { status: 401 });
    await state().requestWarm({ repo: FAKE_REPO, token: 'wrong', ref: 'main', budget: 40 });
    await fireAlarm();
    expect(harness.calls).toHaveLength(1);
    expect(await alarmAt()).toBeNull();

    harness.calls = [];
    expect((await ingest(dailyExport('2026-05-14'))).status).toBe(200);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(harness.calls).toEqual([]);
  });

  test('the GitHub token is not stored in the Durable Object', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    await call(token, 'get_overview', {}, GITHUB);
    expect(await dumpState()).not.toContain(FAKE_GITHUB_TOKEN);
  });
});
