import { Webhook } from 'standardwebhooks';
import { describe, expect, test } from 'vitest';
import { runtime } from '../src/runtime';
import { checkCallbackUrl } from '../src/events/url';
import {
  alarmAt,
  app,
  CALLBACK,
  dailyExport,
  dumpState,
  fireAlarm,
  harness,
  ingest,
  installHarness,
  MCP_URL,
  obtainToken,
  obtainTokenFor,
  type Recorded,
  rpc,
  SECRET_A,
  SECRET_B,
  state,
  subscribeParams,
  subscriber,
} from './helpers';

installHarness();

const HOUR = 3600 * 1000;
const DAY = 24 * HOUR;

function verifies(secret: string, call: Recorded): boolean {
  try {
    new Webhook(secret).verify(call.body, {
      'webhook-id': call.headers['webhook-id']!,
      'webhook-timestamp': call.headers['webhook-timestamp']!,
      'webhook-signature': call.headers['webhook-signature']!,
    });
    return true;
  } catch {
    return false;
  }
}

async function signedBy(secret: string, call: Recorded): Promise<boolean> {
  const key = Uint8Array.from(atob(secret.slice('whsec_'.length)), (char) => char.charCodeAt(0));
  const imported = await crypto.subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const message = `${call.headers['webhook-id']}.${call.headers['webhook-timestamp']}.${call.body}`;
  const digest = new Uint8Array(await crypto.subtle.sign('HMAC', imported, new TextEncoder().encode(message)));
  const expected = `v1,${btoa(String.fromCharCode(...digest))}`;
  return call.headers['webhook-signature']!.split(' ').includes(expected);
}

async function exportDays(dates: string[], gapMs = 5000): Promise<void> {
  for (const [index, date] of dates.entries()) {
    if (index > 0) harness.clock.now += gapMs;
    expect((await ingest(dailyExport(date))).status).toBe(200);
  }
}

describe('events/list', () => {
  test('describes day.exported with webhook delivery and both schemas', async () => {
    const token = await obtainToken();
    const listed = await rpc(token, 'events/list', {});
    expect(listed.status).toBe(200);
    expect(listed.headers.get('content-type')).toContain('application/json');
    expect(listed.body.id).toBe(1);
    const events = listed.body.result.events;
    expect(events).toHaveLength(2);
    expect(events[0].name).toBe('day.exported');
    expect(events[0].delivery).toEqual(['webhook']);
    expect(events[0].inputSchema).toEqual({ type: 'object', properties: {}, additionalProperties: false });
    expect(events[0].payloadSchema.required).toEqual(['dates', 'latest_date', 'days', 'summaries', 'received_at']);
    expect(events[0].payloadSchema.properties.dates.maxItems).toBe(400);
    expect(events[0].payloadSchema.additionalProperties).toBe(false);
    expect(listed.body.result.nextCursor).toBeUndefined();
  });

  test('accepts cursor null, rejects an unknown cursor, and needs a token', async () => {
    const token = await obtainToken();
    expect((await rpc(token, 'events/list', { cursor: null })).body.result.events).toHaveLength(2);
    expect((await rpc(token, 'events/list')).body.result.events).toHaveLength(2);
    expect((await rpc(token, 'events/list', { cursor: 'page-2' })).body.error.code).toBe(-32602);
    expect((await rpc(token, 'events/poll', {})).body.error.code).toBe(-32601);
    expect((await rpc('bad-token', 'events/list', {})).status).toBe(401);
    expect((await rpc(token, 'events/list', {}, { id: null })).status).toBe(202);
  });

  test('works in the 2026-07-28 envelope', async () => {
    const token = await obtainToken();
    const meta = {
      'io.modelcontextprotocol/protocolVersion': '2026-07-28',
      'io.modelcontextprotocol/clientCapabilities': {},
      'io.modelcontextprotocol/clientInfo': { name: 't', version: '0' },
    };
    const listed = await rpc(token, 'events/list', { _meta: meta }, { headers: { 'MCP-Protocol-Version': '2026-07-28', 'Mcp-Method': 'events/list' } });
    expect(listed.body.result.events[0].name).toBe('day.exported');
  });
});

