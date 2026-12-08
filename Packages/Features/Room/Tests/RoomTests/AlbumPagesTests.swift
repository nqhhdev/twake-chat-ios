import Testing

@testable import Room

struct AlbumPagesTests {
  @Test func theOpenPageAndItsNeighboursStay() {
    #expect(AlbumPages.nearby(index: 0, count: 1) == [0])
    #expect(AlbumPages.nearby(index: 0, count: 5) == [0, 1])
    #expect(AlbumPages.nearby(index: 2, count: 5) == [1, 2, 3])
    #expect(AlbumPages.nearby(index: 4, count: 5) == [3, 4])
  }
}
