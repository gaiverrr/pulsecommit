# Webhook destination (1.0.2)

Status: draft for owner approval. Research: `export-destinations-research.md` (kept outside the repo).

## Goal

Send each export as one JSON `POST` to an HTTPS URL the user owns, so any AI agent or automation (OpenClaw, Hermes, n8n, Home Assistant, Zapier/Make, a Cloudflare Worker, a custom script) can receive it without the app running a backend.

## Payload

`Content-Type: application/json`, one request per exported day:

```json
{
  "schema_version": "1.0",
  "event_type": "daily_export",
  "date": "2026-11-23",
  "idempotency_key": "pc-2026-11-23-3f9a1c0b7e2d",
  "summary": { "...": "the summary.json object, unchanged" },
  "summary_markdown": "the summary.md text",
  "files": [ { "path": "samples/steps.json", "bytes": 1234 } ]
}
```

- `summary` is the same object as `summary.json` in GitHub exports.
- `summary_markdown` lets agent receivers use the text as a prompt directly (OpenClaw `{{payload.summary_markdown}}`, Hermes `{summary_markdown}`).
- `files` is a manifest only. Raw samples, workouts and GPX are not sent in 1.0.2 (they can exceed the 1 MB limit of agent gateways).

## Auth

One token, sent with every request. The URL may be public; without the token the receiver rejects the request.

- Default header: `Authorization: Bearer <token>`. The header name is editable (Hermes non-HMAC routes use `X-Gitlab-Token`, OpenClaw also accepts `x-openclaw-token`).
- The app can generate a random 32-byte token (base64url) with a Copy button, or the user can paste the token their receiver issued.
- Token optional: Home Assistant, Zapier and Make put the secret in the URL. If the token is empty, the screen shows a warning that anyone who knows the URL can post to it.
- URL and token live in Keychain only. History, errors and logs show the host only.
- Later (not 1.0.2): HMAC-SHA256 request signing with a timestamp, one scheme (Standard Webhooks or Hermes V2).

## Transport

- HTTPS only, publicly trusted certificate, no ATS exception keys. `http://`, URLs with user-info and LAN-only setups are rejected by validation.
- Redirects are refused (they would send data and the token to another host).
- `EphemeralAPISession`, 30 s timeout.
- Headers: `Content-Type`, `User-Agent: PulseCommit/<version>`, `Idempotency-Key` and `X-Request-ID` (same value), then the token header. The token header cannot override reserved headers.
- Success is any 2xx. Retries (3 attempts, 1 s then 2 s backoff) on transport errors, 408, 429 and 5xx, honouring `Retry-After` up to 5 s per retry, so one day's retry waits total at most 10 s and fit the App Intents background budget. Other 4xx fail immediately with the status code.
- Multi-day runs are paced (about one request every 2 s) to stay under typical 30 requests/minute limits.
- Idempotency key: `pc-<date>-<first 12 hex of SHA-256(summary.json)>`. Stable across retries within one run; a user re-run creates a new key. Receivers that want one record per day should upsert on `date`.

## Consent

- New identity `.webhook(scheme:host:port:path:)`. Changing any part requires fresh consent; rotating the token does not.
- Consent text (passes `scripts/verify-tone.sh`):

  > Pulse Commit will send the Health categories you selected to **hooks.example.com** over HTTPS each time you export to this destination.
  >
  > Pulse Commit does not run this server. Whoever operates it can read, keep and share what it receives. Pulse Commit cannot delete data after it is sent.
  >
  > If this address belongs to an AI agent or an automation service, that service will process your Health data.

- "Send test" posts a synthetic body with no Health data (`event_type: "test"`) and needs no Health consent.
- `authorizePayload` rechecks consent right before each request, as the Telegram sink does.

## Shortcuts

`DestinationOption` raw values are stored in users' saved shortcuts, so `both`, `githubOnly` and `telegramOnly` keep their identifiers and meaning: `both` stays GitHub + Telegram and never starts sending to a webhook. New cases: `webhookOnly` and `allEnabled` (every configured, consented destination).

## Code

