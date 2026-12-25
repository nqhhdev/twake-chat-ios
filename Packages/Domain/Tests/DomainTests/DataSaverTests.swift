import Testing

@testable import Domain

private final class Store: MediaDownloadSettingsStore, @unchecked Sendable {
  private(set) var saved: [MediaAutoDownload] = []
  let stored: MediaAutoDownload

  init(_ stored: MediaAutoDownload = .standard) { self.stored = stored }

  func load() -> MediaAutoDownload { stored }
  func save(_ autoDownload: MediaAutoDownload) { saved.append(autoDownload) }
}

private let wifi = NetworkConditions()
private let cellular = NetworkConditions(isExpensive: true)
private let lowData = NetworkConditions(isConstrained: true)

struct NetworkPolicyTests {
  @Test(arguments: [
    (MediaAutoDownload.wifiAndCellular, wifi, true),
    (.wifiAndCellular, cellular, true),
    (.wifiAndCellular, lowData, false),
    (.wifiOnly, wifi, true),
    (.wifiOnly, cellular, false),
    (.wifiOnly, lowData, false),
    (.never, wifi, false),
    (.never, cellular, false),
  ])
  func theChoiceAndTheNetworkDecide(
    autoDownload: MediaAutoDownload, conditions: NetworkConditions, downloads: Bool
  ) {
    let policy = NetworkPolicy(autoDownload: autoDownload, conditions: conditions)

    #expect(policy.downloadsMedia == downloads)
  }

  @Test func onlyLowDataModePausesPresence() {
    #expect(NetworkPolicy(autoDownload: .never, conditions: cellular).pollsPresence)
    #expect(!NetworkPolicy(conditions: lowData).pollsPresence)
  }
}

@MainActor
struct DataSaverTests {
  @Test func theDefaultIsWifiAndCellular() {
    #expect(DataSaver().autoDownload == .wifiAndCellular)
  }

  @Test func theStoredChoiceIsReadAndAChangeSaved() {
    let store = Store(.never)
    let saver = DataSaver(store: store)
    #expect(saver.autoDownload == .never)

    saver.autoDownload = .never
    saver.autoDownload = .wifiOnly

    #expect(store.saved == [.wifiOnly])
  }

  @Test func followersGetTheCurrentPolicyAndEachChangeOnce() async {
    let saver = DataSaver()
    var changes = saver.changes().makeAsyncIterator()
    #expect(await changes.next()?.conditions == wifi)

    saver.update(wifi)
    saver.update(lowData)

    #expect(await changes.next()?.conditions == lowData)
  }

  @Test func whatWasKeptStaysKept() {
    let saver = DataSaver()
    saver.keep("mxc://a")
    saver.update(lowData)

    #expect(saver.isKept("mxc://a"))
    #expect(!saver.isKept("mxc://b"))
  }
}
