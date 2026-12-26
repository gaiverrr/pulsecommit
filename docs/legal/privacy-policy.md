## Privacy Policy

Pulse Commit has no servers. No developer collects, stores, or sees your data.

Last updated: 2026-12-26.

## What we collect

Nothing. The app reads selected Apple Health data on your device and writes it directly to destinations you configure. The developer operates no backend, no analytics, no telemetry, no crash reporter, no advertising SDK.

## Where your data goes

Before a Health export, Pulse Commit requires separate affirmative consent for each exact destination. The disclosure identifies the selected categories and the GitHub repository, branch and subdirectory, the Telegram chat and topic, or the webhook host and port. For a webhook the sheet does not show the rest of the URL, but the consent applies only to the exact URL you saved. A changed destination, category set or disclosure version requires consent again. For Telegram the consent also states whether a ZIP is attached: turning Attach ZIP off narrows it to the text, and sending a ZIP needs consent again after you turn that setting back on.

GitHub exports contain `summary.json`, `summary.md`, raw `samples/*.json`, workout JSON and route files when available. With Agent files on, the export also keeps `latest.json`, `index.json`, `daily.csv`, `README.md` and one weekly digest per week (`weekly/*.json` and `.md`) in that folder: the same daily values in one place and their weekly averages, for the same repository and categories. Repository collaborators and organization readers can access them; if the repository is public, anyone can. GitHub retains commits under the repository and account settings.

Telegram exports contain a Markdown summary and, while Attach ZIP on the Telegram screen is on, a ZIP attachment with the exported files. With Attach ZIP off, only the summary text is sent. Chat members, bot operators and Telegram may process and retain them. An AI service may also process a message only when you chose an AI-backed bot or chat. Pulse Commit itself has no AI integration.

The Webhook screen has two separate permissions for one URL: daily exports and finished workouts. Either can be on alone, and changing or removing the URL turns both off. With Daily export on, webhook exports send one HTTPS POST per exported day to the URL you enter, with an optional token you set. Each request contains `summary.json`, the `summary.md` text and a list of the files in the export. For the categories you selected, `summary.json` includes each workout's details (Health ID, type, source app or device, start and end time, duration, elapsed and moving time, distance, pace or speed, energy, average and maximum heart rate, effort, 1-minute heart rate recovery, heart-rate zones, laps and segments, and whether route points were available for the export), per-source energy totals, wrist temperature with its source, and State of Mind entries. Sources are given by name and bundle identifier. `summary.json` also includes this iPhone's device name, time zone, app version, export time, latest sample time and any categories that could not be read. The file list has the path and size of each file; workout and route file names contain the workout's Health ID and type. The owner of that URL receives it and can read, keep and share it. Pulse Commit cannot delete it. Raw sample files, workout files and routes are not sent. A request that fails with a network error, HTTP 408, 429 or 5xx is sent up to 3 times in total, so the endpoint may receive the same export more than once. Other HTTP errors are not retried. The Test button sends a request with no Health data. If a third-party AI service runs behind your endpoint, that service receives the data too. Pulse Commit itself has no AI integration.

If you separately opt in to automatic finished-workout messages, Pulse Commit checks Apple Health for workouts saved during the last 72 hours after that opt-in time. It sends one text-only Telegram message per workout to the exact bot, chat and optional topic shown in the disclosure. The message can contain workout type, local start and end time with timezone, recorded duration, elapsed and moving time, and available distance, energy, pace or speed, average and maximum heart rate (from the workout, or from heart-rate readings recorded during it when the workout has none), laps and segments. It does not include route or GPS points, raw heart-rate samples, custom heart-rate zones, full-day totals, ZIP files or JSON. Delivery can be delayed while the iPhone is locked, offline or not given background time.

