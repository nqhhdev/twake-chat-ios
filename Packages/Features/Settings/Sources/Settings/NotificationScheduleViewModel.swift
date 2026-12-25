import Domain
import Foundation

@MainActor
@Observable
public final class NotificationScheduleViewModel {
  public private(set) var isAvailable = false
  public private(set) var draft: NotificationSchedule
  public private(set) var saved: NotificationSchedule?
  public private(set) var isSaving = false
  public private(set) var errorMessage: String?
  private var changedElsewhere = false
  public private(set) var date: Date

  @ObservationIgnored private let userId: String
  @ObservationIgnored private let capabilities: any ServerCapabilitiesRepository
  @ObservationIgnored private let repository: any NotificationScheduleRepository
  @ObservationIgnored private let now: @MainActor () -> Date
  @ObservationIgnored private let timeZone: @MainActor () -> TimeZone
  @ObservationIgnored private var saves = 0

  public init(
    userId: String, capabilities: any ServerCapabilitiesRepository,
    repository: any NotificationScheduleRepository,
    now: @escaping @MainActor () -> Date = { Date() },
    timeZone: @escaping @MainActor () -> TimeZone = { .current }
  ) {
    self.userId = userId
    self.capabilities = capabilities
    self.repository = repository
    self.now = now
    self.timeZone = timeZone
    draft = .proposal(timeZone: timeZone().identifier)
    date = now()
  }

  public var deviceTimeZone: String { timeZone().identifier }

  public var otherTimeZone: String? {
    guard let saved, saved.timeZone != deviceTimeZone else { return nil }
    return saved.timeZone
  }

  public var hasUnsavedEdits: Bool {
    let baseline = self.baseline
    return draft.enabled != baseline.enabled || draft.days != baseline.days
      || draft.start != baseline.start || draft.end != baseline.end
  }

  public var canSave: Bool {
    !isSaving && (!draft.enabled || !draft.days.isEmpty)
      && (hasUnsavedEdits || otherTimeZone != nil)
  }

  public var showsRemoteChange: Bool { changedElsewhere && hasUnsavedEdits }

  public func status(locale: Locale) -> String? {
    saved?.statusText(at: date, locale: locale)
  }

  private var baseline: NotificationSchedule {
    saved ?? .proposal(timeZone: deviceTimeZone)
  }

  public func run(isActive: Bool, every interval: Duration = .seconds(2)) async {
    guard isActive else { return }
    isAvailable = await capabilities.current().twakeChat.quietHoursEnabled
    guard isAvailable else { return }
    while !Task.isCancelled {
      await refresh()
      do { try await Task.sleep(for: interval) } catch { return }
    }
  }

  public func refresh() async {
    guard isAvailable else { return }
    date = now()
    let savesBefore = saves
    let remote = await repository.schedule(for: userId)
    guard !isSaving, saves == savesBefore, remote != saved else { return }
    let keepsEdits = hasUnsavedEdits
    saved = remote
    changedElsewhere = keepsEdits
    if !keepsEdits { draft = baseline }
  }

  public func setEnabled(_ enabled: Bool) {
    draft.enabled = enabled
  }

  public func toggle(day: Int) {
    draft.days.formSymmetricDifference([day])
  }

  public func setStart(_ minutes: Int) {
    draft.start = minutes
  }

  public func setEnd(_ minutes: Int) {
    draft.end = minutes
  }

  public func save() async {
    guard canSave else { return }
    var value = draft
    value.timeZone = deviceTimeZone
    isSaving = true
    errorMessage = nil
    defer { isSaving = false }
    do {
      try await repository.save(value, for: userId)
      saves += 1
      saved = value
      draft = value
      changedElsewhere = false
      date = now()
    } catch {
      errorMessage = localized("Could not save the schedule. Your changes are still here.")
    }
  }
}
