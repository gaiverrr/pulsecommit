# Connect Pulse Commit to a ChatGPT dot

Status: on 2026-12-22 `day.exported` with numbers and `workout.finished` reached a dot on one ChatGPT account. Other plans and regions are not verified.

A [dot](https://learn.chatgpt.com/docs/dots) is an agent in ChatGPT that can act when an event arrives. With this guide you get:

- one reply for each finished workout, for example type, duration, distance and heart rate
- one summary in the evening, after the app exports your day

```
Pulse Commit app --/ingest--> your relay on Cloudflare --signed event--> your dot
                              your relay <--/mcp, sign-in-- ChatGPT
```

The relay is a Cloudflare Worker from this repository, [`mcp-remote/`](../../mcp-remote/README.md). You deploy it to your own account. We do not host one.

Your workout and day summaries reach OpenAI in this setup. Read [Privacy](#privacy) before you start.

## What you need

- An iPhone with Pulse Commit 1.2.0 or later. Earlier versions cannot send finished workouts to a webhook.
- A Cloudflare account. The Worker uses KV and a Durable Object. Whether the free plan's CPU limit is enough is [not confirmed](../../mcp-remote/README.md#not-yet-verified).
- A ChatGPT account with dots and custom MCP servers. OpenAI lists plans and regions under [Access](https://learn.chatgpt.com/docs/dots#access); we have checked one account only.
- A computer with Git, Node 22 or newer, `curl` and `openssl`. The commands are for a macOS or Linux shell.

You do not need a GitHub export. The events carry the numbers themselves.

Two addresses and two secrets are easy to mix up:

| Value | Where it goes |
|---|---|
| `https://<your-host>/ingest` | Pulse Commit, Endpoint URL |
| `https://<your-host>/mcp` | ChatGPT, the MCP server URL |
| Ingest token | Pulse Commit, Token |
| Owner passphrase | The relay's sign-in page, opened from ChatGPT |

## 1. Deploy the relay

```bash
git clone https://github.com/gaiverrr/pulsecommit.git
cd pulsecommit/mcp && npm ci
cd ../mcp-remote && npm ci

npx wrangler login
npx wrangler kv namespace create OAUTH_KV
```

The last command prints an `id`. In `mcp-remote/wrangler.toml`, replace `REPLACE_WITH_KV_NAMESPACE_ID` with it. Then deploy:

```bash
npx wrangler deploy
```

If your account has no `workers.dev` subdomain yet, Wrangler offers to register one. The deploy prints the Worker's address, `https://pulsecommit-mcp.<your-subdomain>.workers.dev`. Put that address in `wrangler.toml` as `PUBLIC_URL`, with no path, and deploy again:

```bash
npx wrangler deploy
```

Check, with your own host name:

```bash
HOST=pulsecommit-mcp.<your-subdomain>.workers.dev
curl https://$HOST/healthz
curl -i https://$HOST/mcp
```

The first prints `ok`. The second must answer `401` with a `WWW-Authenticate` header. A `500` that mentions `PUBLIC_URL` means the address in `wrangler.toml` is not the one you called. `/healthz` does not check this.

## 2. Set the two secrets

Run these in `mcp-remote`, one at a time:

```bash
node scripts/hash-passphrase.mjs --generate | npx wrangler secret put OWNER_PASSPHRASE_HASH
```

This prints the owner passphrase once. Save it in a password manager. Only its hash goes to Cloudflare.

```bash
node scripts/ingest-token.mjs | tee /dev/stderr | npx wrangler secret put INGEST_TOKEN
```

This prints the ingest token once. Save it too, somewhere you can open on the iPhone.

Check, in the same terminal as step 1. Run this line alone, paste the token and press Return. The terminal shows nothing while you paste:

```bash
read -rs INGEST_TOKEN
```

Then:

```bash
curl -X POST https://$HOST/ingest \
  -H "Authorization: Bearer $INGEST_TOKEN" \
  -d '{"schema_version":"1.0","event_type":"test"}'
```

The answer is `{"ok":true,"test":true}`. `{"error":"unauthorized"}` means the token is not the one you stored.

## 3. Connect the app

In Pulse Commit, open Destinations, then Webhook.

1. Endpoint URL: `https://<your-host>/ingest`. The path is `/ingest`, not `/mcp`.
2. HEADER: leave `Authorization`.
3. TOKEN: copy the ingest token on the iPhone and tap "Paste token". Paste the bare token. The app adds `Bearer ` itself and shows "Sent as Authorization: Bearer <token>". Do not use "Generate token": the relay does not know that one.
4. Tap "Send test (no Health data)".

Check: the line under the button reads `> last test: <your-host> · HTTP 200`. With `/ingest` at the end of the URL, this proves the address and the token. Look at the URL again: without a path you also get `HTTP 200`, from the relay's front page, and nothing works later. The test does not prove that a dot is subscribed either.

5. Tap Continue, read the consent sheet and tap "Allow this export destination".

Check: Export consent on the same screen reads CURRENT, and Webhook in Destinations is on and reads CONNECTED.

## 4. Turn on finished workouts

Further down the Webhook screen, turn on "Send finished workouts" and tap "Allow finished workout requests". It needs the Workouts category on.

Check: the status reads `ON · waiting for a finished workout`.

The app sends only workouts that end after this moment. This setting turns off, until you allow it again, when you change the URL, turn off Webhook in Destinations, or turn the Workouts category on or off.

## 5. Add the relay to ChatGPT

OpenAI describes the screens in [Add custom MCP server](https://developers.openai.com/api/docs/guides/custom-mcp-server). In short: on the web, open [chatgpt.com/plugins](https://chatgpt.com/plugins), select the plus button, then "Add custom MCP server". We saw that option on one account. The other names in this step come from OpenAI's page, and yours may differ by plan, region or workspace.

1. Name: `Pulse Commit`. The instructions in step 6 use this name.
2. Server URL: `https://<your-host>/mcp`. The path is `/mcp`, not `/ingest`.
3. Authentication: OAuth. You have no client ID or secret to enter; ChatGPT registers itself with the relay.
4. Create the plugin and connect it. Your relay opens a page headed "Allow ... to read your Pulse Commit export?". Type the owner passphrase and select Allow.

Check: the plugin's page lists six tools (`get_overview`, `get_day`, `get_daily_metrics`, `list_workouts`, `get_workout`, `get_samples`) and two events (`day.exported`, `workout.finished`). OpenAI's [MCP Events page](https://developers.openai.com/plugins/build/mcp-events#test-in-chatgpt) shows how that looks.

## 6. Subscribe the dot

If you have no dot, [create one](https://learn.chatgpt.com/docs/dots/getting-started#create-your-dot). Make sure it can use the plugin.

To see the subscription arrive, keep the relay's log open in a second terminal, in `mcp-remote`:

```bash
npx wrangler tail
```

Paste this to the dot for the workout reply:

```
Subscribe to workout.finished from the Pulse Commit plugin, once, with no filters. If you are already subscribed, do not subscribe again; tell me instead.

When a workout.finished event arrives, work from the event data only and do not call the plugin's tools. Reply in three lines:
1. type, duration and distance
2. average and maximum heart rate
3. pace or speed, and active energy

A missing value was not recorded. Say "not recorded"; never report it as zero. Do not give medical advice.
```

And this for the evening summary:

```
Subscribe to day.exported from the Pulse Commit plugin, once. If you are already subscribed, do not subscribe again; tell me instead.

When a day.exported event arrives, work from summaries in the event data only and do not call the plugin's tools. For each day give me steps, sleep, resting heart rate and workouts.

A missing value was not recorded. Say "not recorded"; never report it as zero. Do not give medical advice.
```

Check: the log shows `event=subscribe result=created` once for each event. `result=callback_error` means ChatGPT's address did not confirm the subscription; ask the dot to try again.

To hear about some workout types only, replace "with no filters" with, for example, `with workout_types ["outdoor_run", "indoor_run"]`. The names are the `type` values in `summary.json`. The relay refuses a name it does not know. `day.exported` has no filters.

## 7. Test the whole path

Subscribe first. The relay does not keep a workout for a subscriber who comes later.

Send a made-up run from the terminal of step 2. It has no heart rate on purpose:

```bash
curl -X POST https://$HOST/ingest \
  -H "Authorization: Bearer $INGEST_TOKEN" \
  -d '{
    "schema_version": "1.0",
    "event_type": "workout",
    "date": "2026-01-15",
    "idempotency_key": "pc-workout-'$(openssl rand -hex 6)'",
    "workout": {
      "type": "outdoor_run",
      "start_date": "2026-01-15T17:00:00Z",
      "end_date": "2026-01-15T17:30:00Z",
      "duration_minutes": 30,
      "distance_km": 5
    },
    "workout_text": "Synthetic test run"
  }'
```

Check three things:

- The answer is `{"ok":true,"duplicate":false}`. You get the same answer without a subscriber, so read the log too.
- The log shows `event=workout subscriptions=1 result=ok`, then `event=delivery attempt=1 result=delivered`. `subscriptions=0` means the dot is not subscribed, or its filter leaves out `outdoor_run`. `subscriptions=2` means it will answer twice.
- The dot replies once, with 30 minutes, 5 km and heart rate "not recorded".

Now the day. In the app, choose today on Home and tap Export Now. This also sends the day to your other enabled destinations. The relay waits until 30 seconds pass without another day, at most 5 minutes, then logs `event=flush days=1 subscriptions=1` and sends one event.

Last, finish a real workout on the Watch, or save one in Apple Health. The app sends it when iOS wakes the app, so the time varies. If the heart rate has not reached the iPhone yet, the app waits for it, up to 10 minutes after the workout ends (1.2.0). The Webhook screen then shows "Last delivered" with the time.

## 8. Schedule the evening export

A `day.exported` event exists only after the app exports a day. To do that every evening, make a Time of Day automation in Apple's Shortcuts app with the Pulse Commit action Export Health Data:

- Window: "Today (in progress)". The default, "Last 1 day", is yesterday.
- Destinations: "Webhook only" or "All configured destinations". The default, "Both", means GitHub and Telegram and skips the webhook.

Check: run the automation once by hand. The relay log shows a new `event=flush` line. When the iPhone is locked, the automation may not run or finish; unlock it, open Pulse Commit and try again.

Every export sends its own event, so exporting the same day at 21:00 and again the next morning gives two summaries.

## The read tools and demo data

The dot does not need the six tools for these replies. What they return depends on the relay's settings:

- `GITHUB_REPO` and `GITHUB_TOKEN` both unset: 13 synthetic demo days that belong to no one. `get_overview` says `"source": "demo"`.
- Only one of them set: `/mcp` answers `500 github_source_incomplete`.
- Both set: your GitHub export. See [Data source](../../mcp-remote/README.md#data-source). A workout shows up there only after a daily export commits it.

If the dot reports numbers you do not recognise, it probably read the demo days. The events always carry what the app sent.

## Privacy

- Your workout summaries, and your day summaries if you subscribe to `day.exported`, reach OpenAI. That is a new recipient of your Health data. Read OpenAI's terms for your plan before you turn this on. Pulse Commit cannot delete data after it is sent.
- A workout event has type, times, duration, distance, energy, pace or speed, heart rate and laps, where recorded. It has no route or GPS. A day event has the day's `summary.json` for the categories you export.
- The relay runs on your Cloudflare account. It holds a workout body only while its delivery is pending, at most 15 minutes. A day summary waits up to 5 minutes for its event, then the same 15-minute limit applies to the event. Cloudflare's recovery history may keep erased data longer; that is [not verified](../../mcp-remote/README.md#privacy).
- If you connect a GitHub export, the relay also caches files from it, for 30 days after the last read.
- The relay's log has no tokens and no Health values.

To stop workouts, turn off "Send finished workouts". To stop everything, turn off Webhook in Destinations. Then ask the dot to unsubscribe and remove the plugin in ChatGPT. `npx wrangler delete` removes the relay and its stored state; the KV namespace is [deleted separately](../../mcp-remote/README.md#privacy).

## When something does not work

| What you see | Cause and fix |
|---|---|
| Send test says "Endpoint returned HTTP 401. Check the token." | The token does not match `INGEST_TOKEN`, HEADER is not `Authorization`, or the URL ends in `/mcp`. Fix the URL first, then paste the token again, or make a new one with the second command in step 2 |
| "The token can only contain visible ASCII characters" | The pasted text has a space, often because it starts with `Bearer `. Paste the token alone |
| Send test says "HTTP 404. Check the URL." | The path is wrong. It must be exactly `/ingest`, with no slash after it |
| Send test is fine, but exports and workouts never appear in the relay log | The Endpoint URL has no path. Add `/ingest`, tap Continue, allow the export again and turn "Send finished workouts" back on |
| Send test says HTTP 500 | `PUBLIC_URL` is not the address you call. Fix it in `wrangler.toml` and deploy again |
| ChatGPT cannot connect to the server | The URL must end in `/mcp`. Run the `curl -i` check from step 1 |
| The sign-in page says "Not configured" | `OWNER_PASSPHRASE_HASH` is not set or is damaged. Repeat step 2 |
| "Too many attempts" on the sign-in page | Five wrong passphrases in 15 minutes. Wait 15 minutes |
| Send test is fine, the dot says nothing | Send test never reaches the dot. Do step 7 and read `subscriptions=` in the log |
| `subscriptions=1` and `result=delivered`, no reply | ChatGPT accepted the event. Open the dot and check its instructions and activity there |
| Test run arrives, real workouts do not | "Send finished workouts" may have turned off after a change to the URL, the Webhook destination or the Workouts category. Read the status under it. The app gives up on a workout after 3 refused or unanswered attempts, or 72 hours after it ended |
| Two replies per workout | There are two subscriptions to `workout.finished`, for example one with a filter and one without, or one from a second plugin. Ask the dot to unsubscribe from all of them and subscribe once |
| Two summaries for one day | The day was exported twice, or there are two subscriptions to `day.exported` |
| No evening summary | Check the automation's Destinations setting (step 8), then look at the run in History |
| Zeros where there was no measurement | Paste the instruction from step 6 again. A missing value means not recorded |
| It worked, then stopped after a quiet month | A subscription ends 30 days after the last event ChatGPT accepted. Subscribe again |

## Good to know

- Events can come late, in batches or out of order. `workout.start_date` and `workout.end_date` say when the workout was.
- The workout event comes before the daily export of that day. Its `date` is the local day the workout ended; the daily export files a workout under the day it started.
- Limits, retries and event formats are in the [relay README](../../mcp-remote/README.md#mcp-events-behaviour).
