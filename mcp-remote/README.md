# pulsecommit-mcp remote

A Cloudflare Worker that serves the six read-only [`pulsecommit-mcp`](../mcp) tools over HTTP, behind OAuth 2.1, and sends two [MCP Events](https://developers.openai.com/plugins/build/mcp-events): `day.exported` when the Pulse Commit app finishes an export, and `workout.finished` when the app reports a finished workout. You deploy it to your own Cloudflare account. Nobody else runs it for you.

Status: 307 tests pass against a local Workers runtime. On 2026-12-14 a scripted client checked these on a deployed instance with the demo source (synthetic data): OAuth registration, consent, token and refresh; all six tools; subscribe with signed verification; three ingests coalesced into one signed delivery 30 seconds after the last one; unsubscribe. On 2026-12-22 `day.exported` with numbers and `workout.finished` reached a dot on one ChatGPT account. Observed CPU time on the instance was 29-44 ms for the passphrase check and 1-12 ms for tool calls, with no exceeded-limit outcome. Not checked on a deployment: a GitHub source, a real Claude client, retries and limits under load, and which plan the account is on. See [Not yet verified](#not-yet-verified).

```
Pulse Commit app --POST /ingest--> Worker --signed webhook--> ChatGPT (day.exported, workout.finished)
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
| `GET /`, `GET /healthz` | One plain-text line each. No data. Both answer `405` to every method except `GET` and `HEAD`, so a webhook pointed at either does not look delivered. |

Every client must use PKCE with S256, including clients that register with a secret. `events/*` results carry `resultType: "complete"` when the request names `2026-07-28`; a request whose `Mcp-Method` or `MCP-Protocol-Version` header disagrees with its body gets `400` and `-32020`, as the SDK answers for tools. An `events/*` call inside a JSON-RPC batch, or with a `null` id, gets `400` and `-32600`. Without a valid token `/mcp` answers `401` with `WWW-Authenticate: Bearer resource_metadata="..."`. There is no mode without authentication and no debug bypass.

## Data source

- `GITHUB_REPO` and `GITHUB_TOKEN` set: the Worker reads your export repository through the GitHub API, the same way the stdio server's GitHub source does. Use a fine-grained token with Contents: Read-only on that one repository. `GITHUB_REF` and `SUBDIR` are optional.
- Neither set: the Worker serves 13 synthetic days bundled from [`mcp/fixtures/export-v1`](../mcp/fixtures/export-v1). `get_overview` then returns `"source": "demo"` and a `source_note` saying the data belongs to no real person.
- Only one of the two set: `/mcp` answers `500 {"error":"github_source_incomplete"}`. It does not fall back to demo data.

### Subrequest budget

The Cloudflare free plan allows 50 subrequests per invocation, and one GitHub API read is one subrequest. Reading N days needs N files plus the repository tree, so a long history does not fit one call. The Worker handles this as follows:

1. Every file it reads is stored in the Durable Object as decoded text, keyed by its Git SHA. A SHA never changes content, so a cached file is not requested again while it is read at least once every 30 days.
2. Each tool call may make at most `SUBREQUEST_BUDGET` GitHub requests (default 40, minimum 5, maximum 900). The budget counts requests to `api.github.com` only. Calls to the Durable Object and to KV fall under Cloudflare's separate limit of 1,000 internal subrequests per invocation. For `get_overview` all day summaries come from the cache in 1 Durable Object call per 100 days; other tools look files up in batches of up to 6.
3. When the budget runs out, the tool returns error code `read_budget_exhausted`. The message says how many day summaries are still missing and about how many more calls that takes; the hint says to repeat the same call.
4. After a budget error, and after every `/ingest` flush, a Durable Object alarm reads the missing day summaries in the background, one budget's worth (at most 40 requests) per step, 2 seconds apart, until all are cached. A step runs only when no delivery is due, is aborted after 10 seconds in total, and is not repeated after a timeout or after a step that stored nothing. While a step runs, the window flush and deliveries wait for it, so they can be up to 10 seconds late.
5. A finished `get_overview` is stored under the root tree SHA. Until the next commit, `get_overview` costs 1 GitHub request and reads no files.

Cost of the first `get_overview` on a history of N days, with the default budget and `GITHUB_REF` set (39 files per call):

| Days | Calls until it answers, repeated at once | Calls when the background fill has finished after the first error |
| --- | --- | --- |
| 39 or fewer | 1 | 1 |
| 90 | 3 | 2 |
| 365 | 10 | 2 |
| 1000 | 26 | 2 |

The background fill reads up to 39 files per step with 2 seconds between steps, so 365 days take about 10 steps. Its speed on a deployed Worker was not measured.

Without `GITHUB_REF` each call spends 1 more request on the default branch, so it is 38 files per call and a warm call costs 2 requests, not 1. After the first full read, a new day costs the tree plus the new files. A cold `get_daily_metrics` over 90 days behaves like the 90-day row.

A file over 1.5 MB (some raw sample files) is never cached and costs 1 request on every call that reads it.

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

`hash-passphrase.mjs --generate` prints a random 32-character passphrase to the terminal (stderr) and sends only its hash to Wrangler. Save the passphrase in a password manager. To choose your own, run `node scripts/hash-passphrase.mjs` and type one of 24 characters or more; `--generate` is the recommended way. The hash record ends with `generated` or `chosen-<length>`, and the Worker refuses a record that marks a chosen passphrase under 24 characters. `ingest-token.mjs` prints a random 32-byte token; `tee` shows it once so you can copy it into the app.

Check the result:

```bash
curl https://<your-host>/healthz                 # ok
curl -i https://<your-host>/mcp                  # 401 with WWW-Authenticate
```

### Bindings and secrets

| Name | Kind | Required | Purpose |
| --- | --- | --- | --- |
| `OAUTH_KV` | KV namespace | yes | OAuth clients, grants and token hashes. |
| `STATE` | Durable Object (`PulseState`, SQLite, migration `v1`) | yes | Subscriptions, idempotency keys, coalescing window, delivery ledger, rate limits, consent forms, file cache. |
| `PUBLIC_URL` | variable | yes | Public HTTPS origin of the Worker. Unset: every route except `/` and `/healthz` answers `500`, unless the request is for `localhost` or `127.0.0.1` (`wrangler dev`). |
| `OWNER_PASSPHRASE_HASH` | secret | yes | `pbkdf2-sha256$100000$<salt>$<hash>$generated`, as the script prints it. Iteration counts from 100 000 to 1 000 000 are accepted. Unset or malformed: every authorization fails, and `/mcp` answers `503` to a request with a valid token (`401` without one, as always). |
| `INGEST_TOKEN` | secret | for `/ingest` | Unset: `/ingest` answers `401` to every request. |
| `GITHUB_REPO` | variable | no | `owner/repo` of the export repository. |
| `GITHUB_TOKEN` | secret | with `GITHUB_REPO` | Fine-grained token, Contents: Read-only. Used by the Worker and by the Durable Object alarm that fills the cache. |
| `GITHUB_REF`, `SUBDIR` | variable | no | Branch or tag, and the folder that holds the day folders. |
| `SUBREQUEST_BUDGET` | variable | no | GitHub requests per tool call, default 40, minimum 5. |

## Point the app at `/ingest`

In Pulse Commit: Destinations, Webhook.

- URL: `https://<your-host>/ingest`
- Header name: `Authorization` (the default, sent as `Authorization: Bearer <token>`)
- Token: the value `ingest-token.mjs` printed

"Send test" posts `event_type: "test"`. The Worker sends nothing to subscribers, changes no subscription, and after the token check answers:

```json
{
  "ok": true,
  "test": true,
  "receiver": "pulsecommit-relay",
  "subscriptions": {
    "daily_export": { "count": 1 },
    "workout": { "count": 1, "workout_types": ["outdoor_run"] }
  },
  "history_source": "github"
}
```

`count` counts subscriptions that have not expired. `workout_types` is the sorted union of the filters, `null` when at least one subscription accepts every type, and absent when `count` is 0. `history_source` is `github` or `demo`, whichever the read tools use; when the GitHub settings are incomplete or invalid it is absent and `"history_configuration": "unavailable"` takes its place. The reply holds no callback URL, subscription id, client name, repository name or secret.

Any other `event_type` the Worker does not know is answered `200 {"ok":true,"ignored":true}` after the token and `schema_version` checks, with nothing stored, so a newer app does not count it as a failure.

For each exported day the app posts one envelope. The Worker checks `schema_version`, `event_type`, `date` and `idempotency_key`, refuses bodies over 1 MiB with `413`, and keeps the date, the key and the receive time. When somebody is subscribed to `day.exported`, it also holds `summary` until the event is sent (see [Privacy](#privacy)). Without a subscriber `summary` is discarded at once. `summary_markdown` and `files` are always discarded. None of them is logged.

Dates are collected until 30 seconds pass with no new ingest, or 5 minutes pass since the first one. Then one `day.exported` event goes to each subscription. A repeated `idempotency_key` within 7 days is answered `200 {"ok":true,"duplicate":true}` and triggers nothing.

Why the wait: the app delivers one day to all enabled destinations concurrently, so the webhook can arrive before the GitHub commit for that day exists. The window gives the commit time to land. If GitHub takes longer than the window, an agent that reacts at once may not find the day yet; `get_overview` reports the latest day that is actually readable.

If the GitHub commit for a day fails while the webhook for the same day succeeds, the event still names that day, and `get_day` answers `day_not_found` for it. The app does not tell the Worker about the failure. The server instructions send the model to `get_overview` first, which lists only days that exist in the repository.

### Finished workouts (app 1.2.0)

With the "Send finished workouts" toggle on in the Webhook screen, the app posts one more envelope when a workout is saved to Apple Health: `event_type: "workout"` with `date`, `idempotency_key` (`pc-workout-` plus 12 hex characters), a `workout` object and `workout_text`. The toggle is off by default and has its own consent sheet in the app.

The Worker checks the date, the key pattern, that `workout` is an object nested at most 8 levels deep with `type` and ISO 8601 `start_date` and `end_date`, and that `workout_text` is a string. A repeated key within 7 days is answered `200 {"ok":true,"duplicate":true}`. Workout keys and daily export keys are kept apart, so a daily export cannot use up a workout key.

An event is limited to 256 KiB. If a workout does not fit, the Worker drops `recorded_intervals` and adds `recorded_intervals_omitted` with their count (about 2,400 laps reach the limit). If it still does not fit, it also empties `workout_text` and sets `workout.workout_text_omitted`. If it still does not fit, the workout is answered `200 {"ok":true,"duplicate":false,"delivered":false}` and not delivered. `413` is only for a request over 1 MiB. With no subscriber the answer is always `200`.

At most 60 workout events are accepted per hour, and at most 200 deliveries or 16 MiB of event bodies may be waiting at once. Beyond that `/ingest` answers `429` with `Retry-After` and does not record the key; the app retries a `429` without counting it as a failed pass.

A `workout.finished` event goes to each subscriber of that event at once: no 30-second window, no grouping with days, no cache fill. Like `day.exported`, this event carries health values (the workout summary), and they pass through the Worker. See [Privacy](#privacy) for how long they stay.

The workout event arrives before the daily export that contains the same workout. The daily export files a workout under the day it started, while the event `date` is the day it ended, so the two can differ for a workout that crosses midnight. Until a later `day.exported` names the day the workout started, `get_workout`, `list_workouts` and `get_day` do not show it; the server instructions tell the model to work from the event data. To join the two later, do not compare dates: take `workouts[].id` from `summary.json` (the uppercase UUID string), compute SHA-256 over it, and compare `pc-workout-` plus the first 12 hex characters with the event's `idempotency_key`.

## Connect a client

The first connection opens the consent page. It shows the client's name and the host that will receive access, and asks for the owner passphrase. Each attempt waits 500 ms. After 5 wrong attempts from one IP address in 15 minutes the page answers `429` to that address until the window passes. See [Limits to know about](#limits-to-know-about) for the other limits.

### Claude

- Claude apps: Settings, Connectors, Add custom connector, URL `https://<your-host>/mcp`.
- Claude Code:

  ```bash
  claude mcp add --transport http pulsecommit https://<your-host>/mcp
  ```

  Then run `/mcp` inside Claude Code and choose to authenticate.

These steps give Claude the six tools. The `day.exported` subscription below follows ChatGPT's MCP Events integration; it was not tried with a Claude client.

### ChatGPT

Step by step, including a dot for finished workouts: [ChatGPT dots guide](../docs/guides/chatgpt-dots.md).

Create a plugin whose MCP server URL is `https://<your-host>/mcp`. ChatGPT registers itself through `/register` and sends `resource=https://<your-host>/mcp` on the authorize and token requests; the Worker binds the token to that resource. The plugin page should list six tools and two events, `day.exported` and `workout.finished`.

In a Work chat, or with a dot, ask for example: "Watch for day.exported. When it arrives, read the new day and tell me how sleep and HRV compare with the last 14 days."

For a workout: "Watch for workout.finished. When one arrives, give me a 3-line summary of it."

The `day.exported` payload holds the dates and the `summary.json` object of each day, so an agent can answer without a GitHub source (`summary` is shortened here):

```json
{
  "eventId": "evt_3f9a...",
  "name": "day.exported",
  "timestamp": "2026-11-23T21:00:31Z",
  "data": { "dates": ["2026-11-23"], "latest_date": "2026-11-23", "days": 1, "summaries": [{ "date": "2026-11-23", "summary": { "date": "2026-11-23", "metrics": {} } }], "received_at": "2026-11-23T21:00:31Z" },
  "cursor": null
}
```

`summaries` is ascending by date. Summaries held for one event are limited to 224 KiB; above that the oldest days lose theirs, so a date can be in `dates` and not in `summaries`. The same happens when `/ingest` got no usable `summary`, or when too many deliveries are pending. If a day is exported twice inside the window, the later summary is sent.

A task can start without the payload, so the server instructions tell the model to call `get_overview` and read `latest.date`.

## MCP Events behaviour

- Webhook delivery only. No polling, no streaming, no replay (`cursor` is always `null`).
- Two events: `day.exported` (dates and day summaries, sent after the 30-second window) and `workout.finished` (the workout summary, sent at once). They are subscribed to separately and each goes only to its own subscribers. Everything below applies to both.
- `workout.finished` data: `date`, `idempotency_key`, `workout` (the object the app sent; `type`, `start_date` and `end_date` always, other keys when recorded), `workout_text`, `received_at`.
- `events/subscribe` validates the name (`day.exported` or `workout.finished`), the arguments (see below), the secret (`whsec_` plus base64 of 24 to 64 bytes) and the callback URL. The URL must be `https`, without credentials or a fragment, and must not be `localhost`, a single-label or `.local`/`.internal` name, or a private, loopback, link-local, CGNAT, unique-local or IPv4-mapped address literal. A refused URL is `-32015` with `data.reason`.
- Before a subscription is stored, the Worker posts a signed `{"type":"verification","challenge":"..."}` to the callback and requires a `2xx` JSON answer with the same challenge. The timeout of 10 seconds covers the response body too, and at most 64 KiB of it is read. Redirects are not followed. Failure is `-32015` with `data.reason` one of `challenge_failed`, `timeout`, `connection_refused`, `redirect`, `http_4xx`, `http_5xx`. A successful verification is remembered per callback URL for 24 hours.
- Arguments: `day.exported` takes none. `workout.finished` takes an optional `workout_types`, an array of `summary.json` workout type names such as `["outdoor_run"]`. Any other argument, a non-array, or an unknown type name is `-32602`. The list is sorted and de-duplicated, so the same set in any order is the same subscription. Absent or empty means all types.
- The subscription id is derived from the owner, the OAuth client, the callback URL, the event name and the canonical-JSON arguments. Repeating a subscribe from the same client updates the same subscription. Another client cannot replace or remove it, even with the same callback URL, and its callback is verified separately.
- After 10 failed callback verifications in 1 hour from one client, further subscribes to unverified URLs get `-32000` with `data.limit: "callback_verifications"` and no request is sent.
- Lifetime: 30 days by default; `ttlMs` is clamped to 1 hour to 30 days; `ttlMs: null` gets 30 days. Each delivery answered `2xx` moves the expiry to at least 30 days from then, whatever `ttlMs` was, so a subscription in use does not lapse. Failed deliveries do not extend it. Delivery stops at expiry. At most 5 subscriptions per client and 25 in total (`-32000` beyond either, with `data.limit` naming which).
- A refresh with a new secret keeps the old one for 10 minutes; deliveries in that time carry both signatures, separated by a space.
- Each delivery is one JSON object, serialized once, signed with Standard Webhooks: HMAC-SHA256 over `<eventId>.<timestamp>.<body>`, header value `v1,<base64>`. Headers: `Content-Type`, `webhook-id` (the `eventId`), `webhook-timestamp`, `webhook-signature`, `X-MCP-Subscription-Id`.
- Retries: up to 3, after 30 seconds, 2 minutes and 8 minutes, with the same `eventId` and a new timestamp and signature. `410` deletes the subscription. `413` and any `3xx` are not retried.

Error code `-32015` follows the OpenAI page. The draft MCP Events specification has since moved `CallbackEndpointError` to `-32027`; that draft's `NotFound`, `ResourceExhausted` and `Unsupported` codes are not used here.

## Privacy

What the Worker stores, where and for how long. Expired rows are deleted by a Durable Object alarm that is scheduled for the earliest expiry, so deletion does not depend on new traffic:

| Data | Where | Kept |
| --- | --- | --- |
| Decoded text of your own repository files, keyed by Git SHA. This is health data. | Durable Object | 30 days after the last read (the date moves at most once a day), at most 200 MB, files over 1.5 MB are not stored |
| The last finished `get_overview` result, keyed by tree SHA. This is health data. | Durable Object | 30 days after the last read, replaced by the next one |
| Ingest idempotency key, date, receive time | Durable Object | 7 days |
| Subscription: OAuth client id, callback URL, signing secret (plain text, needed to sign), expiry | Durable Object | until expiry (at most 30 days after the last subscribe or accepted delivery), unsubscribe, or a `410` |
| Day summary waiting for the `day.exported` window, only while somebody is subscribed to that event. This is health data. | Durable Object | until the window closes (30 seconds after the last ingest, at most 5 minutes after the first), then it moves into the event body; at most 15 minutes |
| Event body of a delivery that is pending or waiting for a retry. For `workout.finished` this is the workout summary and text, which is health data; for `day.exported` it is dates and day summaries, also health data. | Durable Object | until the receiver answers `2xx`, the delivery fails for good (`413`, a `3xx`, or the third retry, about 11 minutes after the ingest), the receiver answers `410`, the subscription is removed or expires, or the delivery is 15 minutes old, whichever comes first. The 15-minute rule is applied on every ingest, subscribe and alarm, so it does not depend on the alarm alone. |
| Delivery ledger: event id, subscription id, attempt count, last status, timestamps. No body. | Durable Object | 7 days |
| Open consent forms: hash of the form handle and its cookie, client name, redirect host | Durable Object | 10 minutes |
| Rate limit records: IP address and time for failed passphrase attempts, registrations and opened consent pages; client id and time for failed callback verifications | Durable Object | 1 hour for passphrase attempts and verifications, 1 day for registrations and consent pages |
| OAuth clients, grants, hashes of tokens and codes | KV `OAUTH_KV` | access tokens 1 hour, grants 30 days, registered clients 90 days |

While exports continue, the background fill after each `/ingest` flush reads any expired day summaries again, so the 30-day rule empties the cache only when both tool calls and exports stop.

The file cache and the stored overview are wiped on the next `/mcp` request after `GITHUB_REPO`, `GITHUB_REF` or `SUBDIR` changes, and when the Worker runs in demo mode.

"Erased" means removed from the live database. Erased bodies may remain in the Durable Object's point-in-time recovery history for up to 30 days. This is unverified platform behaviour: neither the retention nor whether a body can be recovered from it was checked, and this code has no way to restore it.

What it does not store: `summary_markdown` and `files` from `/ingest`, `summary` when nobody is subscribed to `day.exported`, a workout envelope when nobody is subscribed to `workout.finished` (only its key, date and receive time are kept, for 7 days), the passphrase (only its PBKDF2 hash, as a Worker secret), tool results, and the GitHub token (it stays a Worker secret and is held in memory only). A Worker that has always run in demo mode holds no health data except summaries and event bodies on their way to a subscriber. A Worker switched to demo mode drops its cached files on the next `/mcp` request.

Where data goes:

- `api.github.com`, with your token, for `GET` requests only.
- Callback URLs that an authorized client registered. A `day.exported` subscriber receives dates and day summaries. A `workout.finished` subscriber receives the workout summary and text.
- Tool results go to whichever model the connected client uses. That hop is outside this Worker's control.
- No analytics, no telemetry, no third-party scripts. The consent page loads nothing from another origin.

Logs hold the route name, status, duration, tool name and error code. No tokens, bodies, URLs of callbacks or metric values. `wrangler.toml` does not enable Workers Logs.

To wipe:

```bash
npx wrangler delete                                            # the Worker and its Durable Object storage
npx wrangler kv namespace delete --namespace-id <id>           # OAuth clients, grants, tokens
```

To sign every client out without deleting the cache, delete the KV namespace, create a new one and deploy again. This does not stop event delivery: subscriptions live in the Durable Object and keep delivering day and workout summaries for as long as the receiver accepts them. They end 30 days after the last accepted delivery, or when the receiver answers `410`. To stop them at once, unsubscribe from the client first, or delete the Worker.

## Limits to know about

- Single owner. Everyone who knows the passphrase gets the same access.
- Sign-in limits. A passphrase attempt is counted only when it comes with a consent form that is still open and with that form's cookie; anything else is refused with `400` and not counted. Counted attempts: 5 failures per IP address per 15 minutes, 300 failures per hour from all addresses together, 500 ms delay each. Someone who keeps 300 counted failures per hour going from at least 15 addresses blocks new sign-ins for as long as they continue; existing tokens keep working.
- Registration limits. `/register` accepts a body of at most 16 KiB, a `client_name` of at most 200 characters and at most 10 redirect URIs of at most 512 characters each. It allows 10 registrations per IP address per hour, 20 per address per day and 100 per day in total; a registration that is refused does not count. `GET /authorize` opens at most 30 consent pages per IP address per hour, 60 per address per day and 500 per day in total. One address cannot use up a daily total. 5 addresses can use up the registration total and 9 the consent page total, and then no new client can register or sign in until records older than a day expire. Add a Cloudflare rate limiting rule for `/register` and `/authorize` in front of the Worker; these built-in limits only bound KV writes.
- The passphrase hash uses PBKDF2-SHA256 with 100 000 iterations. That is below current general guidance for PBKDF2. The count is kept low because of the CPU limit below and because higher counts have been reported to be refused by the production Workers runtime; Cloudflare's Web Crypto page does not state a limit, and this was not tested on a deployed Worker. To compensate, `--generate` produces a 32-character random passphrase and failed attempts are rate limited.
- Callback addresses are checked as written in the URL. A Worker cannot resolve a hostname and pin the connection to the checked address, so a hostname that resolves to a private address is not caught by this check. Requests leave from Cloudflare's network over the public internet, not from a private network of yours, and the `global_fetch_strictly_public` flag stops requests to this account's own zones from skipping the public route.
- Client ID Metadata Documents are off. Clients register through `/register`.
- The free plan allows 10 ms of CPU time per invocation. Checking the passphrase (PBKDF2) and parsing a long date range both use CPU, and neither has been measured on a deployed Worker. If Cloudflare ends an invocation for CPU time, the request fails with a Cloudflare error page; a paid plan raises the limit.
- `PUBLIC_URL` must be set and equal the origin clients connect to. A request that arrives at another origin, or any request while it is unset, gets `500` with a message naming `PUBLIC_URL` (the `/` and `/healthz` routes excepted). For `wrangler dev`, pass `--var PUBLIC_URL:http://localhost:8787`, or remove the variable: an unset `PUBLIC_URL` is accepted for `localhost` and `127.0.0.1` only.
- A secret rotation keeps one previous secret. Two rotations within 10 minutes drop the first secret early.
- `/mcp` request bodies are limited to 1 MiB, read as a stream and cut off at the limit. Tool results are limited to 40 000 characters, as in the stdio server.

## Not yet verified

- ChatGPT beyond one account. Both events reached a dot there on 2026-12-22; other plans and regions are not verified.
- A real run from an iPhone: app export, `/ingest`, GitHub commit, event, agent reading the new day. The same for a finished workout from app 1.2.0.
- Whether erased event bodies remain in Durable Object point-in-time recovery history (see Privacy).
- On a deployment: a GitHub source (the file cache, the subrequest budget, the background fill), retries and rate limits under load, and the plan limits of the account. The deploy itself, the bindings and the demo source were checked on 2026-12-14 (see the status line).
- OAuth against a real Claude client. The flow was checked with a scripted client, locally and on the deployment, and with ChatGPT on one account.
- CPU limits. The deployed Worker accepted PBKDF2 at 100 000 iterations and used 29-44 ms of CPU for it, above the free plan's 10 ms figure, with no exceeded-limit outcome in that run; which plan the account is on was not checked, so the free plan is still unconfirmed. A long tool call on real data was not measured.

## Development

```bash
(cd ../mcp && npm ci)
npm ci
npm run lint
npm run typecheck
npm test              # vitest inside workerd, 307 tests
npm run build         # wrangler deploy --dry-run, proves the bundle builds
```

The tool code is imported from `../mcp/src`, and the MCP SDK is resolved from `../mcp/node_modules`, so both installs are needed. `src/generated/demo-data.ts` is produced from the fixtures by `scripts/bundle-demo.mjs` before lint, typecheck, test and build.
