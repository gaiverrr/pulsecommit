# In-app session server - live Health data for the MCP server over the local network

Date: 2026-12-13. Status: draft for owner approval, not reviewed yet. Source request: issue #107. Target branch: `integration/mcp-remote`. Spec only: no Swift or TypeScript changes come with this file.

Marking used throughout:

- **[F]** fact - read on 2026-12-13 in this repository (path given), in Apple documentation, in an Apple Developer Forums answer by Apple staff, or in the Node.js documentation. Links are in section 17.
- **[T]** tested on 2026-12-13 on one Mac with the throwaway harness described in Appendix A. A [T] result is about macOS and loopback. It is not a result about an iPhone.
- **[D]** design decision of this spec, with the reason. **[D, owner may override]** marks the ones most likely to be reversed.
- **[I]** inference, not confirmed by code, documentation or a test.
- **[U]** unverified. Each one says what would verify it. Section 15 lists them all.

All example values are synthetic. No real health values, device names, network names or addresses appear here.

---

## 1. Summary

The MCP stdio server in `mcp/` reads an export: a local folder or the GitHub repository. The export is as old as the last export run. This spec adds a "session server" inside the iOS app. While the user keeps the app open on a dedicated screen, the app answers requests from one paired computer on the same network, and the MCP server uses those answers for today and yesterday instead of the export.

Decisions in one place:

1. Foreground only. The listener starts when the user taps Start and stops when the app enters the background. No background mode is added.
2. Discovery: Bonjour service type `_pulsecommit._tcp`. No IP address is ever typed.
3. Transport: TLS 1.2 with a pre-shared key, one cipher suite, `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` (0xCCAC). A Network.framework listener on macOS and a Node 20 and a Node 22 client completed this handshake [T]; that is the direction the design uses, phone as server. The same test on an iPhone is the first implementation issue and gates the rest [U].
4. Pairing: a 20-character one-time code (100 bits) typed once into `pulsecommit-mcp pair`. The code protects one handshake, over which the phone issues a random 32-byte long-term key. A 6-digit code is not used, because TLS-PSK with a low-entropy key can be guessed offline (section 6.3).
5. Protocol: length-prefixed JSON frames, 5 operations, mapped one to one onto `ExportSource`.
6. Same bytes as an export: the phone builds a day with `SnapshotPipeline.run` and `SnapshotFileSetBuilder`, the code path that produces the files for the GitHub sink [F]. It does not go through `Orchestrator.execute`, so no History row is written and the cursor does not move.
7. Consent: the existing versioned export consent, with a new destination identity for the paired computer.
8. On the MCP side the session is an overlay on the configured local or GitHub source, not a replacement. When the phone does not answer, the tool result comes from the export and carries a warning with the age of that export.

---

## 2. Goal and non-goals

### Goal

An agent that talks to `pulsecommit-mcp` on a computer gets Health data that is at most 60 seconds old for the current day, while the user has the phone unlocked with the session screen open on the same network. Everything else about the six tools stays as specified in `docs/specs/2026-11-28-mcp-server.md`.

### Non-goals

- No background workarounds. No audio, location, VoIP or other background mode is added to keep the listener alive, and `beginBackgroundTask` is not used to extend serving (section 4.4).
- No always-on claim. Copy, README and listing never say or imply that the phone answers at any time. The words used are "while this screen is open".
- The Claude and ChatGPT apps on the same phone cannot reach it. A second app in the foreground means Pulse Commit is in the background, which means the listener is stopped [F, section 3.1]. Remote MCP connectors in those apps are also called from the vendor's servers, not from the phone [I].
- Always-on access is the job of the remote Worker in issue #106, which reads the export repository. This spec does not overlap with it and does not change it.
- No connections from outside the local network, no relay, no port forwarding, no account, no server of ours.
- No route coordinates. The phone refuses `routes/*` and `samples/workouts.json`, matching the MCP server's rule [F, `mcp/README.md`].
- No writes. The protocol has no operation that changes anything on the phone or in HealthKit.
- Not a general HealthKit query API. The phone serves whole export files for whole days, nothing else.
- Not in v1: more than one paired computer, a session without a base export source, watchOS, iPad.

---

## 3. Platform constraints and their evidence

### 3.1 The listener cannot outlive the foreground

- Apple DTS (Quinn), forums thread 802375, Sep 2025: "Nowadays iOS will defunct things as soon as the app gets suspended", and "my experience is that it defuncts all network connections and listeners". Recommended: "When your app becomes eligible for suspension, stop any listeners." [F]
- Apple DTS (Quinn), thread 840808, Aug 2026: "The system will defunct stuff immediately on suspending your app." For listeners: "If you do [register with Bonjour], the listener will fail on suspend because the IPC connection to `mDNSResponder` gets defuncted." And: "This behaviour is the current implementation, not part of the API contract." [F]
- Thread 772637, Jan 2025, is weaker evidence than the issue text suggests. DTS says there "AFAIK `NWListener` doesn't have any sort of 15 minutes limit on its background viability"; the listener in that thread stopped because the app itself went to sleep. It supports one point only: the limit is suspension, not being in the background as such. [F]
- Consequence [D]: the server is tied to the foreground. It stops on `didEnterBackground` (the point where the app becomes eligible for suspension) and a new listener is created on return. Because the listener is registered with Bonjour, a restart is a new listener that may get a new port [I], so the MCP side discovers the service again after every failure (section 9.3).
- DTS also says to test this outside Xcode, because the debugger prevents suspension [F, thread 802375]. That is a device-only check (section 13.3).

### 3.2 HealthKit is unreadable while the device is locked

- Apple documents `HKError.Code.errorDatabaseInaccessible`: "The HealthKit data is unavailable because it's protected and the device is locked", and "This error occurs when your app queries for HealthKit data while the device is locked." [F]
- "Protecting user privacy" (HealthKit docs): "the device encrypts the HealthKit store when the user locks the device. As a result, your app may not be able to read data from the store when it runs in the background." [F]
- This repository records a different observation: the comment in `Orchestrator.execute` says locked queries "return empty without an error" [F, `PulseCommit/Orchestrator/Orchestrator.swift`]. Which of the two happens for which query type is [U]; neither was run for this spec.
- Consequence [D]: the session server uses both guards the export uses. It checks `UIApplication.isProtectedDataAvailable` before and after each day build, and it treats `errorDatabaseInaccessible` from any query as a lock. In all three cases the answer is the typed error `device_locked`. A locked read is never answered as an empty day.

### 3.3 Local network privacy

From TN3179 "Understanding local network privacy" [F]:

