import { describe, expect, test } from 'vitest';
import { runtime } from '../src/runtime';
import {
  app,
  authorizeUrl,
  CALLBACK,
  dumpState,
  env,
  harness,
  installHarness,
  MCP_URL,
  obtainToken,
  obtainTokenFor,
  openConsent,
  ORIGIN,
  pkce,
  REDIRECT_URI,
  registerClient,
  rpc,
  SECRET_A,
  SECRET_B,
  state,
  subscribeParams,
  subscriber,
} from './helpers';

installHarness();

function register(body: unknown, ip = '198.51.100.20', raw?: string): Promise<Response> {
  return app(
    new Request(`${ORIGIN}/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'CF-Connecting-IP': ip },
      body: raw ?? JSON.stringify(body),
    }),
  );
}

const client = (extra: Record<string, unknown> = {}) => ({
  client_name: 'Synthetic Test Client',
  redirect_uris: [REDIRECT_URI],
  token_endpoint_auth_method: 'none',
  ...extra,
});

async function kvKeys(): Promise<number> {
  return (await env.OAUTH_KV.list()).keys.length;
}

describe('/register is bounded', () => {
  test.each([
    ['a client_name of 201 characters', client({ client_name: 'n'.repeat(201) }), 400],
    ['a client_name that is not a string', client({ client_name: 5 }), 400],
    ['11 redirect URIs', client({ redirect_uris: Array.from({ length: 11 }, (_, i) => `https://client.example.com/cb/${i}`) }), 400],
    ['no redirect URIs', client({ redirect_uris: [] }), 400],
    ['a redirect URI of 513 characters', client({ redirect_uris: [`https://client.example.com/${'p'.repeat(487)}`] }), 400],
    ['a body over 16 KiB', client({ client_uri: `https://client.example.com/${'q'.repeat(16 * 1024)}` }), 413],
    ['an array body', [client()], 400],
  ])('refuses %s and writes nothing', async (_label, body, status) => {
    const before = await kvKeys();
    const response = await register(body);
    expect(response.status).toBe(status);
    expect(((await response.json()) as { error: string }).error).toBe('invalid_client_metadata');
    expect(await kvKeys()).toBe(before);
    expect(JSON.parse(await dumpState()).rate_events).toEqual([]);
  });

  test('refuses a body that is not JSON and a streamed body with no length over the cap', async () => {
    expect((await register(undefined, '198.51.100.21', '{')).status).toBe(400);
    const chunk = new TextEncoder().encode('x'.repeat(4096));
    let sent = 0;
    const stream = new ReadableStream<Uint8Array>({
      pull(controller) {
        sent += 1;
        controller.enqueue(chunk);
        if (sent > 2000) controller.close();
      },
    });
    const response = await app(
      new Request(`${ORIGIN}/register`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: stream, duplex: 'half' } as RequestInit),
    );
    expect(response.status).toBe(413);
    expect(sent).toBeLessThan(20);
  });

  test('accepts the limits exactly', async () => {
    const response = await register(
      client({ client_name: 'n'.repeat(200), redirect_uris: Array.from({ length: 10 }, (_, i) => `https://client.example.com/cb/${i}`) }),
    );
    expect(response.status).toBe(201);
  });

  test('allows 10 registrations per address per hour', async () => {
    for (let i = 0; i < 10; i++) expect((await register(client(), '203.0.113.60')).status).toBe(201);
    const before = await kvKeys();
    const blocked = await register(client(), '203.0.113.60');
    expect(blocked.status).toBe(429);
    expect(Number(blocked.headers.get('Retry-After'))).toBeGreaterThan(0);
    expect(await kvKeys()).toBe(before);
    expect((await register(client(), '203.0.113.61')).status).toBe(201);
    harness.clock.now += 60 * 60 * 1000 + 1000;
    expect((await register(client(), '203.0.113.60')).status).toBe(201);
  });

  test('one address gets 20 registrations per day, far below the total of 100', async () => {
    for (let hour = 0; hour < 2; hour++) {
      for (let i = 0; i < 10; i++) expect((await register(client(), '203.0.113.63')).status).toBe(201);
      harness.clock.now += 60 * 60 * 1000 + 1000;
    }
    for (let hour = 0; hour < 20; hour++) {
      const blocked = await register(client(), '203.0.113.63');
      expect(blocked.status).toBe(429);
      harness.clock.now += 60 * 60 * 1000;
    }
    expect((await register(client(), '203.0.113.64')).status).toBe(201);
    expect(JSON.parse(await dumpState()).rate_events.filter((row: { bucket: string }) => row.bucket === 'register')).toHaveLength(21);
    harness.clock.now += 3 * 60 * 60 * 1000;
    expect((await register(client(), '203.0.113.63')).status).toBe(201);
  });

  test('a registration the library refuses does not use a slot', async () => {
    for (let i = 0; i < 15; i++) {
      const refused = await register(client({ redirect_uris: ['http://client.example.com/cb'] }), '203.0.113.65');
      expect(refused.status).toBe(400);
    }
    expect(JSON.parse(await dumpState()).rate_events).toEqual([]);
    expect((await register(client(), '203.0.113.65')).status).toBe(201);
    expect(JSON.parse(await dumpState()).rate_events).toHaveLength(1);
  });

  test('allows 100 registrations per day from all addresses together', async () => {
    for (let i = 0; i < 100; i++) expect((await state().takeRate('register', `10.1.0.${i}`)).allowed).toBe(true);
    expect((await register(client(), '203.0.113.62')).status).toBe(429);
    harness.clock.now += 24 * 60 * 60 * 1000 + 1000;
    expect((await register(client(), '203.0.113.62')).status).toBe(201);
  });
});

