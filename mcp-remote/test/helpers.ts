import { abortAllDurableObjects, createExecutionContext, reset, runDurableObjectAlarm, runInDurableObject, waitOnExecutionContext } from 'cloudflare:test';
import { env as workerEnv } from 'cloudflare:workers';
import { afterEach, beforeEach } from 'vitest';
import type { Env } from '../src/env';
import { stateStub } from '../src/env';
import worker from '../src/index';
import { resetScopeMemo } from '../src/mcp';
import { resetRuntime, runtime } from '../src/runtime';

export const ORIGIN = 'https://mcp.example.com';
export const MCP_URL = `${ORIGIN}/mcp`;
export const PASSPHRASE = 'correct horse battery staple';
export const INGEST_TOKEN = 'synthetic-ingest-token-0123456789abcdef';
export const REDIRECT_URI = 'https://client.example.com/oauth/callback';

export const env = workerEnv as unknown as Env;

export interface Recorded {
  url: string;
  method: string;
  headers: Record<string, string>;
  body: string;
  redirect?: string;
}

export interface Harness {
  logs: string[];
  calls: Recorded[];
  clock: { now: number };
  sleeps: number[];
  respond: (call: Recorded) => Response | Promise<Response>;
}

export const harness: Harness = {
  logs: [],
  calls: [],
  clock: { now: 0 },
  sleeps: [],
  respond: () => new Response('no handler', { status: 500 }),
};

export function installHarness(): void {
  beforeEach(() => {
    harness.logs = [];
    harness.calls = [];
    harness.clock = { now: Date.now() + 60_000 };
    harness.sleeps = [];
    resetScopeMemo();
    runtime.sleep = async (ms) => {
      harness.sleeps.push(ms);
    };
    harness.respond = () => new Response('no handler', { status: 500 });
    runtime.now = () => harness.clock.now;
    runtime.log = (line) => harness.logs.push(line);
    runtime.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
      const request = new Request(input as RequestInfo, init);
      const call: Recorded = {
        url: request.url,
        method: request.method,
        headers: Object.fromEntries(request.headers),
        body: request.method === 'GET' ? '' : await request.text(),
        redirect: init?.redirect,
      };
      harness.calls.push(call);
      const signal = init?.signal;
      if (!signal) return harness.respond(call);
      return Promise.race([
        Promise.resolve(harness.respond(call)),
        new Promise<Response>((_, reject) => signal.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')))),
      ]);
    }) as typeof fetch;
  });
  afterEach(async () => {
    resetRuntime();
    await reset();
    await abortAllDurableObjects();
  });
}

export async function app(request: Request, overrides: Partial<Record<keyof Env, unknown>> = {}): Promise<Response> {
  const ctx = createExecutionContext();
  const response = await worker.fetch(request, { ...env, ...overrides } as Env, ctx);
  await waitOnExecutionContext(ctx);
  return response;
}

export function get(path: string, headers: Record<string, string> = {}): Promise<Response> {
  return app(new Request(`${ORIGIN}${path}`, { headers }));
}

