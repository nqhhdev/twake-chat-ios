import Domain
import Foundation
import Observation

@MainActor @Observable
public final class JoinRequestsViewModel {
  public private(set) var requests: [JoinRequest] = []
  public private(set) var canReview = false
  public private(set) var pendingBan: JoinRequest?
  public private(set) var errorMessage: String?
  public let roomId: String

  @ObservationIgnored private let repository: any KnockRequestsRepository
  @ObservationIgnored private let media: any MediaRepository
  @ObservationIgnored private var following: Task<Void, Never>?

  public init(
    roomId: String, repository: any KnockRequestsRepository, media: any MediaRepository
  ) {
    self.roomId = roomId
    self.repository = repository
    self.media = media
  }

  public var showsBanner: Bool { canReview && !requests.isEmpty }

  public var bannerTitle: String {
    localized("\(requests.count) people want to join")
  }

  public func start() {
    guard following == nil else { return }
    following = Task { [weak self, repository, roomId] in
      let canReview = await repository.canReview(roomId: roomId)
      self?.canReview = canReview
      for await next in await repository.requests(roomId: roomId) {
        guard let self else { return }
        self.requests = next
      }
    }
  }

  isolated deinit {
    following?.cancel()
  }

  public func accept(_ request: JoinRequest) async {
    await answer(request) { [repository, roomId] in
      try await repository.accept(id: request.id, roomId: roomId)
    }
  }

  public func decline(_ request: JoinRequest) async {
    await answer(request) { [repository, roomId] in
      try await repository.decline(id: request.id, roomId: roomId)
    }
  }

  public func prepareDeclineAndBan(_ request: JoinRequest) {
    pendingBan = request
  }

  public func cancelDeclineAndBan() {
    pendingBan = nil
  }

  public func confirmDeclineAndBan() async {
    guard let request = pendingBan else { return }
    pendingBan = nil
    await answer(request) { [repository, roomId] in
      try await repository.declineAndBan(id: request.id, roomId: roomId)
    }
  }

  public func markSeen() async {
    await repository.markSeen(roomId: roomId)
  }

  func picture(_ reference: MediaReference) async -> Data? {
    try? await media.thumbnail(reference, width: 96, height: 96)
  }

  private func answer(_ request: JoinRequest, _ call: () async throws -> Void) async {
    errorMessage = nil
    do {
      try await call()
      requests.removeAll { $0.id == request.id }
    } catch {
      errorMessage = localized("Could not answer the request. Please try again.")
    }
  }
}
