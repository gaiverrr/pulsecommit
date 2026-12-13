import { describe, expect, test } from 'vitest';
import {
  app,
  authorizeUrl,
  get,
  installHarness,
  MCP_URL,
  obtainToken,
  openConsent,
  dumpState,
  harness,
  ORIGIN,
  PASSPHRASE,
  pkce,
  REDIRECT_URI,
  registerClient,
  rpc,
  state,
  submitConsent,
  tokenRequest,
} from './helpers';

installHarness();

describe('public routes', () => {
  test('GET / is one plain line with no data and /healthz is 200', async () => {
    const root = await get('/');
    expect(root.status).toBe(200);
    expect(await root.text()).toBe('pulsecommit-mcp remote, see /mcp\n');
    expect((await get('/healthz')).status).toBe(200);
    expect((await get('/nope')).status).toBe(404);
  });
});

describe('PUBLIC_URL', () => {
  test('a request that arrives at another origin is refused, except the status routes', async () => {
    for (const path of ['/mcp', '/authorize', '/token', '/register', '/ingest', '/.well-known/oauth-authorization-server', '/.well-known/oauth-protected-resource']) {
      const response = await app(new Request(`https://other-host.example.net${path}`));
      expect(response.status).toBe(500);
      expect(await response.text()).toContain('PUBLIC_URL');
    }
    expect((await app(new Request('https://other-host.example.net/healthz'))).status).toBe(200);
    expect((await app(new Request('https://other-host.example.net/'))).status).toBe(200);
  });

  test('without PUBLIC_URL every route but the status ones answers 500', async () => {
    for (const path of ['/mcp', '/authorize', '/token', '/register', '/ingest', '/.well-known/oauth-authorization-server', '/.well-known/oauth-protected-resource']) {
      for (const value of [undefined, '', '  ']) {
        const response = await app(new Request(`${ORIGIN}${path}`), { PUBLIC_URL: value });
        expect(response.status).toBe(500);
        expect(await response.text()).toContain('PUBLIC_URL is not set');
      }
    }
    expect((await app(new Request(`${ORIGIN}/healthz`), { PUBLIC_URL: undefined })).status).toBe(200);
  });

  test('without PUBLIC_URL a local address still works for wrangler dev', async () => {
    for (const origin of ['http://localhost:8787', 'http://127.0.0.1:8787']) {
      const response = await app(new Request(`${origin}/.well-known/oauth-protected-resource`), { PUBLIC_URL: undefined });
      expect(response.status).toBe(200);
      expect(((await response.json()) as { resource: string }).resource).toBe(`${origin}/mcp`);
    }
  });
});

describe('discovery', () => {
  test('/mcp without a token is 401 with a resource_metadata challenge', async () => {
    for (const method of ['GET', 'POST']) {
      const response = await app(new Request(MCP_URL, { method, body: method === 'POST' ? '{}' : undefined }));
      expect(response.status).toBe(401);
      const challenge = response.headers.get('WWW-Authenticate') ?? '';
      expect(challenge).toMatch(/^Bearer /);
      const url = /resource_metadata="([^"]+)"/.exec(challenge)?.[1] as string;
      expect(url.startsWith(`${ORIGIN}/.well-known/oauth-protected-resource`)).toBe(true);
      const metadata = (await (await app(new Request(url))).json()) as Record<string, unknown>;
      expect(metadata.resource).toBe(MCP_URL);
    }
  });

  test('a made-up bearer token is rejected', async () => {
    const response = await rpc('not-a-real-token', 'tools/list');
    expect(response.status).toBe(401);
    expect(response.headers.get('WWW-Authenticate')).toContain('resource_metadata=');
  });

  test('protected resource metadata is served at the root and the path-specific location', async () => {
    for (const path of ['/.well-known/oauth-protected-resource', '/.well-known/oauth-protected-resource/mcp']) {
      const response = await get(path);
      expect(response.status).toBe(200);
      const metadata = (await response.json()) as Record<string, unknown>;
      expect(metadata.resource).toBe(MCP_URL);
      expect(metadata.authorization_servers).toEqual([ORIGIN]);
    }
  });

  test('authorization server metadata matches the issuer and advertises DCR and S256', async () => {
    const metadata = (await (await get('/.well-known/oauth-authorization-server')).json()) as Record<string, any>;
    expect(metadata.issuer).toBe(ORIGIN);
    expect(metadata.authorization_endpoint).toBe(`${ORIGIN}/authorize`);
    expect(metadata.token_endpoint).toBe(`${ORIGIN}/token`);
    expect(metadata.registration_endpoint).toBe(`${ORIGIN}/register`);
    expect(metadata.code_challenge_methods_supported).toContain('S256');
    expect(metadata.code_challenge_methods_supported).not.toContain('plain');
    expect(metadata.token_endpoint_auth_methods_supported).toContain('none');
    expect(metadata.authorization_response_iss_parameter_supported).toBe(true);
  });
});

