import { OAuthProvider } from '@cloudflare/workers-oauth-provider';
import { handleAuthorize } from './authorize.js';
import { type Env, publicOrigin, stateStub } from './env.js';
import { handleIngest, RECEIVER } from './ingest.js';
import { handleMcp, type McpProps } from './mcp.js';
import { guardRegistration } from './register.js';
import { logEvent, runtime } from './runtime.js';

export { PulseState } from './state.js';

const MCP_PATH = '/mcp';
const RESOURCE_METADATA_PATH = '/.well-known/oauth-protected-resource';
const KNOWN_ROUTES = new Set(['/', '/healthz', '/mcp', '/ingest', '/authorize', '/token', '/register']);

function text(body: string, status = 200): Response {
  return new Response(body, { status, headers: { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' } });
}

function statusLine(request: Request, line: string): Response {
  if (request.method === 'GET' || request.method === 'HEAD') return text(line);
  return Response.json({ error: 'method_not_allowed', receiver: RECEIVER }, { status: 405, headers: { Allow: 'GET, HEAD', 'Cache-Control': 'no-store' } });
}

function resourceMetadata(origin: string): { resource: string; authorization_servers: string[] } {
  return { resource: `${origin}${MCP_PATH}`, authorization_servers: [origin] };
}

const apiHandler = {
  fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    return handleMcp(request, env, (ctx as ExecutionContext & { props?: McpProps }).props);
  },
};

const defaultHandler = {
  async fetch(request: Request, env: Env): Promise<Response> {
    const { pathname } = new URL(request.url);
    switch (pathname) {
      case '/':
        return statusLine(request, 'pulsecommit-mcp remote, see /mcp\n');
      case '/healthz':
        return statusLine(request, 'ok\n');
      case '/ingest':
        return handleIngest(request, env);
      case '/authorize':
        return handleAuthorize(request, env);
      default:
        return text('not found\n', 404);
    }
  },
};

const providers = new Map<string, OAuthProvider<Env>>();

function providerFor(origin: string): OAuthProvider<Env> {
  let provider = providers.get(origin);
  if (!provider) {
    provider = new OAuthProvider<Env>({
      apiRoute: MCP_PATH,
      apiHandler,
      defaultHandler,
      authorizeEndpoint: '/authorize',
      tokenEndpoint: '/token',
      clientRegistrationEndpoint: '/register',
      resourceMetadata: resourceMetadata(origin),
      onError: ({ code, status }) => {
        logEvent({ event: 'oauth_error', code, status });
      },
    });
    if (providers.size >= 8) providers.clear();
    providers.set(origin, provider);
  }
  return provider;
}

async function serve(request: Request, env: Env, ctx: ExecutionContext, route: string): Promise<Response> {
  if (route === '/' || route === '/healthz') return defaultHandler.fetch(request, env);
  const origin = publicOrigin(env, request);
  if (origin === undefined) {
    logEvent({ event: 'config_error', code: 'public_url_missing' });
    return text('PUBLIC_URL is not set. Set it to the public origin of the Worker.\n', 500);
  }
  if (new URL(request.url).origin !== origin) {
    logEvent({ event: 'config_error', code: 'public_url_mismatch' });
    return text('PUBLIC_URL does not match the address this request arrived at. Set PUBLIC_URL to the public origin of the Worker.\n', 500);
  }
  if (request.method === 'GET' && new URL(request.url).pathname === RESOURCE_METADATA_PATH) {
    return Response.json(
      { ...resourceMetadata(origin), bearer_methods_supported: ['header'] },
      { headers: { 'Cache-Control': 'public, max-age=3600', 'Access-Control-Allow-Origin': '*' } },
    );
  }
  if (route === '/register' && request.method === 'POST') {
    const guarded = await guardRegistration(request, env);
    if (guarded instanceof Response) return guarded;
    let created = false;
    try {
      const response = await providerFor(origin).fetch(guarded.request, env, ctx);
      created = response.status === 201;
      return response;
    } finally {
      if (!created && guarded.slot !== undefined) await stateStub(env).releaseRate(guarded.slot);
    }
  }
  return providerFor(origin).fetch(request, env, ctx);
}

function routeLabel(pathname: string): string {
  if (KNOWN_ROUTES.has(pathname)) return pathname;
  if (pathname.startsWith('/.well-known/')) return '/.well-known';
  return 'other';
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const started = runtime.now();
    const route = routeLabel(new URL(request.url).pathname);
    let status = 500;
    try {
      const response = await serve(request, env, ctx, route);
      status = response.status;
      return response;
    } catch {
      logEvent({ event: 'unhandled_error', route });
      return text('internal error\n', 500);
    } finally {
      logEvent({ route, method: request.method, status, ms: runtime.now() - started });
    }
  },
};
