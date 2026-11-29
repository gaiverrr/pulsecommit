# Files folder destination, with an Obsidian daily note mode

Status: draft for owner approval. Date: 2026-11-28. Target release: not set (owner question Q1).
Template: `docs/specs/2026-11-26-webhook-destination.md`. Prior research: `export-integrations-research.md` (3.2, 6, 7.2) and `export-destinations-research.md` (5.2, 5.12), both in the maintainer's research notes, not in this repository.
Nothing in any repository was changed to write this document.

Markers used below:

- **[F]** fact, checked today in the code (path given) or in a source (link given).
- **[I]** inference or prior knowledge, not confirmed by a source or a device.
- **[D]** design decision proposed by this spec. Owner can overrule.

## Goal

Write each exported day as plain files into a folder the user picks with the system folder picker: On My iPhone, iCloud Drive, an Obsidian vault, or any File Provider location (Dropbox, Google Drive, Nextcloud, Working Copy). An optional mode writes one Markdown note per day with YAML frontmatter, named `YYYY-MM-DD.md`, so Obsidian (Properties, Bases, Dataview) and file-reading agents can use it directly.

No account, no token, no network call made by the app.

Why now [F, prior research 7.2]: the strongest demand signal found was Apple Health in an Obsidian vault (r/ObsidianMD 533 and 314 points; r/hermesagent 345 points for "vault as agent memory"), and Health.md sells this as a paid feature. Agent frameworks store memory as dated Markdown files (OpenClaw `memory/YYYY-MM-DD.md`).

## What the code requires of a new destination

All [F], read on branch `docs/openclaw-in-daily-use` at 94e1eba.

- `Sink` protocol: `id`, `deliver(snapshot:files:onAttempt:) -> SinkResult` (`Packages/HealthCore/Sources/HealthCore/Sinks/Sink.swift`). Contract in its doc comment: delivery is atomic from the user's point of view, "Partial state is a bug".
- Files arrive ready-made: `SnapshotFileSetBuilder.build` returns `[FileEntry]` with paths already prefixed by the day key: `YYYY-MM-DD/summary.json`, `YYYY-MM-DD/summary.md`, `YYYY-MM-DD/samples/*.json`, `YYYY-MM-DD/workouts/*.json`, `YYYY-MM-DD/routes/*.gpx`. `GitHubSink` only prepends the subdirectory.
- `summary.md` (github flavor) starts with a heart emoji and `*Pulse Commit · YYYY-MM-DD*`, uses `•` bullets, ends with a `schema_version` line. It has no frontmatter and no `#` heading (`SummaryMarkdownSerializer.renderStandard`).
- A same-day re-export to GitHub creates a tree from `base_tree` plus the new entries (`GitHubSink.attemptCommit`). Files from an earlier export of that day that are no longer produced stay in the repository.
- Consent: `HealthExportDestinationKind` (raw value must equal the sink id, because `IntentRunner.consentedSinkIds` does `HealthExportDestinationKind(rawValue: sinkId)`), `HealthExportDestinationIdentity`, one stored record per kind (`HealthExportConsentStore.storageKey`), `HealthExportDisclosure` text per kind (`PulseCommit/Consent/HealthExportConsent.swift`). The consent verifier is re-evaluated before the run, before each day and inside each sink task (`Orchestrator.execute`, `AppContainer+default.swift`).
- Orchestrator: fails the run before any delivery when `UIApplication.shared.isProtectedDataAvailable` is false, at start and again after the HealthKit read. Sinks for one day run in parallel in a task group. **Any sink throw fails the whole run and the cursor does not advance**; other sinks may already have delivered that day.
- Shortcuts: `ExportLastDayIntent` and `BackfillRangeIntent` pass no sink filter, so they run every configured sink. `ExportHealthDataIntent` takes `DestinationOption` (`both`, `githubOnly`, `telegramOnly`, `webhookOnly`, `allEnabled`); raw values live in users' saved shortcuts. All three have `openAppWhenRun = false`. There is no intents extension target in `project.yml`, so intents run in the app process.
- History: `HistoryEntry` has one column per sink reference (`githubCommitSha`, `telegramMessageReference`, `webhookReference`). `SchemaV2` (1.2.0) is the live model; `SchemaV1` is a frozen nested copy; the migration plan has one lightweight stage. 1.0.2 (build 10), which contains `SchemaV2`, was submitted for review on 2026-11-27 (project memory); whether it is released was not checked.
- Reset all data (`SettingsView.performReset`): bumps `resetGeneration`, clears `AppContainer.resettableSecretKeys` from Keychain, `preferences.reset()`, `consentStore.reset()`, automatic-workout ledger, `history.deleteAll()`.
- Copy with exact-match tests: `InfoPlistTests` (Health usage strings name the destinations), `LegalDocsTests`, `StoreListingTests` (outbound hosts, anti-positioning line, limits), `ChangelogView.entries` (new entry per `MARKETING_VERSION`).
- `PrivacyInfo.xcprivacy` declares only UserDefaults CA92.1.

## Platform research

### Picking a folder

- [F] `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])` returns a security-scoped URL that "lets your app recursively access the directory and all of its contents, which includes accessing any new items you add to the directory in the future". Rules stated on the same page: call `startAccessingSecurityScopedResource()` before access, "Use a file coordinator to perform read or write operations on the URL's contents", call `stopAccessingSecurityScopedResource()` after. https://developer.apple.com/documentation/uikit/providing-access-to-directories
- [F] SwiftUI `fileImporter` with `.folder` is used the same way in the forum sample (thread 741560). https://developer.apple.com/forums/thread/741560
- [F] The user can revoke access later: "your app appears in Settings > Privacy > Files and Folders ... users can revoke or restore permission for each app at any time", and "Calls to the startAccessingSecurityScopedResource() method can fail, as well as any attempts to read or write to the URL" (same Apple page).
- [D] Use SwiftUI `.fileImporter(allowedContentTypes: [.folder])`. No new Info.plist key and no entitlement is needed for the picker [I].

### Bookmarks on iOS

