import Testing
import UIKit

@testable import Room

struct AlbumPagesTests {
  @Test func theOpenPageAndItsNeighboursStay() {
    #expect(AlbumPages.nearby(index: 0, count: 1) == [0])
    #expect(AlbumPages.nearby(index: 0, count: 5) == [0, 1])
    #expect(AlbumPages.nearby(index: 2, count: 5) == [1, 2, 3])
    #expect(AlbumPages.nearby(index: 4, count: 5) == [3, 4])
  }

  @Test func pagingTenPicturesKeepsAtMostThreeDecodedImages() {
    var cache = AlbumImageCache()
    let picture = UIImage()
    for index in 0..<10 {
      cache.focus(index, count: 10)
      for position in 0..<10 {
        cache.remember(picture, at: position, count: 10)
      }
      #expect(cache.count <= 3)
    }
    #expect(cache.count <= 3)
  }
}
