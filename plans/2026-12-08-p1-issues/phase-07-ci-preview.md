# Wave 7 — CI + chat preview (isolated)

---

## #300 E2E workflow green / stop burning minutes

https://github.com/nqhhdev/twake-chat-ios/issues/300  
Est: S | Epic #308

### READ
- `.github/workflows/e2e.yml`
- `scripts/e2e.sh`

### DO
1. Timeout around Colima/start (fail job, do not hang).
2. Disable or fix weekly cron until green on `workflow_dispatch`.
3. Compose plugin: install explicitly or drop dependency.
4. Do **not** expand the E2E matrix in this PR.

### TEST
`scripts/e2e.sh` locally if Docker available; otherwise assert script exits non-zero on Colima fail within N seconds (inject fake).

### AC
- [ ] Hang cannot exceed timeout
- [ ] Cron not wasting macOS-Intel ×10 until green
- [ ] One documented way to run E2E

---

## #132 Chat list context-menu preview

https://github.com/nqhhdev/twake-chat-ios/issues/132  
Est: S–M | ADRs: 0004, 0005, 0006

### READ
- `Packages/Features/ChatList/Sources/ChatList/ChatListScreen.swift` (`roomButton` / `contextMenu`)
- Domain room-timeline repository protocol (grep `TimelineRepository` / start timeline — open **one** protocol + one MatrixData impl)

### DO
`contextMenu(menuItems:preview:)` (iOS 16+, no `#available`). Preview: header + last messages, newest at bottom, read-only. Start timeline without opening room; **stop listener on dismiss**. Must **not** `markAsRead`. Tap preview = open room. iPad: hover + secondary click same menu. UTD placeholder same as timeline. Existing actions unchanged. Spaces: no false preview.

### TEST
VM/preview: start/stop listener counts. Fake timeline does not call markAsRead. Snapshot optional if DesignSystem pattern exists.

### AC
- [ ] Long-press shows preview
- [ ] Not marked read
- [ ] Tap opens chat
- [ ] No leaked listeners
