# pulsecommit-mcp remote

A Cloudflare Worker that serves the six read-only [`pulsecommit-mcp`](../mcp) tools over HTTP, behind OAuth 2.1, and sends a `day.exported` [MCP Event](https://developers.openai.com/plugins/build/mcp-events) when the Pulse Commit app finishes an export. You deploy it to your own Cloudflare account. Nobody else runs it for you.

Status: 145 tests pass against a local Workers runtime. It has not been deployed or connected to a real client yet. See [Not yet verified](#not-yet-verified).

```
Pulse Commit app --POST /ingest--> Worker --signed webhook--> ChatGPT (day.exported)
                                   Worker <--/mcp, OAuth----- Claude, ChatGPT, any MCP client
                                   Worker ---api.github.com-> your export repository
```

## What it serves

| Route | Purpose |
| --- | --- |
| `POST /mcp` | MCP over Streamable HTTP (2025 `initialize`) and MCP 2.0 HTTP (`2026-07-28`). Tools: `get_overview`, `get_day`, `get_daily_metrics`, `list_workouts`, `get_workout`, `get_samples`. Also `events/list`, `events/subscribe`, `events/unsubscribe`. Needs an access token. |
| `GET /.well-known/oauth-protected-resource` and `/.well-known/oauth-protected-resource/mcp` | RFC 9728 metadata. |
| `GET /.well-known/oauth-authorization-server` | RFC 8414 metadata. |
| `POST /register`, `GET|POST /authorize`, `POST /token` | Dynamic client registration (RFC 7591), consent page, authorization code with PKCE S256. |
| `POST /ingest` | Target for the app's Webhook destination. Needs the ingest token. |
| `GET /`, `GET /healthz` | One plain-text line each. No data. |

Every client must use PKCE with S256, including clients that register with a secret. Without a valid token `/mcp` answers `401` with `WWW-Authenticate: Bearer resource_metadata="..."`. There is no mode without authentication and no debug bypass.

## Data source

- `GITHUB_REPO` and `GITHUB_TOKEN` set: the Worker reads your export repository through the GitHub API, the same way the stdio server's GitHub source does. Use a fine-grained token with Contents: Read-only on that one repository. `GITHUB_REF` and `SUBDIR` are optional.
- Neither set: the Worker serves 13 synthetic days bundled from [`mcp/fixtures/export-v1`](../mcp/fixtures/export-v1). `get_overview` then returns `"source": "demo"` and a `source_note` saying the data belongs to no real person.
- Only one of the two set: `/mcp` answers `500 {"error":"github_source_incomplete"}`. It does not fall back to demo data.

### Subrequest budget

The Cloudflare free plan allows 50 subrequests per invocation, and one GitHub API read is one subrequest. A cold `get_daily_metrics` over 90 days needs about 91 reads. The Worker handles this in three steps:

1. Every blob it reads is stored in the Durable Object, keyed by its Git SHA. A SHA never changes content, so a cached blob is never requested again.
2. Each tool call may make at most `SUBREQUEST_BUDGET` GitHub requests (default 40, maximum 900). The budget counts requests to `api.github.com` only. Calls to the Durable Object and to KV fall under Cloudflare's separate limit of 1,000 internal subrequests per invocation; cache lookups are batched to stay far below it.
3. When the budget runs out, the tool returns error code `read_budget_exhausted` with the hint to repeat the same call. The repeat starts from the cache, so a 90-day range completes on the third call and costs 1 request per call after that.

The repository tree is read from GitHub on every tool call and is never cached between calls, so a day committed a second ago is visible in the next call. On a paid plan set `SUBREQUEST_BUDGET` higher.

## Deploy

Requires Node 22 or newer and a Cloudflare account. These commands were checked with `wrangler deploy --dry-run` only, not against a real account.

```bash
git clone https://github.com/gaiverrr/pulsecommit.git
cd pulsecommit/mcp && npm ci
cd ../mcp-remote && npm ci

npx wrangler login
npx wrangler kv namespace create OAUTH_KV
```

Edit `wrangler.toml`:

- `id` under `[[kv_namespaces]]`: the namespace id the last command printed.
- `PUBLIC_URL`: the HTTPS origin the Worker will have, for example `https://pulsecommit-mcp.<your-subdomain>.workers.dev`. The OAuth issuer and the token audience (`PUBLIC_URL` + `/mcp`) are derived from it, so it must match the address clients use.
- Optional: uncomment `GITHUB_REPO` (and `GITHUB_REF`, `SUBDIR`).

Then deploy and set the secrets:

```bash
npx wrangler deploy

node scripts/hash-passphrase.mjs --generate | npx wrangler secret put OWNER_PASSPHRASE_HASH
node scripts/ingest-token.mjs | tee /dev/stderr | npx wrangler secret put INGEST_TOKEN
npx wrangler secret put GITHUB_TOKEN        # only with GITHUB_REPO; paste the token when asked
```

`hash-passphrase.mjs --generate` prints a random 32-character passphrase to the terminal (stderr) and sends only its hash to Wrangler. Save the passphrase in a password manager. To choose your own, run `node scripts/hash-passphrase.mjs` and type one of 16 characters or more. `ingest-token.mjs` prints a random 32-byte token; `tee` shows it once so you can copy it into the app.

Check the result:

```bash
curl https://<your-host>/healthz                 # ok
curl -i https://<your-host>/mcp                  # 401 with WWW-Authenticate
```

### Bindings and secrets

| Name | Kind | Required | Purpose |
| --- | --- | --- | --- |
| `OAUTH_KV` | KV namespace | yes | OAuth clients, grants and token hashes. |
| `STATE` | Durable Object (`PulseState`, SQLite, migration `v1`) | yes | Subscriptions, idempotency keys, coalescing window, delivery ledger, login rate limits, blob cache. |
| `PUBLIC_URL` | variable | yes | Public HTTPS origin of the Worker. |
| `OWNER_PASSPHRASE_HASH` | secret | yes | `pbkdf2-sha256$100000$<salt>$<hash>`. Unset or malformed: every authorization fails and `/mcp` answers `503` to every request. |
| `INGEST_TOKEN` | secret | for `/ingest` | Unset: `/ingest` answers `401` to every request. |
| `GITHUB_REPO` | variable | no | `owner/repo` of the export repository. |
| `GITHUB_TOKEN` | secret | with `GITHUB_REPO` | Fine-grained token, Contents: Read-only. |
| `GITHUB_REF`, `SUBDIR` | variable | no | Branch or tag, and the folder that holds the day folders. |
| `SUBREQUEST_BUDGET` | variable | no | GitHub requests per tool call, default 40. |

## Point the app at `/ingest`

In Pulse Commit: Destinations, Webhook.

- URL: `https://<your-host>/ingest`
- Header name: `Authorization` (the default, sent as `Authorization: Bearer <token>`)
- Token: the value `ingest-token.mjs` printed

"Send test" posts `event_type: "test"`. The Worker answers `200 {"ok":true,"test":true}` and does nothing else.

For each exported day the app posts one envelope. The Worker checks `schema_version`, `event_type`, `date` and `idempotency_key`, refuses bodies over 1 MiB with `413`, and then discards the body. It keeps the date, the key and the receive time. `summary` and `summary_markdown` are never stored and never logged.

Dates are collected until 30 seconds pass with no new ingest, or 5 minutes pass since the first one. Then one `day.exported` event goes to each subscription. A repeated `idempotency_key` within 7 days is answered `200 {"ok":true,"duplicate":true}` and triggers nothing.

Why the wait: the app delivers one day to all enabled destinations concurrently, so the webhook can arrive before the GitHub commit for that day exists. The window gives the commit time to land. If GitHub takes longer than the window, an agent that reacts at once may not find the day yet; `get_overview` reports the latest day that is actually readable.

## Connect a client

The first connection opens the consent page. It shows the client's name and the host that will receive access, and asks for the owner passphrase. After 5 wrong attempts from one IP in 15 minutes, or 20 from all IPs in 1 hour, the page answers `429` until the window passes.

### Claude

- Claude apps: Settings, Connectors, Add custom connector, URL `https://<your-host>/mcp`.
- Claude Code:

  ```bash
  claude mcp add --transport http pulsecommit https://<your-host>/mcp
  ```

  Then run `/mcp` inside Claude Code and choose to authenticate.

These steps give Claude the six tools. The `day.exported` subscription below follows ChatGPT's MCP Events integration; it was not tried with a Claude client.

### ChatGPT

Create a plugin whose MCP server URL is `https://<your-host>/mcp`. ChatGPT registers itself through `/register` and sends `resource=https://<your-host>/mcp` on the authorize and token requests; the Worker binds the token to that resource. The plugin page should list six tools and one event, `day.exported`.

In a Work chat, or with a dot, ask for example: "Watch for day.exported. When it arrives, read the new day and tell me how sleep and HRV compare with the last 14 days."

The event payload holds dates only:

```json
{
  "eventId": "evt_3f9a...",
  "name": "day.exported",
  "timestamp": "2026-11-23T21:00:31Z",
  "data": { "dates": ["2026-11-23"], "latest_date": "2026-11-23", "days": 1, "received_at": "2026-11-23T21:00:31Z" },
  "cursor": null
}
```

A task can start without the payload, so the server instructions tell the model to call `get_overview` and read `latest.date`.

## MCP Events behaviour

- Webhook delivery only. No polling, no streaming, no replay (`cursor` is always `null`).
- `events/subscribe` validates the name (`day.exported`), the arguments (none allowed; an unknown one is `-32602`), the secret (`whsec_` plus base64 of 24 to 64 bytes) and the callback URL. The URL must be `https`, without credentials or a fragment, and must not be `localhost`, a single-label or `.local`/`.internal` name, or a private, loopback, link-local, CGNAT, unique-local or IPv4-mapped address literal. A refused URL is `-32015` with `data.reason`.
- Before a subscription is stored, the Worker posts a signed `{"type":"verification","challenge":"..."}` to the callback and requires a `2xx` JSON answer with the same challenge. Timeout 10 seconds, redirects not followed. Failure is `-32015` with `data.reason` one of `challenge_failed`, `timeout`, `connection_refused`, `redirect`, `http_4xx`, `http_5xx`. A successful verification is remembered per callback URL for 24 hours.
- The subscription id is derived from the owner, the callback URL, the event name and the canonical-JSON arguments, so repeating a subscribe updates the same subscription.
- Lifetime: 7 days by default; `ttlMs` is clamped to 1 hour to 30 days; `ttlMs: null` gets 30 days. Delivery stops at expiry. At most 25 subscriptions (`-32000` beyond that).
- A refresh with a new secret keeps the old one for 10 minutes; deliveries in that time carry both signatures, separated by a space.
- Each delivery is one JSON object, serialized once, signed with Standard Webhooks: HMAC-SHA256 over `<eventId>.<timestamp>.<body>`, header value `v1,<base64>`. Headers: `Content-Type`, `webhook-id` (the `eventId`), `webhook-timestamp`, `webhook-signature`, `X-MCP-Subscription-Id`.
- Retries: up to 3, after 30 seconds, 2 minutes and 8 minutes, with the same `eventId` and a new timestamp and signature. `410` deletes the subscription. `413` is not retried.

Error code `-32015` follows the OpenAI page. The draft MCP Events specification has since moved `CallbackEndpointError` to `-32027`; that draft's `NotFound`, `ResourceExhausted` and `Unsupported` codes are not used here.

## Privacy

What the Worker stores, where and for how long. Expired rows are deleted by a Durable Object alarm that is scheduled for the earliest expiry, so deletion does not depend on new traffic:

| Data | Where | Kept |
| --- | --- | --- |
| Copies of your own repository files as GitHub returned them, keyed by Git SHA. This is health data. | Durable Object | 30 days after being stored, at most 200 MB, entries over 1.5 MB are not stored |
| Ingest idempotency key, date, receive time | Durable Object | 7 days |
| Subscription: callback URL, signing secret (plain text, needed to sign), expiry | Durable Object | until expiry (at most 30 days), unsubscribe, or a `410` |
| Delivery ledger: event id, subscription id, attempt count, last status | Durable Object | 7 days; the event body is erased once delivery finishes |
| Failed passphrase attempts: IP address and time | Durable Object | 1 hour |
| OAuth clients, grants, hashes of tokens and codes | KV `OAUTH_KV` | access tokens 1 hour, grants 30 days, registered clients 90 days |

What it does not store: `summary` and `summary_markdown` from `/ingest`, the passphrase (only its PBKDF2 hash, as a Worker secret), tool results, and anything in demo mode beyond the rows above. In demo mode no health data exists on the Worker at all.

Where data goes:

- `api.github.com`, with your token, for `GET` requests only.
- Callback URLs that an authorized client registered. They receive dates, never values.
- Tool results go to whichever model the connected client uses. That hop is outside this Worker's control.
- No analytics, no telemetry, no third-party scripts. The consent page loads nothing from another origin.

Logs hold the route name, status, duration, tool name and error code. No tokens, bodies, URLs of callbacks or metric values. `wrangler.toml` does not enable Workers Logs.

To wipe:

```bash
npx wrangler delete                                            # the Worker and its Durable Object storage
npx wrangler kv namespace delete --namespace-id <id>           # OAuth clients, grants, tokens
```

To sign every client out without deleting the cache, delete the KV namespace, create a new one and deploy again.

## Limits to know about

- Single owner. Everyone who knows the passphrase gets the same access.
- The passphrase hash uses PBKDF2-SHA256 with 100 000 iterations. That is below current general guidance for PBKDF2. The count is kept low because of the CPU limit below and because higher counts have been reported to be refused by the production Workers runtime; Cloudflare's Web Crypto page does not state a limit, and this was not tested on a deployed Worker. To compensate, `--generate` produces a 32-character random passphrase and failed attempts are rate limited.
- Callback addresses are checked as written in the URL. A Worker cannot resolve a hostname and pin the connection to the checked address, so a hostname that resolves to a private address is not caught by this check. Requests leave from Cloudflare's network over the public internet, not from a private network of yours, and the `global_fetch_strictly_public` flag stops requests to this account's own zones from skipping the public route.
- Client ID Metadata Documents are off. Clients register through `/register`.
- The free plan allows 10 ms of CPU time per invocation. Checking the passphrase (PBKDF2) and parsing a long date range both use CPU, and neither has been measured on a deployed Worker. If Cloudflare ends an invocation for CPU time, the request fails with a Cloudflare error page; a paid plan raises the limit.
- `PUBLIC_URL` must equal the origin clients connect to. A request that arrives at another origin gets `500` with a message naming `PUBLIC_URL` (the `/` and `/healthz` routes excepted). For `wrangler dev`, pass `--var PUBLIC_URL:http://localhost:8787`.
- `/mcp` request bodies are limited to 1 MiB. Tool results are limited to 40 000 characters, as in the stdio server.

## Not yet verified

- A real `day.exported` delivery reaching a ChatGPT dot or Work chat from an unpublished connector.
- Which ChatGPT plans and regions offer MCP Events and custom plugins.
- A real run from an iPhone: app export, `/ingest`, GitHub commit, event, agent reading the new day.
- A real deployment: `wrangler deploy`, the secret commands above, the KV and Durable Object bindings on an account, and the free-plan subrequest limit in production.
- OAuth against real Claude and ChatGPT clients. The flow is tested with a synthetic client only.
- Whether the Workers runtime in production accepts PBKDF2 at exactly 100 000 iterations (the local runtime does), and whether that check and a long tool call fit the free plan's 10 ms CPU limit.

## Development

```bash
(cd ../mcp && npm ci)
npm ci
npm run lint
npm run typecheck
npm test              # vitest inside workerd, 145 tests
npm run build         # wrangler deploy --dry-run, proves the bundle builds
```

The tool code is imported from `../mcp/src`, and the MCP SDK is resolved from `../mcp/node_modules`, so both installs are needed. `src/generated/demo-data.ts` is produced from the fixtures by `scripts/bundle-demo.mjs` before lint, typecheck, test and build.
