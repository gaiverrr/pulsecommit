# pulsecommit-mcp

Read-only MCP server (stdio) for a Pulse Commit Apple Health export. Status: in development, not yet tested end to end with a real export or any client. Not published to npm.

Spec: [`docs/specs/2026-11-28-mcp-server.md`](../docs/specs/2026-11-28-mcp-server.md).

## Run from a clone

Node 20 or newer.

```bash
cd mcp
npm ci
npm run build
PULSECOMMIT_PATH=/path/to/health-repo node dist/index.js --check
```

Client config (local clone):

```json
{
  "mcpServers": {
    "pulsecommit": {
      "command": "node",
      "args": ["/path/to/pulsecommit/mcp/dist/index.js"],
      "env": { "PULSECOMMIT_PATH": "/path/to/health-repo" }
    }
  }
}
```

| Variable | Meaning |
|---|---|
| `PULSECOMMIT_PATH` (`--path`) | Folder with the export, usually a clone of the export repository |
| `PULSECOMMIT_SUBDIR` (`--subdir`) | Folder inside it that holds the `YYYY-MM-DD` folders. Default: auto-detect up to two levels down |
| `PULSECOMMIT_MAX_RESULT_CHARS` | Largest tool result in characters. Default 40000 |

The server reads files only. It never runs `git`, makes no network requests and writes nothing. Keep the clone current with a scheduled `git pull`.

## Tools

| Tool | Use |
|---|---|
| `get_overview` | Date span, missing days, timezones, metric names with units, workout counts |
| `get_day` | One day's summary as JSON, or the app's `summary.md` text |
| `get_daily_metrics` | Up to 8 metrics over a range, by day, ISO week or month, with stats and coverage |
| `list_workouts` | Workouts in a range, newest first, paged, with totals by type |
| `get_workout` | One workout by id or unique 8+ character prefix: zones, laps and segments. No route coordinates |
| `get_samples` | Raw samples for one category over 1 to 7 days, raw or in 5 min, 15 min or hour buckets aligned to local time, paged |

Resource: `pulsecommit://schema` describes the layout, units and reading rules.

## Development

```bash
npm test        # builds, then runs Vitest
npm run lint
```

Golden outputs live in `test/golden/`. After a fixture change, regenerate them with `npx vitest run -u` and review the diff.
