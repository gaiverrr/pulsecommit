import {
  AuthorizationError,
  authorizationErrorRedirect,
  type AuthRequest,
  CimdFetchError,
  type ConsentDescription,
} from '@cloudflare/workers-oauth-provider';
import { readRequestLimited } from './body.js';
import { sha256Hex } from './crypto.js';
import { type Env, OWNER, stateStub } from './env.js';
import { ownerConfigured, verifyPassphrase } from './passphrase.js';
import { logEvent, runtime } from './runtime.js';

const MAX_FORM_BYTES = 16 * 1024;
const MAX_COOKIES = 50;
const PAGE_CSP = "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'";

const STYLE = `body{margin:0;background:#0a0a0a;color:#fafafa;font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
main{max-width:26rem;margin:10vh auto;padding:1.5rem;background:#141414;border:1px solid rgba(255,255,255,.1);border-radius:16px}
h1{font-size:1.25rem;margin:0 0 1rem}p{color:#a3a3a3;margin:.5rem 0}strong,code{color:#fafafa}
code{font-family:ui-monospace,"SF Mono",Menlo,monospace}.warn{color:#FFAD33}.error{color:#FF453A}
label{display:block;margin:1rem 0 .25rem;color:#a3a3a3}
input{width:100%;box-sizing:border-box;padding:.6rem;border-radius:8px;border:1px solid rgba(255,255,255,.1);background:#1c1c1c;color:#fafafa;font:inherit}
.row{display:flex;gap:.75rem;margin-top:1.25rem}button{flex:1;padding:.7rem;border-radius:8px;border:1px solid rgba(255,255,255,.1);font:inherit;cursor:pointer;background:#1c1c1c;color:#fafafa}
button.allow{background:#A4F03A;color:#000;border-color:#A4F03A}`;

interface ShownConsent {
  clientName: string;
  clientDomain?: string;
  redirectHost: string;
  redirectIsLoopback: boolean;
}

