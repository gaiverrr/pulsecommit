# App Store Connect listing - Pulse Commit v1.2.0

App Store Connect metadata for version 1.2.0 (agent files and weekly digests, Shortcuts actions that return data, share a day, finished workouts by webhook). The app is free, with no trial, in-app purchase, or Pro tier.

## App Name

Pulse Commit: Health Export

## Subtitle

Apple Health for AI agents

## Promotional Text

Send Apple Health to your own AI agent: each day you export and, if you opt in, each finished workout. Telegram, GitHub or webhook. Free, open source, no analytics.

## What's New (1.2.0)

This update includes everything from 1.1.0, which was not released on the App Store.

FOR YOUR AGENT

- Webhook: Send finished workouts posts one JSON event for each workout saved to Apple Health. It is off by default and needs separate consent, with Workouts on.
- GitHub: Agent files adds latest.json, index.json, daily.csv and a README to your export folder, plus a digest for each week in weekly/. After this update it is off. Turn it on in Destinations, GitHub.

WITHOUT A DESTINATION

- Share a day from Home or History as a ZIP or summary.md, or copy it as Markdown.
- Two new Shortcuts actions, Get Health Data and Get Health Data ZIP, pass one day to the next action. Allow them first in Settings, Schedule via Shortcuts.

MORE DATA

- New categories: Resting Energy, Time in Daylight, Sleeping Heart Rate, and Body Fat & Lean Mass. After this update they are off. Turn them on in Categories.
- Every workout type is exported by name. Basketball no longer shows as other.
- Workouts add the source app or device, elapsed time, moving time when there were pauses, effort (iOS 18 or later) and 1-minute heart rate recovery.
- If a workout has no heart rate of its own, the app uses readings taken during it.
- Resting heart rate, HRV and weight are compared with your previous 28 days.
- VO2 max shows the latest measurement from the previous 28 days when a day has no new one.
- Active and resting energy are also listed by source app or device.

AFTER YOU UPDATE

- Turning on a new category asks for your approval again before the next export to each destination.
- Home may show a card to review Health access, because Workouts can now read more data.
- If you use a webhook, approve it again in Destinations, Webhook, Export consent, because daily data now includes the names of source apps and devices. Until then nothing goes to the webhook. A shortcut set to All configured destinations still exports to the others and then shows an error. Other exports that include the webhook stop.

FIXED

- Last 7 days and Last 30 days exports could fail when Health history is limited. They now leave out up to two of the oldest days when those are not fully covered, and History shows how many days were exported.
- A finished-workout message could arrive without heart rate, or with an average from only part of the workout. The app now waits for Apple Watch readings, up to 10 minutes after the workout, and sends the message the next time iOS lets it run.

## What's New (1.1.0)

- Every workout type is exported by name. Basketball no longer shows as other.
- New categories: Resting Energy, Time in Daylight, Sleeping Heart Rate, Body Fat & Lean Mass. On for new installs, off after an update.
- Active and resting energy per source app or device, next to the daily total.
- 28-day baselines for resting heart rate, HRV and weight; time of the weight measurement; VO2 max adds the latest measurement from the previous 28 days on days without a new one.
- Workouts add the source app or device, elapsed time, moving time when the workout has pauses, heart rate from readings during the workout when the workout has none, effort (iOS 18 and later) and 1-minute heart rate recovery.
- Turning a new category on asks again before the next export to each destination. Changing categories other than Workouts keeps finished-workout messages on.
- A Home card offers to review Health access when Workouts can read more data.

## What's New (1.0.2)

- New Webhook destination: each exported day is sent as one JSON POST to an HTTPS URL you own, with an optional token. Use it with any agent, automation tool or script that accepts a webhook.
- Shortcuts exports can target "Webhook only" or "All configured destinations".
- The Home export button no longer shifts while an export runs.
- A failed export's reason opens its History entry.
- Destinations you have not configured show OFF.
- App renamed to Pulse Commit: Health Export.

## What's New (1.0.1)

- Settings → About: Version opens a changelog; Website, Source code and Contact links open in Safari or Mail.
- Workout reports show one split series. Apple Watch records kilometer and mile splits in parallel; Telegram messages now list the main series (labeled km or mile splits) instead of mixing both. All splits stay in the JSON.
- After a few successful exports, the app may ask for an App Store rating once. iOS limits how often this appears.

## Description

Send Apple Health to your own AI agent, bot or script.
Each finished workout as a message or a JSON event. Each day you export as JSON and Markdown.
It goes to places you own: a Telegram chat, a GitHub repository or an HTTPS webhook.

Pulse Commit has no built-in AI, and the developer runs no server and collects no analytics. The source code is public under the MIT License.

FINISHED WORKOUTS