describe('events requests follow the JSON-RPC and 2026-07-28 rules', () => {
  const meta = {
    'io.modelcontextprotocol/protocolVersion': '2026-07-28',
    'io.modelcontextprotocol/clientCapabilities': {},
    'io.modelcontextprotocol/clientInfo': { name: 't', version: '0' },
  };
  const modern = (method: string) => ({ 'MCP-Protocol-Version': '2026-07-28', 'Mcp-Method': method });

  function raw(token: string, body: unknown, headers: Record<string, string> = {}): Promise<Response> {
    return app(
      new Request(MCP_URL, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', ...headers },
        body: JSON.stringify(body),
      }),
    );
  }

  test('results carry resultType "complete" for 2026-07-28 and not for older versions', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const listed = await rpc(token, 'events/list', { _meta: meta }, { headers: modern('events/list') });
    expect(listed.body.result.resultType).toBe('complete');
    expect(listed.body.result.events).toHaveLength(2);
    const subscribed = await rpc(token, 'events/subscribe', { ...subscribeParams(), _meta: meta }, { headers: modern('events/subscribe') });
    expect(subscribed.body.result).toMatchObject({ resultType: 'complete', cursor: null, truncated: false });
    expect(seen.verifications).toHaveLength(1);
    const removed = await rpc(
      token,
      'events/unsubscribe',
      { name: 'day.exported', arguments: {}, delivery: { mode: 'webhook', url: CALLBACK }, _meta: meta },
      { headers: modern('events/unsubscribe') },
    );
    expect(removed.body.result).toEqual({ resultType: 'complete' });

    const legacy = await rpc(token, 'events/list', {});
    expect('resultType' in legacy.body.result).toBe(false);
    const bodyOnly = await rpc(token, 'events/list', { _meta: meta }, { headers: { 'Mcp-Method': 'events/list' } });
    expect(bodyOnly.body.result.resultType).toBe('complete');
  });

  test('a header that disagrees with the body is refused with 400 and -32020, as the SDK does for tools', async () => {
    subscriber();
    const token = await obtainToken();
    const wrongMethod = await rpc(token, 'events/subscribe', { ...subscribeParams(), _meta: meta }, { headers: modern('tools/list') });
    expect(wrongMethod.status).toBe(400);
    expect(wrongMethod.body.error.code).toBe(-32020);
    const missingMethod = await rpc(token, 'events/list', { _meta: meta }, { headers: { 'MCP-Protocol-Version': '2026-07-28' } });
    expect(missingMethod.status).toBe(400);
    expect(missingMethod.body.error.code).toBe(-32020);
    const wrongVersion = await rpc(token, 'events/list', { _meta: meta }, { headers: { 'MCP-Protocol-Version': '2025-06-18', 'Mcp-Method': 'events/list' } });
    expect(wrongVersion.status).toBe(400);
    expect(wrongVersion.body.error.code).toBe(-32020);
    const sdk = await rpc(token, 'tools/list', { _meta: meta }, { headers: modern('tools/call') });
    expect(sdk.status).toBe(400);
    expect(sdk.body.error.code).toBe(-32020);
    expect(harness.calls).toEqual([]);
    expect(await state().listSubscriptions()).toEqual([]);
  });

  test('a null id is answered with -32600, not silence', async () => {
    const token = await obtainToken();
    const response = await raw(token, { jsonrpc: '2.0', id: null, method: 'events/list', params: {} });
    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({ jsonrpc: '2.0', id: null, error: { code: -32600 } });
    const object = await raw(token, { jsonrpc: '2.0', id: { a: 1 }, method: 'events/list' });
    expect(object.status).toBe(400);
  });

  test('a batch that contains an events method gets one clear error and has no effect', async () => {
    subscriber();
    const token = await obtainToken();
    const response = await raw(token, [
      { jsonrpc: '2.0', id: 1, method: 'tools/list' },
      { jsonrpc: '2.0', id: 2, method: 'events/subscribe', params: subscribeParams() },
    ]);
    expect(response.status).toBe(400);
    const body = (await response.json()) as { id: null; error: { code: number; message: string } };
    expect(body.error.code).toBe(-32600);
    expect(body.error.message).toContain('cannot be sent in a batch');
    expect(harness.calls).toEqual([]);
    expect(await state().listSubscriptions()).toEqual([]);
  });
});

