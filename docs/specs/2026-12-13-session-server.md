# In-app session server - live Health data for the MCP server over the local network

Date: 2026-12-13. Status: draft for owner approval, revised after two independent reviews (security, iOS) of PR #108. Source request: issue #107. Target branch: `integration/mcp-remote`. Spec only: no Swift or TypeScript changes come with this file.

Marking used throughout:

- **[F]** fact - read on 2026-12-13 in this repository (path given), in the installed iPhoneOS 27.2 SDK headers, in Apple documentation, in an Apple Developer Forums answer by Apple DTS, or in the Node.js documentation. Links are in section 17.
- **[T]** tested on 2026-12-13 on one Mac with the throwaway harness described in Appendix A. A [T] result is about macOS and loopback. It is not a result about an iPhone.
- **[D]** design decision of this spec, with the reason. **[D, owner may override]** marks the ones most likely to be reversed.
- **[I]** inference, not confirmed by code, documentation or a test.
- **[U]** unverified. Each one says what would verify it. Section 15 lists them all.

All example values are synthetic. No real health values, device names, network names or addresses appear here.

---

## 1. Summary

The MCP stdio server in `mcp/` reads an export: a local folder or the GitHub repository. The export is as old as the last export run. This spec adds a "session server" inside the iOS app. While the user keeps the app open on a dedicated screen, the app answers requests from one paired computer on the same network, and the MCP server uses those answers for today and yesterday instead of the export.

Decisions in one place:

1. Foreground only. The listener starts when the user taps Start and stops when the app enters the background or the user leaves the session screen. No background mode is added.
2. Discovery: Bonjour service type `_pulsecommit._tcp`. No IP address is ever typed.
3. Transport: TLS 1.2 with a pre-shared key, one cipher suite, `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` (0xCCAC). A Network.framework listener on macOS and a Node 20 and a Node 22 client completed this handshake [T]; that is the direction the design uses, phone as server. The same test on an iPhone is the first implementation issue and gates the rest [U].
4. Pairing: a 20-character one-time code (100 bits) typed once into `pulsecommit-mcp pair`. The code protects one handshake, over which the phone issues a random 32-byte long-term key. A 6-digit code is not used, because TLS-PSK with a low-entropy key can be guessed offline (section 6.3).
5. Protocol: length-prefixed JSON frames, 6 operations: 2 for pairing and 4 for data. Each of the 7 `ExportSource` members maps onto one of the 4 data operations (section 9.3). The fallback rules of section 10 need one addition outside that interface: a per-tool-call read scope (section 10.2).
6. Same bytes as an export: the phone builds a day with `SnapshotPipeline.run` and `SnapshotFileSetBuilder`, the code path that produces the files for the GitHub sink [F]. It does not go through `Orchestrator.execute`, so no History row is written and the cursor does not move.
7. Consent: the existing versioned export consent, with a new destination identity for the paired computer.
8. On the MCP side the session is an overlay on the configured local or GitHub source, not a replacement. When the phone does not answer, the tool result comes from the export and carries a warning with the age of that export.
9. Limits never lock the user out: failed handshakes are throttled per peer address and counted on screen. Nothing a device on the network sends can cancel a pairing code or pause the listener (section 11).

---

## 2. Goal and non-goals

### Goal

An agent that talks to `pulsecommit-mcp` on a computer gets Health data that is at most 60 seconds old for the current day, while the user has the phone unlocked with the session screen open on the same network. Everything else about the six tools stays as specified in `docs/specs/2026-11-28-mcp-server.md`.

### Non-goals

- No background workarounds. No audio, location, VoIP or other background mode is added to keep the listener alive, and `beginBackgroundTask` is not used to extend serving (section 4.4).
- No always-on claim. Copy, README and listing never say or imply that the phone answers at any time. The words used are "while this screen is open".
- The Claude and ChatGPT apps on the same phone cannot reach it. A second app in the foreground means Pulse Commit is in the background, which means the listener is stopped [F, section 3.1]. Remote MCP connectors in those apps are also called from the vendor's servers, not from the phone [I].
- Always-on access is the job of the remote Worker in issue #106, which reads the export repository. This spec does not overlap with it and does not change it.
- No connections from outside the local network, no relay, no port forwarding, no account, no server of ours. The listener sets `NWParameters.acceptLocalOnly = true` ("restricts listeners to only accepting connections from the local link" [F]), turns peer-to-peer off and prohibits cellular interfaces [D].
- No route coordinates. The phone refuses `routes/*` and `samples/workouts.json`, matching the MCP server's rule [F, `mcp/README.md`].
- No writes. The protocol has no operation that changes anything on the phone or in HealthKit.
- Not a general HealthKit query API. The phone serves whole export files for whole days, nothing else.
- Not in v1: more than one paired computer, a session without a base export source, watchOS, iPad.

---

## 3. Platform constraints and their evidence

### 3.1 The listener cannot outlive the foreground

- Apple DTS, forums thread 802375, Sep 2025: "Nowadays iOS will defunct things as soon as the app gets suspended". Recommended: "When your app becomes eligible for suspension, stop any listeners." [F]
- Apple DTS, thread 840808, Aug 2026: "The system will defunct stuff immediately on suspending your app." For listeners: "If you do [register with Bonjour], the listener will fail on suspend because the IPC connection to `mDNSResponder` gets defuncted." A listener without Bonjour is, per the same answer, not defuncted in the current implementation; this spec's listener always registers with Bonjour. And: "This behaviour is the current implementation, not part of the API contract." [F]
- Thread 772637, Jan 2025, is weaker evidence than the issue text suggests. Apple DTS says there "AFAIK `NWListener` doesn't have any sort of 15 minutes limit on its background viability"; the listener in that thread stopped because the app itself went to sleep. It supports one point only: the limit is suspension, not being in the background as such. [F]
- Consequence [D]: the server is tied to the foreground. It stops on `didEnterBackground` (the point where the app becomes eligible for suspension) and a new listener is created on return. Because the listener is registered with Bonjour, a restart is a new listener that may get a new port [I], so the MCP side discovers the service again after every failure (section 9.3).
- Apple DTS also says to test this outside Xcode, because the debugger prevents suspension [F, thread 802375]. That is a device-only check (section 13.3).

### 3.2 HealthKit is unreadable while the device is locked

- Apple documents `HKError.Code.errorDatabaseInaccessible`: "The HealthKit data is unavailable because it's protected and the device is locked", and "This error occurs when your app queries for HealthKit data while the device is locked." [F]
- "Protecting user privacy" (HealthKit docs): "the device encrypts the HealthKit store when the user locks the device. As a result, your app may not be able to read data from the store when it runs in the background." [F]
- This repository records a different observation: the comment in `Orchestrator.execute` says locked queries "return empty without an error" [F, `PulseCommit/Orchestrator/Orchestrator.swift:155`]. Which of the two happens for which query type is [U]; neither was run for this spec.
- The session server cannot act on the error code even if HealthKit returns it. Both fetch stages of the pipeline catch every category error and turn it into "category unavailable": `Normalizer.swift:83` and `SnapshotPipeline.swift:74` [F]. The caller of `SnapshotPipeline.run` never sees `errorDatabaseInaccessible`.
- Consequence [D]: the lock guards are the ones the export has, and no more:
  1. `UIApplication.isProtectedDataAvailable` is checked before and after each day build. False either time is the typed error `device_locked`.
  2. The server stops on `protectedDataWillBecomeUnavailable`.
  3. A built day with a non-empty `unavailable_categories` is never cached, and on the computer it never replaces an export day (sections 9.4 and 10.2). This covers a lock that lands mid-build and is seen only as missing categories.
- Carrying the HealthKit error out of `Normalizer` and `SnapshotPipeline` would give a direct signal. It changes the export path that shipped in 1.1.0, so it is not part of this feature; it is listed as a follow-up in section 16.

### 3.3 Local network privacy

From TN3179 "Understanding local network privacy" [F]:

- "All Bonjour operations require local network access." Registering a service is in that table. "Listening for and accepting incoming TCP connections" is listed as not requiring it. So the listener alone would not prompt; the Bonjour registration does.
- "If your app accesses the local network, add the NSLocalNetworkUsageDescription property to its Info.plist". "If your app's local network usage involves registering or browsing for specific Bonjour services, add a list of service types to the NSBonjourServices property".
- "There's no general API that returns whether the current process has local network access (FB8711182)." For Bonjour the technote's technique is to "check whether your operation is waiting with the `kDNSServiceErr_PolicyDenied` (-65570) error"; its example uses `NWBrowser`.
- "The first time it performs a local network operation, the system presents the local network alert." A background app is denied without an alert, and "The system doesn't record that decision."
- "The simulator doesn't support local network privacy. Test your local network privacy behavior on a real device."

What a denied listener reports is not documented. One forum poster (thread 757766, Jun 2024) reports that an `NWListener` with a Bonjour service reaches `.ready` with Local Network off, "even though it's not really ready to listen at all"; Apple DTS asked which platform and gave no answer [F that the report exists; its content is unconfirmed] [U].

Consequences:

- `PulseCommit/Info.plist` has neither key today [F]. Both are added through `project.yml`, which is the source for the plist (section 12.1).
- The alert appears at the first local network operation, which is the first tap on Pair a computer: pairing starts a Bonjour-registered listener. It never appears at launch [D]. A user who pairs, denies and later taps Start sees no second alert; the hints of 5.3 cover that.
- `.ready` is not treated as proof that the service is advertised. The state `running` requires `NWListener.serviceRegistrationUpdateHandler` ("A handler that receives updates for the service endpoint being advertised" [F]) to report an added endpoint [D]. Whether that handler stays silent when access is denied is [U] and is device check 3.
- Because detection may fail in both directions, the Local Network hint is shown in three places that do not depend on it: while `starting` lasts longer than 5 s, in `blocked` when -65570 is seen, and in `running` when no request has arrived for 30 s (section 5.3).

### 3.4 Screen lock while serving

- `UIApplication.isIdleTimerDisabled`: "A Boolean value that controls whether the idle timer is disabled for the app." Apple adds: "You should set this property only if necessary and should be sure to reset it to `false` when the need no longer exists", and "The only apps that should disable the idle timer are mapping apps, games, or programs where the app needs to continue displaying content when user interaction is minimal." [F]
- Without it the phone auto-locks after the user's Auto-Lock interval, the app is suspended and the session ends [I].
- Decision [D, owner may override]: `isIdleTimerDisabled = true` only while the server state is `running` or `pairing`, and `false` in every other state. Both states exist only while the session screen is visible (section 4.3), so the rule needs no separate visibility check. The screen says so in plain words. A session screen that must stay visible fits "continue displaying content when user interaction is minimal" [I].

### 3.5 Background task grace

- `beginBackgroundTask(expirationHandler:)` "requests additional background execution time"; apps "have a finite amount of time", readable from `backgroundTimeRemaining`. The documentation gives no number, and "If you don't call endBackgroundTask(_:) for each task before time expires, the system kills the app." [F]
- Decision [D]: on `didEnterBackground` the app begins one background task for shutdown only: finish writing the response that is already being sent or replace it with a `server_stopping` error frame, cancel the connections and the listener, end the task. Target: under 2 seconds [I, to be measured]. The expiration handler cancels everything and ends the task. No request that arrives after `didEnterBackground` is served.

---

## 4. Phone side: lifecycle

### 4.1 States

