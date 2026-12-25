import Observation

struct PictureRetry: Equatable {
  enum Phase: Equatable {
    case loading
    case failed
    case retrying
    case loaded
  }

  enum Tap: Equatable {
    case open
    case retry
    case ignore
  }

  private(set) var phase = Phase.loading
  private(set) var attempt = 0

  var hasFailed: Bool { phase == .failed }

  mutating func started() {
    if phase == .failed { phase = .retrying }
  }

  mutating func finished(isShown: Bool) {
    phase = isShown ? .loaded : .failed
  }

  mutating func tap() -> Tap {
    switch phase {
    case .failed:
      attempt += 1
      phase = .retrying
      return .retry
    case .retrying:
      return .ignore
    case .loading, .loaded:
      return .open
    }
  }
}

@MainActor @Observable
final class PictureRetryHolder {
  var retry = PictureRetry()
}
