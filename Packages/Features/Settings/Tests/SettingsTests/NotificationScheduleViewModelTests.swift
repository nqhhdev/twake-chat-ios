import Domain
import Foundation
import Testing

@testable import Settings

private actor QuietHoursCapabilities: ServerCapabilitiesRepository {
  private let value: ServerCapabilities

  init(quietHours: Bool) {
    value = ServerCapabilities(
      twakeChat: ServerCapabilities.TwakeChat(quietHoursEnabled: quietHours))
  }

  func current() async -> ServerCapabilities { value }
  func refresh() async -> ServerCapabilities { value }
}

private actor FakeNotificationSchedules: NotificationScheduleRepository {
  private(set) var stored: NotificationSchedule?
  private(set) var reads = 0
  private var fails = false
  private(set) var saveCount = 0

  init(_ stored: NotificationSchedule? = nil) {
    self.stored = stored
  }

  func set(_ schedule: NotificationSchedule) { stored = schedule }
  func failSaves() { fails = true }

  func schedule(for userId: String) async -> NotificationSchedule? {
    reads += 1
    return stored
  }

  func save(_ schedule: NotificationSchedule, for userId: String)
    async throws(NotificationScheduleError)
  {
    saveCount += 1
    await Task.yield()
    if fails { throw .requestFailed }
    stored = schedule
  }
}

private let office = NotificationSchedule(
  enabled: true, timeZone: "Europe/Paris", days: [1, 2], start: 540, end: 1080)

@MainActor
private func makeViewModel(
  _ repository: FakeNotificationSchedules, quietHours: Bool = true, zone: String = "Europe/Paris"
) async -> NotificationScheduleViewModel {
  let viewModel = NotificationScheduleViewModel(
    userId: "@a:x.org", capabilities: QuietHoursCapabilities(quietHours: quietHours),
    repository: repository, now: { Date(timeIntervalSince1970: 0) },
    timeZone: { TimeZone(identifier: zone)! })
  let running = Task { await viewModel.run(isActive: true, every: .seconds(3600)) }
  while quietHours, await repository.reads == 0 { await Task.yield() }
  running.cancel()
  await running.value
  return viewModel
}

@MainActor
struct NotificationScheduleViewModelTests {
  @Test func withoutTheModuleNothingIsRead() async {
    let repository = FakeNotificationSchedules(office)
    let viewModel = await makeViewModel(repository, quietHours: false)
    await viewModel.refresh()
    #expect(!viewModel.isAvailable)
    #expect(await repository.reads == 0)
  }

  @Test func firstEnableProposesWorkingHoursAndSavesTheDeviceZone() async {
    let repository = FakeNotificationSchedules()
    let viewModel = await makeViewModel(repository, zone: "Asia/Ho_Chi_Minh")
    #expect(!viewModel.canSave)
    viewModel.setEnabled(true)
    #expect(viewModel.canSave)
    await viewModel.save()
    let expected = NotificationSchedule(
      enabled: true, timeZone: "Asia/Ho_Chi_Minh", days: [1, 2, 3, 4, 5], start: 540, end: 1080)
    #expect(await repository.stored == expected)
    #expect(!viewModel.canSave)
  }

  @Test func saveIsOffWhenUnchangedOrWithoutADay() async {
    let viewModel = await makeViewModel(FakeNotificationSchedules(office))
    #expect(!viewModel.canSave)
    viewModel.toggle(day: 1)
    #expect(viewModel.canSave)
    viewModel.toggle(day: 2)
    #expect(!viewModel.canSave)
    viewModel.toggle(day: 1)
    viewModel.toggle(day: 2)
    #expect(!viewModel.canSave)
  }

  @Test func anotherZoneIsNamedAndCanBeSaved() async {
    let viewModel = await makeViewModel(FakeNotificationSchedules(office), zone: "UTC")
    #expect(viewModel.otherTimeZone == "Europe/Paris")
    #expect(viewModel.canSave)
  }

  @Test func aFailedSaveKeepsTheEdits() async {
    let repository = FakeNotificationSchedules(office)
    let viewModel = await makeViewModel(repository)
    await repository.failSaves()
    viewModel.setStart(600)
    await viewModel.save()
    #expect(viewModel.errorMessage != nil)
    #expect(viewModel.draft.start == 600)
    #expect(viewModel.saved == office)
    #expect(viewModel.canSave)
  }

  @Test func aRemoteChangeUpdatesAnUntouchedForm() async {
    let repository = FakeNotificationSchedules(office)
    let viewModel = await makeViewModel(repository)
    var other = office
    other.end = 1000
    await repository.set(other)
    await viewModel.refresh()
    #expect(viewModel.draft == other)
  }

  @Test func aRemoteChangeLeavesUnsavedEdits() async {
    let repository = FakeNotificationSchedules(office)
    let viewModel = await makeViewModel(repository)
    viewModel.setStart(600)
    var other = office
    other.end = 1000
    await repository.set(other)
    await viewModel.refresh()
    #expect(viewModel.draft.start == 600)
    #expect(viewModel.draft.end == 1080)
    #expect(viewModel.saved == other)
    #expect(viewModel.showsRemoteChange)
    await viewModel.save()
    #expect(!viewModel.showsRemoteChange)
  }

  @Test func theScheduleCanBeTurnedOffWithoutAnyDay() async {
    let repository = FakeNotificationSchedules(office)
    let viewModel = await makeViewModel(repository)
    viewModel.toggle(day: 1)
    viewModel.toggle(day: 2)
    #expect(!viewModel.canSave)
    viewModel.setEnabled(false)
    #expect(viewModel.canSave)
    await viewModel.save()
    #expect(await repository.stored?.enabled == false)
  }

  @Test func aDoubleSaveWritesOnce() async {
    let repository = FakeNotificationSchedules(office)
    let viewModel = await makeViewModel(repository)
    viewModel.setStart(600)
    async let first: Void = viewModel.save()
    async let second: Void = viewModel.save()
    _ = await (first, second)
    #expect(await repository.saveCount == 1)
  }

  @Test func theLoopEndsWhenCancelledAndNeverStartsInTheBackground() async {
    let repository = FakeNotificationSchedules(office)
    let viewModel = await makeViewModel(repository)
    let before = await repository.reads
    await viewModel.run(isActive: false)
    #expect(await repository.reads == before)
    let running = Task { await viewModel.run(isActive: true, every: .milliseconds(1)) }
    while await repository.reads < before + 3 { await Task.yield() }
    running.cancel()
    await running.value
    let after = await repository.reads
    for _ in 0..<100 { await Task.yield() }
    #expect(await repository.reads == after)
  }
}