Turn this on separately for Telegram, for your webhook, or for both. After a workout is saved to Apple Health, Telegram gets a text message and the webhook gets one JSON event with type, times, duration, distance, energy, heart rate and laps, where recorded.

An iPhone must be unlocked for the app to read Health data, and iOS decides when to wake the app. Delivery can wait until you unlock the phone or open Pulse Commit.

DAILY EXPORTS

- GitHub: one commit per day with summary.json, summary.md, raw samples, workouts and GPX routes.
- Agent files (GitHub option): latest.json, index.json, daily.csv, a README and a digest for each week, so an agent can read one file instead of the whole history.
- Telegram: a summary message and a ZIP of the files.
- Webhook: one JSON POST per day with the summary and workout details. Raw samples and routes are not sent.

Export today, yesterday, 7 days or 30 days from Home.

TRY IT WITHOUT A DESTINATION

Share a day as a ZIP or summary.md, or copy it as Markdown and paste it where you need it.

SHORTCUTS

- Export Last Day, Export Health Data and Backfill Range send to your destinations.
- Get Health Data and Get Health Data ZIP return one day to the next action in your shortcut.

You can run an export on a schedule with a Shortcuts automation. If the iPhone is locked, the automation may not finish. Unlock it, open Pulse Commit and retry.

WHAT YOU CAN EXPORT

Choose the categories: steps, distance, active and resting energy, activity rings, heart rate, HRV, sleep, sleeping heart rate, VO2 max, weight, body composition, time in daylight, workouts and more. State of Mind needs iOS 18 or later. Missing data is left out.

PRIVACY

Access to Apple Health is read-only. Health data leaves the iPhone when you export or share it, when a shortcut you allowed asks for it, or after a finished workout if you opted in. You approve each destination before its first export. Tokens stay in the Apple Keychain. The developer receives no Health data.

The app connects to api.github.com, github.com for sign-in, api.telegram.org and the webhook host you enter.

People with access to your repository or chat can read what arrives there, and so can whoever runs your bot or webhook server. If your agent uses a third-party AI service, that service receives what the agent sends it. Resetting Pulse Commit does not delete commits, messages or webhook data already sent.

If one destination fails, another may already have the data. A retry can send it again.

PRICE

Free. No export limit, in-app purchase or subscription.

If you don't have a GitHub repo, a Telegram bot or your own HTTPS endpoint, this isn't for you.

Requires iOS 17 or later. Pulse Commit is not a medical app and gives no medical advice. It is not affiliated with Apple, GitHub or Telegram.

Source: github.com/gaiverrr/pulsecommit
Support: hi@pulsecommit.app

## Keywords

```
telegram,webhook,github,json,markdown,workout,sleep,hrv,steps,gpx,llm,shortcuts,automation,healthkit
```

## URLs

- Support URL: `https://pulsecommit.app/support`
- Marketing URL: `https://pulsecommit.app`
- Privacy Policy URL: `https://pulsecommit.app/privacy`
- Terms of Use URL: `https://pulsecommit.app/terms`

All four URLs returned HTTP 200 on 2026-09-22 at 23:28:52 UTC. Recheck them from a clean network before submission. Apple's platform metadata reference requires the Support URL to lead to actual contact information as required by local law; the Account Holder must verify that content, not only the status code.

## Age Rating

Pending Account Holder completion of the current App Store Connect age-rating questionnaire. Do not copy the old hard-coded `12+` draft or infer questionnaire answers from the fact that the app reads Health data. Apple generates the rating from the submitted content-descriptor, capability, and control answers; those answers and the generated regional ratings must be reviewed in App Store Connect against the candidate build.

Reference: [Apple — Age ratings values and definitions](https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions).

## Category

- Proposed primary: Health & Fitness
- Proposed secondary: Developer Tools
- Account selection: **NOT VERIFIED**

## Pricing

- Owner decision 2026-11-17: version 1.0 is free. No trial, no in-app purchase, no Pro tier, no subscription.
- App price in App Store Connect: Free. Account state: **NOT VERIFIED**.
- The build contains no StoreKit code. An in-app purchase product created earlier in App Store Connect must not be attached to the 1.0 version.

## Privacy nutrition

App Privacy answers: **NOT VERIFIED**. The repository shows no developer backend and the developer does not receive Health data, but the Account Holder must answer the current questionnaire using Apple's definitions and account evidence. User-directed transfers to GitHub, Telegram and the webhook endpoint must be considered. Do not treat this draft as a completed `Data Not Collected` declaration.

Candidate explanation for the Account Holder to validate before use:

> Pulse Commit reads selected Apple Health data on-device. It sends data for manual exports the user triggers or separately authorized automatic finished-workout delivery to configured destinations. The developer operates no server that receives Health data.

## Primary references checked 2026-09-22

- [Apple — Platform version information](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information)
- [Apple — Screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications)
- [Apple — Age ratings values and definitions](https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions)
