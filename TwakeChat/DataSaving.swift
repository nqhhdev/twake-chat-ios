import AppShared
import Domain
import Network

struct MediaDownloadDefaults: MediaDownloadSettingsStore {
  var shared = SharedMediaDownload.inAppGroup()

  func load() -> MediaAutoDownload {
    shared.value.flatMap(MediaAutoDownload.init) ?? .standard
  }

  func save(_ autoDownload: MediaAutoDownload) {
    shared.record(autoDownload.rawValue)
  }

  func loadQuality() -> MediaQuality {
    shared.quality.flatMap(MediaQuality.init) ?? .optimised
  }

  func save(_ quality: MediaQuality) {
    shared.recordQuality(quality.rawValue)
  }
}

@MainActor
final class NetworkPathWatcher {
  let dataSaver: DataSaver
  private let monitor = NWPathMonitor()

  init(store: any MediaDownloadSettingsStore = MediaDownloadDefaults()) {
    let dataSaver = DataSaver(store: store)
    self.dataSaver = dataSaver
    monitor.pathUpdateHandler = { path in
      let conditions = NetworkConditions(
        isExpensive: path.isExpensive, isConstrained: path.isConstrained)
      Task { @MainActor in dataSaver.update(conditions) }
    }
    monitor.start(queue: .main)
  }

  isolated deinit {
    monitor.cancel()
  }
}
