import { describe, expect, test } from 'vitest';
import { cachingFetch, newBudget, parseBudget } from '../src/sources/cached';
import { runtime } from '../src/runtime';
import { FAKE_GITHUB_TOKEN, FAKE_REPO, fakeGitHub } from './githubFake';
import { dailyExport, dumpState, harness, ingest, installHarness, obtainToken, rpc, state } from './helpers';

installHarness();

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

  test('the GitHub token is not stored in the Durable Object', async () => {
    const github = fakeGitHub();
    harness.respond = (request) => github.respond(request);
    const token = await obtainToken();
    await call(token, 'get_overview', {}, GITHUB);
    expect(await dumpState()).not.toContain(FAKE_GITHUB_TOKEN);
  });
});
