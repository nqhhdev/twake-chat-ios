# Performance baselines

Written by `scripts/test.sh perf record`; do not edit. See [performance.md](performance.md).

Simulator: iPhone 18 Pro, iOS 27.2. Debug build. Commit `dc1ba2fe`.

Compare these numbers only with runs on the same Mac, simulator and iOS version.

Budgets: [Test](../.okf/workflows/test.md), from #96, and #365.

| Test | Metric | Average | Unit | Budget | Relative std. dev. | Iterations |
|---|---|---|---|---|---|---|
| `ChatListSectionsPerformanceTests/testFilteringTwoThousandChatsByName()` | Clock Monotonic Time | 0.004441 | s |  | 1.2% | 5 |
| `ChatListSectionsPerformanceTests/testSectionsOfTwoThousandChats()` | Memory Peak Physical | 1.455e+04 | kB |  | 0.0% | 5 |
| `ChatListSectionsPerformanceTests/testSectionsOfTwoThousandChats()` | Memory Physical | 0 | kB |  | 0.0% | 5 |
| `ChatListSectionsPerformanceTests/testSectionsOfTwoThousandChats()` | Clock Monotonic Time | 0.01176 | s |  | 2.9% | 5 |
| `ImageDownsamplePerformanceTests/testDownsampleOfATwelveMegapixelPicture()` | Memory Peak Physical | 2.519e+04 | kB |  | 0.1% | 5 |
| `ImageDownsamplePerformanceTests/testDownsampleOfATwelveMegapixelPicture()` | Memory Physical | 3.277 | kB |  | 860.2% | 5 |
| `ImageDownsamplePerformanceTests/testDownsampleOfATwelveMegapixelPicture()` | Clock Monotonic Time | 0.04072 | s |  | 0.3% | 5 |
| `MentionSuggestionsPerformanceTests/testAHundredWorstKeystrokesOverFiveThousandMembers()` | Clock Monotonic Time | 0.1769 | s | under 0.2 s (2 ms a keystroke, #365) | 2.9% | 5 |
| `MessageIndexPerformanceTests/testRecordingFiveThousandMessages()` | Memory Peak Physical | 1.438e+04 | kB |  | 0.1% | 5 |
| `MessageIndexPerformanceTests/testRecordingFiveThousandMessages()` | Memory Physical | 0 | kB |  | 0.0% | 5 |
| `MessageIndexPerformanceTests/testRecordingFiveThousandMessages()` | Clock Monotonic Time | 0.06464 | s |  | 1.4% | 5 |
| `PerformanceBudgetTests/testChatListScrollHitches()` | Duration (Scroll_Deceleration) | 2.424 | s | hitches under 5 ms/s (device; the simulator reports duration only) | 0.5% | 5 |
| `PerformanceBudgetTests/testColdLaunchTime()` | Duration (AppLaunch) | 1.757 | s | under 2 s (simulator, Debug) | 0.8% | 5 |
| `PerformanceBudgetTests/testMediaTimelineScrollHitches()` | Duration (Scroll_Deceleration) | 1.916 | s | hitches under 5 ms/s (device; the simulator reports duration only) | 0.0% | 5 |
| `PerformanceBudgetTests/testTimelineScrollHitches()` | Duration (Scroll_Deceleration) | 1.917 | s | hitches under 5 ms/s (device; the simulator reports duration only) | 0.0% | 5 |
| `TimelineListPerformanceTests/testAHundredSingleItemDiffsOnTwoThousandItems()` | Clock Monotonic Time | 0.004903 | s |  | 2.9% | 5 |
| `TimelineRowsPerformanceTests/testRowsFromTwoThousandItems()` | Memory Peak Physical | 1.481e+04 | kB |  | 4.4% | 5 |
| `TimelineRowsPerformanceTests/testRowsFromTwoThousandItems()` | Memory Physical | 0 | kB |  | 0.0% | 5 |
| `TimelineRowsPerformanceTests/testRowsFromTwoThousandItems()` | Clock Monotonic Time | 0.007714 | s |  | 2.6% | 5 |