describe('events/subscribe', () => {
  test('verifies the callback with a signed challenge, then stores the subscription', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const response = await rpc(token, 'events/subscribe', subscribeParams());
    expect(response.status).toBe(200);
    const { result } = response.body;
    expect(result.id).toMatch(/^sub_[0-9a-f]{32}$/);
    expect(result.cursor).toBeNull();
    expect(result.truncated).toBe(false);
    expect(Date.parse(result.refreshBefore)).toBe(Math.floor((harness.clock.now + 30 * DAY) / 1000) * 1000);

    expect(seen.verifications).toHaveLength(1);
    const call = seen.verifications[0]!;
    expect(call.url).toBe(CALLBACK);
    expect(call.method).toBe('POST');
    expect(call.headers['content-type']).toBe('application/json');
    expect(call.headers['webhook-id']).toMatch(/^msg_verification_/);
    expect(call.headers['webhook-timestamp']).toBe(String(Math.floor(harness.clock.now / 1000)));
    expect(call.headers['x-mcp-subscription-id']).toBe(result.id);
    expect(verifies(SECRET_A, call)).toBe(true);
    expect(verifies(SECRET_B, call)).toBe(false);
    const body = JSON.parse(call.body);
    expect(Object.keys(body).sort()).toEqual(['challenge', 'type']);
    expect(body.type).toBe('verification');
    expect(body.challenge.length).toBeGreaterThanOrEqual(32);

    expect(await state().listSubscriptions()).toMatchObject([{ id: result.id, expiresAt: harness.clock.now + 30 * DAY, hasPreviousSecret: false }]);
    expect(call.redirect).toBe('manual');
  });

  test('is idempotent, uses a fresh challenge per verification, and caches verification for 24 hours', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const first = (await rpc(token, 'events/subscribe', subscribeParams())).body.result;
    const second = (await rpc(token, 'events/subscribe', subscribeParams({ arguments: undefined }))).body.result;
    expect(second.id).toBe(first.id);
    expect(seen.verifications).toHaveLength(1);
    expect(await state().listSubscriptions()).toHaveLength(1);

    const other = (await rpc(token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}?b=2` }))).body.result;
    expect(other.id).not.toBe(first.id);
    expect(seen.verifications).toHaveLength(2);
    expect(JSON.parse(seen.verifications[1]!.body).challenge).not.toBe(JSON.parse(seen.verifications[0]!.body).challenge);
    expect(seen.verifications[1]!.headers['webhook-id']).not.toBe(seen.verifications[0]!.headers['webhook-id']);

    harness.clock.now += DAY + 1000;
    await rpc(token, 'events/subscribe', subscribeParams());
    expect(seen.verifications).toHaveLength(3);
  });

  test.each([
    ['a different challenge', () => Response.json({ challenge: 'something-else' }), 'challenge_failed'],
    ['no challenge field', () => Response.json({ ok: true }), 'challenge_failed'],
    ['a non-JSON body', () => new Response('ok'), 'challenge_failed'],
    ['HTTP 500', () => new Response(null, { status: 500 }), 'http_5xx'],
    ['HTTP 404', () => new Response(null, { status: 404 }), 'http_4xx'],
    ['a redirect', () => new Response(null, { status: 302, headers: { Location: 'https://elsewhere.example.com/' } }), 'redirect'],
    ['a network failure', () => Promise.reject(new TypeError('connection refused')), 'connection_refused'],
  ])('fails with -32015 on %s and stores nothing', async (_label, respond, reason) => {
    harness.respond = respond as () => Response;
    const token = await obtainToken();
    const response = await rpc(token, 'events/subscribe', subscribeParams());
    expect(response.body.error.code).toBe(-32015);
    expect(response.body.error.message).toBe('CallbackEndpointError');
    expect(response.body.error.data).toEqual({ reason });
    expect(harness.calls).toHaveLength(1);
    expect(await state().listSubscriptions()).toEqual([]);
    expect(JSON.parse(await dumpState()).verified_callbacks).toEqual([]);
  });

  test('a callback that echoes a challenge from an earlier attempt fails', async () => {
    const token = await obtainToken();
    let first: string | undefined;
    harness.respond = (call) => {
      const { challenge } = JSON.parse(call.body) as { challenge: string };
      if (first === undefined) {
        first = challenge;
        return Response.json({ challenge: 'wrong' });
      }
      return Response.json({ challenge: first });
    };
    expect((await rpc(token, 'events/subscribe', subscribeParams())).body.error.data.reason).toBe('challenge_failed');
    expect((await rpc(token, 'events/subscribe', subscribeParams())).body.error.data.reason).toBe('challenge_failed');
  });

  test('a callback that never answers fails with reason timeout', async () => {
    runtime.callbackTimeoutMs = 50;
    harness.respond = () => new Promise<Response>(() => {});
    const token = await obtainToken();
    const response = await rpc(token, 'events/subscribe', subscribeParams());
    expect(response.body.error.code).toBe(-32015);
    expect(response.body.error.data).toEqual({ reason: 'timeout' });
    expect(await state().listSubscriptions()).toEqual([]);
  });

  test.each([
    ['http://receiver.example.com/cb', 'https_required'],
    ['ftp://receiver.example.com/cb', 'https_required'],
    ['https://user:pass@receiver.example.com/cb', 'credentials_not_allowed'],
    ['https://receiver.example.com/cb#frag', 'fragment_not_allowed'],
    ['https://localhost/cb', 'private_address'],
    ['https://app.localhost/cb', 'private_address'],
    ['https://printer.local/cb', 'private_address'],
    ['https://intranet/cb', 'private_address'],
    ['https://127.0.0.1/cb', 'private_address'],
    ['https://127.1/cb', 'private_address'],
    ['https://2130706433/cb', 'private_address'],
    ['https://0x7f.0.0.1/cb', 'private_address'],
    ['https://10.1.2.3/cb', 'private_address'],
    ['https://172.16.0.1/cb', 'private_address'],
    ['https://172.31.255.255/cb', 'private_address'],
    ['https://192.168.1.1/cb', 'private_address'],
    ['https://169.254.169.254/latest/meta-data', 'private_address'],
    ['https://100.64.0.1/cb', 'private_address'],
    ['https://0.0.0.0/cb', 'private_address'],
    ['https://224.0.0.1/cb', 'private_address'],
    ['https://[::1]/cb', 'private_address'],
    ['https://[::]/cb', 'private_address'],
    ['https://[fc00::1]/cb', 'private_address'],
    ['https://[fd12:3456::1]/cb', 'private_address'],
    ['https://[fe80::1]/cb', 'private_address'],
    ['https://[::ffff:127.0.0.1]/cb', 'private_address'],
    ['https://[::ffff:8.8.8.8]/cb', 'private_address'],
    ['https://[64:ff9b::7f00:1]/cb', 'private_address'],
    ['https://[2001:db8::1]/cb', 'private_address'],
    ['not a url', 'invalid_url'],
    ['', 'invalid_url'],
  ])('rejects callback %s with -32015 before any request is made', async (url, reason) => {
    expect(checkCallbackUrl(url)).toEqual({ ok: false, reason });
    const token = await obtainToken();
    const response = await rpc(token, 'events/subscribe', subscribeParams({}, { url }));
    expect(response.body.error.code).toBe(-32015);
    expect(response.body.error.data).toEqual({ reason });
    expect(harness.calls).toEqual([]);
  });

  test('accepts public https callbacks', () => {
    for (const url of ['https://receiver.example.com/cb', 'https://8.8.8.8/cb', 'https://172.32.0.1/cb', 'https://[2606:4700::1111]/cb', 'https://receiver.example.com:8443/cb?x=1']) {
      expect(checkCallbackUrl(url).ok).toBe(true);
    }
  });

  test.each([
    ['an unknown argument', subscribeParams({ arguments: { date: '2026-05-14' } })],
    ['arguments that are not an object', subscribeParams({ arguments: [] })],
    ['an unknown event name', subscribeParams({ name: 'day.deleted' })],
    ['a missing name', subscribeParams({ name: undefined })],
    ['a delivery mode other than webhook', subscribeParams({}, { mode: 'poll' })],
    ['no delivery', subscribeParams({ delivery: undefined })],
    ['a secret without the whsec_ prefix', subscribeParams({}, { secret: btoa('synthetic-signing-key-A-0123456789') })],
    ['a secret of 23 bytes', subscribeParams({}, { secret: `whsec_${btoa('x'.repeat(23))}` })],
    ['a secret of 65 bytes', subscribeParams({}, { secret: `whsec_${btoa('x'.repeat(65))}` })],
    ['a secret that is not base64', subscribeParams({}, { secret: 'whsec_!!!!not-base64!!!!not-base64!!!!' })],
    ['a missing secret', subscribeParams({}, { secret: undefined })],
    ['a non-numeric ttlMs', subscribeParams({ ttlMs: 'forever' })],
    ['a numeric cursor', subscribeParams({ cursor: 5 })],
    ['params that are not an object', 'day.exported'],
  ])('rejects %s with -32602', async (_label, params) => {
    subscriber();
    const token = await obtainToken();
    const response = await rpc(token, 'events/subscribe', params);
    expect(response.body.error.code).toBe(-32602);
    expect(harness.calls).toEqual([]);
    expect(await state().listSubscriptions()).toEqual([]);
  });

  test('accepts secrets of 24 and 64 bytes', async () => {
    subscriber();
    const token = await obtainToken();
    for (const [index, size] of [24, 64].entries()) {
      const response = await rpc(token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}${index}`, secret: `whsec_${btoa('k'.repeat(size))}` }));
      expect(response.body.result.id).toBeTruthy();
    }
  });

  test.each([
    ['omitted', undefined, 30 * DAY],
    ['null', null, 30 * DAY],
    ['1 second', 1000, HOUR],
    ['0', 0, HOUR],
    ['negative', -5, HOUR],
    ['2 hours', 2 * HOUR, 2 * HOUR],
    ['90 days', 90 * DAY, 30 * DAY],
  ])('ttlMs %s is granted a finite, clamped lifetime', async (_label, ttlMs, expected) => {
    subscriber();
    const token = await obtainToken();
    const params = subscribeParams();
    if (ttlMs !== undefined) params.ttlMs = ttlMs;
    const { result } = (await rpc(token, 'events/subscribe', params)).body;
    expect(result.refreshBefore).not.toBeNull();
    expect(Date.parse(result.refreshBefore)).toBe(Math.floor((harness.clock.now + expected) / 1000) * 1000);
    expect((await state().listSubscriptions())[0]!.expiresAt).toBe(harness.clock.now + expected);
  });

  async function fill(clients: number, each: number): Promise<string[]> {
    const tokens: string[] = [];
    for (let c = 0; c < clients; c++) {
      const { token } = await obtainTokenFor(`Client ${c}`);
      tokens.push(token);
      for (let i = 0; i < each; i++) {
        expect((await rpc(token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/${c}/${i}` }))).body.result.id).toBeTruthy();
      }
    }
    return tokens;
  }

  test('one client holds at most 5 subscriptions and cannot use up the total', async () => {
    subscriber();
    const [first] = await fill(1, 5);
    const over = await rpc(first!, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/0/5` }));
    expect(over.body.error.code).toBe(-32000);
    expect(over.body.error.data).toEqual({ limit: 'subscriptions_per_client', max: 5 });
    expect((await rpc(first!, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/0/2` }))).body.result.id).toBeTruthy();
    const other = await obtainTokenFor('Another client');
    expect((await rpc(other.token, 'events/subscribe', subscribeParams())).body.result.id).toBeTruthy();
    expect(await state().listSubscriptions()).toHaveLength(6);
  });

  test('the cap is checked again after the verification round trip', async () => {
    const seen = subscriber();
    const tokens = await fill(4, 5);
    const fifth = await obtainTokenFor('Client 4');
    for (let i = 0; i < 4; i++) await rpc(fifth.token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/4/${i}` }));
    const sixth = await obtainTokenFor('Client 5');
    const answer = harness.respond;
    let nested: Promise<unknown> | undefined;
    harness.respond = (call) => {
      if (call.url.endsWith('/slow') && nested === undefined) {
        nested = rpc(fifth.token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/fast` }));
        return nested.then(() => answer(call));
      }
      return answer(call);
    };
    const slow = await rpc(sixth.token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/slow` }));
    expect(slow.body.error.code).toBe(-32000);
    expect(slow.body.error.data).toEqual({ limit: 'subscriptions', max: 25 });
    expect(seen.verifications).toHaveLength(26);
    expect(await state().listSubscriptions()).toHaveLength(25);
    expect(tokens).toHaveLength(4);
  });

  test('caps subscriptions at 25 in total, while refreshes still work', async () => {
    subscriber();
    const tokens = await fill(5, 5);
    const sixth = await obtainTokenFor('Client 5');
    const over = await rpc(sixth.token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/25` }));
    expect(over.body.error.code).toBe(-32000);
    expect(over.body.error.data).toEqual({ limit: 'subscriptions', max: 25 });
    expect(await state().listSubscriptions()).toHaveLength(25);
    expect((await rpc(tokens[2]!, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}/2/3` }))).body.result.id).toBeTruthy();
  });
});