- "All Bonjour operations require local network access." Registering a service is in that table. "Listening for and accepting incoming TCP connections" is listed as not requiring it. So the listener alone would not prompt; the Bonjour registration does.
- "If your app accesses the local network, add the NSLocalNetworkUsageDescription property to its Info.plist". "If your app's local network usage involves registering or browsing for specific Bonjour services, add a list of service types to the NSBonjourServices property".
- "There's no general API that returns whether the current process has local network access (FB8711182)." For Bonjour the technote's technique is to "check whether your operation is waiting with the `kDNSServiceErr_PolicyDenied` (-65570) error"; its example uses `NWBrowser`.
- "The first time it performs a local network operation, the system presents the local network alert." A background app is denied without an alert.
- "The simulator doesn't support local network privacy. Test your local network privacy behavior on a real device."

Consequences:

- `PulseCommit/Info.plist` has neither key today [F]. Both are added through `project.yml`, which is the source for the plist (section 12.1).
- The alert appears at the first tap on Start, never at launch [D].
- Whether a denied `NWListener` with a Bonjour service reports `.waiting` or `.failed` with -65570 is [U]: the technote shows it for `NWBrowser` only. The screen therefore has a hint that does not depend on detection (section 5.3).

### 3.4 Screen lock while serving

- `UIApplication.isIdleTimerDisabled`: "A Boolean value that controls whether the idle timer is disabled for the app." Apple adds: "You should set this property only if necessary and should be sure to reset it to `false` when the need no longer exists", and "The only apps that should disable the idle timer are mapping apps, games, or programs where the app needs to continue displaying content when user interaction is minimal." [F]
- Without it the phone auto-locks after the user's Auto-Lock interval, the app is suspended and the session ends [I].
- Decision [D, owner may override]: `isIdleTimerDisabled = true` only while the server state is `running` or `pairing` and the session screen is visible, and `false` in every other state. The screen says so in plain words. A session screen that must stay visible fits "continue displaying content when user interaction is minimal" [I].

### 3.5 Background task grace

- `beginBackgroundTask(expirationHandler:)` "requests additional background execution time"; apps "have a finite amount of time", readable from `backgroundTimeRemaining`. The documentation gives no number, and "If you don't call endBackgroundTask(_:) for each task before time expires, the system kills the app." [F]
- Decision [D]: on `didEnterBackground` the app begins one background task for shutdown only: finish writing the response that is already being sent or replace it with a `server_stopping` error frame, cancel the connection and the listener, end the task. Target: under 2 seconds [I, to be measured]. The expiration handler cancels everything and ends the task. No request that arrives after `didEnterBackground` is served.

---

## 4. Phone side: lifecycle

### 4.1 States

| State | Listener | Idle timer | Enter when |
|---|---|---|---|
| `unpaired` | off | system default | no pairing in Keychain |
| `pairing` | on, pairing key only | disabled (the code must stay readable for up to 300 s) | user taps Pair a computer; ends on success, cancel, 5 failed handshakes or after 300 s |
| `stopped` | off | system default | paired, user has not started or has tapped Stop |
| `starting` | being created | system default | user taps Start, or the app returns to the foreground with auto-restart pending |
| `running` | on, long-term key | disabled | listener reports `.ready` |
| `stopped_background` | off | system default | app entered the background while `running` |
| `blocked` | off | system default | a precondition failed: consent, Wi-Fi, local network permission, protected data, Health access |

### 4.2 Preconditions checked on Start, in this order

1. A pairing exists.
2. Export consent for the session identity covers the enabled categories (section 8).
3. `isProtectedDataAvailable` is true.
4. A Wi-Fi or wired interface is up (`NWPathMonitor`). Cellular alone is not enough; the listener prohibits cellular interfaces [D].
5. The listener and its Bonjour registration reach `.ready` within 5 s.

### 4.3 Foreground and background

- `willResignActive` (Control Center, app switcher, an incoming call): keep serving. The app is not yet eligible for suspension [I].
- `didEnterBackground`: stop as in 3.5 and move to `stopped_background`.
- `willEnterForeground`: if the previous state was `running` and all preconditions still hold, start again without a tap [D, owner may override]. The screen shows when it was restarted. Reason: a user who switches to another app for 10 seconds expects the session to still be there; the consent already covers it.
- `protectedDataWillBecomeUnavailable`: stop immediately, same as background.
- App termination: nothing persists except the pairing and the consent record. The server is `stopped` on the next launch; it never starts by itself at launch [D].

### 4.4 What is deliberately not done

No `UIBackgroundModes` entry, no silent audio, no location session, no `BGTaskScheduler` job, no use of the existing `com.apple.developer.healthkit.background-delivery` entitlement for this feature, no push-to-wake. Guideline 2.5.4: "Multitasking apps may only use background services for their intended purposes" [F].

---

## 5. User flow

### 5.1 Where it lives

A new row on the Destinations tab, below Webhook: **Computer on this network** with the sub-label `live session - MCP`. It is not an export destination: it is not offered in Shortcuts, `DestinationOption` gets no new case, and `both` and `allEnabled` never include it [D].

### 5.2 First run

1. The screen explains in 3 lines what this is, then: "Works only while this screen is open and the iPhone is unlocked. The Claude and ChatGPT apps on this iPhone cannot use it."
2. **Pair a computer** shows the code as 4 groups of 5 characters in SF Mono, a 5:00 countdown, a Copy button, and one instruction line: `$ pulsecommit-mcp pair`.
3. The user types or pastes the code on the computer. On success the phone shows "Paired" with the first 4 characters of the pairing id, for example `pairing 3f9a`, and asks for consent (section 8).
4. **Start session**. The first start triggers the iOS local network alert.

### 5.3 State copy

All strings pass the forbidden-word list. Numbers and technical values use SF Mono.

| State | Shown |
|---|---|
| `running` | Pulsing status dot. "Serving on this network." `requests 12 - last 14:02:31`. "The screen stays on while the session is running." Stop button. |
| `starting` for more than 5 s | "Still starting. If iOS asked about the local network and you chose Don't Allow, turn it on in Settings > Privacy & Security > Local Network > Pulse Commit." Open Settings button. |
| `blocked`, permission denied detected | The same hint, shown at once. |
| `running`, no request for 30 s after start | Small hint: "No request yet. On the computer, run `pulsecommit-mcp --check`. Both devices must be on the same network." |
| `stopped_background`, after return without auto-restart | "Stopped at 14:05 because the app left the foreground. iOS closes the connection when an app is not on screen." Start button. |
| restarted after return | "Restarted at 14:06 after the app was in the background for 40 s." |
| stopped by lock | "Stopped at 14:05 because the iPhone was locked. Health data cannot be read while it is locked." |
| `blocked`, no Wi-Fi | "No Wi-Fi network. The session needs the iPhone and the computer on the same network." |
| `blocked`, consent missing | The consent sheet. |
| request refused, Health unreadable | "Health data could not be read. Check Settings > Privacy & Security > Health > Pulse Commit." |
| too many failed connections | "10 connection attempts with a wrong key in 60 s. Paused for 60 s." |

