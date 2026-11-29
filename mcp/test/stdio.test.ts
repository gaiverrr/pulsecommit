import { spawn, spawnSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { describe, expect, test } from 'vitest';
import { EXPORT_V1, FIXTURES, MCP_ROOT } from './helpers.js';

const BIN = path.join(MCP_ROOT, 'dist', 'index.js');
const VERSION = (JSON.parse(readFileSync(path.join(MCP_ROOT, 'package.json'), 'utf8')) as { version: string }).version;

function cleanEnv(extra: Record<string, string> = {}): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = { ...process.env, ...extra };
  for (const key of Object.keys(env)) {
    if (key.startsWith('PULSECOMMIT_') && !(key in extra)) delete env[key];
  }
  return env;
}

function run(args: string[], env: Record<string, string> = {}) {
  return spawnSync(process.execPath, [BIN, ...args], { env: cleanEnv(env), encoding: 'utf8', timeout: 10_000 });
}

describe('built binary', () => {
  test('dist exists', () => {
    expect(existsSync(BIN)).toBe(true);
  });

  test('--version and --help print to stdout and exit 0', () => {
    const version = run(['--version']);
    expect(version.status).toBe(0);
    expect(version.stdout).toBe(`${VERSION}\n`);
    const help = run(['--help']);
    expect(help.status).toBe(0);
    expect(help.stdout).toContain('PULSECOMMIT_PATH');
  });

  test('no source or both sources exit non-zero with one line on stderr and nothing on stdout', () => {
    const envs: Record<string, string>[] = [{}, { PULSECOMMIT_PATH: EXPORT_V1, PULSECOMMIT_GITHUB_REPO: 'owner/repo' }];
    for (const env of envs) {
      const r = run([], env);
      expect(r.status).not.toBe(0);
      expect(r.stdout).toBe('');
      expect(r.stderr.trim().split('\n')).toHaveLength(1);
    }
  });

  test('--check reports first day, last day and day count on stderr', () => {
    const r = run(['--check'], { PULSECOMMIT_PATH: EXPORT_V1 });
    expect(r.status).toBe(0);
    expect(r.stdout).toBe('');
    expect(r.stderr).toContain('first day: 2026-05-01, last day: 2026-05-14, days: 13');
    const ambiguous = run(['--check'], { PULSECOMMIT_PATH: FIXTURES });
    expect(ambiguous.status).toBe(1);
    expect(ambiguous.stderr).toContain('export-v1, stale-v1');
    const missing = run(['--check', '--path', '/nonexistent/pulsecommit']);
    expect(missing.status).toBe(1);
  });
});

describe('stdio smoke test', () => {
  test('initialize and tools/list over raw stdio; stdout carries only JSON-RPC', async () => {
    const child = spawn(process.execPath, [BIN], { env: cleanEnv({ PULSECOMMIT_PATH: EXPORT_V1 }), stdio: ['pipe', 'pipe', 'pipe'] });
    let stdout = '';
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk: string) => {
      stdout += chunk;
    });
    const send = (message: object) => child.stdin.write(`${JSON.stringify(message)}\n`);
    const waitFor = async (id: number) => {
      for (let i = 0; i < 200; i++) {
        const line = stdout.split('\n').find((l) => l.includes(`"id":${id}`));
        if (line) return JSON.parse(line) as Record<string, any>;
        await new Promise((resolve) => setTimeout(resolve, 25));
      }
      throw new Error(`no response for id ${id}; stdout: ${stdout}`);
    };
    send({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-11-25', capabilities: {}, clientInfo: { name: 'smoke', version: '0' } } });
    const init = await waitFor(1);
    expect(init.result.serverInfo).toEqual({ name: 'pulsecommit', version: VERSION });
    send({ jsonrpc: '2.0', method: 'notifications/initialized' });
    send({ jsonrpc: '2.0', id: 2, method: 'tools/list' });
    const list = await waitFor(2);
    expect(list.result.tools.map((t: { name: string }) => t.name)).toEqual(['get_overview', 'get_day', 'get_daily_metrics', 'list_workouts', 'get_workout', 'get_samples']);
    send({ jsonrpc: '2.0', id: 3, method: 'tools/call', params: { name: 'get_day', arguments: { date: '2026-05-03' } } });
    const call = await waitFor(3);
    expect(JSON.parse(call.result.content[0].text).date).toBe('2026-05-03');
    child.stdin.end();
    child.kill();
    for (const line of stdout.split('\n').filter((l) => l.length > 0)) {
      expect(JSON.parse(line)).toMatchObject({ jsonrpc: '2.0' });
    }
  });

  test('the SDK stdio client connects to the built binary', async () => {
    const transport = new StdioClientTransport({ command: process.execPath, args: [BIN], env: { PULSECOMMIT_PATH: EXPORT_V1 }, stderr: 'pipe' });
    const client = new Client({ name: 'smoke', version: '0' });
    await client.connect(transport);
    const { tools } = await client.listTools();
    expect(tools).toHaveLength(6);
    const overview = await client.callTool({ name: 'get_overview', arguments: {} });
    expect(overview.isError).toBeFalsy();
    await client.close();
  });
});
