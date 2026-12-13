import { describe, expect, test } from 'vitest';
import { ToolError } from '../src/errors.js';
import { createHttpHandler } from '../src/http.js';
import { INSTRUCTIONS } from '../src/server.js';
import { GitHubSource } from '../src/sources/github.js';
import { LocalSource } from '../src/sources/local.js';
import { FAKE_REPO, FAKE_TOKEN } from './githubFake.js';
import { connectSource, EXPORT_V1 } from './helpers.js';

const URL_ = 'http://localhost/mcp';

function rpc(handler: ReturnType<typeof createHttpHandler>, body: unknown, headers: Record<string, string> = {}): Promise<Response> {
  return handler.fetch(
    new Request(URL_, {
      method: 'POST',
      headers: { 'content-type': 'application/json', accept: 'application/json, text/event-stream', ...headers },
      body: JSON.stringify(body),
    }),
  );
}

async function message(response: Response): Promise<any> {
  const text = await response.text();
  if ((response.headers.get('content-type') ?? '').includes('text/event-stream')) {
    const data = text.split('\n').find((line) => line.startsWith('data: '));
    return JSON.parse((data as string).slice(6));
  }
  return JSON.parse(text);
}

const baseOptions = (extra: Record<string, unknown> = {}) => () => ({
  source: new LocalSource(EXPORT_V1),
  serverVersion: '0.0.0-test',
  maxResultChars: 40_000,
  logger: () => {},
  ...extra,
});

const initialize = { jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 't', version: '0' } } };
const modernMeta = {
  'io.modelcontextprotocol/protocolVersion': '2026-07-28',
  'io.modelcontextprotocol/clientCapabilities': {},
  'io.modelcontextprotocol/clientInfo': { name: 't', version: '0' },
};

describe('HTTP handler', () => {
  test('serves the six tools over a fetch-shaped handler', async () => {
    const handler = createHttpHandler(baseOptions());
    const listed = await message(await rpc(handler, { jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} }));
    expect(listed.result.tools.map((t: { name: string }) => t.name).sort()).toEqual([
      'get_daily_metrics',
      'get_day',
      'get_overview',
      'get_samples',
      'get_workout',
      'list_workouts',
    ]);
  });

  test('default capabilities and instructions are unchanged', async () => {
    const init = await message(await rpc(createHttpHandler(baseOptions()), initialize));
    expect(init.result.capabilities.events).toBeUndefined();
    expect(init.result.instructions).toBe(INSTRUCTIONS);
  });

  test('extra capabilities reach initialize and server/discover', async () => {
    const handler = createHttpHandler(baseOptions({ instructions: 'remote build' }), { extraCapabilities: { events: {} } });
    const init = await message(await rpc(handler, initialize));
    expect(init.result.capabilities.events).toEqual({});
    expect(init.result.capabilities.tools).toBeDefined();
    expect(init.result.instructions).toBe('remote build');
    const discover = await message(
      await rpc(handler, { jsonrpc: '2.0', id: 3, method: 'server/discover', params: { _meta: modernMeta } }, { 'mcp-protocol-version': '2026-07-28', 'mcp-method': 'server/discover' }),
    );
    expect(discover.result.resultType).toBe('complete');
    expect(discover.result.supportedVersions).toContain('2026-07-28');
    expect(discover.result.capabilities.events).toEqual({});
    expect(discover.result.capabilities.tools).toBeDefined();
  });
});

describe('source note and budget errors', () => {
  test('get_overview carries source_note only when one is set', async () => {
    const plain = await connectSource(new LocalSource(EXPORT_V1));
    expect('source_note' in (await plain.call('get_overview')).json).toBe(false);
    await plain.close();

    const handler = createHttpHandler(baseOptions({ sourceNote: 'synthetic demo data' }));
    const called = await message(await rpc(handler, { jsonrpc: '2.0', id: 4, method: 'tools/call', params: { name: 'get_overview', arguments: {} } }));
    expect(JSON.parse(called.result.content[0].text).source_note).toBe('synthetic demo data');
  });

  test('a ToolError thrown by an injected fetch keeps its code', async () => {
    const source = new GitHubSource({
      repo: FAKE_REPO,
      token: FAKE_TOKEN,
      fetch: (async () => {
        throw new ToolError('read_budget_exhausted', 'Read budget used up.', 'Repeat the call.');
      }) as typeof fetch,
    });
    const h = await connectSource(source);
    const r = await h.call('get_overview');
    expect(r.isError).toBe(true);
    expect((r.json.error as { code: string }).code).toBe('read_budget_exhausted');
    await h.close();
  });
});