describe('authorization code flow', () => {
  test('DCR, consent with the passphrase, PKCE exchange, then /mcp accepts the token', async () => {
    const client = await registerClient();
    expect(client.token_endpoint_auth_method).toBe('none');
    const { verifier, challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    expect(page.response.status).toBe(200);
    expect(page.html).toContain('Synthetic Test Client');
    expect(page.html).toContain('client.example.com');
    expect(page.html).not.toMatch(/<script|src=|href=/i);
    expect(page.response.headers.get('Content-Security-Policy')).toContain("frame-ancestors 'none'");
    expect(page.response.headers.get('X-Frame-Options')).toBe('DENY');
    expect(page.handle).not.toBe('');
    expect(page.cookie).toContain('__Host-');

    const approved = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE });
    expect(approved.status).toBe(302);
    const redirect = new URL(approved.headers.get('Location') as string);
    expect(`${redirect.origin}${redirect.pathname}`).toBe(REDIRECT_URI);
    expect(redirect.searchParams.get('state')).toBe('state-123');
    expect(redirect.searchParams.get('iss')).toBe(ORIGIN);
    const code = redirect.searchParams.get('code') as string;

    const wrongVerifier = await tokenRequest({
      grant_type: 'authorization_code',
      code,
      client_id: client.client_id,
      redirect_uri: REDIRECT_URI,
      code_verifier: 'x'.repeat(43),
      resource: MCP_URL,
    });
    expect(wrongVerifier.status).toBe(400);

    const second = await openConsent(authorizeUrl(client.client_id, challenge));
    const again = await submitConsent(second, { decision: 'approve', passphrase: PASSPHRASE });
    const code2 = new URL(again.headers.get('Location') as string).searchParams.get('code') as string;
    const exchanged = await tokenRequest({
      grant_type: 'authorization_code',
      code: code2,
      client_id: client.client_id,
      redirect_uri: REDIRECT_URI,
      code_verifier: verifier,
      resource: MCP_URL,
    });
    expect(exchanged.status).toBe(200);
    const tokens = (await exchanged.json()) as Record<string, string>;
    expect(String(tokens.token_type).toLowerCase()).toBe('bearer');
    expect(tokens.resource).toBe(MCP_URL);

    const listed = await rpc(tokens.access_token as string, 'tools/list');
    expect(listed.status).toBe(200);
    expect(listed.body.result.tools).toHaveLength(6);
  });

  test('the consent page escapes a hostile client name', async () => {
    const client = await registerClient({ client_name: '<img src=x onerror=alert(1)>' });
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    expect(page.html).not.toContain('<img');
    expect(page.html).toContain('&#60;img');
  });

  test('a public client must use PKCE with S256', async () => {
    const client = await registerClient();
    const missing = new URL(authorizeUrl(client.client_id, 'x'));
    missing.searchParams.delete('code_challenge');
    missing.searchParams.delete('code_challenge_method');
    const { challenge } = await pkce();
    for (const url of [missing.href, authorizeUrl(client.client_id, challenge, { code_challenge_method: 'plain' })]) {
      const page = await openConsent(url);
      expect(page.response.status).toBe(302);
      expect(page.handle).toBe('');
      const redirect = new URL(page.response.headers.get('Location') as string);
      expect(redirect.searchParams.get('error')).toBe('invalid_request');
      expect(redirect.searchParams.get('code')).toBeNull();
      expect(redirect.searchParams.get('iss')).toBe(ORIGIN);
    }
  });

  test('a confidential client must use PKCE too', async () => {
    const client = await registerClient({ token_endpoint_auth_method: 'client_secret_post' });
    expect(client.client_secret).toBeTruthy();
    const url = new URL(authorizeUrl(client.client_id, 'x'));
    url.searchParams.delete('code_challenge');
    url.searchParams.delete('code_challenge_method');
    const page = await openConsent(url.href);
    expect(page.response.status).toBe(302);
    expect(page.handle).toBe('');
    const redirect = new URL(page.response.headers.get('Location') as string);
    expect(redirect.searchParams.get('error')).toBe('invalid_request');
    expect(redirect.searchParams.get('code')).toBeNull();
  });

  test('http redirect URIs are refused except on loopback', async () => {
    const remote = await app(
      new Request(`${ORIGIN}/register`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ client_name: 'x', redirect_uris: ['http://client.example.com/cb'], token_endpoint_auth_method: 'none' }),
      }),
    );
    expect(remote.status).toBe(400);
    const loopback = await registerClient({ redirect_uris: ['http://localhost:33418/callback', 'http://127.0.0.1:33418/callback'] });
    expect(loopback.client_id).toBeTruthy();
  });

  test('a request for another resource is refused, at authorize and at the token endpoint', async () => {
    const client = await registerClient();
    const { verifier, challenge } = await pkce();
    const other = await app(new Request(authorizeUrl(client.client_id, challenge, { resource: 'https://other.example.com/mcp' }), { redirect: 'manual' }));
    expect(other.status).toBe(302);
    expect(new URL(other.headers.get('Location') as string).searchParams.get('error')).toBe('invalid_target');

    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    const approved = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE });
    const code = new URL(approved.headers.get('Location') as string).searchParams.get('code') as string;
    const exchanged = await tokenRequest({
      grant_type: 'authorization_code',
      code,
      client_id: client.client_id,
      redirect_uri: REDIRECT_URI,
      code_verifier: verifier,
      resource: 'https://other.example.com/mcp',
    });
    expect(exchanged.status).toBe(400);
    expect(((await exchanged.json()) as { error: string }).error).toBe('invalid_target');
  });

  test('Deny redirects with access_denied and needs no passphrase', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    const denied = await submitConsent(page, { decision: 'deny' });
    expect(denied.status).toBe(302);
    const redirect = new URL(denied.headers.get('Location') as string);
    expect(redirect.searchParams.get('error')).toBe('access_denied');
    expect(redirect.searchParams.get('code')).toBeNull();
  });

  test('the form is bound to the browser that opened it', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    const forged = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE }, { cookie: '' });
    expect(forged.status).toBe(400);
    expect(forged.headers.get('Location')).toBeNull();
  });
});