HealthCore (URLProtocol-stub tests, test-first):
- `Sinks/Webhook/WebhookSink.swift` (`id = "webhook"`), `WebhookPayload` encoder, `WebhookConfiguration` (validates the URL, header name and token; rejects local network hosts), `WebhookSinkError: LocalizedError` (status codes only, never URL path or token).

App:
- Destinations → Webhook screen: URL, token (Generate / Paste / Copy), header name, Send test, last result.
- `HealthExportDestinationKind.webhook`, consent identity, `AppContainer` wiring, Keychain storage, History row with host and status.

Tests to write first:
- `summary` round-trips to the same JSON value as `summary.json`; key is stable across attempts and changes with `summary.json`.
- 200/202/204 succeed; 401/404/413 fail without retry; 429 with `Retry-After` and 503 retry, then succeed.
- 302 is refused and the second host is never contacted.
- Token header is sent; reserved headers cannot be overridden.
- Validator rejects `http://`, user-info URLs and bad header names.
- Error descriptions never contain the token or URL path.
- `authorizePayload == false` sends nothing; `both` never includes the webhook.

## Finished workout event (1.2.0)

When a workout is saved to Apple Health, the webhook can receive one extra `POST`, so an agent can react the same day without waiting for the daily export. A workout without heart rate of its own waits for Watch samples until 10 minutes after its end, or until the app next runs after that (see `docs/operations/workout-export-details.md`). The observer, background delivery and reconciliation are the ones the Telegram workout message already uses.

```json
{
  "schema_version": "1.0",
  "event_type": "workout",
  "date": "2026-11-23",
  "idempotency_key": "pc-workout-666ff6ccaa5b",
  "workout": {
    "type": "outdoor_run",
    "start_date": "2026-11-23T17:30:00Z",
    "end_date": "2026-11-23T18:05:00Z",
    "timezone": "Europe/Lisbon",
    "duration_minutes": 31,
    "duration_seconds": 1845.4,
    "elapsed_seconds": 2100,
    "moving_seconds": 1700,
    "distance_km": 5.01,
    "distance_meters": 5010,
    "average_pace_seconds_per_km": 368.343313,
    "active_energy_kcal": 412.4,
    "avg_hr": 151.2,
    "max_hr": 174.7,
    "heart_rate_method": "workout_statistics",
    "recorded_intervals": [
      { "kind": "lap", "start_date": "2026-11-23T17:30:00Z", "end_date": "2026-11-23T17:35:00Z", "duration_seconds": 300 }
    ]
  },
  "workout_text": "🏁 Workout finished\nOutdoor Run\nTime (Europe/Lisbon): 2026-11-23 17:30–2026-11-23 18:05\n..."
}
```

Envelope:

- `date` is the local day of the workout end in the iPhone's timezone at send time.
- `idempotency_key` is `pc-workout-` plus the first 12 hex characters of SHA-256 over the workout id, the uppercase UUID string that `summary.json` carries as `workouts[].id`. It is the same on every attempt, every retry and after a new consent, and equals the `Idempotency-Key` and `X-Request-ID` headers. A receiver that also gets daily exports can compute it from `workouts[].id` to join the two. The workout id itself is not in the event.
- Join on `idempotency_key`, not on `date`: the daily export files a workout under the day it started, this event carries the day it ended, and the zone is the iPhone's at send time. A later daily export contains the same workout with more fields.
- No `summary`, `summary_markdown` or `files`.

`workout` has the field set of the instant Telegram message (`workout-text-v1`) and uses the `summary.json` workout key names and values:

| Key | Sent | Meaning |
|---|---|---|
| `type` | always | One of the `summary.json` workout types, for example `outdoor_run`, `indoor_cycling`, `traditional_strength_training`, `other`. |
| `start_date`, `end_date` | always | ISO 8601, UTC, whole seconds, `Z`. |
| `timezone` | always | IANA identifier of the iPhone at send time, the zone `workout_text` prints. Not where the workout took place. The one key that `summary.json` workouts do not have. |
| `duration_minutes` | always | Integer, the recorded duration rounded to the nearest minute. |
| `duration_seconds` | when recorded | The duration Health stores for the workout, pauses excluded. |
| `elapsed_seconds` | when available | `end_date` minus `start_date`, pauses included. |
| `moving_seconds` | when the workout has pause events | Time between pause and resume events removed from the elapsed time. |
| `distance_km`, `distance_meters` | when recorded | Kilometres and metres. |
| `average_pace_seconds_per_km` | runs, walks and hikes with distance | Seconds per kilometre. |
| `average_speed_kph` | cycling with distance | Kilometres per hour. |
| `active_energy_kcal` | when recorded | Kilocalories. |
| `avg_hr`, `max_hr` | when available | Beats per minute, not rounded (the text rounds). |
| `heart_rate_method` | with `avg_hr` or `max_hr` | `workout_statistics`, or `samples_in_window` when the values come from heart-rate readings recorded during the workout. |
| `recorded_intervals` | when the workout has laps or segments | Array of `{ kind, start_date, end_date, duration_seconds }`, `kind` is `lap` or `segment`. All of them are sent; there is no upper bound, and a pool swim or an interval session can have several hundred. |

Not sent: `id`, `source_name`, `source_bundle_id`, `effort_score`, `effort_score_kind`, `heart_rate_recovery_one_minute_bpm`, `heart_rate_zones`, `heart_rate_sample_count`, `moving_time_method`, `has_route`, routes and raw samples. Non-finite numbers are omitted.

`workout_text` is display text: the Telegram message without MarkdownV2 markup or escaping, with the fixed first line "🏁 Workout finished". Do not parse it; use `workout`. Its "N more laps omitted" line refers to the text only: the text lists the first four, `recorded_intervals` carries all.

Consent and toggle:

- Off by default. The Webhook screen has a "Send finished workouts" toggle with its own consent sheet, payload version `workout-event-v1`, stored separately from the daily export consent and from the Telegram workout consent.
- The consent is bound to the same identity as the daily one (scheme, host, port, path and query). Changing the URL, removing the webhook, turning the Webhook destination off, adding or removing the Workouts category, or Reset all data turns it off until confirmed again. Rotating the token or the header name does not. Other category changes do not.
- Turning the toggle on needs a saved URL, the Webhook destination on, the Workouts category on and a current daily export consent for that URL. The daily consent is checked when the toggle is turned on, not on every send.
- D4 of the 1.1 export spec applies as written: a change of a category other than Workouts resets the daily export consent and leaves this toggle on, so workout events keep going while the daily export waits for its consent to be reviewed.
- Right before each request the app checks again that the toggle, the consent record and the endpoint identity are unchanged.
- An invalid URL edit left on the screen pauses delivery without revoking the consent.

Transport:

- Same headers, token, HTTPS and redirect rules as the daily request. The request timeout is 10 s, not 30 s, and the whole background pass is cancelled after 15 s.
- Inside one pass: up to 3 attempts with 1 s then 2 s backoff on a timeout, a lost connection, 408, 429 and 5xx, `Retry-After` up to 5 s. A failure before any connection (offline, DNS, connect, TLS) ends the pass for that workout at once. Other 4xx and redirects are not retried in the pass.
- When the pass is cancelled between attempts, the result is the last definite answer, or "not sent" if no attempt was made. The first timeout or lost connection of a pass decides the result even if a later attempt fails for another reason.
- One delivery per workout per consent activation. The attempt record lives in its own file (`AutomaticWorkout/attempts-webhook-v1.json`), next to the Telegram one, so Telegram and webhook deliveries do not see or block each other. The two reconcile concurrently, and the HealthKit completion handler is called after both passes end or at the 17 s deadline.
- A record is keyed by the workout. With a new consent (toggle off and on, or URL A changed to URL B) only workouts that end after the new opt-in are sent; a workout that was still pending for the earlier consent is not carried over.
- Only workouts that end after the opt-in are sent, and only within 72 hours of ending.

Outcome of a pass, and what the next pass does (passes run when Health wakes the app for a new workout, when the app becomes active or the iPhone is unlocked while the app is running, and on heart-rate updates and a timer while a workout waits for heart rate; an interrupted pass is retried after 1, 2, 4, 8 and 16 minutes while the app is running):