If you separately opt in to finished-workout requests on the Webhook screen, Pulse Commit sends one HTTPS POST per saved workout to the webhook URL saved on the Webhook screen (the disclosure shows its host), with the token you set for that webhook. Only workouts that end after you opt in are sent, and only within 72 hours of ending. The JSON body (`event_type: "workout"`) contains the same fields as the Telegram workout message: workout type, start and end time with timezone, recorded duration, elapsed and moving time, and available distance, energy, pace or speed, average and maximum heart rate, laps and segments. It also contains those details as one text field, the local day of the workout and an idempotency key made from a hash of the workout UUID. It does not include the source app or device, effort, heart rate recovery, route or GPS points, raw heart-rate samples, custom heart-rate zones, full-day totals or files. The owner of that URL receives it and can read, keep and share it. This opt-in is separate from the Telegram one and from the consent for daily exports; it works with daily exports off, and it stays on when a change of other categories asks for the daily consent again. No daily summary is sent under it.

A finished-workout request to a webhook is repeated with the same idempotency key until the endpoint answers with a 2xx status, so the endpoint may receive the same workout more than once and should deduplicate on that key. Inside one background pass of about 15 seconds a request that fails with a timeout, a lost connection, HTTP 408, 429 or 5xx is sent up to 3 times in total. Later passes try again: without a limit while the endpoint cannot be reached or answers 408, 429 or 5xx, and up to 3 attempts per workout after a redirect, another 4xx answer, a timeout or a lost connection. After the third such attempt, or once the workout ended more than 72 hours ago, that workout is not sent.

Automatic delivery keeps only local delivery metadata, in one file per destination: workout UUID, workout end time, destination/consent fingerprint, attempt count, timestamps, delivery state, and the Telegram message ID or the webhook HTTP status when confirmed. It does not store a Health payload in this ledger. Each file uses iOS complete file protection, is excluded from backup, and is removed by Reset all data. An interrupted Telegram request can have an unknown result; Pulse Commit does not resend it automatically, and a manual retry warns that Telegram may already have the message. A webhook request is marked unknown only when the app stopped while it was in flight; a manual retry warns that the endpoint may already have it.

For exports, Pulse Commit also keeps a delivery record on the iPhone, so Home can offer to send a missed day. For each day and destination it holds whether delivery was confirmed, failed or is unknown, whether the day was still in progress, when it was first confirmed, whether you dismissed the offer, and a hash of the destination address. It contains no Health data. Records older than 60 days are removed the next time the app reads or writes the record. The record file is excluded from backup. If it cannot be saved, the day and the address hash are kept in the app's settings until it can. Reset all data removes the record.

Exports go only to destinations you set up yourself:

- The GitHub repository you connect (via `api.github.com` and the GitHub Device Flow endpoints `https://github.com/login/device/code` and `https://github.com/login/oauth/access_token`).
- The Telegram chat you connect (via `api.telegram.org`).
- The HTTPS webhook URL you enter (the host of that URL).

Share a day and Copy as Markdown hand a day over without a destination. From Home or a History entry, Pulse Commit rebuilds the day from Apple Health with your current categories and passes the same ZIP archive a Telegram export sends with Attach ZIP on, or `summary.md` alone, to the iOS share sheet. The app or person you pick there receives the selected Health categories and can read, keep and pass them on. Pulse Commit cannot recall them and does not record which one you picked. Copy as Markdown puts the summary text on this iPhone's clipboard, marked local-only so it does not sync to your other devices, with a 10 minute expiry; any app you paste into receives it. A one-time notice explains this before the first use and appears again after you turn a category on or off or use Reset all data. The file handed to the share sheet uses iOS complete file protection and is deleted when the sheet closes or at the next launch. The ZIP archive is built in memory, and routes inside it are GPS tracks. Sharing a day adds no History entry.