| State | Listener | Idle timer | Enter when |
|---|---|---|---|
| `unpaired` | off | system default | no pairing in Keychain |
| `pairing` | on, pairing key only | disabled (the code must stay readable for up to 300 s) | user taps Pair a computer; ends on success, cancel, leaving the screen, `didEnterBackground`, or after 300 s. Becoming inactive only hides the code. |
| `stopped` | off | system default | paired, user has not started, has tapped Stop, or has left the session screen |
| `starting` | being created | system default | user taps Start, or the app becomes active with auto-restart pending |
| `running` | on, long-term key | disabled | listener is `.ready` and the service registration reported an added endpoint |
| `stopped_background` | off | system default | app entered the background while `running` |
| `blocked` | off | system default | a precondition of 4.2 failed: consent, Wi-Fi, protected data, or a positively detected local network denial (-65570) |
| `stopped_fault` | off | system default | 2 consecutive build timeouts (section 9.4) |

There is no "Health access" precondition. Denied Health reads return empty without an error [F, comment at `Orchestrator.swift:332`], so the app cannot test for it up front. It is reachable only as the request error `health_unreadable`, which the screen shows under the last request.

### 4.2 Preconditions checked on Start, in this order

1. A pairing exists.
2. At least 1 category is enabled, and export consent for the session identity covers the enabled categories (section 8).
3. `isProtectedDataAvailable` is true.
4. A Wi-Fi or wired interface is up (`NWPathMonitor`). Cellular alone is not enough.
5. The listener reaches `.ready` and its service registration reports an added endpoint.

