# Connect Pulse Commit to an AI agent

Status: the OpenClaw Telegram group setup in [openclaw.md](openclaw.md) is in daily use by the maintainer. On 2026-12-22 `day.exported` with numbers and `workout.finished` reached a [ChatGPT dot](chatgpt-dots.md) on one account. The other setups are not yet tested end to end.

Pulse Commit has no AI service and no backend. It sends your Health export to destinations you own, and your agent reads it from there. There are three ways in.

| Way in | The agent gets | Use it when |
|---|---|---|
| Telegram chat | The daily message text and a ZIP of the JSON files, in a chat the agent is part of | The agent already lives in Telegram and you want the day in the conversation |
| GitHub repo | One commit per day with `summary.json`, `summary.md`, samples, workouts and routes. With [Agent files](../reference/agent-files.md) on (1.2.0), also `latest.json`, `index.json`, `daily.csv`, a `README.md` and one small digest per ISO week (`weekly/2026-W20.json` and `.md`) at the export root | The agent can read a repository and you want history, raw samples and routes |
| Webhook | One JSON `POST` per exported day with the summary and a file manifest and, optionally, one per finished workout (1.2.0) | The agent has an HTTP endpoint and you want each export or finished workout (1.2.0) to trigger it |

The webhook destination is available from release 1.0.2; the payload is described in [the webhook spec](../specs/2026-11-26-webhook-destination.md). From 1.2.0 an optional second event, `event_type: "workout"`, is sent per finished workout with `workout` and `workout_text` only; receivers must ignore an `event_type` they do not handle and answer 2xx. Each daily POST carries `summary` (the day's `summary.json`, including each workout's details such as source app or device, elapsed and moving time, heart rate, effort and 1-minute heart rate recovery, per-source energy totals and State of Mind entries for the selected categories), `summary_markdown` and a file manifest. Raw sample files, workout files and GPX routes are not sent; they are in GitHub exports and the Telegram ZIP.

## Which one

- Want the agent to answer in a chat when the export lands: Telegram, or webhook with delivery to Telegram.
- Want long-term analysis over weeks of raw data: GitHub. See [the SKILL.md for reading the repo](skills/pulse-commit-health/SKILL.md), or connect [pulsecommit-mcp](../../mcp/README.md) to an agent that supports MCP.
- Want a trigger with no chat in between: webhook.
- Want ChatGPT to answer each workout: webhook, through [a relay you deploy](chatgpt-dots.md). ChatGPT cannot receive the app's webhook directly.
- You can enable several destinations. Each one receives the export independently.

Delivery depends on iOS waking the app. A locked or offline iPhone can delay it. If the heart rate has not reached the iPhone yet, the app waits for it, up to 10 minutes after the workout ends (1.2.0).

## Guides

- [OpenClaw](openclaw.md)
- [Hermes Agent](hermes.md)
- [Telegram bot-to-bot](telegram-bot-to-bot.md)
- [ChatGPT dots](chatgpt-dots.md): one reply per finished workout and one evening summary, through your own relay on Cloudflare. Needs 1.2.0. Checked on one ChatGPT account; other plans and regions are not verified.
- [SKILL.md: read the GitHub export](skills/pulse-commit-health/SKILL.md)
- [pulsecommit-mcp](../../mcp/README.md): a read-only MCP server over a clone of the GitHub export or the repository itself, with tools for date ranges, workouts and samples. Not yet tested end to end.

## Privacy

Whoever runs the receiving agent can read what it receives. Pulse Commit cannot delete data after it is sent. Check where the agent sends your data before you connect it. With ChatGPT dots, the workout and day summaries reach OpenAI.
