---
type: ADR
title: "ADR 0044: Keep one security and privacy baseline that reviews and releases check against"
description: "Data classes with their storage and protection, rules for secrets, logs, pasteboard and screen capture, and review and release checklists."
tags: [adr, security, privacy]
status: draft
---
# ADR 0044: Keep one security and privacy baseline that reviews and releases check against

**Status:** Proposed, 2026-12-24 (#324). Three points are open for the owner (below).

## Context
Security choices are spread over the code and several ADRs, and no page states what a change or a release must meet.
The frame is [OWASP MASVS](https://mas.owasp.org/MASVS/). Apple's terms used here:
[keychain accessibility after first unlock](https://developer.apple.com/documentation/security/ksecattraccessibleafterfirstunlockthisdeviceonly),
[file protection until first unlock](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication).
The notification extension must read the session and the store while the device is locked, so they cannot use a
stricter class.

## Decision

### Data classes
| Class | What | Where | Protection today |
|---|---|---|---|
| Secret | Access and refresh tokens, other stored credentials | Keychain (session tokens in the shared group) | After first unlock, this device only |
| Secret | Recovery key, passwords | Memory and the screen; not written by the app | Recovery key: see the rules |
| Secret | SDK store, with the encryption keys | App Group container | iOS default (after first unlock); no store passphrase; included in backups |
| Personal | Search index | Account store | After first unlock; excluded from backup |
| Personal | Contact match cache | App Group container | Locked with the device; excluded from backup |
| Personal | Call list (room names, times) | Application Support | iOS default; included in backups |
| Personal | Media and files being sent | Temporary and shared folders | After first unlock or iOS default |
| Personal | Account list and settings, app lock switch | App Group files and `UserDefaults` | iOS default |
| Public | Server discovery results, bundled resources | Anywhere | None needed |

### Rules
| # | Rule | Applies to | Work left |
|---|---|---|---|
| 1 | Secrets are stored only in the Keychain, `AfterFirstUnlockThisDeviceOnly`. Never in `UserDefaults`, plain files or the pasteboard by default. | `AppShared` keychain stores | The SDK store holds keys outside the Keychain: open point 1 |
| 2 | A copy of a secret is `localOnly` and expires (60 s). Ordinary copies the user asks for (message text, links, ids) need neither. | `SecretPasteboard`, security settings | None (#314 done) |
| 3 | No secret or personal data in logs: no tokens, message text, user ids, room ids or names, or URLs carrying them. Release logs stay at `warn` with no trace packs; the app's own debug log stays in Debug builds. | `MatrixPlatform`, `DebugLog`, both extensions | A redaction helper before any crash or log upload (#96) |
| 4 | A screen that shows or takes a secret hides it while the screen is recorded or mirrored ([scene capture state](https://developer.apple.com/documentation/uikit/uitraitcollection/scenecapturestate)). | Security settings, through `SceneCaptureReader` | Check the password fields of other screens |
| 5 | A file holding personal data is written with at least protection until first unlock; a copy that can be rebuilt is excluded from backup. | Every writer in the app and extensions | The call list: open point 1 |
| 6 | Network traffic uses TLS. No [App Transport Security](https://developer.apple.com/documentation/security/preventing-insecure-network-connections) exception. | All targets | None: there is none today |
| 7 | Extensions follow the same rules as the app. | `TwakeChatNSE`, `TwakeChatShare` | None known |
| 8 | Notification content on the lock screen is governed by iOS "Show Previews". The app lock covers the app and its switcher picture, not notifications. | App lock, push | None |

### Review checklist
1. Does the change add or move data? Which class, and where is it stored?
2. Secrets only in the Keychain; secret copies local and expiring?
3. Nothing personal in logs, errors sent off the device, or URLs?
4. New secret screen hidden during capture?
5. New file: protection class and backup exclusion chosen?
6. New server, SDK or permission: privacy manifest, usage string and server detection (ADR 0026) updated?

### Release checklist
1. [Privacy manifest](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files) in the app and
   both extensions (`scripts/check-privacy-manifest.sh`, #317).
2. [Export compliance](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations):
   `ITSAppUsesNonExemptEncryption` is set to true; the answers and documents in App Store Connect match.
3. [Privacy label](https://developer.apple.com/app-store/app-privacy-details/) matches the manifests, including
   analytics when a build enables it.
4. No App Transport Security exception.
5. No known advisory past its deadline (ADR 0045, if accepted).

## Open points for the owner
**1. The SDK store and the call list in backups.**

| Option | Cost |
|---|---|
| A. Accept: iOS file protection and the backup's own encryption | Keys and history copies are in the user's device backups. |
| B. Exclude the SDK store and the call list from backup | Small change. A restored device signs in again, which it must already do as its tokens do not move. The effect of a same-device restore has to be tested. |
| C. Also encrypt the store with a passphrase kept in the Keychain | A migration of existing stores, with a risk of losing sessions. |

**Recommendation: B.**

**2. Crash reporting and personal data (#96).**

| Option | Cost |
|---|---|
| A. No SDK: only the crash reports Apple collects from users who share them ([Apple](https://developer.apple.com/documentation/xcode/acquiring-crash-reports-and-diagnostic-logs)) | Fewer reports and no custom context. Nothing new leaves the app. |
| B. A self-hosted collector (for example Sentry) with redaction and consent | A server to run, an SDK, label and manifest changes. |
| C. A hosted vendor | As B, plus personal data at a third party. |

**Recommendation: A** until the crash data proves too thin.

**3. Jailbreak detection and anti-tamper.** Options: do nothing (no cost, no protection on a compromised device) or add
detection (upkeep, false positives, easy to bypass). **Recommendation: not done, by decision.**

## Consequences
**Good.** One page for reviewers and releases. **Costly.** The checklists must be kept current, and nothing but the
privacy-manifest and usage-string scripts enforces them. **Alternatives rejected.** Leaving the rules in separate ADRs
and code: no review can check against them.

## When to revisit
When crash reporting or a new server that receives personal data is added, or a security review finds a gap.
