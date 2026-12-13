# Files folder spike: run sheet (issue #64)

Branch `spike/files-folder`. Spec: `docs/specs/2026-11-28-files-folder-destination.md`, "Prototype gate on a physical iPhone". The spike writes synthetic files only. It reads no Health data and sends nothing. Results from a simulator do not count.

## Install

- **TestFlight**: a Release build of this branch is the same app (`app.pulsecommit`) with its own build number. It replaces the installed app and keeps its data, tokens and settings. The spike adds Settings → SPIKE BUILD → Files folder spike and the Shortcuts action "Folder Spike Write". The rest of the build is the unreleased `release/1.2.0` code (92 commits after tag `v1.0.2`, 12 after `release/1.1.0`), so the real nightly export runs on that code for as long as the build is installed, including the 7 days of S6. The SwiftData schema files are unchanged since `v1.0.2`; preferences only gained keys. Nobody has uploaded such a build yet; uploading is a separate step by the orchestrator or the owner. Keep it to internal testers. Installing a regular build afterwards removes the spike menu; chosen spike bookmarks and the log file stay on the phone until you tap Drop and Clear, or delete the app.
- **Xcode on another Mac**: run the `PulseCommit` scheme from this branch. Debug installs as `app.pulsecommit.gaiverrr`, a separate app next to the TestFlight one.
- Open the app once after installing, so Shortcuts lists the action.

## Setup, once

1. Record: iOS version, Obsidian version, provider app versions (L5, L6).
2. Create the folders, then in the spike screen tap Choose folder for each row:
   L1 `On My iPhone/<new folder>` · L2 `On My iPhone/Obsidian/<vault>/Health` · L3 `iCloud Drive/<new folder>` · L4 `iCloud Drive/Obsidian/<vault>/Health` · L5 Dropbox or Google Drive · L6 optional, Nextcloud or Working Copy.
3. Shortcuts: new shortcut with one action, Folder Spike Write. Defaults: Location = All chosen folders, Bookmark = Alternate by day, Strategy = One coordination per day, Days = 1.
4. Automation: Time of Day, daily, Run Immediately, runs that shortcut.

Each run writes `pulse-commit-spike/<YYYY-MM-DD>/` (14 files, `summary.json` last) and `pulse-commit-spike/notes/<YYYY-MM-DD>.md` inside the chosen folder. Delete `pulse-commit-spike` when done.

Bookmark variants: force-quit the app between a `[]` run and a `.minimalBookmark` run. The log marks runs that shared a process (`prior_resolve_in_process`, `other_variant_resolved_in_process`); do not count those as independent.

## Scenarios

