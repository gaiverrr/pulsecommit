import { createHttpHandler } from '../../mcp/src/http.js';
import { INSTRUCTIONS, type OverviewCache, type ServerOptions } from '../../mcp/src/server.js';
import { GitHubSource, isValidGitHubRef, isValidGitHubRepo } from '../../mcp/src/sources/github.js';
import type { ExportSource } from '../../mcp/src/sources/source.js';
import { readRequestLimited } from './body.js';
import { type Env, OWNER, SERVER_VERSION, stateStub } from './env.js';
import { ERROR_INVALID_PARAMS, ERROR_METHOD_NOT_FOUND, EVENTS, type RpcOutcome } from './events/catalog.js';
import { DEMO_FILES } from './generated/demo-data.js';
import { ownerConfigured } from './passphrase.js';
import { logEvent, runtime } from './runtime.js';
import { cachingFetch, newBudget, parseBudget } from './sources/cached.js';
import { DemoSource } from './sources/demo.js';
import { DEMO_FINGERPRINT, sourceFingerprint, type WarmConfig } from './sources/github-objects.js';

export const MAX_MCP_BODY_BYTES = 1024 * 1024;
const MAX_RESULT_CHARS = 40_000;
export const OVERVIEW_CACHE_SCHEMA = 1;
const MODERN_VERSION = '2026-07-28';
const VERSION_META_KEY = 'io.modelcontextprotocol/protocolVersion';
const ERROR_INVALID_REQUEST = -32600;
const ERROR_HEADER_MISMATCH = -32020;

export const REMOTE_INSTRUCTIONS = `${INSTRUCTIONS} A day.exported event carries the summary of each exported day in summaries: work from that event data. If a date is listed in dates but missing from summaries, or when a task starts without an event payload, call get_overview and read latest.date to find the newest exported day, then read it with get_day. The tools read the repository, which may not hold the exported day. A workout.finished event carries the workout summary itself and arrives before that day is exported to the repository: work from the event data, and do not expect get_workout, list_workouts or get_day to show that workout until a later day.exported event names the day the workout started (the event date is the day it ended). If workout.recorded_intervals_omitted is present, the laps were left out because the event was too large. If a tool answers read_budget_exhausted, repeat the same call as its hint says.`;
const DEMO_INSTRUCTIONS = `${REMOTE_INSTRUCTIONS} This deployment serves synthetic demo data that belongs to no real person; say so when reporting values.`;

export class ConfigurationError extends Error {
  constructor(readonly code: string) {
    super(code);
  }
}

export interface McpProps {
  principal?: unknown;
  clientId?: unknown;
}

type SourceConfig = { demo: true } | { demo: false; warm: WarmConfig };

export function sourceConfig(env: Env): SourceConfig {
  const repo = env.GITHUB_REPO?.trim();
  const token = env.GITHUB_TOKEN?.trim();
  if (!repo && !token) return { demo: true };
  if (!repo || !token) throw new ConfigurationError('github_source_incomplete');
  if (!isValidGitHubRepo(repo)) throw new ConfigurationError('github_repo_invalid');
  const ref = env.GITHUB_REF?.trim() || undefined;
  if (ref !== undefined && !isValidGitHubRef(ref)) throw new ConfigurationError('github_ref_invalid');
  return { demo: false, warm: { repo, token, ref, subdir: env.SUBDIR?.trim() || undefined, budget: parseBudget(env.SUBREQUEST_BUDGET) } };
}

export function warmConfig(env: Env): WarmConfig | undefined {
  try {
    const config = sourceConfig(env);
    return config.demo ? undefined : config.warm;
  } catch {
    return undefined;
  }
}

function buildSource(env: Env, config: SourceConfig, tool: string | undefined): ExportSource {
  if (config.demo) return new DemoSource(DEMO_FILES);
  const { warm } = config;
  return new GitHubSource({
    repo: warm.repo,
    token: warm.token,
    ref: warm.ref,
    subdir: warm.subdir,
    fetch: cachingFetch(stateStub(env), newBudget(warm.budget), { prefetchSummaries: tool === 'get_overview', subdir: warm.subdir, warm }),
    blobCacheBytes: 8 * 1024 * 1024,
  });
}

let confirmedScope: string | undefined;

export function resetScopeMemo(): void {
  confirmedScope = undefined;
}

async function ensureCacheScope(env: Env, config: SourceConfig): Promise<void> {
  const fingerprint = config.demo ? DEMO_FINGERPRINT : sourceFingerprint(config.warm.repo, config.warm.ref, config.warm.subdir);
  if (confirmedScope === fingerprint) return;
  const { wiped } = await stateStub(env).cacheScope(fingerprint);
  if (wiped) logEvent({ event: 'cache_wiped' });
  confirmedScope = fingerprint;
}