describe('delivery', () => {
  test('3 days inside the window become one signed delivery', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const { result } = (await rpc(token, 'events/subscribe', subscribeParams())).body;
    const firstIngestAt = harness.clock.now;
    await exportDays(['2026-05-13', '2026-05-12', '2026-05-14']);
    const lastIngestAt = harness.clock.now;
    expect(lastIngestAt - firstIngestAt).toBe(10_000);
    expect(await alarmAt()).toBe(lastIngestAt + 30_000);

    harness.clock.now += 29_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(0);
    expect(await alarmAt()).toBe(lastIngestAt + 30_000);

    harness.clock.now += 2000;
    expect(await fireAlarm()).toBe(true);
    expect(seen.events).toHaveLength(1);
    const call = seen.events[0]!;
    expect(call.url).toBe(CALLBACK);
    expect(call.method).toBe('POST');
    const event = JSON.parse(call.body);
    expect(Object.keys(event).sort()).toEqual(['cursor', 'data', 'eventId', 'name', 'timestamp']);
    expect(event.name).toBe('day.exported');
    expect(event.cursor).toBeNull();
    expect(event.data).toEqual({
      dates: ['2026-05-12', '2026-05-13', '2026-05-14'],
      latest_date: '2026-05-14',
      days: 3,
      summaries: ['2026-05-12', '2026-05-13', '2026-05-14'].map((date) => ({ date, summary: { date, metrics: { steps: { total: 424242 } } } })),
      received_at: new Date(Math.floor(lastIngestAt / 1000) * 1000).toISOString().replace('.000Z', 'Z'),
    });
    expect(event.timestamp).toBe(event.data.received_at);
    expect(event.eventId).toMatch(/^evt_[0-9a-f]{32}$/);
    expect(call.headers['content-type']).toBe('application/json');
    expect(call.headers['webhook-id']).toBe(event.eventId);
    expect(call.headers['webhook-timestamp']).toBe(String(Math.floor(harness.clock.now / 1000)));
    expect(call.headers['x-mcp-subscription-id']).toBe(result.id);
    expect(call.headers['webhook-signature']).toMatch(/^v1,[A-Za-z0-9+/]{43}=$/);
    expect(verifies(SECRET_A, call)).toBe(true);
    expect(verifies(SECRET_B, call)).toBe(false);
    expect(verifies(SECRET_A, { ...call, body: call.body.replace('2026-05-14', '2026-05-15') })).toBe(false);
    expect(call.body).not.toContain('CANARY');
    expect(new TextEncoder().encode(call.body).byteLength).toBeLessThan(256 * 1024);

    expect(await state().listDeliveries()).toEqual([{ eventId: event.eventId, subscriptionId: result.id, status: 'delivered', attempts: 1, lastResult: 'delivered' }]);
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
  });

  test('a steady stream is cut 5 minutes after the first ingest', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    const dates: string[] = [];
    for (let i = 0; i < 15; i++) dates.push(`2026-04-${String(i + 1).padStart(2, '0')}`);
    const firstIngestAt = harness.clock.now;
    await exportDays(dates, 20_000);
    expect(seen.events).toHaveLength(0);
    expect(await alarmAt()).toBe(firstIngestAt + 5 * 60_000);
    harness.clock.now += 19_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(0);
    harness.clock.now += 1000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect(JSON.parse(seen.events[0]!.body).data.days).toBe(15);
  });

  test('more than 400 days in one window are cut to the latest 400', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    const start = Date.UTC(2025, 0, 1);
    for (let i = 0; i < 405; i++) {
      const date = new Date(start + i * DAY).toISOString().slice(0, 10);
      await state().ingest(`key-${i}`, date);
    }
    harness.clock.now += 31_000;
    await fireAlarm();
    const { data } = JSON.parse(seen.events[0]!.body);
    expect(data.days).toBe(400);
    expect(data.dates).toHaveLength(400);
    expect(data.dates[0]).toBe('2025-01-06');
    expect(data.latest_date).toBe(data.dates[399]);
    expect([...data.dates].sort()).toEqual(data.dates);
  });

  test('every subscription gets its own event id for the same batch', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const a = (await rpc(token, 'events/subscribe', subscribeParams())).body.result.id;
    const b = (await rpc(token, 'events/subscribe', subscribeParams({}, { url: `${CALLBACK}-b`, secret: SECRET_B }))).body.result.id;
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(2);
    const byUrl = new Map(seen.events.map((call) => [call.url, call]));
    const first = byUrl.get(CALLBACK)!;
    const second = byUrl.get(`${CALLBACK}-b`)!;
    expect(first.headers['x-mcp-subscription-id']).toBe(a);
    expect(second.headers['x-mcp-subscription-id']).toBe(b);
    expect(first.headers['webhook-id']).not.toBe(second.headers['webhook-id']);
    expect(verifies(SECRET_A, first)).toBe(true);
    expect(verifies(SECRET_B, second)).toBe(true);
    expect(verifies(SECRET_A, second)).toBe(false);
  });

  test('a retry keeps the event id and body, with a new timestamp and signature', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    seen.status = 503;
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    const failedAt = harness.clock.now;
    expect(await alarmAt()).toBe(failedAt + 30_000);

    harness.clock.now += 29_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect(await alarmAt()).toBe(failedAt + 30_000);

    seen.status = 200;
    harness.clock.now += 2000;
    await fireAlarm();
    expect(seen.events).toHaveLength(2);
    const [first, retry] = seen.events as [Recorded, Recorded];
    expect(retry.headers['webhook-id']).toBe(first.headers['webhook-id']);
    expect(retry.body).toBe(first.body);
    expect(retry.headers['webhook-timestamp']).not.toBe(first.headers['webhook-timestamp']);
    expect(retry.headers['webhook-signature']).not.toBe(first.headers['webhook-signature']);
    expect(verifies(SECRET_A, retry)).toBe(true);
    expect((await state().listDeliveries())[0]).toMatchObject({ status: 'delivered', attempts: 2 });
    harness.clock.now += DAY;
    await fireAlarm();
    expect(seen.events).toHaveLength(2);
  });

  test('gives up after 3 retries with growing delays', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    seen.status = 500;
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    const delays = [30_000, 120_000, 480_000];
    for (const [index, delay] of delays.entries()) {
      expect(await alarmAt()).toBe(harness.clock.now + delay);
      harness.clock.now += delay - 1000;
      await fireAlarm();
      expect(seen.events).toHaveLength(index + 1);
      harness.clock.now += 1000;
      await fireAlarm();
      expect(seen.events).toHaveLength(index + 2);
    }
    expect(new Set(seen.events.map((call) => call.headers['webhook-id'])).size).toBe(1);
    expect((await state().listDeliveries())[0]).toMatchObject({ status: 'failed', attempts: 4, lastResult: 'http_500' });
    harness.clock.now += DAY;
    await fireAlarm();
    expect(seen.events).toHaveLength(4);
    expect(await state().listSubscriptions()).toHaveLength(1);
  });

  test('a network error is retried', async () => {
    const token = await obtainToken();
    const seen = subscriber();
    await rpc(token, 'events/subscribe', subscribeParams());
    const answer = harness.respond;
    let failures = 0;
    harness.respond = (call) => {
      if (failures++ === 0) throw new TypeError('connection reset');
      return answer(call);
    };
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(0);
    harness.clock.now += 30_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
  });

  test('410 removes the subscription and is not retried', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    seen.status = 410;
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect(await state().listSubscriptions()).toEqual([]);
    harness.clock.now += DAY;
    await fireAlarm();
    await exportDays(['2026-05-15']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
  });

  test('413 is not retried and keeps the subscription', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    seen.status = 413;
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    harness.clock.now += DAY;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect((await state().listDeliveries())[0]).toMatchObject({ status: 'failed', attempts: 1, lastResult: 'http_413' });
    expect(await state().listSubscriptions()).toHaveLength(1);
  });

  test('a redirect is not followed', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    const answer = harness.respond;
    harness.respond = (call) => (JSON.parse(call.body).type === 'verification' ? answer(call) : new Response(null, { status: 307, headers: { Location: 'https://elsewhere.example.com/' } }));
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(harness.calls.filter((call) => call.url.includes('elsewhere'))).toEqual([]);
    expect(harness.calls).toHaveLength(2);
    expect(harness.calls.map((call) => call.redirect)).toEqual(['manual', 'manual']);
    expect((await state().listDeliveries())[0]).toMatchObject({ status: 'failed', attempts: 1, lastResult: 'http_307' });
    expect(seen.events).toHaveLength(0);
    harness.clock.now += DAY;
    await fireAlarm();
    expect(harness.calls).toHaveLength(2);
  });
});

