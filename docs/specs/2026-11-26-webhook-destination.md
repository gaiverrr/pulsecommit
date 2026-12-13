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

When a workout is saved to Apple Health, the webhook can receive one extra `POST`, so an agent reacts right away and not once a day. The observer, background delivery and reconciliation are the ones the Telegram workout message already uses.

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
    "duration_minutes": 30,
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

- `date` is the local day of the workout end in the iPhone's timezone at send time.
- `idempotency_key` is `pc-workout-` plus the first 12 hex characters of SHA-256 over the workout id, the uppercase UUID string that `summary.json` carries as `workouts[].id`. It is the same on every attempt and every retry, and a receiver that also gets daily exports can compute it from `workouts[].id` to join the two. The workout id itself is not in the event.
- `workout` has the field set of the instant Telegram message (`workout-text-v1`) and uses the `summary.json` workout key names and values: `type`, `start_date`, `end_date`, `duration_minutes` always; `duration_seconds`, `elapsed_seconds`, `moving_seconds`, `distance_km`, `distance_meters`, `average_pace_seconds_per_km` or `average_speed_kph`, `active_energy_kcal`, `avg_hr`, `max_hr`, `heart_rate_method` and `recorded_intervals` when available. `timezone` is the one key that `summary.json` workouts do not have; it is the zone the text uses. Not sent: `id`, `source_name`, `source_bundle_id`, `effort_score`, `effort_score_kind`, `heart_rate_recovery_one_minute_bpm`, `heart_rate_zones`, `heart_rate_sample_count`, `moving_time_method`, `has_route`, routes and raw samples. All recorded laps and segments are in `recorded_intervals`; the text lists the first four.
- `workout_text` is the Telegram message without MarkdownV2 markup or escaping.
- No `summary`, `summary_markdown` or `files`.

Consent and toggle:

- Off by default. The Webhook screen has a "Send finished workouts" toggle with its own consent sheet, payload version `workout-event-v1`, stored separately from the daily export consent and from the Telegram workout consent.
- The consent is bound to the same identity as the daily one (scheme, host, port, path and query). Changing the URL, removing the webhook, turning the Webhook destination off, adding or removing the Workouts category, or Reset all data turns it off until confirmed again. Rotating the token or the header name does not. Other category changes do not.
- The toggle needs the webhook to be set up (daily consent given once, destination on) and Workouts enabled.
- Right before each request the app checks again that the toggle, the consent record and the endpoint identity are unchanged.

Transport:

- Same headers, token, HTTPS and redirect rules as the daily request, same retry rule (3 attempts, 1 s then 2 s backoff, on transport errors, 408, 429 and 5xx, `Retry-After` up to 5 s). The request timeout is 10 s, not 30 s, and the whole background pass is cancelled after 15 s, so retries end when the pass ends.
- One delivery per workout per consent activation. The attempt record lives in its own file (`AutomaticWorkout/attempts-webhook-v1.json`), next to the Telegram one, so Telegram and webhook deliveries do not see or block each other. The two reconcile concurrently.
- Outcome mapping: 2xx is delivered (the HTTP status is stored). An HTTP error answer or a refused redirect is a known rejection, tried again after 15 minutes. A failure before any connection (offline, DNS, connect, TLS) is tried again after 5 minutes. Both count towards 3 attempts per workout. A timeout, a lost connection or a cancelled pass is "delivery unknown": no automatic resend, and the Webhook screen offers a manual retry that warns about a duplicate.
- Workouts saved in the last 72 hours after the opt-in time are checked, as for Telegram.

Receiver notes:

- Receivers must ignore an `event_type` they do not know and answer 2xx. New event types can appear in later versions with `schema_version` "1.0".
- Deduplicate workout events on `idempotency_key`. The daily export for the same day still contains the workout, with more fields.
- Agent templates that read `summary_markdown` get nothing from this event; use `workout_text`.

## Reference receiver and App Review endpoint

A small open-source Cloudflare Worker in a separate repository (not `pulsecommit-web`), https://github.com/gaiverrr/pulsecommit-webhook-receiver. Its `review` environment is the App Review endpoint:
- checks the token, validates that the body is the envelope above, returns `200 {"ok": true, "bytes": N}` and discards the body;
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
