import { spawn, spawnSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { PassThrough, Writable } from 'node:stream';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { describe, expect, test } from 'vitest';
import { createServer } from '../src/server.js';
import { LocalSource } from '../src/sources/local.js';
import type { ExportSource } from '../src/sources/source.js';
import { connectStdio } from '../src/stdio.js';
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

const INITIALIZE = { jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-11-25', capabilities: {}, clientInfo: { name: 'smoke', version: '0' } } };
const INITIALIZED = { jsonrpc: '2.0', method: 'notifications/initialized' };
const GET_DAY = { jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: 'get_day', arguments: { date: '2026-05-03' } } };
const GET_OVERVIEW = { jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: 'get_overview', arguments: {} } };

function lines(...messages: object[]): string {
  return messages.map((m) => `${JSON.stringify(m)}\n`).join('');
}

function responses(stdout: string): Record<string, any>[] {
  return stdout
    .split('\n')
    .filter((l) => l.length > 0)
    .map((l) => JSON.parse(l) as Record<string, any>);
}

function runPiped(input: string) {
  return new Promise<{ code: number | null; stdout: string; ms: number }>((resolve, reject) => {
    const started = Date.now();
    const child = spawn(process.execPath, [BIN], { env: cleanEnv({ PULSECOMMIT_PATH: EXPORT_V1 }), stdio: ['pipe', 'pipe', 'pipe'] });
    let stdout = '';
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk: string) => {
      stdout += chunk;
    });
    const timer = setTimeout(() => {
      child.kill('SIGKILL');
      reject(new Error(`process did not exit; stdout: ${stdout}`));
    }, 15_000);
    child.on('close', (code) => {
      clearTimeout(timer);
      resolve({ code, stdout, ms: Date.now() - started });
    });
    child.stdin.end(input);
  });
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

describe('stdin end', () => {
  test('a tool call piped with stdin closed right after it is answered and the process exits 0', async () => {
    const r = await runPiped(lines(INITIALIZE, INITIALIZED, GET_DAY));
    expect(r.code).toBe(0);
    const out = responses(r.stdout);
    expect(out.map((m) => m.id)).toEqual([1, 2]);
    expect(out.every((m) => m.jsonrpc === '2.0')).toBe(true);
    expect(JSON.parse(out[1]!.result.content[0].text).date).toBe('2026-05-03');
  });

  test('closing stdin with nothing in flight exits 0 promptly', async () => {
    const empty = await runPiped('');
    expect(empty.code).toBe(0);
    expect(empty.stdout).toBe('');
    expect(empty.ms).toBeLessThan(5_000);
    const initOnly = await runPiped(lines(INITIALIZE));
    expect(initOnly.code).toBe(0);
    expect(responses(initOnly.stdout).map((m) => m.id)).toEqual([1]);
    expect(initOnly.ms).toBeLessThan(5_000);
  });

  test('a hung request does not keep the server alive past the drain timeout', async () => {
    const local = new LocalSource(EXPORT_V1);
    const hanging: ExportSource = {
      kind: 'local',
      openWorld: false,
      describe: () => local.describe(),
      listDays: () => new Promise<string[]>(() => {}),
      readJson: (date, file) => local.readJson(date, file),
      readText: (date, file) => local.readText(date, file),
      listSampleCategories: (date) => local.listSampleCategories(date),
      readSamples: (date, category) => local.readSamples(date, category),
      readWorkoutTimes: (date, id, type) => local.readWorkoutTimes(date, id, type),
    };
    const server = createServer({ source: hanging, serverVersion: '0.0.0-test', maxResultChars: 40_000, logger: () => {} });
    const input = new PassThrough();
    const output = new PassThrough();
    let stdout = '';
    output.setEncoding('utf8');
    output.on('data', (chunk: string) => {
      stdout += chunk;
    });
    const session = await connectStdio(server, { input, output, drainTimeoutMs: 200 });
    const started = Date.now();
    input.end(lines(INITIALIZE, INITIALIZED, GET_OVERVIEW));
    const closed = await session.closed;
    expect(closed).toEqual({ reason: 'timeout', unfinished: 1 });
    expect(Date.now() - started).toBeLessThan(2_000);
    expect(responses(stdout).map((m) => m.id)).toEqual([1]);
  });

  test('a reader that never drains stdout does not keep the server alive past the drain timeout', async () => {
    const server = createServer({ source: new LocalSource(EXPORT_V1), serverVersion: '0.0.0-test', maxResultChars: 40_000, logger: () => {} });
    const input = new PassThrough();
    const output = new Writable({ highWaterMark: 16, write: () => {} });
    const session = await connectStdio(server, { input, output, drainTimeoutMs: 200 });
    const started = Date.now();
    input.end(lines(INITIALIZE, INITIALIZED, GET_DAY));
    const closed = await session.closed;
    expect(closed.reason).toBe('timeout');
    expect(Date.now() - started).toBeLessThan(700);
  });

  test('the last request is answered even without a trailing newline', async () => {
    const r = await runPiped(lines(INITIALIZE, INITIALIZED) + JSON.stringify(GET_DAY));
    expect(r.code).toBe(0);
    expect(responses(r.stdout).map((m) => m.id)).toEqual([1, 2]);
  });

  test('a drained session reports drained with nothing unfinished', async () => {
    const server = createServer({ source: new LocalSource(EXPORT_V1), serverVersion: '0.0.0-test', maxResultChars: 40_000, logger: () => {} });
    const input = new PassThrough();
    const output = new PassThrough();
    output.resume();
    const session = await connectStdio(server, { input, output, drainTimeoutMs: 5_000 });
    input.end(lines(INITIALIZE, INITIALIZED, GET_DAY));
    expect(await session.closed).toEqual({ reason: 'drained', unfinished: 0 });
  });
});
