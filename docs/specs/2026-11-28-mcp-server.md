# Pulse Commit MCP server - requirements spec

Date: 2026-11-28. Status: accepted with the decisions below; implementation tracked in GitHub issues.

Marking used throughout:

- **[F]** fact - read today in source code, a vendor's own docs, or the official MCP registry. Star counts and commit dates are as of 2026-11-28.
- **[D]** vendor docs only - the product is closed source, so the claim is the vendor's.
- **[I]** inference or a design decision of this spec.
- **[U]** unverified.

Contents: Part 1 is the competitor tool inventory, with the full tool-name lists in Appendix A at its end. Part 2 is the spec, acceptance criteria and issue breakdown. Open questions for the owner are at the end.


---

## Decisions (2026-11-28)

The owner delegated the open questions at the end of this file. Resolved as follows; the rest of the spec applies unless a decision below overrides it.

1. Location: `mcp/` inside this repository.
2. Order: issue #26 is satisfied for OpenClaw (the maintainer's daily Telegram setup); Hermes stays open and does not block this work.
3. Package: `pulsecommit-mcp` (unscoped, free on npm on 2026-11-28). The release workflow is written and reviewed, but the first `npm publish` waits for the owner. Until then the install path is from a clone.
4. Routes: out of v1 entirely. No route tool, no GPX reading, no env switch. `get_samples` keeps refusing `workouts`.
5. Heart-rate unit: the catalog reports `bpm` for `count/min`, since the two are the same unit; the raw string is not shown.
6. Sleep nights: later, not v1.
7. `git pull`: the local source never runs git; the README documents a scheduled `git pull`. The GitHub source is the alternative for always-current data.
8. Telegram ZIP folders: not documented as a source in v1.
9. GitHub source cache: memory only.
10. Remote variant: later, separate spec.
11. README may mention the server with the usual "not yet tested end to end" status line until it has been run against a real export.
12. Node 20 or newer.

### Amendments after technical review (2026-11-29)

These override the body of the spec wherever they disagree. Line numbers refer to this file before this block was added.