The screen also has **Unpair**, which deletes the key and the consent record and stops the server.

A locked phone shows nothing of this, so the lock message is only seen after unlocking. The computer usually cannot tell a lock from a backgrounded app: in both cases the listener is gone and the fallback warning (section 10.3) says the phone was not found. It can name the lock only when a request was in flight at that moment.

---

## 6. Discovery, pairing and key storage

### 6.1 Discovery

- Service type `_pulsecommit._tcp`, domain `local.`, port assigned by the system [D].
- Instance name: `Pulse Commit` followed by a space and 4 hexadecimal characters chosen at random at install time, for example `Pulse Commit 3f9a` [D]. It is set explicitly so that the advertised name never depends on the device name. What `NWListener.Service` advertises when the name is nil was not checked [U], and the spec does not rely on it.
- TXT record: `v=1` (protocol version) and `m=run` or `m=pair` (mode). Nothing else: no app version, no pairing id, no category list [D].
- The service is advertised only in `pairing` and `running`.
- MCP side: one-shot DNS-SD query written on `node:dgram`, no new runtime dependency, keeping the two-dependency rule of the MCP spec [D]. It sends a PTR question for `_pulsecommit._tcp.local` to 224.0.0.251:5353 from an ephemeral port at 0 ms and 500 ms and collects PTR, SRV, TXT, A and AAAA records for 1500 ms. One probe of this shape got a reply with 1 answer and 3 additional records from the macOS responder [T]. Behaviour on Linux and Windows, with several network interfaces, and with VPN software is [U].
- On macOS 15 and later the multicast query and the LAN connection are local network operations of the process that launched the MCP server, so the MCP client application or the terminal may show the macOS Local Network alert [I, from TN3179 "macOS considerations"; not tested] [U]. The README says so.
- If several instances answer, the MCP side tries each address with its key; only the paired phone completes the handshake.

### 6.2 Pairing

1. Phone: generates a code of 20 characters from the 32-character Crockford base32 alphabet with the system CSPRNG: 100 bits. Shown as `XXXXX-XXXXX-XXXXX-XXXXX`. Valid for 300 s, for one successful handshake, and cancelled after 5 failed handshakes.
2. Phone: derives `pairing_key = HKDF-SHA256(ikm = code bytes without hyphens, upper case; salt = "pulsecommit-session-pair-v1"; info = empty; 32 bytes)` and starts the listener with that single key under the identity `pc-pair`, TXT `m=pair`.
3. Computer: the user runs `pulsecommit-mcp pair` in a terminal. The command needs a TTY and reads the code from a prompt with echo off, never from an argument or an environment variable, so the code does not land in shell history [D]. It discovers the service, derives the same key and connects.
4. Over that connection the computer sends `pair` and the phone answers with a new `pairing_id` (16 random bytes, hex) and a new `key` (32 random bytes, base64). Both sides store them. The phone leaves `pairing`.
5. Later connections use the identity `pc-<pairing_id>` and the long-term key. The pairing code is never used again and is not stored on either side.

The phone screen offers Copy for the code. With the same Apple Account on both devices, Universal Clipboard may carry it to a Mac; that convenience is [U] and nothing depends on it.

### 6.3 Why the code is 20 characters

A TLS-PSK handshake lets an attacker test guesses of the key offline. With a plain PSK suite a passive listener on the network can do it from a recorded handshake; with an ECDHE-PSK suite an attacker who answers in place of the phone can do it from the client's Finished message [I, from the security considerations of RFC 4279 and RFC 5489]. The Node documentation says the same in general terms: "Deriving a shared secret from a password or other low-entropy sources is not secure." [F]

- 6 digits: 10^6 candidates, about 20 bits. Guessable in under a second. Rejected.
- 20 base32 characters: 2^100, about 1.27 x 10^30 candidates. Not guessable offline.
- The long-term key has 256 bits.

A password-authenticated key exchange (SPAKE2 or similar) would allow a 6-digit code. Neither CryptoKit nor Node's `crypto` is known to ship one [U], and writing one is outside what this project should own [D].

### 6.4 Key storage