function base64url(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export async function pkce(): Promise<{ verifier: string; challenge: string }> {
  const verifier = base64url(crypto.getRandomValues(new Uint8Array(32)));
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
  return { verifier, challenge: base64url(new Uint8Array(digest)) };
}

let registrations = 0;

export async function registerClient(metadata: Record<string, unknown> = {}, ip?: string): Promise<{ client_id: string; [key: string]: unknown }> {
  registrations += 1;
  const response = await app(
    new Request(`${ORIGIN}/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'CF-Connecting-IP': ip ?? `192.0.2.${registrations % 250}` },
      body: JSON.stringify({
        client_name: 'Synthetic Test Client',
        redirect_uris: [REDIRECT_URI],
        token_endpoint_auth_method: 'none',
        grant_types: ['authorization_code', 'refresh_token'],
        response_types: ['code'],
        ...metadata,
      }),
    }),
  );
  if (response.status !== 201) throw new Error(`registration failed: ${response.status} ${await response.text()}`);
  return response.json();
}

export interface ConsentPage {
  response: Response;
  html: string;
  handle: string;
  cookie: string;
  url: string;
}

export function authorizeUrl(clientId: string, challenge: string, extra: Record<string, string> = {}): string {
  const params = new URLSearchParams({
    response_type: 'code',
    client_id: clientId,
    redirect_uri: REDIRECT_URI,
    state: 'state-123',
    code_challenge: challenge,
    code_challenge_method: 'S256',
    resource: MCP_URL,
    ...extra,
  });
  return `${ORIGIN}/authorize?${params}`;
}

export async function openConsent(url: string, overrides: Partial<Record<keyof Env, unknown>> = {}, ip?: string): Promise<ConsentPage> {
  registrations += 1;
  const response = await app(new Request(url, { redirect: 'manual', headers: { 'CF-Connecting-IP': ip ?? `192.0.2.${registrations % 250}` } }), overrides);
  const html = await response.clone().text();
  const handle = /name="handle" value="([^"]*)"/.exec(html)?.[1] ?? '';
  const cookie = (response.headers.getSetCookie?.() ?? [])
    .map((value) => value.split(';')[0])
    .join('; ');
  return { response, html, handle, cookie, url };
}

export function submitConsent(
  page: ConsentPage,
  fields: Record<string, string>,
  options: { ip?: string; overrides?: Partial<Record<keyof Env, unknown>>; cookie?: string } = {},
): Promise<Response> {
  return app(
    new Request(page.url, {
      method: 'POST',
      redirect: 'manual',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
        Cookie: options.cookie ?? page.cookie,
        'CF-Connecting-IP': options.ip ?? '198.51.100.7',
      },
      body: new URLSearchParams({ handle: page.handle, ...fields }).toString(),
    }),
    options.overrides,
  );
}

export function tokenRequest(fields: Record<string, string>): Promise<Response> {
  return app(
    new Request(`${ORIGIN}/token`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams(fields).toString(),
    }),
  );
}

export async function obtainToken(): Promise<string> {
  const client = await registerClient();
  const { verifier, challenge } = await pkce();
  const page = await openConsent(authorizeUrl(client.client_id, challenge));
  const approved = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE });
  const location = approved.headers.get('Location');
  if (approved.status !== 302 || !location) throw new Error(`consent failed: ${approved.status} ${await approved.text()}`);
  const code = new URL(location).searchParams.get('code') ?? '';
  const response = await tokenRequest({
    grant_type: 'authorization_code',
    code,
    client_id: client.client_id,
    redirect_uri: REDIRECT_URI,
    code_verifier: verifier,
    resource: MCP_URL,
  });
  if (response.status !== 200) throw new Error(`token exchange failed: ${response.status} ${await response.text()}`);
  return ((await response.json()) as { access_token: string }).access_token;
}

export async function rpc(
  token: string,
  method: string,
  params?: unknown,
  options: { id?: number | null; headers?: Record<string, string>; overrides?: Partial<Record<keyof Env, unknown>> } = {},
): Promise<{ status: number; headers: Headers; body: any }> {
  const message: Record<string, unknown> = { jsonrpc: '2.0', method };
  if (options.id !== null) message.id = options.id ?? 1;
  if (params !== undefined) message.params = params;
  const response = await app(
    new Request(MCP_URL, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json, text/event-stream',
        Authorization: `Bearer ${token}`,
        ...options.headers,
      },
      body: JSON.stringify(message),
    }),
    options.overrides,
  );
  const text = await response.text();
  let body: any;
  if ((response.headers.get('content-type') ?? '').includes('text/event-stream')) {
    const data = text.split('\n').find((line) => line.startsWith('data: '));
    body = data ? JSON.parse(data.slice(6)) : undefined;
  } else {
    try {
      body = JSON.parse(text);
    } catch {
      body = text;
    }
  }
  return { status: response.status, headers: response.headers, body };
}

export async function fireAlarm(): Promise<boolean> {
  return runDurableObjectAlarm(stateStub(env));
}

export function state() {
  return stateStub(env);
}

export function ingest(
  body: unknown,
  options: { token?: string | null; raw?: string; overrides?: Partial<Record<keyof Env, unknown>> } = {},
): Promise<Response> {
  const headers: Record<string, string> = { 'Content-Type': 'application/json' };
  if (options.token !== null) headers.Authorization = `Bearer ${options.token ?? INGEST_TOKEN}`;
  return app(new Request(`${ORIGIN}/ingest`, { method: 'POST', headers, body: options.raw ?? JSON.stringify(body) }), options.overrides);
}

export async function alarmAt(): Promise<number | null> {
  return runInDurableObject(state(), (_instance, durable) => durable.storage.getAlarm());
}

export function dailyExport(date: string, key = `pc-${date}-0123456789ab`): Record<string, unknown> {
  return {
    schema_version: '1.0',
    event_type: 'daily_export',
    date,
    idempotency_key: key,
    summary: { date, metrics: { steps: { total: 424242 } } },
    summary_markdown: 'SYNTHETIC-MARKDOWN-CANARY steps 424242',
    files: [{ path: 'samples/steps.json', bytes: 10 }],
  };
}

export const SECRET_A = `whsec_${btoa('synthetic-signing-key-A-0123456789')}`;
export const SECRET_B = `whsec_${btoa('synthetic-signing-key-B-9876543210')}`;
export const CALLBACK = 'https://receiver.example.com/mcp-events/callback_1';

export interface Subscriber {
  verifications: Recorded[];
  events: Recorded[];
  status: number;
}

export function subscriber(): Subscriber {
  const seen: Subscriber = { verifications: [], events: [], status: 204 };
  harness.respond = (call) => {
    const body = JSON.parse(call.body) as { type?: string; challenge?: string };
    if (body.type === 'verification') {
      seen.verifications.push(call);
      return Response.json({ challenge: body.challenge });
    }
    seen.events.push(call);
    return new Response(null, { status: seen.status });
  };
  return seen;
}

export function subscribeParams(extra: Record<string, unknown> = {}, delivery: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    name: 'day.exported',
    arguments: {},
    delivery: { mode: 'webhook', url: CALLBACK, secret: SECRET_A, ...delivery },
    cursor: null,
    ...extra,
  };
}

export async function dumpState(): Promise<string> {
  return runInDurableObject(state(), (_instance, durable) => {
    const sql = durable.storage.sql;
    const tables = sql.exec<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE '\\_%' ESCAPE '\\' AND name NOT LIKE 'sqlite%'").toArray();
    const dump: Record<string, unknown> = {};
    for (const { name } of tables) dump[name] = sql.exec(`SELECT * FROM ${name}`).toArray();
    return JSON.stringify(dump);
  });
}

export async function obtainTokenFor(name: string): Promise<{ token: string; clientId: string }> {
  const client = await registerClient({ client_name: name });
  const { verifier, challenge } = await pkce();
  const page = await openConsent(authorizeUrl(client.client_id, challenge));
  const approved = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE });
  const code = new URL(approved.headers.get('Location') as string).searchParams.get('code') ?? '';
  const response = await tokenRequest({
    grant_type: 'authorization_code',
    code,
    client_id: client.client_id,
    redirect_uri: REDIRECT_URI,
    code_verifier: verifier,
    resource: MCP_URL,
  });
  return { token: ((await response.json()) as { access_token: string }).access_token, clientId: client.client_id };
}
