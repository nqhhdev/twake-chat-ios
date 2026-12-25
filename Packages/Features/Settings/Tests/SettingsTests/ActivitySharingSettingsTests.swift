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

  private func viewModel(_ sharing: Sharing) -> SettingsViewModel {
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

  @Test func anUnknownChoiceCannotBeChanged() async {
    let sharing = Sharing(value: nil)
    let screen = viewModel(sharing)
    await screen.loadActivitySharing()

    await screen.setSharesActivity(true)

    #expect(sharing.stored == nil)
    #expect(screen.sharesActivity == nil)
  }
}