describe('subscription lifecycle', () => {
  test('unsubscribe stops delivery and is idempotent', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    const params = { name: 'day.exported', arguments: {}, delivery: { mode: 'webhook', url: CALLBACK } };
    const first = await rpc(token, 'events/unsubscribe', params);
    expect(first.body.result).toEqual({});
    expect(await state().listSubscriptions()).toEqual([]);
    expect((await rpc(token, 'events/unsubscribe', params)).body.result).toEqual({});
    expect((await rpc(token, 'events/unsubscribe', { ...params, delivery: { mode: 'webhook', url: 'https://never-subscribed.example.com/x' } })).body.result).toEqual({});
    expect((await rpc(token, 'events/unsubscribe', { name: 'day.exported' })).body.error.code).toBe(-32602);
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(0);
  });

  test('unsubscribe drops a delivery that is waiting for a retry', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    seen.status = 500;
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    await rpc(token, 'events/unsubscribe', { name: 'day.exported', arguments: {}, delivery: { mode: 'webhook', url: CALLBACK } });
    harness.clock.now += 60_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect(await state().listDeliveries()).toEqual([]);
  });

  test('delivery stops when the subscription expires', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams({ ttlMs: HOUR }));
    harness.clock.now += HOUR - 60_000;
    await exportDays(['2026-05-13']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);

    harness.clock.now += 30 * DAY;
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
    expect(await state().listSubscriptions()).toEqual([]);
  });

  test('a refresh extends the lifetime', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const first = (await rpc(token, 'events/subscribe', subscribeParams({ ttlMs: HOUR }))).body.result;
    harness.clock.now += HOUR - 60_000;
    const refreshed = (await rpc(token, 'events/subscribe', subscribeParams({ ttlMs: HOUR }))).body.result;
    expect(refreshed.id).toBe(first.id);
    expect(Date.parse(refreshed.refreshBefore)).toBeGreaterThan(Date.parse(first.refreshBefore));
    harness.clock.now += 30 * 60_000;
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);
  });

  test('a replaced secret is signed alongside the old one for 10 minutes', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    const first = (await rpc(token, 'events/subscribe', subscribeParams())).body.result;
    const rotated = (await rpc(token, 'events/subscribe', subscribeParams({}, { secret: SECRET_B }))).body.result;
    expect(rotated.id).toBe(first.id);
    expect(await state().listSubscriptions()).toMatchObject([{ id: first.id, hasPreviousSecret: true }]);

    await exportDays(['2026-05-13']);
    harness.clock.now += 31_000;
    await fireAlarm();
    const during = seen.events[0]!;
    const signatures = during.headers['webhook-signature']!.split(' ');
    expect(signatures).toHaveLength(2);
    expect(signatures.every((signature) => /^v1,[A-Za-z0-9+/]{43}=$/.test(signature))).toBe(true);
    expect(verifies(SECRET_B, { ...during, headers: { ...during.headers, 'webhook-signature': signatures[0]! } })).toBe(true);
    expect(verifies(SECRET_A, { ...during, headers: { ...during.headers, 'webhook-signature': signatures[1]! } })).toBe(true);
    expect(verifies(SECRET_A, during)).toBe(true);
    expect(verifies(SECRET_B, during)).toBe(true);
    expect(await signedBy(SECRET_A, during)).toBe(true);
    expect(await signedBy(SECRET_B, during)).toBe(true);

    harness.clock.now += 10 * 60_000;
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    const after = seen.events[1]!;
    expect(after.headers['webhook-signature']!.split(' ')).toHaveLength(1);
    expect(await signedBy(SECRET_B, after)).toBe(true);
    expect(await signedBy(SECRET_A, after)).toBe(false);
    expect(await state().listSubscriptions()).toMatchObject([{ hasPreviousSecret: false }]);
  });

  test('a refresh with the same secret starts no overlap', async () => {
    subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams());
    await rpc(token, 'events/subscribe', subscribeParams());
    expect(await state().listSubscriptions()).toMatchObject([{ hasPreviousSecret: false }]);
  });
});