describe('owner passphrase', () => {
  test('a wrong passphrase shows the page again and the same form still works', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    const wrong = await submitConsent(page, { decision: 'approve', passphrase: 'not the passphrase' });
    expect(wrong.status).toBe(401);
    expect(wrong.headers.get('Location')).toBeNull();
    expect(await wrong.text()).toContain('Wrong passphrase.');
    const right = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE });
    expect(right.status).toBe(302);
    expect(new URL(right.headers.get('Location') as string).searchParams.get('code')).toBeTruthy();
  });

  test('5 failures per IP in 15 minutes block that IP, even with the right passphrase', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    for (let i = 0; i < 5; i++) {
      expect((await submitConsent(page, { decision: 'approve', passphrase: `wrong-${i}` }, { ip: '203.0.113.5' })).status).toBe(401);
    }
    const blocked = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE }, { ip: '203.0.113.5' });
    expect(blocked.status).toBe(429);
    expect(Number(blocked.headers.get('Retry-After'))).toBeGreaterThan(0);
    expect(blocked.headers.get('Location')).toBeNull();
    const otherIp = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE }, { ip: '203.0.113.6' });
    expect(otherIp.status).toBe(302);
  });

  test('the per-IP block lifts after 15 minutes', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    for (let i = 0; i < 5; i++) await submitConsent(page, { decision: 'approve', passphrase: 'wrong' }, { ip: '203.0.113.9' });
    expect((await submitConsent(page, { decision: 'approve', passphrase: 'wrong' }, { ip: '203.0.113.9' })).status).toBe(429);
    harness.clock.now += 15 * 60 * 1000 + 1000;
    const fresh = await openConsent(authorizeUrl(client.client_id, challenge));
    expect((await submitConsent(fresh, { decision: 'approve', passphrase: 'wrong' }, { ip: '203.0.113.9' })).status).toBe(401);
  });

  test('20 failures from 4 addresses do not lock the owner out', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    for (let i = 0; i < 20; i++) {
      expect((await submitConsent(page, { decision: 'approve', passphrase: 'wrong' }, { ip: `198.51.100.${i % 4}` })).status).toBe(401);
    }
    const owner = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE }, { ip: '192.0.2.200' });
    expect(owner.status).toBe(302);
  });

  test('guesses without a live form and its cookie are refused and never counted', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    for (let i = 0; i < 30; i++) {
      const bogus = await submitConsent({ ...page, handle: `bogus-${i}` }, { decision: 'approve', passphrase: 'x' }, { ip: '203.0.113.40' });
      expect(bogus.status).toBe(400);
      const noCookie = await submitConsent(page, { decision: 'approve', passphrase: 'x' }, { ip: '203.0.113.40', cookie: '' });
      expect(noCookie.status).toBe(400);
    }
    expect(JSON.parse(await dumpState()).rate_events.filter((row: { bucket: string }) => row.bucket === 'login')).toEqual([]);
    expect(harness.sleeps).toEqual([]);
    const owner = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE }, { ip: '203.0.113.40' });
    expect(owner.status).toBe(302);
  });

  test('a correct passphrase on a used form is refused and not counted', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    expect((await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE })).status).toBe(302);
    for (let i = 0; i < 8; i++) {
      const replay = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE }, { ip: '203.0.113.41' });
      expect(replay.status).toBe(400);
      expect(replay.headers.get('Location')).toBeNull();
    }
    expect(JSON.parse(await dumpState()).rate_events.filter((row: { bucket: string }) => row.bucket === 'login')).toEqual([]);
  });

  test('a form older than 10 minutes is refused and not counted', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    harness.clock.now += 10 * 60 * 1000 + 1000;
    expect((await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE })).status).toBe(400);
    expect(JSON.parse(await dumpState()).rate_events.filter((row: { bucket: string }) => row.bucket === 'login')).toEqual([]);
  });

  test('every counted attempt waits a fixed 500 ms', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    await submitConsent(page, { decision: 'approve', passphrase: 'wrong' });
    await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE });
    expect(harness.sleeps).toEqual([500, 500]);
  });

  test('the ceiling for all addresses together is 300 failures per hour', async () => {
    const client = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(client.client_id, challenge));
    for (let i = 0; i < 299; i++) expect((await state().takeRate('login', `10.9.${Math.floor(i / 200)}.${i % 200}`)).allowed).toBe(true);
    expect((await submitConsent(page, { decision: 'approve', passphrase: 'wrong' }, { ip: '203.0.113.50' })).status).toBe(401);
    const blocked = await submitConsent(page, { decision: 'approve', passphrase: PASSPHRASE }, { ip: '203.0.113.51' });
    expect(blocked.status).toBe(429);
    expect(Number(blocked.headers.get('Retry-After'))).toBeGreaterThan(0);
    harness.clock.now += 60 * 60 * 1000 + 1000;
    const fresh = await openConsent(authorizeUrl(client.client_id, challenge));
    expect((await submitConsent(fresh, { decision: 'approve', passphrase: PASSPHRASE }, { ip: '203.0.113.51' })).status).toBe(302);
  });

  test('a wrong passphrase re-renders the client the form was issued for, whatever URL it is posted to', async () => {
    const x = await registerClient({ client_name: 'Client X', redirect_uris: ['https://x.example.com/cb'] });
    const y = await registerClient({ client_name: 'Client Y', redirect_uris: ['https://y.example.com/cb'] });
    const { challenge } = await pkce();
    const pageX = await openConsent(authorizeUrl(x.client_id, challenge, { redirect_uri: 'https://x.example.com/cb' }));
    const urlY = authorizeUrl(y.client_id, challenge, { redirect_uri: 'https://y.example.com/cb' });
    const wrong = await submitConsent({ ...pageX, url: urlY }, { decision: 'approve', passphrase: 'wrong' });
    expect(wrong.status).toBe(401);
    const html = await wrong.text();
    expect(html).toContain('Client X');
    expect(html).toContain('x.example.com');
    expect(html).not.toContain('Client Y');
    expect(html).not.toContain('y.example.com');
  });

  test('a success does not count against the limit', async () => {
    for (let i = 0; i < 7; i++) await obtainToken();
  });

  test.each([
    undefined,
    '',
    'plaintext',
    'pbkdf2-sha256$1000$l5YwABKfgo0/i5XiTTscDQ==$SAkDVL6piLABSOtW4MXWUcIDc0hzMDnInNNNYbrN2nM=$chosen-28',
    'pbkdf2-sha256$100000$l5YwABKfgo0/i5XiTTscDQ==$SAkDVL6piLABSOtW4MXWUcIDc0hzMDnInNNNYbrN2nM=',
    'pbkdf2-sha256$100000$l5YwABKfgo0/i5XiTTscDQ==$SAkDVL6piLABSOtW4MXWUcIDc0hzMDnInNNNYbrN2nM=$chosen-23',
    'pbkdf2-sha256$100000$l5YwABKfgo0/i5XiTTscDQ==$SAkDVL6piLABSOtW4MXWUcIDc0hzMDnInNNNYbrN2nM=$chosen',
    'pbkdf2-sha256$1000001$l5YwABKfgo0/i5XiTTscDQ==$SAkDVL6piLABSOtW4MXWUcIDc0hzMDnInNNNYbrN2nM=$generated',
    'pbkdf2-sha256$999999999$l5YwABKfgo0/i5XiTTscDQ==$SAkDVL6piLABSOtW4MXWUcIDc0hzMDnInNNNYbrN2nM=$generated',
  ])(
    'fails closed when OWNER_PASSPHRASE_HASH is %j',
    async (hash) => {
      const token = await obtainToken();
      const overrides = { OWNER_PASSPHRASE_HASH: hash };
      const client = await registerClient();
      const { challenge } = await pkce();
      const page = await openConsent(authorizeUrl(client.client_id, challenge), overrides);
      expect(page.response.status).toBe(503);
      expect(page.handle).toBe('');

      const live = await openConsent(authorizeUrl(client.client_id, challenge));
      for (const passphrase of [PASSPHRASE, '', 'undefined']) {
        const posted = await submitConsent(live, { decision: 'approve', passphrase }, { overrides });
        expect(posted.status).toBe(503);
        expect(posted.headers.get('Location')).toBeNull();
      }

      const call = await rpc(token, 'tools/list', undefined, { overrides });
      expect(call.status).toBe(503);
      expect(call.body).toEqual({ error: 'owner_not_configured' });
    },
  );
});