- Phone: Keychain through `KeychainSecretsStore`, keys `session.pairing_id` and `session.key`. That store uses `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` [F], so the key does not migrate to another device [I, from the attribute's name and Apple's description of the ThisDeviceOnly classes; not re-read for this spec]. The install-time name suffix lives in UserDefaults; it is not a secret.
- Computer: one file, `session.json`, in `$XDG_CONFIG_HOME/pulsecommit-mcp/` (default `~/.config/pulsecommit-mcp/`; `%APPDATA%\pulsecommit-mcp\` on Windows), directory mode 0700, file mode 0600 [D]. Contents: `version`, `pairing_id`, `key`, `instance` (the Bonjour instance name), `paired_at`. `PULSECOMMIT_SESSION_FILE` overrides the path. The server refuses a file whose mode allows group or other access on POSIX systems.
- This amends section 2.9 of the MCP spec, which says the server persists nothing and takes secrets from the environment only [F]. The amendment [D]: the `pair` subcommand writes this one file; the serving process never writes to disk; the key is never a tool argument, a flag or a log line. Reason for a file over an environment variable: the key is issued by the phone during pairing, and a stdio server has no way to hand a value back into its client's configuration.
- Unpair on the phone deletes both Keychain items. `pulsecommit-mcp unpair` deletes the file. Either side alone is enough to end access: the other side's key no longer matches anything.

---

## 7. Transport security decision

### 7.1 Decision

TLS 1.2, minimum and maximum both pinned to 1.2, exactly one cipher suite: `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` (0xCCAC, OpenSSL name `ECDHE-PSK-CHACHA20-POLY1305`). The phone is the TLS server, the MCP server the client. No certificates. Both sides are authenticated by the key. Plain TCP is never accepted: the listener has no non-TLS mode.

### 7.2 Evidence

Apple side:

- `sec_protocol_options_add_pre_shared_key(_:_:_:)`: "Add a pre-shared key (PSK) and its identity to the options." iOS 12.0+ [F].
- Apple DTS (Matt Eaton), thread 688508, Aug 2021: "Last I knew, using pre-shared keys for TLS was not supported on iOS or macOS for TLS 1.3, only TLS 1.2 (r. 53459020)." [F] The statement is 5 years old and hedged. In the test, a TLS 1.3-only PSK configuration failed with `-9858 handshake failed` on the Apple side [T], but the Node client used for that row was not validated against another TLS 1.3 PSK server, so the row is inconclusive. The design does not depend on TLS 1.3.
- Apple's sample "Building a custom peer-to-peer protocol" is reported to use `TLS_PSK_WITH_AES_128_GCM_SHA256` pinned to TLS 1.2. That is second-hand, from code quoted in thread 750307; the sample source was not read for this spec [U].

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

Also [T]: a wrong key fails on both sides (`bad record mac`, `-9846`); an unknown identity fails (`unknown psk identity`, `-9864`); a listener holding 2 keys under 2 identities accepts the second one, which is what pairing mode and a later multi-computer version need.

What the test does not show:

- Anything about iOS. Same framework, different platform. The first implementation issue repeats the 0xCCAC row with the listener on an iPhone and Node 20 and 22 on a Mac over Wi-Fi [U].
- That 0xCCAC is a supported configuration. The iPhoneOS 27.2 SDK names the value: `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256 = 0xCCAC` in `Security.framework/Headers/CipherSuite.h` [F]. The `tls_ciphersuite_t` enum in `SecProtocolTypes.h`, the type `sec_protocol_options_append_tls_ciphersuite` takes, has no PSK case at all [F], so the test built it from the raw value, as it did for 0x00A8. A constant in a header is not a promise that the TLS stack negotiates it on iOS [U].

### 7.3 Why this suite

- 0xCCAC has forward secrecy: a key copied later from `session.json` does not decrypt recorded sessions. 0x00A8 and 0x00A9, the suites with Apple sample precedent, do not have it.
- One suite, one version: no negotiation to downgrade.
- AEAD, no CBC, no SHA-1.

### 7.4 Fallbacks, in order, if the iPhone test rejects 0xCCAC

1. `TLS_PSK_WITH_AES_128_GCM_SHA256` (0x00A8) with the same 256-bit random key. Still encrypted and mutually authenticated. Residual risk, stated in the README: someone who records the Wi-Fi traffic and later obtains the key file can read the recorded sessions. Owner decision required before shipping this (section 14, question 2).
2. TLS 1.3 with a self-signed P-256 certificate created on the phone and pinned by SHA-256 of its public key during pairing, plus the pairing key as an application-level proof from the client. This keeps OS TLS and gains TLS 1.3, but the phone must build an X.509 certificate. No public iOS API for creating a certificate is known [U]; it would mean hand-written DER or Apple's `swift-certificates` package, which the no-third-party-SDK rule in `AGENTS.md` currently excludes. Size: about 3 more days [I].
3. An application-layer AEAD over plain TCP (X25519, HKDF, ChaCha20-Poly1305, all present in CryptoKit and Node `crypto`). Rejected unless 1 and 2 both fail: it is a protocol of our own, with no interop evidence and no review.

### 7.5 Export compliance

`ITSAppUsesNonExemptEncryption` is `false` today [F, `PulseCommit/Info.plist`]. The decision uses only the TLS implementation of the operating system, as HTTPS does. Whether the answer stays `false` is the owner's call against the App Store Connect export compliance questions [U]. Fallback 3 would need that question asked again.

---

## 8. Consent

The versioned export consent model is reused [F, `PulseCommit/Consent/HealthExportConsent.swift`].

- New `HealthExportDestinationKind.session` and identity `.session(pairingID: String)`. `displayName`: `paired computer 3f9a` (first 4 characters of the pairing id).
- The scope is the identity, the sorted enabled category ids and the disclosure version, as for the other kinds. A new pairing or a changed category set requires consent again. Unpair, Reset all data and `HealthExportConsentStore.reset()` clear it.
- The server rechecks consent before it sends each response, the same rule as `authorizePayload` in the webhook sink. A category switched on mid-session blocks the next response with `consent_required` and moves the screen to `blocked`.
- Disclosure text (passes the forbidden-word list). It names the AI hop because guideline 5.1.2(i) requires that an app "clearly disclose where personal data will be shared with third parties, including with third-party AI, and obtain explicit permission before doing so" [F]:

  > Allow live Health data for the paired computer?
  >
  > While the session screen is open, Pulse Commit will answer requests from **paired computer 3f9a** on your local network, over an encrypted connection, with the Health categories you selected.
  >
  > A request can read today and yesterday: summary.json, summary.md, raw samples and workout times. Routes are not sent.
  >
  > The MCP server on that computer passes the answers to the AI client you connected it to. That client and its AI provider can read, keep and share what they receive. Pulse Commit cannot delete data after it is sent.
  >
  > Stop the session or unpair the computer to end access.

- `NSHealthShareUsageDescription` and `NSHealthUpdateUsageDescription` name the three current destinations [F, `project.yml`]. Both get "or a computer you pair on your local network".

---

## 9. Protocol

### 9.1 Framing

- After the TLS handshake each side sends frames: a 4-byte unsigned big-endian length, then that many bytes of UTF-8 JSON, one object per frame.
- The client sends one request and waits for its response. No pipelining, no server push. One connection at a time.
- Request: `{ "v": 1, "id": 7, "op": "file", ... }`. `id` is a client counter echoed in the response.
- Response: `{ "id": 7, "ok": true, ... }` or `{ "id": 7, "ok": false, "error": { "code": "device_locked", "message": "...", "retry_after_ms": 0 } }`.
- An unknown `v` gets `unsupported_version` and the connection stays open. A frame that is too long, not UTF-8, not a JSON object, or has unknown keys closes the connection.
- Dates are `YYYY-MM-DD` in the phone's current time zone, the same day keys the export uses (`DateBucketing.dayKey`) [F].

### 9.2 Operations

| `op` | Request fields | Success fields |
|---|---|---|
| `pair` | none (pairing key only) | `pairing_id`, `key` |
| `hello` | none | `protocol` 1, `app_version`, `schema_version`, `timezone`, `days` (array, newest last), `now` |
| `list` | `date` | `files`: array of `{ "path", "bytes" }` for the served paths of that day, `generated_at` |
| `file` | `date`, `path` | `text` (the file content), `generated_at` |
| `workout_times` | `date`, `id`, `type` | `start_date`, and `end_date`, `duration_seconds` when present |

Served paths, checked against a fixed pattern on the phone before anything is read [D]:

- `summary.json`, `summary.md`
- `samples/<category>.json` where the category matches `^[a-z0-9_]+$`, is enabled and consented, and is not `workouts`

Everything else is `not_served`: `routes/*`, `workouts/*` as files, `samples/workouts.json`, any path with `..` or a second slash.

`workout_times` returns 3 fields picked on the phone from the workout file of that day, with the same validation as `pickWorkoutTimes` in `mcp/src/sources/source.ts` [F]. The full workout file never leaves the phone through this protocol [D]. The MCP server asks for it only when a workout in `summary.json` has no start time, which current app versions always write, so on a live phone the request is expected to be rare [I].

Error codes: `consent_required`, `device_locked`, `health_unreadable`, `limited_history`, `day_out_of_window`, `not_found`, `not_served`, `too_large`, `rate_limited`, `busy`, `server_stopping`, `unsupported_version`, `bad_request`.

### 9.3 `ExportSource` mapping

`mcp/src/sources/source.ts` defines the interface [F]. A new `SessionSource` implements it with `kind: 'session'` and `openWorld: false` (it talks to one device the user owns). The `kind` union gains `'session'`.

| `ExportSource` member | Phone request | Notes |
|---|---|---|
| `describe()` | `hello` | Returns `phone session, pairing 3f9a, 2 days`. No address, no instance name. |
| `listDays()` | `hello` | The `days` array. Cached for 60 s. |
| `readJson(date, 'summary.json')` | `file` with `path: "summary.json"` | `JSON.parse` on the computer; `not_found` maps to `{ kind: 'missing' }`, a parse failure to `{ kind: 'invalid' }`. |
| `readText(date, 'summary.md')` | `file` with `path: "summary.md"` | `not_found` maps to `undefined`. |
| `listSampleCategories(date)` | `list` | Category names from the `samples/*.json` paths. |
| `readSamples(date, category)` | `file` with `path: "samples/<category>.json"` | Same mapping as `readJson`. |
| `readWorkoutTimes(date, id, type)` | `workout_times` | Maps to `WorkoutTimesRead`. |

The tools call `readJson` for every listed day with a concurrency of 6 (`LOAD_CONCURRENCY`) [F, `mcp/src/export.ts`]. `SessionSource` queues those calls onto its single connection. It reconnects through discovery after any connection failure, because the port can change (3.1).

`SessionSource` lives in `mcp/src/sources/session/` and is imported only from `mcp/src/index.ts`, where sources are created [F]. It uses `node:tls` and `node:dgram`, so it must stay out of anything the Worker package in issue #106 bundles from `mcp/src` [D].

### 9.4 Building a day on the phone, and what "equal to the GitHub export" means

A new app component, `SessionDayProvider`, answers `list`, `file` and `workout_times`. For a date it:

1. Checks consent, `isProtectedDataAvailable`, and that the date is in the window.
2. Runs the history coverage validator that exports run (`historyValidator` in `AppContainer+default.swift`) [F]. A failure is `limited_history`: no partial answer, the same stop rule exports apply.
3. Calls `SnapshotPipeline.run(from: start of day, to: start of next day or now for today, enabledCategoryIds:)` without a verbosity argument, so `summary.md` is built with `.standard`. This is the call `Orchestrator.execute` makes in production: it passes no verbosity, and its `pipelineDaysOverride` hook is not set by `AppContainer` [F]. The Telegram verbosity preference goes into `TelegramCredentials` and affects the Telegram message only, not these files [F, `AppContainer+default.swift`]. The provider gets the pipeline from the same factory, so registry, time zone, device name and app version match [D]. For today the window is the one `ExportWindowResolver` produces for `todayLive`; for a past day it is the one `lastDayOnly` and `range` produce [F].
4. Applies the orchestrator's unreadable-day rule: if every enabled category is in `unavailableCategories`, the answer is `health_unreadable`, not an empty day [F for the rule in `Orchestrator.execute`].
5. Checks `isProtectedDataAvailable` again, then serves from `SnapshotPipelineDay.files`, the same `[FileEntry]` the GitHub sink receives [F]. `SnapshotFileSetBuilder` puts `summary.json`, `summary.md`, the `samples/*.json` files and the output of `WorkoutFilesSerializer` in that array, each path prefixed with the day key (`2026-12-13/summary.json`) [F]. The provider strips that prefix, then applies the allow-list of 9.2; workout and route entries stay in memory and are read only for `workout_times`.

It does not call `Orchestrator.execute`: that needs sinks, writes a History entry and advances the cursor [F]. It does not take `ExportRunGate`: a day build writes nothing, so it cannot race an export for the branch or the cursor [I]. Session requests do not appear in History; the screen's request counter is in memory only [D].

Definition of equal [D]: for the same calendar day, built by the same app version with the same enabled categories, time zone and HealthKit contents, each served file has the same bytes as the file of the same path in the GitHub export, except:

- `generated_at` in `summary.json`, and any text in `summary.md` derived from the build time;
- for a day that was still in progress at either build, everything, because the data differs.

A test asserts this with a fixed clock (section 13.1). If HealthKit gained data between the export and the request, for example a Watch that synced later, the session answer is newer and differs; that is the purpose of the feature.

Caching on the phone [D]: one build at a time; a second request for the same date waits for the first. Today's files are reused for 60 s. A completed day's files are reused until the server stops. Nothing is written to disk.

### 9.5 The live window

`hello.days` lists the days the phone serves: today and yesterday, 2 days [D, owner may override]. Reasons:

- Every listed day costs one pipeline run on the phone the first time it is read, and `get_overview`, `get_daily_metrics` and `list_workouts` load every listed day in their range [F, `mcp/src/tools/*.ts`]. The duration of one run was not measured [U].
- Yesterday is included because Watch data often arrives after the nightly export [I].
- Older days come from the export, where they already are.

A setting can raise it later; the protocol caps it at 7 days.

---

## 10. MCP server behaviour

### 10.1 Configuration

- The rule "exactly one of `PULSECOMMIT_PATH` and `PULSECOMMIT_GITHUB_REPO`" stays [F, `mcp/src/config.ts`]. The session is an addition on top of that base source, switched on with `PULSECOMMIT_SESSION=on` or `--session` when a pairing file exists [D]. `on` without a pairing file is a startup error with the one-line fix `Run pulsecommit-mcp pair.`
- New subcommands: `pair`, `unpair`. `--check` also reports whether the phone answered and in how many milliseconds.
- `HELP_TEXT` and `mcp/README.md` change: "The session source talks only to the paired phone on the local network."

### 10.2 Overlay and precedence

`OverlaySource` wraps the base source and a `SessionSource`:

- `listDays()`: the union of the base days and the phone's days. If the phone is unreachable, the base days only.
- A read for a date in the phone's window goes to the phone. If the phone answers, that answer is used even when the export has the same day: it is newer or equal.
- A read for any other date goes to the base source and behaves exactly as today.
- `get_overview` keeps `source` as the base kind and adds `live`: `{ "reachable": true, "days": ["2026-12-12", "2026-12-13"], "as_of": "2026-12-13T14:02:31+01:00" }` or `{ "reachable": false, "reason": "not_found" }`.

### 10.3 Fallback when the phone is unreachable

Timeouts [D]: discovery 1500 ms, TCP and TLS connect 2000 ms, one request 20,000 ms. After a failure the phone is not tried again for 15 s, so one tool call waits at most about 3.5 s for discovery and connect once, not once per day.

When a read that would have gone to the phone falls back to the base source:

- The tool result is built from the export, and its existing `warnings` array gets one line per tool call:
  `Phone not reachable (not found on the network). 2026-12-13 comes from the export written at 2026-12-13 07:30 +01:00, 6 h 32 min ago.`
  The time is `generated_at` from that day's `summary.json` [F: the field exists and `partial` is already derived from it in `mcp/src/export.ts`]. The age is computed at call time.
- The reason in parentheses is one of: `not found on the network` (the usual one for a locked or backgrounded phone, because the listener stops in both cases), `connection refused`, `wrong key - pair again`, `iPhone locked` (only when the lock hit a request in flight), `consent needed in the app`, `Health data unreadable`, `limited Health history`, `busy`, `timed out after 20 s`.
- If the export has no folder for that day, the tool returns the existing `day_not_found` error, and the hint gains: `The phone was not reachable. Open Pulse Commit > Destinations > Computer on this network and start the session, or export the day.`
- The fallback never invents data and never returns a mix of live and exported files for one day: after the first fallback for a date within one tool call, the rest of that date's reads in the call use the export too [D].

### 10.4 Logging and privacy on the computer

Unchanged rules from MCP spec 2.9: stderr only; tool names, durations, counts and error codes; no metric values, no file contents, no key, no pairing code, no address of the phone.

---

## 11. Rate and size limits

All [D]; the numbers are starting values to be confirmed by measurement on a device.

| Limit | Value | On breach |
|---|---|---|
| Paired computers | 1 | pairing again replaces the old key |
| Open connections | 1 | a second connection is closed after the handshake with `busy` |
| Requests in flight | 1 | the client queues |
| Request frame | 4,096 bytes | connection closed |
| Response frame | 16,777,216 bytes (16 MiB) | `too_large` |
| Requests | 120 per rolling 60 s | `rate_limited` with `retry_after_ms` |
| Day builds | 1 at a time; today reused for 60 s | later requests wait or reuse |
| Live window | 2 days, protocol maximum 7 | `day_out_of_window` |
| Idle connection | closed by the phone after 120 s | client reconnects on next use |
| Failed handshakes, running | 10 in 60 s | listener paused for 60 s, shown on screen |
| Failed handshakes, pairing | 5 | code cancelled |
| Pairing code lifetime | 300 s, 1 use | code cancelled |
| Listener start | 5 s to `.ready` | `blocked` with the permission hint |
| Shutdown on background | target under 2 s | expiration handler cancels |
| Client discovery / connect / request | 1,500 ms / 2,000 ms / 20,000 ms | fallback (10.3) |
| Client retry after failure | 15 s | fallback without waiting |

The size of one day's largest sample file was not measured for this spec [U]. If a real day exceeds 16 MiB, `get_samples` for that category falls back to the export with the reason `too large`; chunked responses would be a protocol version 2 change.

---

## 12. Privacy copy and metadata changes

These change in the release that ships the feature, not before, as with the webhook copy.

### 12.1 The "hosts the app contacts" statements

The session server adds no outbound host. The app does not connect to the computer; the computer connects to the app. What is new is an inbound listener and a Bonjour advertisement, both only while the session is running. Wording to add wherever the host list appears:

> While you run the session server, the app also accepts connections from the one computer you paired, on your local network, and announces itself there as `_pulsecommit._tcp`. It contacts no additional host.

Places [F for each current statement]:

- `docs/legal/privacy-policy.md`: "Where your data goes" gets a paragraph for the session (what is served, to whom, that the AI client behind the MCP server receives it, that it works only while the screen is open); the "Only to destinations you set up yourself" list and "The full list of outbound hosts" get the sentence above, and "No other host is contacted" stays true as written; "How to revoke" gets Unpair; "How to delete data" gets "ask the operator of the AI client"; "Third-party services" gets the paired computer and its AI client. Update the "Last updated" date.
- `PulseCommit/UI/Settings/PrivacyView.swift`: the sentence "It connects only to api.github.com, github.com (sign-in), api.telegram.org, and the HTTPS webhook URL you enter" gets the session sentence.
- `docs/store/listing.md` line 68, "The app contacts ...": same addition. The description gets one factual paragraph about the session with the words "while the app is open on this screen". App Privacy stays "Data Not Collected": the developer receives nothing [I].
- `README.md`, `CONTRIBUTING.md` ("Privacy is load-bearing") and `AGENTS.md` (the allowed-hosts line): add the inbound exception by name, so a reviewer of a later change does not read the listener as a violation.
- `mcp/README.md`: "Which source", "Privacy" (the pairing file, the local network use, the macOS alert), and the "Set exactly one of" sentence. `HELP_TEXT` in `mcp/src/config.ts`.
- `HealthExportDisclosure`: the new case from section 8.
- `project.yml`: `NSLocalNetworkUsageDescription`, `NSBonjourServices` = [`_pulsecommit._tcp`], and the two Health purpose strings. Proposed local network string: "Pulse Commit uses the local network only while you run the session server, to answer the computer you paired with the Health data you selected."
- Tests that pin this copy: `PulseCommitTests/LegalDocsTests.swift`, `PulseCommitTests/StoreListingTests.swift`, `ToneAuditTests`.
- The site repository (`privacy/index.html`, the landing copy and its page test) follows the app repository, as for the webhook.

### 12.2 App Review notes

`docs/operations/app-review-notes.md` is not in this repository on this branch [F]; the notes are kept outside it. The session adds these points to them:

1. What it is, in 2 sentences, and that it runs only in the foreground with no background mode.
2. Why the local network alert appears and when (first tap on Start).
3. How to test: a computer on the same Wi-Fi with Node 20, 3 commands (`pair`, `--check`, and one tool call), plus a screen recording of the full flow for reviewers without a second machine.
4. That no Health data goes to the developer and that the consent sheet names the paired computer and the AI client behind it.
5. That the idle timer is disabled only while the session is running.

### 12.3 App Review risks

| Guideline | Risk | Mitigation |
|---|---|---|
| 5.1.2(i) data sharing, third-party AI [F] | Health data reaches an AI client through the user's computer | Consent text names it; consent per pairing and category set; recheck before each response |
| 5.1.3(i) health data [F] | Use limited to health management, with permission | No advertising or mining use exists; user-initiated; disclosed categories |
| 5.1.3(ii) [F] | "may not store personal health information in iCloud" | Nothing is stored; the key is `ThisDeviceOnly` |
| 5.1.1 purpose strings [F] | Vague local network string | The string names the one use and when |
| 2.5.4 background services [F] | Suspicion of background serving | No background mode added; stated in notes and on screen |
| 2.3.1(a) [F] | "new features ... must be described with specificity ... and accessible for review" | Notes point 3; reviewers may not have a computer with Node on the same network, so approval may depend on the recording [U] |
| Idle timer (documentation guidance, not a guideline) | Screen kept on | Only while running, reset on stop, stated on screen |

No guideline was found that forbids a foreground listener on the local network [I]. That is absence of evidence from one reading of the guidelines page, not a statement by Apple.

---

## 13. Test plan

### 13.1 Unit tests (run in CI)

HealthCore or app unit tests, test-first:

- Frame codec: round trip; a length over the limit, invalid UTF-8, a non-object and unknown keys close the connection; a split frame across 2 reads is reassembled.
- Pairing code: alphabet, 20 characters, hyphen and case handling, HKDF output against a fixed vector shared with the TypeScript test.
- Path allow-list: `summary.json`, `summary.md`, `samples/steps.json` served; `routes/x.gpx`, `workouts/x.json`, `samples/workouts.json`, `../x`, `samples/a/b.json` refused.
- `SessionDayProvider` with a stub registry and fixed clock: files equal the `SnapshotPipeline` output for the same inputs; and equal the files a stub GitHub sink received from `Orchestrator` for the same day, byte for byte except `generated_at` (the definition in 9.4).
- No History entry and no cursor change after any number of requests.
- Guards: no consent -> `consent_required`; consent revoked between build and send -> `consent_required`; protected data unavailable before or after the build -> `device_locked`; a query throwing `errorDatabaseInaccessible` -> `device_locked`; all categories unavailable -> `health_unreadable`; coverage failure -> `limited_history`; date outside the window -> `day_out_of_window`.
- Cache: 2 concurrent requests for one date cause 1 build; today is rebuilt after 60 s of fake time; a completed day is not.
- Rate limiter: request 121 within 60 s is refused with a positive `retry_after_ms`.
- Consent: `.session` identity encodes and decodes; a different pairing id or category set is not covered; Reset clears it.
- State machine: every transition in 4.1, including background while `running`, return with and without preconditions, and lock.
- Tone: the new strings pass `scripts/verify-tone.sh` and `ToneAuditTests`.

`mcp/` (vitest), against a fake phone written with `tls.createServer` and `pskCallback`:

- TLS options: TLS 1.2 only, the one suite, connection fails with a wrong key and with an unknown identity.
- `SessionSource`: each `ExportSource` method sends the request in 9.3 and maps each error code.
- Queueing: 6 concurrent `readJson` calls produce 6 sequential requests on 1 connection.
- `OverlaySource`: union of days; live precedence; fallback warning text with the age computed from a fixed clock; one warning per tool call; no mixing of live and exported files for one date; 15 s negative cache.
- Timeouts: a phone that accepts and never answers leads to the fallback after 20,000 ms of fake time.
- mDNS parser: fixtures for a PTR, SRV, TXT, A and AAAA response, compressed names, a truncated packet, a response for another service type.
- `pair`: refuses without a TTY; writes the file with mode 0600; never prints the key. The server refuses a file with mode 0644.
- Privacy test: no log line contains the key, the code or an address.
- A check that nothing under `mcp/src/sources/session/` is imported by `mcp/src/server.ts` or the tools.

### 13.2 Simulator

- `NWListener` with the TLS-PSK options on loopback inside the app test bundle, with an `NWConnection` client: handshake, one `hello`, one `file`. Whether the iOS simulator accepts 0xCCAC is itself unknown until run [U].
- The Node client from `mcp/` against the app running in the simulator on the same Mac: `pair`, `--check`, `get_day` for today with synthetic simulator Health data.
- Render tests of each screen state in 5.3 at 375 pt.
- Not testable here: local network privacy ("The simulator doesn't support local network privacy" [F]), suspension timing, lock behaviour.

### 13.3 Device only

Each is run on an iPhone outside Xcode, since the debugger prevents suspension [F]:

1. 0xCCAC handshake between the iPhone listener and Node 20 and Node 22 on a Mac over Wi-Fi. This is the gate for the transport decision.
2. Bonjour: the service appears within 1.5 s of Start and disappears on Stop; the advertised instance name is the explicit one.
3. Local network alert: appears on first Start; with Don't Allow, which listener state and error the app sees, and that the hint is shown; after allowing in Settings, Start works without reinstall.
4. Background: Home gesture while serving -> the computer sees the connection end, the tool call falls back with a warning; time from gesture to listener stop; return to the app -> restart, new port, next tool call is live again.
5. Short interruptions: Control Center and the app switcher without leaving -> still serving.
6. Lock while serving: what the client sees; what a request in flight returns (`device_locked`, a closed connection, or an empty result - this settles the conflict in 3.2); state after unlock.
7. Idle timer: the screen stays on for 10 minutes while `running`; auto-lock returns after Stop and after leaving the screen.
8. Duration of one day build for today and for yesterday with the owner's category set, and the size of the largest response.
9. `summary.json` for yesterday from the session compared with yesterday's GitHub export from the same app build: equal except the fields named in 9.4, or the differences explained by later Watch sync.
10. Wi-Fi off, and iPhone on cellular only: Start is blocked with the Wi-Fi message.
11. Personal Hotspot from the iPhone to the Mac, and a guest network with client isolation: works or fails with a readable warning.
12. macOS: whether the MCP client application shows the Local Network alert when `pulsecommit-mcp` first sends the query, and what happens when it is denied.
13. End to end with one MCP client: `get_day` for today with the phone open, then with the phone locked.

---

## 14. Open questions for the owner

1. Pairing code length. 20 characters typed once per computer is the price of using OS TLS without a PAKE (6.3). Accept, or ask for a design with a 6-digit code and a hand-written or third-party PAKE?
2. If the iPhone rejects 0xCCAC: ship 0x00A8 without forward secrecy and say so in the README, or take the certificate route at about 3 more days (7.4)?
3. Live window: 2 days (today and yesterday), or more, up to 7, at the cost of one pipeline run per listed day on the first read (9.5)?
4. Auto-restart when the app returns to the foreground: yes as specified, or require a tap every time?
5. Keeping the screen on while the session runs: yes as specified, or leave Auto-Lock alone and accept that the session ends after the Auto-Lock interval?
6. Session without a base export source (no folder, no repository): out of v1 as specified, or allowed, with errors instead of fallback when the phone is away?
7. Placement and name: Destinations > "Computer on this network", or Settings, or its own tab entry?
8. The pairing file on the computer holds the key in a 0600 file. Enough for v1, or macOS Keychain storage first?
9. Does the anti-positioning line and the listing need a sentence that this feature needs a computer running an MCP client?
10. `ITSAppUsesNonExemptEncryption`: confirm the answer stays `false` with OS-provided TLS-PSK (7.5).
11. Release: which app version carries this, and does the MCP server ship the session source before the first npm publish?

---

## 15. Unverified, in one list

Nothing below was confirmed by a document, by code in this repository or by a test. Each has a place in the plan that settles it.

1. TLS-PSK interop between an iPhone and Node. Tested on macOS loopback only. Device check 1.
2. 0xCCAC is undocumented in `tls_ciphersuite_t`; it may be refused on iOS or in a later OS. Device check 1, and a unit test that fails loudly if the suite is rejected.
3. TLS 1.3 external PSK in Network.framework: one failed run with an unvalidated client, plus a 2021 DTS statement. Not needed by the design.
4. The cipher suite and TLS version in Apple's peer-to-peer sample: second-hand.
5. Whether a locked HealthKit read returns `errorDatabaseInaccessible` (Apple documentation) or an empty result (comment in `Orchestrator.swift`). Device check 6.
6. Which state and error a Bonjour-registered `NWListener` reports when local network access is denied. Device check 3.
7. What the client observes at the moment of suspension, and how long after the Home gesture. Device check 4.
8. Whether `willResignActive` without `didEnterBackground` ever leads to suspension. Device check 5.
9. Whether a restarted listener gets a new port. Device check 4.
10. Default Bonjour instance name when none is given. Avoided by setting one.
11. The macOS Local Network alert for the process that launches the MCP server. Device check 12.
12. The one-shot mDNS query on Linux, Windows, several interfaces and VPNs. One probe on one Mac only.
13. Build time of one day and size of the largest sample file. Device check 8.
14. Byte equality with the GitHub export on real data. Unit test for the definition; device check 9 for real data.
15. That a day build needs no `ExportRunGate`.
16. That no public iOS API creates an X.509 certificate (matters only for fallback 2).
17. That neither CryptoKit nor Node `crypto` has a PAKE.
18. Export compliance answer. Owner question 10.
19. App Review outcome, and whether reviewers can or will run the computer side.
20. Universal Clipboard carrying the code.
21. That the Claude and ChatGPT phone apps call remote MCP connectors from vendor servers. Either way they cannot reach a suspended app.
22. Every quotation from Apple documentation, the Apple Developer Forums, the App Review Guidelines and the Node.js documentation in this file was read on 2026-12-13 through a fetch tool that summarizes pages. The sources are the ones in section 17, but the exact wording should be checked against the pages before it is quoted to Apple or relied on word for word.

---

## 16. Implementation issues

Sizes: S is up to 1 day, M is 2 to 3 days, L is 4 to 5 days, for one implementer with review. Issue 1 gates 4 and 6.

| # | Issue | Size | Depends on |
|---|---|---|---|
| 1 | Device spike: `NWListener` with 0xCCAC and Bonjour on an iPhone, Node 20 and 22 client on a Mac; record device checks 1 to 4 and 6; update section 7 of this spec with the result. Throwaway code, not merged. | S | - |
| 2 | HealthCore: frame codec, message types, error codes, limits, pairing code and HKDF, path allow-list. Unit tests and shared test vectors. | M | - |
| 3 | App: `SessionDayProvider` (pipeline reuse, guards, cache), `.session` consent identity and disclosure, equality tests against the orchestrator path. | M | 2 |
| 4 | App: `SessionServer` (listener, TLS-PSK options, Bonjour, pairing mode, connection handling, rate limits, background and lock shutdown), Keychain pairing store, state machine. | L | 1, 2, 3 |
| 5 | App: session screen with all states, idle timer, consent sheet wiring, `project.yml` keys, render tests. | M | 4 |
| 6 | MCP: one-shot DNS-SD discovery, TLS-PSK client, `pair` and `unpair` subcommands, pairing file. Tests against a fake phone. | M | 1 |
| 7 | MCP: `SessionSource`, `OverlaySource`, fallback warnings, `live` in `get_overview`, config and `--check`. | M | 6 |
| 8 | Copy: privacy policy, `PrivacyView`, listing, README, CONTRIBUTING, AGENTS, `mcp/README.md`, `HELP_TEXT`, copy tests, site, App Review notes. Amend MCP spec 2.9. | S | 5, 7 |
| 9 | Owner device QA: device checks 5 and 7 to 13, results recorded on the issue; adjust limits from the measurements. | S | 5, 7 |

Shared files, to keep parallel work from colliding: `HealthExportConsent.swift` (issue 3 only), `project.yml` (issue 5 only), `mcp/src/config.ts` and `mcp/src/index.ts` (issue 7 only; issue 6 adds its subcommands in a new file that issue 7 wires in).

---

## 17. Sources

Apple:

- Forums 802375, "NWListener/NWConnection reclaimed by OS when app goes in Suspended State", DTS answer, Sep 2025: https://developer.apple.com/forums/thread/802375
- Forums 840808, "Clarification on NWListener / NWConnection lifecycle across app backgrounding and suspension", DTS answer, Aug 2026: https://developer.apple.com/forums/thread/840808
- Forums 772637, "NWListener in background iOS", Jan 2025: https://developer.apple.com/forums/thread/772637
- Forums 688508, "TLS 1.3 with PSK using Network framework", DTS answer, Aug 2021: https://developer.apple.com/forums/thread/688508
- Forums 750307, "debugging issues with Shared Private Key Bonjour connections", Apr 2024 (poster's code, not an Apple statement): https://developer.apple.com/forums/thread/750307
- TN3179 "Understanding local network privacy": https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy
- `HKError.Code.errorDatabaseInaccessible`: https://developer.apple.com/documentation/healthkit/hkerror/code/errordatabaseinaccessible
- "Protecting user privacy" (HealthKit): https://developer.apple.com/documentation/healthkit/protecting-user-privacy
- `sec_protocol_options_add_pre_shared_key(_:_:_:)`: https://developer.apple.com/documentation/security/sec_protocol_options_add_pre_shared_key(_:_:_:)
- `UIApplication.isIdleTimerDisabled`: https://developer.apple.com/documentation/uikit/uiapplication/isidletimerdisabled
- `beginBackgroundTask(expirationHandler:)`: https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask(expirationhandler:)
- App Review Guidelines: https://developer.apple.com/app-store/review/guidelines/

Node.js:

- TLS, "Pre-shared keys", `tls.connect` and `tls.createSecureContext` options: https://nodejs.org/api/tls.html

RFCs (named from memory for the offline-guessing argument in 6.3, not re-read for this spec): RFC 4279, RFC 5489, RFC 7905 (the ChaCha20-Poly1305 suites), RFC 6762 and RFC 6763 (mDNS and DNS-SD).

---

## Appendix A - interop test, 2026-12-13

Environment: one Mac, macOS 27.2.1, loopback interface. Server: a 60-line Swift command-line program using `NWListener` with `NWProtocolTLS.Options`. Client: a 15-line Node script using `tls.connect`. Neither is in the repository; this appendix is the record.

Server options, in order: `sec_protocol_options_add_pre_shared_key` with a 32-byte key and the identity `pc-one`; `sec_protocol_options_append_tls_ciphersuite` with `tls_ciphersuite_t(rawValue:)` for the suite under test; `sec_protocol_options_set_min_tls_protocol_version` and `..._set_max_...` both `.TLSv12`. The server echoes the first bytes it receives with a prefix.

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

Limits of this appendix: one machine, loopback for TLS, macOS not iOS, one run per row, no packet capture.