- [F] Apple's sample saves the URL with `bookmarkData(options: .minimalBookmark, ...)` and resolves with `URL(resolvingBookmarkData:bookmarkDataIsStale:)`; the page says only "Handle stale data here" (same Apple page).
- [F] Apple DTS statements disagree in wording. Quinn, Oct 2024: "Technically, iOS doesn't support security-scoped bookmarks. That's why this option is only available on macOS. However, if you have access to a resource then you should be able to persist that access using a regular bookmark." https://developer.apple.com/forums/thread/766646 . Kevin Elliott, Aug 2025: "`NSURLBookmarkCreationWithSecurityScope` isn't defined on iOS because the system doesn't really allow you to create bookmarks that DON'T have security scope". https://developer.apple.com/forums/thread/797469
- [F] Health.md (open source, AGPL-3.0, 236 stars) creates and resolves with empty options on iOS and `.withSecurityScope` on macOS, stores the bookmark in UserDefaults, and on a stale flag re-creates the bookmark from the resolved URL (`apps/apple/HealthMd/Shared/Protocols/ProductionAdapters.swift`, `Shared/Managers/VaultManager.swift`). https://github.com/CodyBontecou/health-md
- [I] `[]` and `.minimalBookmark` both work on iOS; which one survives longer is not documented. The spike compares them.
- [F] Known failure reports:
  - Saved "On My iPad" bookmark resolves, is not stale, but `startAccessingSecurityScopedResource()` returns false; re-picking fixes it. Kevin Elliott, Jan 2026: "yes, this appears to be a bug. We have yet to identify a specific cause" (FB21290658). https://developer.apple.com/forums/thread/807611
  - "Make sure you test how things work after you reboot the device ... the kernel is what's tracking the access here" and a File Provider bug (r.150542999) where the first enumerate call returns an empty directory (Kevin Elliott, thread 797469).
  - Health.md 3.1.1 release note: "Export folders on iCloud Drive, Dropbox, and similar cloud locations no longer lose their selection" (the folder had to be re-selected after restarts). https://apps.apple.com/us/app/health-md/id6757763969 . Its code comment explains why: file-provider volumes "commonly never expose persistent IDs" and the resolved path can drift (issue #140 in that repo).
  - `startAccessingSecurityScopedResource()` returning false for child URLs inside an already-accessed folder is reported as normal by a community member; no Apple answer. Thread 741560.

### File coordination

- [F] `NSFileCoordinator` "coordinates the reading and writing of files and directories among multiple processes"; one coordinator per operation; "A coordinated read or write will automatically begin a background task when granted"; "If a process is suspended while waiting for a coordinated read or write to be granted, the request is canceled"; "If the background task expires, the process is terminated"; `cancel()` exists. https://developer.apple.com/documentation/foundation/nsfilecoordinator
- [F] Health.md wraps every destination write in `coordinate(writingItemAt:options:)`, with `.forReplacing` only when the file already exists, and writes through a same-directory temporary file followed by `rename(2)` "so sync providers never observe partially-written content" (`Shared/Utilities/AtomicFileWriter.swift`).
- [I] A coordinated call blocks its thread until every file presenter (the provider extension, Obsidian if open) yields. It must not run on the main actor and needs a bounded wait.

### Background, locked device, Data Protection

- [F] Apple file protection classes: default is "Complete until first user authentication" (accessible after the first unlock until reboot); "Complete" is accessible only while unlocked. https://developer.apple.com/documentation/uikit/encrypting-your-app-s-files
- [F] Health data is stored in class "Protected Unless Open" and "Access to the data is relinquished 10 minutes after the device locks". https://support.apple.com/guide/security/protecting-access-to-users-health-data-sec88be9900f/web
- [F] Pulse Commit already refuses to deliver when `isProtectedDataAvailable` is false (Orchestrator, two checks). So a folder write is attempted only while protected data is available. A fully locked phone is an existing failure ("device locked"), not a new one.
- [F] Competitors state the same limit: Health Auto Export "Your device must be unlocked when health data is read"; Health.md docs: "Allow Running When Locked only allows Shortcuts to start the action. It does not unlock HealthKit". https://help.healthyapps.dev/en/health-auto-export/automations/icloud-drive , health-md `apps/apple/docs/features/apple-shortcuts.md`
- [F] Health.md attempts folder exports from App Intents with `openAppWhenRun = false` (`iOS/AppIntents/ExportYesterdayHealthDataIntent.swift`) and from scheduled background runs, re-resolving the bookmark each time (`ExportIntentRunner`, `VaultManager.refreshVaultAccess`). [I] This shows the approach is in use in a shipping app, not that it is reliable: the same app's 3.1.1 release note says cloud folders lost their selection after restarts.
- **Not found in any source** (three searches): whether a folder bookmark resolves and a File Provider extension answers when the app process is launched in the background by Shortcuts (cold start, after reboot, days after the pick), and how long a coordinated write can wait for a cloud provider there. This is the prototype gate, not a documentation gap that more reading will close.
- [I] Files in another app's container or a provider's storage get the protection class that provider chose; Pulse Commit cannot rely on setting it.

### iCloud download and eviction

- [F] `URLUbiquitousItemDownloadingStatus`: `notDownloaded` ("Use startDownloadingUbiquitousItem(at:) to download it"), `downloaded` (local copy is stale), `current`. https://developer.apple.com/documentation/foundation/urlubiquitousitemdownloadingstatus
- [I, from a search summary; threads not opened; the second is about macOS] Forum reports say coordinated access does not always force a download, and opening a dataless iCloud Drive file can fail. https://developer.apple.com/forums/thread/764270 , https://developer.apple.com/forums/thread/809171
- [I] Replacing a file does not need its old content, so tree mode is not affected by eviction. Daily note mode reads the existing note first (ownership check below), so an evicted note needs a download and fails offline.
- [I] "Written" does not mean "synced". iCloud and third-party providers upload on their own schedule; the app cannot observe completion for third-party providers.

### Obsidian on iOS

- [F] Supported vault locations: `iCloud Drive/Obsidian/<vault>` ("Vaults should be inside the Obsidian folder within iCloud Drive ... Do not use the plain folder without the app icon") or `On My iPhone/Obsidian/<vault>`. https://obsidian.md/help/sync-notes , https://obsidian.md/help/sync/switch
- [F] "Avoid syncing the same vault across multiple services (e.g., using both Obsidian Sync and iCloud simultaneously)". With Obsidian Sync the vault should be local: "Store the vault On My iPhone". Dropbox, Google Drive, OneDrive and Syncthing "aren't officially supported on iOS" (same pages).
- [F] "Obsidian automatically refreshes your vault to keep up with any external changes" and "you can use other text editors and file managers to edit and manage notes". https://obsidian.md/help/data-storage
- [F, one forum report, 2025-03] An iOS Shortcut appended to a `.md` in an iCloud vault; Files showed it at once, Obsidian on iPhone showed it after "at least 20 minutes, sometimes hours", sometimes with conflict copies; writing to the local vault folder fixed it. https://forum.obsidian.md/t/98225
- [I] Coexistence:
  - Local vault + Obsidian Sync: a third-party write is a normal external change. It reaches other devices the next time Obsidian runs on the iPhone, because Sync runs inside Obsidian.
  - iCloud vault: iCloud uploads without Obsidian. A Mac sees the file in minutes; Obsidian on the same iPhone can lag.
  - Neither path writes to two sync services, so Pulse Commit adds no conflict source as long as it never edits a file the user edits. That is the reason for the "own files only" rule below.
- [I, from a search summary, page not opened] Notes in `On My iPhone/Obsidian` are removed when Obsidian is uninstalled.

### How competitors do folder export

| | Health.md | Health Auto Export |
|---|---|---|
| Location | Any picked folder: "Obsidian vault, iCloud Drive, or any local folder"; Dropbox-like providers through Files; Google Drive via its own API [F, App Store] | Fixed: "iCloud Drive → Auto Export → [automation name]" [F, help page]. No picker is described, so this is probably the app's own iCloud container [I] |
| Layout | Subfolder plus date placeholders (`{year}/{month}`), filename template, default `{date}` [F, docs] | One file per period (day, week, month, year), optional filename prefix [F] |
| Re-export | Overwrite, Append or Update (section merge). Docs advise against Append [F, `write-modes.md`] | Not documented [F] |
| Daily note | Injects frontmatter (optionally sections) into the user's existing note, preserving the body; 1 367-line merger [F, `MarkdownMerger.swift`] | none |
| Locked device | Keeps the dates pending, posts a notification, retries after unlock [F] | "device must be unlocked" [F] |
| Privacy label | Identifiers, Purchases, Usage Data; no Health data [F] | Data Not Collected [F, prior research] |

