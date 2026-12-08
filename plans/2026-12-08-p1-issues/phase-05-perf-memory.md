# Wave 5 — Timeline perf + media memory

Order: **#285 → #286 → #362 → #288 → #290 → #335**  
#286 blocks cheaper indexing for #290. Do not combine PRs.

Epic #308. ADR 0004, 0005, 0040 (on-device index).

---

## #285 Cache `RoomViewModel.rows`

https://github.com/nqhhdev/twake-chat-ios/issues/285  
Est: S–M

### READ
- `Packages/Features/Room/Sources/Room/RoomViewModel.swift` (`rows` computed)
- `Packages/Features/Room/Sources/Room/TimelineRows.swift`
- `Packages/Features/Room/Sources/Room/TimelineScroll.swift`
- `Packages/Features/Room/Sources/Room/RoomViewModel+TimelineScroll.swift` (`jump` 50ms poll)
- `Packages/Features/Room/Sources/Room/RoomScreen.swift` (rows read)

### DO
`private(set) var rows`; recompute once on items / display / `gifsOff`. Replace `jump` poll with await next rows (continuation/AsyncStream). **Keep row ids stable.**

### TEST
Counting seam: `TimelineRows.rows` once per change. Existing TimelineRows/RoomViewModel tests. No sleep in jump.

---

## #286 Incremental timeline publish + index

https://github.com/nqhhdev/twake-chat-ios/issues/286  
Est: M

### READ
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy.swift` (diff yield)
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineListeners.swift`
- `Packages/MatrixData/Sources/MatrixData/Mappers/TimelineItemMapper.swift` (`debugInfo`/`call_url`)
- `Packages/MatrixData/Sources/MatrixData/Search/MessageIndex.swift`

### DO
Pass only inserted/updated items to `IndexRecorder`. Skip full `compactMap` on receipt-only diffs. Stop `debugInfo()` per text item: read `call_url` from content or only if body contains Meet URL.

### TEST
Receipt-only diff on 1000 items → index recorder ≤1 item. `measure` 100 diffs on 2000-item list, commit baseline. `CallEventsTests` still pass.

---

## #362 Open-room request fan-out

https://github.com/nqhhdev/twake-chat-ios/issues/362  
Est: M

### READ
- `Packages/Features/Room/Sources/Room/RoomViewModel.swift` (start/load)
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy+ImagePacks.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy+Messages.swift` (bot commands)
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy+RoomState.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy+Scheduled.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy.swift`

### DO
**One** room-state fetch per open, shared by bot commands / stickers / emotes. Cache per roomId until invalidate. Do not fetch unused packs. No `/state` ×3.

### TEST
Fake client: open room → `GET state` (or SDK equivalent) count == 1. Stickers+emotes+commands still populate.

---

## #288 Decode images off main, bounded album

https://github.com/nqhhdev/twake-chat-ios/issues/288  
Est: M

### READ
- `Packages/Features/Room/Sources/Room/MediaViews.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/MediaProxy.swift`

### DO
Decode at display size, background, not main actor. Album viewer: keep current ±1 page full-size; drop others. Timeline: thumbnail size only.

### TEST
Helper: downsample max pixel count. Album page change releases previous (weak/cache count).

---

## #290 Stop paging whole history in 250ms loop

https://github.com/nqhhdev/twake-chat-ios/issues/290  
Est: M | After #286

### READ
- `Packages/Features/Room/Sources/Room/RoomContent.swift` (Media/Files/Links)
- `Packages/Features/Room/Sources/Room/RoomSearch.swift`
- `Packages/Features/Room/Sources/Room/RoomViewModel+TimelineScroll.swift`

### DO
Page on-demand (next page when last row visible) with **awaited** SDK pagination, not 250ms loop. Cap in-memory pages or drop distant pages. Prefer FTS index for in-room search (ADR 0040) instead of walking timeline.

### TEST
Fake timeline 10k: Media tab does not request all pages in <1s. Search uses index seam.

---

## #335 Do not hold whole videos in RAM

https://github.com/nqhhdev/twake-chat-ios/issues/335  
Est: M | ADR 0041 albums

### READ
- `Packages/Features/Room/Sources/Room/AttachmentPicking.swift`
- `Packages/MatrixData/Sources/MatrixData/Media/AttachmentCrypto.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy+Album.swift`

### DO
File-backed pick: copy to temp URL, stream encrypt/upload, do not `Data(contentsOf:)` whole video. Album send: URLs not `[Data]`. Drop extra in-memory copies (UIImage full + Data + encrypted Data).

### TEST
Pick fixture file; assert peak `Data` size bound (e.g. chunk size) via test seam. Album mapper takes URLs.