| # | Steps | Pass |
|---|---|---|
| S1 | Choose folder, Write now. Check the files in Files. | `verify ok files=15/15` |
| S2 | Force-quit. Run the shortcut, phone unlocked. Repeat once per Bookmark value. | written, no UI, that location's `location_done` under 10000ms, `app_state=background` |
| S3 | Let the automation fire while using the phone. | written |
| S4 | Lock the phone 15+ minutes before the automation time. Leave it locked. | informational: copy the `run_start` to `run_end` lines, note `protected_data=` |
| S5 | Reboot, unlock, do not open the app, run the shortcut. Repeat once per Bookmark value (reboot again in between). | written |
| S6 | Leave the daily automation for 7 days without opening the app. | 7 of 7 on L1, L2; at most 1 miss on L3 to L5, cause in the log |
| S7 | Install a newer build of this branch over the top, do not open it, run the shortcut. Needs a second uploaded build. | written |
| S8 | Airplane mode, run the shortcut once per location (Location = L1, then L2, ...). | L1, L2 written; L3 to L5 written locally or a `fail` line within 10 s. Copy `cancel_ended_request=` if present |
| S9 | L3 or L4: in Files, long-press `notes/<today>.md`, Remove Download. Run online, then again in Airplane mode after removing the download again. | online: `note_read_head ok`, `note_write ok replaced=true`; offline: a `fail` line, no hang |
| S10 | Rename the chosen folder in Files, run. Move it, run. | copy the `folder_facts` lines (`name_matches_pick`, `path_matches_pick`) |
| S11 | One location per run. Three runs each: after revoking in Settings → Privacy & Security → Files and Folders; after deleting the folder; after signing the provider out. | a `fail` line with `err=` each time, no hang |
| S12 | Days = 30 (use Strategy = One coordination per file on a cloud location to make it last), lock the phone while it writes. | no zero-byte file (`zero_byte=0` on the next run's `verify`), failing lines carry `err=` |
| S13 | L2, L4: Obsidian open on the vault, run the shortcut from the Shortcuts widget or Back Tap. | no step over 10000ms, note visible in Obsidian, no conflict copy |
| S14 | L2 with Obsidian Sync: run with Obsidian closed, then open it. | note reaches a second device once |
| S15 | Tap Drop on a row. | files stay; note what Settings → Files and Folders shows |

Extra runs for the open design choices, L1 and L3 at least: Strategy = One coordination per file, and Strategy = Directory swap (works only for a day folder that does not exist yet; set the phone date forward or delete the day folder first).

## What to copy

After each session: spike screen → Spike log → Copy all or Share file. The log has no absolute paths, but it does contain the names of the folders you picked; change them before pasting into the public issue if they are private. Lines to quote per cell: `location_done` (result, files, ms) and any `fail` line (`err=domain:code`, `under=[...]`). From any `run_start`: `ios=`, `app=`, `sha=`.

Also report, from the whole log: how often `resolve` shows `stale=true` and whether `refresh_stale` was ok in background runs; any `start_access returned=false` followed by a successful write; whether `name=` changed between launches without a rename; `ubiquitous=` for L3 and L4; `leftover_scan unexpected=` above 0 (temporary files left by atomic writes); the largest `coordination_wait_ms`; whether `tree_write_dir_swap` was ok per provider.

## Results table for #64

Fill each cell with `pass`, `fail` or `not run`.

```
iOS: ____  build: ____ (sha ____)  Obsidian: ____  L5 provider and version: ____  L6: ____

| #   | L1 | L2 | L3 | L4 | L5 | L6 | Notes |
|-----|----|----|----|----|----|----|-------|
| S1  |    |    |    |    |    |    |       |
| S2  |    |    |    |    |    |    |       |
| S3  |    |    |    |    |    |    |       |
| S4  |    |    |    |    |    |    |       |
| S5  |    |    |    |    |    |    |       |
| S6  |    |    |    |    |    |    |       |
| S7  |    |    |    |    |    |    |       |
| S8  |    |    |    |    |    |    |       |
| S9  | -  | -  |    |    | -  | -  |       |
| S10 |    |    |    |    |    |    |       |
| S11 |    |    |    |    |    |    |       |
| S12 |    |    |    |    |    |    |       |
| S13 | -  |    | -  |    | -  | -  |       |
| S14 | -  |    | -  | -  | -  | -  |       |
| S15 |    |    |    |    |    |    |       |

Bookmark: [] ____ / .minimalBookmark ____ (S5, S6, S7 results per variant)
Stale bookmarks seen: ____  Refresh in background worked: ____
startAccessing false with a working write: ____
Folder name stable across launches (rename rule): ____
isUbiquitousItem true on L3, L4: ____
Temporary files left by atomic writes: ____
Longest coordination wait: ____ ms on ____
Directory swap per provider: ____
Call: go / go with a narrower claim / no-go
```

## Go, narrower, no-go

- **Go**: S1, S2, S3, S5, S7 pass on L1 to L4, S6 meets its threshold, no hang over 10 s anywhere.
- **Go with a narrower claim**: L1 and L2 pass but cloud locations miss the threshold. Ship with copy saying cloud folders can need the app opened; keep Q3 (run coupling) open before the folder joins "all destinations" by default.
- **No-go**: S2 or S5 fails on L1. The destination cannot be used from Shortcuts; fall back to a manual "Save to Files" export or drop it.

## Limits of this spike

- A step is logged when it ends. A `run_start` with no `run_end` is a fail: quote the last line; the run stopped in the step after it. With Location = All one stuck folder delays the others, and the system can stop a long intent.
- Only the wait for coordination is bounded. Directory creation, the byte-count check and the leftover scan call the provider without a bound.
- S6 with Alternate by day gives 4 runs of one bookmark variant and 3 of the other per location.
- The spike does not apply the app's lock check. It logs `protected_data=` and tries the write anyway, so S4 shows what the file system does, not what the shipped app would do.
- On local storage a 30-day write can finish before the lock takes effect. Record what happened.
- The coordination bound is 10 s for the grant, then `cancel()` and up to 5 s more to see whether the request ended.
