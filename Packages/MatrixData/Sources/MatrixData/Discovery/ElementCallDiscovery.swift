import Domain
import Foundation

struct ElementCallDiscovery: Sendable {
  struct Services: Sendable, Equatable {
    let livekitService: URL?
    let widgetURL: URL?
  }

  private let session: URLSession

  init(session: URLSession = .shared) {
    self.session = session
  }

  enum Load<T> {
    case value(T)
    case absent
    case failed
  }

  func services(forUserId userId: String) async -> Services? {
    if case .value(let services) = await load(forUserId: userId) { return services }
    return nil
  }

  func availability(forUserId userId: String) async -> CallAvailability {
    switch await load(forUserId: userId) {
    case .failed: .unknown
    case .absent: .unavailable
    case .value(let services): services.livekitService == nil ? .unavailable : .available
    }
  }

  func load(forUserId userId: String) async -> Load<Services> {
    guard let serverName = userId.split(separator: ":", maxSplits: 1).dropFirst().first,
      let client = URL(string: "https://\(serverName)/.well-known/matrix/client"),
      let element = URL(string: "https://\(serverName)/.well-known/element/element.json")
    else { return .failed }
    async let clientData = fetch(client, as: ClientWellKnown.self)
    async let elementData = fetch(element, as: ElementWellKnown.self)
    switch await clientData {
    case .failed: return .failed
    case .absent: return .absent
    case .value(let wellKnown):
      let livekitService = (wellKnown.rtcFoci ?? []).lazy
        .filter { $0.type == "livekit" }
        .compactMap { $0.serviceURL.flatMap(Self.httpsURL) }
        .first
      let widgetURL: URL?
      if case .value(let elementWellKnown) = await elementData {
        widgetURL = elementWellKnown.call?.widgetURL.flatMap(Self.httpsURL)
      } else {
        widgetURL = nil
      }
      return .value(Services(livekitService: livekitService, widgetURL: widgetURL))
    }
  }

  static func httpsURL(_ text: String) -> URL? {
    guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
      url.scheme?.lowercased() == "https", url.host() != nil
    else { return nil }
    return url
  }

  private func fetch<T: Decodable>(_ url: URL, as type: T.Type) async -> Load<T> {
    do {
      let (data, response) = try await session.data(from: url)
      let status = (response as? HTTPURLResponse)?.statusCode
      if status == 404 { return .absent }
      guard status == 200, let value = try? JSONDecoder().decode(type, from: data) else {
        return .failed
      }
      return .value(value)
    } catch {
      return .failed
    }
  }

  private struct ClientWellKnown: Decodable {
    struct Focus: Decodable {
      let type: String?
      let serviceURL: String?
      enum CodingKeys: String, CodingKey {
        case type
        case serviceURL = "livekit_service_url"
      }
    }
    let rtcFoci: [Focus]?
    enum CodingKeys: String, CodingKey { case rtcFoci = "org.matrix.msc4143.rtc_foci" }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      rtcFoci = try? container.decodeIfPresent([Focus].self, forKey: .rtcFoci)
    }
  }

  private struct ElementWellKnown: Decodable {
    struct Call: Decodable {
      let widgetURL: String?
      enum CodingKeys: String, CodingKey { case widgetURL = "widget_url" }
    }
    let call: Call?
  }
}
