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

## Two ways to set it up

- [With an AI agent](#set-it-up-with-an-ai-agent): you paste three prompts and do the steps on the iPhone and in ChatGPT yourself.
- By hand: skip the next section and start at [step 1](#1-deploy-the-relay).

Both end with the same relay.

## Set it up with an AI agent

You need a Mac or Linux computer, a coding agent that can run commands on it, such as Claude Code or Codex, and a Cloudflare account. You do not install the Cloudflare command line tool yourself: it comes with the relay's code. Let the agent ask before it runs commands, and read them.

A coding agent deployed our own relay with the commands from this guide. We have not run these prompts from start to finish on a new Cloudflare account.

### Prompt 1: Cloudflare

Paste this to the coding agent:

~~~~text
Set up the Pulse Commit relay on my own Cloudflare account. The guide is docs/guides/chatgpt-dots.md in https://github.com/gaiverrr/pulsecommit. Do its steps 1 and 2 only, with the changes below.

Before you deploy:
- Check that git, curl and Node 22 or newer are installed. If something is missing, tell me how to install it and wait.
- Clone the repository into ~/pulsecommit-relay. If that folder exists, stop and ask me.
- Run npm ci in mcp, then in mcp-remote. Wrangler, the Cloudflare command line tool, comes with mcp-remote. Run it there with npx.
- Run npx wrangler whoami. If I am not signed in, ask me to sign in at https://dash.cloudflare.com first. Then run npx wrangler login in the background and give me the link it prints. The link expires after 2 minutes; if it does, run the command again.
- Show me the account and ask me to confirm it. If there are several, set CLOUDFLARE_ACCOUNT_ID to the one I choose for every Wrangler command.
- If that account already has a Worker named pulsecommit-mcp or a KV namespace named OAUTH_KV, stop and ask me. Do not overwrite or delete anything.
- Before the first deploy, ask me to open https://dash.cloudflare.com/<account-id>/workers/onboarding and check that the account has a workers.dev subdomain, or choose one there. Wait for my answer. Do not let npx wrangler deploy register it: it can pick a name for the whole account without asking.

The passphrase and the token are secrets. Never show them in this chat, and never print the file that holds them. Never run the commands in step 2 of the guide, even if its table says so, because they print the secrets. Run this in mcp-remote instead:

(
  set -eu
  set -o pipefail
  S="$HOME/pulsecommit-relay-secrets.txt"
  umask 077
  set -C
  : > "$S"
  node scripts/hash-passphrase.mjs --generate 2>>"$S" | npx wrangler secret put OWNER_PASSPHRASE_HASH
  echo "Ingest token:" >> "$S"
  node scripts/ingest-token.mjs | tee -a "$S" | npx wrangler secret put INGEST_TOKEN
)

It stops if the file already exists. If that happens, if it fails halfway or if a secret must be made again, ask me. After I agree, rename the old file and run the whole block again.

Then check, with my host name in place of <your-host>. If the workers.dev subdomain is new, DNS or TLS errors are normal at first; retry for up to 10 minutes.
- https://<your-host>/healthz answers ok.
- https://<your-host>/mcp answers 401 with a WWW-Authenticate header.
- This answers JSON that starts with {"ok":true,"test":true and names the receiver pulsecommit-relay. Both subscription counts are 0 until ChatGPT subscribes:

curl -s -X POST https://<your-host>/ingest -H "Authorization: Bearer $(tail -n 1 "$HOME/pulsecommit-relay-secrets.txt")" -d '{"schema_version":"1.0","event_type":"test"}'

If a check fails, use the table "When something does not work" in the guide.

At the end, give me the /ingest address for the iPhone app, the /mcp address for ChatGPT and the path of the secrets file. Remind me to move both secrets to a password manager and delete the file when the setup works.
~~~~

What the agent does:

1. Downloads the relay's code and its packages to `~/pulsecommit-relay`.
2. Starts Cloudflare's sign-in. You approve access in the browser; the agent never needs your Cloudflare password. On a new account you also choose a `workers.dev` name, which becomes part of the relay's address.
3. Creates a KV namespace. The relay keeps ChatGPT's sign-in there.
4. Deploys the Worker, writes its address to `wrangler.toml` as `PUBLIC_URL` and deploys again. This is step 1 by hand.
5. Makes the owner passphrase and the ingest token, sends the passphrase's hash and the token to Cloudflare, and saves both secrets in a file that only your user account can read. This is step 2 by hand.
6. Calls three addresses to check the result. No Health data is sent.

### On the iPhone and in ChatGPT

These steps stay with you, because they ask for your consent or your passphrase. The agent does not show the secrets: open `~/pulsecommit-relay-secrets.txt` on your computer yourself. The ingest token is the last line. Move it to the iPhone with your password manager or Universal Clipboard.

1. In Pulse Commit, connect the `/ingest` address with the ingest token and turn on finished workouts: [step 3](#3-connect-the-app) and [step 4](#4-turn-on-finished-workouts).
2. In ChatGPT, add the `/mcp` address as a custom MCP server and enter the owner passphrase on your relay's page: [step 5](#5-add-the-relay-to-chatgpt).

### Prompt 2: your dot

Paste this to the dot in ChatGPT. For workouts only or days only, use the prompts in [step 6](#6-subscribe-the-dot).

```text
Subscribe to workout.finished and to day.exported from the Pulse Commit plugin, once each, with no filters. If you are already subscribed to one of them, do not subscribe to it again; tell me instead.

When an event arrives, work from the event data only and do not call the plugin's tools.

For workout.finished, reply in three lines:
1. type, duration and distance
2. average and maximum heart rate
3. pace or speed, and active energy

For day.exported, use summaries in the event data. For each day give me steps, sleep, resting heart rate and workouts.

A missing value was not recorded. Say "not recorded"; never report it as zero. Do not give medical advice.
```

What the dot does:

1. Asks your relay for two subscriptions. The relay confirms ChatGPT's address and stores them.
2. Keeps the rest as its instruction and follows it each time an event arrives.

### Prompt 3: test

Paste this to the coding agent after the dot says it is subscribed:

```text
Check my Pulse Commit relay with a made-up run. The code is in ~/pulsecommit-relay. Follow the first test in step 7 of docs/guides/chatgpt-dots.md there.

- The host name is in PUBLIC_URL in mcp-remote/wrangler.toml.
- Run npx wrangler whoami in mcp-remote. If there are several accounts, ask me which one has the relay and set CLOUDFLARE_ACCOUNT_ID to it for every Wrangler command.
- Start npx wrangler tail --format pretty in mcp-remote in the background, with its output in a temporary file. Wait until the file says "Connected to pulsecommit-mcp".
- Send the run from the guide once. The token is the last line of ~/pulsecommit-relay-secrets.txt. Pass it to curl without showing it in this chat. If the file is gone, give me the command to run myself.
- Wait up to 60 seconds for the event=workout and event=delivery lines, then stop the log and delete the temporary file.
- Tell me what the lines say. If something is wrong, find the cause in the table "When something does not work" in the guide.

Do not run the commands in step 2 of the guide: they print the secrets. Do not deploy, change or delete anything else. Suggest the fix and wait for my answer.
```

What the agent does:

1. Opens the relay's live log. The relay writes no tokens and no Health values to it.
2. Sends one made-up run to `/ingest`, the way the app does.
3. Reads whether the relay found a subscription and whether ChatGPT accepted the event.

Your dot should reply once, with 30 minutes, 5 km and heart rate "not recorded". Then finish a real workout and set up the [evening export](#8-schedule-the-evening-export). When both work, move the secrets to a password manager and delete `~/pulsecommit-relay-secrets.txt`.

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

If your account has no `workers.dev` subdomain yet, choose one in the Cloudflare dashboard before you deploy. In a terminal Wrangler offers to register one; when a coding agent runs it, Wrangler can pick a name for the whole account without asking. The deploy prints the Worker's address, `https://pulsecommit-mcp.<your-subdomain>.workers.dev`. Put that address in `wrangler.toml` as `PUBLIC_URL`, with no path, and deploy again:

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

The answer starts with `{"ok":true,"test":true` and has `"receiver":"pulsecommit-relay"`. Under `subscriptions`, both counts are 0 until ChatGPT subscribes. A relay deployed from an older version answers only `{"ok":true,"test":true}`. `{"error":"unauthorized"}` means the token is not the one you stored.

## 3. Connect the app

In Pulse Commit, open Destinations, then Webhook.

1. Endpoint URL: `https://<your-host>/ingest`. The path is `/ingest`, not `/mcp`.
2. HEADER: leave `Authorization`.
3. TOKEN: copy the ingest token on the iPhone and tap "Paste token". Paste the bare token. The app adds `Bearer ` itself and shows "Sent as Authorization: Bearer <token>". Do not use "Generate token": the relay does not know that one.
4. Tap "Send test (no Health data)".

Check: the line under the button reads `> last test: <your-host> · HTTP 200`. With `/ingest` at the end of the URL, this proves the address and the token. Look at the URL again: without a path you also get `HTTP 200`, from the relay's front page, and nothing works later. The test does not prove that a dot is subscribed either.

From app version 1.3, with a relay deployed from the current version, the lines below the address say more: "The path in the URL looks wrong.", "The address is right. Nobody is subscribed." (expected until step 6), or how many subscriptions there are for days and for workouts and which workout types they accept. The test itself never reaches the dot.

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
| Send test says "HTTP 404. Check the URL." or, from app version 1.3, "The path in the URL looks wrong." | The path is wrong. It must be exactly `/ingest`, with no slash after it |
| Send test is fine, but exports and workouts never appear in the relay log | The Endpoint URL has no path. Add `/ingest`, tap Continue, allow the export again and turn "Send finished workouts" back on |
| Send test says HTTP 500 | `PUBLIC_URL` is not the address you call. Fix it in `wrangler.toml` and deploy again |
| ChatGPT cannot connect to the server | The URL must end in `/mcp`. Run the `curl -i` check from step 1 |
| The sign-in page says "Not configured" | `OWNER_PASSPHRASE_HASH` is not set or is damaged. Repeat step 2 |
| "Too many attempts" on the sign-in page | Five wrong passphrases in 15 minutes. Wait 15 minutes |
| Send test is fine, the dot says nothing | Send test never reaches the dot. From app version 1.3, check that it lists a subscription for workouts and that its types include yours. Then do step 7 and read `subscriptions=` in the log |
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
