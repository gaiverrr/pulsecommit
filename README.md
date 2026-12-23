# Pulse Commit

**Finish a workout. Your AI agent replies.**

Pulse Commit is a free, open source iPhone app that sends Apple Health data to places you own: a GitHub repository, a Telegram chat, your own HTTPS webhook, or any combination. It has no server of its own, no analytics and no AI inside.

[Download on the App Store](https://apps.apple.com/app/pulse-commit/id6830329627) · [Website](https://pulsecommit.app) · [Privacy](https://pulsecommit.app/privacy)

![Pulse Commit screenshots from the App Store page](marketing/screenshots/preview/contact-sheet.jpg)

If you don't have a GitHub repo, a Telegram bot or your own HTTPS endpoint, this isn't for you.

## What you can do with it

Items marked 1.2.0 need Pulse Commit 1.2.0 or later. The App Store page shows the version you get today.

1. Have an agent react to each finished workout. The app sends one text message to Telegram, or one JSON event to your webhook (1.2.0). For example, a [ChatGPT dot](docs/guides/chatgpt-dots.md) can answer each workout through a relay you deploy (1.2.0), and an [OpenClaw](docs/guides/openclaw.md) agent can read the chat.
2. Keep every day in one place. Each export is a commit in your GitHub repository. With [Agent files](docs/reference/agent-files.md) on (1.2.0), the repository also has `latest.json`, `index.json`, `daily.csv` and weekly digests.
3. Take a day anywhere (1.2.0). Share a day as a ZIP or `summary.md`, use Copy as Markdown, or pass the data to your next step with the Shortcuts actions Get Health Data and Get Health Data ZIP.

Delivery depends on iOS waking the app. A locked or offline iPhone, or one that gives the app no background time, can delay it. If the heart rate has not reached the iPhone yet, the app waits for it, up to 10 minutes after the workout ends (1.2.0).

## Destinations

| Destination | Each exported day | Each finished workout (separate opt-in) |
|---|---|---|
| GitHub repository | One commit: `summary.json`, `summary.md`, raw samples, workouts and GPX routes | Not sent on its own; it is in the day's commit |
| Telegram chat | A MarkdownV2 summary and a ZIP of the JSON files | A short text message, with no route, raw samples, ZIP or JSON. The app deduplicates it locally |
| HTTPS webhook | One JSON `POST` with the summary and a file manifest (1.0.2) | One JSON `POST` with `event_type: "workout"` and the same fields as the Telegram message (1.2.0) |

Pulse Commit connects only to api.github.com, github.com (sign-in), api.telegram.org, and the HTTPS webhook URL you enter. It needs iOS 17 or later. There is no in-app purchase.

## Guides

- [Which way in for your agent](docs/guides/agents-overview.md): Telegram, GitHub or webhook
- [ChatGPT dots](docs/guides/chatgpt-dots.md): one reply per workout and one evening summary (1.2.0). Both events reached a dot on one account; other plans and regions are not verified
- [OpenClaw](docs/guides/openclaw.md): the Telegram setup, a separate agent bot reading Pulse Commit's posts in a forum topic, is in daily use by the maintainer
- [Hermes Agent](docs/guides/hermes.md) and [Telegram bot-to-bot](docs/guides/telegram-bot-to-bot.md): not yet tested end to end
- [SKILL.md](docs/guides/skills/pulse-commit-health/SKILL.md) for an agent that reads the GitHub export: not yet tested end to end
- [pulsecommit-mcp](mcp/README.md): a read-only MCP server for range questions ("average sleep over the last month"). It reads a clone of the export repository, or the repository through the GitHub API. Install it from a clone; it is not on npm yet and not yet tested end to end
- [Remote relay](mcp-remote/README.md): the same tools plus events, as a Cloudflare Worker on your own account

Reference:

- [Agent files](docs/reference/agent-files.md): columns, merge rules and sizes (1.2.0)
- [Telegram health details](docs/reference/health-details.md): what the report includes, the temperature baseline and custom heart-rate zones
- [Added in 1.1](docs/reference/added-in-1.1.md): new categories, baselines, energy per source and workout fields (ships with 1.2.0)
- [Workout export details](docs/operations/workout-export-details.md)

## Example export

These come from the maintainer's own exports, minus GPS routes and raw sample files.

### Telegram

The message for 2026-11-23, sent with a ZIP of the JSON files:

```
🫀 Pulse Commit · 2026-11-23

Activity
  Steps              19 651
  Active energy      1532 kcal
  Rings              Stand 3h · Exercise 100m

Heart
  Resting HR         57 bpm
  HRV (SDNN)         35 ms · 9 measurements
  VO₂ max            65

Sleep
  Duration           6h 59m
  Stages             Deep 0h57m · REM 1h26m · Core 4h35m
  Awake              13 min
  Fell asleep        2026-11-23 00:21
  Woke up            2026-11-23 07:34

Sleep breathing
  Respiratory rate   14.5 breaths/min

Body
  Weight             78.7 kg

Wrist temperature
  Sleeping temp      36.96 °C
  Change             +0.71 °C
  Baseline           PulseCommit: 36.26 °C · 13 nights / 28d

Workouts (1)
  Outdoor Run
    Time (Europe/Lisbon): 18:44–20:20
    Duration: 1h 32m 8.9s · Distance: 17.0 km
    Avg pace: 5:25/km · Active energy: 1209 kcal
    Heart rate: avg 125 bpm · max 210 bpm
    Recorded segments (29, elapsed)
      …

Raw sample counts
  hrv_sdnn           9
  respiratory_rate   43
  wrist_temperature  1

Generated: 2026-11-23 22:21
Latest sample: 2026-11-23 22:08
Time zone: Europe/Lisbon
schema_version: 1.0

📎 pulse-commit-2026-11-23.zip · 369.1 KB · 16 files
```

### GitHub

Each export is one commit. This one is from 2026-08-28:

```
chore: pulse 2026-08-28 · 10055 steps · 2 workouts · sleep 6h54m
```

```
2026-08-28/
├── summary.json
├── summary.md
├── samples/
│   ├── active_energy.json
│   ├── activity_rings.json
│   ├── body_mass.json
│   ├── distance_walking_running.json
│   ├── heart_rate.json
│   ├── hrv_sdnn.json
│   ├── resting_heart_rate.json
│   ├── sleep.json
│   ├── steps.json
│   ├── vo2_max.json
│   └── workouts.json
├── workouts/
│   ├── B9E9A3ED-…-walking.json
│   └── C044D152-…-swimming.json
└── routes/
    └── B9E9A3ED-…-walking.gpx
```

An excerpt from `summary.json`:

```json
{
  "schema_version": "1.0",
  "date": "2026-08-28",
  "timezone": "Europe/Lisbon",
  "metrics": {
    "steps": { "total": 10055, "unit": "count" },
    "active_energy": { "total": 919, "unit": "kcal" },
    "resting_heart_rate": { "value": 53, "unit": "bpm" },
    "hrv_sdnn": { "avg": 50, "unit": "ms" },
    "vo2_max": { "value": 61.7, "unit": "ml/kg·min" },
    "sleep": {
      "duration_minutes": 414,
      "stage_deep": 45, "stage_rem": 81, "stage_core": 287, "stage_awake": 10,
      "unit": "min"
    },
    "body_mass": { "value": 77.7, "unit": "kg" }
  },
  "workouts": [
    { "type": "walking", "duration_minutes": 45, "distance_km": 4.2, "active_energy_kcal": 220, "has_route": true },
    { "type": "swimming", "duration_minutes": 35, "distance_km": 1.5, "active_energy_kcal": 363, "has_route": false }
  ],
  "unavailable_categories": ["nutrition"]
}
```

With Agent files on (1.2.0), the export also keeps `latest.json`, `index.json`, `daily.csv`, a `README.md` and a `weekly` folder next to the day folders. See [Agent files](docs/reference/agent-files.md).

## Build

Install XcodeGen once:

```bash
brew install xcodegen
```

Generate the Xcode project from `project.yml`:

```bash
xcodegen generate
open PulseCommit.xcodeproj
```

Change `project.yml` and rerun `xcodegen generate` instead of editing the generated `.xcodeproj`.

### Tests

```bash
swift test --package-path Packages/HealthCore
xcodebuild test -project PulseCommit.xcodeproj -scheme PulseCommit \
  -destination 'platform=iOS Simulator,name=<any installed iPhone simulator>'
```

## Contributing

Pull requests are welcome, for example new Health categories, export formats, destinations or bug fixes. Read [CONTRIBUTING.md](CONTRIBUTING.md) first, and for anything larger than a bug fix, open an issue so we agree on the approach before you write code. [AGENTS.md](AGENTS.md) covers the architecture, design tokens and known pitfalls.

## License

The source code is under the [MIT License](LICENSE). The license does not cover the Pulse Commit name, app icon or logo, so a fork needs its own name and icon before distributing a build.
