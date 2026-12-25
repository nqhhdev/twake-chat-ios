import Domain
import Foundation
import SettingsTestSupport
import Testing

@testable import Settings

@MainActor
struct ActivitySharingSettingsTests {
  private final class Sharing: ActivitySharingRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool?
    private let refuses: Bool

    init(value: Bool?, refuses: Bool = false) {
      self.value = value
      self.refuses = refuses
    }

    var stored: Bool? { lock.withLock { value } }

    func sharesActivity() async -> Bool? { stored }

    func setSharesActivity(_ shares: Bool) async throws(SettingsError) {
      guard !refuses else { throw .requestFailed }
      lock.withLock { value = shares }
    }
  }

  private func viewModel(_ sharing: any ActivitySharingRepository) -> SettingsViewModel {
    let viewModel = SettingsViewModel(
      userId: "@alice:example.org", repository: FakeAccountSettingsRepository()
    ) { true }
    viewModel.activitySharing = sharing
    return viewModel
  }

  @Test func theChoiceIsSavedAndReadByANewScreen() async {
    let sharing = Sharing(value: true)
    let first = viewModel(sharing)
    await first.loadActivitySharing()

    await first.setSharesActivity(false)
    let second = viewModel(sharing)
    await second.loadActivitySharing()

    #expect(sharing.stored == false)
    #expect(second.sharesActivity == false)
  }

  @Test func aRefusedChangeKeepsTheOldChoice() async {
    let screen = viewModel(Sharing(value: true, refuses: true))
    await screen.loadActivitySharing()

    await screen.setSharesActivity(false)

    #expect(screen.sharesActivity == true)
    #expect(screen.activitySharingError != nil)
  }

  private actor SlowSharing: ActivitySharingRepository {
    private(set) var writes: [Bool] = []
    private var waiting: CheckedContinuation<Void, Never>?

    func sharesActivity() async -> Bool? { true }

    func setSharesActivity(_ shares: Bool) async throws(SettingsError) {
      if writes.isEmpty, waiting == nil {
        await withCheckedContinuation { waiting = $0 }
      }
      writes.append(shares)
    }

    var isHolding: Bool { waiting != nil }

    func release() {
      waiting?.resume()
      waiting = nil
    }
  }

  @Test func quickTapsEndAtTheLastChoice() async {
    let sharing = SlowSharing()
    let screen = viewModel(sharing)
    await screen.loadActivitySharing()

    let first = Task { await screen.setSharesActivity(false) }
    while !(await sharing.isHolding) { await Task.yield() }
    let second = Task { await screen.setSharesActivity(true) }
    while screen.sharesActivity != true { await Task.yield() }
    await sharing.release()
    await first.value
    await second.value

    #expect(await sharing.writes == [false, true])
    #expect(screen.sharesActivity == true)
  }

  @Test func anUnknownChoiceCannotBeChanged() async {
    let sharing = Sharing(value: nil)
    let screen = viewModel(sharing)
    await screen.loadActivitySharing()

    await screen.setSharesActivity(true)

    #expect(sharing.stored == nil)
    #expect(screen.sharesActivity == nil)
  }
}