Step 5 has no failure deadline. After 5 s of active time without it, the state stays `starting` and the screen shows the Local Network hint with a Stop button. The 5 s clock runs only while the app is active, because a system alert makes the app inactive and can stay open longer than 5 s; the local network alert normally appears at pairing (5.2), but may appear here if the priming step of pairing was dropped or did not trigger it [D]. The state becomes `blocked` only when the listener state reports -65570. The service registration handler cannot report it: `ServiceRegistrationChange` carries only an added or a removed endpoint [F per the reviews of PR #108].

### 4.3 Foreground, background and navigation

- `willResignActive` (Control Center, app switcher, an incoming call, a system alert): `running` keeps serving; the app is not yet eligible for suspension [I]. `pairing` continues, but the code is hidden behind a placeholder until `didBecomeActive`, so it cannot appear in the app switcher snapshot; the 300 s countdown keeps running [D]. Pairing must survive this event: the first Pair shows the iOS local network alert, and that alert makes the app inactive.
- `didEnterBackground`: stop as in 3.5 and move to `stopped_background`. A pairing in progress ends here and its code is discarded.
- `didBecomeActive`: if the previous state was `stopped_background`, the session screen is still the visible screen and all preconditions hold, start again without a tap [D, owner may override]. The restart is on `didBecomeActive`, not `willEnterForeground`: a local network operation made before the app is active can be denied silently [F, TN3179, section 3.3]. The restart drops every cached day. The screen shows when it was restarted.
- Leaving the session screen inside the app (back, another tab): the server stops and the state is `stopped`. There is no auto-restart on return [D]. Reason: the consent text and all copy say "while this screen is open"; the simplest rule that keeps them true is that the listener exists only while that screen is on display.
- `protectedDataWillBecomeUnavailable`: stop immediately, same as background. Whether this notification or `didEnterBackground` arrives first on lock is [U] (device check 6). If background comes first, the lock is recorded as an ordinary background stop and the server restarts when the user unlocks back into the session screen; that is acceptable, and the "stopped by lock" message is then rarely seen.
- Reset all data: stops the server, then deletes the pairing (section 6.4).
- App termination: nothing persists except the pairing, the consent record and the last-request record. The server is `stopped` on the next launch; it never starts by itself at launch [D].

### 4.4 What is deliberately not done

No `UIBackgroundModes` entry, no silent audio, no location session, no `BGTaskScheduler` job, no use of the existing `com.apple.developer.healthkit.background-delivery` entitlement for this feature, no push-to-wake. Guideline 2.5.4: "Multitasking apps may only use background services for their intended purposes" [F].

### 4.5 Concurrency

The app target builds with `SWIFT_STRICT_CONCURRENCY: minimal` [F, `project.yml:17`], so the compiler will not find races here. The isolation is therefore fixed by this spec [D]:

- One serial `DispatchQueue` owns the `NWListener`, every `NWConnection`, the handshake and frame timers, the throttle table and the request queue. All Network.framework handlers are delivered on it. No other code touches those objects.
- The state machine of 4.1, the idle timer and every `UIApplication` call are `@MainActor`.
- `SessionDayProvider` is an actor; it owns the cache and the single-flight rule of 9.4.
- Frame codec, message types, limits, pairing code and key derivation live in the HealthCore package as value types with no shared state. Whether the package can turn on complete concurrency checking for them is to be tried in issue 2 [U].

---

## 5. User flow

### 5.1 Where it lives

A new row on the Destinations tab, below Webhook: **Computer on this network** with the sub-label `live session - MCP`. It is not an export destination: it is not offered in Shortcuts, `DestinationOption` gets no new case, and `both` and `allEnabled` never include it [D].

### 5.2 First run

1. The screen explains in 3 lines what this is, then: "Works only while this screen is open and the iPhone is unlocked. The Claude and ChatGPT apps on this iPhone cannot use it."
2. **Pair a computer**. On the first use this brings up the iOS local network alert. The app asks for the permission before it generates a code, so the 300 s do not run while the alert is open: it performs one local network operation that sends no traffic, the technique TN3179 gives ("connect a UDP socket to a local network address. This triggers the local network alert without generating any network traffic" [F]), then waits until the app is active again [D]. How to tell that the alert was answered, other than by the app becoming active, is [U] and is part of device check 3. If the wait cannot be made reliable, this step is dropped and the hide-only rule of 4.3 alone keeps pairing alive. Then the screen shows the code as 4 groups of 5 characters in SF Mono, a 5:00 countdown and one instruction line: `$ pulsecommit-mcp pair`. There is no Copy button: the code never enters a pasteboard [D].
3. The user types the code on the computer. On success the phone shows "Paired" with the first 4 characters of the pairing id, for example `pairing 3f9a`, and the command on the computer prints the same 4 characters. If the phone says Paired and the command reported a failure, the instruction on both sides is to unpair and pair again.
4. The consent sheet (section 8).
5. **Start session**. No alert appears here if the permission was answered during pairing.

### 5.3 State copy

All strings pass the forbidden-word list. Numbers and technical values use SF Mono.

| State | Shown |
|---|---|
| `running` | Pulsing status dot. "Serving on this network." `requests 12 - last 14:02:31`. "The screen stays on while the session is running." Stop button. |
| `running`, failed handshakes seen | One more line: `failed connections 3`. Informational; nothing is paused. |
| `starting` for more than 5 s of active time | "Still starting. If iOS asked about the local network and you chose Don't Allow, turn it on in Settings > Privacy & Security > Local Network > Pulse Commit." Open Settings and Stop buttons. |
| `blocked`, -65570 seen | The same hint, shown at once. |
| `running`, no request for 30 s after start | "No request yet. On the computer, run `pulsecommit-mcp --check`. Both devices must be on the same network. If Local Network is off for Pulse Commit in Settings > Privacy & Security, the computer cannot find this iPhone." |
| `stopped_background`, after return without auto-restart | "Stopped at 14:05 because the app left the foreground. iOS closes the connection when an app is not on screen." Start button. |
| restarted after return | "Restarted at 14:06 after the app was in the background for 40 s." |
| stopped by lock | "Stopped at 14:05 because the iPhone was locked. Health data cannot be read while it is locked." |
| `stopped` after leaving the screen | "Stopped at 14:05 when you left this screen." |
| `blocked`, no Wi-Fi | "No Wi-Fi network. The session needs the iPhone and the computer on the same network." |
| `blocked`, consent missing | The consent sheet. |
| last request failed, Health unreadable | "Health data could not be read for the last request. Check Settings > Privacy & Security > Health > Pulse Commit." |
| `stopped_fault` | "Stopped at 14:05. Health did not answer 2 requests within 15 s each." Start button. |
| `stopped` or `unpaired`, any time | `last request 2026-12-13 14:02 - 312 requests since pairing`, kept across launches (section 6.5). |

The screen also has **Unpair**, which stops the server and deletes the key, the pairing id, the consent record and the last-request record.

A locked phone shows nothing of this, so the lock message is only seen after unlocking. The computer usually cannot tell a lock from a backgrounded app: in both cases the listener is gone and the fallback warning (section 10.3) says the phone was not found. It can name the lock only when a request was in flight at that moment.

---

## 6. Discovery, pairing and key storage

### 6.1 Discovery

Phone:

- Service type `_pulsecommit._tcp`, domain `local.`, port assigned by the system [D].
- Instance name: `Pulse Commit` followed by a space and 4 hexadecimal characters chosen at random at install time, for example `Pulse Commit 7c2e` [D]. The suffix is unrelated to the pairing id. The name is set explicitly so that the advertised instance name never depends on the device name. What `NWListener.Service` advertises when the name is nil was not checked [U], and the spec does not rely on it.
- The SRV record's target host name is chosen by the system and may be derived from the device name [U]. Device check 2 records what it is. If it is the user-assigned name, that goes into the consent text and the privacy policy as a disclosed fact; the app cannot change it.
- TXT record: `v=1` (protocol version) and `m=run` or `m=pair` (mode). Nothing else: no app version, no pairing id, no category list [D]. TXT is unauthenticated. The client uses `v` only to print a clearer error and never to choose a cipher suite or a protocol behaviour.
- The service is advertised only in `pairing` and `running`.

Computer:

- One-shot DNS-SD query written on `node:dgram`, no new runtime dependency, keeping the two-dependency rule of the MCP spec [D]. It sends a PTR question for `_pulsecommit._tcp.local` to 224.0.0.251:5353 from an ephemeral port at 0 ms and 500 ms and collects PTR, SRV, TXT, A and AAAA records for 1500 ms. One probe of this shape got a reply with 1 answer and 3 additional records from the macOS responder on the same host [T].
- The reply to a query from an ephemeral port is unicast from the phone's address. A host firewall on the computer may drop it [I]; the [T] probe was same-host and says nothing about that. Behaviour against a real iPhone, on Linux and Windows, with several interfaces and with VPN software is [U] and moves into the spike (issue 1).
- After pairing the client accepts only the instance name stored in `session.json`. Other instances are ignored [D].
- An address from an A or AAAA record is used only if it is IPv4 or IPv6 link-local, or lies in a subnet of one of the computer's own non-loopback interfaces (`os.networkInterfaces()`). Loopback, off-link and unspecified addresses are dropped [D]. A link-local AAAA address is used with the zone id of the interface the reply arrived on.
- At most 3 candidate addresses are tried, within one budget of 3500 ms for discovery and connect together [D].
- The resolved address and port are kept in memory for the life of the process and reused. A new mDNS query is sent only when there is no kept endpoint or the kept one failed. This limits how often the query, which names a health app's service type to everyone on the network, is sent; it does not hide it [D].
- On macOS 15 and later the multicast query and the LAN connection are local network operations of the process that launched the MCP server, so the MCP client application or the terminal may show the macOS Local Network alert [I, from TN3179 "macOS considerations"; not tested] [U]. The README says so.

### 6.2 Pairing

1. Phone: generates a code of 20 characters from the 32-character Crockford base32 alphabet with the system CSPRNG: 100 bits. Shown as `XXXXX-XXXXX-XXXXX-XXXXX`. Valid for 300 s and for one completed pairing. Failed handshakes do not cancel it (section 11).
2. Phone: derives `pairing_key = HKDF-SHA256(ikm = code bytes without hyphens, upper case; salt = "pulsecommit-session-v1"; info = "pair-psk"; 32 bytes)` and starts the listener with that single key under the TLS identity `pc-pair`, TXT `m=pair`. An existing pairing stays valid in Keychain and unused while this runs.
3. Computer: the user runs `pulsecommit-mcp pair` in a terminal. The command needs a TTY and reads the code from a prompt with echo off, never from an argument or an environment variable, so the code does not land in shell history [D]. It discovers a service with `m=pair`, applies the address rules of 6.1, derives the same key and connects.
4. Computer sends `pair`. Phone answers with a new `pairing_id` (16 random bytes, hex) and a new `key` (32 random bytes, base64) and holds both as pending, in memory only.
5. Computer writes `session.json` (6.4), then sends `pair_confirm` with the `pairing_id` on the same connection. Only then does the phone write the new pairing to Keychain, replacing any old one, and answer `ok`. If `pair_confirm` does not arrive within 30 s, the phone discards the pending key and the old pairing stays [D].
6. The command prints `Paired. pairing 3f9a` after the `ok`. If the `ok` is lost, it prints that the result is unknown and that the phone screen decides: Paired with the same 4 characters means success; anything else means run `pair` again.

The commit step removes the state where the phone holds a key the computer never received. The remaining failure, a computer holding a key the phone discarded, shows up at the first `--check` as a failed handshake and is fixed by pairing again.

Later connections use the constant TLS identity `pc-session` and the long-term key [D]. The pairing id is never sent outside TLS: with one pairing there is nothing to select, and a per-pairing identity would be a stable identifier of the computer, visible in clear in every TLS 1.2 handshake. The pairing code is never used again and is not stored on either side.

### 6.3 Why the code is 20 characters

A TLS-PSK handshake lets an attacker test guesses of the key offline. With a plain PSK suite a passive listener on the network can do it from a recorded handshake; with an ECDHE-PSK suite an attacker who answers in place of the phone can do it from the client's Finished message [I, from the security considerations of RFC 4279 and RFC 5489]. The Node documentation says the same in general terms: "Deriving a shared secret from a password or other low-entropy sources is not secure." [F]

- 6 digits: 10^6 candidates, about 20 bits. Guessable in under a second. Rejected.
- 20 base32 characters: 2^100, about 1.27 x 10^30 candidates. Not guessable offline.
- The long-term key has 256 bits.

Because guessing is infeasible at these sizes, attempt limits add no security. They are kept only as load shedding and are designed so that they cannot be used to switch the feature off (section 11).

A password-authenticated key exchange (SPAKE2 or similar) would allow a 6-digit code. Neither CryptoKit nor Node's `crypto` is known to ship one [U], and writing one is outside what this project should own [D].

### 6.4 Key storage

Phone:

- Keychain through `KeychainSecretsStore`, keys `session.pairing_id` and `session.key`. That store writes every item with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` [F], so the key does not migrate to another device [I, from the attribute's name]. `session.key` should use `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, since serving needs an unlocked phone anyway; that needs a per-key accessibility parameter the store does not have today, added in issue 4 [D].
- `AppContainer.resettableSecretKeys` is an explicit list [F, `PulseCommit/Composition/AppContainer+Webhook.swift:67`]. Both session keys are added to it, and Reset all data stops the server first [D].
- `FirstLaunchCleanup` deletes every generic-password item of the service `app.pulsecommit` on the first launch after an install [F, `PulseCommit/Composition/FirstLaunchCleanup.swift`], so a reinstall does not inherit a pairing.
- The install-time name suffix and the last-request record live in UserDefaults; neither is a secret.

Computer:

- One file, `session.json`. POSIX: `$XDG_CONFIG_HOME/pulsecommit-mcp/` (default `~/.config/pulsecommit-mcp/`), directory mode 0700. Windows: `%LOCALAPPDATA%\pulsecommit-mcp\`, not `%APPDATA%`, which roams between machines [D].
- Contents: `version`, `pairing_id`, `key`, `instance` (the Bonjour instance name), `paired_at`. `PULSECOMMIT_SESSION_FILE` overrides the path.
- Writing (POSIX): a temporary file in the same directory opened with `O_CREAT | O_EXCL` and mode 0600 at open, written, then renamed over the target. Never created with a wider mode and narrowed afterwards.
- Reading (POSIX): the server refuses the file if it is a symbolic link, if its owner is not the current uid, or if its mode allows any group or other access.
- Windows has no mode bits. The file inherits the access control of the user's profile directory, and the server makes no check of its own in v1 [U]; the README says so.
- This amends section 2.9 of the MCP spec, which says the server persists nothing and takes secrets from the environment only [F]. The amendment [D]: the `pair` subcommand writes this one file; the serving process never writes to disk; the key is never a tool argument, a flag or a log line. Reason for a file over an environment variable: the key is issued by the phone during pairing, and a stdio server has no way to hand a value back into its client's configuration.

### 6.5 Threats, revocation and what the user can see

- Revocation is on the phone only. Unpair, Reset all data and a new pairing each make the old key useless. `pulsecommit-mcp unpair` deletes the local file and prints: `The key file is deleted. To revoke the key, tap Unpair in Pulse Commit on the iPhone.` Deleting the file does not revoke a copy of it in a backup, a dotfiles repository or on a stolen disk.
- A stolen key has two uses, both only on the same network. While the session is running, its holder can read what the paired computer can read: the window of section 9.5, for the consented categories. And because the key is symmetric, the holder can answer the MCP server in place of the phone and feed it fabricated data or text written to steer the agent. The MCP server already treats every exported string as data and never as instructions [F, MCP spec 2.9]; that rule is the defence for the second use.
- An agent that has file access on the computer can read `session.json`. The key is therefore not a boundary between the user and their own agent. The boundary is the phone: the allow-list of 9.2, the window, the consent and the limits are enforced there and nowhere else.
- No key rotation in v1. Pairing again is the rotation.
- So that use is visible, the phone keeps the time of the last served request and a request count since pairing in UserDefaults and shows them on the session screen in every state (5.3). No Health data, path or address is stored with them [D].

---

## 7. Transport security decision

### 7.1 Decision

TLS 1.2, minimum and maximum both pinned to 1.2, exactly one cipher suite: `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` (0xCCAC, OpenSSL name `ECDHE-PSK-CHACHA20-POLY1305`). The phone is the TLS server, the MCP server the client. No certificates. Both sides are authenticated by the key. Plain TCP is never accepted: the listener has no non-TLS mode.

Fixed with it [D]:

- The suite and version are a build-time constant of protocol version 1. Neither side retries with another suite, and nothing read from TXT selects one.
- Session tickets and resumption are off on the listener (`sec_protocol_options_set_tls_tickets_enabled(false)`, `sec_protocol_options_set_tls_resumption_enabled(false)`; both exist in the 27.2 SDK [F]). Every connection does a full PSK handshake, so no resumed session can outlive Unpair. Whether the listener honours both for PSK suites is [U] and is tested in the spike.
- The client connects by IP address and sets no server name, so no SNI is sent.
- TLS identities are the constants `pc-pair` and `pc-session`.

### 7.2 Evidence

Apple side:

- `sec_protocol_options_add_pre_shared_key(_:_:_:)`: "Add a pre-shared key (PSK) and its identity to the options." iOS 12.0+ [F].
- Apple DTS, thread 688508, Aug 2021: "Last I knew, using pre-shared keys for TLS was not supported on iOS or macOS for TLS 1.3, only TLS 1.2 (r. 53459020)." [F] The statement is 5 years old and hedged. In the test, a TLS 1.3-only PSK configuration failed with `-9858 handshake failed` on the Apple side [T], but the Node client used for that row was not validated against another TLS 1.3 PSK server, so the row is inconclusive. The design does not depend on TLS 1.3.
- Apple's sample "Building a custom peer-to-peer protocol", as quoted by a poster in thread 745186 (Jan 2024), appends `tls_ciphersuite_t(rawValue: TLS_PSK_WITH_AES_128_GCM_SHA256)!` and sets no TLS version; Apple DTS asked for a bug "against the sample" in that thread [F that the thread says so; the sample source was not read for this spec] [U]. The TLS 1.2 pin seen in thread 750307 is that poster's own code, not Apple's. So the raw-value technique has Apple sample precedent for 0x00A8 only. There is none for 0xCCAC.

Node side:

- "TLS-PSK support is available as an alternative to normal certificate-based authentication." "PSK ciphers are disabled by default, and using TLS-PSK thus requires explicitly specifying a cipher suite with the `ciphers` option." "On the client connection, a custom `checkServerIdentity` should be passed because the default one will fail in the absence of a certificate." `pskCallback` on `tls.connect` since v13.6.0 and v12.16.0. Identity up to 128 bytes, key up to 256 bytes. [F]
- `mcp/package.json` requires Node 20 or newer [F], so `pskCallback`, `minVersion` and `maxVersion` are available on every supported version.

Interop test, Network.framework `NWListener` as server, Node `tls.connect` as client, loopback, macOS 27.2.1 [T]. Full matrix in Appendix A.

| Suite (TLS 1.2) | Node 22.23.5 / OpenSSL 3.5.9 | Forward secrecy |
|---|---|---|
| `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` 0xCCAC | handshake and echo OK; also OK on Node 20.20.2 / OpenSSL 3.0.19 | yes |
| `TLS_PSK_WITH_AES_128_GCM_SHA256` 0x00A8 | OK | no |
| `TLS_PSK_WITH_AES_256_GCM_SHA384` 0x00A9 | OK | no |
| `TLS_ECDHE_PSK_WITH_AES_128_CBC_SHA` 0xC035 | OK | yes, CBC and SHA-1 MAC |
| `TLS_PSK_WITH_CHACHA20_POLY1305_SHA256` 0xCCAB | handshake failure | no |

Also [T]: a wrong key fails on both sides (`bad record mac`, `-9846`); an unknown identity fails (`unknown psk identity`, `-9864`); a listener holding 2 keys under 2 identities accepts the second one.

What the test does not show:

- Anything about iOS. Same framework, different platform. The first implementation issue repeats the 0xCCAC row with the listener on an iPhone and Node 20, 22 and 24 on a Mac over Wi-Fi [U].
- Anything about iOS 17. The deployment target is iOS 17.0 [F, `project.yml`]. The spike runs on the oldest iOS the owner can reach; if 0xCCAC works only on newer versions, the feature is gated by OS version and the screen says which version it needs [D].
- That 0xCCAC is a supported configuration. The iPhoneOS 27.2 SDK names the value: `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256 = 0xCCAC` in `Security.framework/Headers/CipherSuite.h` [F]. The `tls_ciphersuite_t` enum in `SecProtocolTypes.h`, the type `sec_protocol_options_append_tls_ciphersuite` takes, has no PSK case at all [F], so the test built it from the raw value, as it did for 0x00A8. A constant in a header is not a promise that the TLS stack negotiates it on iOS [U]. A reviewer notes that upstream BoringSSL lists an ECDHE-PSK ChaCha20 suite at 0xCCAC and none at 0xCCAB, which matches the matrix; that is a lead about Apple's fork, not proof.

### 7.3 Why this suite

- 0xCCAC has forward secrecy: a key copied later from `session.json` does not decrypt recorded sessions, and a pairing code learned later does not decrypt the recorded pairing handshake that carried the long-term key. 0x00A8 and 0x00A9 have neither property.
- One suite, one version: no negotiation to downgrade.
- AEAD, no CBC, no SHA-1.

### 7.4 Fallbacks, in order, if the iPhone test rejects 0xCCAC

1. `TLS_PSK_WITH_AES_128_GCM_SHA256` (0x00A8) with the same 256-bit random key, plus one change to pairing. Under a plain PSK suite the sentence "the code protects one handshake" is false: someone who records the pairing handshake and later learns the code (a photo of the screen, a shoulder) recovers the long-term key and every session after it. So under this fallback the `pair` operation carries an ephemeral X25519 public key from each side, and the long-term key is not sent: both sides derive it with HKDF-SHA256 from the X25519 shared secret, salt `"pulsecommit-session-v1"`, info `"long-term-psk"` followed by both public keys (computer first) and the `pairing_id`, so the key is bound to this exchange. An all-zero shared secret is rejected on both sides [D]. X25519 and HKDF are in CryptoKit and in Node `crypto` [I]. That restores forward secrecy for the key issuance only. Recorded data sessions stay readable to someone who later obtains the key file; the README states that residual risk. Owner decision required before shipping this (section 14, question 2).
2. TLS 1.3 with a self-signed P-256 certificate created on the phone and pinned by SHA-256 of its public key during pairing, plus the pairing key as an application-level proof from the client. This keeps OS TLS and gains TLS 1.3, but the phone must build an X.509 certificate. No public iOS API for creating a certificate is known [U]; it would mean hand-written DER or Apple's `swift-certificates` package, which the no-third-party-SDK rule in `AGENTS.md` currently excludes. Size: about 3 more days [I].
3. An application-layer AEAD over plain TCP (X25519, HKDF, ChaCha20-Poly1305). Rejected unless 1 and 2 both fail: it is a protocol of our own, with no interop evidence and no review.

Whichever is chosen becomes the single build-time constant of 7.1. The choice is made once, from the spike result, before issues 4 and 6 start. It is never a runtime retry.

### 7.5 Export compliance

`ITSAppUsesNonExemptEncryption` is `false` today [F, `PulseCommit/Info.plist`]. The decision uses only the TLS implementation of the operating system, as HTTPS does. Apple's "Complying with Encryption Export Regulations" treats encryption built into the operating system as typically exempt [F per the iOS review of PR #108; not re-read here]. Whether the answer stays `false` is the owner's call [U]. Fallbacks 1 (X25519 through CryptoKit) and 3 would need that question asked again.

---

## 8. Consent

The versioned export consent model is reused [F, `PulseCommit/Consent/HealthExportConsent.swift`].

- New `HealthExportDestinationKind.session` and identity `.session(pairingID: String)`. `displayName`: `paired computer 3f9a` (first 4 characters of the pairing id).
- The scope is the identity, the sorted enabled category ids and the disclosure version, as for the other kinds. A new pairing or a changed category set requires consent again. Unpair, Reset all data and `HealthExportConsentStore.reset()` clear it.
- The disclosure text states the window as "today and yesterday". Raising the window (section 9.5) changes the text, so it requires a new disclosure version for this kind and consent again [D].
- The server rechecks consent before it sends each response, including `workout_times`, the same rule as `authorizePayload` in the webhook sink. A category switched on mid-session blocks the next response with `consent_required` and moves the screen to `blocked`.
- Adding a case to `HealthExportDestinationKind` and `HealthExportDestinationIdentity` breaks every exhaustive switch over them, and the app target treats warnings as errors [F, `project.yml`]. Files that match on these cases today: `AppContainer+default.swift`, `AppContainer.swift`, `DestinationsView.swift`, `HistoryRowView.swift`, `IntentSupport.swift` [F by search for `case .webhook`; each to be confirmed in issue 3].
- Disclosure text (passes the forbidden-word list). It names the AI hop because guideline 5.1.2(i) requires that an app "clearly disclose where personal data will be shared with third parties, including with third-party AI, and obtain explicit permission before doing so" [F]:

  > Allow live Health data for the paired computer?
  >
  > While the session screen is open, Pulse Commit will answer requests from **paired computer 3f9a** on your local network, over an encrypted connection, with the Health categories you selected.
  >
  > A request can read today and yesterday: summary.json, summary.md, raw samples and workout times. Raw samples include the name and identifier of the app or device that recorded each one, and the details HealthKit stores with it. Routes are not sent.
  >
  > The MCP server on that computer passes the answers to the AI client you connected it to. That client and its AI provider can read, keep and share what they receive. Pulse Commit cannot delete data after it is sent.
  >
  > Stop the session or unpair the computer to end access.

  The third paragraph exists because the served sample files carry `sourceName`, `sourceBundleId` and the string `metadata` map of category samples [F per the security review, `HKCategorySampleMapping`], which is more than the MCP tools return (`source` only).
- `NSHealthShareUsageDescription` and `NSHealthUpdateUsageDescription` name the three current destinations [F, `project.yml`]. Both get "or a computer you pair on your local network".

---

## 9. Protocol

### 9.1 Framing

- After the TLS handshake each side sends frames: a 4-byte unsigned big-endian length, then that many bytes of UTF-8 JSON, one object per frame.
- A client sends one request and waits for its response before the next. No pipelining, no server push.
- Request: `{ "v": 1, "id": 7, "op": "file", ... }`. `id` is an integer from 0 to 2^31 - 1, echoed in the response.
- Response: `{ "id": 7, "ok": true, ... }` or `{ "id": 7, "ok": false, "error": { "code": "device_locked", "message": "...", "retry_after_ms": 0 } }`.
- Both sides check the 4-byte length against their limit before allocating anything: 4,096 bytes for a request on the phone, 16,777,216 bytes for a response on the computer. Over the limit closes the connection.
- JSON nesting deeper than 8 levels closes the connection.
- Validation order on the phone: length, UTF-8, JSON object, depth, then `v`. A `v` other than 1 gets `unsupported_version`, nothing else in the frame is examined, and the connection stays open. For `v` 1, an unknown key, a missing key or a value of the wrong type gets `bad_request` and closes the connection.
- Request field patterns: `date` `^\d{4}-\d{2}-\d{2}$`; `id` `^[A-Za-z0-9-]{1,128}$` and `type` `^[a-z0-9_]{1,64}$`, the `WORKOUT_ID` and `WORKOUT_TYPE` patterns of `mcp/src/sources/source.ts` [F]; `path` one of the forms in 9.2.
- A frame whose bytes stop arriving for 10 s closes the connection.
- Dates are `YYYY-MM-DD` in the phone's current time zone, the same day keys the export uses (`DateBucketing.dayKey`) [F].

### 9.2 Operations

| `op` | Request fields | Success fields |
|---|---|---|
| `pair` | none (pairing key only) | `pairing_id`, `key` |
| `pair_confirm` | `pairing_id` (pairing key only) | none |

A connection made under the identity `pc-pair` accepts only `pair` and `pair_confirm`. A connection under `pc-session` never accepts them. Any other operation gets `bad_request` and closes the connection [D].

| `op` | Request fields | Success fields |
|---|---|---|
| `hello` | none | `protocol` 1, `app_version`, `schema_version`, `timezone`, `days` (array, newest last), `now` |
| `list` | `date` | `files`: array of `{ "path", "bytes" }` for the served paths of that day, `generated_at` |
| `file` | `date`, `path` | `text` (the file content), `generated_at` |
| `workout_times` | `date`, `id`, `type` | `start_date`, and `end_date`, `duration_seconds` when present |

Served paths, checked against a fixed pattern on the phone before anything is read [D]:

- `summary.json`, `summary.md`
- `samples/<category>.json` where the category matches `^[a-z0-9_]+$`, is enabled and consented, and is not location-bearing

Everything else is `not_served`: `routes/*`, `workouts/*` as files, `samples/workouts.json`, any path with `..` or a second slash. A lookup is an exact string match against the paths of the built `[FileEntry]` array. No request field is ever turned into a file system path [D].

Location rule [D]: `workouts` is the only category today whose samples carry coordinates (`WorkoutDTO` `lat` and `lon`) [F per the security review]. The exclusion is not left as a name check. Each category declares whether its sample file can contain location, the allow-list refuses every category that does, and a test fails if a registered category's sample type has a coordinate field without that declaration.

`workout_times` requires the `workouts` category to be enabled and consented and passes the same consent recheck as every response. It returns 3 fields picked on the phone from the workout file of that day, with the same validation as `pickWorkoutTimes` in `mcp/src/sources/source.ts` [F]. The full workout file never leaves the phone through this protocol [D]. The MCP server asks for it only when a workout in `summary.json` has no start time, which current app versions always write, so on a live phone the request is expected to be rare [I].

Error codes: `consent_required`, `device_locked`, `no_categories`, `unknown_categories`, `health_unreadable`, `limited_history`, `history_check_failed`, `build_timeout`, `internal_error`, `day_out_of_window`, `not_found`, `not_served`, `too_large`, `rate_limited`, `busy`, `server_stopping`, `unsupported_version`, `bad_request`. Section 10.3 says what the computer does with each.

### 9.3 `ExportSource` mapping

`mcp/src/sources/source.ts` defines the interface [F]. A new `SessionSource` implements it with `kind: 'session'` and `openWorld: false` (it talks to one device the user owns). The `kind` union gains `'session'`.

| `ExportSource` member | Phone request | Notes |
|---|---|---|
| `describe()` | `hello` | Returns `phone session, pairing 3f9a, 2 days`. No address, no instance name. |
| `listDays()` | `hello` | The `days` array. Cached for 60 s; requested again at once after a `day_out_of_window`. |
| `readJson(date, 'summary.json')` | `file` with `path: "summary.json"` | `JSON.parse` on the computer; `not_found` maps to `{ kind: 'missing' }`, a parse failure to `{ kind: 'invalid' }`. |
| `readText(date, 'summary.md')` | `file` with `path: "summary.md"` | `not_found` maps to `undefined`. |
| `listSampleCategories(date)` | `list` | Category names from the `samples/*.json` paths. |
| `readSamples(date, category)` | `file` with `path: "samples/<category>.json"` | Same mapping as `readJson`. |
| `readWorkoutTimes(date, id, type)` | `workout_times` | Maps to `WorkoutTimesRead`. |

Connection use [D]:

- `SessionSource` opens one connection for a tool call, queues that call's reads onto it (the tools read with a concurrency of 6, `LOAD_CONCURRENCY` [F, `mcp/src/export.ts`]) and closes it when the tool call ends. A crashed client leaves nothing behind for longer than the phone's idle timeout.
- The phone accepts up to 4 authenticated connections at a time and serves their requests one at a time in arrival order. Two MCP clients on one computer, each with its own `pulsecommit-mcp` process, therefore both work.
- After connect the client asserts `getProtocol() === 'TLSv1.2'` and the cipher name `ECDHE-PSK-CHACHA20-POLY1305`, and closes otherwise. It never sets `rejectUnauthorized: false` and never reads `socket.authorized`; with PSK the proof is the completed handshake with the one allowed suite. `ecdhCurve` is pinned to `X25519` if the spike shows the phone accepts it [U].
- It reconnects through the kept endpoint and falls back to discovery after a failure, because the port can change (3.1).

`SessionSource` lives in `mcp/src/sources/session/` and is imported only from `mcp/src/index.ts`, where sources are created [F]. It uses `node:tls` and `node:dgram`, so it must stay out of anything the Worker package in issue #106 bundles from `mcp/src` [D].

### 9.4 Building a day on the phone, and what "equal to the GitHub export" means

A new app component, `SessionDayProvider`, answers `list`, `file` and `workout_times`.

Where the pipeline comes from. `Orchestrator.pipeline` is private (`Orchestrator.swift:44`), and the `SnapshotPipeline`, the `HealthHistoryCoverageChecker` and the `historyValidator` closure are locals inside the `defaultOrchestratorFactory` closure, built per call with the time zone and heart-rate zone configuration of that moment (`AppContainer+default.swift:129`, `:133`, `:140`, `:264`) [F]. Nothing reusable exists today. Issue 3 therefore extracts one function from that closure that returns the pipeline and the validator, has the orchestrator factory call it, and has the provider call it again for every build so that a changed time zone or zone configuration is picked up [D]. This is a refactor of the export composition root that shipped in 1.1.0; it comes with a test that the orchestrator's files for a fixed input are byte-identical before and after.

For a date the provider does, in this order:

1. Consent valid, else `consent_required`.
2. Enabled category set not empty, else `no_categories`. The orchestrator makes this check before its unreadable-day rule (`Orchestrator.swift:249`) [F]; without it, step 8 would misreport an empty set as `health_unreadable`, because an empty set is a subset of anything.
3. Every enabled id is registered, else `unknown_categories` (`Orchestrator.swift:262`) [F].
4. `isProtectedDataAvailable`, else `device_locked`.
5. Date inside the window, else `day_out_of_window`.
6. The history coverage validator. `HealthHistoryCoverageError.limitedHistory` is `limited_history`; `.checkFailed` and any other error is `history_check_failed`. No partial answer in either case, the same stop rule exports apply.
7. `SnapshotPipeline.run(from: start of day, to: start of next day or now for today, enabledCategoryIds:)` without a verbosity argument, so `summary.md` is built with `.standard`. This is the call `Orchestrator.execute` makes in production: it passes no verbosity, and its `pipelineDaysOverride` hook is not set by `AppContainer` [F]. The Telegram verbosity preference goes into `TelegramCredentials` and affects the Telegram message only [F, `AppContainer+default.swift:173`]. For today the window is the one `ExportWindowResolver` produces for `todayLive`; for a past day it is the one `lastDayOnly` produces [F]. A thrown error or a result that is not exactly 1 day is `internal_error`.
8. The orchestrator's unreadable-day rule: if every enabled category is in `unavailableCategories`, the answer is `health_unreadable`, not an empty day [F for the rule, `Orchestrator.swift:348`].
9. The coverage validator again, as the orchestrator does after its build (`Orchestrator.swift:321`) [F], with the same mapping as step 6.
10. `isProtectedDataAvailable` and consent again, then serve from `SnapshotPipelineDay.files`, the same `[FileEntry]` the GitHub sink receives [F]. `SnapshotFileSetBuilder` puts `summary.json`, `summary.md`, the `samples/*.json` files and the output of `WorkoutFilesSerializer` in that array, each path prefixed with the day key (`2026-12-13/summary.json`) [F]. The provider strips that prefix, then applies the allow-list of 9.2; workout and route entries stay in memory and are read only for `workout_times`.

Build deadline. The HealthKit mappers wrap queries in continuations with no timeout or cancellation (`HKQuantitySampleMapping.swift:86`, `HKCategorySampleMapping.swift:42`) [F], and PR #104 was a fix for a hanging query. A build that has not finished after 15 s is answered with `build_timeout`; the provider stops waiting for it and frees the build slot, although the abandoned task may still hold HealthKit queries [D]. The deadline is below the client's 20 s request timeout so the client gets the reason. After 2 consecutive timeouts the server stops with state `stopped_fault`, because abandoned queries may pile up.

It does not call `Orchestrator.execute`: that needs sinks, writes a History entry and advances the cursor [F]. It does not take `ExportRunGate`: nothing on the pipeline path writes History, the cursor or automatic-workout state [F per the iOS review], so a build cannot race an export for the branch or the cursor. Session requests do not appear in History.

Cache, one rule for the whole spec [D]:

- An entry is keyed by (date, window end), where window end is the `to` instant of the build. A build of today, whose window ends at "now", can therefore never be served as the completed day after midnight: the completed day has a different window end and is built fresh.
- An entry for today is reused for 60 s.
- An entry for a completed day is reused for 600 s. It is not kept until the server stops: yesterday is in the window because Watch data arrives late (9.5), and a permanent entry would defeat that.
- An entry whose snapshot has a non-empty `unavailable_categories` is not stored at all.
- The whole cache is dropped when the server stops or restarts, when the calendar day changes, and on a time zone or significant time change.
- One build at a time; a second request for the same key waits for the first. Nothing is written to disk.
- `hello.days` is computed from the clock at each request, never cached on the phone.

Definition of equal [D]: take one calendar day and build it twice with the same app version, enabled categories, time zone, HealthKit contents and clock: once through `Orchestrator` in `lastDayOnly` mode with a stub GitHub sink, once through the provider. Each served file then has the same bytes as the sink's file of the same path. With different clocks, two things differ and nothing else:

- `generated_at` in `summary.json`, and any text in `summary.md` derived from it;
- `latest_sample_at`, which is filtered by `generatedAt` (`SnapshotPipeline.swift:134`) [F], when a sample ended between the two build times.

A test asserts the same-clock form (section 13.1). A multi-day export run is not the reference, because its window differs. If HealthKit gained data between the export and the request, the session answer is newer and differs; that is the purpose of the feature.

### 9.5 The live window

`hello.days` lists the days the phone serves: today and yesterday, 2 days [D, owner may override]. Reasons:

- Every listed day costs one pipeline run on the phone the first time it is read, and `get_overview`, `get_daily_metrics` and `list_workouts` load every listed day in their range [F, `mcp/src/tools/*.ts`]. The duration of one run was not measured [U].
- Yesterday is included because Watch data often arrives after the nightly export [I].
- Older days come from the export, where they already are.

A setting can raise it later; the protocol caps it at 7 days, and raising it needs a new disclosure version (section 8).

### 9.6 Logging on the phone

`os_log` and any other diagnostic output of the session code may contain state names, operation names, durations, byte counts and error codes. Never the key, the pairing code, the pairing id, a peer address, a request path, a date requested, or any value from a response [D]. The same rule as 10.4 for the computer.

---

## 10. MCP server behaviour

### 10.1 Configuration

- The rule "exactly one of `PULSECOMMIT_PATH` and `PULSECOMMIT_GITHUB_REPO`" stays [F, `mcp/src/config.ts`]. The session is an addition on top of that base source, switched on with `PULSECOMMIT_SESSION=on` or `--session` when a pairing file exists [D]. `on` without a pairing file is a startup error with the one-line fix `Run pulsecommit-mcp pair.`
- New subcommands: `pair`, `unpair`. `--check` also reports whether the phone answered and in how many milliseconds.
- `HELP_TEXT` and `mcp/README.md` change: "The session source talks only to the paired phone on the local network."

### 10.2 Overlay, precedence and the per-call read scope

`OverlaySource` wraps the base source and a `SessionSource`.

The mechanism. `ExportSource` has no notion of a tool call and no way to return a warning [F, `mcp/src/sources/source.ts:54-64`]; day warnings today come only from notices inside a summary [F, `mcp/src/export.ts:108`]; and `ctx.source` is one object shared by all calls. The rules below are per tool call, so they need an addition [D]:

- `OverlaySource.forCall()` returns a `CallScope`: an `ExportSource` view that lives for one tool invocation and holds, per date, the decision "live" or "export", plus the warnings and the live status collected during the call.
- The tool registration wrapper in `mcp/src/server.ts` creates a scope for each invocation, passes it to the handler as `ctx.source`, and afterwards appends `scope.warnings()` to the result's existing `warnings` array and, for `get_overview`, adds `scope.live()`.
- If the phone fails for a date after the scope has already returned live data for that date, the scope raises an internal retry signal. The wrapper runs the handler once more with that date pinned to "export". There is at most 1 re-run per call; a second failure is answered from the export for every date.
- Files touched: `mcp/src/server.ts`, `mcp/src/tools/context.ts`, `mcp/src/tools/overview.ts`. The other tool files do not change. With the session off, `forCall()` is not used and behaviour is as today.

Rules:

- `listDays()`: the union of the base days and the phone's days. If the phone is unreachable, the base days only.
- A read for a date in the phone's window goes to the phone. If the phone answers, that answer is used even when the export has the same day, with one exception: a live `summary.json` with a non-empty `unavailable_categories` does not replace an export day. The scope then pins that date to "export" and adds the warning reason `some categories unreadable on the phone` (section 3.2).
- A read for any other date goes to the base source and behaves exactly as today.
- `get_overview` keeps `source` as the base kind and adds `live`: `{ "reachable": true, "days": [ { "date": "2026-12-12", "generated_at": "2026-12-13T13:55:10+01:00" }, { "date": "2026-12-13", "generated_at": "2026-12-13T14:02:31+01:00" } ] }` or `{ "reachable": false, "reason": "not found on the network" }`. Each day carries the `generated_at` of the files actually served, so a cached yesterday is not presented under a fresh timestamp.

Two effects the user should know, stated in `mcp/README.md`:

- With the session on and the phone reachable, `listDays()` includes today even when no export of today exists. The tools' "latest day" is then today while the phone is reachable and the last exported day when it is not.
- With the session on and the phone away, a tool call waits up to 3.5 s for discovery and connect before it falls back. After a failure the phone is not tried again for 15 s, so the wait is paid at most once per 15 s, not once per read.

### 10.3 Fallback when the phone is unreachable

Timeouts [D]: discovery and connect together 3,500 ms (discovery window 1,500 ms, TLS handshake 2,000 ms per candidate, at most 3 candidates inside the same 3,500 ms), one request 20,000 ms. After a failure the phone is not tried again for 15 s.

Which reads "would have gone to the phone" when it cannot be asked [D]: the `days` of the last successful `hello` in this process, if that `hello` is less than 24 h old; otherwise the computer's own local today and yesterday. The second form can be off by one day when the two devices are in different time zones; the warning names the date it is about, so the user can see it.

When such a read falls back to the base source:

- The tool result is built from the export, and its `warnings` array gets one line per tool call:
  `Phone not reachable (not found on the network). 2026-12-13 comes from the export written at 2026-12-13 07:30 +01:00, 6 h 32 min ago.`
  The time is `generated_at` from that day's `summary.json` [F: the field exists and `partial` is already derived from it in `mcp/src/export.ts`]. The age is computed at call time.
- If the export has no folder for that day, the tool returns the existing `day_not_found` error, and the hint gains: `The phone was not reachable. Open Pulse Commit > Destinations > Computer on this network and start the session, or export the day.`
- No mixing: all reads for one date within one tool call come from one side. The read scope of 10.2 enforces it in both orders, including a live `summary.json` followed by a failed sample read.
- The fallback never invents data.

What the computer does with each outcome:

| Outcome | Behaviour | Reason text in the warning |
|---|---|---|
| no mDNS answer for the stored instance | fall back; no retry for 15 s | `not found on the network` (also the usual one for a locked or backgrounded phone) |
| TCP refused or reset | fall back; forget the kept endpoint; no retry for 15 s | `connection refused` |
| TLS handshake fails | fall back; no retry for 15 s | `handshake failed with the device that answered` |
| request timeout, 20,000 ms | fall back | `timed out after 20 s` |
| `device_locked` | fall back | `iPhone locked` |
| `consent_required` | fall back | `consent needed in the app` |
| `no_categories`, `unknown_categories` | fall back | `no categories enabled in the app` |
| `health_unreadable` | fall back | `Health data unreadable` |
| `limited_history`, `history_check_failed` | fall back | `limited Health history` |
| `build_timeout` | fall back | `Health did not answer in 15 s` |
| `busy`, `server_stopping`, `internal_error` | fall back | `phone busy or stopping` |
| `rate_limited` | fall back; no retry until `retry_after_ms` has passed | `rate limit on the phone` |
| `too_large` | fall back for that date | `answer larger than 16 MiB` |
| `day_out_of_window` | request `hello` again once; then read the date from the base source. Not a failure, no warning unless the base has no such day. | none |
| `not_found` | mapped to missing (9.3). Not a failure. | none |
| `not_served`, `bad_request`, `unsupported_version` | fall back; logged as a client defect with the error code | `protocol mismatch - update pulsecommit-mcp or the app` |

The handshake-failure text does not say "wrong key" and does not tell the user to pair again: a device that merely answered the mDNS query in place of the phone produces the same failure, and it should not push the user into a needless re-pair. `--check` gives the longer explanation.

### 10.4 Logging and privacy on the computer

Unchanged rules from MCP spec 2.9: stderr only; tool names, durations, counts and error codes; no metric values, no file contents, no key, no pairing code, no address of the phone.

---

## 11. Rate and size limits

All [D]; the numbers are starting values to be confirmed by measurement on a device.

Principle: with a 100-bit code and a 256-bit key, attempt limits add no guessing resistance (6.3). No limit below can be triggered by an unauthenticated device in a way that cancels a pairing code, pauses the listener or takes a slot from the paired computer.

| Limit | Value | On breach |
|---|---|---|
| Paired computers | 1 | a completed new pairing replaces the old key |
| Authenticated connections | 4 | a fifth is closed after the handshake with `busy` |
| Connections still in the handshake | 4, counted separately | the oldest pending one is dropped; authenticated connections are never dropped for this |
| Handshake time | 5 s from TCP accept | connection dropped |
| Failed handshakes from one peer address | 5 in 60 s | further connections from that address are dropped before the handshake for 60 s; other addresses are unaffected; the screen counter goes up |
| Failed handshakes, any number, in `pairing` | no effect on the code | the code lives its 300 s |
| Pairing code | 300 s, 1 completed pairing | code discarded |
| `pair_confirm` | 30 s after `pair` | pending key discarded, old pairing kept |
| Requests in flight | 1 across all connections | later requests wait in arrival order |
| Request frame | 4,096 bytes | connection closed |
| Response frame | 16,777,216 bytes (16 MiB), checked on both sides | `too_large` on the phone; connection closed on the computer |
| JSON depth | 8 | connection closed |
| Partial frame | 10 s without new bytes | connection closed |
| Requests | 120 per rolling 60 s, per pairing | `rate_limited` with `retry_after_ms` |
| Day build | 1 at a time; deadline 15 s | `build_timeout`; 2 in a row stop the server |
| Cache | today 60 s; completed day 600 s; see 9.4 | rebuilt |
| Live window | 2 days, protocol maximum 7 | `day_out_of_window` |
| Idle authenticated connection | 30 s | closed by the phone |
| Listener start | no deadline; hint after 5 s of active time | stays `starting` (4.2) |
| Shutdown on background | target under 2 s | expiration handler cancels |
| Client: discovery and connect | 3,500 ms total, 3 candidate addresses | fallback (10.3) |
| Client: request | 20,000 ms | fallback |
| Client: retry after failure | 15 s | fallback without waiting |

The per-address throttle is load shedding only. A device that changes its address gets around it, and the cap on pending handshakes is what bounds the cost of that.

The size of one day's largest sample file was not measured for this spec [U]. If a real day exceeds 16 MiB, `get_samples` for that category falls back to the export with the reason `answer larger than 16 MiB`; chunked responses would be a protocol version 2 change.

---

## 12. Privacy copy and metadata changes

These change in the release that ships the feature, not before, as with the webhook copy.

### 12.1 The "hosts the app contacts" statements

The session server adds no outbound host. The app does not connect to the computer; the computer connects to the app. What is new is an inbound listener and a Bonjour advertisement, both only while the session is running. Wording to add wherever the host list appears:

> While you run the session server, the app also accepts connections from the one computer you paired, on your local network, and announces itself there as `_pulsecommit._tcp`. It contacts no additional host.

Places [F for each current statement]:

- `docs/legal/privacy-policy.md`:
  - "What we collect" says the app "writes it directly to destinations you configure". Add that it also answers the paired computer while the session runs.
  - "Where your data goes": the opening paragraph enumerates the destination kinds a consent names (repository, chat, webhook URL); add the paired computer. Add a paragraph for the session: what is served, including source app and device names and sample metadata, to whom, that the AI client behind the MCP server receives it, that it works only while the screen is open.
  - The "Only to destinations you set up yourself" list and "The full list of outbound hosts" get the sentence above; "No other host is contacted" stays true as written.
  - "How to revoke" gets Unpair, and the fact that deleting the file on the computer does not revoke. "How to delete data" gets "ask the operator of the AI client". "Third-party services" gets the paired computer and its AI client.
  - "HealthKit-specific notice" says HealthKit data is used only for "manual exports you explicitly trigger or automatic finished-workout delivery you separately authorize". Session requests are sent by a program on the paired computer, not by a tap. Add a third case: "or requests from a computer you paired, while you keep the session screen open".
  - Update the "Last updated" date.
- `PulseCommit/UI/Settings/PrivacyView.swift`: the sentence "It connects only to api.github.com, github.com (sign-in), api.telegram.org, and the HTTPS webhook URL you enter" gets the session sentence.
- `docs/store/listing.md` line 68, "The app contacts ...": same addition. The description gets one factual paragraph about the session with the words "while the app is open on this screen". App Privacy stays "Data Not Collected": the developer receives nothing [I].
- `README.md`, `CONTRIBUTING.md` ("Privacy is load-bearing") and `AGENTS.md` (the allowed-hosts line): add the inbound exception by name, so a reviewer of a later change does not read the listener as a violation.
- `mcp/README.md`: "Which source", "Privacy" (the pairing file, who can read it, revocation on the phone only, the local network use, the macOS alert, the two effects in 10.2), and the "Set exactly one of" sentence. `HELP_TEXT` in `mcp/src/config.ts`.
- `HealthExportDisclosure`: the new case from section 8.
- `project.yml`: `NSLocalNetworkUsageDescription`, `NSBonjourServices` = [`_pulsecommit._tcp`], and the two Health purpose strings. Proposed local network string: "Pulse Commit uses the local network only while you run the session server, to answer the computer you paired with the Health data you selected."
- Tests that pin this copy: `PulseCommitTests/LegalDocsTests.swift`, `PulseCommitTests/StoreListingTests.swift`, `ToneAuditTests`.
- The site repository (`privacy/index.html`, the landing copy and its page test) follows the app repository, as for the webhook.

### 12.2 App Review notes

`docs/operations/app-review-notes.md` is not in this repository on this branch [F]; the notes are kept outside it. The session adds these points to them:

1. What it is, in 2 sentences, and that it runs only in the foreground with no background mode.
2. Why the local network alert appears and when (first tap on Pair a computer).
3. How to test: a computer on the same Wi-Fi with Node 20, 3 commands (`pair`, `--check`, and one tool call), plus a screen recording of the full flow for reviewers without a second machine.
4. That no Health data goes to the developer and that the consent sheet names the paired computer and the AI client behind it.
5. That the idle timer is disabled only while the session is running.

### 12.3 App Review risks

| Guideline | Risk | Mitigation |
|---|---|---|
| 5.1.2(i) data sharing, third-party AI [F] | Health data reaches an AI client through the user's computer | Consent text names it; consent per pairing and category set; recheck before each response |
| 5.1.2(vi): HealthKit data "may not be used for marketing, advertising or use-based data mining, including by third parties" [F per the iOS review of PR #108; not re-read here] | The AI client behind the MCP server is a third party the app does not control | The app sends data only on the user's consent to the user's own computer; the consent text says the client "can read, keep and share"; no such use by the app itself |
| 5.1.3(i) health data [F] | Use limited to health management, with permission | No advertising or mining use exists; user-initiated; disclosed categories |
| 5.1.3(ii) [F] | "may not store personal health information in iCloud" | Nothing is stored; the key is `ThisDeviceOnly` |
| 5.1.1 purpose strings [F] | Vague local network string | The string names the one use and when |
| 2.5.4 background services [F] | Suspicion of background serving | No background mode added; stated in notes and on screen |
| 2.3.1(a) [F] | "new features ... must be described with specificity ... and accessible for review" | Notes point 3; reviewers may not have a computer with Node on the same network, so approval may depend on the recording [U] |
| Idle timer (documentation guidance, not a guideline) | Screen kept on | Only while running or pairing, reset on stop, stated on screen |

No guideline was found that forbids a foreground listener on the local network [I]. That is absence of evidence from one reading of the guidelines page, not a statement by Apple.

---

## 13. Test plan

### 13.1 Unit tests (run in CI)

HealthCore or app unit tests, test-first:

- Frame codec: round trip; the validation order of 9.1; a length over the limit is refused before allocation; invalid UTF-8, a non-object, depth 9, an out-of-range `id` and unknown keys; a split frame across 2 reads is reassembled; a partial frame times out after 10 s of fake time.
- Pairing code: alphabet, 20 characters, hyphen and case handling, HKDF output against a fixed vector shared with the TypeScript test.
- Path allow-list: `summary.json`, `summary.md`, `samples/steps.json` served; `routes/x.gpx`, `workouts/x.json`, `samples/workouts.json`, `../x`, `samples/a/b.json` refused. Lookups are exact matches on built entries.
- Location rule: a test category that declares location is refused; the registry scan fails for a sample type with a coordinate field and no declaration.
- `SessionDayProvider` with a stub registry and fixed clock: files equal the `SnapshotPipeline` output for the same inputs; and equal the files a stub GitHub sink received from `Orchestrator` in `lastDayOnly` mode with the same clock, byte for byte (9.4). With a later clock only `generated_at`, its derived text and `latest_sample_at` differ.
- Composition refactor: the orchestrator's files for a fixed input are identical before and after the shared factory is extracted.
- No History entry and no cursor change after any number of requests.
- Guards, each with its code: no consent; consent revoked between build and send; empty category set -> `no_categories` (not `health_unreadable`); unregistered id -> `unknown_categories`; protected data unavailable before or after the build -> `device_locked`; all categories unavailable -> `health_unreadable`; `.limitedHistory` -> `limited_history`; `.checkFailed` -> `history_check_failed`; coverage failing only on the second check; pipeline returning 0 or 2 days -> `internal_error`; date outside the window. There is no test for `errorDatabaseInaccessible`: the pipeline does not surface it (3.2).
- Build deadline: a build that never returns is answered with `build_timeout` after 15 s of fake time and the next request is served; 2 in a row stop the server.
- Cache: 2 concurrent requests for one key cause 1 build; today is rebuilt after 60 s, a completed day after 600 s; a day with unavailable categories is rebuilt every time; an entry built at 23:59:50 as today is not served as the completed day at 00:00:10; restart, day change and time zone change empty the cache.
- `workout_times` with the workouts category off -> `not_served`; with consent missing -> `consent_required`.
- Rate limiter: request 121 within 60 s is refused with a positive `retry_after_ms`.
- Connection limits: a fifth authenticated connection gets `busy`; 5 silent TCP connections leave 4 pending and no authenticated connection is dropped; a silent connection is dropped after 5 s; 5 failed handshakes from one address throttle that address only; no number of failed handshakes ends `pairing` or stops the listener.
- Pairing commit: no `pair_confirm` within 30 s -> old pairing still works, pending key refused; `pair_confirm` -> old key refused, new key works.
- TLS options on the listener: tickets and resumption off; a second connection does a full handshake.
- Consent: `.session` identity encodes and decodes; a different pairing id or category set is not covered; Reset clears it and deletes both Keychain keys.
- State machine: every transition in 4.1 and 4.3, including `.ready` without a service registration (stays `starting`), background while `running`, activation with and without preconditions, leaving the screen, inactive during `pairing` (code hidden, pairing still completes, countdown unchanged), background during `pairing` (code discarded), lock, reset.
- Operation scope: `hello` on a `pc-pair` connection and `pair` on a `pc-session` connection are refused with `bad_request`.
- Fallback 1 only: the derived key changes when either public key or the `pairing_id` changes; an all-zero shared secret is rejected.
- Logging: no log line of the session code contains the key, the code, the pairing id, an address, a path or a date.
- Tone: the new strings pass `scripts/verify-tone.sh` and `ToneAuditTests`.

`mcp/` (vitest), against a fake phone written with `tls.createServer` and `pskCallback`:

- TLS: TLS 1.2 only, the one suite, asserted after connect; the client refuses a certificate-only server and a server offering only a plain PSK suite; wrong key and unknown identity fail; `rejectUnauthorized: false` appears nowhere in the session code; no SNI is sent.
- `SessionSource`: each `ExportSource` method sends the request in 9.3; every error code leads to the behaviour in the table of 10.3.
- Response length over 16 MiB is refused from the header, before the body is read.
- Connection use: 6 concurrent reads in one tool call produce 6 sequential requests on 1 connection, closed when the call ends; 2 client processes are both served.
- Read scope: union of days; live precedence; a live day with `unavailable_categories` does not replace an export day; the fallback warning text with the age from a fixed clock; one warning per tool call; a failed sample read after a live summary re-runs the handler with that date from the export; at most 1 re-run; 15 s negative cache; the unreachable-window rule with and without a recent `hello`.
- `live` in `get_overview` carries per-day `generated_at`.
- Timeouts: a phone that accepts and never answers leads to the fallback after 20,000 ms of fake time; 3 unreachable candidates cost at most 3,500 ms.
- mDNS parser: fixtures for PTR, SRV, TXT, A and AAAA, compressed names, a compression pointer loop, a pointer past the end, record counts larger than the packet, a truncated packet, another service type, another instance name.
- Address filter: off-link, loopback and unspecified addresses are dropped; link-local AAAA gets the zone id; only the stored instance is used.
- `pair`: refuses without a TTY; writes through a temporary file created 0600; prints the short pairing id and never the key; handles a lost `ok`. The server refuses a 0644 file, a symbolic link and a file owned by another uid. `unpair` prints the revocation sentence.
- Privacy test: no log line contains the key, the code or an address.
- A check that nothing under `mcp/src/sources/session/` is imported by `mcp/src/server.ts` or the tools except through the `ExportSource` and scope types.

### 13.2 Simulator

- `NWListener` with the TLS-PSK options on loopback inside the app test bundle, with an `NWConnection` client: handshake, one `hello`, one `file`. Whether the iOS simulator accepts 0xCCAC is itself unknown until run [U].
- The Node client from `mcp/` against the app running in the simulator on the same Mac: `pair`, `--check`, `get_day` for today with synthetic simulator Health data.
- Render tests of each screen state in 5.3 at 375 pt.
- Not testable here: local network privacy ("The simulator doesn't support local network privacy" [F]), suspension timing, lock behaviour.

### 13.3 Device only

Each is run on an iPhone outside Xcode, since the debugger prevents suspension [F]. Checks 1 to 4, 6 and 12 belong to the spike (issue 1).

1. 0xCCAC handshake between the iPhone listener and Node 20, 22 and 24 on a Mac over Wi-Fi, on the oldest reachable iOS and on the current one. Also: the 0x00A8 row; a listener holding 2 keys under 2 identities; a second connection with tickets and resumption off does a full handshake; `ecdhCurve: 'X25519'` on the client. This is the gate for the transport decision.
2. Bonjour: the service appears within 1.5 s of Start and disappears on Stop; the advertised instance name is the explicit one; what the SRV target host name is, and whether it contains the device name.
3. Local network alert: appears on the first Pair a computer, before a code is shown, and not again on Start. Pairing completes after the alert is answered with Allow; the code was not discarded and its 300 s started after the alert. Whether the UDP-connect technique brings up the alert on this iOS version and how the app learns it was answered. With Don't Allow, record all three: the listener state (`.waiting`, `.failed` or `.ready`), any error code, and whether `serviceRegistrationUpdateHandler` fires. The hint is shown in each case. After allowing in Settings, Start works without reinstall. How long the alert keeps the app inactive.
4. Background: Home gesture while serving -> the computer sees the connection end, the tool call falls back with a warning; time from gesture to listener stop; return to the app -> restart on `didBecomeActive`, new port or not, next tool call is live again.
5. Short interruptions: Control Center and the app switcher without leaving -> still serving; during pairing the code is hidden in the app switcher snapshot and is back, still valid, on return.
6. Lock while serving: the order of `didEnterBackground` and `protectedDataWillBecomeUnavailable`; what the client sees; what a request in flight returns (`device_locked`, a closed connection, a day with unavailable categories, or an empty day - this settles the conflict in 3.2); state after unlock.
7. Idle timer: the screen stays on for 10 minutes while `running`; auto-lock returns after Stop and after leaving the screen.
8. Duration of one day build for today and for yesterday with the owner's category set, and the size of the largest response.
9. `summary.json` for yesterday from the session compared with a single-day GitHub export of yesterday from the same app build: equal except the fields named in 9.4, or the differences explained by later Watch sync.
10. Wi-Fi off, and iPhone on cellular only: Start is blocked with the Wi-Fi message.
11. Personal Hotspot from the iPhone to the Mac, and a guest network with client isolation: works or fails with a readable warning.
12. Computer side against the real iPhone: the `node:dgram` query finds it with the macOS firewall on and off; whether the MCP client application shows the macOS Local Network alert for its child process, and what happens when it is denied; the same query on Windows if a machine is available.
13. End to end with one MCP client: `get_day` for today with the phone open, then with the phone locked. Then 2 MCP clients at once.

---

## 14. Open questions for the owner

1. Pairing code length. 20 characters typed once per computer, with no Copy button, is the price of using OS TLS without a PAKE (6.3). Accept, or ask for a design with a 6-digit code and a hand-written or third-party PAKE?
2. If the iPhone rejects 0xCCAC: ship 0x00A8 with the X25519 step in pairing and no forward secrecy for data sessions, or take the certificate route at about 3 more days (7.4)? This must be answered before issues 4 and 6 start.
3. If 0xCCAC works only on newer iOS versions than 17.0: gate the feature by OS version, or use the fallback for all versions?
4. Live window: 2 days (today and yesterday), or more, up to 7, at the cost of one pipeline run per listed day on the first read and a new consent (9.5)?
5. Auto-restart when the app becomes active again on the session screen: yes as specified, or require a tap every time?
6. Leaving the session screen stops the server, as specified. Or should it keep running while the app is in the foreground on any screen, with the consent text and copy reworded from "this screen" to "the app"?
7. Keeping the screen on while the session runs: yes as specified, or leave Auto-Lock alone and accept that the session ends after the Auto-Lock interval?
8. Session without a base export source (no folder, no repository): out of v1 as specified, or allowed, with errors instead of fallback when the phone is away?
9. Placement and name: Destinations > "Computer on this network", or Settings, or its own tab entry?
10. The pairing file on the computer holds the key in a 0600 file, readable by any program running as the user, including the agent. Enough for v1, or macOS Keychain storage first?
11. The refactor in issue 3 touches the export composition root that shipped in 1.1.0, and a direct lock signal would touch `Normalizer` and `SnapshotPipeline`. Is the first acceptable in the same release as the feature, and should the second be scheduled?
12. If device check 2 shows the Bonjour host name contains the device name: accept and disclose, or drop the feature until it can be avoided?
13. Does the anti-positioning line and the listing need a sentence that this feature needs a computer running an MCP client?
14. `ITSAppUsesNonExemptEncryption`: confirm the answer stays `false` with OS-provided TLS-PSK (7.5).
15. Release: which app version carries this, and does the MCP server ship the session source before the first npm publish?

---

## 15. Unverified, in one list

Nothing below was confirmed by a document, by code in this repository or by a test. Each has a place in the plan that settles it.

1. TLS-PSK interop between an iPhone and Node. Tested on macOS loopback only. Device check 1.
2. 0xCCAC has no case in `tls_ciphersuite_t` and no Apple sample precedent; it may be refused on iOS, on iOS 17, or in a later OS. Device check 1, and a unit test that fails loudly if the suite is rejected.
3. TLS 1.3 external PSK in Network.framework: one failed run with an unvalidated client, plus a 2021 Apple DTS statement. Not needed by the design.
4. The contents of Apple's peer-to-peer sample: known only from a forum poster's quotation.
5. Whether a locked HealthKit read returns `errorDatabaseInaccessible` (Apple documentation) or an empty result (comment in `Orchestrator.swift`). Either way the pipeline hides it. Device check 6.
6. What a Bonjour-registered `NWListener` reports when local network access is denied, including the reported `.ready`, and whether the service registration handler stays silent. Device check 3.
7. What the client observes at the moment of suspension, and how long after the Home gesture. Device check 4.
8. Whether `willResignActive` without `didEnterBackground` ever leads to suspension. Device check 5.
9. Whether a restarted listener gets a new port. Device check 4.
10. The order of `didEnterBackground` and `protectedDataWillBecomeUnavailable` on lock. Device check 6.
11. Default Bonjour instance name when none is given. Avoided by setting one.
12. Whether the SRV target host name contains the device name. Device check 2.
13. Whether tickets and resumption can be switched off for PSK suites on the listener. Device check 1.
14. Whether the phone accepts a client pinned to X25519. Device check 1.
15. The macOS Local Network alert for the process that launches the MCP server, and the effect of a host firewall on the unicast mDNS reply. Device check 12.
16. The one-shot mDNS query against a real iPhone, on Linux, Windows, several interfaces and VPNs. One same-host probe only.
17. Build time of one day and size of the largest sample file. Device check 8.
18. Byte equality with the GitHub export on real data. Unit test for the definition; device check 9 for real data.
19. That no public iOS API creates an X.509 certificate (matters only for fallback 2).
20. That neither CryptoKit nor Node `crypto` has a PAKE.
21. Export compliance answer. Owner question 14.
22. App Review outcome, and whether reviewers can or will run the computer side.
23. That the Claude and ChatGPT phone apps call remote MCP connectors from vendor servers. Either way they cannot reach a suspended app.
24. Access control of `session.json` on Windows.
25. Whether the HealthCore package can enable complete concurrency checking for the new files.
26. Quotations. The spec author read every Apple, App Review and Node.js page through a fetch tool that summarizes pages. The iOS reviewer of PR #108 read the Apple documentation, TN3179, the guidelines and the Node TLS page as raw text and confirmed those quotes; the forum threads could be read by both only through a summarizing fetcher. Forum wording should be checked against the pages before it is quoted to Apple. Guideline 5.1.2(vi), the export compliance page and the BoringSSL note come from that review and were not read by the author.

---

## 16. Implementation issues

Sizes: S is up to 1 day, M is 2 to 3 days, L is 4 to 5 days, for one implementer with review.

| # | Issue | Size | Depends on |
|---|---|---|---|
| 1 | Device spike, throwaway code, not merged. Device checks 1 to 4, 6 and 12: suite matrix on the oldest reachable iOS and the current one with Node 20, 22 and 24; Bonjour names; local network denial states; suspension and lock order; `node:dgram` discovery against the real iPhone; the macOS alert for a child process. Result written into sections 3, 6 and 7 of this spec. Exit rule: owner questions 2 and 3 are answered before issues 4 and 6 start. | M | - |
| 2a | HealthCore: frame codec, message types, error codes, limits, path allow-list, location declaration. Unit tests and shared test vectors. | M | - |
| 2b | HealthCore: pairing code, key derivation, `pair` and `pair_confirm` messages. Changes under fallbacks 1 and 2, so it waits for the spike. | S | 1 |
| 3 | App: extract the shared pipeline-and-validator factory from `defaultOrchestratorFactory` with the unchanged-output test; `SessionDayProvider` (steps, deadline, cache); `.session` consent identity, disclosure and every exhaustive switch; equality tests. | L | 2a |
| 4 | App: `SessionServer` (listener, TLS-PSK options, Bonjour and registration gate, pairing with commit, connection and handshake limits, per-address throttle, background and lock shutdown), Keychain pairing store with per-key accessibility, reset keys, last-request record, state machine. | L | 1, 2a, 2b, 3 |
| 5 | App: session screen with all states, idle timer, consent sheet wiring, `project.yml` keys, render tests. | M | 4 |
| 6 | MCP: one-shot DNS-SD discovery with the address rules, TLS-PSK client, `pair` and `unpair` subcommands, pairing file. Tests against a fake phone. | M | 1, 2a (vectors and message shapes), 2b |
| 7 | MCP: `SessionSource`, `OverlaySource`, the per-call read scope in `server.ts` and `tools/context.ts`, fallback table, `live` in `get_overview`, config and `--check`. | L | 6 |
| 8 | Copy: privacy policy (all places in 12.1), `PrivacyView`, listing, README, CONTRIBUTING, AGENTS, `mcp/README.md`, `HELP_TEXT`, copy tests, site, App Review notes. Amend MCP spec 2.9. | S | 5, 7 |
| 9 | Owner device QA: device checks 5, 7 to 11 and 13, results recorded on the issue; adjust limits from the measurements. | S | 5, 7 |

Follow-up, not part of this feature: carry the HealthKit error out of `Normalizer` and `SnapshotPipeline` so a lock is reported as such (3.2). It changes the export path and needs its own review.

Changes that touch behaviour already shipped in 1.1.0: the factory extraction in issue 3, the two Health purpose strings, the new consent case with its switches, and the two keys added to `resettableSecretKeys`. Nothing else in this plan changes an export.

Shared files, to keep parallel work from colliding:

- `PulseCommit/Consent/HealthExportConsent.swift`, `PulseCommit/Composition/AppContainer+default.swift`, `PulseCommit/Composition/AppContainer.swift`, `PulseCommit/UI/History/HistoryRowView.swift`, `PulseCommit/Intents/IntentSupport.swift`: issue 3 only.
- `PulseCommit/Composition/AppContainer+Webhook.swift` (`resettableSecretKeys`) and `PulseCommit/Secrets/KeychainSecretsStore.swift`: issue 4 only.
- `PulseCommit/UI/Destinations/DestinationsView.swift` and `project.yml`: issue 5 only; issue 3 adds only the switch case in `DestinationsView.swift` that the compiler requires, and issue 5 rebases on it.
- `mcp/src/config.ts`, `mcp/src/index.ts`, `mcp/src/server.ts`, `mcp/src/tools/context.ts`, `mcp/src/tools/overview.ts`: issue 7 only; issue 6 adds its subcommands in a new file that issue 7 wires in.

---

## 17. Sources

Apple:

- Forums 802375, "NWListener/NWConnection reclaimed by OS when app goes in Suspended State", Apple DTS answer, Sep 2025: https://developer.apple.com/forums/thread/802375
- Forums 840808, "Clarification on NWListener / NWConnection lifecycle across app backgrounding and suspension", Apple DTS answer, Aug 2026: https://developer.apple.com/forums/thread/840808
- Forums 772637, "NWListener in background iOS", Jan 2025: https://developer.apple.com/forums/thread/772637
- Forums 757766, "Detecting Local Network issues with NWListener", Jun 2024 (a poster's report, no Apple answer): https://developer.apple.com/forums/thread/757766
- Forums 688508, "TLS 1.3 with PSK using Network framework", Apple DTS answer, Aug 2021: https://developer.apple.com/forums/thread/688508
- Forums 745186, "Is the code in 'Building a custom peer-to-peer protocol' insecure?", Jan 2024 (a poster's quotation of the sample): https://developer.apple.com/forums/thread/745186
- Forums 750307, "debugging issues with Shared Private Key Bonjour connections", Apr 2024 (poster's code, not an Apple statement): https://developer.apple.com/forums/thread/750307
- TN3179 "Understanding local network privacy": https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy
- `HKError.Code.errorDatabaseInaccessible`: https://developer.apple.com/documentation/healthkit/hkerror/code/errordatabaseinaccessible
- "Protecting user privacy" (HealthKit): https://developer.apple.com/documentation/healthkit/protecting-user-privacy
- `sec_protocol_options_add_pre_shared_key(_:_:_:)`: https://developer.apple.com/documentation/security/sec_protocol_options_add_pre_shared_key(_:_:_:)
- `NWParameters.acceptLocalOnly`: https://developer.apple.com/documentation/network/nwparameters/acceptlocalonly
- `NWListener.serviceRegistrationUpdateHandler`: https://developer.apple.com/documentation/network/nwlistener/serviceregistrationupdatehandler
- `UIApplication.isIdleTimerDisabled`: https://developer.apple.com/documentation/uikit/uiapplication/isidletimerdisabled
- `beginBackgroundTask(expirationHandler:)`: https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask(expirationhandler:)
- "Complying with Encryption Export Regulations" (cited from the review, not read by the author): https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations
- App Review Guidelines: https://developer.apple.com/app-store/review/guidelines/
- iPhoneOS 27.2 SDK headers, read locally: `Security.framework/Headers/CipherSuite.h`, `SecProtocolTypes.h`, `SecProtocolOptions.h`.

Node.js:

- TLS, "Pre-shared keys", `tls.connect` and `tls.createSecureContext` options: https://nodejs.org/api/tls.html

Other:

- BoringSSL `ssl_cipher.cc` (cited from the review, not read by the author): https://raw.githubusercontent.com/google/boringssl/main/ssl/ssl_cipher.cc
- RFCs, named from memory for the offline-guessing argument in 6.3 and not re-read for this spec: RFC 4279, RFC 5489, RFC 7905 (the ChaCha20-Poly1305 suites), RFC 6762 and RFC 6763 (mDNS and DNS-SD).

---

## Appendix A - interop test, 2026-12-13

Environment: one Mac, macOS 27.2.1, loopback interface. Server: a 60-line Swift command-line program using `NWListener` with `NWProtocolTLS.Options`. Client: a 15-line Node script using `tls.connect`. Neither is in the repository; this appendix is the record.

Server options, in order: `sec_protocol_options_add_pre_shared_key` with a 32-byte key and the identity `pc-one`; `sec_protocol_options_append_tls_ciphersuite` with `tls_ciphersuite_t(rawValue:)` for the suite under test; `sec_protocol_options_set_min_tls_protocol_version` and `..._set_max_...` both `.TLSv12`. The server echoes the first bytes it receives with a prefix. Tickets and resumption were left at their defaults; the test says nothing about them.

Client options: `ciphers` set to the OpenSSL name of the suite; `minVersion` and `maxVersion` both `'TLSv1.2'`; `pskCallback` returning the same 32 bytes and the identity; `checkServerIdentity` returning `undefined`.

| # | Server suite | Client | Key / identity | Result |
|---|---|---|---|---|
| 1 | 0x00A8 `TLS_PSK_WITH_AES_128_GCM_SHA256` | Node 22.23.5, OpenSSL 3.5.9, `PSK-AES128-GCM-SHA256` | same / same | TLSv1.2 negotiated, echo received |
| 2 | 0x00A9 `TLS_PSK_WITH_AES_256_GCM_SHA384` | Node 22.23.5, `PSK-AES256-GCM-SHA384` | same / same | TLSv1.2, echo received |
| 3 | 0xCCAC `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` | Node 22.23.5, `ECDHE-PSK-CHACHA20-POLY1305` | same / same | TLSv1.2, echo received; server reports suite `ccac` |
| 4 | 0xCCAC | Node 20.20.2, OpenSSL 3.0.19, same cipher | same / same | TLSv1.2, echo received |
| 5 | 0xC035 `TLS_ECDHE_PSK_WITH_AES_128_CBC_SHA` | Node 22.23.5, `ECDHE-PSK-AES128-CBC-SHA` | same / same | TLSv1.2, echo received |
| 6 | 0xCCAB `TLS_PSK_WITH_CHACHA20_POLY1305_SHA256` | Node 22.23.5, `PSK-CHACHA20-POLY1305` | same / same | handshake failure on both sides (`-9858`) |
| 7 | 0x00A8 | Node 22.23.5 | wrong key / same | client `bad record mac`; server `-9846 bad MAC` |
| 8 | 0x00A8 | Node 22.23.5 | same / unknown identity | client `unknown psk identity`; server `-9864` |
| 9 | 0x00A8, 2 keys added under 2 identities | Node 22.23.5 | second key / second identity | TLSv1.2, echo received |
| 10 | 0x1301, minimum TLS 1.3 | Node 22.23.5, `TLS_AES_128_GCM_SHA256`, minimum TLS 1.3 | same / same | server `-9858 handshake failed`; client reported neither success nor an error within 3 s. Inconclusive: the client was not validated against another TLS 1.3 PSK server (one attempt against `openssl s_server` ended in a connection reset and was not pursued). |

mDNS probe, same Mac: `dns-sd -R` registered a test service of a throwaway type; a Node script sent one PTR question from an ephemeral UDP port to 224.0.0.251:5353 and received 1 response from port 5353 with 1 answer and 3 additional records, containing the registered instance name.

Limits of this appendix: one machine, loopback for TLS, macOS not iOS, one run per row, no packet capture, Node 24 not run, same-host mDNS only.
