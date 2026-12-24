extension Clock where Duration == Swift.Duration {
  @MainActor
  public func after(
    _ duration: Duration, _ body: @escaping @MainActor () -> Void
  ) -> Task<Void, Never> {
    let deadline = now.advanced(by: duration)
    return Task { @MainActor in
      do { try await sleep(until: deadline, tolerance: nil) } catch { return }
      guard !Task.isCancelled else { return }
      body()
    }
  }
}