describe('GET /authorize is bounded', () => {
  test('allows 30 consent pages per address per hour and 500 per day in total', async () => {
    const registered = await registerClient();
    const { challenge } = await pkce();
    const url = authorizeUrl(registered.client_id, challenge);
    for (let i = 0; i < 30; i++) expect((await openConsent(url, {}, '203.0.113.70')).response.status).toBe(200);
    const before = await kvKeys();
    const blocked = await openConsent(url, {}, '203.0.113.70');
    expect(blocked.response.status).toBe(429);
    expect(blocked.handle).toBe('');
    expect(await kvKeys()).toBe(before);
    expect((await openConsent(url, {}, '203.0.113.71')).response.status).toBe(200);

    for (let i = 0; i < 469; i++) await state().takeRate('authorize', `10.2.${Math.floor(i / 200)}.${i % 200}`);
    expect((await openConsent(url, {}, '203.0.113.72')).response.status).toBe(429);
  });

  test('one address gets 60 consent pages per day, far below the total of 500', async () => {
    const registered = await registerClient();
    const { challenge } = await pkce();
    const url = authorizeUrl(registered.client_id, challenge);
    for (let hour = 0; hour < 2; hour++) {
      for (let i = 0; i < 30; i++) expect((await openConsent(url, {}, '203.0.113.73')).response.status).toBe(200);
      harness.clock.now += 60 * 60 * 1000 + 1000;
    }
    for (let hour = 0; hour < 20; hour++) {
      expect((await openConsent(url, {}, '203.0.113.73')).response.status).toBe(429);
      harness.clock.now += 60 * 60 * 1000;
    }
    expect((await openConsent(url, {}, '203.0.113.74')).response.status).toBe(200);
  });

  test('a form posted with a body over 16 KiB or a stream with no length is refused', async () => {
    const registered = await registerClient();
    const { challenge } = await pkce();
    const page = await openConsent(authorizeUrl(registered.client_id, challenge));
    const chunk = new TextEncoder().encode('a'.repeat(4096));
    let sent = 0;
    const stream = new ReadableStream<Uint8Array>({
      pull(controller) {
        sent += 1;
        controller.enqueue(chunk);
        if (sent > 2000) controller.close();
      },
    });
    const response = await app(
      new Request(page.url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded', Cookie: page.cookie },
        body: stream,
        duplex: 'half',
      } as RequestInit),
    );
    expect(response.status).toBe(400);
    expect(sent).toBeLessThan(20);
  });
});

describe('/mcp body limit', () => {
  test('a streamed body with no length stops being read at 1 MiB', async () => {
    const token = await obtainToken();
    const chunk = new TextEncoder().encode('b'.repeat(64 * 1024));
    let sent = 0;
    const stream = new ReadableStream<Uint8Array>({
      pull(controller) {
        sent += 1;
        controller.enqueue(chunk);
        if (sent > 400) controller.close();
      },
    });
    const response = await app(
      new Request(MCP_URL, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream' },
        body: stream,
        duplex: 'half',
      } as RequestInit),
    );
    expect(response.status).toBe(413);
    expect(sent).toBeLessThan(40);
  });

  test('without a token the answer is 401 even when the passphrase hash is unset', async () => {
    const response = await app(new Request(MCP_URL, { method: 'POST', body: '{}' }), { OWNER_PASSPHRASE_HASH: undefined });
    expect(response.status).toBe(401);
  });
});

