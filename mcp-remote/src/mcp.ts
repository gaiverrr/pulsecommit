import { createHttpHandler } from '../../mcp/src/http.js';
import { INSTRUCTIONS, type ServerOptions } from '../../mcp/src/server.js';
import { GitHubSource, isValidGitHubRef, isValidGitHubRepo } from '../../mcp/src/sources/github.js';
import type { ExportSource } from '../../mcp/src/sources/source.js';
import { type Env, OWNER, SERVER_VERSION, stateStub } from './env.js';
import {
  DAY_EXPORTED_EVENT,
  ERROR_INVALID_PARAMS,
  ERROR_METHOD_NOT_FOUND,
  type RpcOutcome,
} from './events/catalog.js';
import { DEMO_FILES } from './generated/demo-data.js';
import { ownerConfigured } from './passphrase.js';
import { logEvent, runtime } from './runtime.js';
import { cachingFetch, newBudget, parseBudget } from './sources/cached.js';
import { DemoSource } from './sources/demo.js';

export const MAX_MCP_BODY_BYTES = 1024 * 1024;
const MAX_RESULT_CHARS = 40_000;

export const REMOTE_INSTRUCTIONS = `${INSTRUCTIONS} A day.exported event carries exported dates only, never health values. When one arrives, or when a task starts without an event payload, call get_overview and read latest.date to find the newest exported day, then read it with get_day.`;
const DEMO_INSTRUCTIONS = `${REMOTE_INSTRUCTIONS} This deployment serves synthetic demo data that belongs to no real person; say so when reporting values.`;

export class ConfigurationError extends Error {
  constructor(readonly code: string) {
    super(code);
  }
}

export function buildSource(env: Env): { source: ExportSource; demo: boolean } {
  const repo = env.GITHUB_REPO?.trim();
  const token = env.GITHUB_TOKEN?.trim();
  if (!repo && !token) return { source: new DemoSource(DEMO_FILES), demo: true };
  if (!repo || !token) throw new ConfigurationError('github_source_incomplete');
  if (!isValidGitHubRepo(repo)) throw new ConfigurationError('github_repo_invalid');
  const ref = env.GITHUB_REF?.trim() || undefined;
  if (ref !== undefined && !isValidGitHubRef(ref)) throw new ConfigurationError('github_ref_invalid');
  const budget = newBudget(parseBudget(env.SUBREQUEST_BUDGET));
  const source = new GitHubSource({
    repo,
    token,
    ref,
    subdir: env.SUBDIR?.trim() || undefined,
    fetch: cachingFetch(stateStub(env), budget),
    blobCacheBytes: 8 * 1024 * 1024,
  });
  return { source, demo: false };
}

function rpcResponse(id: unknown, outcome: RpcOutcome): Response {
  const body = outcome.ok ? { jsonrpc: '2.0', id, result: outcome.result } : { jsonrpc: '2.0', id, error: outcome.error };
  return Response.json(body, { headers: { 'Cache-Control': 'no-store' } });
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

async function handleEvents(env: Env, principal: string, method: string, params: unknown): Promise<RpcOutcome> {
  switch (method) {
    case 'events/list': {
      const cursor = isRecord(params) ? params.cursor : undefined;
      if (cursor !== undefined && cursor !== null) {
        return { ok: false, error: { code: ERROR_INVALID_PARAMS, message: 'Unknown cursor' } };
      }
      return { ok: true, result: { events: [DAY_EXPORTED_EVENT] } };
    }
    case 'events/subscribe':
      return stateStub(env).subscribe(principal, params);
    case 'events/unsubscribe':
      return stateStub(env).unsubscribe(principal, params);
    default:
      return { ok: false, error: { code: ERROR_METHOD_NOT_FOUND, message: 'Method not found' } };
  }
}

async function serverOptions(env: Env): Promise<ServerOptions> {
  const { source, demo } = buildSource(env);
  return {
    source,
    serverVersion: SERVER_VERSION,
    maxResultChars: MAX_RESULT_CHARS,
    logger: (line) => runtime.log(line),
    instructions: demo ? DEMO_INSTRUCTIONS : REMOTE_INSTRUCTIONS,
    sourceNote: demo ? await source.describe() : undefined,
  };
}

function jsonError(status: number, code: string): Response {
  return Response.json({ error: code }, { status, headers: { 'Cache-Control': 'no-store' } });
}

export async function handleMcp(request: Request, env: Env, principal: string | undefined): Promise<Response> {
  if (!ownerConfigured(env.OWNER_PASSPHRASE_HASH)) return jsonError(503, 'owner_not_configured');
  if (principal !== OWNER) return jsonError(403, 'forbidden');
  try {
    buildSource(env);
  } catch (error) {
    if (error instanceof ConfigurationError) {
      logEvent({ event: 'config_error', code: error.code });
      return jsonError(500, error.code);
    }
    throw error;
  }

  if (request.method === 'POST') {
    if (Number(request.headers.get('content-length') ?? '0') > MAX_MCP_BODY_BYTES) return jsonError(413, 'request_too_large');
    const text = await request.clone().text();
    if (text.length > MAX_MCP_BODY_BYTES) return jsonError(413, 'request_too_large');
    let message: unknown;
    try {
      message = JSON.parse(text);
    } catch {
      message = undefined;
    }
    if (isRecord(message) && typeof message.method === 'string' && message.method.startsWith('events/')) {
      const hasId = typeof message.id === 'string' || typeof message.id === 'number';
      if (!hasId) return new Response(null, { status: 202 });
      const outcome = await handleEvents(env, principal, message.method, message.params);
      logEvent({ event: 'rpc', method: message.method, result: outcome.ok ? 'ok' : outcome.error.code });
      return rpcResponse(message.id, outcome);
    }
  }

  const handler = createHttpHandler(() => serverOptions(env), {
    extraCapabilities: { events: {} },
    onerror: () => logEvent({ event: 'mcp_error' }),
  });
  return handler.fetch(request);
}