Reading [I]: Health.md's vault code is about 5 400 lines, most of it for bookmark drift, identity checks and merging into user notes. Pulse Commit should not copy that scope. One folder, own files only, overwrite only.

### App Review guideline 5.1.3

- [F] 5.1.3(ii): "Apps must not write false or inaccurate data into HealthKit or any other medical research or health management apps, and may not store personal health information in iCloud." 2.5.15: "Apps that enable users to view and select files should include items from the Files app and the user's iCloud documents." https://developer.apple.com/app-store/review/guidelines/
- [F] No Apple definition or staff answer was found. The closest developer question (Aug 2026) asks whether an app's own CloudKit container counts as "iCloud" under 5.1.3(ii) and what "personal health information" means; it has 0 replies. It does not cover a user-picked folder. https://developer.apple.com/forums/thread/844159
- [F] Precedents live in the App Store today: Health Auto Export documents an iCloud Drive automation; Health.md's description says "Turn Apple Health into daily Markdown notes in Obsidian, iCloud Drive or any folder"; MetricBridge writes to iCloud Drive by default (prior research).
- [I] Reading: the rule targets an app storing health data in iCloud on its own initiative (CloudKit, an app iCloud container). A folder the user picks in the system picker is the user saving a file; the app cannot even tell most providers apart. The risk is not zero and no source settles it.
- [D] Mitigations: name the feature "Files folder", never "iCloud"; no iCloud entitlement, no ubiquity container, no CloudKit; no default location; a consent line when the picked folder is in iCloud Drive; an App Review note. Fallback if rejected: refuse folders where `isUbiquitousItem` is true and resubmit (Q7).

## Design

### User flow and copy

Destinations list gets a fourth row [D]:

- Title `Files folder`. Subtitle when not set: `Write files to a folder you pick`. Subtitle when set: the folder name.
- Status: `● NOT SET`, `● REVIEW` (configured, consent missing), `● CONNECTED`, `● ACCESS LOST` (bookmark cannot be used; error color).

Screen `Destinations → Files folder` [D]:

1. Supertitle `$ ls ~/export`.
2. Empty state text: `Pick a folder in Files. Pulse Commit writes each exported day there as JSON and Markdown. Works with On My iPhone, iCloud Drive, an Obsidian vault and storage apps that appear in Files.`
3. Button `Choose folder` (after a pick: `Change folder`). Opens the system picker.
4. `FOLDER` card: folder name (SF Mono), provider hint when known (`iCloud Drive`, `On My iPhone`), optional `Subfolder` field (relative path, default empty).
5. `LAYOUT` segmented control: `Tree` (default), `Daily note`, `Both`.
6. Preview in `PCCodeBlock`, built from the current settings, for example:

   ```
   Health/
   ├── 2026-11-27/
   │   ├── summary.json
   │   ├── summary.md
   │   ├── samples/…
   │   ├── workouts/…
   │   └── routes/…
   └── 2026-11-27.md
   ```

7. Notes under the preview, shown by layout:
   - Tree: `Exporting the same day again replaces these files.`
   - Daily note: `Pulse Commit only replaces notes it wrote. If 2026-11-27.md already exists and is yours, that day fails and the note is left as is.`
   - Folder in iCloud Drive: `This folder is in iCloud Drive. Apple stores the files in your iCloud account.`
   - Always: `Files that sync through a storage app upload on that app's schedule.`
8. Button `Write test file`: writes `pulse-commit-test.txt` (text `Pulse Commit test · <timestamp>`, no Health data), reads it back, shows `✓ wrote pulse-commit-test.txt · 38 B` or the error. Needs no Health consent, same rule as the webhook "Send test" [F, webhook spec].
9. `Remove folder` (destructive, with confirmation `Stop exporting to this folder? Files already written stay there.`).
10. Obsidian hint, collapsed: `Obsidian: pick your vault folder under On My iPhone → Obsidian or iCloud Drive → Obsidian, then set a subfolder such as Health.`

Consent sheet (existing `HealthExportConsentSheet`), new disclosure [D]:

- Title: `Allow Health export to a folder?`
- Target: `<folder name>` plus `/<subfolder>` when set.
- Formats (Tree): `summary.json, summary.md, raw samples/*.json, workout files, and route files, one folder per exported day`. (Daily note): `One Markdown note per exported day with the summary and a YAML header of daily totals`. (Both): both sentences.
- Notice lines:
  1. `Pulse Commit will write the Health categories you selected into <folder name> each time you export to this destination.`
  2. `Any app or person with access to that folder can read the files. If the folder belongs to a storage app or syncs to a cloud service, that service stores and can process them under its own terms.`
  3. `If an AI agent or an automation reads this folder, it will process your Health data.`
  4. Only when the folder is in iCloud Drive: `This folder is in iCloud Drive. Apple stores the files in your iCloud account.`
- Deletion: `Remove this destination to stop future exports. Delete the files yourself in the Files app or in the storage service; resetting Pulse Commit removes only local data.`

All strings above avoid the forbidden tone words and must pass `scripts/verify-tone.sh`.

### What is written

Root for all paths: `<picked folder>/<subfolder>/`.

**Tree** [D]: the `[FileEntry]` set unchanged, at the same relative paths as the GitHub export. A folder that is a Git working copy, an iCloud folder read by a Mac agent, and the GitHub repository then have the same shape, and the existing agent guides and skills in `docs/guides` apply without change.

**Daily note** [D]: one file `YYYY-MM-DD.md`, flat in the root:

```markdown
---
pulse_commit: true
schema_version: "1.0"
date: 2026-11-27
timezone: Europe/Lisbon
generated_at: 2026-11-28T08:02:11Z
steps_total: 10055
active_energy_total: 919
resting_heart_rate_value: 53
hrv_sdnn_avg: 50
sleep_duration_minutes: 414
sleep_stage_deep: 45
workouts_count: 2
unavailable_categories: [nutrition]
---
<summary.md text, unchanged>
```

- Frontmatter keys are a mechanical flattening of `summary.json`: `metrics.<category>.<field>` becomes `<category>_<field>`; `unit` fields are dropped (units are fixed by schema 1.0); `workouts_count` and `state_of_mind_count` are counts. Only scalar values, no nested maps, because Obsidian Properties and Bases work on flat keys [I]. The exact key list is produced by a serializer test fixture, not by hand.
- `pulse_commit: true` is the ownership marker.
- Body is `summary.md` byte for byte in the first version. Its first line uses `*…*`, which Obsidian renders as italics, not bold [I]. A dedicated Obsidian flavor (heading, `-` bullets) is Q5.
- Additive rule: new frontmatter keys may appear when categories are added; existing keys keep name and meaning within schema 1.x.