| Result | Next try | Counts towards 3 attempts |
|---|---|---|
| 2xx | none, delivered (the HTTP status is stored) | - |
| Offline, DNS, connect or TLS failure; not sent before the pass ended | after 5 minutes | no |
| 408, 429 or 5xx as the last answer | after 15 minutes | no |
| Timeout, lost connection, pass cancelled with the request in flight | after 5 minutes | yes |
| Redirect or another 4xx | after 15 minutes | yes |
| Consent or endpoint found changed by the sender before the request | next pass | no |
| Configuration changed or iPhone locked between the claim and the hand-off to the sender | next pass | yes (shared with Telegram, as in 1.1.0) |

- After 3 counted attempts the workout is not sent and the card says so. A workout that ended more than 72 hours ago is not sent either, and the card says that too.
- The webhook does not use "delivery unknown" for timeouts: the idempotency key makes a resend safe for a receiver that deduplicates. Telegram keeps its rule (an uncertain result is never resent automatically). "Delivery unknown" remains for a webhook request only when the app was stopped while the request was in flight; the Webhook screen then offers a manual retry with a duplicate warning. An acknowledged manual retry is allowed even at the attempt limit.

Receiver notes:

- Receivers must ignore an `event_type` they do not know and answer 2xx. New event types can appear in later versions with `schema_version` "1.0".
- Answer within 10 s and process after answering. A slower answer times out, the same request is sent again in the same pass and again on later passes, up to 3 counted attempts.
- Deduplicate on `idempotency_key`. An event can arrive more than once, up to 72 hours late, out of order, or never.
- The body is not byte-stable across attempts of one key: `date`, `timezone` and the text follow the iPhone zone at send time, and heart-rate values can appear on a later attempt. The first accepted body wins.
- Nothing is sent when a workout is deleted or edited in Health.
- Agent templates that read `summary_markdown` get nothing from this event; use `workout_text`.

## Reference receiver and App Review endpoint

A small open-source Cloudflare Worker in a separate repository (not `pulsecommit-web`), https://github.com/gaiverrr/pulsecommit-webhook-receiver. Its `review` environment is the App Review endpoint:
- checks the token, validates that the body is the envelope above, returns `200 {"ok": true, "bytes": N}` and discards the body;
- from 1.2.0 it has to accept `event_type: "workout"` and answer 2xx to unknown event types (release gate; the change is in the receiver repository);
- no storage and no logging of bodies or headers (Workers Logs and Logpush off for this Worker);
- the review token is a Worker secret, never in Git; it goes to App Review notes only;
- the same code is published as the "minimal receiver" recipe, with optional variants that store to R2 or forward to an agent.
- an `inbox` environment of the same code keeps the latest 50 requests in KV for 7 days for development testing; it is never the App Review endpoint.

The App Review note says the developer runs a test endpoint that accepts and immediately discards requests, so the "developer receives no data" claim stays true. Deploy only after owner approval.

## Copy that changes with 1.0.2 (not before)

The live 1.0 and 1.0.1 contact only `api.github.com`, `github.com` and `api.telegram.org`, so this copy changes in the same release, not earlier. New wording: "those three hosts, plus the webhook URL you enter; never a server of ours".

- App repo: `AGENTS.md` (host line and the "Out of scope" line that lists webhook sinks), `CONTRIBUTING.md`, `README.md`, `docs/legal/privacy-policy.md`, `docs/store/listing.md`, `PulseCommit/UI/Settings/PrivacyView.swift`, `LegalDocsTests`, `StoreListingTests`.
- Site: `index.html`, `privacy/index.html`, `test/pages.test.js`.
- Launch drafts (Show HN, Reddit).

Owner decision: the anti-positioning line "If you don't have a GitHub account or a Telegram bot, this isn't for you" needs new wording once a webhook exists.

## Release 1.0.2

- App name: Pulse Commit: Health Export.
- Webhook destination (this spec).
- AI-agent positioning on the site, README and listing, naming OpenClaw and Hermes only after a live end-to-end test with each.

## Out of scope for 1.0.2

HMAC signing, ZIP or multipart bodies, several webhooks, LAN or plain HTTP, receiver presets inside the app.
