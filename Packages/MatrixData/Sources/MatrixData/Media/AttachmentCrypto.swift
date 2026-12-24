import CommonCrypto
import CryptoKit
import Domain
import Foundation

enum AttachmentCrypto {
  struct Encrypted {
    let data: Data
    let key: Data
    let iv: Data

    func file(url: String) -> [String: Any] {
      AttachmentCrypto.fileObject(url: url, key: key, iv: iv, sha256: Data(SHA256.hash(data: data)))
    }
  }

  struct EncryptedFile {
    let key: Data
    let iv: Data
    let sha256: Data

    func file(url: String) -> [String: Any] {
      AttachmentCrypto.fileObject(url: url, key: key, iv: iv, sha256: sha256)
    }
  }

  enum Failure: Error {
    case cipher
    case incomplete
  }

  static let chunkSize = 1 << 20

  static func encrypt(_ plain: Data, key: Data, iv: Data) throws -> Encrypted {
    Encrypted(data: try ctr(plain, key: key, iv: iv), key: key, iv: iv)
  }

  static func encrypt(file source: URL, to destination: URL) throws -> EncryptedFile {
    var key = Data(count: 32)
    var nonce = Data(count: 8)
    guard
      key.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) })
        == errSecSuccess,
      nonce.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) })
        == errSecSuccess
    else { throw Failure.cipher }
    return try encrypt(file: source, to: destination, key: key, iv: nonce + Data(count: 8))
  }

  static func encrypt(
    file source: URL, to destination: URL, key: Data, iv: Data, chunkSize: Int = chunkSize,
    didSealChunk: () throws -> Void = {}
  ) throws -> EncryptedFile {
    guard chunkSize > 0 else { throw Failure.cipher }
    let cryptor = try makeCryptor(key: key, iv: iv)
    defer { CCCryptorRelease(cryptor) }
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    let length = try input.seekToEnd()
    try input.seek(toOffset: 0)
    let path = destination.path(percentEncoded: false)
    guard
      FileManager.default.createFile(
        atPath: path, contents: nil, attributes: OutgoingFiles.protection)
    else {
      throw Failure.incomplete
    }
    var isComplete = false
    defer { if !isComplete { try? FileManager.default.removeItem(at: destination) } }
    let output = try FileHandle(forWritingTo: destination)
    defer { try? output.close() }
    var hash = SHA256()
    var written: UInt64 = 0
    var isAtEnd = false
    while !isAtEnd {
      try Task.checkCancellation()
      try autoreleasepool {
        guard let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty else {
          isAtEnd = true
          return
        }
        let sealed = try update(cryptor, with: chunk)
        try output.write(contentsOf: sealed)
        hash.update(data: sealed)
        written += UInt64(sealed.count)
        try didSealChunk()
      }
    }
    guard written == length else { throw Failure.incomplete }
    try output.close()
    isComplete = true
    return EncryptedFile(key: key, iv: iv, sha256: Data(hash.finalize()))
  }

  static func ctr(_ input: Data, key: Data, iv: Data) throws -> Data {
    let cryptor = try makeCryptor(key: key, iv: iv)
    defer { CCCryptorRelease(cryptor) }
    return try update(cryptor, with: input)
  }

  private static func makeCryptor(key: Data, iv: Data) throws -> CCCryptorRef {
    guard key.count == 32, iv.count == 16 else { throw Failure.cipher }
    var cryptor: CCCryptorRef?
    let created = key.withUnsafeBytes { keyBytes in
      iv.withUnsafeBytes { ivBytes in
        CCCryptorCreateWithMode(
          CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
          CCPadding(ccNoPadding), ivBytes.baseAddress, keyBytes.baseAddress, key.count, nil, 0, 0,
          CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
      }
    }
    guard created == kCCSuccess, let cryptor else { throw Failure.cipher }
    return cryptor
  }

  private static func update(_ cryptor: CCCryptorRef, with input: Data) throws -> Data {
    guard !input.isEmpty else { return Data() }
    var output = Data(count: input.count)
    var moved = 0
    let updated = output.withUnsafeMutableBytes { outBytes in
      input.withUnsafeBytes { inBytes in
        CCCryptorUpdate(
          cryptor, inBytes.baseAddress, input.count, outBytes.baseAddress, input.count, &moved)
      }
    }
    guard updated == kCCSuccess, moved == input.count else { throw Failure.cipher }
    return output
  }

  private static func fileObject(url: String, key: Data, iv: Data, sha256: Data) -> [String: Any] {
    [
      "url": url,
      "key": [
        "kty": "oct", "key_ops": ["encrypt", "decrypt"], "alg": "A256CTR", "k": base64URL(key),
        "ext": true,
      ],
      "iv": unpadded(iv.base64EncodedString()),
      "hashes": ["sha256": unpadded(sha256.base64EncodedString())],
      "v": "v2",
    ]
  }

  static func unpadded(_ base64: String) -> String {
    base64.replacingOccurrences(of: "=", with: "")
  }

  static func base64URL(_ data: Data) -> String {
    unpadded(data.base64EncodedString())
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
  }
}