**Both**: tree first, then the note.

### Re-export of the same day

- [D] Tree: every file in the new set replaces the file at the same path. Nothing is deleted. A file from an earlier export of that day that is no longer produced stays, which is what GitHub exports already do [F]. Deleting inside a user folder is the riskier default.
- [D] Daily note: if the note does not exist, create it. If it exists and its frontmatter contains `pulse_commit: true`, replace the whole file (user edits inside it are lost; the screen says so). If it exists without the marker, change nothing and fail that day with a clear message. Never append: a retry or a Today export would duplicate content, and Health.md's own docs advise against Append [F].
- [I] Re-export is idempotent for this destination, unlike GitHub (new commit), Telegram (new message) and webhook (new request). A retried run never duplicates folder output.
- Out of scope: merging frontmatter into a note the user wrote (Health.md "Daily Note Injection"). It needs a tolerant YAML reader and writer and is the main source of data-loss risk. Q4.

### Atomic writes

[D] Per exported day, inside one security-scope session:

1. Resolve the bookmark, `startAccessingSecurityScopedResource()`, `defer` stop (only when start returned true). If the bookmark is stale but usable, re-create and save it. **Spike-dependent**: whether a false return from `startAccessing` means "no access". Apple staff say the call is "not as essential" on iOS and files can be reachable without it (thread 797469) [F]. If the spike sees false with working writes, the rule becomes "attempt the write, classify by the write error".
2. Daily note only: coordinated read of the first 4 KB of an existing note to check the marker. Fail the day before writing anything if it is not ours.
3. One `NSFileCoordinator` (no presenter), `coordinate(writingItemAt: dayDirectory, options: .forMerging)` for the tree, and a separate `coordinate(writingItemAt: note, options: .forReplacing)` for the note. **Spike-dependent**: Health.md coordinates each file separately [F]; one coordination per day is fewer round trips to the provider but is untested on File Provider volumes.
4. Inside the accessor: create directories, then write each file with `Data.write(options: .atomic)`. Order: `samples/`, `workouts/`, `routes/`, `summary.md`, and **`summary.json` last**. A reader treats a day folder without `summary.json` as incomplete; a re-exported day always has a complete older or newer `summary.json`.
5. Verify: every written file exists with the expected byte count (`FileManager.attributesOfItem` size only; no timestamp or disk-space API, so `PrivacyInfo.xcprivacy` needs no new required-reason entry [I, reason codes not re-verified today]).
6. On any error: throw; do not delete files already replaced. The next export of that day repairs it.

Limits, stated honestly:

- [I] This is atomic per file and ordered per day, not a single atomic unit for a multi-file day. A true directory swap is possible only for the first export of a day and behaves differently per provider; the spike measures whether it is worth doing.
- [I] Sync services upload files in their own order, so a remote reader can briefly see a partial day. The `summary.json`-last rule is the documented way to detect it.
- [D] The coordinated call runs off the main actor with a bounded wait: 10 s per day for the coordination to be granted, then `coordinator.cancel()` and fail with "storage provider did not respond". This keeps the destination inside the App Intents budget that issue #54 addresses [F, open issue #54]. [I] `cancel()` stops a request that is still waiting; it does not interrupt an accessor block that is already writing. The bound therefore covers the wait for the grant. Writes inside the accessor are local file-system calls and are expected to be fast; the spike measures both parts separately.
- [D] The folder sink does not retry inside a run. A failed write is reported at once.

### Consent identity for a folder