describe('callback responses are bounded', () => {
  test('a 200 answer whose body never ends fails with timeout once the timer fires', async () => {
    runtime.callbackTimeoutMs = 80;
    let cancelled = false;
    let pulled = 0;
    harness.respond = () =>
      new Response(
        new ReadableStream<Uint8Array>({
          async pull(controller) {
            pulled += 1;
            await new Promise((resolve) => setTimeout(resolve, 30));
            controller.enqueue(new TextEncoder().encode(' '));
          },
          cancel() {
            cancelled = true;
          },
        }),
        { status: 200 },
      );
    const token = await obtainToken();
    const response = await rpc(token, 'events/subscribe', subscribeParams());
    expect(response.body.error.code).toBe(-32015);
    expect(response.body.error.data).toEqual({ reason: 'timeout' });
    expect(cancelled).toBe(true);
    expect(pulled).toBeLessThan(20);
    expect(await state().listSubscriptions()).toEqual([]);
  });

  test('a 200 answer over 64 KiB fails and is not read to the end', async () => {
    let pulled = 0;
    harness.respond = () =>
      new Response(
        new ReadableStream<Uint8Array>({
          pull(controller) {
            pulled += 1;
            controller.enqueue(new TextEncoder().encode('z'.repeat(16 * 1024)));
            if (pulled > 4000) controller.close();
          },
        }),
        { status: 200 },
      );
    const token = await obtainToken();
    const response = await rpc(token, 'events/subscribe', subscribeParams());
    expect(response.body.error.data).toEqual({ reason: 'challenge_failed' });
    expect(pulled).toBeLessThan(12);
  });
});

describe('subscriptions belong to the client that made them', () => {
  test('a second client cannot replace or delete the subscription of the first', async () => {
    const seen = subscriber();
    const one = await obtainTokenFor('Client One');
    const two = await obtainTokenFor('Client Two');
    const first = (await rpc(one.token, 'events/subscribe', subscribeParams())).body.result;
    const second = (await rpc(two.token, 'events/subscribe', subscribeParams({}, { secret: SECRET_B }))).body.result;
    expect(second.id).not.toBe(first.id);
    expect(seen.verifications).toHaveLength(2);
    const stored = await state().listSubscriptions();
    expect(stored).toHaveLength(2);
    expect(stored.find((row) => row.id === first.id)).toMatchObject({ principal: `owner:${one.clientId}`, hasPreviousSecret: false });
    expect(stored.find((row) => row.id === second.id)).toMatchObject({ principal: `owner:${two.clientId}` });

    const removed = await rpc(two.token, 'events/unsubscribe', { name: 'day.exported', arguments: {}, delivery: { mode: 'webhook', url: CALLBACK } });
    expect(removed.body.result).toEqual({});
    expect((await state().listSubscriptions()).map((row) => row.id)).toEqual([first.id]);
  });

  test('the same client still gets the same id on a repeat', async () => {
    subscriber();
    const one = await obtainTokenFor('Client One');
    const a = (await rpc(one.token, 'events/subscribe', subscribeParams())).body.result.id;
    const b = (await rpc(one.token, 'events/subscribe', subscribeParams({}, { secret: SECRET_A }))).body.result.id;
    expect(b).toBe(a);
  });
});

describe('failed callback verifications are capped', () => {
  test('10 failures per hour per client, then no more outbound requests', async () => {
    harness.respond = () => new Response(null, { status: 404 });
    const one = await obtainTokenFor('Client One');
    const two = await obtainTokenFor('Client Two');
    for (let i = 0; i < 10; i++) {
      const failed = await rpc(one.token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/${i}` }));
      expect(failed.body.error.code).toBe(-32015);
    }
    expect(harness.calls).toHaveLength(10);
    const capped = await rpc(one.token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/10` }));
    expect(capped.body.error.code).toBe(-32000);
    expect(capped.body.error.data).toMatchObject({ limit: 'callback_verifications', max: 10 });
    expect(capped.body.error.data.retryAfterSeconds).toBeGreaterThan(0);
    expect(harness.calls).toHaveLength(10);

    expect((await rpc(two.token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/x` }))).body.error.code).toBe(-32015);
    expect(harness.calls).toHaveLength(11);

    harness.clock.now += 60 * 60 * 1000 + 1000;
    subscriber();
    expect((await rpc(one.token, 'events/subscribe', subscribeParams())).body.result.id).toBeTruthy();
  });
});