describe('retention without any traffic', () => {
  test('the alarm alone removes expired subscriptions, secrets, login records, keys, ledger rows and cached files', async () => {
    const seen = subscriber();
    const token = await obtainToken();
    await rpc(token, 'events/subscribe', subscribeParams({ ttlMs: 2 * HOUR }));
    await rpc(token, 'events/subscribe', subscribeParams({ ttlMs: 2 * HOUR }, { secret: SECRET_B }));
    await state().takeRate('login', '203.0.113.77');
    await state().cachePut('c'.repeat(40), 'blob', 'synthetic');
    await exportDays(['2026-05-14']);
    harness.clock.now += 31_000;
    await fireAlarm();
    expect(seen.events).toHaveLength(1);

    const filled = JSON.parse(await dumpState());
    for (const table of ['subscriptions', 'verified_callbacks', 'ingest_keys', 'deliveries', 'blob_cache']) {
      expect(filled[table]).toHaveLength(1);
    }
    expect(filled.rate_events.map((row: { bucket: string }) => row.bucket).sort()).toEqual(['authorize', 'login', 'register']);
    expect(filled.subscriptions[0].previous_secret).not.toBeNull();

    harness.clock.now += 11 * 60_000;
    expect(await fireAlarm()).toBe(true);
    expect(JSON.parse(await dumpState()).subscriptions[0].previous_secret).toBeNull();

    harness.clock.now += HOUR;
    expect(await fireAlarm()).toBe(true);
    expect(JSON.parse(await dumpState()).rate_events.map((row: { bucket: string }) => row.bucket).sort()).toEqual(['authorize', 'register']);

    harness.clock.now += HOUR;
    expect(await fireAlarm()).toBe(true);
    expect(JSON.parse(await dumpState()).subscriptions).toHaveLength(1);

    harness.clock.now += DAY;
    expect(await fireAlarm()).toBe(true);
    expect(JSON.parse(await dumpState()).verified_callbacks).toEqual([]);

    harness.clock.now += 7 * DAY;
    expect(await fireAlarm()).toBe(true);
    const week = JSON.parse(await dumpState());
    expect(week.ingest_keys).toEqual([]);
    expect(week.deliveries).toEqual([]);
    expect(week.blob_cache).toHaveLength(1);

    harness.clock.now += 23 * DAY;
    expect(await fireAlarm()).toBe(true);
    const empty = JSON.parse(await dumpState());
    for (const table of ['subscriptions', 'verified_callbacks', 'ingest_keys', 'pending_dates', 'pending_summaries', 'deliveries', 'rate_events', 'consents', 'blob_cache', 'derived']) {
      expect(empty[table]).toEqual([]);
    }
    expect(await fireAlarm()).toBe(false);
  });
});
