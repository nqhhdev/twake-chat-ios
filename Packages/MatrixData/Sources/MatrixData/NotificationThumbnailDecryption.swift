import CommonCrypto
import CryptoKit
import Domain
import Foundation

public enum NotificationThumbnailDecryption {
  static let chunkSize = 64 * 1024

  struct Failure: Error {}

  public static func decrypt(
    _ input: URL, to output: URL, with decryption: NotificationThumbnail.Decryption
  ) throws {
    let reader = try FileHandle(forReadingFrom: input)
    defer { try? reader.close() }
    var hash = SHA256()
    try read(reader) { hash.update(data: $0) }
    guard Data(hash.finalize()) == decryption.sha256 else { throw Failure() }
    try reader.seek(toOffset: 0)
    let writer = try FileHandle(forWritingTo: output)
    defer { try? writer.close() }
    var created: CCCryptorRef?
    let status = decryption.key.withUnsafeBytes { key in
      decryption.iv.withUnsafeBytes { iv in
        CCCryptorCreateWithMode(
          CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
          CCPadding(ccNoPadding), iv.baseAddress, key.baseAddress, key.count, nil, 0, 0,
          CCModeOptions(0), &created)
      }
    }
    guard status == kCCSuccess, let cryptor = created else { throw Failure() }
    defer { CCCryptorRelease(cryptor) }
    var plain = [UInt8](repeating: 0, count: chunkSize)
    try read(reader) { chunk in
      var moved = 0
      let status = chunk.withUnsafeBytes { bytes in
        CCCryptorUpdate(cryptor, bytes.baseAddress, bytes.count, &plain, plain.count, &moved)
      }
      guard status == kCCSuccess else { throw Failure() }
      try writer.write(contentsOf: plain[..<moved])
    }
  }

  private static func read(_ handle: FileHandle, _ body: (Data) throws -> Void) throws {
    while try autoreleasepool(invoking: {
      guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { return false }
      try body(chunk)
      return true
    }) {}
  }
}
