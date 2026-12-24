import MatrixRustSDK
import os

protocol WidgetHandle: AnyObject, Sendable {
  func recv() async -> String?
  func send(msg: String) -> Bool
}

extension WidgetDriverHandle: WidgetHandle {}

final class WidgetPipe: Sendable {
  private struct State {
    var handle: (any WidgetHandle)?
    var isReceiving = false
    var isClosed = false
  }

  private let widgetId: String
  private let state: OSAllocatedUnfairLock<State>

  init(widgetId: String, handle: any WidgetHandle) {
    self.widgetId = widgetId
    state = OSAllocatedUnfairLock(initialState: State(handle: handle))
  }

  var isReceiving: Bool { state.withLock { $0.isReceiving } }

  func send(_ message: String) {
    let handle = state.withLock { $0.isClosed ? nil : $0.handle }
    _ = handle?.send(msg: message)
  }

  func receive() async -> String? {
    let handle = state.withLock { state -> (any WidgetHandle)? in
      guard !state.isClosed else { return nil }
      state.isReceiving = true
      return state.handle
    }
    guard let handle else { return nil }
    let message = await handle.recv()
    let isClosed = state.withLock { state -> Bool in
      state.isReceiving = false
      return state.isClosed
    }
    guard isClosed else { return message }
    release()
    return nil
  }

  func close() {
    let (wasClosed, reader) = state.withLock { state -> (Bool, (any WidgetHandle)?) in
      let wasClosed = state.isClosed
      state.isClosed = true
      return (wasClosed, state.isReceiving ? state.handle : nil)
    }
    guard !wasClosed else { return }
    if let reader {
      _ = reader.send(msg: request("supported_api_versions"))
    } else {
      release()
    }
  }

  private func release() {
    let handle = state.withLock { state -> (any WidgetHandle)? in
      let handle = state.handle
      state.handle = nil
      return handle
    }
    _ = handle?.send(msg: request("get_openid"))
  }

  private func request(_ action: String) -> String {
    """
    {"api":"fromWidget","widgetId":"\(widgetId)","requestId":"close-\(action)",\
    "action":"\(action)","data":{}}
    """
  }
}