function overviewCache(env: Env): OverviewCache {
  const key = (revision: string): string => `overview:${OVERVIEW_CACHE_SCHEMA}:${SERVER_VERSION}:${revision}`;
  return {
    async get(revision) {
      const stored = await stateStub(env).derivedGet(key(revision));
      if (stored === null) return undefined;
      try {
        return JSON.parse(stored) as unknown;
      } catch {
        return undefined;
      }
    },
    async put(revision, overview) {
      await stateStub(env)
        .derivedPut(key(revision), JSON.stringify(overview))
        .catch(() => {});
    },
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function rpcError(status: number, id: unknown, code: number, message: string, data?: Record<string, unknown>): Response {
  const error = data === undefined ? { code, message } : { code, message, data };
  return Response.json({ jsonrpc: '2.0', id, error }, { status, headers: { 'Cache-Control': 'no-store' } });
}

function rpcResponse(id: unknown, outcome: RpcOutcome, modern: boolean): Response {
  const body = outcome.ok
    ? { jsonrpc: '2.0', id, result: modern ? { ...outcome.result, resultType: 'complete' } : outcome.result }
    : { jsonrpc: '2.0', id, error: outcome.error };
  return Response.json(body, { headers: { 'Cache-Control': 'no-store' } });
}

function isEventsCall(value: unknown): value is Record<string, unknown> & { method: string } {
  return isRecord(value) && typeof value.method === 'string' && value.method.startsWith('events/');
}

async function dispatchEvents(env: Env, principal: string, method: string, params: unknown): Promise<RpcOutcome> {
  switch (method) {
    case 'events/list': {
      const cursor = isRecord(params) ? params.cursor : undefined;
      if (cursor !== undefined && cursor !== null) {
        return { ok: false, error: { code: ERROR_INVALID_PARAMS, message: 'Unknown cursor' } };
      }
      return { ok: true, result: { events: [...EVENTS] } };
    }
    case 'events/subscribe':
      return stateStub(env).subscribe(principal, params);
    case 'events/unsubscribe':
      return stateStub(env).unsubscribe(principal, params);
    default:
      return { ok: false, error: { code: ERROR_METHOD_NOT_FOUND, message: 'Method not found' } };
  }
}

async function handleEvents(request: Request, env: Env, principal: string, message: Record<string, unknown> & { method: string }): Promise<Response> {
  if (message.id === undefined) return new Response(null, { status: 202 });
  if (typeof message.id !== 'string' && typeof message.id !== 'number') {
    return rpcError(400, null, ERROR_INVALID_REQUEST, 'Bad Request: id must be a string or a number');
  }
  const meta = isRecord(message.params) && isRecord(message.params._meta) ? message.params._meta : undefined;
  const bodyVersion = typeof meta?.[VERSION_META_KEY] === 'string' ? (meta[VERSION_META_KEY] as string) : undefined;
  const headerVersion = request.headers.get('mcp-protocol-version') ?? undefined;
  const modern = bodyVersion === MODERN_VERSION || headerVersion === MODERN_VERSION;
  if (modern) {
    if (bodyVersion !== undefined && headerVersion !== undefined && bodyVersion !== headerVersion) {
      return rpcError(400, message.id, ERROR_HEADER_MISMATCH, 'Bad Request: the MCP-Protocol-Version header and the body envelope disagree', {
        mismatch: { header: 'MCP-Protocol-Version' },
      });
    }
    if (request.headers.get('mcp-method') !== message.method) {
      return rpcError(400, message.id, ERROR_HEADER_MISMATCH, 'Bad Request: the Mcp-Method header and the body method disagree', {
        mismatch: { header: 'Mcp-Method' },
      });
    }
  }
  const outcome = await dispatchEvents(env, principal, message.method, message.params);
  logEvent({ event: 'rpc', method: message.method, result: outcome.ok ? 'ok' : outcome.error.code });
  return rpcResponse(message.id, outcome, modern);
}

async function serverOptions(env: Env, config: SourceConfig, tool: string | undefined): Promise<ServerOptions> {
  const source = buildSource(env, config, tool);
  return {
    source,
    serverVersion: SERVER_VERSION,
    maxResultChars: MAX_RESULT_CHARS,
    logger: (line) => runtime.log(line),
    instructions: config.demo ? DEMO_INSTRUCTIONS : REMOTE_INSTRUCTIONS,
    sourceNote: config.demo ? await source.describe() : undefined,
    overviewCache: config.demo ? undefined : overviewCache(env),
  };
}

function jsonError(status: number, code: string): Response {
  return Response.json({ error: code }, { status, headers: { 'Cache-Control': 'no-store' } });
}

export async function handleMcp(request: Request, env: Env, props: McpProps | undefined): Promise<Response> {
  if (!ownerConfigured(env.OWNER_PASSPHRASE_HASH)) return jsonError(503, 'owner_not_configured');
  if (props?.principal !== OWNER || typeof props.clientId !== 'string' || props.clientId === '') return jsonError(403, 'forbidden');
  const principal = `${OWNER}:${props.clientId}`;
  let config: SourceConfig;
  try {
    config = sourceConfig(env);
  } catch (error) {
    if (!(error instanceof ConfigurationError)) throw error;
    logEvent({ event: 'config_error', code: error.code });
    return jsonError(500, error.code);
  }

  let forwarded = request;
  let tool: string | undefined;
  if (request.method === 'POST') {
    const text = await readRequestLimited(request, MAX_MCP_BODY_BYTES);
    if (text === undefined) return jsonError(413, 'request_too_large');
    let message: unknown;
    try {
      message = JSON.parse(text);
    } catch {
      message = undefined;
    }
    if (Array.isArray(message) && message.some(isEventsCall)) {
      return rpcError(400, null, ERROR_INVALID_REQUEST, 'Bad Request: events/* methods cannot be sent in a batch. Send each one as a single request.');
    }
    if (isEventsCall(message)) return handleEvents(request, env, principal, message);
    if (isRecord(message) && message.method === 'tools/call' && isRecord(message.params) && typeof message.params.name === 'string') {
      tool = message.params.name;
    }
    forwarded = new Request(request.url, { method: 'POST', headers: request.headers, body: text });
  }

  await ensureCacheScope(env, config);
  const handler = createHttpHandler(() => serverOptions(env, config, tool), {
    extraCapabilities: { events: {} },
    onerror: () => logEvent({ event: 'mcp_error' }),
  });
  return handler.fetch(forwarded);
}