function escapeHtml(value: string): string {
  return value.replace(/[&<>"']/g, (char) => `&#${char.charCodeAt(0)};`);
}

function htmlHeaders(extra?: Headers): Headers {
  const headers = new Headers(extra);
  headers.set('Content-Type', 'text/html; charset=utf-8');
  headers.set('Content-Security-Policy', PAGE_CSP);
  headers.set('X-Frame-Options', 'DENY');
  headers.set('X-Content-Type-Options', 'nosniff');
  headers.set('Referrer-Policy', 'no-referrer');
  headers.set('Cache-Control', 'no-store');
  return headers;
}

function shell(title: string, body: string): string {
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHtml(title)}</title><style>${STYLE}</style></head>
<body><main>${body}</main></body></html>`;
}

function messagePage(status: number, title: string, text: string, extra?: Record<string, string>): Response {
  const headers = htmlHeaders();
  for (const [name, value] of Object.entries(extra ?? {})) headers.set(name, value);
  return new Response(shell(title, `<h1>${escapeHtml(title)}</h1><p>${escapeHtml(text)}</p>`), { status, headers });
}

function shown(details: ConsentDescription): ShownConsent {
  return {
    clientName: details.clientName.slice(0, 120),
    clientDomain: details.clientDomain?.slice(0, 255),
    redirectHost: details.redirectHost.slice(0, 255),
    redirectIsLoopback: details.redirectIsLoopback,
  };
}

function consentPage(details: ShownConsent, handle: string, error?: string): string {
  const name = escapeHtml(details.clientName);
  const origin = details.clientDomain
    ? `Published by <strong>${escapeHtml(details.clientDomain)}</strong>.`
    : 'This app registered itself; its name is not verified.';
  const loopback = details.redirectIsLoopback
    ? '<p class="warn">This sends access to an app on your computer. Continue only if you just started signing in from it.</p>'
    : '';
  return shell(
    `Authorize ${details.clientName}`,
    `<h1>Allow ${name} to read your Pulse Commit export?</h1>
<p>${origin}</p>
<p>Access will be sent to <code>${escapeHtml(details.redirectHost)}</code>.</p>
${loopback}
<p>The app gets read-only tools over the exported health data and may subscribe to <code>day.exported</code> and <code>workout.finished</code> events, which carry day and workout summaries.</p>
${error ? `<p class="error">${escapeHtml(error)}</p>` : ''}
<form method="post">
<input type="hidden" name="handle" value="${escapeHtml(handle)}">
<label for="passphrase">Owner passphrase</label>
<input id="passphrase" name="passphrase" type="password" autocomplete="current-password" autofocus>
<div class="row"><button name="decision" value="deny" formnovalidate>Deny</button><button class="allow" name="decision" value="approve">Allow</button></div>
</form>`,
  );
}

export function clientIp(request: Request): string {
  return (request.headers.get('cf-connecting-ip') ?? 'unknown').slice(0, 64);
}

function tooMany(retryAfterSeconds: number | undefined, text: string): Response {
  return messagePage(429, 'Too many attempts', text, { 'Retry-After': String(retryAfterSeconds ?? 60) });
}

function issuedCookieHash(headers: Headers): string {
  const pairs = (headers.getSetCookie?.() ?? []).map((value) => value.split(';')[0] as string);
  const consent = pairs.find((pair) => pair.includes('consent')) ?? pairs[0] ?? '';
  return sha256Hex(consent);
}

function presentedCookieHashes(request: Request): string[] {
  return (request.headers.get('cookie') ?? '')
    .split(';')
    .map((pair) => pair.trim())
    .filter((pair) => pair !== '')
    .slice(0, MAX_COOKIES)
    .map(sha256Hex);
}

async function readForm(request: Request): Promise<URLSearchParams | undefined> {
  if (!(request.headers.get('content-type') ?? '').toLowerCase().startsWith('application/x-www-form-urlencoded')) return undefined;
  const text = await readRequestLimited(request, MAX_FORM_BYTES);
  return text === undefined ? undefined : new URLSearchParams(text);
}

function pkceMissing(parsed: AuthRequest): Response | undefined {
  if (parsed.codeChallenge && parsed.codeChallengeMethod === 'S256') return undefined;
  return Response.redirect(authorizationErrorRedirect(parsed, 'invalid_request', 'PKCE with the S256 method is required.'), 302);
}

function notConfigured(): Response {
  return messagePage(503, 'Not configured', 'The owner passphrase is not set on this server, so nothing can be authorized.');
}

async function authorize(request: Request, env: Env): Promise<Response> {
  const oauth = env.OAUTH_PROVIDER;
  const state = stateStub(env);
  if (request.method === 'GET') {
    const parsed = await oauth.parseAuthRequest(request);
    const refused = pkceMissing(parsed);
    if (refused) return refused;
    if (!ownerConfigured(env.OWNER_PASSPHRASE_HASH)) return notConfigured();
    const opened = await state.takeRate('authorize', clientIp(request));
    if (!opened.allowed) {
      logEvent({ event: 'authorize', result: 'rate_limited' });
      return tooMany(opened.retryAfterSeconds, 'Too many sign-in pages were opened. Wait before starting again.');
    }
    const details = shown(await oauth.describeConsent(parsed));
    const consent = await oauth.beginConsent(parsed);
    await state.consentBegin(sha256Hex(consent.handle), issuedCookieHash(consent.headers), JSON.stringify(details));
    return new Response(consentPage(details, consent.handle), { headers: htmlHeaders(consent.headers) });
  }
  if (request.method !== 'POST') return messagePage(405, 'Method not allowed', 'Use the sign-in link from your app.', { Allow: 'GET, POST' });

  const form = await readForm(request.clone());
  if (!form) return messagePage(400, 'Bad request', 'The form could not be read.');
  const handle = form.get('handle') ?? '';
  const handleHash = sha256Hex(handle);
  if (form.get('decision') !== 'approve') {
    const denied = await oauth.denyConsent(request, handle);
    await state.consentEnd(handleHash);
    return new Response(null, { status: 302, headers: denied.headers });
  }
  if (!ownerConfigured(env.OWNER_PASSPHRASE_HASH)) return notConfigured();

  const stored = await state.consentLookup(handleHash, presentedCookieHashes(request));
  if (stored === null) {
    logEvent({ event: 'login', result: 'stale_form' });
    return messagePage(400, 'Sign-in could not continue', 'This page expired or was opened in another browser. Start again from your app.');
  }
  const details = JSON.parse(stored) as ShownConsent;

  const reservation = await state.takeRate('login', clientIp(request));
  if (!reservation.allowed) {
    logEvent({ event: 'login', result: 'rate_limited' });
    return tooMany(reservation.retryAfterSeconds, 'Wait before trying the passphrase again.');
  }
  await runtime.sleep(runtime.loginDelayMs);
  if (!(await verifyPassphrase(env.OWNER_PASSPHRASE_HASH, form.get('passphrase') ?? ''))) {
    logEvent({ event: 'login', result: 'wrong_passphrase' });
    return new Response(consentPage(details, handle, 'Wrong passphrase.'), { status: 401, headers: htmlHeaders() });
  }
  if (reservation.id !== undefined) await state.releaseRate(reservation.id);
  const approved = await oauth.approveConsent(request, handle);
  await state.consentEnd(handleHash);
  const { redirectTo } = await oauth.completeAuthorization({
    request: approved.request,
    userId: OWNER,
    metadata: {},
    scope: approved.request.scope,
    props: { principal: OWNER, clientId: approved.request.clientId },
  });
  logEvent({ event: 'login', result: 'approved' });
  approved.headers.set('Location', redirectTo);
  approved.headers.set('Cache-Control', 'no-store');
  return new Response(null, { status: 302, headers: approved.headers });
}

export async function handleAuthorize(request: Request, env: Env): Promise<Response> {
  try {
    return await authorize(request, env);
  } catch (error) {
    if (error instanceof AuthorizationError && error.redirectTo) return Response.redirect(error.redirectTo, 302);
    if (error instanceof AuthorizationError) {
      logEvent({ event: 'authorize_error', code: error.code });
      return messagePage(400, 'Sign-in could not continue', `${error.description} Start again from your app.`);
    }
    if (error instanceof CimdFetchError) return messagePage(400, 'Sign-in could not continue', 'This app could not be verified.');
    throw error;
  }
}
