import { promises as fs } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/client';
import { InMemoryTransport } from '@modelcontextprotocol/server';
import { createServer } from '../src/server.js';
import { LocalSource } from '../src/sources/local.js';
import type { ExportSource } from '../src/sources/source.js';

export const MCP_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
export const FIXTURES = path.join(MCP_ROOT, 'fixtures');
export const EXPORT_V1 = path.join(FIXTURES, 'export-v1');
export const STALE_V1 = path.join(FIXTURES, 'stale-v1');

export interface ToolCall {
  isError: boolean;
  text: string;
  json: Record<string, unknown>;
}

export interface Harness {
  client: Client;
  logs: string[];
  call(name: string, args?: Record<string, unknown>): Promise<ToolCall>;
  close(): Promise<void>;
}

export async function connect(dataPath: string, options: { subdir?: string; maxResultChars?: number } = {}): Promise<Harness> {
  return connectSource(new LocalSource(dataPath, options.subdir), options);
}

export async function connectSource(source: ExportSource, options: { maxResultChars?: number } = {}): Promise<Harness> {
  const logs: string[] = [];
  const server = createServer({
    source,
    serverVersion: '0.0.0-test',
    maxResultChars: options.maxResultChars ?? 40_000,
    logger: (line) => logs.push(line),
  });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await server.connect(serverTransport);
  const client = new Client({ name: 'test', version: '0.0.0' });
  await client.connect(clientTransport);
  return {
    client,
    logs,
    async call(name, args = {}) {
      const result = await client.callTool({ name, arguments: args });
      const content = result.content as { type: string; text: string }[];
      const text = content[0]?.text ?? '';
      let json: Record<string, unknown> = {};
      try {
        json = JSON.parse(text) as Record<string, unknown>;
      } catch {
        json = {};
      }
      return { isError: result.isError === true, text, json };
    },
    async close() {
      await client.close();
      await server.close();
    },
  };
}

export function errorCode(call: ToolCall): string | undefined {
  return (call.json.error as { code?: string } | undefined)?.code;
}

export async function tempDir(prefix = 'pulsecommit-mcp-'): Promise<string> {
  return fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), prefix)));
}

export async function copyExport(target: string, source = EXPORT_V1): Promise<string> {
  await fs.cp(source, target, { recursive: true });
  return target;
}

export async function editSummary(dayDir: string, edit: (summary: Record<string, unknown>) => void): Promise<void> {
  const file = path.join(dayDir, 'summary.json');
  const summary = JSON.parse(await fs.readFile(file, 'utf8')) as Record<string, unknown>;
  edit(summary);
  await fs.writeFile(file, JSON.stringify(summary, null, 2));
}

export interface Table {
  columns: string[];
  units: (string | null)[];
  rows: unknown[][];
}

export function column(table: Table, name: string): unknown[] {
  const index = table.columns.indexOf(name);
  if (index === -1) throw new Error(`no column ${name}`);
  return table.rows.map((row) => row[index]);
}

export function cell(table: Table, key: unknown, name: string): unknown {
  const row = table.rows.find((r) => r[0] === key);
  if (!row) throw new Error(`no row ${String(key)}`);
  return row[table.columns.indexOf(name)];
}
