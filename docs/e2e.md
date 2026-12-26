---
type: guide
title: "End-to-end UI tests (XCUITest, test plan E2E)"
description: "How to run TwakeChatUITests against a local Synapse from twake-space-chat/e2e or against staging, what each flow checks, and which element-x-ios patterns the suite follows."
tags: [testing, e2e, xcuitest]
---
# End-to-end UI tests

The `TwakeChatUITests` target drives the Debug app on a simulator against a real homeserver. It runs from its own
test plan, `E2E.xctestplan`, so `xcodebuild test` with the default plan (`TwakeChat.xctestplan`) does not start it.
Tracking issue: #83. The plan skips
`PerformanceBudgetTests`: its measurements take longer than the plan's time allowance and need the large seed, so they
run from `Performance.xctestplan` only ([performance.md](performance.md)).

## Run it

Locally, or on GitHub with the manual workflow `.github/workflows/e2e.yml` (see [CI](#ci)).

```sh
scripts/e2e.sh all          # up + test + down; down runs even when a test fails
# or step by step
scripts/e2e.sh up           # Docker stack, sliding-sync check, users and rooms
scripts/e2e.sh test         # xcodebuild test -testPlan E2E on "iPhone 16e"
scripts/e2e.sh down         # docker compose down -v
scripts/e2e.sh cold-start   # after up: kill the app, simctl push, tap the banner; a new room and a chat opened before (#84, #119)
```

Needs Docker (Docker Desktop locally; CI runs Synapse without it, see [CI](#ci)). When
`~/Documents/Linagora/twake-space-chat/e2e` is present it is used (set `WEB_E2E` to override); otherwise the bundled
Synapse in `e2e/` of this repo starts. Results: `build/e2e.xcresult` (screenshots kept for every test) and
`build/e2e.log`. `SIMULATOR_NAME` picks another simulator; if that name is missing the script takes a present iPhone.

### What `up` does

1. `docker info`, then generates the Synapse config of `twake-space-chat/e2e` into its gitignored `.data/` folder
   (signing key, TLS certificate) and starts only `postgres mailpit dex ldap synapse` under the compose project
   `twake-ios-e2e`, so it does not clash with a web e2e stack. Twake on Matrix (ToM), side-service and Meet need local
   clones and are not started.
2. Removes `oidc_providers` from the copied `homeserver.yaml`. With no SSO the app takes its password route
   (ADR 0021), so XCUITest signs in without the system web-authentication sheet.
3. Checks `GET /_matrix/client/versions` lists `org.matrix.simplified_msc3575` (sliding sync, ADR 0003); stops if
   not. Probes ToM on `:3001` and only reports it.
4. Registers the admin `e2eadmin` with `register_new_matrix_user`, then with the admin API the users `ios-alice`
   (display name "Alice E2E") and `ios-bob`, password `password`. `ios-alice` gets a cross-signing identity
   (`e2e/cross_signing.py`, private keys thrown away), so each new sign-in is an unverified device and the app asks
   it to verify.
5. Seeds, as ios-bob: room "E2E Chat" with "Hello from Bob", room "E2E History" with 300 messages
   ("History 1"…"History 300"), room "E2E Layout" (a quoted message, a reply to it and long
   messages, for the layout test); both users joined. Rooms are unencrypted.

### Staging fallback (ADR 0020)

When Docker is not available: `scripts/e2e.sh staging` sources `~/.factos/secrets/twake-chat-ios-staging.env`
(`MATRIX_HOMESERVER`, `MATRIX_USER`, `MATRIX_PASSWORD`; never printed), checks sliding sync and runs the plan.
Staging needs its own seeded rooms ("E2E Chat", "E2E History") and `E2E_DISPLAY_NAME`; on 2026-11-17 the staging
password login answered `403 M_FORBIDDEN`, so this path is not usable yet.

## Harness

- **Launch environment** (`TwakeChat/E2EHarness.swift`, Debug only): `IS_RUNNING_E2E_TESTS=1`,
  `E2E_RESET_SESSION=1` deletes the saved session, the SDK store and the saved scroll places before launch, `E2E_HOMESERVER` fills the
  homeserver field.
- **Test configuration** (`Tests/TwakeChatUITests/E2EApp.swift`): `E2E_HOMESERVER`, `E2E_USER`, `E2E_PASSWORD`,
  `E2E_PEER`, `E2E_DISPLAY_NAME`, passed as `TEST_RUNNER_E2E_*` by `scripts/e2e.sh` (the prefix is stripped,
  ADR 0020). Defaults match the seeded local stack.
- **Accessibility identifiers**: `Packages/DesignSystem/Sources/DesignSystem/Accessibility/A11yIdentifiers.swift`,
  used by the screens and by the tests (the UI test target links `DesignSystem`).

## Flows

| Flow | Test | Checks |
|---|---|---|
| Sign in, chat list, sign out | `AuthenticationFlowTests` | welcome → company server → password → chat list → Settings → logout |
| Chat list | `ChatListSearchFlowTests.testChatListFilters` | the seeded rooms; People hides a group, Groups and All show it |
| Search | `ChatListSearchFlowTests.testSearchFindsChatsAndMessages` | a name filters the chats; the server's message search finds "Hello from Bob" and opens its chat |
| Messaging | `MessagingFlowTests` | open "E2E Chat"; send, reply, edit, quick reaction, delete |
| Picture | `PictureFlowTests` | the runner puts a picture on the pasteboard; Attach → Paste Picture → caption → send; the caption shows in the timeline |
| Direct chat | `NewChatFlowTests.testStartADirectChat` | New chat → search ios-bob → the direct chat opens |
| Group | `NewChatFlowTests.testCreateAGroup` | New chat → Group → name and ios-bob → Create → it opens and is in the list |
| Spaces | `SpacesFoldersFlowTests.testCreateASpaceAndASubSpace` | More → New Space → the space opens; Add → New Sub-space → it is listed in the space |
| Folders | `SpacesFoldersFlowTests.testCreateUseAndDeleteAFolder` | + chip → name, pick "E2E Chat" → the chip filters to it → delete from the chip menu |
| Pagination | `PaginationFlowTests` | idle on "E2E History" stays at the bottom; one scroll up keeps the message on screen (#80) |
| Drag on a message | `DragOnMessageFlowTests` | a fast drag that starts on a message of "E2E History" scrolls the timeline |
| Profile | `ProfileFlowTests` | Settings shows "Alice E2E" |
| Restore | `RestorePlaceFlowTests` | scroll up in "E2E History", terminate, launch: the same chat (#357). The message position is an expected failure until #357 is fixed |
| Unread | `UnreadFlowTests` | 30 unread in a new room: the divider and the first unread message are on screen near the top (#360) |
| Forward | `ForwardFlowTests` | one message to two new chats; both show it (#372) |

Each test signs in on a fresh session, so every run leaves new devices, groups, spaces and messages on the account;
names carry a random marker. Rows are found through the chat list's search when they are not on screen, since the
list is lazy and other runs add rooms.

### Interruptions the harness clears

`dismissInterruptions` (in `E2EApp.swift`) runs after sign-in for up to 20 seconds and before opening a room or
Settings. It taps:
- SpringBoard alerts: notifications (`Allow`), pasting from the test runner (`Allow Paste`).
- AutoFill's "Save Password?" sheet after the password form (`Not Now`). `signIn` waits 15 seconds for it: on a slow
  runner it shows well after the chat list and would swallow the next tap.
- The app's "Unlock your encrypted messages" prompt (`Later`). `up` gives the account a cross-signing identity, so
  each new device is unverified; the app asks 3 or 13 seconds after the chat list shows.

An E2EE group-decrypt flow is not in this target: it needs a second crypto-capable client, which this Synapse-only
harness does not provide (#79, #81).

### CI

`.github/workflows/e2e.yml` is manual only (`workflow_dispatch`). It is not a required check of `main`. It uses the
runner, Xcode and simulator of `ci.yml` (arm64 `macos-26`, Xcode 26.6, iOS 26.5, iPhone 17), so do not start it while
a CI run on `main` waits for a macOS runner. That runner has no Docker: the job installs Synapse with pip and runs the
bundled config with `E2E_SYNAPSE=native`. It runs `scripts/e2e.sh up`, builds, then runs `scripts/e2e.sh test` once,
with no retry. The job stops at 75 minutes and each step has its own limit. The result bundle, the `xcodebuild` logs
and the Synapse log are uploaded also on failure. It does not run `scripts/e2e.sh cold-start`.

### Synapse without Docker

Docker stays the default. `E2E_SYNAPSE=native scripts/e2e.sh up` (and `down`) starts the config of
`e2e/docker/homeserver.yaml` with the Synapse installed in `E2E_SYNAPSE_PYTHON`, data in `build/synapse`.
`e2e/requirements-synapse.txt` pins the version of the Docker image and the versions of its `poetry.lock`: change both
together.

## Borrowed from element-x-ios

Patterns only, no code (ADR 0016):
- A separate test target and test plan for tests that need a real server (`IntegrationTests` +
  `IntegrationTests.xctestplan`), kept out of the default plan.
- A launch environment flag the app reads to prepare for UI tests (`IS_RUNNING_INTEGRATION_TESTS`), here
  `IS_RUNNING_E2E_TESTS` plus a session reset.
- Server and credentials from environment variables (`INTEGRATION_TESTS_HOST/USERNAME/PASSWORD`).
- One shared `A11yIdentifiers` list used by both the app and the tests, one namespace per screen.
- A user-flow test that signs in, uses a room and logs out (`UserFlowTests`).
- `diagnosticCollectionPolicy: Always` in the plan, and a result bundle kept for CI upload.

Not borrowed: element-x-ios's mock-client `UITestsAppCoordinator` screens and snapshot tests (no mock layer here yet),
and its `swift run tools ci` runner.
