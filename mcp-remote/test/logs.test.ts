import { afterEach, describe, expect, test, vi } from 'vitest';
import { FAKE_GITHUB_TOKEN, FAKE_REPO, fakeGitHub } from './githubFake';
import {
  authorizeUrl,
  CALLBACK,
  dailyExport,
  fireAlarm,
  harness,
  ingest,
  INGEST_TOKEN,
  installHarness,
  obtainToken,
  openConsent,
  PASSPHRASE,
  pkce,
  registerClient,
  rpc,
  SECRET_A,
  submitConsent,
  subscribeParams,
} from './helpers';

installHarness();

afterEach(() => {
  vi.restoreAllMocks();
});

describe('logs', () => {
  test('carry route, status, duration and codes, and no secret, body or metric value', async () => {
    const consoleLines: string[] = [];
    for (const method of ['log', 'info', 'warn', 'error', 'debug'] as const) {
      vi.spyOn(console, method).mockImplementation((...args: unknown[]) => {
        consoleLines.push(args.map(String).join(' '));
      });
    }
    const github = fakeGitHub();
    const challenges: string[] = [];
    harness.respond = (call) => {
      if (call.url.startsWith('https://api.github.com/')) return github.respond(call);
      const body = JSON.parse(call.body) as { type?: string; challenge?: string };
      if (body.type === 'verification') {
        challenges.push(body.challenge as string);
        return Response.json({ challenge: body.challenge });
      }
      return new Response(null, { status: 500 });
    };

    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    await submitConsent(page, { decision: 'approve', passphrase: 'a-wrong-passphrase-guess' });
    const token = await obtainToken();

    const overrides = { GITHUB_REPO: FAKE_REPO, GITHUB_TOKEN: FAKE_GITHUB_TOKEN, GITHUB_REF: 'main', SUBREQUEST_BUDGET: '5' };
    await rpc(token, 'tools/call', { name: 'get_overview', arguments: {} }, { overrides });
    await rpc(token, 'tools/call', { name: 'get_day', arguments: { date: '2026-05-14', format: 'markdown' } }, { overrides });
    await rpc(token, 'tools/call', { name: 'get_overview', arguments: {} });
    await rpc('made-up-bearer-token', 'tools/list');
    await rpc(token, 'events/subscribe', subscribeParams());
    await rpc(token, 'events/subscribe', subscribeParams({}, { url: 'https://10.0.0.1/private-callback-path' }));
    await ingest(dailyExport('2026-05-14'));
    await ingest(dailyExport('2026-05-15'), { token: 'wrong-ingest-token-value' });
    harness.clock.now += 31_000;
    await fireAlarm();
    harness.clock.now += 31_000;
    await fireAlarm();
    await rpc(token, 'events/unsubscribe', { name: 'day.exported', arguments: {}, delivery: { mode: 'webhook', url: CALLBACK } });

    const lines = [...harness.logs, ...consoleLines];
    const all = lines.join('\n');
    expect(harness.logs.length).toBeGreaterThan(15);
    const forbidden = [
      PASSPHRASE,
      'a-wrong-passphrase-guess',
      token,
      'made-up-bearer-token',
      INGEST_TOKEN,
      'wrong-ingest-token-value',
      SECRET_A,
      SECRET_A.slice('whsec_'.length),
      FAKE_GITHUB_TOKEN,
      FAKE_REPO,
      'CANARY',
      '424242',
      'callback_1',
      'private-callback-path',
      'receiver.example.com',
      page.handle,
      client.client_id,
      ...challenges,
    ];
    expect(challenges).toHaveLength(1);
    for (const secret of forbidden) {
      expect(secret.length).toBeGreaterThan(5);
      expect(all).not.toContain(secret);
    }
    for (const line of harness.logs) expect(line).toMatch(/^[a-z_]+=[A-Za-z0-9_./:-]+( [a-z_]+=[A-Za-z0-9_./:-]+)*$/);
    expect(consoleLines).toEqual([]);

    expect(harness.logs.filter((line) => /^route=\/mcp method=POST status=\d{3} ms=\d+$/.test(line)).length).toBeGreaterThan(5);
    expect(all).toMatch(/^route=\/ingest method=POST status=200 ms=\d+$/m);
    expect(all).toMatch(/^route=\/ingest method=POST status=401 ms=\d+$/m);
    expect(all).toMatch(/^route=\/authorize method=POST status=401 ms=\d+$/m);
    expect(all).toMatch(/^route=\/mcp method=POST status=401 ms=\d+$/m);
    expect(all).toMatch(/^tool=get_overview ms=\d+ result=read_budget_exhausted$/m);
    expect(all).toMatch(/^tool=get_overview ms=\d+ result=ok$/m);
    expect(all).toMatch(/^event=login result=wrong_passphrase$/m);
    expect(all).toMatch(/^event=rpc method=events\/subscribe result=-32015$/m);
    expect(all).toMatch(/^event=delivery attempt=1 result=http_500$/m);
    expect(all).toMatch(/^event=delivery attempt=2 result=http_500$/m);
  });
});
