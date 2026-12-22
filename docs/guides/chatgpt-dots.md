# ChatGPT dots

Status: on 2026-12-22 a `day.exported` event with dates only reached a dot from a private plugin. Day summaries and `workout.finished` have not been tested with a real ChatGPT client yet.

A dot is an event-triggered task in ChatGPT. This guide sets one up so that each finished workout reaches ChatGPT a moment after Apple Health saves it. The path is: Pulse Commit app, your own relay in [`mcp-remote/`](../../mcp-remote/README.md) on Cloudflare, ChatGPT. The relay passes the workout on as a signed `workout.finished` event.

Needs Pulse Commit 1.2.0 or later, a Cloudflare account and a ChatGPT plan that offers custom plugins and MCP Events. Which plans and regions offer them is not verified.

## 1. Deploy the relay

Follow [Deploy](../../mcp-remote/README.md#deploy) in the relay README. You end with a Worker at `https://<your-host>`. Check it:

```bash
curl https://<your-host>/healthz                 # ok
```

## 2. Set the secrets

Two secrets are needed for this guide. Names are exact:

- `OWNER_PASSPHRASE_HASH`: the hash of the passphrase you type on the ChatGPT sign-in page.
- `INGEST_TOKEN`: the token the app sends to `/ingest`. Unset, `/ingest` answers `401` to every request.

```bash
cd mcp-remote
node scripts/hash-passphrase.mjs --generate | npx wrangler secret put OWNER_PASSPHRASE_HASH
node scripts/ingest-token.mjs | tee /dev/stderr | npx wrangler secret put INGEST_TOKEN
```

The first command prints the passphrase once. Save it. The second prints the ingest token once. Copy it for the next step. `GITHUB_REPO` and `GITHUB_TOKEN` are optional here: they only give the six read tools a GitHub export to read.

## 3. Point the app at the relay

In Pulse Commit: Destinations, Webhook.

- Endpoint URL: `https://<your-host>/ingest`
- Header name: `Authorization`
- Token: the value `ingest-token.mjs` printed

Turn the Webhook destination on and confirm the export consent. Press "Send test (no Health data)". The relay answers `200` and does nothing else.

## 4. Send finished workouts

Turn on "Send finished workouts" in the same screen and confirm its consent sheet. It needs a saved URL, the Webhook destination on, the Workouts category on and a current export consent for that URL. It is off by default. Changing the URL, or adding or removing the Workouts category, turns it off until you confirm again. Only workouts that end after you turn it on are sent.

## 5. Create the plugin in ChatGPT

Create a plugin whose MCP server URL is `https://<your-host>/mcp`. The first connection opens the relay's consent page. Type the owner passphrase from step 2. The plugin page should list six tools and two events, `day.exported` and `workout.finished`.

## 6. Create the dot and subscribe

Give the dot an instruction that names the event. To receive every workout:

```
Subscribe to workout.finished.
```

To receive only some types, pass `workout_types`, using the workout type names from `summary.json`:

```
Subscribe to workout.finished with workout_types ["outdoor_run"].
```

Unknown type names are refused with `-32602`. An absent or empty `workout_types` means all types. The same set in any order is one subscription. `day.exported` takes no arguments.

Example instruction for the dot, run once per workout:

```
Watch for workout.finished. When one arrives, work from the event data only. Give me three lines: type, duration and distance, then average and max heart rate, then one thing that differs from a typical session of that type. If a value is missing, say it was not recorded. Do not give medical advice.
```

To get the numbers of each exported day as well, subscribe to `day.exported`:

```
Subscribe to day.exported. When one arrives, work from summaries in the event data only. Give me steps, sleep and resting heart rate for each day. If a value is missing, say it was not recorded. Do not give medical advice.
```

## 7. Send a test

Record or save a short workout in Apple Health, or finish one on the Watch. The app sends the event when Health wakes it for the new workout, so it can take a while. Check the dot for the run.

## What to know

- Events are handled asynchronously. They may be batched or arrive out of order. Use `workout.start_date` and `end_date`, not arrival order.
- The workout event arrives before the daily export of that day.
- The event `date` is the local day the workout ended, in the iPhone's timezone at send time. A workout that crosses midnight can have a different date in the daily export, which files it under the day it started.
- The event carries the whole workout summary: type, times, duration, distance, energy and heart rate where recorded. Tell the dot to work from the event data.
- The six read tools read the GitHub export only. They show the workout after the next daily export lands there.
- The workout summary, and the day summary if you subscribe to `day.exported`, reach OpenAI. That is a new recipient of Health data. Read OpenAI's terms for the plan you use before you turn this on.
- The relay keeps a workout body only while its delivery is pending, at most 15 minutes. A day summary waits up to 5 minutes for its event, then the same 15-minute limit applies. It stores neither after that.

## When something does not arrive

- `/ingest` answers `401`: the token in the app does not match `INGEST_TOKEN`.
- Send test works but no workout event: check that "Send finished workouts" is still on after any URL or category change.
- No subscriber: the relay answers the app `200` and delivers nothing. Subscribe first.
- A subscription ends 30 days after the last event ChatGPT accepted. Ask the dot to subscribe again if that happens.
