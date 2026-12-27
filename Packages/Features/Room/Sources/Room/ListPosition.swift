struct ListTarget: Equatable {
  enum Kind: Equatable {
    case restore, unread, jump
  }

  let id: Int
  let kind: Kind
  let rowId: String
  var offset: Double = 0
  var keepsStored = false

  func keepsStoredPlace(hasSavedPlace: Bool) -> Bool {
    keepsStored || kind == .restore && hasSavedPlace
  }
}

enum ListPosition: Equatable {
  case unplaced(mayWait: Bool)
  case seeking
  case target(ListTarget)
  case newest(keepsStored: Bool)
  case reader

  var target: ListTarget? {
    if case .target(let target) = self { target } else { nil }
  }

  var followsNewest: Bool {
    switch self {
    case .unplaced, .newest: true
    case .seeking, .target, .reader: false
    }
  }

  var savesPlace: Bool {
    switch self {
    case .reader, .newest(keepsStored: false): true
    case .unplaced, .seeking, .target, .newest: false
    }
  }

  func allows(_ move: ListMove, isAtBottom: Bool) -> Bool {
    switch move {
    case .followNewest: followsNewest && isAtBottom
    case .keepPlace: target == nil
    case .returnWhenEmpty:
      switch self {
      case .unplaced, .newest: true
      case .seeking, .target, .reader: false
      }
    case .returnToMessages: self == .reader || self == .seeking
    case .target: target != nil
    case .searchEnded: self == .newest(keepsStored: false) || self == .newest(keepsStored: true)
    case .readerAsked: true
    }
  }

  func settlesAtBottom(touched: Bool) -> Bool {
    touched || self == .reader
  }

  func after(_ event: ListEvent) -> ListPosition {
    switch (event, self) {
    case (.opened, _): .unplaced(mayWait: true)
    case (.target(let target), _): .target(target)
    case (.newestChosen, _): .newest(keepsStored: false)
    case (.dragged, _): .reader
    case (.seek, .unplaced(mayWait: true)): .seeking
    case (.lostPlace, .reader), (.lostPlace, .newest(keepsStored: true)): .seeking
    case (.lostPlace, .target(let target)) where target.kind == .restore: .seeking
    case (.placed(let keepsStored), .unplaced), (.placed(let keepsStored), .seeking):
      .newest(keepsStored: keepsStored)
    case (.arrived(let atBottom), .target(let target)):
      atBottom || target.keepsStored ? .newest(keepsStored: target.keepsStored) : .reader
    case (.missed(let hasSavedPlace), .target(let target)):
      .newest(keepsStored: target.keepsStoredPlace(hasSavedPlace: hasSavedPlace))
    case (.restedAtBottom, .reader): .newest(keepsStored: false)
    case (.engaged, .unplaced): .unplaced(mayWait: false)
    case (.engaged(let hasSavedPlace, _), .seeking): .newest(keepsStored: hasSavedPlace)
    case (.engaged(let hasSavedPlace, let isAtBottom), .target(let target)):
      if target.keepsStoredPlace(hasSavedPlace: hasSavedPlace) {
        .newest(keepsStored: true)
      } else {
        isAtBottom ? .newest(keepsStored: false) : .reader
      }
    case (.seek, _), (.lostPlace, _), (.placed, _), (.arrived, _), (.missed, _),
      (.restedAtBottom, _), (.engaged, _):
      self
    }
  }
}

enum ListEvent: Equatable {
  case opened
  case seek
  case lostPlace
  case placed(keepsStored: Bool)
  case target(ListTarget)
  case arrived(atBottom: Bool)
  case missed(hasSavedPlace: Bool)
  case dragged
  case restedAtBottom
  case newestChosen
  case engaged(hasSavedPlace: Bool, isAtBottom: Bool)
}

enum ListMove: CaseIterable {
  case followNewest, keepPlace, returnWhenEmpty, returnToMessages, target, searchEnded,
    readerAsked
}
