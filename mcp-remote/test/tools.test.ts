import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { describe, expect, test } from 'vitest';
import { app, installHarness, MCP_URL, obtainToken, rpc } from './helpers';

installHarness();

async function connect(token: string): Promise<Client> {
  const transport = new StreamableHTTPClientTransport(new URL(MCP_URL), {
    fetch: (input, init) => app(new Request(input as RequestInfo, init as RequestInit)),
    requestInit: { headers: { Authorization: `Bearer ${token}` } },
  });
  const client = new Client({ name: 'synthetic-test-client', version: '0.0.0' });
  await client.connect(transport);
  return client;
}

function parse(result: { content?: unknown }): any {
  return JSON.parse((result.content as { text: string }[])[0]!.text);
}

const modernMeta = {
  'io.modelcontextprotocol/protocolVersion': '2026-07-28',
  'io.modelcontextprotocol/clientCapabilities': {},
  'io.modelcontextprotocol/clientInfo': { name: 't', version: '0' },
};

describe('tools over HTTP on the demo source', () => {
  test('a real MCP client lists and calls all six tools', async () => {
    const client = await connect(await obtainToken());
    const { tools } = await client.listTools();
    expect(tools.map((tool) => tool.name).sort()).toEqual(['get_daily_metrics', 'get_day', 'get_overview', 'get_samples', 'get_workout', 'list_workouts']);

    const overview = parse(await client.callTool({ name: 'get_overview', arguments: {} }));
    expect(overview.source).toBe('demo');
    expect(overview.source_note).toMatch(/Synthetic demo data/);
    expect(overview.days).toMatchObject({ first: '2026-05-01', last: '2026-05-14', count: 13 });
    expect(overview.latest.date).toBe('2026-05-14');

    const day = parse(await client.callTool({ name: 'get_day', arguments: { date: 'latest' } }));
    expect(day.date).toBe('2026-05-14');

    const metrics = parse(await client.callTool({ name: 'get_daily_metrics', arguments: { metrics: ['steps.total'], days: 14 } }));
    expect(JSON.stringify(metrics)).toContain('steps.total');

    const workouts = parse(await client.callTool({ name: 'list_workouts', arguments: { days: 14 } }));
    expect(workouts.rows.length).toBeGreaterThan(0);
    const idColumn = workouts.columns.indexOf('id');
    expect(idColumn).toBeGreaterThanOrEqual(0);
    const workoutId = workouts.rows[0][idColumn] as string;

    const workout = await client.callTool({ name: 'get_workout', arguments: { id: workoutId } });
    expect(workout.isError).not.toBe(true);

    const samples = await client.callTool({ name: 'get_samples', arguments: { category: 'heart_rate', date: '2026-05-14', bucket: 'hour' } });
    expect(samples.isError).not.toBe(true);

    const bad = await client.callTool({ name: 'get_day', arguments: { date: '2031-01-01' } });
    expect(bad.isError).toBe(true);
    expect(parse(bad).error.code).toBe('day_not_found');
    await client.close();
  });

  test('initialize advertises events and the remote instructions', async () => {
    const token = await obtainToken();
    const init = await rpc(token, 'initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 't', version: '0' } });
    expect(init.status).toBe(200);
    expect(init.body.result.capabilities.events).toEqual({});
    expect(init.body.result.capabilities.tools).toBeDefined();
    expect(init.body.result.instructions).toContain('day.exported');
    expect(init.body.result.instructions).toContain('synthetic demo data');
  });

  test('server/discover (2026-07-28) advertises events', async () => {
    const token = await obtainToken();
    const discover = await rpc(token, 'server/discover', { _meta: modernMeta }, { headers: { 'MCP-Protocol-Version': '2026-07-28', 'Mcp-Method': 'server/discover' } });
    expect(discover.status).toBe(200);
    expect(discover.body.result.resultType).toBe('complete');
    expect(discover.body.result.supportedVersions).toContain('2026-07-28');
    expect(discover.body.result.capabilities.events).toEqual({});
    expect(discover.body.result.capabilities.tools).toBeDefined();
  });

  test('a tool call in the 2026-07-28 envelope works without a session', async () => {
    const token = await obtainToken();
    const called = await rpc(
      token,
      'tools/call',
      { name: 'get_overview', arguments: {}, _meta: modernMeta },
      { headers: { 'MCP-Protocol-Version': '2026-07-28', 'Mcp-Method': 'tools/call', 'Mcp-Name': 'get_overview' } },
    );
    expect(called.status).toBe(200);
    expect(JSON.parse(called.body.result.content[0].text).source).toBe('demo');
  });

  test('GET and DELETE on /mcp are 405 with a valid token', async () => {
    const token = await obtainToken();
    for (const method of ['GET', 'DELETE']) {
      const response = await app(new Request(MCP_URL, { method, headers: { Authorization: `Bearer ${token}`, Accept: 'text/event-stream' } }));
      expect(response.status).toBe(405);
    }
  });

  test('a request body over 1 MiB is refused with 413', async () => {
    const token = await obtainToken();
    const response = await app(
      new Request(MCP_URL, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream' },
        body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'events/list', params: { pad: 'x'.repeat(1024 * 1024) } }),
      }),
    );
    expect(response.status).toBe(413);
  });

  test('a half-configured GitHub source is an error, not a silent demo', async () => {
    const token = await obtainToken();
    const call = await rpc(token, 'tools/list', undefined, { overrides: { GITHUB_REPO: 'octo/health' } });
    expect(call.status).toBe(500);
    expect(call.body).toEqual({ error: 'github_source_incomplete' });
  });
});
