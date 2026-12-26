# Performance and memory measures

`Performance.xctestplan` holds the XCTest measures (#306). The CI plan (`TwakeChat.xctestplan`) builds the unit
measure classes and skips them; `ci.yml` never runs `Performance.xctestplan`.

## Run

| Command | What it does |
|---|---|
| `scripts/test.sh perf record` | Starts the local e2e stack with the large rooms, runs the whole plan, writes `docs/performance-baselines.md`, stops the stack |
| `scripts/test.sh perf` | The same run; prints the table and records nothing |
| `scripts/test.sh perf unit` | The unit measures only, no Docker |

The first two need Docker. They remove the stack's volumes at the end, as `scripts/e2e.sh all` does. Seeding sends
2,000 messages and 60 pictures, so `up` takes a few minutes. `SIMULATOR_NAME` picks a simulator on iOS 26 or newer, default
`iPhone 17` on iOS 26 (the normal `scripts/test.sh` stays on iOS 26). `perf` seeds and tests only the local stack: it ignores `E2E_HOMESERVER`. `perf record` stops when the
tree has uncommitted changes, and writes nothing when a test was skipped or has no measurement. Compare numbers only between runs on the same Mac, simulator and iOS version.

The committed [baselines](performance-baselines.md) were recorded on the simulator named `PR Evidence iPhone`
(an iPhone 18 Pro) on iOS 27.2. They compare only with runs on the same simulator and iOS version. A later run does not fail on a
slower number by itself: compare its table with the committed one, or set baselines in Xcode's test report.

## Budgets

The agreed budgets (#96) are in [Test](../.okf/workflows/test.md): cold launch under 400 ms on a device in Release and
under 2 s on the simulator in Debug; scroll hitches under 5 ms/s on a device. The simulator reports only how long a
fling lasts, so it cannot check the hitch budget. #365 adds 2 ms a keystroke for mention filtering. No budget is
agreed for the other measures. The recorded table shows each budget next to its number.

## Measures

| Test | Fixed data | Budget |
|---|---|---|
| `TimelineRowsPerformanceTests` | rows from 2,000 items | none |
| `TimelineListPerformanceTests` | 100 single-item diffs on 2,000 items (also runs in CI) | none |
| `ChatListSectionsPerformanceTests` | sections and name filtering of 2,000 chats | none |
| `ImageDownsamplePerformanceTests` | a 4000×3000 colour picture with noise, JPEG, to 900 pixels | none |
| `MentionSuggestionsPerformanceTests` | 100 keystrokes of a query that matches none of 5,000 members | 0.2 s an iteration |
| `MessageIndexPerformanceTests` | 5,000 messages into the search index | none |
| `PerformanceBudgetTests.testColdLaunchTime` | cold launch | under 2 s |
| `PerformanceBudgetTests`, scrolling | a chat list of 40 chats or more; 2,000 messages and 60 pictures, loaded to the oldest before measuring | under 5 ms/s on a device |

A new `*PerformanceTests` class runs in CI unless `TwakeChat.xctestplan` skips it. `scripts/tests/test_test.sh`
fails for such a class, but `ci.yml` does not run that script: run it by hand.

## Signposts

Instruments shows these intervals under the subsystem `app.twake.ios.chat`, category `Performance`:
`TimelineApply`, `RowsBuild`, `ImageDecode`.

## Memory pressure

iOS asks for memory in two ways. The memory warning (`UIApplication.didReceiveMemoryWarningNotification`, followed
through `MemoryWarnings` in code that does not import UIKit) drives the caches. `MemoryPressure.levels()` tells a
warning from a critical level; a Debug build logs the level and the available memory before the trim and one second
later (subsystem `org.linagora.twake.chat`, category `Memory`).

A new cache that can grow follows the warning and has a test that posts it and finds the cache empty.

| Level | A subscriber |
|---|---|
| Warning | Drops everything it can read or compute again: decoded pictures, thumbnails, emote pictures no view shows, message text, link previews, room state, meeting cards (`MeetingCards`), mutual rooms, presence |
| Critical | Also releases the chat that is off screen (compact layout), which closes its timeline |
| Never | A session or key, a message not yet sent, a draft, a reply or edit in progress, a running send, upload or call, a voice note, the send queue, what is on screen |