Get Health Data and Get Health Data ZIP are Shortcuts actions that return a day instead of sending it. When a shortcut runs one, Pulse Commit builds the day from Apple Health with your current categories and returns `summary.json` or `summary.md` as text, or the same ZIP archive a Telegram export sends with Attach ZIP on, to that shortcut. Pulse Commit sends nothing itself. The shortcut decides where the value goes next: a file, a message, a web request or another app. Pulse Commit cannot see where it goes and cannot recall it. A shortcut you got from someone else can use these actions too, so check what it does with the result. The actions work only after you allow Shortcuts output in Settings → Schedule via Shortcuts; the permission is asked again after you turn a category on or off or use Reset all data, and Stop allowing removes it. summary.json and summary.md name the apps and devices your data came from, and routes inside the ZIP are GPS tracks. The ZIP is built in memory and handed to Shortcuts as data; Pulse Commit writes no file for it. Each run adds one History entry with the destination Shortcuts and the output kind, not the data.

The full list of outbound hosts in the production build:

- `api.github.com`
- `github.com` (Device Flow only)
- `api.telegram.org`
- the HTTPS webhook URL you enter

No other host is contacted. Pulse Commit has no server of its own.

## How to revoke

Disable automatic workout messages, disable or disconnect Telegram, or disable the Workouts category to stop future automatic attempts and clear that separate consent. Replacing the Telegram bot token, changing the chat or topic, turning the Workouts category off, or using Reset all data also disables automatic workout delivery. Turning other categories on or off does not. Finished-workout requests to a webhook stop when you turn them off, change or remove the webhook URL, turn the Workouts category off, turn the Webhook switch in Destinations off, or use Reset all data; changing only the token, or turning off Daily export on the Webhook screen, does not stop them. The Webhook switch in Destinations turns off both daily exports and finished workouts and clears both permissions. Messages and requests already sent or in flight cannot be recalled. Manual destination consent remains separate.

Disable or disconnect a destination to stop future manual exports and clear its local consent receipt. Replacing the Telegram bot token, or changing the repo, branch, subdirectory, chat, topic, webhook URL or selected categories, requires a new consent.

1. In Pulse Commit, open Destinations → GitHub and sign out. This deletes the OAuth token from the iOS Keychain.
2. In Telegram, talk to `@BotFather` and revoke (or delete) the bot you created. Then open Destinations → Telegram in Pulse Commit and clear the bot token field.
3. In Pulse Commit, open Destinations → Webhook and tap Remove webhook. This deletes the URL and token from the iOS Keychain and clears both of its permissions. Data already sent stays with the endpoint owner.
4. In iOS Settings → Privacy & Security → Health → Pulse Commit, turn off any category you no longer want the app to read.

## How to delete data

Reset all data removes local preferences, tokens, history, cursor and consent receipts. It cannot delete remote copies. Delete commits and files in GitHub, and delete Telegram messages or contact the bot operator where applicable. For a webhook, contact the owner of the endpoint.

The developer holds no copy of your data, so there is nothing for us to delete.

- To delete what was exported: delete the GitHub repository (or specific commits) and delete the Telegram chat history, and ask the owner of your webhook endpoint to delete what it received.
- To delete local state: open Pulse Commit → Settings → Reset all data. This wipes the history database, the export cursor, and the Keychain tokens on this device. It does not touch your GitHub repo or Telegram chat.

## Third-party services we depend on

- Apple — HealthKit (data source), App Store (distribution).
- GitHub — the repository you choose to commit to. Their privacy policy applies to your repo.
- Telegram — the chat you choose to send messages to. Their privacy policy applies to that chat.
- Your webhook endpoint: whoever operates the URL you enter. Their privacy policy applies to what it receives.

The app embeds one open-source library: ZIPFoundation (MIT). It runs on-device only and makes no network calls.

## No advertising / no data brokers / no analytics

The app contains no advertising SDKs, no data broker integrations, and no analytics. There is no event log to share, sell, or hand over.

## HealthKit-specific notice

In accordance with Apple App Review Guideline 5.1.3, Pulse Commit does not use HealthKit data for advertising or for any purpose other than manual exports you explicitly trigger or automatic finished-workout delivery you separately authorize. HealthKit data is never transmitted to the developer. It is written only to the destinations you configure and authorize, or handed to the app or person you pick when you share a day. A day returned by the Get Health Data actions is handed only to the shortcut you run; that shortcut decides where it goes next.

## Contact

`hi@pulsecommit.app`
