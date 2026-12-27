import Foundation

extension RoomViewModel {
  func screenAppeared(_ screen: UUID) {
    screens.insert(screen)
    isOnScreen = true
    let wasCovered = isCovered
    isCovered = false
    if timelineTask == nil {
      openOwnTimeline()
    } else if wasCovered {
      Task { await refreshAfterCover() }
    }
  }

  func openOwnTimeline() {
    closeTimeline()
    timelineTask = Task {
      await start()
      if !Task.isCancelled { timelineTask = nil }
    }
  }

  func screenDisappeared(_ screen: UUID) {
    screens.remove(screen)
    guard screens.isEmpty else { return }
    isOnScreen = false
    chatWasCovered()
    isCovered = true
    guard timelineTask != nil else { return }
    Task {
      await markReadOnClose()
      await keepDraft()
    }
  }

  func closeTimeline() {
    timelineTask?.cancel()
    timelineTask = nil
  }

  func releaseCoveredTimeline() {
    if isCovered { closeTimeline() }
  }

  private func refreshAfterCover() async {
    scheduleMarkRead()
    await retryDecryption()
    await loadRecentReactions()
    await loadSaved()
    await loadThreadPref()
    await loadStickerPacks()
    await loadEmotes()
  }
}
