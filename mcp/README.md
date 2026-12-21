# pulsecommit-mcp

A read-only [MCP](https://modelcontextprotocol.io) server for the Apple Health export that the Pulse Commit iOS app writes: one folder per day with `summary.json`, `summary.md` and raw sample files. It gives an agent six tools for date ranges, workouts and samples, so it does not have to open hundreds of JSON files itself.

Status: not yet tested end to end with a real export or any client. Not published to npm: install it from a clone of this repository.

Spec: [`docs/specs/2026-11-28-mcp-server.md`](../docs/specs/2026-11-28-mcp-server.md).

A remote version of the same six tools, as a Cloudflare Worker with OAuth and a `day.exported` event, lives in [`mcp-remote`](../mcp-remote).

## Which source

- The agent runs on a machine with a clone of your export repository: use the local source (`PULSECOMMIT_PATH`) and keep the clone current with a scheduled `git pull`.
- Otherwise: use the GitHub source (`PULSECOMMIT_GITHUB_REPO` and `PULSECOMMIT_GITHUB_TOKEN`). It reads the repository through the GitHub API and always sees the latest commit.

Set exactly one of `PULSECOMMIT_PATH` and `PULSECOMMIT_GITHUB_REPO`.

## Privacy

- Read-only. No tool writes anywhere. The local source opens files for reading only; the GitHub source sends only `GET` requests.
- The local source makes no network requests. The GitHub source talks to `api.github.com` and nothing else. No update check, no telemetry, no analytics, no crash reporting.
- The token is read from the environment only. It is never a tool argument or a command-line flag, never written to disk and never included in a log line or error message.
- Caches live in memory and end with the process. Nothing is written to disk.
- What is read: `YYYY-MM-DD/summary.json`, `YYYY-MM-DD/summary.md` and `YYYY-MM-DD/samples/*.json`. Route files (`routes/*.gpx`) are never read, and `samples/workouts.json` is never returned. No tool returns a coordinate. The agent files the app can write at the export root (`latest.json`, `index.json`, `daily.csv`, `README.md` and the `weekly/` digests) are not read either: days come only from day folders, so a stale or hand-edited root file or week file changes no answer.
- `YYYY-MM-DD/workouts/<id>-<type>.json` is read only for a workout whose `summary.json` entry has no start time (exports from older app versions), and only for `start_date`, `end_date` and `duration_seconds`. No other field from that file is returned. Files over 1 MiB are skipped.
- Sample rows from `get_samples` include `source`, the name HealthKit records for the device or app that wrote the sample. The same kind of name appears as `source_name` in workout rows from `get_day` and `list_workouts`, as `source` in `get_workout`, and in the `source_totals` table from `get_day`. Device names often include the owner's first name (for example "Alex's Apple Watch").
- `get_day` returns `device` from `summary.json`. The app fills it from `UIDevice.current.name`, which on iOS 16 and later is a generic model name such as "iPhone" unless an app holds Apple's user-assigned device name entitlement (Pulse Commit does not). An export written by another tool could hold a personal name there.
- Logs go to stderr and hold tool names, durations and error codes. No metric values and no file contents.
- Tool results go to whichever model your client talks to. That hop is outside this server's control.

## Install from a clone

Node 20 or newer.

```bash
git clone https://github.com/gaiverrr/pulsecommit.git
cd pulsecommit/mcp
npm ci
npm run build
PULSECOMMIT_PATH=/path/to/health-repo node dist/index.js --check
```

`--check` prints the data folder, the first and last exported day and the day count to stderr, then exits. It exits non-zero if the source cannot be read.

The snippets below use `/abs/path/pulsecommit/mcp/dist/index.js`. Replace it with the absolute path of your clone. Each snippet shows the local source; for the GitHub source, replace `PULSECOMMIT_PATH` with `PULSECOMMIT_GITHUB_REPO` and `PULSECOMMIT_GITHUB_TOKEN`.

### Claude Code

```bash
claude mcp add --env PULSECOMMIT_PATH=/path/to/health-repo --transport stdio pulsecommit \
  -- node /abs/path/pulsecommit/mcp/dist/index.js
```

GitHub source:

```bash
claude mcp add --env PULSECOMMIT_GITHUB_REPO=you/health-export --env PULSECOMMIT_GITHUB_TOKEN=github_pat_... \
  --transport stdio pulsecommit -- node /abs/path/pulsecommit/mcp/dist/index.js
```

Options go before the server name, and the server command goes after `--`. Add `--scope user` to make it available in every project.

### Claude Desktop

Settings, Developer, Edit Config opens `claude_desktop_config.json` (`~/Library/Application Support/Claude/` on macOS, `%APPDATA%\Claude\` on Windows). Add:

```json
{
  "mcpServers": {
    "pulsecommit": {
      "command": "node",
      "args": ["/abs/path/pulsecommit/mcp/dist/index.js"],
      "env": { "PULSECOMMIT_PATH": "/path/to/health-repo" }
    }
  }
}
```

Quit and reopen Claude Desktop. Server logs are in `~/Library/Logs/Claude/mcp-server-pulsecommit.log` on macOS.

### Cursor

`~/.cursor/mcp.json` for every project, or `.cursor/mcp.json` in one project:

```json
{
  "mcpServers": {
    "pulsecommit": {
      "type": "stdio",
      "command": "node",
      "args": ["/abs/path/pulsecommit/mcp/dist/index.js"],
      "env": { "PULSECOMMIT_PATH": "/path/to/health-repo" }
    }
  }
}
```

### OpenClaw

```bash
openclaw mcp add pulsecommit \
  --command node \
  --arg /abs/path/pulsecommit/mcp/dist/index.js \
  --env PULSECOMMIT_PATH=/path/to/health-repo
openclaw mcp doctor pulsecommit --probe
```

`mcp add` probes the server before saving. While the OpenClaw Gateway is running, `add` refuses until you pass `--no-probe`; stop the Gateway to probe.

For the GitHub source, pass `--env PULSECOMMIT_GITHUB_REPO=you/health-export --env PULSECOMMIT_GITHUB_TOKEN=github_pat_...` instead.

### Hermes Agent

`~/.hermes/config.yaml`:

```yaml
mcp_servers:
  pulsecommit:
    command: "node"
    args: ["/abs/path/pulsecommit/mcp/dist/index.js"]
    env:
      PULSECOMMIT_PATH: "/path/to/health-repo"
```

For the GitHub source, put `PULSECOMMIT_GITHUB_TOKEN=github_pat_...` in `~/.hermes/.env` and reference it:

```yaml
    env:
      PULSECOMMIT_GITHUB_REPO: "you/health-export"
      PULSECOMMIT_GITHUB_TOKEN: "${PULSECOMMIT_GITHUB_TOKEN}"
```

Run `/reload-mcp` in a Hermes session after editing.

## Updating

Pull and rebuild the server:

```bash
cd /abs/path/pulsecommit && git pull --ff-only && cd mcp && npm ci && npm run build
```

Then restart the client or reload its MCP servers.

## Keeping a local export clone current

The local source never runs `git`. Pull the export repository on a schedule, for example every 30 minutes with cron (`crontab -e`):

```cron
*/30 * * * * git -C /path/to/health-repo pull --ff-only --quiet
```

`get_overview` reports the latest exported day and when it was generated, so a stale clone is visible.

## GitHub source

1. On GitHub: Settings, Developer settings, Personal access tokens, Fine-grained tokens, Generate new token.
2. Repository access: Only select repositories, then pick the one export repository.
3. Permissions: Contents: Read-only. If GitHub adds Metadata: Read-only, keep it. Add nothing else.
4. Pick an expiration and generate the token.
5. Set `PULSECOMMIT_GITHUB_REPO=owner/repo` and `PULSECOMMIT_GITHUB_TOKEN=<token>` in the client config.

Keep the token out of shell history. A command such as `claude mcp add --env PULSECOMMIT_GITHUB_TOKEN=...` or `openclaw mcp add --env ...` is saved in your shell history with the token in it. Instead, put the token in a file only you can read:

- Claude Desktop and Cursor: edit the JSON config file directly, then `chmod 600` it.
- Hermes: put it in `~/.hermes/.env` (`chmod 600 ~/.hermes/.env`) and reference it from `config.yaml` as shown above.
- Claude Code and OpenClaw: if you used the CLI, remove the line from your shell history afterwards (in zsh or bash, edit `~/.zsh_history` or `~/.bash_history`), and check that the file the client saved it to is readable only by you.

How it reads:

- One tree request lists every path in the repository. The tree is reused for 60 seconds, then revalidated with `If-None-Match`.
- Files are fetched by blob SHA, up to 6 requests at a time, and kept in memory (up to 64 MB). Tools that span many days read up to 6 days at a time. A repeated call makes no new file requests.
- If the tree is too large for one response (`truncated`), the server lists one folder at a time instead.
- Rate limits are honoured with no automatic retry. A limit returns `github_rate_limited` with the reset time. HTTP 401, 403 and 404 return `github_auth`.
- A cold year of data is one tree request plus up to one request per day, against GitHub's limit of 5,000 requests per hour for a token. Cold timing against a real repository has not been measured yet.

## Configuration

| Variable | Flag | Meaning |
|---|---|---|
| `PULSECOMMIT_PATH` | `--path` | Folder with the export, usually a clone of the export repository |
| `PULSECOMMIT_GITHUB_REPO` | `--github-repo` | `owner/repo` of the export repository. Selects the GitHub source |
| `PULSECOMMIT_GITHUB_TOKEN` | none | Fine-grained token with Contents: Read-only on that repository. Environment only |
| `PULSECOMMIT_GITHUB_REF` | `--github-ref` | Branch or tag. Default: the repository's default branch |
| `PULSECOMMIT_SUBDIR` | `--subdir` | Folder that holds the `YYYY-MM-DD` folders. Default: auto-detect up to two levels down |
| `PULSECOMMIT_MAX_RESULT_CHARS` | none | Largest tool result in characters. Default 40000 |

`--help`, `--version` and `--check` print and exit.

## Tools

| Tool | Use |
|---|---|
| `get_overview` | Date span, missing days, timezones, metric names with units, workout counts |
| `get_day` | One day's summary as JSON, or the app's `summary.md` text. Workout rows include `source_name` and `moving_min`; a `source_totals` table lists per-source energy (it may not add up to the total) |
| `get_daily_metrics` | Up to 8 metrics over a range, by day, ISO week or month, with stats and coverage |
| `list_workouts` | Workouts in a range, newest first, paged, with totals by type. Columns include `source_name` and `moving_min` (moving time in whole minutes, only for workouts with pause events) |
| `get_workout` | One workout by id or unique 8+ character prefix: source, elapsed and moving time, heart rate with its method and sample count, effort, 1-minute heart rate recovery, zones, laps and segments. No route coordinates |
| `get_samples` | Raw samples for one category over 1 to 7 days, raw or in 5 min, 15 min or hour buckets aligned to local time, paged |

Resource: `pulsecommit://schema` describes the layout, units and reading rules.

Examples of arguments:

| Tool | Arguments | Returns |
|---|---|---|
| `get_overview` | `{}` | First and last day, day count, missing days in the span, metric catalog with units |
| `get_day` | `{"date": "latest"}` or `{"date": "2026-05-06", "format": "markdown"}` | That day's metrics with units, workouts and State of Mind entries |
| `get_daily_metrics` | `{"metrics": ["steps.total", "sleep.duration_minutes"], "days": 30, "granularity": "week"}` | One row per ISO week, with stats and coverage per metric |
| `list_workouts` | `{"days": 90, "type": "outdoor_run"}` | Runs in the 90 days up to the latest exported day, newest first, with totals |
| `get_workout` | `{"id": "3F2A9C1B"}` | Heart-rate zones, laps and segments of that workout |
| `get_samples` | `{"category": "heart_rate", "date": "latest", "bucket": "hour"}` | Up to 24 rows with `n`, `avg`, `min` and `max` in bpm |

Errors are tool results with `isError: true` and a body `{"error": {"code", "message", "hint"}}`. A `null` value is missing data, not zero.

## Development

```bash
npm test        # builds, then runs Vitest
npm run lint
```

Golden outputs live in `test/golden/`. After a fixture change, regenerate them with `npx vitest run -u` and review the diff. `test/github.test.ts` serves the same fixtures through a fake GitHub API and checks that every golden is identical.

Releases: pushing a tag `mcp-v<version>` runs `.github/workflows/mcp-release.yml` (build, lint, test, `npm publish --provenance`). It refuses to publish while `package.json` has `"private": true`, which stays until the owner approves the first publish.

## Sources

Client config shapes were checked against these pages on 2026-11-29:

- Claude Code: https://code.claude.com/docs/en/mcp
- Claude Desktop: https://modelcontextprotocol.io/docs/develop/connect-local-servers
- Cursor: https://cursor.com/docs/context/mcp
- OpenClaw: https://docs.openclaw.ai/cli/mcp/registry
- Hermes Agent: https://hermes-agent.nousresearch.com/docs/user-guide/features/mcp and https://hermes-agent.nousresearch.com/docs/reference/mcp-config-reference
- GitHub fine-grained tokens: https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens
- GitHub trees and blobs: https://docs.github.com/en/rest/git/trees and https://docs.github.com/en/rest/git/blobs
- GitHub rate limits: https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
- npm provenance: https://docs.npmjs.com/generating-provenance-statements