1. Units are keyed by category, never by unit string. `heart_rate` and `resting_heart_rate` report `bpm`; `respiratory_rate` samples are also exported as `count/min` but report `breaths/min`. Sections that still say "pass the unit through" (2.2, `get_overview`, `get_samples`) follow this rule instead.
2. Routes (decision 4) remove these parts: the GPX scanner, route gating, `max_route_points`, the routes env switch, the `routes_disabled` error, `gpx.ts`, and every acceptance criterion or test about route output. The "routes off returns no coordinates" criterion becomes unconditional. Kept: the `has_route` column, the `workouts` refusal in `get_samples`, and the routed fixture workout (it proves no coordinates leak).
3. Error codes with no v1 trigger (`routes_disabled`, `not_available_in_source`) are dropped from the table and from the acceptance list.
4. Invalid arguments: the SDK validates `inputSchema` itself and answers with `isError: true` and plain text, not the section 2.8 body. Pass a strict object schema (`z.strictObject`) so unknown keys are rejected, and do not promise the 2.8 body for argument validation errors. Every other error uses the 2.8 body.
5. SDK line: use the current stable MCP TypeScript SDK (v2, `@modelcontextprotocol/server`) unless it blocks something in this spec; the 1.x line is in maintenance. Check the API names (tool and resource registration, in-memory transport) against the v2 README when implementing.
6. Day boundaries: sleep, wrist temperature and respiratory rate summaries are dated by wake time while raw sample files are bucketed by sample start. `get_day` and `get_daily_metrics` take the summary date as the authority and say so in the schema resource.
7. Sample shapes: add `state_of_mind` (`{categoryId, sourceName, sourceBundleId, entry: {time, valence, labels}}`, labels `label_<n>`). Key case is mixed: most sample keys are camelCase, but `heartRateZones` and `recordedIntervals` contents are snake_case. Read keys as exported, do not assume one case.
8. Partial days: a day exported before it ended is still returned and still counted, with `partial: true` on the row. It is not dropped from stats by default.
9. `get_workout` reads the workout entry from `summary.json`; `workouts/*.json` adds nothing and is not read in v1 (see amendment 20 for older exports without a start time).
10. Date arguments: `"latest"` is accepted wherever a single date is; when `start_date`, `end_date` and `days` are combined, `start_date` plus `end_date` win and `days` is ignored with a note in the response. `get_samples` ranges longer than 7 days return `range_too_large`.
11. Fixtures (issue 1): respiratory rate also needs its real summary path; build the fixture from several pipeline runs (one timezone and one `generatedAt` each); pass the regenerate flag as `TEST_RUNNER_UPDATE_MCP_FIXTURES=1` so it reaches the simulator test process.
12. Until the owner approves an npm publish, install snippets use a local clone (`node /path/to/mcp/dist/index.js`), not `npx -y pulsecommit-mcp`.
13. `include_partial` is replaced by `exclude_partial` (default `false`); every place that says partial days are excluded unless `include_partial` is true reads the other way round.
14. Runtime dependencies are exactly `@modelcontextprotocol/server` and `zod`; read every mention of `@modelcontextprotocol/sdk` as the v2 server package.
15. The `stale-v1` fixture stays as a guard. Sample files of categories that the summary marks unavailable (`unavailable_categories`) are ignored; any other sample file in `samples/` is read, even when the summary has no metric for that category (2026-05-13 has raw `sleep` and `wrist_temperature` samples but no summary for either). Stale `workouts/*.json` files are ignored because workouts come from `summary.json` only (amendment 9; see amendment 20).
16. An unzipped Telegram ZIP is not a documented source (decision 8). The `--version` acceptance check runs the built binary or an `npm pack` tarball, not `npx -y pulsecommit-mcp`.
17. Aggregation types are `sum`, `mean`, `max` and `min`. Max-type keys such as `heart_rate.max` take the maximum of the daily values in week and month buckets and have no `sum` in stats; min-type keys take the minimum. Section 2.5's "sum or mean" reads as this list.
18. Coverage and workout order (issue #71, 2026-12-02). Coverage date lists are lists of inclusive `[first, last]` date ranges, for example `[["2026-05-08", "2026-05-08"], ["2026-06-01", "2026-06-14"]]`, newest last. Per tool:
    - `get_daily_metrics`: `missing_days`, `partial_days`, `unsupported_schema` and each category list in `unavailable` are ranges. Counts: `days_expected`, `days_exported`, `days_missing`, `days_partial` (see amendment 19).
    - `get_samples`: `missing_days`, `partial_days` and `unsupported_schema` are ranges; `days_with_samples`, `unavailable_days` and `days_without_file` stay per-date lists (the tool is capped at 7 days). Counts: `days_missing`, `days_partial` (see amendment 19).
    - `list_workouts`: `partial_days` and `unsupported_schema` are ranges; it has no missing-day list. Counts: `days_expected`, `days_exported`, `days_partial` (see amendment 19).
    - Every range list keeps at most the newest 100 ranges (see amendment 19 for `unavailable`). When any list in a response is cut, `coverage.ranges_truncated` is `true` and `notes` says so; the key is absent otherwise. Counts always cover the whole range. With this, a whole-history range (`days: 3660`, `granularity: "month"`) stays inside the result budget even for an every-other-day export.
    - The `result_too_large` hint of `get_daily_metrics` suggests only a coarser granularity than the one used.
    - `list_workouts` sorts by folder date descending, then start instant descending, then id, so workouts without `start_date` (older app 1.0 summaries) stay in date order.
    - The coverage example and the `missing_days` lines in section 2 read in this shape.
19. Bounded coverage and warnings (issue #74, 2026-12-02). Replaces the per-list cap and the counts lists of amendment 18:
    - `get_daily_metrics`: the category lists in `coverage.unavailable` share one cap of 100 ranges in total, keeping the newest ranges across all categories (ties by category name). Every category with an unavailable day keeps its key, even when its list is cut to `[]`. `missing_days`, `partial_days` and `unsupported_schema` keep the newest 100 ranges each.
    - Exact counts: `get_daily_metrics` adds `days_unsupported` and `days_unavailable` (`{category: count}`, the same keys as `unavailable`); `list_workouts` and `get_samples` add `days_unsupported`. `days_unsupported` counts every day in `unsupported_schema`: unsupported schema, unreadable `summary.json` (or, in `get_samples`, an unreadable sample file) and a file that disappeared during the read.
    - The `ranges_truncated` note says the lists keep only their newest 100 ranges each and that the `days_*` counts are exact for the whole range. In `get_daily_metrics` it also says the `unavailable` lists share one cap; `list_workouts` and `get_samples` have no `unavailable` map and do not mention it.
    - Warnings in `get_daily_metrics`, `list_workouts` and `get_samples` come in this order: one line for all days with an unsupported export schema (day count, up to 3 distinct versions plus "and N more", pointer to `coverage.unsupported_schema`); one line per unreadable or disappeared file (`list_workouts` now also warns about a disappeared `summary.json`); then the per-day notices from `summary.json`, each kind collapsed into one counted line when it occurs on more than one day: newer minor schema (versions listed as above), unknown timezone (names listed as above) and timestamps that are not ISO 8601 (with the total count); then other notices such as sample-file timestamps. Each tool returns at most 20 warning lines; past that the 20th line says how many more are not shown. A notice on a single day keeps its per-day text. `get_day`, `get_workout` and `get_overview` keep their per-day warnings.
    - The week and month table column `partial_days` is renamed `days_partial`, because it is a count and `coverage.partial_days` is a range list.
    - Worst case checked by a test: an every-other-day export over `days: 3660`, a third of the exported days on schema 2.0 or 3.1, each other exported day with three of the eight requested categories unavailable (rotating), 8 metrics by month. The answer is about 25k characters, inside the 40k budget.
20. Workout start from `workouts/*.json` (issue #72, 2026-12-02). Older exports have summary workouts without `start_date` and `end_date`; their `workouts/<id>-<type-slug>.json` files have both. This overrides amendment 9 and the last sentence of amendment 15 for these fields only.
    - The file is read only when the summary entry has no `start_date`, and only for that entry's own id and type (`<id>-<type with _ as ->.json`, id `[A-Za-z0-9-]`, type `[a-z0-9_]`). No directory listing, no other file name.
    - Strict allowlist: `start_date` and `end_date` (ISO 8601) and `duration_seconds` (finite, non-negative). Every other field is dropped at read time; nothing else from the file reaches a response. Summary values always win; a file field fills only a field the summary lacks.
    - The current app writes `schema_version`, the summary fields, `heart_rate_zones` and `recorded_intervals`, and never route points (those go to `routes/*.gpx` only). The file is still treated as untrusted: files over 1 MiB are skipped (local: size checked before reading, symlinks refused by the realpath check and `O_NOFOLLOW`; GitHub: the tree's blob `size` is checked before the GET, and the decoded length after it when the tree has no size). A missing file leaves `start` null without a warning; an oversized, malformed or wrong-id file leaves it null with a warning.
    - `list_workouts` sorts as in amendment 18, finds the folder dates of the rows on the requested page, reads the files of every start-less workout in those dates, then sorts again. Date is the first sort key, so a page's dates do not depend on the order inside a day, and resolving whole days keeps offsets deterministic. GitHub requests grow with the workouts in the page's days, not with the range; blobs are cached as before.
    - `get_workout` reads the file of the one matched workout and its note lists exactly the fields taken from the file; `get_day` reads the files of that day's start-less workouts and adds a note. On GitHub, when the tree has no blob size, the blob response's `size` is checked before decoding, and an oversized blob is not cached. The local source opens files with `O_NONBLOCK` so a FIFO or other non-regular file is treated as missing instead of blocking.
    - Warnings: in `list_workouts` an unreadable workout file is a problem line in the amendment 19 order. It comes after the unsupported-schema line and the unreadable or disappeared `summary.json` lines (in page row order, newest first), before the per-day notices, and counts toward the 20-line cap. `get_workout` and `get_day` append it to their per-day warnings.
    - The README privacy section lists this read and says sample rows return the device `source` name, which may include the owner's name.

---

## Summary

- Competitors split into two camps. Vendor-API wrappers expose one tool per endpoint (97 to 157 tools for Garmin) and then add profiles and summary tools to undo it. Deliberately designed servers settle on 6 to 20 tools with the same six shapes: status/discovery, daily metrics over a range, sleep, workouts list, workout detail, raw samples.
- The complaints in their issue trackers are consistent: context overflow from raw dumps, silent truncation, units that are missing or vary by source, double counting across iPhone and Watch, day-boundary and sleep-night bugs, "empty" that really means "not exported", and install friction.
- Pulse Commit's export already avoids three of these by construction [F]: totals in `summary.json` are HealthKit-deduplicated, every category carries a unit, and days are bucketed on the phone in the user's timezone. The server's job is to keep those properties and add range queries with size caps.
- Recommendation [I]: `pulsecommit-mcp`, TypeScript on the official SDK, stdio, in a `mcp/` subdirectory of the public `pulsecommit` repo, six read-only tools, local folder first and GitHub API second. No SQL passthrough, no write tools, no telemetry, no derived scores.

---

# Part 1 - Competitor MCP tool inventory

## 1.1 At a glance

| Server | Stars | Tools | Prompts / resources | Transport | Data source | Auth | Output cap |
|---|---|---|---|---|---|---|---|
| neiltron/apple-health-mcp | 579 | 3 | 3 / 2 | stdio | CSV folder from a third-party exporter, loaded into in-memory DuckDB | none | none |
| PhilipAD/health-export-mcp (MetricBridge) | 12 | 21 (2 write) | 23 / 0 | stdio | JSON cache files written by the paid iOS app to iCloud Drive | none | 100k-char budget, structured error |
| HealthyApps/health-auto-export-mcp-server | 70 | 8 | 0 / 0 | stdio, then raw TCP to the phone | live HealthKit via the app, foreground only | none, no TLS | none |
| Health Auto Export built-in server | closed | 8 `get_*` [U, inferred from docs] | [U] | Streamable HTTP on LAN port 9000, legacy TCP | live HealthKit, app in foreground | bearer token | not documented |
| dylan-buck/Hermes-iOS | 130 | 8 | 0 / 0 | stdio | SQLite on the agent host, pushed from the phone via a self-hosted relay | none locally | `limit` defaults 50/100 |
| the-momentum/apple-health-mcp-server | 289 | 13 active (5 disabled) | 0 / 0 | stdio | Apple `export.xml` imported into DuckDB / Elasticsearch | none | none |
| jefflitt1/health4ai | 12 | 13 (2 env-gated) | 0 / 0 | stdio | user's own Postgres, filled by the iOS app | DB URL | clamps, `truncated` flag |
| telo (hosted) | closed | 17 published (9 write) | none published | Streamable HTTP | vendor cloud | OAuth | 500 rows, `truncated` |
| Somvia (hosted) | closed | 2 names published | none published | Streamable HTTP | vendor cloud | OAuth or bearer key | [U] |
| the-momentum/open-wearables `mcp/` | 2827 (platform) | 6 | 1 / 0 | stdio | self-hosted platform REST API | API key | 10k samples, `truncated` |
| soma-intelligence/open-health-sync | 77 | 19 | 12 / 0 | Streamable HTTP, stdio proxy | self-hosted Go + Postgres, Apple Health export.zip import | bearer | `limit` max 1000, cursor |
| Taxuspt/garmin_mcp | 1562 | 157 | 0 / templates | stdio, HTTP, SSE | unofficial Garmin Connect login | Garmin credentials | summary/detail pairs, profiles |
| Nicolasvegam/garmin-connect-mcp | 193 | 97 | 0 / 0 | stdio | unofficial Garmin SSO | Garmin credentials | none |
| eddmann/garmin-connect-mcp | 70 | 22 (3 write) | 6 / 3 | stdio | unofficial Garmin login | Garmin credentials | cursor, default limits |
| matin/garth-mcp-server | 65 | 30 | 0 / 0 | stdio | Garmin via garth | token env | opt-in heavy arrays |
| shashankswe2020-ux/whoop-mcp | 184 | 25 stdio / 22 HTTP | 5 / 4 | stdio, HTTP | official WHOOP API v2 | OAuth | page cap 25, cursor |
| elizabethtrykin/oura-mcp | 51 | 13 | 0 / 15 | stdio | Oura API | PAT or OAuth | none |
| akutishevsky/withings-mcp | 47 | 13 | 0 / 0 | Streamable HTTP | Withings API | OAuth + PKCE | Withings paging |
| r-huijts/strava-mcp | 509 | 26 | 0 / 0 | stdio | Strava API v3 | OAuth from chat | point budget on streams |

All rows [F] unless marked. Tool counts for neiltron (3), MetricBridge (21) and Hermes-iOS (8) were re-counted from the cloned source a second time.

## 1.2 Apple Health servers, tool by tool

### neiltron/apple-health-mcp

https://github.com/neiltron/apple-health-mcp - 579 stars, MIT, TypeScript, Node >= 22, native DuckDB binding. Last commit 2026-11-24. Tools registered in [src/server.ts](https://github.com/neiltron/apple-health-mcp/blob/ea9c6b00ca81f944e5d7ad21d561a5e14da39774/src/server.ts). [F]

- Install: `npx -y @neiltron/apple-health-mcp` with `HEALTH_DATA_DIR=/path/to/unzipped/export`.
- Data source: CSV files from the iOS app "Simple Health Export CSV". Native `export.xml` is not supported. One CSV becomes one DuckDB table.

| Tool | Parameters | Returns |
|---|---|---|
| `health_query` | `query` string, required (one DuckDB SELECT); `format` `json` / `csv` / `summary`, default `json` | `{columns, rows: [[...]], rowCount, executionTime}`. No row cap, no paging: the model must write `LIMIT`. |
| `health_report` | `report_type` `weekly` / `monthly` / `custom`, required; `start_date`, `end_date` (YYYY-MM-DD, custom only); `include_metrics` string[] from `heart_rate`, `activity`, `sleep`, `workouts`, `calories` | `{title, period, sections: [{title, data, summary}]}` with fixed avg/min/max/sum per section |
| `health_schema` | none | table list, columns, units per table, 2 sample rows, row counts, date range, query tips |

- Resources: `health://schema`, `health://tables`. Prompts: `weekly_summary`, `sleep_analysis`, `workout_progress`.
- Units: raw `unit` column, no conversion. The schema tool carries a tip to always check the unit column.
- Notable: SQL passthrough is the whole product. Timestamps lose their UTC offset on import (open issue #40). Activity report sums steps across devices, so iPhone plus Watch double counts.
- Issues: #1 a 0.87 km ride reported as 0.87 m (led to unit hints); #8 schema tool silently truncated tables to 100 rows and later answers were wrong; #9 sleep always zero; #11 workouts never loaded; #3 and #16 install failures (Node version, native DuckDB build).

### PhilipAD/health-export-mcp (MetricBridge)

https://github.com/PhilipAD/health-export-mcp - 12 stars, MIT, plain JavaScript with zero npm dependencies, Node >= 18. Last commit 2026-11-27. Tools in the `TOOLS` array of [server.mjs](https://github.com/PhilipAD/health-export-mcp/blob/df39beca805c5a4281de84ee7607467bbda260b2/server.mjs#L61). [F]

- Install: `claude mcp add health-export -- npx -y health-export-mcp`; a `.mcpb` bundle for Claude Desktop; `--demo` and `--doctor` flags.
- Data source: JSON cache files (`.health-cache.json` and about 14 siblings) that the paid MetricBridge app ($24.99 after a 7-day trial) writes to iCloud Drive or a synced folder. Daily aggregates only, no raw samples.
- Shared conventions: dates `YYYY-MM-DD`; `granularity` `auto|day|week|month|quarter|year`; `limit` default 365, max 3000, "the server rolls up rather than truncating".

| Tool | Parameters (all optional unless marked) | Returns |
|---|---|---|
| `get_mcp_status` | none | data source, counts, last data date, freshness, app store links |
| `get_freshness` | `maxAgeHours` | `state` (fresh / stale / no_data / ...), age, last data date, recommendation |
| `list_metrics` | none | `{metrics: [{name, unit, cumulative, days, firstDate, lastDate, latest}]}` |
| `get_health_metrics` | `metric`, `start`, `end`, `aggregation` `avg|sum|min|max|latest`, `granularity`, `limit`, `filterDays` | per metric: `{unit, cumulative, granularity, points: [{date, value}], aggregate, coverage}` |
| `get_trends` | `metric` required, `window` (default 7), `excludeTravelDays` | recent vs prior window: `{recent, prior, change, changePercent, direction}` |
| `compare_periods` | `metric` required, `periodA`, `periodB` or `anchor` | two aggregates and the change |
| `get_structured_export` | `metrics`, `start`, `end`, `granularity`, `limit`, `cursor` | structured JSON, paged over metrics |
| `get_intraday` | `metric` | hourly points for the last 48 hours |
| `query_health_data` | `question` required | keyword router to the two tools above, no LLM |
| `get_workouts` | `activityType`, `start`, `end`, `limit` (50, max 200), `cursor` | records, `summary: {count, byActivityType}`, `nextCursor` |
| `get_sleep_sessions` | `start`, `end`, `day` | sessions attributed to the waking day |
| `get_strength_log` | `exercise`, `start`, `end` | sets, volume, records |
| `correlate_metrics` | `metricA`, `metricB` required, `lag` 0-3, `start`, `end` | `r` (withheld below 10 pairs), means, caveat |
| `resolve_metric` | `name` required, `value`, `unit` | canonical name, unit variants, one conversion |
| `list_events`, `list_tags`, `get_profile`, `get_check_ins`, `get_cycle_context` | date filters | user-logged context from the app |
| `add_event`, `remove_event` | event fields / `id` | **write** to an agent-owned events file |

- Prompts: 23 (`daily_brief`, `weekly_review`, `doctor_visit_prep`, `sleep_quality`, `hrv_trend`, ...). Resources: none.
- Size handling: every result is returned twice (text and `structuredContent`). A global gate returns `isError` with `{error: "result_too_large", chars, budgetChars, fix}` when `text.length * 2` exceeds 100,000 chars, sized to Claude Code's default MCP output limit. It does not truncate JSON.
- Notable: no SQL. A `coverage` block in every answer. Tool descriptions run past 1,000 characters each, so `tools/list` itself is heavy. Marketing links are returned in tool output.
- Issues: 6, all closed, 5 of them release automation. No user feature requests on GitHub.

### Health Auto Export - Node bridge and built-in server

Bridge: https://github.com/HealthyApps/health-auto-export-mcp-server - 70 stars, MIT, TypeScript on `@modelcontextprotocol/sdk`. Last commit 2026-05-04. Not on npm: clone and build. Tools in [src/server.ts](https://github.com/HealthyApps/health-auto-export-mcp-server/blob/8340c7eee476b685afa271e09f7471e41cd2e290/src/server.ts). [F]

Every tool requires `start` and `end` as strings like `2025-01-18 00:00:00 -0500`.

| Tool | Extra parameters | Notes |
|---|---|---|
| `get_health_metrics` | `metrics` (comma-separated, empty = all), `interval` `minutes` / `hours` / `days`, `aggregate` boolean | 78 snake_case metric names in docs |
| `get_workouts` | `includeMetadata`, `includeRoutes` (default false), `metadataAggregation` `seconds` / `minutes` | routes are opt-in |
| `get_symptoms`, `get_state_of_mind`, `get_medications`, `get_cycle_tracking`, `get_ecg`, `get_heart_notifications` | none | |

- Returns: the app's JSON pretty-printed as one text block. No cap, no paging, errors as plain text.
- Limits: the iPhone app must be unlocked and in the foreground on the same Wi-Fi; Premium required; no TLS or auth on TCP.
- README warning: "Keep in mind Claude's context window limitations when using MCP."
- Issue #1: before v1.0.0 the tools had names with spaces and made the model pass host, port and raw JSON-RPC.

Built-in server [D]: [vendor help page](https://help.healthyapps.dev/en/health-auto-export/automations/server-connection/), [vendor blog](https://www.healthyapps.dev/blog/apple-health-mcp-server-ai-tools).

- Streamable HTTP at `http://{LAN_IP}:9000/mcp` with `Authorization: Bearer <token>`; optional HTTPS with a locally generated CA.
- Install per docs: `claude mcp add --transport http health-auto-export http://192.168.1.42:9000/mcp --header "Authorization: Bearer <token>"`. Claude Desktop goes through `mcp-remote`.
- The docs do not publish a tool table for HTTP. They say "HTTP always uses get_* tool names". The eight names above are documented only for TCP, so the HTTP list is an inference [U].
- The server stops when the app is backgrounded.

### dylan-buck/Hermes-iOS

https://github.com/dylan-buck/Hermes-iOS - 130 stars, MIT, Swift app + Python relay + Python connector (FastMCP). Last commit 2026-10-02. Tools in [mcp_server.py](https://github.com/dylan-buck/Hermes-iOS/blob/359e6e37c149592cb107f4bbb96d9e4957cb211f/connector/src/hermes_mobile_connector/mcp_server.py). [F]

"One MCP tool" in the repo tagline means one MCP server. It registers 8 tools:

| Tool | Parameters | Returns |
|---|---|---|
| `get_health_summary` | none | latest value per metric with `unit`, `ageSeconds`, `stale` |
| `get_health_metric` | `metric` required, `since` (ISO 8601), `limit` (50) | samples newest first |
| `get_health_metrics_list` | none | discovery: metric, latest value, unit |
| `get_user_location` | none | coordinates, address, `stale` |
| `get_location_history` | `since`, `limit` (50) | locations newest first |
| `get_user_activity` | none | stationary / walking / running / ... |
| `get_sensor_schema` | none | `CREATE TABLE` statements |
| `query_sensor_data` | `sql` required, `limit` (100, max 1000) | SELECT on a read-only SQLite connection |

- 11 health metrics only. No workouts list, no HRV, no sleep stages. 90-day retention.
- Install is a venv plus a setup wizard that writes `mcp_servers.hermes_mobile` into `~/.hermes/config.yaml`. Issue #5 was that wizard resolving the binary outside the venv.

### the-momentum/apple-health-mcp-server

https://github.com/the-momentum/apple-health-mcp-server - 289 stars, MIT, Python FastMCP. Last functional change January 2026. [F]

- Data source: Apple `export.xml`, pre-imported into DuckDB or Elasticsearch. Clone plus Docker or uv; no package.
- Tools per backend, all exposed at once: `get_health_summary_duckdb`, `search_health_records_duckdb` (nested `params` with `record_type`, `date_from`, `date_to`, `value_min`, `value_max`, `limit` default 10), `get_statistics_by_type_duckdb`, `get_trend_data_duckdb` (`record_type`, `interval` `day|week|month|year`), `search_values_duckdb`; the same five with `_es`; `get_xml_structure`, `search_xml_content`, `get_xml_by_type`.
- Issues are the clearest demand signal in the set:
  - #8 (open) "Result too long, truncated to 100000 characters" - raw record search overflows the client. One user has 4.9M records.
  - #21 (open) the model fetched 1,000 raw step rows to compute a daily average, and per-device grouping broke.
  - #38 (open) "Inefficient use of tools" - no right-sized tool for "How long was my most recent run?".
  - #22, #23 duplicated step records across devices.
  - #37 (open) strength workouts not returned.
  - #6 (open) one-click install blocked on needing Python and uv on the user's machine.

### jefflitt1/health4ai

https://github.com/jefflitt1/health4ai - 12 stars, MIT, Python FastMCP, PyPI `health4ai`. Last commit 2026-11-25. [F]

Tools: `get_health_summary(days=7)`, `get_sleep(days=7)`, `get_hrv_trend(days=30)`, `query_metric(metric_type, days=7, limit=200)`, `get_workouts(days=30, limit=20)`, `get_workout_details(workout_uuid, cursor, limit)`, `get_workout_routes(workout_uuid, cursor, limit, splits)`, `get_daily_snapshot(date)`, `get_long_term_trend(metric_type, months=24)`, `get_coaching_brief()`, `search_records(...)`, `get_metric_stats(metric_type, days=90)`, `compare_periods(...)`.

- Routes and workout details are off unless an env flag is set.
- No discovery tool: the model must already know raw HealthKit identifiers.
- A `data_status` block separates "never recorded" from "empty", because iOS reports a denied read permission as empty.
- Merged fixes read like a bug catalogue for this kind of server: rows lost to fixed caps (#39), sleep nights cut at the window edge (#50), 7-day figures that did not cover 7 days (#64), sleep night dating (#65), weight in mixed units (#68).
- Requests: #54 full running export (routes, splits, cadence), #19 sleep stages with start/end and individual heart-rate readings.

## 1.3 Hosted products

### telo

Sources [D]: https://telo.health/apple-health-mcp, https://telo.health/developers/api, https://telo.health/api/v1/openapi.json. Registry entry `health.telo/telo` [F]. The mcpservers.org catalog page returned a bot challenge and was not read.

- Endpoint `https://telo.health/mcp`, Streamable HTTP, OAuth with a telo account.
- Data lives on telo's servers (Cloudflare named); PostHog analytics without health values. Free tier is the last 7 days; Pro is US$49/year.
- GPS routes and raw samples are not uploaded. Intraday heart rate is hourly avg/min/max.

| Tool | Published description |
|---|---|
| `data_status` | what has synced and how recent it is |
| `list_metrics`, `query_daily` | any daily metric by day, week or month |
| `sessions` | nights with sleep stages and overnight vitals, and workouts |
| `workout_detail` | heart rate zones, laps and splits |
| `derived_metrics` | training load, HRV and resting heart rate baselines |
| `intraday` | heart rate by hour |
| `food_log` | logged foods grouped into meals |
| `create_workout_plan`, `workout_plans`, `cancel_workout_plan`, `pin_card`, `pin_countdown`, `edit_card`, `arrange_home`, `mark_date`, `report_gap` | **write** / product surface |

MCP input schemas are not published. The REST API is documented as returning "the same JSON payload as its MCP read tool", so its parameters are the best public proxy [U for exact MCP names]:

- `query_daily`: `metrics` (array, required), `from`, `to` (required), `granularity` `day|week|month`.
- `sessions`: `kind` `sleep|workout` (required), `from`, `to`, `activity`, `granularity` `session|week`.
- `workout_detail`: `uuid` (required), `metrics`, `offset`, `limit` (360, max 500).
- Row shape: `{period, metric, unit, value, aggregation, days_present, days_expected}` plus `truncated`.
- Caps: 500 rows per read; on `truncated: true` the caller is told to discard and narrow. Missing buckets are absent, not zero.

### Somvia

Sources [D]: https://somvia.app/, https://somvia.app/apple-health-mcp, https://somvia.app/privacy. Registry entry `app.somvia/health` v0.3.0 [F].

- Endpoint `https://somvia.app/mcp`, Streamable HTTP. OAuth (Sign in with Apple) for GUI clients, an app-issued bearer key for headless agents such as Hermes and OpenClaw.
- Only two tool names appear in any vendor material: `health_get_daily_summary` and `health_list_workouts`. The full list, parameters and return shapes are not published [U].
- Described as three layers: daily measurements, workout summaries, workout series including route.
- Hosted sync and agent access need Pro, "from $4.99 a month"; storage provider and region are not named.

## 1.4 Other wearable servers with adoption

**the-momentum/open-wearables `mcp/`** (2827 stars for the platform, MIT, Python) [F] - https://github.com/the-momentum/open-wearables/tree/main/mcp

| Tool | Parameters |
|---|---|
| `get_users` | `search`, `limit` (10) |
| `get_activity_summary`, `get_sleep_summary`, `get_menstrual_cycles` | `user_id`, `start_date`, `end_date` (all required) |
| `get_workout_events` | same plus `workout_type` |
| `get_timeseries` | `user_id`, `start_time`, `end_time`, `types` (required); `resolution` `raw|1min|5min|15min|1hour|1day|1week|1month` |

Server `instructions` inject today's date and tell the model to default to 14 days. `get_timeseries` stops at 10,000 samples and sets `truncated`. Issues: #575 no body/vitals tool; #1888 sleep summary omits stages; #1663 duplicates across providers.

**soma-intelligence/open-health-sync** (77 stars, AGPL-3.0, Go) [F] - https://github.com/soma-intelligence/open-health-sync

19 read-only tools sharing `start` / `end` (end exclusive), `cursor`, `limit` (100, max 1000) and `view` `merged|all`: `list_users`, `list_quantity_types`, `get_samples`, `get_category_samples`, `get_sleep`, `get_workouts`, `get_workout_route`, `get_nutrition`, `get_daily`, `get_rr_intervals`, `get_hrv`, `get_menstrual_cycles`, `get_ecg_recordings`, `get_sample_stats` (`interval` `hour|day`, `tz`), `get_coverage`, `get_tags`, `get_lab_results`, `list_connections`, `list_webhooks`. Returns `{records, next_cursor, truncated}`. Its docs warn that a 1,000-row page is 500 KB or more and steer agents to `get_daily`. `view=merged` exists so nothing counts twice.

**Taxuspt/garmin_mcp** (1562 stars, MIT, Python) [F] - https://github.com/Taxuspt/garmin_mcp

157 tools in 16 modules: activity management (23), health and wellness (33), training (18), workouts (15), nutrition (15), challenges (9), devices (7), profile (6), workout builders (6), weight (5), courses (5), activity analysis (5), gear (3), data management (3), women's health (3), calendar (1). 49 are additive or destructive.

- Health tools take `date` (required) or `start_date` + `end_date`; weekly tools take `end_date` + `weeks`.
- Size is handled by paired tools with sizes written in the docstrings: `get_sleep_data` (~50 KB) vs `get_sleep_summary` (~350 bytes); `get_heart_rates` (~25 KB) vs `get_heart_rates_summary`.
- `GARMIN_TOOL_PROFILE` (`minimal`, `health`, `activities`, ...) was added because the tool list "burns context" (#336). #14 asked for the sleep summary tool. #331 found JSON emitted twice (text plus `structuredContent`). #504: a mean included the partial current day. Most issue volume is Garmin login (MFA, 429s).

**Nicolasvegam/garmin-connect-mcp** (193 stars, TypeScript) [F] - 97 tools, one per endpoint, `npx -y @nicolasvegam/garmin-connect-mcp`. Parameters are `{date?}` defaulting to today, or `{startDate, endDate}`. Returns raw Garmin JSON with no truncation. `get_steps` and `get_steps_chart` call the same endpoint. `get_daily_health_snapshot` bundles about 11 endpoints.

**eddmann/garmin-connect-mcp** (70 stars, MIT, Python) [F] - 22 tools built around `query_*` with `date` / `start_date` / `end_date`, `cursor`, `limit` and `unit: metric|imperial`. `date` accepts `today` and `yesterday`. Open PR #7 adds `summary_only` because time-series arrays are "90%+ of response size".

**matin/garth-mcp-server** (65 stars, MIT, Python) [F] - 30 tools with a look-back convention: `daily_sleep(end_date, days=1)`, `weekly_steps(end_date, weeks=1)`, `nightly_sleep(end_date, nights=1, sleep_movement=False)`. Heavy arrays are off by default. `get_connectapi_endpoint(endpoint)` is a raw passthrough.

**shashankswe2020-ux/whoop-mcp** (184 stars, MIT, TypeScript) [F] - `npx -y whoop-ai-mcp@latest setup --client=claude-desktop` (also `claude-code`, `cursor`, `openclaw`, ...).

- Collections: `get_recovery_collection`, `get_sleep_collection`, `get_workout_collection`, `get_cycle_collection` with `start`, `end`, `limit` (1-25, default 10), `nextToken`.
- By id: `get_sleep_by_id`, `get_workout_by_id`, `get_cycle_by_id`.
- Analytics: `get_today`, `get_weekly_summary`, `compare_periods`, `get_trend(metric, days 7-90)`, `get_calendar`, `get_baselines`, `get_sleep_debt`.
- Returns text JSON plus `structuredContent` validated against a zod `outputSchema`. That strictness is its main open bug: #303 (a `timezone_offset: "Z"` value fails validation and breaks four tools), #276, #251 (Claude Desktop rejected the output schema).
- #97 questions resources exposing health data as ambient context without a per-read decision.

**elizabethtrykin/oura-mcp** (51 stars, unmaintained since 2025-03) [F] - 13 tools generated from the endpoint list, all `{startDate, endDate}`: `get_daily_activity`, `get_daily_readiness`, `get_daily_sleep`, `get_sleep`, `get_sleep_time`, `get_workout`, `get_session`, `get_daily_spo2`, `get_rest_mode_period`, `get_daily_stress`, `get_daily_resilience`, `get_daily_cardiovascular_age`, `get_vO2_max`. Raw Oura JSON, no caps. **tomekkorbak/oura-mcp-server** (38 stars) has 6 tools: three `get_*_data(start_date, end_date)` and three zero-argument `get_today_*` twins.

**akutishevsky/withings-mcp** (47 stars, MIT, TypeScript) [F] - hosted by the author at `withings-mcp.com/mcp`, 13 tools mirroring the Withings API (`get_sleep_summary`, `get_sleep`, `get_hrv`, `get_measures`, `get_workouts`, `get_activity`, `get_intraday_activity`, ...) with native parameter names such as `startdateymd`. It writes a per-tool analytics row to the author's database.

**r-huijts/strava-mcp** (509 stars, MIT, TypeScript) [F] - 26 kebab-case tools. `get-activity-streams` takes `resolution`, `points_per_page` (100) and `max_points`: the only explicit point budget for sample streams in the set. Issue #14: the client became "almost unusably slow" after pulling streams.

## 1.5 What recurs, what users ask for, what is noise

**Recurring tool shapes** [F from the inventory, grouping is I]:

| Shape | Seen in | Typical name |
|---|---|---|
| Status and discovery | MetricBridge, telo, open-health-sync, neiltron, Hermes-iOS | `list_metrics`, `data_status`, `get_coverage`, `health_schema` |
| Daily metrics over a range with a bucket | telo, MetricBridge, open-wearables, open-health-sync, momentum | `query_daily`, `get_health_metrics`, `get_daily`, `get_trend_data` |
| One-day snapshot | health4ai, Nicolasvegam, whoop, Somvia | `get_daily_snapshot`, `get_today`, `health_get_daily_summary` |
| Sleep, summary vs detail | Taxuspt, Withings, telo, open-health-sync | `get_sleep_summary` / `get_sleep` |
| Workouts list, then detail by id | nearly all | `get_workouts` + `get_workout_by_id` / `workout_detail` |
| Workout route as a separate, gated call | health4ai, open-health-sync, HAE | `get_workout_routes`, `includeRoutes=false` |
| Raw samples | open-health-sync, open-wearables, Garmin `*_data` | `get_samples`, `get_timeseries` |
| Period comparison and baselines | MetricBridge, whoop, health4ai, telo | `compare_periods`, `get_baselines` |
| SQL passthrough | neiltron, Hermes-iOS only | `health_query`, `query_sensor_data` |

**Parameter conventions:** `start_date` / `end_date` as `YYYY-MM-DD` is the majority; `date` for a single day; `days` / `weeks` look-back with an `end_date` anchor is the common alternative; `granularity` or `interval` of day/week/month; `cursor` + `limit` for lists. Timezone is almost never a parameter, and date bugs show up in most trackers.

**What users ask for or complain about:**

1. Right-sized aggregation, so the model does not pull raw rows to compute an average (momentum #21, #38; Taxuspt #14; eddmann PR #7).
2. No context overflow and no silent truncation (momentum #8; neiltron #8; health4ai #39, #49, #50; strava #14).
3. Units stated with every value (neiltron #1; health4ai #68; Taxuspt #187).
4. No double counting across devices (momentum #21, #22, #23; open-wearables #1663).
5. Correct local days and sleep nights (neiltron #40; health4ai #65; Taxuspt #39, #504).
6. Deeper workouts: splits, zones, routes (health4ai #54; momentum #37; neiltron #11).
7. Sleep stages, not only totals (open-wearables #1888; health4ai #19).
8. "No data" distinguished from "not shared" (health4ai `data_status`).
9. Install that works first time (neiltron #3, #16; momentum #6; Hermes-iOS #5; all Garmin login issues).
10. Use from claude.ai and other remote clients (Taxuspt #62; open-wearables HTTP PRs).

**Noise for a read-only data server** [I]:

- Write tools: 49 of Taxuspt's 157, telo's home-screen tools, MetricBridge `add_event`.
- One tool per vendor endpoint, and zero-argument `get_today_*` twins of range tools.
- Meta tools exposed to the model: `get-server-version`, `check_auth_status`, `report_gap`, quickstart and demo tools.
- Natural-language routers (`query_health_data`) that duplicate what the model already does.
- Large prompt libraries: 23 prompts in MetricBridge with no visible user demand.
- Derived scores (readiness, training load, sleep debt). They need a defended method and invite medical-sounding claims.
- SQL passthrough. It moves unit handling, deduplication and row limits onto the model, and its two adopters carry the unit and truncation bugs listed above.

## Appendix A - full tool-name lists

Names are verbatim from source at the commits read on 2026-11-28 [F]. Apple Health servers are listed in full in section 1.2.

**Taxuspt/garmin_mcp (157)**

- activity_management (23): `get_activities_by_date`, `get_activities_fordate`, `get_activity`, `set_activity_name`, `set_activity_type`, `set_activity_description`, `set_activity_event_type`, `set_perceived_effort`, `set_activity_feel`, `get_activity_splits`, `get_activity_typed_splits`, `get_activity_split_summaries`, `get_activity_weather`, `get_activity_hr_in_timezones`, `get_activity_power_in_timezones`, `get_activity_gear`, `get_activity_exercise_sets`, `set_activity_exercise_sets`, `count_activities`, `get_activities`, `create_manual_activity`, `delete_activity`, `get_activity_types`
- health_wellness (33): `get_stats`, `get_stats_range`, `get_energy_balance`, `get_user_summary`, `get_body_composition`, `get_stats_and_body`, `get_steps_data`, `get_daily_steps`, `get_training_readiness`, `get_body_battery`, `get_body_battery_events`, `get_blood_pressure`, `get_floors`, `get_rhr_day`, `get_heart_rates`, `get_heart_rates_summary`, `get_hydration_data`, `get_sleep_data`, `get_sleep_summary`, `get_sleep_summary_range`, `get_stress_data`, `get_stress_summary`, `get_respiration_data`, `get_respiration_summary`, `get_spo2_data`, `get_all_day_stress`, `get_all_day_events`, `get_lifestyle_logging_data`, `get_weekly_steps`, `get_weekly_stress`, `get_weekly_intensity_minutes`, `get_morning_training_readiness`, `get_recovery_time_remaining`
- training (18): `get_progress_summary_between_dates`, `get_hill_score`, `get_endurance_score`, `get_training_effect`, `get_hrv_data`, `get_fitnessage_data`, `get_training_status`, `get_cycling_ftp`, `get_lactate_threshold`, `request_reload`, `get_training_load_trend`, `get_training_load_balance`, `get_hrv_trend`, `get_vo2max_trend`, `get_respiration_trend`, `get_running_tolerance`, `get_running_tolerance_trend`, `get_acclimation`
- user_profile (6): `get_full_name`, `get_unit_system`, `get_user_profile`, `get_userprofile_settings`, `get_heart_rate_zones`, `set_heart_rate_zones`
- devices (7): `get_devices`, `get_device_last_used`, `get_device_settings`, `get_primary_training_device`, `get_device_solar_data`, `get_device_alarms`, `push_workout_to_device`
- gear_management (3): `get_gear`, `add_gear_to_activity`, `remove_gear_from_activity`
- weight_management (5): `get_weigh_ins`, `get_daily_weigh_ins`, `delete_weigh_ins`, `add_weigh_in`, `add_weigh_in_with_timestamps`
- challenges (9): `get_goals`, `get_personal_record`, `get_earned_badges`, `get_adhoc_challenges`, `get_available_badge_challenges`, `get_badge_challenges`, `get_non_completed_badge_challenges`, `get_race_predictions`, `get_inprogress_virtual_challenges`
- workouts (15): `get_workouts`, `get_workout_by_id`, `download_workout`, `upload_workout`, `upload_workouts`, `delete_workout`, `delete_workouts`, `get_scheduled_workouts`, `get_garmin_coach_workouts`, `get_training_plan_workouts`, `schedule_workout`, `schedule_workouts`, `reschedule_workout`, `unschedule_workout`, `unschedule_workouts`
- data_management (3): `add_body_composition`, `set_blood_pressure`, `add_hydration_data`
- womens_health (3): `get_pregnancy_summary`, `get_menstrual_data_for_date`, `get_menstrual_calendar_data`
- nutrition (15): `get_nutrition_daily_food_log`, `get_nutrition_summary_between_dates`, `get_nutrition_daily_meals`, `get_nutrition_daily_settings`, `set_nutrition_daily_settings`, `search_foods`, `get_custom_foods`, `get_custom_food_serving_units`, `create_custom_food`, `update_custom_food`, `delete_custom_food`, `log_custom_food`, `log_food`, `delete_food_log`, `upsert_and_log`
- workout_builders (6): `create_walk_run_workout`, `create_run_workout`, `create_run_interval_workout`, `create_z2_walk_workout`, `create_strength_workout`, `schedule_week`
- courses (5): `get_courses`, `get_course_details`, `download_course_gpx`, `upload_course`, `delete_course`
- activity_analysis (5): `get_activity_fit_messages`, `get_activity_fit_data`, `get_power_duration_curve`, `download_activity_file`, `set_fit_download_dir`
- calendar_events (1): `get_calendar_events`

**Nicolasvegam/garmin-connect-mcp (97)**

- activities (16): `get_activities`, `get_activities_by_date`, `get_last_activity`, `count_activities`, `get_activity`, `get_activity_details`, `get_activity_splits`, `get_activity_weather`, `get_activity_hr_zones`, `get_activity_exercise_sets`, `get_activity_types`, `get_activity_gear`, `get_activity_typed_splits`, `get_activity_split_summaries`, `get_activity_power_in_timezones`, `get_progress_summary`
- health (14): `get_daily_summary`, `get_steps`, `get_steps_chart`, `get_heart_rate`, `get_resting_heart_rate`, `get_stress`, `get_body_battery`, `get_body_battery_events`, `get_respiration`, `get_spo2`, `get_intensity_minutes`, `get_floors`, `get_hydration`, `get_daily_events`
- range (7): `get_sleep_data_range`, `get_hrv_range`, `get_stress_range`, `get_spo2_range`, `get_respiration_range`, `get_training_readiness_range`, `get_vo2max_range`
- sleep (2): `get_sleep_data`, `get_sleep_data_raw`
- snapshot (1): `get_daily_health_snapshot`
- trends (4): `get_daily_steps_range`, `get_weekly_steps`, `get_weekly_stress`, `get_weekly_intensity_minutes`
- body (5): `get_body_composition`, `get_latest_weight`, `get_daily_weigh_ins`, `get_weigh_ins`, `get_blood_pressure`
- performance (11): `get_vo2max`, `get_training_readiness`, `get_training_status`, `get_hrv`, `get_endurance_score`, `get_hill_score`, `get_race_predictions`, `get_fitness_age`, `get_personal_records`, `get_lactate_threshold`, `get_cycling_ftp`
- wellness (4): `get_menstrual_calendar_data`, `get_menstrual_data_for_date`, `get_pregnancy_summary`, `get_lifestyle_logging_data`
- profile (15): `get_user_profile`, `get_user_settings`, `get_devices`, `get_device_settings`, `get_device_last_used`, `get_primary_training_device`, `get_device_solar_data`, `get_gear`, `get_gear_stats`, `get_goals`, `get_earned_badges`, `get_workouts`, `get_workout`, `get_gear_activities`, `get_gear_defaults`
- training (4): `get_training_plans`, `get_training_plan_by_id`, `get_adaptive_training_plan_by_id`, `get_scheduled_workout_by_id`
- challenges (6): `get_available_badges`, `get_adhoc_challenges`, `get_badge_challenges`, `get_available_badge_challenges`, `get_non_completed_badge_challenges`, `get_inprogress_virtual_challenges`
- write (8): `set_activity_name`, `create_manual_activity`, `delete_activity`, `add_weigh_in`, `set_hydration`, `set_blood_pressure`, `add_gear_to_activity`, `remove_gear_from_activity`

**eddmann/garmin-connect-mcp (22)**

- Read (19): `query_activities`, `get_activity_details`, `get_activity_social`, `compare_activities`, `find_similar_activities`, `query_health_summary`, `query_sleep_data`, `query_heart_rate_data`, `query_activity_metrics`, `query_devices`, `query_gear`, `get_user_profile`, `query_goals_and_records`, `query_challenges`, `analyze_training_period`, `get_performance_metrics`, `get_training_effect`, `query_weight_data`, `query_womens_health`
- Write (3): `manage_weight_data`, `manage_workouts`, `log_health_data`
- Resources: `garmin://athlete/profile`, `garmin://training/readiness`, `garmin://health/today`. Prompts: `analyze_recent_training`, `sleep_quality_report`, `training_readiness_check`, `activity_deep_dive`, `compare_recent_runs`, `health_summary`.

**matin/garth-mcp-server (30)**

`daily_sleep`, `daily_steps`, `daily_hrv`, `hrv_data`, `daily_stress`, `daily_body_battery`, `daily_hydration`, `daily_intensity_minutes`, `weekly_steps`, `weekly_stress`, `weekly_intensity_minutes`, `nightly_sleep`, `user_profile`, `user_settings`, `get_activities`, `get_activities_by_date`, `get_activity_details`, `get_activity_splits`, `get_activity_weather`, `get_body_composition`, `get_respiration_data`, `get_spo2_data`, `get_blood_pressure`, `get_devices`, `get_device_settings`, `get_gear`, `get_gear_stats`, `monthly_activity_summary`, `snapshot`, `get_connectapi_endpoint`

**shashankswe2020-ux/whoop-mcp (25 on stdio)**

`get_profile`, `get_body_measurement`, `get_today`, `get_recovery_collection`, `get_sleep_collection`, `get_workout_collection`, `get_cycle_collection`, `get_sleep_by_id`, `get_workout_by_id`, `get_cycle_by_id`, `get_weekly_summary`, `compare_periods`, `get_trend`, `get_calendar`, `get_baselines`, `get_sleep_debt`, `get_hyrox_session_report`, `get_hyrox_performance`, `get_triathlon_performance`, `get_race_readiness`, `audit_performance_data`, `verify_claim`, and stdio-only local-file writers `log_race_result`, `annotate_workout`, `open_performance_dashboard`.

Resources: `whoop://v2/user/recovery/latest`, `whoop://v2/user/sleep/latest`, `whoop://v2/user/cycle/latest`, `whoop://v2/user/profile`. Prompts: `weekly_health_review`, `sleep_analysis`, `recovery_trend`, `workout_recap`, `health_check`.

**akutishevsky/withings-mcp (13)**

`get_sleep_summary`, `get_sleep`, `get_hrv`, `get_measures`, `get_workouts`, `get_activity`, `get_intraday_activity`, `list_heart_records`, `list_stetho_records`, `get_heart_signal`, `get_stetho_signal`, `get_user_devices`, `get_user_goals`

**r-huijts/strava-mcp (26)**

`connect-strava`, `disconnect-strava`, `check-strava-connection`, `get-athlete-profile`, `get-athlete-stats`, `get-athlete-zones`, `get-athlete-shoes`, `get-recent-activities`, `get-all-activities`, `get-activity-details`, `get-activity-streams`, `get-activity-laps`, `get-activity-photos`, `list-athlete-clubs`, `list-starred-segments`, `get-segment`, `explore-segments`, `star-segment`, `get-segment-effort`, `list-segment-efforts`, `get-segment-leaderboard`, `list-athlete-routes`, `get-route`, `export-route-gpx`, `export-route-tcx`, `get-server-version`

**Lower-adoption servers, names only**

- ctvidic/whoop-mcp-server (30 stars, 16 tools): `get_cycles`, `get_recoveries`, `get_sleeps`, `get_workouts`, `get_strains`, `get_average_strain`, `get_latest_cycle`, `get_latest_recovery`, `get_cycle_by_id`, `get_recovery_by_id`, `get_sleep_by_id`, `get_workout_by_id`, `get_strain_by_id`, `get_user_body_measurements`, `check_auth_status`, `get_team_members`
- tomekkorbak/oura-mcp-server (38 stars, 6 tools): `get_sleep_data`, `get_readiness_data`, `get_resilience_data`, `get_today_sleep_data`, `get_today_readiness_data`, `get_today_resilience_data`

---

# Part 2 - Spec for the Pulse Commit MCP server

## 2.1 Goal

Let an AI agent answer questions about a user's Pulse Commit export (one day, a range, a workout, an intraday series) in one or two tool calls with bounded output, from the export the user already owns. No new data leaves the user's machine or GitHub account.

What it adds over the existing [SKILL.md](https://github.com/gaiverrr/pulsecommit/blob/main/docs/guides/skills/pulse-commit-health/SKILL.md) [I]:

- A 30-day or 365-day trend is one call and one compact table instead of 30 to 365 file reads in context.
- It works in clients with no filesystem or git, such as Claude Desktop.
- The server knows the schema: units, missing-vs-zero, partial days, the major-version rule.

## 2.2 The data it reads (schema 1.0)

All [F], read from `Packages/HealthCore` and `PulseCommit/HealthKitAdapter/Categories` on 2026-11-28.

**Layout** (`SnapshotFileSetBuilder`, `WorkoutFilesSerializer`, `GitHubSink.applySubdir`):

```
[<subdir>/]<YYYY-MM-DD>/
  summary.json
  summary.md
  samples/<category>.json
  workouts/<id>-<type-slug>.json
  routes/<id>-<type-slug>.gpx        only when the workout has a route
```

- The folder name is the local day in the export's `timezone`. `<type-slug>` is the workout type with underscores replaced by hyphens (`outdoor_run` becomes `outdoor-run`).
- JSON is pretty-printed with sorted keys. Timestamps are ISO 8601 UTC ending in `Z`, no fractional seconds.
- Commits use `base_tree`, so a re-export of a day adds and replaces files but never deletes one. A stale workout or sample file can stay in a day folder. The server must treat `summary.json` as the authority for what the day contains [I]:
  - Workout ids are resolved from `summary.json` `workouts`. A file in `workouts/` or `routes/` whose id is not in the summary is ignored.
  - A sample file is offered and opened only if its category is not in that day's `unavailable_categories`. A sample file for a category with no entry in `metrics` is still valid (raw samples can exist without a summary value), so the directory listing decides the rest.

**`summary.json`** (`SummaryJSONSerializer`), keys in snake_case:

```json
{
  "schema_version": "1.0",
  "date": "2026-05-14",
  "timezone": "UTC",
  "generated_at": "2026-05-14T22:30:12Z",
  "latest_sample_at": "2026-05-14T22:08:00Z",
  "device": "iPhone 15 Pro",
  "app_version": "1.0.0",
  "unavailable_categories": [],
  "metrics": { "steps": { "total": 12483, "unit": "count" } },
  "workouts": [ { "id": "7f3a", "type": "outdoor_run", "start_date": "2026-05-14T07:00:00Z",
                  "end_date": "2026-05-14T07:38:00Z", "duration_minutes": 38, "distance_km": 6.2,
                  "active_energy_kcal": 410, "avg_hr": 152, "max_hr": 174, "has_route": true } ],
  "state_of_mind": []
}
```

Illustrative: the keys are the serializer's, the values follow the fixture in `SnapshotFileSetBuilderTests` with `latest_sample_at` added. That field is optional.

**Metric catalog** (category, keys, unit string as emitted):

| Category | Keys | `unit` in export |
|---|---|---|
| `steps` | `total` | `count` |
| `active_energy` | `total` | `kcal` |
| `distance_walking_running` | `total` | `km` |
| `activity_rings` | `stand_hours`, `exercise_minutes` | `mixed` |
| `heart_rate` | `avg`, `max` | `count/min` |
| `resting_heart_rate` | `value` | `bpm` |
| `hrv_sdnn` | `avg`, `sample_count` | `ms` |
| `vo2_max` | `value` | `ml/kg·min` |
| `respiratory_rate` | `sleep_avg`, `sample_count` | `breaths/min` |
| `sleep` | `duration_minutes`, `stage_deep`, `stage_rem`, `stage_core`, `stage_awake`, `sleep_start`, `sleep_end` | `min` |
| `body_mass` | `value` | `kg` |
| `wrist_temperature` | `avg_c`, `baseline_c`, `deviation_c`, `sample_count`, `baseline_nights`, `baseline_window_days`, `baseline_minimum_nights`, `baseline_method`, `source_name`, `source_bundle_id` | `degC` |
| `nutrition` | `energy_kcal`, `protein_g`, `carbs_g`, `fat_g`, `fiber_g`, `sugar_g`, `water_ml`, `caffeine_mg` | `mixed` |
| `state_of_mind` | `count`, `avg_valence` | `entries` |
| `workouts` | `count` | `workouts` |

Consequences for the server:

- The unit sits once per category, and it is `mixed` for two categories. Some keys under a unit are not in that unit (`sample_count` under `ms`, `sleep_start` under `min`). The server needs a per-key unit table.
- Heart rate uses `count/min` while resting heart rate uses `bpm`. Both mean beats per minute.
- Several values are strings (`sleep_start`, `baseline_method`, `source_name`), so not every key can be trended.
- These keys and units are produced in the app target, not in `HealthCore`. That matters for fixtures (section 2.12).

**Workouts** (`WorkoutFilesSerializer`): `workouts/<id>-<slug>.json` has `schema_version` plus the same fields as the summary entry: `id`, `type`, `start_date`, `end_date`, `duration_minutes`, `duration_seconds`, `distance_km`, `distance_meters`, `average_pace_seconds_per_km`, `average_speed_kph`, `active_energy_kcal`, `avg_hr`, `max_hr`, `heart_rate_zones` (`lower_bounds_bpm`, `seconds_by_zone`, `active_seconds`, `method`), `recorded_intervals` (`kind` `lap|segment`, `start_date`, `end_date`, `duration_seconds`), `has_route`. Optional fields are absent when not recorded. Types: `outdoor_run`, `indoor_run`, `outdoor_cycling`, `indoor_cycling`, `functional_strength_training`, `traditional_strength_training`, `walking`, `hiking`, `yoga`, `swimming`, `other`.

**Routes** (`GPXEncoder`): GPX 1.1, one `<trk>`, one `<trkseg>`, `<trkpt lat lon>` with optional `<ele>` and a `<time>`.

**Raw samples** (`SamplesJSONSerializer`): `{ "schema_version", "category", "samples": [...] }`. Sample keys are camelCase, unlike the summary:

- Quantity: `categoryId`, `startDate`, `endDate`, `value`, `unit`, `sourceName`, `sourceBundleId`.
- Category (sleep): the same without `unit`, with integer `value` and a `metadata` string map. `value` is the raw `HKCategoryValueSleepAnalysis` number. Apple's enum is 0 in bed, 1 asleep unspecified, 2 awake, 3 core, 4 deep, 5 REM [U until pinned by a fixture].
- `samples/activity_rings.json` and `samples/nutrition.json` hold sub-ids in `categoryId` (`activity_rings.stand`, `nutrition.protein`).
- `samples/workouts.json` embeds the whole workout under `workout` with camelCase keys, **including the `route` array with `lat` and `lon` for every point**. `WorkoutsCategory.fetch` fills `route` before the sample is serialized, and `WorkoutDTO` encodes it with its synthesized `Codable`. The server must never return this file's contents. This also matters outside the server: an agent following SKILL.md that opens `samples/workouts.json` reads the route even when it never opens `routes/*.gpx`.
- Raw samples are per source and are not deduplicated. Summing raw `steps` across iPhone and Watch double counts. The summary total is the deduplicated one.
- Raw samples are bucketed by start time. Sleep in the summary belongs to the wake date, so a night's stages before midnight sit in the previous day's `samples/sleep.json`.

## 2.3 Decisions

### Name

`pulsecommit-mcp` for the npm package and the binary; MCP server name `pulsecommit`. [I]

- It matches the repo name and the existing `pulsecommit-webhook-receiver`.
- Tool names stay unprefixed (`get_day`), because clients already namespace by server (`mcp__pulsecommit__get_day`).
- npm name availability was not checked: see open questions.

### Where it lives

A `mcp/` subdirectory of the public `gaiverrr/pulsecommit` repo. [I]

| | Subdirectory | Separate repo |
|---|---|---|
| Schema drift | A serializer change, its fixtures and the server fix land in one PR | Two PRs across repos; drift shows up after release |
| Fixtures | The Swift test that generates them sits next to the serializers | Fixtures must be copied or vendored |
| Docs | README and `docs/guides` link by relative path | Cross-repo links |
| CI | A second job on a Linux runner with a path filter; the app job keeps its macOS runner | Own workflow, simpler |
| Release | Tag prefix `mcp-v*` to keep app and server versions apart | Plain tags |
| Discoverability | The repo's stars and issues are shared | A dedicated repo name is easier to find in MCP directories |

The prior research note suggested a separate repo and the webhook receiver is one. The receiver is a deployable with its own Cloudflare config and shares no schema logic; this server's main risk is schema drift, which the monorepo addresses directly. This reverses that note, so it is listed as an owner question.

### Language and runtime

TypeScript on `@modelcontextprotocol/sdk` 1.x, Node >= 20, stdio. [I]

- `npx -y pulsecommit-mcp` is the install line all five target clients document for stdio servers [F for OpenClaw and Hermes docs read today; Claude Code, Claude Desktop and Cursor take the same `command` + `args` shape per competitor READMEs, not re-checked in their own docs].
- Python needs `uv` for a one-line install. It is not present on the owner's Mac [F], and momentum #6 shows the same prerequisite blocking a one-click install elsewhere.
- The later remote variant runs on Cloudflare Workers, which run JavaScript. The tool layer can be reused.
- SDK 1.32.2 is current on npm and requires Node >= 18 [F]. Node 18 is past end of life, so the floor is 20.
- Dependencies: the SDK and `zod` only. No native modules, which is what broke installs for neiltron (#3, #16). GPX is parsed with a small scanner over `<trkpt>` elements, since the app's own encoder is the only producer [I].

### Data sources, in order

1. **Local folder** (v1, issue 2). A path to a clone of the export repo, or any folder with the same tree (an unzipped Telegram ZIP, a future Files destination). The server reads files only. It never runs `git`, so freshness is the user's `git pull`; the overview tool reports the latest exported day so staleness is visible.
2. **GitHub API** (v1, issue 4). `owner/repo` plus a fine-grained personal access token with **Contents: Read-only** on that one repository. Only `GET` requests to `api.github.com`.
3. **Remote Worker** (later, out of scope here). Streamable HTTP on a Cloudflare Worker with storage fed by the webhook destination. The webhook payload carries the summary and `summary_markdown` but no raw samples, workout files or GPX [F], so only `get_overview`, `get_day`, `get_daily_metrics`, `list_workouts` and a route-less `get_workout` would work there. The tool contracts below are written so those five need no change.

Configuration (environment variables; matching CLI flags in parentheses):

| Variable | Meaning |
|---|---|
| `PULSECOMMIT_PATH` (`--path`) | Local folder. Selects the local source. |
| `PULSECOMMIT_GITHUB_REPO` (`--github-repo`) | `owner/repo`. Selects the GitHub source. |
| `PULSECOMMIT_GITHUB_TOKEN` | Token for the GitHub source. Environment only, never a flag, never logged. |
| `PULSECOMMIT_GITHUB_REF` (`--github-ref`) | Branch or ref. Default: the repo's default branch. |
| `PULSECOMMIT_SUBDIR` (`--subdir`) | Folder that holds the date folders. Default: auto-detect. |
| `PULSECOMMIT_ROUTES` (`--routes`) | `off` (default) or `on`. Gates route coordinates. |
| `PULSECOMMIT_MAX_RESULT_CHARS` | Result budget. Default 40000. |

- Exactly one source must be set. Both or neither is a startup error on stderr with a one-line fix.
- Subfolder auto-detect: look for folders named `YYYY-MM-DD` that contain `summary.json` at depth 0 to 2. If more than one parent qualifies, fail and list the candidates.

## 2.4 Output rules (apply to every tool)

1. **Text only.** One `text` content block holding compact JSON. No `structuredContent` and no `outputSchema` in v1. Reasons: returning both doubles the payload (Taxuspt #331; MetricBridge budgets for `length * 2`), and strict output schemas broke the WHOOP server on upstream drift and in Claude Desktop (#303, #251). [I]
2. **Columnar tables for ranges.** `{"columns": [...], "units": [...], "rows": [[...]]}`. Column names are not repeated per row.
3. **Units always explicit.** Every numeric value has a unit in a `units` array or a sibling `unit` field. The unit comes from the per-key table for known keys and from the category's `unit` otherwise. Unit strings are passed through as exported (`count/min` stays `count/min`). No conversion. If no unit is known, the value is returned with `"unit": null` and a note.
4. **Missing is `null`, never `0`.** Each tool says why a value is missing (section 2.8).
5. **Budget.** If a result would exceed `PULSECOMMIT_MAX_RESULT_CHARS`, the tool returns `isError` with code `result_too_large` and a concrete fix. It does not cut JSON mid-way.
6. **No silent truncation.** Row-capped tools return `total`, `returned`, `truncated` and `next_offset`.
7. **Local time with offset.** Timestamps in output are converted to the day's own `timezone` and printed with the offset (`2026-11-23T07:34:00+00:00`). Dates are the folder names. A range can span several timezones; the overview lists them.
8. **Partial days are flagged.** A day whose `generated_at` falls before the end of that local day was exported while still in progress. It carries `partial: true`, and range statistics exclude it by default.
9. **Tool descriptions stay under 400 characters each.** MetricBridge's 1,000-character descriptions make `tools/list` itself heavy.
10. **Annotations.** Every tool has `readOnlyHint: true`, `destructiveHint: false`, `idempotentHint: true`. `openWorldHint` is `false` for the local source and `true` for GitHub.

Server `instructions` (sent at initialize, under 600 characters) [I]: start with `get_overview`; use `get_daily_metrics` for anything spanning more than one day; open samples only when the summary cannot answer; report units; a missing value is not zero; no medical advice.

## 2.5 Tools

Six tools. Dates are `YYYY-MM-DD`. Ranges are inclusive on both ends.

### `get_overview`

Discovery and status. The first call in a session.

Input:

```json
{ "type": "object", "properties": {}, "additionalProperties": false }
```

Output:

```json
{
  "source": "local",
  "schema_versions": ["1.0"],
  "days": { "first": "2026-05-14", "last": "2026-11-27", "count": 190, "missing_in_span": 8 },
  "latest": { "date": "2026-11-27", "generated_at": "2026-11-27T22:21:00+00:00", "partial": false },
  "timezones": ["Europe/Lisbon"],
  "metrics": {
    "columns": ["metric", "unit", "type", "days_with_data", "first", "last"],
    "rows": [["steps.total", "count", "number", 188, "2026-05-14", "2026-11-27"],
             ["sleep.sleep_start", null, "timestamp", 171, "2026-05-20", "2026-11-27"]]
  },
  "sample_categories": ["active_energy", "heart_rate", "hrv_sdnn", "sleep", "steps"],
  "workouts": { "count": 64, "by_type": { "outdoor_run": 31, "walking": 20 } },
  "routes": "off",
  "warnings": []
}
```

- `metrics` rows use `category.key` names, the form every other tool accepts.
- `sample_categories` never lists `workouts` (see `get_samples`).
- Reads every `summary.json` once. This is the call that warms the cache.

### `get_day`

One day's summary.

Input:

```json
{
  "type": "object",
  "properties": {
    "date": { "type": "string", "description": "YYYY-MM-DD, or \"latest\" for the most recent exported day", "default": "latest" },
    "format": { "type": "string", "enum": ["json", "markdown"], "default": "json" }
  },
  "additionalProperties": false
}
```

Output (`json`):

```json
{
  "date": "2026-11-23", "timezone": "Europe/Lisbon", "partial": false,
  "generated_at": "2026-11-23T22:21:00+00:00", "latest_sample_at": "2026-11-23T22:08:00+00:00",
  "metrics": {
    "steps": { "total": { "value": 19651, "unit": "count" } },
    "sleep": { "duration_minutes": { "value": 419, "unit": "min" },
               "sleep_start": { "value": "2026-11-23T00:21:00+00:00", "unit": null } }
  },
  "workouts": { "columns": ["id", "type", "start", "duration_min", "distance_km", "active_energy_kcal", "avg_hr", "max_hr", "has_route"],
                "units": [null, null, null, "min", "km", "kcal", "bpm", "bpm", null],
                "rows": [["B9E9A3ED-...", "outdoor_run", "2026-11-23T18:44:00+00:00", 92, 17.0, 1209, 125, 210, true]] },
  "state_of_mind": [],
  "unavailable_categories": [],
  "sample_files": ["hrv_sdnn", "respiratory_rate", "wrist_temperature"]
}
```

- `markdown` returns `summary.md` verbatim: the text the app already produced.
- Workout rows are the compact view. Zones and intervals are in `get_workout`.
- Workout fields carry no unit in the export. Their units come from the field names (`duration_minutes`, `distance_km`, `active_energy_kcal`, `average_pace_seconds_per_km`, `average_speed_kph`); heart rate is `bpm`, matching the export's own `lower_bounds_bpm`.
- `sample_files` lists what `get_samples` can open for that day, from the directory listing.

### `get_daily_metrics`

One or more metrics over a date range, as one table. This is the trend tool.

Input:

```json
{
  "type": "object",
  "properties": {
    "metrics": { "type": "array", "items": { "type": "string" }, "minItems": 1, "maxItems": 8,
                 "description": "category.key names from get_overview, e.g. [\"sleep.duration_minutes\", \"hrv_sdnn.avg\"]" },
    "start_date": { "type": "string", "description": "YYYY-MM-DD. Default: end_date minus days + 1" },
    "end_date": { "type": "string", "description": "YYYY-MM-DD. Default: the latest exported day" },
    "days": { "type": "integer", "minimum": 1, "maximum": 3660, "default": 30,
              "description": "Look-back length when start_date is omitted" },
    "granularity": { "type": "string", "enum": ["day", "week", "month"], "default": "day" },
    "include_partial": { "type": "boolean", "default": false }
  },
  "required": ["metrics"],
  "additionalProperties": false
}
```

Output (`granularity: "day"`):

```json
{
  "range": { "start": "2026-10-29", "end": "2026-11-27", "days": 30 },
  "granularity": "day",
  "columns": ["date", "sleep.duration_minutes", "hrv_sdnn.avg"],
  "units": [null, "min", "ms"],
  "rows": [["2026-10-29", 414, 50], ["2026-10-30", null, 47]],
  "stats": {
    "columns": ["metric", "unit", "aggregation", "n", "mean", "min", "max", "sum", "first", "last"],
    "rows": [["sleep.duration_minutes", "min", "mean", 27, 409.3, 311, 502, null, 414, 431]]
  },
  "coverage": { "days_expected": 30, "days_exported": 28, "missing_days": ["2026-11-02", "2026-11-03"],
                "partial_days": ["2026-11-27"],
                "unavailable": { "hrv_sdnn": ["2026-11-10"] } },
  "notes": []
}
```

Rules:

- Day rows cover every calendar day in the range. A day with no folder is a row of `null` and is listed in `missing_days`.
- Week buckets are ISO weeks, labelled `2026-W47`. Month buckets are `2026-11`. Bucket rows add `days_present` per metric.
- The bucket value follows the metric's aggregation type from the per-key table: **sum** for additive daily totals (`steps.total`, `active_energy.total`, `distance_walking_running.total`, `nutrition.*`, `workouts.count`, `state_of_mind.count`, `activity_rings.*`), **mean** for everything else numeric. `stats.sum` is `null` for mean-type metrics.
- Unknown numeric keys added by a later 1.x export are accepted, treated as mean-type, and noted.
- String and timestamp keys are rejected with `metric_not_numeric`, except `sleep.sleep_start` and `sleep.sleep_end`, which return local `HH:MM` per day and no statistics.
- Limits: at most 366 day rows per call; week and month granularity up to 3,660 days. Over the limit returns `range_too_large` with the coarser granularity as the fix.
- Partial days appear in rows with their values but are excluded from `stats` and bucket values unless `include_partial` is true.

### `list_workouts`

Workouts in a date range, from `summary.json` only.

Input:

```json
{
  "type": "object",
  "properties": {
    "start_date": { "type": "string" },
    "end_date": { "type": "string", "description": "Default: the latest exported day" },
    "days": { "type": "integer", "minimum": 1, "maximum": 3660, "default": 30 },
    "type": { "type": "string", "description": "Workout type, e.g. outdoor_run. See get_overview." },
    "limit": { "type": "integer", "minimum": 1, "maximum": 200, "default": 50 },
    "offset": { "type": "integer", "minimum": 0, "default": 0 }
  },
  "additionalProperties": false
}
```

Output:

```json
{
  "range": { "start": "2026-10-29", "end": "2026-11-27" },
  "columns": ["date", "id", "type", "start", "duration_min", "distance_km", "active_energy_kcal", "avg_hr", "max_hr", "pace_s_per_km", "speed_kph", "has_route"],
  "units": [null, null, null, null, "min", "km", "kcal", "bpm", "bpm", "s/km", "km/h", null],
  "rows": [["2026-11-23", "B9E9A3ED-...", "outdoor_run", "2026-11-23T18:44:00+00:00", 92, 17.0, 1209, 125, 210, 325.4, null, true]],
  "total": 12, "returned": 12, "truncated": false, "next_offset": null,
  "totals_by_type": { "columns": ["type", "count", "duration_min", "distance_km", "active_energy_kcal"],
                      "rows": [["outdoor_run", 7, 512, 78.3, 5980]] }
}
```

- Newest first. `id` is always the full id.
- `totals_by_type` covers the whole filtered range, not only the returned page.
- An unknown `type` returns `unknown_workout_type` with the types that exist. A silent zero was a bug in the Strava server (#17).

### `get_workout`

One workout in detail.

Input:

```json
{
  "type": "object",
  "properties": {
    "id": { "type": "string", "description": "Workout id from list_workouts or get_day. A unique prefix of 8+ characters is accepted." },
    "date": { "type": "string", "description": "Optional YYYY-MM-DD hint; speeds up the lookup" },
    "include_intervals": { "type": "boolean", "default": true },
    "include_route": { "type": "boolean", "default": false },
    "max_route_points": { "type": "integer", "minimum": 10, "maximum": 1000, "default": 200 }
  },
  "required": ["id"],
  "additionalProperties": false
}
```

Output:

```json
{
  "date": "2026-11-23", "id": "B9E9A3ED-...", "type": "outdoor_run",
  "start": "2026-11-23T18:44:00+00:00", "end": "2026-11-23T20:20:00+00:00", "timezone": "Europe/Lisbon",
  "duration": { "value": 5528.9, "unit": "s" },
  "distance": { "value": 17012.0, "unit": "m" },
  "average_pace": { "value": 325.4, "unit": "s/km" },
  "active_energy": { "value": 1209, "unit": "kcal" },
  "heart_rate": { "avg": 125, "max": 210, "unit": "bpm" },
  "heart_rate_zones": { "lower_bounds_bpm": [120, 140, 155, 170], "seconds_by_zone": [900, 2400, 1500, 600, 60],
                        "active_seconds": 5528.9, "method": "...", "note": "Custom zones set by the user; durations are estimates" },
  "intervals": { "columns": ["kind", "start", "duration_s"], "units": [null, null, "s"],
                 "rows": [["segment", "2026-11-23T18:44:00+00:00", 312.0]], "total": 29, "returned": 29 },
  "has_route": true,
  "route": null
}
```

- Reads `workouts/<id>-<slug>.json`; falls back to the summary entry if that file is missing, with a note.
- Intervals are capped at 100 rows, with `total` and `returned`.
- **Route.** With `include_route: true` and `PULSECOMMIT_ROUTES=on`, `route` is `{"columns": ["time", "lat", "lon", "ele_m"], "rows": [...], "points_total", "points_returned"}`, evenly downsampled to `max_route_points`. With routes off, the call returns `routes_disabled` and says how to turn them on. With no route file, `route` is `null` and `has_route` is `false`.
- Reason for the default [I]: a route is a home address in most datasets. health4ai gates routes behind an env flag, HAE defaults `includeRoutes` to false, and telo does not upload routes at all.

### `get_samples`

Raw samples for one category on one day, with caps. For intraday questions such as heart rate through the day or sleep stages.

Input:

```json
{
  "type": "object",
  "properties": {
    "category": { "type": "string", "description": "A sample category from get_overview, e.g. heart_rate, sleep, hrv_sdnn" },
    "date": { "type": "string", "description": "YYYY-MM-DD or \"latest\"" },
    "end_date": { "type": "string", "description": "Optional, at most 7 days after date" },
    "bucket": { "type": "string", "enum": ["raw", "5min", "15min", "hour"], "default": "raw" },
    "limit": { "type": "integer", "minimum": 1, "maximum": 1000, "default": 200 },
    "offset": { "type": "integer", "minimum": 0, "default": 0 }
  },
  "required": ["category", "date"],
  "additionalProperties": false
}
```

Output (`bucket: "raw"`, quantity category):

```json
{
  "category": "heart_rate", "range": { "start": "2026-11-23", "end": "2026-11-23" }, "timezone": "Europe/Lisbon",
  "unit": "count/min",
  "columns": ["start", "end", "value", "source"],
  "rows": [["2026-11-23T08:00:04+00:00", "2026-11-23T08:00:04+00:00", 61, "Apple Watch"]],
  "total": 1840, "returned": 200, "truncated": true, "next_offset": 200,
  "notes": ["Raw samples are per source and not deduplicated. Use get_day for daily totals."]
}
```

Rules:

- `end` is omitted from the columns when every sample has `start == end`.
- Bucketed output has columns `start`, `n`, `avg`, `min`, `max`, and `sum` for additive categories. Buckets are aligned to local clock time.
- Sleep rows are `["start", "end", "stage", "minutes", "source"]` with the stage decoded to `in_bed`, `asleep_unspecified`, `awake`, `core`, `deep`, `rem`. An unknown value is returned as `unknown(<n>)`. The notes say that stages before midnight are in the previous day's file, and that `end_date` can be used to read both days.
- `activity_rings` and `nutrition` add a `sub` column from `categoryId` (`stand`, `protein`), with a unit per row.
- `state_of_mind` rows are `["time", "valence", "labels"]`.
- `category: "workouts"` is refused with `use_workout_tools`. That file contains route coordinates, and `list_workouts` / `get_workout` cover it.
- For additive categories with more than one distinct `source`, the notes repeat the double-counting warning and no cross-source total is computed.
- `sourceBundleId` and `metadata` are not returned in v1.
- Not available in the future remote variant: returns `not_available_in_source`.

## 2.6 Resources and prompts

- One static resource: `pulsecommit://schema` (`text/markdown`, under 6 KB). Layout, the metric catalog with units and aggregation types, the sample shapes, and the reading rules from section 2.2. It is generated from the same per-key table the tools use, so it cannot disagree with them.
- No per-day resources. Clients that attach resources as ambient context would put health data in the conversation without a tool call (WHOOP server issue #97), and resource support varies by client. [I]
- No prompts in v1. The existing SKILL.md is where usage guidance belongs; it gains a short MCP section in issue 4.

## 2.7 Schema version handling

- Every file's `schema_version` is checked when read.
- Major `1`, any minor: accepted. Unknown fields are ignored. A minor above the newest the server knows adds a warning to `get_overview` and to affected results.
- Major other than `1`: the file is not interpreted. Single-day tools return `schema_major_unsupported` with the version found and the server version. In range tools the day's values are `null`, the day is listed under `coverage.unsupported_schema`, and the rest of the range is still returned.
- A missing or malformed `schema_version`, or JSON that does not parse, is `invalid_export_file` with the path. Range tools treat it like an unsupported day.

## 2.8 Errors and missing data

Errors are tool results with `isError: true` and this body:

```json
{ "error": { "code": "day_not_found", "message": "No export for 2026-11-02.", "hint": "Nearest exported days: 2026-11-01, 2026-11-04." } }
```

| Code | When | Hint contains |
|---|---|---|
| `day_not_found` | single-day tool, no folder | nearest earlier and later exported days |
| `category_not_in_day` | no sample file or metric for that category that day | categories present that day |
| `category_unavailable` | category is in that day's `unavailable_categories` | the Health read failed during that export; re-export the day |
| `unknown_metric` | name not seen in any day | up to 5 closest names |
| `metric_not_numeric` | string metric passed to `get_daily_metrics` | use `get_day` |
| `unknown_workout_type` | type filter matches nothing known | types present |
| `workout_not_found` | id or prefix not found, or prefix ambiguous | matching candidates |
| `routes_disabled` | route requested with routes off | the setting to change |
| `use_workout_tools` | `get_samples` on `workouts` | the two workout tools |
| `not_available_in_source` | tool needs files the source lacks | which source has them |
| `range_too_large` | over the row limits | coarser granularity or shorter range |
| `result_too_large` | over the character budget | fewer metrics, bucket, or paging |
| `invalid_date` | not a real calendar date, or start after end | expected format |
| `schema_major_unsupported` | major version is not 1 | versions involved |
| `invalid_export_file` | unparseable file | path |
| `source_unreachable` | folder missing or unreadable | the configured path |
| `github_auth` | 401 / 403 / 404 from GitHub | token needs Contents: Read-only on this repo |
| `github_rate_limited` | 403 / 429 with rate-limit headers | reset time |

Missing data inside a range is not an error. A `null` cell has one of four reasons, all visible in `coverage`:

1. No folder for the day (`missing_days`).
2. The day exists but the metric key is absent: no data that day, or the category was disabled. The export cannot tell these apart, and the notes say so.
3. The category is in `unavailable_categories` for that day (`unavailable`).
4. The day's schema is unsupported (`unsupported_schema`).

Input validation errors (wrong types, unknown properties) are standard JSON-RPC invalid-params errors from the SDK.

## 2.9 Privacy and security

- **Read-only.** No tool writes anywhere. The local source opens files for reading only. The GitHub source sends only `GET`.
- **Network.** The local source makes no network requests at all. The GitHub source talks to `api.github.com` and nothing else. No update check, no telemetry, no analytics, no crash reporting, no third-party hosts. This matches the app's own rule.
- **Token.** Read from the environment only. Never accepted as a tool argument, never written to disk, never included in a log line or error message. Docs tell users to create a fine-grained token scoped to the one repo with Contents: Read-only.
- **No persistence.** Caches are in memory and die with the process. No disk cache in v1.
- **Routes off by default**, and `samples/workouts.json` is never returned (section 2.5).
- **Logging.** stderr only; stdout is the protocol channel. Logs contain tool names, durations, counts and error codes. No metric values, no file contents, no coordinates.
- **Path safety.** `date`, `category` and `id` are validated against strict patterns (`^\d{4}-\d{2}-\d{2}$`, `^[a-z0-9_]+$`, `^[A-Za-z0-9-]+$`) before they are used in a path. Resolved paths must stay under the data root. Symlinks that leave the root are not followed.
- **Exported strings are data.** `sourceName`, `device` and State of Mind labels come from the phone and third-party apps. They are returned as JSON string values and never placed in tool descriptions or instructions.
- **Supply chain.** Two runtime dependencies, a committed lockfile, npm provenance on publish.
- The README states the limits plainly: tool results go to whichever model the user's client talks to, and that hop is outside this server's control.

## 2.10 Performance

Targets are [I] and need measuring in issue 2 and issue 4.

**Local source**

- Index: one directory listing of the data root on first use; re-listed when the root's modification time changes.
- Parsed `summary.json` files are cached in memory keyed by path, size and modification time.
- Sample and workout files are read on demand and not cached beyond a small LRU (16 files).
- Target: a cold `get_daily_metrics` over 365 days in under 1 second on a laptop SSD; warm in under 100 ms.

**GitHub source**

- One `GET /repos/{owner}/{repo}/git/trees/{ref}?recursive=1` lists every path and blob SHA. A year of exports is roughly 5,000 to 8,000 entries, well under the API's 100,000-entry limit. If the response has `truncated: true`, the server falls back to listing per date folder.
- The tree is cached for 60 seconds and revalidated with `If-None-Match`.
- Blobs are fetched by SHA with at most 6 concurrent requests and cached in memory by SHA. A SHA never changes meaning, so there is no invalidation logic. Cache cap 64 MB, least recently used first.
- A cold 365-day range is one tree request plus up to 365 blob requests, against a limit of 5,000 requests per hour. Target: under 30 seconds cold, under 300 ms warm. If the cold time is not acceptable, issue 4 may batch blob reads through the GraphQL endpoint on the same host; that is an optimization, not a v1 requirement.
- Rate-limit headers are honoured. No automatic retry on 403 or 429; the tool returns `github_rate_limited` with the reset time.

## 2.11 Versioning and release

- Package versions follow semver, starting at `0.1.0`. `1.0.0` waits until the server has been used end to end with a real export in at least two clients.
- The tool contract (names, parameters, column names, error codes) is the public API. Removing or renaming any of it is a major version. Adding a tool, an optional parameter or a trailing column is a minor version.
- The server declares the export schema it supports (`1.x`) in `get_overview` and in the schema resource.
- Git tags `mcp-v0.1.0`. npm publish runs from a tag with provenance. Who publishes and from where is an owner question.
- `pulsecommit-mcp --version` and `--help` print to stdout and exit. `pulsecommit-mcp --check` loads the configured source, prints the first and last exported day and the day count to stderr, and exits non-zero on failure. It is a setup aid for humans and is not exposed as a tool.

## 2.12 Testing

**Fixtures that cannot drift**

The fixture export is produced by the app's real code in a `PulseCommitTests` test. Metric keys and units live in the app target, so a `HealthCore`-only test would not pin them.

How it runs [F for the constraints, I for the design]:

- The real categories' `fetch` methods issue `HKQuery` objects through `HealthStoreAuthorizing.execute`, which a test cannot answer with synthetic HealthKit objects. Existing tests work around this the same way: they construct real categories with a `NullStore` and call `summarize` directly, or run `SnapshotPipeline` over stub categories.
- The fixture test combines the two. For each category it builds a wrapper that returns synthetic DTOs from `fetch` and `fetchSummarySamples`, and forwards `id`, `isCumulative` and `summarize` to the real category instance. The wrappers go through the real `SnapshotPipeline` and `SnapshotFileSetBuilder`. This pins metric keys, summary units, day bucketing, `unavailable_categories` handling, file paths and all four serializers.
- Two categories need their real summary-sample path, because `summarize` only accepts their own types:
  - Sleep: the wrapper's `fetchSummarySamples` calls `SleepSessionSample.make(from:)` on synthetic `CategorySampleDTO` stages. That function is internal and reachable with `@testable import`.
  - Wrist temperature: `WristTemperatureBaseline.summaries` is public, but the type that carries its result into `summarize` is file-private. Issue 1 may add one internal helper on `WristTemperatureCategory` that maps raw quantity samples to summary samples, with `fetchSummarySamples` calling it. No output may change.
- Not pinned by this design: the HealthKit-to-DTO mapping, meaning the raw sample `unit` strings HealthKit prints (`count/min`, `kcal`) and the sleep-stage integers. The fixture uses the values in section 2.2 and the fixture README says they are hand-written. One real export should be checked against them before `1.0.0` (owner task, since it needs a phone).

Coverage:

- 14 consecutive days with one gap; every category in the catalog at least once; a day with `unavailable_categories`; a partial day; a day in a second timezone; workouts of three types, one with a route, one with zones and intervals; multi-source step samples; a sleep night that crosses midnight; a State of Mind entry.
- A stale-file case is added by hand next to the generated tree (a workout file whose id is not in the summary), in a separate `mcp/fixtures/stale-v1/` folder so regeneration does not delete it.

Drift guard:

- Run normally, the test regenerates the tree in a temporary directory and fails if it differs from `mcp/fixtures/export-v1/`. `UPDATE_MCP_FIXTURES=1` rewrites the committed tree.
- A serializer or category change therefore fails the app's CI until fixtures are regenerated, and the regenerated fixtures fail the server's tests if the server no longer reads them.
- Fixture data is synthetic. No real health data and no real coordinates are committed.

**Server tests** (Vitest, Node 20 and 22, Linux runner)

- Per tool: golden outputs against the fixtures, including every error code in section 2.8.
- Protocol: an in-memory client and server pair from the SDK lists tools and calls each one; a stdio smoke test spawns the built binary and completes `initialize` and `tools/list`.
- Budget: a generated 365-day set (fixture days re-dated) asserts the row limits and the `result_too_large` path, and measures the local performance target.
- Privacy: with the local source, a test replaces global `fetch` with a function that throws and runs every tool. With the GitHub source, an injected fetch records requests and asserts every one is `GET` to `api.github.com`, and that the token appears in no result or log line.
- Route gating: `get_workout` with routes off never returns a coordinate; `get_samples` on `workouts` never returns file contents.
- Schema: a fixture copy with `"schema_version": "2.0"` and one with `"1.7"` plus unknown keys.
- Path safety: traversal attempts in `date`, `category` and `id`.

## 2.13 Docs and install snippets

Docs live in `mcp/README.md`, linked from the root README's "Connect an AI agent" section and from `docs/guides/agents-overview.md`. Each snippet below is the local source; the GitHub variant swaps the env block for `PULSECOMMIT_GITHUB_REPO` and `PULSECOMMIT_GITHUB_TOKEN`.

Claude Code (same form as the MetricBridge README; not re-checked against Claude Code docs today [U]):

```bash
claude mcp add pulsecommit --env PULSECOMMIT_PATH=/path/to/health-repo -- npx -y pulsecommit-mcp
```

Claude Desktop (`claude_desktop_config.json`) and Cursor (`~/.cursor/mcp.json`). This is the shape several competitor READMEs publish for Claude Desktop; neither client's own docs were re-read today [U]:

```json
{
  "mcpServers": {
    "pulsecommit": {
      "command": "npx",
      "args": ["-y", "pulsecommit-mcp"],
      "env": { "PULSECOMMIT_PATH": "/path/to/health-repo" }
    }
  }
}
```

OpenClaw (form per [its MCP registry docs](https://docs.openclaw.ai/cli/mcp/registry), read 2026-11-28; the `env` key inside the JSON is [U] and must be checked when writing the guide):

```bash
openclaw mcp set pulsecommit '{"command":"npx","args":["-y","pulsecommit-mcp"],"env":{"PULSECOMMIT_PATH":"/path/to/health-repo"}}'
openclaw mcp doctor pulsecommit --probe
```

Hermes Agent (`~/.hermes/config.yaml`, shape per [its MCP config reference](https://hermes-agent.nousresearch.com/docs/reference/mcp-config-reference), read 2026-11-28):

```yaml
mcp_servers:
  pulsecommit:
    command: "npx"
    args: ["-y", "pulsecommit-mcp"]
    env:
      PULSECOMMIT_PATH: "/path/to/health-repo"
```

The README also needs:

- A two-line "which source" guide. An agent on the same machine as a clone uses the local path and `git pull` on a schedule. Otherwise use the GitHub source.
- How to create the fine-grained token, with the exact permission.
- The tool table and one worked example per tool.
- The privacy statement from section 2.9.
- Status wording in the house style: "not yet tested end to end" per client until it has been.
- Copy must pass `scripts/verify-tone.sh`.

## 2.14 Non-goals for v1

- Any write: no logging events, no notes, no pushing to the repo, no `git pull`.
- Reading HealthKit, Apple's `export.xml`, other apps' exports or other wearables' APIs.
- Remote transport, OAuth and the Cloudflare Worker variant.
- SQL or any free-form query language.
- Derived scores, baselines, readiness, training load, correlations, period comparison tools. The model can compute a difference from one table. Wrist temperature baseline is passed through because the app already computes and labels it.
- Unit conversion and imperial output.
- Charts, images, HTML.
- Prompts, per-day resources, a natural-language router tool.
- Reading from Telegram chats or the webhook payload.
- Multiple users or multiple repos in one server process.
- A disk cache.
- A `.mcpb` Claude Desktop bundle and MCP registry listing (candidates for the release after v1).
- Medical interpretation of any kind.

## 2.15 Acceptance criteria

Setup and packaging

- [ ] `npx -y pulsecommit-mcp --version` prints the version on Node 20 and 22, on macOS and Linux.
- [ ] The package has exactly two runtime dependencies (`@modelcontextprotocol/sdk`, `zod`) and no install scripts.
- [ ] Starting with no source, or with both sources, exits non-zero with a one-line fix on stderr and nothing on stdout.
- [ ] `--check` reports first day, last day and day count for the fixture export.
- [ ] Subfolder auto-detect finds date folders at depth 0, 1 and 2, and fails with a candidate list when two parents qualify.

Protocol

- [ ] `tools/list` returns exactly `get_overview`, `get_day`, `get_daily_metrics`, `list_workouts`, `get_workout`, `get_samples`.
- [ ] Every tool has `readOnlyHint: true` and a description under 400 characters.
- [ ] The whole `tools/list` response is under 6,000 characters.
- [ ] `resources/list` returns exactly `pulsecommit://schema`; `prompts/list` is empty or unsupported.
- [ ] Nothing other than protocol messages is written to stdout.

Tool behaviour

- [ ] Every numeric value in every tool result has a unit in `units` or a sibling `unit` field, or an explicit `null` with a note.
- [ ] `get_daily_metrics` over the fixture range returns one row per calendar day, `null` for the gap day, and lists it in `missing_days`.
- [ ] Weekly and monthly buckets sum additive metrics and average the rest, per the per-key table; `days_present` is correct.
- [ ] The partial fixture day is flagged in every tool and excluded from `stats` unless `include_partial` is true.
- [ ] A day in `unavailable_categories` appears under `coverage.unavailable` and is not reported as zero.
- [ ] `list_workouts` paging returns each workout exactly once; `totals_by_type` covers the full range.
- [ ] `get_workout` accepts a full id and a unique 8-character prefix; an ambiguous prefix returns candidates.
- [ ] `get_samples` on sleep returns decoded stage names and the cross-midnight note.
- [ ] `get_samples` with `bucket: "hour"` returns at most 24 rows per day with `n`, `avg`, `min`, `max`.
- [ ] Every row-capped result carries `total`, `returned`, `truncated`, `next_offset`.
- [ ] No result exceeds `PULSECOMMIT_MAX_RESULT_CHARS`; an oversized request returns `result_too_large`.
- [ ] Every error code in section 2.8 has a test that produces it.

Schema

- [ ] A `1.7` fixture with unknown keys is read, with a warning.
- [ ] A `2.0` day returns `schema_major_unsupported` from single-day tools and a `null` row plus `coverage.unsupported_schema` from range tools.

Privacy

- [ ] With the local source, every tool passes with network access replaced by a throwing stub.
- [ ] With the GitHub source, every recorded request is `GET` to `api.github.com`.
- [ ] The token string appears in no tool result, error or log line.
- [ ] With routes off, no tool result contains a latitude or longitude.
- [ ] `get_samples` with `category: "workouts"` returns `use_workout_tools`.
- [ ] Path traversal attempts in `date`, `category` and `id` are rejected before any file access.
- [ ] No file is created or modified outside the OS temp directory during the full test suite.

Performance

- [ ] Local: cold 365-day `get_daily_metrics` under 1 second; measured and recorded in the PR.
- [ ] GitHub: one tree request per 60 seconds; a repeated call makes no blob requests.

Fixtures and CI

- [ ] `mcp/fixtures/export-v1/` is generated by the app-target test through the real `SnapshotPipeline` and covers every case in section 2.12.
- [ ] A workout file whose id is not in `summary.json` is ignored by `list_workouts` and `get_workout` (stale-file fixture).
- [ ] Changing a metric key in a category file makes the fixture test fail.
- [ ] CI runs the server job on a Linux runner for changes under `mcp/` and the fixture test in the existing app job.

Docs

- [ ] `mcp/README.md` has the five client snippets, the token steps, the tool table and the privacy statement.
- [ ] Root README and `docs/guides/agents-overview.md` link to it; SKILL.md mentions the server as the alternative for range queries.
- [ ] `scripts/verify-tone.sh` passes.

## 2.16 Issue breakdown

Four issues. Issue 1 blocks 2 and 3. Issues 2 and 3 touch different tool files and can run in parallel once the scaffold from 2 is merged. Issue 4 comes last.

### Issue 1 - Fixture export generated from the app's serializers

Scope

- A test in `PulseCommitTests` that builds the synthetic dataset from section 2.12, wraps each real category so `fetch` and `fetchSummarySamples` return synthetic DTOs while `summarize` is the real one, runs the real `SnapshotPipeline`, and compares the files with `mcp/fixtures/export-v1/`.
- `UPDATE_MCP_FIXTURES=1` rewrites the committed tree.
- The hand-made `mcp/fixtures/stale-v1/` case.
- `mcp/fixtures/README.md`: what each fixture day is for, how to regenerate, and which values are hand-written rather than produced by HealthKit (raw sample unit strings, sleep-stage integers).
- Allowed production change: one internal helper on `WristTemperatureCategory` so a test can produce its summary samples. No change to any emitted byte.

Files

- `PulseCommitTests/MCPFixtureExportTests.swift` (new)
- `PulseCommit/HealthKitAdapter/Categories/WristTemperatureCategory.swift` (visibility seam only)
- `mcp/fixtures/export-v1/**` (new, generated), `mcp/fixtures/stale-v1/**` (new, by hand)
- `mcp/fixtures/README.md` (new)
- `project.yml` only if the test needs a new resource path

Tests

- The comparison test itself.
- Existing `HealthCore` and app suites still pass with no golden output changed.
- A check that fixture files contain only the documented synthetic device name, source names and coordinate range.

Out of scope

- Any TypeScript. Any change to serializers, category outputs or the export schema. Real health data. Stubbing HealthKit queries.

### Issue 2 - Server scaffold, local source, overview and daily tools

Scope

- `mcp/` package: TypeScript, build, lint, Vitest, bin entry, `--version`, `--help`, `--check`.
- Config parsing and startup errors (section 2.3).
- Local source: index, subfolder auto-detect, summary cache, path safety.
- The per-key metric table (unit, value type, aggregation type) and the `pulsecommit://schema` resource generated from it.
- Tools `get_overview`, `get_day`, `get_daily_metrics`.
- Output rules, error body, character budget, schema-version handling.
- CI job for `mcp/` on a Linux runner with a path filter.

Files

- `mcp/package.json`, `mcp/tsconfig.json`, `mcp/src/index.ts`, `mcp/src/config.ts`
- `mcp/src/sources/source.ts` (interface), `mcp/src/sources/local.ts`
- `mcp/src/schema/catalog.ts`, `mcp/src/schema/version.ts`
- `mcp/src/tools/overview.ts`, `mcp/src/tools/day.ts`, `mcp/src/tools/dailyMetrics.ts`
- `mcp/src/output.ts`, `mcp/src/errors.ts`
- `mcp/test/**`
- `.github/workflows/ci.yml` (add one job)

Tests

- Golden outputs for the three tools; all applicable error codes; the 365-day budget and timing test; the no-network test; path traversal; schema `1.7` and `2.0`; the in-memory protocol test and the stdio smoke test.

Out of scope

- Workout and sample tools. The GitHub source. Publishing to npm. README beyond a stub.

### Issue 3 - Workouts and samples tools

Scope

- Tools `list_workouts`, `get_workout`, `get_samples`.
- GPX reading and downsampling; route gating.
- Sample bucketing; sleep stage decoding; sub-id handling for `activity_rings` and `nutrition`; the `workouts` refusal.
- Paging fields on all three.

Files

- `mcp/src/tools/listWorkouts.ts`, `mcp/src/tools/workout.ts`, `mcp/src/tools/samples.ts`
- `mcp/src/gpx.ts`, `mcp/src/bucket.ts`
- `mcp/src/schema/catalog.ts` (sample units and additive flags only)
- `mcp/test/**`

Tests

- Golden outputs; paging returns each row once; prefix lookup and ambiguity; routes off returns no coordinates; routes on returns at most `max_route_points`; `get_samples` on `workouts` is refused; bucket alignment to local time on the second-timezone fixture day; multi-source warning.

Out of scope

- Changes to the tools from issue 2. Session grouping for sleep. Any derived workout metric not present in the export.

### Issue 4 - GitHub source, release and docs

Scope

- GitHub source behind the same interface as the local one: tree listing, blob cache by SHA, concurrency limit, rate-limit and auth errors, `openWorldHint`.
- Release workflow: tag `mcp-v*`, build, test, `npm publish --provenance`. The workflow is written and reviewed; the first publish waits for the owner.
- `mcp/README.md` in full; links from the root README and `docs/guides/agents-overview.md`; a short MCP section in SKILL.md, `docs/guides/openclaw.md` and `docs/guides/hermes.md`.
- Verify the OpenClaw `env` key and the Hermes snippet against their docs at the time of writing.

Files

- `mcp/src/sources/github.ts`
- `mcp/test/github.test.ts`
- `.github/workflows/mcp-release.yml` (new)
- `mcp/README.md`, `README.md`, `docs/guides/agents-overview.md`, `docs/guides/skills/pulse-commit-health/SKILL.md`, `docs/guides/openclaw.md`, `docs/guides/hermes.md`

Tests

- Every tool's golden output is identical for the local source and a GitHub source served from the same fixtures through an injected fetch.
- Only `GET` to `api.github.com`; token never leaked; 401, 403, 404 and rate-limit responses map to the right codes; the truncated-tree fallback; a second call makes no blob requests.
- `scripts/verify-tone.sh` on the new docs.

Out of scope

- The remote Worker variant, OAuth, GraphQL batching unless the cold-start target is missed, a `.mcpb` bundle, MCP registry submission, publishing without owner approval.

---

## Open questions for the owner

1. **Repo location.** This spec recommends `mcp/` inside `pulsecommit`. The earlier research note said "separate repo". Confirm the reversal, or keep it separate and accept vendored fixtures.
2. **Order versus issue #26.** The earlier note made a real end-to-end run of the OpenClaw and Hermes guides a precondition, and said the MCP item shrinks if the skill over a clone handles ranges acceptably. Should that run happen before issue 2 starts?
3. **Package name and publisher.** `pulsecommit-mcp` unscoped, or a scope such as `@pulsecommit/mcp`? Availability on npm was not checked. Which npm account publishes, and is publishing from GitHub Actions acceptable given the earlier Actions billing blocks?
4. **Routes.** Off by default with an env switch, as specified? Or leave route output out of v1 entirely?
5. **Heart-rate unit string.** Pass `count/min` through as exported, as specified, or display it as `bpm`? Passing through keeps the server a faithful reader; `bpm` is what people expect. A third option is to change the app's export, which is a schema decision outside this spec.
6. **Sleep nights.** v1 returns raw stage intervals per folder and explains the midnight split. A `night` view that regroups stages by wake date would repeat the app's 3-hour session rule in a second codebase. Wanted in v1, later, or never?
7. **`git pull`.** The local source never runs git. Is a documented cron `git pull` enough, or should the GitHub source be the recommended default so data is always current?
8. **Telegram ZIP folders.** Should an unzipped set of Telegram ZIPs be a documented local source, or stay an undocumented side effect of the shared layout?
9. **Disk cache for the GitHub source.** Memory only means a cold fetch on each process start. Is an opt-in on-disk cache of health data acceptable later?
10. **Remote variant.** Is a Worker that stores webhook deliveries (health data in the user's own Cloudflare account) the intended next step, and should it live in `pulsecommit-webhook-receiver`?
11. **Positioning.** May the README mention the MCP server before it has been tested end to end, with the usual "not yet tested" status line?
12. **Node floor.** Node 20 or newer, as specified, or 22?

## What was not verified

- Health Auto Export's HTTP tool list, Somvia's full tool list and telo's exact MCP argument names: none are published. They are inferred from docs as marked.
- The mcpservers.org catalog pages for telo and Somvia returned a bot challenge; vendor sites and the official MCP registry were used instead.
- No hosted MCP endpoint was called and no competitor server was run. Tool inventories for open-source servers come from reading source at the commits linked.
- Return shapes for most MetricBridge tools paraphrase the tools' own description strings; three were read in handler source.
- The sleep-stage integer mapping is Apple's documented enum, and raw sample unit strings are what HealthKit prints. Neither was confirmed against a real export; the fixture design cannot pin them (section 2.12).
- The OpenClaw `env` key inside `openclaw mcp set` JSON.
- All performance figures are targets, not measurements.
- npm name availability, and whether any real export has more than one timezone or a truncated Git tree.
