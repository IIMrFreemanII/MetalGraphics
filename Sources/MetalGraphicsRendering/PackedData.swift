import Compression
import Foundation

/// Data that could not be packed or unpacked.
public struct PackedDataError: LocalizedError {
  public let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

extension Data {
  /// Made smaller, in the format of `NSData.compressed(using:)`, which other systems do not have.
  public func packed(_ algorithm: compression_algorithm = COMPRESSION_LZFSE) throws -> Data {
    // What does not get smaller may take a little more.
    var made = Data(count: count + count / 64 + 4096)
    let written = made.withUnsafeMutableBytes { out in
      withUnsafeBytes { compression_encode_buffer(out.baseAddress!.assumingMemoryBound(to: UInt8.self), out.count, $0.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(out.baseAddress!.assumingMemoryBound(to: UInt8.self)), count, nil, algorithm) }
    }
    guard written > 0 else { throw PackedDataError("The data could not be packed.") }
    return made.prefix(written)
  }

  /// What `packed` was given. It takes at most `limit` bytes.
  public func unpacked(_ algorithm: compression_algorithm = COMPRESSION_LZFSE, limit: Int = 1 << 31) throws -> Data {
    var room = Swift.max(4 * count, 1 << 16)
    while true {
      var made = Data(count: room)
      let written = made.withUnsafeMutableBytes { out in
        withUnsafeBytes { from in
          from.isEmpty ? 0 : compression_decode_buffer(out.baseAddress!.assumingMemoryBound(to: UInt8.self), out.count, from.bindMemory(to: UInt8.self).baseAddress!, from.count, nil, algorithm)
        }
      }
      // Too small a room comes back full, but from LZMA empty, as for damaged data.
      guard written > 0 || (algorithm == COMPRESSION_LZMA && !isEmpty && room < Swift.min(limit, 1 << 28)) else { throw PackedDataError("The packed data is damaged.") }
      if (1..<room).contains(written) { return made.prefix(written) }
      guard room < limit else { throw PackedDataError("The packed data is too large.") }
      room *= 4
    }
  }
}

extension UUID {
  /// Itself as a key of an `NSCache`.
  var key: NSUUID { withUnsafeBytes(of: uuid) { NSUUID(uuidBytes: $0.bindMemory(to: UInt8.self).baseAddress!) } }
}
