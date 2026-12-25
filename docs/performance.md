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
2,000 messages and 60 pictures, so `up` takes a few minutes. `SIMULATOR_NAME` picks an iOS 26 simulator, default
`iPhone 17`. Compare numbers only between runs on the same Mac, simulator and iOS version.

There are no baselines until someone runs `perf record`; commit the file it writes. A later run does not fail on a
slower number by itself: compare its table with the committed one, or set baselines in Xcode's test report.

## Measures

| Test | Fixed data | Budget |
|---|---|---|
| `TimelineRowsPerformanceTests` | rows from 2,000 items | none agreed in #96 |
| `TimelineListPerformanceTests` | 100 single-item diffs on 2,000 items (also runs in CI) | none agreed in #96 |
| `ChatListSectionsPerformanceTests` | sections and name filtering of 2,000 chats | none agreed in #96 |
| `ImageDownsamplePerformanceTests` | a 4000×3000 picture to 900 pixels | none agreed in #96 |
| `MentionSuggestionsPerformanceTests` | 100 keystrokes over 5,000 members | 2 ms a keystroke (#365), so 0.2 s an iteration |
| `MessageIndexPerformanceTests` | 5,000 messages into the search index | none agreed in #96 |
| `PerformanceBudgetTests` | cold launch; chat list, 2,000-message and 60-picture timeline scrolling | none agreed in #96 |

## Signposts

Instruments shows these intervals under the subsystem `app.twake.ios.chat`, category `Performance`:
`TimelineApply`, `RowsBuild`, `ImageDecode`.