Constraints: bookmark bytes change when a stale bookmark is refreshed; the resolved path of a cloud folder can drift between launches (Health.md issue #140 [F]); file-provider volumes often expose no persistent identifier [F, Health.md code comment]. So neither bookmark bytes nor path can be the identity.

[D] `HealthExportDestinationIdentity.folder(pickID: String, displayName: String, subfolder: String, layout: String)`:

- `pickID`: a UUID generated when the user confirms a folder in the picker, stored next to the bookmark. Every pick creates a new id, including re-picking the same folder. Refreshing a stale bookmark keeps the id.
- `displayName`: the folder's localized name captured at pick time (`localizedNameKey`, not the raw last path component, which for the iCloud Drive root is a provider identifier [F, Health.md comment]).
- `subfolder` and `layout` (`tree`, `note`, `both`): changing either changes where or what is written, so consent is required again.
- `HealthExportDestinationKind.folder`, raw value `folder`, equal to the sink id.
- New consent is required after: a new pick, a subfolder or layout change, a category change (existing rule), a disclosure version change, Remove folder, Reset all data.
- [D] If the resolved folder's current name differs from the stored `displayName` (the user renamed or moved it), the destination goes to `● REVIEW`: consent is invalidated and the user confirms the new name. Whether provider names are stable enough for this rule is a spike item; if they are not, the rule is dropped and the screen simply shows the current name.
- The app cannot know who syncs or reads the folder. The disclosure is therefore conditional ("If the folder ... syncs to a cloud service"), with one concrete line when `isUbiquitousItem` is true.

### Storage

- [D] Bookmark data, `pickID`, `displayName`, provider hint, subfolder and layout live in `PreferencesStore` (UserDefaults; CA92.1 is already declared), under `pulse_commit.folder.*`, plus `pulse_commit.folder.export_enabled`. They are not secrets, they are cleared by `preferences.reset()`, and Health.md stores its bookmark the same way [F]. Keychain would survive reinstall with a bookmark that can no longer resolve [I].
- Setters invalidate consent on change, like the GitHub setters do [F].
- History, errors and logs show the display name and relative file paths only, never the absolute path (it contains the provider and container identifiers).

### Shortcuts and intents

[D]

- `DestinationOption`: `both`, `githubOnly`, `telegramOnly`, `webhookOnly` keep identifier and meaning. New case `folderOnly` ("Files folder only"). `allEnabled` adds `folder`.
- `IntentRunner.configuredSinkIds` adds `folder` when enabled and a bookmark is stored. It does not resolve the bookmark there; access is checked at delivery.
- `Export Last Day` and `Backfill Range` run all configured sinks [F], so they include the folder once it is set up, as they include the webhook today.
- `IntentError`: the webhook-specific cases (`webhookNotConfigured`, `webhookNotSelected`, `selectedDestinationNotConfigured(webhookConfigured:)`) become general over "destinations that are not part of Both". New messages:
  - `Set up the Files folder destination in Pulse Commit first.`
  - `Only destinations outside "Both" are set up. Set Destinations to the one you use or to All configured destinations.`
  - `No destinations configured. Connect GitHub, Telegram, a Webhook or a Files folder in Pulse Commit.`
- A run that fails because folder access was lost throws `Export failed: see history`, and History carries the action text (below). A dedicated intent error `Open Pulse Commit and choose the export folder again.` is added for `folderAccessLost`, in the same way `consentRequired` is surfaced today [F, `IntentRunner.run`].
- No new intent in this spec. "Return data as a file" stays a separate item (prior research 7.3).

### Run coupling

[F] One failing sink fails the run, the cursor stays, and a retry repeats GitHub, Telegram and webhook deliveries.

[I] A folder on a cloud provider is the destination most likely to fail for reasons outside the app (provider signed out, extension not responding, access bug after reboot). With all destinations enabled it could fail the nightly run and cause duplicate Telegram messages on retry.

Some folder failures are not transient [I]:

- Daily note layout in a folder where the user keeps their own `YYYY-MM-DD.md` notes: the "not ours" rule fails that day on every run, and a Today export hits the note the user is writing. With all destinations enabled this fails the whole run every night until the user changes the setup.
- An evicted note while offline, and a renamed folder waiting in `● REVIEW`, fail every run until the user acts.

[D] First version keeps the existing all-or-fail rule, and:

- makes cloud reliability a gate criterion (below);
- treats the note collision as a setup problem: when the layout includes Daily note and the subfolder is empty, the screen pre-fills `Health` and shows `Use a folder that does not hold your own daily notes.`; the guide says the same;
- states plainly that **Daily note layout is not safe to point at a folder that holds the user's own daily notes** until Q3 or Q4 is resolved.

Alternatives for the owner: record per-destination results in the Orchestrator so one destination cannot fail the others (Q3, separate and larger change), or skip a foreign note and report it in the History reference instead of failing (Q4; conflicts with the earlier "no silently partial output" decision unless the skip is shown).

### Failure modes and History

`FolderDeliveryError: LocalizedError`, description `folder <name>: <reason>`. Success reference (new History column `folderReference`): `<name> · 14 files` for tree, `<name> · 2026-11-27.md` for note, `<name> · 14 files + note` for both. No URL: there is no documented deep link into Files [I].

| Case | Detection | History text after `folder <name>: ` | Kind |
|---|---|---|---|
| No bookmark, resolve throws, or `startAccessing` returns false | resolve / start | `access lost. Open Destinations → Files folder and choose the folder again.` | `folderAccessLost` |
| Folder deleted or provider removed | resolve error or missing directory | `folder not found. Choose the folder again.` | `folderAccessLost` |
| Stale bookmark, still usable | `bookmarkDataIsStale` | none; bookmark is refreshed silently | - |
| Provider does not answer in 10 s | coordination timeout | `the storage provider did not respond in 10 s. Open Files, check that the folder opens, then retry.` | - |
| Read-only location | `NSFileWriteVolumeReadOnlyError`, `NSFileWriteNoPermissionError` | `this folder cannot be written to.` | - |
| No space | `NSFileWriteOutOfSpaceError` | `not enough free storage.` | - |
| Note exists and is not ours (repeats on every run until the setup changes) | marker check | `2026-11-27.md exists and was not written by Pulse Commit. Nothing was changed. Set a subfolder in Destinations → Files folder.` | - |
| Existing note cannot be read (evicted, offline) | coordinated read error | `could not read the existing 2026-11-27.md. Open the folder in Files to download it, then retry.` | - |
| iPhone locks during the write | protected-data error from the file system | `iPhone locked during the write. Unlock and retry.` | `deviceLocked` |
| Other write error | Cocoa error | `could not write samples/steps.json (Cocoa 512).` | - |
| Invalid subfolder | validation in the UI and in the sink | not reachable in a run; the UI refuses `..`, a leading `/`, `:` and empty components | - |

`folderAccessLost` needs a catch branch in `Orchestrator.execute` next to `sessionExpired` [F, existing pattern], a History detail action "Choose folder again" that opens the destination screen, and the `● ACCESS LOST` status in Destinations.

History schema: add `folderReference: String?` to `HistoryEntry`. Because `SchemaV2` is in the submitted 1.0.2 build [F], this is `SchemaV3` (1.3.0): freeze `SchemaV2` as a nested model copy the way `SchemaV1` is, add a lightweight V2 → V3 stage, extend `SchemaMigrationTests` with a V2 store fixture. `HistoryEntrySnapshot`, `HistoryRowModel` and `HistoryDetailView` get the new field.

### Reset all data and removal

[D]

- `Remove folder`: delete bookmark and all `pulse_commit.folder.*` keys, invalidate `.folder` consent, set the toggle off. Files stay.
- `Reset all data`: the same through `preferences.reset()` and `consentStore.reset()` (the new kind is covered by `CaseIterable`). Files stay. The confirmation dialog text stays as is; the privacy copy says the files remain.
- The app never deletes exported files or folders. It does not call `stopAccessing` on anything it did not start.
- [I] iOS may keep listing Pulse Commit under Settings → Privacy & Security → Files and Folders after a reset; the app cannot remove that entry. Checked in the spike.
- Reinstall or restore from backup: the stored bookmark may no longer resolve. The destination shows `● ACCESS LOST` and asks for a new pick; consent is required again because the pick id changes.

### Code

HealthCore (pure Foundation, tested with `swift test` on temp directories):

- `Sinks/Folder/FolderSink.swift` (`id = "folder"`), `FolderLayout` (`tree`, `note`, `both`), `FolderWritePlan` (maps `[FileEntry]` plus the note to relative paths and write order), `FolderSinkError`.
- `Sinks/Folder/FolderAccess.swift`: protocol with `withRoot(_ body: (URL) throws -> T) throws -> T` (scope start/stop and bookmark handling live behind it) and `FileCoordinating` (coordinated read/write with timeout). Production coordinator adapter here; the bookmark-backed access implementation is in the app.
- `Serializers/DailyNoteSerializer.swift`: frontmatter from `DailySnapshot` plus the `summary.md` body; `isPulseCommitNote(_ head: Data) -> Bool`.
- `authorizePayload` closure checked right before the first write of each day, as the other sinks do [F].

App:

- `Composition/FolderBookmarkStore.swift` (create, resolve, refresh, remove; `pickID`), `Composition/AppContainer+Folder.swift` (settings, consent scope, `configuredFolderTarget`, `folderExportIsReady`), `Composition/FolderDestinationSink.swift` (wraps errors with the display name, like `WebhookDestinationSink`).
- `Consent/HealthExportConsent.swift`: kind, identity, disclosure.
- `UI/Destinations/FolderDestinationView.swift` and model; row in `DestinationsView`; route in `RootTabView`.
- `Intents/IntentSupport.swift`, `Orchestrator.swift` (reference column, `folderAccessLost`), `AppContainer+default.swift` (factory and verifier branch), History files, `SchemaV3`, `PreferencesStore`, `HomeContainerView` (configured flag), `HealthExportConsentSheet` (general notice block), `MarketingDemo`, `OnboardingView` copy.
- No third-party code, no comments in new code, tests first.

## Privacy policy, listing and other copy

Changes ship in the same release as the feature, not earlier (same rule as the webhook spec [F]).

`docs/legal/privacy-policy.md` [D]:

- "Where your data goes", consent sentence: add "or the folder you pick, its subfolder and layout".
- New paragraph: "Files folder exports write `summary.json`, `summary.md`, raw `samples/*.json`, workout JSON and route files, or one Markdown note per day, into a folder you pick with the system file picker. Pulse Commit makes no network request for this destination. If the folder belongs to a storage app or syncs to a cloud service (for example iCloud Drive, Dropbox or Google Drive), that service uploads and stores the files under its own terms, and anyone with access to the folder can read them. Pulse Commit cannot see where the files go after it writes them and cannot delete them."
- Destination list: add "A folder you pick in Files (no host contacted by the app)". The host list and "No other host is contacted" stay unchanged and stay true for the app.
- "How to revoke": new step "Open Destinations → Files folder and tap Remove folder. This deletes the saved folder access and its consent. You can also turn off access in iOS Settings → Privacy & Security → Files and Folders. Files already written stay in the folder."
- "How to delete data": "delete the exported files in the Files app or in the storage service".
- "Third-party services": "The storage app or cloud service behind the folder you pick, if any."
- "HealthKit-specific notice": keep; add "Pulse Commit has no iCloud container and does not store Health data in iCloud itself. Files reach iCloud Drive only when you pick a folder there."
- Update the date. `LegalDocsTests` gets matching assertions.

`PrivacyView.swift`: add the folder to "Where your data goes" and "Reset is in your hands" ("or files in your folder"); the host sentence gets "A Files folder export contacts no host".

`Info.plist`: both Health usage strings list the destinations and are matched exactly by `InfoPlistTests` [F]. New wording: "... to your GitHub repository, Telegram chat, HTTPS webhook or a folder you pick."

`docs/store/listing.md`:

- What's New: "New Files folder destination: each exported day is written as JSON and Markdown into a folder you pick: On My iPhone, iCloud Drive, an Obsidian vault or a storage app in Files. Optional daily note with a YAML header." and "Shortcuts exports can target Files folder only."
- Description: add the destination to the first paragraph, to step 2, a paragraph on layout and re-export, and to the privacy paragraph ("Folder exports contact no host; a storage service behind the folder may upload them").
- Promotional text and keywords: `obsidian` is a third-party trademark and `StoreListingTests.test_keywords_containNoThirdPartyTrademarks` exists [F]. Use `files,folder,vault,notes`; mention Obsidian in the description only if the owner accepts that (Q8).
- Anti-positioning line: with a local folder nobody is excluded by "If you don't have a GitHub repo, a Telegram bot or your own HTTPS endpoint, this isn't for you". Rewording or dropping it is an owner decision (Q6); `StoreListingTests` asserts the line [F].
- Privacy nutrition note: add the folder to the user-directed transfers the Account Holder must consider.

Other files that name the destinations [F, grep for "webhook" today]:

- `AGENTS.md` and `CONTRIBUTING.md` (destination list; host rule unchanged), `README.md`, `ChangelogView.entries`.
- `docs/legal/terms.md` line 13 (warranty sentence that lists what exports can fail for): add the folder and the storage service behind it.
- `docs/store/screenshots-plan.md`: `05-destinations.png` says "three configured"; decide whether a folder screenshot replaces one of the set.
- `PulseCommit/Consent/HealthExportConsentSheet.swift`: the notice block is named and identified for the webhook only (`webhookNotice`, `consent.webhook.notice`); generalize it so the folder notice lines render the same way.
- `PulseCommit/Marketing/MarketingDemo.swift`: the demo container seeds three destinations and history rows; decide whether the demo shows the folder (it feeds screenshots and the hero video).
- `OnboardingView` first-screen sentence.
- `docs/guides`: new `obsidian.md` (where vaults live, Obsidian Sync versus iCloud, the daily note format, the subfolder advice); update `agents-overview.md`.
- Site pages and their tests (separate repository).
- App Review notes: there is no `docs/operations/app-review-notes.md` in this tree (`docs/operations` holds only the GitHub App, repeat-export and workout-detail documents) [F]. The text below goes into App Store Connect by the Account Holder.

App Review note [D]: "Files folder: the user picks a folder with the system document picker and the app writes the export files there on the user's request. The app has no iCloud entitlement, no CloudKit and no iCloud container, makes no network request for this destination, and the developer receives no data. To test: Destinations → Files folder → Choose folder → On My iPhone → Write test file."

## Test plan

### Unit tests (written first; temp directories; no device)

HealthCore:

- Tree: every `FileEntry` lands at root + subfolder + path with identical bytes; nested directories are created.
- Write order: `summary.json` is written last (recording file system double).
- Re-export: changed files are replaced, an extra old file stays, no file outside the day folder is touched.
- Note: frontmatter keys equal the flattening of the `summary.json` fixture; values are scalars; body equals `summary.md` bytes; `pulse_commit: true` present; unavailable categories listed.
- Note ownership: missing note is created; note with the marker is replaced; note without the marker is untouched and the day fails; a note whose marker appears only in the body, not the frontmatter, counts as not ours.
- Both: tree and note written; a foreign note fails the day before any tree file is written.
- Failure injection: error on the third file surfaces as `FolderSinkError` with the relative path only; error text never contains the absolute path.
- Coordinator double: timeout produces the "did not respond" error and calls `cancel()`.
- `authorizePayload == false` writes nothing.
- Subfolder validation rejects `..`, absolute paths and empty components.

App:

- Consent: identity changes with a new pick id, subfolder, layout; stays equal after a bookmark refresh; `consentStore.reset()` clears `.folder`.
- `DestinationOption`: `both` never contains `folder`; `folderOnly` is exactly `folder`; `allEnabled` contains it; `IntentRunner` error matrix for folder-only setups.
- Orchestrator: `folderAccessLost` maps to its error kind; `folderReference` stored on success; a folder failure fails the run and leaves the cursor (documents the coupling).
- Reset and Remove clear every `pulse_commit.folder.*` key and leave a temp folder's files in place.
- `SchemaV3` migration from a V2 store keeps rows and `webhookReference`.
- Render tests for the screen states (not set, review, connected, access lost) in the style of `WebhookScreenRenderTests`.
- Info.plist, legal and listing tests updated with the new copy.

Not covered by unit tests, by nature: real bookmarks, security scope, File Provider extensions, iCloud, background launches.

### Prototype gate on a physical iPhone (before any production code)

A debug-only spike build (branch, not merged): one screen with Choose folder, a log, and one App Intent "Folder Spike Write" (`openAppWhenRun = false`) that resolves the stored bookmark and writes a 14-file tree plus a note, logging each step with timings to a local file. No Health data is needed; synthetic content is enough, which also keeps the spike outside the consent rules.

Device: owner's iPhone 16 Pro on the current iOS. Record iOS version and provider app versions.

Locations:

- L1 `On My iPhone/<new folder>`
- L2 `On My iPhone/Obsidian/<vault>/Health`
- L3 `iCloud Drive/<new folder>`
- L4 `iCloud Drive/Obsidian/<vault>/Health`
- L5 one third-party provider the owner uses (Dropbox or Google Drive)
- L6 optional: Nextcloud or Working Copy

Scenarios, each per location:

| # | Scenario | Pass |
|---|---|---|
| S1 | Pick, write in foreground | all files present, byte counts match |
| S2 | Force-quit, run the intent from Shortcuts with the phone unlocked | written, no UI, under 10 s |
| S3 | Personal automation at a fixed time, phone unlocked and in use | written |
| S4 | Same automation, phone locked for over 15 minutes | records what happens (expected in the real app: stopped earlier by the lock check). Informational |
| S5 | Reboot, unlock, do not open the app, run the intent | written. This is the known weak spot |
| S6 | 7 consecutive days of the daily automation without opening the app | 7 of 7 for L1 and L2; at most 1 miss for L3 to L5, with the cause logged |
| S7 | Install an app update over the top (new build), run the intent | written |
| S8 | Airplane mode | L1, L2 written; L3 to L5: written locally or a clean error within 10 s, never a hang. Also records whether `cancel()` ends a stuck request |
| S9 | Existing note evicted from iCloud ("Remove Download"), then note re-export online and offline | online: replaced; offline: clean error |
| S10 | Rename the folder in Files, then move it | records whether the bookmark follows and what name is reported |
| S11 | Revoke in Settings → Files and Folders; delete the folder; sign the provider out | clean "access lost" error each time |
| S12 | Lock the phone during a 30-day backfill write | no corrupt or zero-byte file; error is distinguishable |
| S13 | Obsidian open on the vault during the write (L2, L4) | no hang over 10 s; note appears in Obsidian; no conflict copy |
| S14 | Obsidian Sync on L2: write with Obsidian closed, then open it | file syncs to a second device, no duplicate |
| S15 | Reset in the spike (drop the bookmark) | files stay; note what Settings → Files and Folders shows |

Also measured: `[]` versus `.minimalBookmark` (S5, S6, S7); how often `bookmarkDataIsStale` is true and whether refresh works in the background; whether `startAccessing` returns false on a usable URL; whether `localizedName` is stable across launches (decides the rename rule); whether `isUbiquitousItem` identifies L3 and L4; whether `Data.write(.atomic)` leaves visible temporary files in the provider; time spent waiting for coordination; whether a whole-day directory swap works per provider.

Go / no-go [D]:

- **Go** for the full feature: S1, S2, S3, S5, S7 pass on L1 to L4, S6 meets its threshold, no hang over 10 s anywhere.
- **Go with a narrower claim**: L1 and L2 pass but cloud locations miss the threshold. Ship with copy that says cloud folders can need the app opened, and keep the coupling question (Q3) open before enabling by default in "all destinations".
- **No-go**: S2 or S5 fails on L1 (local storage). Then the destination cannot be used from Shortcuts, which is the product's main path; fall back to a manual-only "Save to Files" export or drop it.

The spike report (a comment on the spike issue) lists every cell of the matrix with pass, fail or not run. Device results are never inferred from simulator runs.

## Risks

1. **Background access to the folder is unproven** [I]. One open-source competitor does it; Apple has an open bug for local bookmarks losing access (thread 807611) and advice to test after reboot. Mitigation: the gate above.
2. **Run coupling** [F + I]. A flaky folder fails the nightly run and repeats other deliveries. Mitigation: gate thresholds, Q3.
3. **5.1.3(ii) wording** [F text, I reading]. Mitigation: naming, no iCloud entitlement, consent line, review note, fallback to refusing iCloud folders.
4. **Data loss in a vault, and its mirror image** [I]. Overwriting a user's daily note would be the worst outcome of this feature. Mitigation: marker rule, no merge, no delete, test coverage. The cost of that rule: in a folder with the user's own daily notes the note layout fails every run, and under all-or-fail that blocks every other destination too (see Run coupling). Mitigation: pre-filled subfolder, explicit copy, Q3 and Q4.
5. **"Written" is not "synced"** [I]. Users will read a success row as "my Mac has it". Mitigation: copy on the screen and in the guide; no claim about sync.
6. **Coordination hang** [I] with a provider extension that does not answer. Mitigation: 10 s bound, off the main actor, issue #54.
7. **Provider differences** [F for the empty-directory bug and path drift]. Mitigation: no enumeration in the write path, pick id instead of path.
8. **Obsidian iCloud lag on the same iPhone** [F, one report]. Mitigation: guide recommends a local vault with Obsidian Sync, or reading on the Mac.
9. **Scope growth** [I]: filename templates, date folders, merge modes, several folders. Health.md's code size shows where that leads. Mitigation: the out-of-scope list.
10. **Schema change** [F]: third SwiftData version within a few weeks; a wrong frozen V2 copy breaks upgrades. Mitigation: migration test from a real V2 store.
11. **Required-reason APIs** [I]: file timestamp and disk space APIs need manifest entries. Mitigation: do not call them; if the spike shows they are needed, add the entries after checking Apple's current reason list.

## Acceptance criteria

- [ ] Spike report posted with the full matrix and a go decision by the owner.
- [ ] A folder can be picked, changed and removed; the screen shows name, provider hint, layout, preview, last result.
- [ ] Tree layout writes the same relative paths and bytes as the GitHub export for the same day.
- [ ] Daily note layout writes `YYYY-MM-DD.md` with flat YAML frontmatter and the `summary.md` body.
- [ ] Re-export replaces own files, never appends, never deletes, never changes a note without the marker.
- [ ] `summary.json` is the last file written for a day.
- [ ] Consent is required per pick, subfolder, layout and category set; a bookmark refresh does not ask again.
- [ ] `both` in saved shortcuts behaves exactly as before; `folderOnly` and `allEnabled` work; intent errors name the folder case.
- [ ] Every failure mode in the table produces its History text; no absolute path appears in History, errors or logs.
- [ ] Lost access shows `● ACCESS LOST`, a History action, and recovers after a new pick and consent.
- [ ] Remove folder and Reset all data delete bookmark, settings and consent; exported files remain.
- [ ] No coordinated call runs on the main actor; a coordination request that is not granted within 10 s is cancelled and reported.
- [ ] No new entitlement, no iCloud container, no third-party code, no new outbound host; `PrivacyInfo.xcprivacy` unchanged or updated with verified reasons.
- [ ] `SchemaV3` migration test passes from a V2 store.
- [ ] Privacy policy, terms, PrivacyView, Info.plist strings, listing, screenshots plan, changelog, README, AGENTS.md, CONTRIBUTING.md, guides and the site are updated in the same release; tone script and copy tests pass.
- [ ] With Daily note layout and an empty subfolder, the screen pre-fills a subfolder and warns about the user's own daily notes.
- [ ] `swift test` and the full signed iOS suite pass (xcodebuild runs serialized).
- [ ] On the owner's iPhone with the release candidate: one manual export and one Shortcuts automation export to L1 and to the owner's real target folder, checked in Files and, if used, in Obsidian.

## Issue breakdown

1. **Spike: Files folder access from a background App Intent on a physical iPhone.** Debug-only branch with the picker, bookmark store variants and the spike intent. Deliverable: the matrix above filled in, timings, a recommendation (`[]` or `.minimalBookmark`, rename rule yes or no, directory swap yes or no, go / narrower / no-go). Needs the owner's phone; an agent prepares the build and the checklist, the owner runs it. Blocks 2 to 4.
2. **HealthCore: `FolderSink`, `FolderWritePlan`, `DailyNoteSerializer`.** Test-first on temp directories with the `FolderAccess` and `FileCoordinating` doubles. No app target changes. Do not touch: `PulseCommit/`, other sinks. Depends on 1 only for the coordination and atomic-write choices.
3. **App: folder destination end to end.** Bookmark store, settings, consent kind and disclosure, Destinations screen, factory and verifier wiring, `DestinationOption.folderOnly`, intent errors, Orchestrator reference and `folderAccessLost`, History UI, `SchemaV3`, Reset and Remove. Depends on 2. Do not touch: HealthCore sink internals, legal and store docs.
4. **Copy and docs.** Privacy policy, terms, PrivacyView, Info.plist strings, listing, screenshots plan, changelog, README, AGENTS.md, CONTRIBUTING.md, App Review note text for the Account Holder, `docs/guides/obsidian.md`, site pages, and their tests. Can run in parallel with 3 once the copy in this spec is approved; lands in the same release branch. Do not touch: Swift sources other than `PrivacyView.swift`, `ChangelogView.swift` and the copy tests.

Each issue needs two independent reviews and green automatic checks before merge, per the repository workflow.

## Out of scope

Merging into notes the user wrote, appending, deleting stale files, filename or folder templates (`{year}/{month}`), more than one folder, CSV or ZIP output, a per-destination category selection, a new background schedule, sync status reporting, an Obsidian plugin, an "export returns a file" intent, automatic finished-workout delivery to a folder, changing the Orchestrator's all-or-fail rule.

## Open questions for the owner

- **Q1. Release.** 1.0.3 or 1.1? The feature adds a destination, a schema version and listing changes.
- **Q2. Default layout.** Tree (recommended, matches GitHub and the guides) or Daily note?
- **Q3. Run coupling.** Accept that a folder failure fails the whole nightly run (current rule for every sink), or first change the Orchestrator to record per-destination results? The second is a separate, larger change. It decides how strict Q4 has to be.
- **Q4. Existing daily notes.** Recommended: never touch a note Pulse Commit did not write, and fail that day visibly. Under the current all-or-fail rule this fails the whole run every night if the folder holds your own daily notes, so the recommended setup is a separate subfolder. Alternatives: (a) skip a foreign note and say so in History instead of failing; (b) Health.md-style frontmatter injection into your own daily notes, later. Do you use Obsidian's daily notes with the same `YYYY-MM-DD.md` name in the folder you would pick?
- **Q5. Note body.** Keep `summary.md` byte for byte (first line renders as italics in Obsidian), or add an Obsidian Markdown flavor with a heading and `-` bullets?
- **Q6. Anti-positioning line.** With a local folder the "this isn't for you" sentence no longer excludes anyone. Reword, keep, or drop?
- **Q7. iCloud and 5.1.3(ii).** Ship with iCloud Drive folders allowed and the mitigations above (recommended, with precedents), or refuse iCloud folders in the first version to remove the review risk?
- **Q8. Naming Obsidian.** Name Obsidian in the screen hint, the guide and the listing description? Keywords cannot contain it under the existing test.
- **Q9. Which locations matter to you.** Your own setup decides L5 and L6 in the spike and which vault sync (Obsidian Sync or iCloud) gets tested.
- **Q10. Frontmatter keys.** Mechanical `<category>_<field>` names (stable, a bit long) or a short hand-picked list (`steps`, `sleep_minutes`, `hrv_ms`) that needs maintaining?

## Not verified

- Everything in the prototype gate. No device test was run for this spec.
- Whether `[]` or `.minimalBookmark` is the right creation option on iOS; Apple's sample and Apple staff statements point in slightly different directions.
- That Health Auto Export's "iCloud Drive → Auto Export" is its own iCloud container (inferred from the fixed path).
- Obsidian's handling of flat versus nested frontmatter, the uninstall behavior of `On My iPhone/Obsidian`, and Obsidian Sync picking up external writes on iOS: from prior knowledge or search summaries, pages not all opened.
- Required-reason API codes for file timestamps and disk space: Apple's reference page with the codes was not readable today.
- How App Review applies 5.1.3(ii) to picker-based exports: only guideline text and live precedents were checked.
- `isProtectedDataAvailable` timing after lock relative to HealthKit's 10-minute window.

## Sources

Apple:
- https://developer.apple.com/documentation/uikit/providing-access-to-directories
- https://developer.apple.com/documentation/foundation/nsurl/bookmarkcreationoptions
- https://developer.apple.com/documentation/foundation/nsfilecoordinator
- https://developer.apple.com/documentation/uikit/encrypting-your-app-s-files
- https://developer.apple.com/documentation/foundation/urlubiquitousitemdownloadingstatus
- https://support.apple.com/guide/security/protecting-access-to-users-health-data-sec88be9900f/web
- https://developer.apple.com/app-store/review/guidelines/ (5.1.3, 2.5.15)
- Forums: https://developer.apple.com/forums/thread/766646 , https://developer.apple.com/forums/thread/797469 , https://developer.apple.com/forums/thread/807611 , https://developer.apple.com/forums/thread/741560 , https://developer.apple.com/forums/thread/844159 , https://developer.apple.com/forums/thread/764270 , https://developer.apple.com/forums/thread/809171

Obsidian:
- https://obsidian.md/help/sync-notes
- https://obsidian.md/help/sync/switch
- https://obsidian.md/help/data-storage
- https://forum.obsidian.md/t/apple-shortcut-to-capture-text-by-editing-md-files-directly-not-reflected-in-mobile-vault-instantly-avaiable-on-laptop/98225

Competitors:
- https://github.com/CodyBontecou/health-md (read today: `apps/apple/HealthMd/Shared/Managers/VaultManager.swift`, `Shared/Protocols/ProductionAdapters.swift`, `Shared/Utilities/AtomicFileWriter.swift`, `Shared/Export/MarkdownMerger.swift`, `iOS/AppIntents/*`, `apps/apple/docs/features/{vault-folder-selection,write-modes,daily-note-injection,folder-organization,scheduled-exports,apple-shortcuts}.md`)
- https://apps.apple.com/us/app/health-md/id6757763969
- https://help.healthyapps.dev/en/health-auto-export/automations/icloud-drive

Pulse Commit code read today: `Packages/HealthCore/Sources/HealthCore/Sinks/{Sink,GitRepoSink}.swift`, `Sinks/Webhook/*`, `Sinks/GitHub/GitHubSink.swift`, `Serializers/{SnapshotFileSetBuilder,SummaryMarkdownSerializer,SummaryJSONSerializer}.swift`, `PulseCommit/Consent/HealthExportConsent.swift`, `Intents/*`, `Orchestrator/{Orchestrator,SnapshotPipeline}.swift`, `Composition/AppContainer+{default,Webhook}.swift`, `Composition/WebhookDestinationSink.swift`, `Persistence/{HistoryEntry,SchemaV1,SchemaV2,PreferencesStore}.swift`, `UI/Settings/{SettingsView,PrivacyView}.swift`, `UI/Destinations/DestinationsView.swift`, `PrivacyInfo.xcprivacy`, `Info.plist`, `project.yml`, `docs/specs/2026-11-26-webhook-destination.md`, `docs/legal/privacy-policy.md`, `docs/store/listing.md`, tests listed in the text.
