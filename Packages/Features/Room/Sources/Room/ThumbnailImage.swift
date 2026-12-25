import Domain
import UIKit

struct ThumbnailImage: Sendable {
  let media: MediaReference
  let width: Int
  let height: Int
  let maxPixelSize: Int
  var prefersOriginal = false
  var decode: @Sendable (Data, Int) -> UIImage? = {
    ImageDecoding.thumbnail(data: $0, maxPixelSize: $1)
  }

  @concurrent func load(from repository: any MediaRepository) async -> UIImage? {
    if prefersOriginal, let data = try? await repository.content(media),
      let image = await decoded(data)
    {
      return image
    }
    guard !Task.isCancelled,
      let data = try? await repository.thumbnail(media, width: width, height: height)
    else { return nil }
    return await decoded(data)
  }

  @ImageDecodeWork private func decoded(_ data: Data) -> UIImage? {
    Task.isCancelled ? nil : decode(data, maxPixelSize)
  }
}
