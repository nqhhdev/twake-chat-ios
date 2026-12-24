import Testing

@testable import MatrixData

struct ElementCallReadinessTests {
  private actor Source {
    private var misses: Int

    init(misses: Int) { self.misses = misses }

    func next() -> Int? {
      guard misses > 0 else { return 1 }
      misses -= 1
      return nil
    }
  }

  @Test func theClientIsWaitedFor() async {
    let source = Source(misses: 2)
    let found = await ElementCallProxy.whenReady(within: .seconds(60), every: .zero) {
      await source.next()
    }
    #expect(found == 1)
  }

  @Test func theWaitGivesUpWhenNoClientComes() async {
    let source = Source(misses: 2)
    let found = await ElementCallProxy.whenReady(within: .zero, every: .zero) {
      await source.next()
    }
    #expect(found == nil)
  }
}
