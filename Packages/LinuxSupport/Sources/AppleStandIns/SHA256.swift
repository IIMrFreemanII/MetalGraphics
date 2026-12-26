public import Foundation

/// `CryptoKit`'s SHA-256 (FIPS 180-4).
public struct SHA256: Sendable {
  public struct Digest: Sequence, Hashable, Sendable {
    fileprivate let bytes: SIMD32<UInt8>

    public func makeIterator() -> IndexingIterator<[UInt8]> { unsafe withUnsafeBytes { unsafe [UInt8]($0) }.makeIterator() }
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
      try Swift.withUnsafeBytes(of: bytes) { try unsafe body($0) }
    }
    public static func == <D: DataProtocol>(digest: Digest, data: D) -> Bool { digest.elementsEqual(data) }
  }

  private var state = SIMD8<UInt32>(0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19)
  /// The bytes that do not fill a block yet.
  private var tail = SIMD64<UInt8>()
  private var length: UInt64 = 0

  public init() {}

  public static func hash<D: DataProtocol>(data: D) -> Digest {
    var hash = SHA256()
    hash.update(data: data)
    return hash.finalize()
  }

  public mutating func update<D: DataProtocol>(data: D) {
    for region in data.regions { unsafe region.withUnsafeBytes { unsafe update(bufferPointer: $0) } }
  }

  public mutating func update(bufferPointer: UnsafeRawBufferPointer) {
    guard var at = bufferPointer.baseAddress else { return }
    var left = bufferPointer.count
    let held = Int(length % 64)
    length &+= UInt64(left)
    if held > 0 {
      let take = min(64 - held, left)
      withUnsafeMutableBytes(of: &tail) { unsafe $0.baseAddress!.advanced(by: held).copyMemory(from: at, byteCount: take) }
      unsafe at = at.advanced(by: take)
      left -= take
      guard held + take == 64 else { return }
      let block = tail
      withUnsafeBytes(of: block) { unsafe Self.compress(&state, $0.baseAddress!, blocks: 1) }
    }
    unsafe Self.compress(&state, at, blocks: left / 64)
    let rest = left % 64
    if rest > 0 { withUnsafeMutableBytes(of: &tail) { unsafe $0.baseAddress!.copyMemory(from: at.advanced(by: left - rest), byteCount: rest) } }
  }

  public func finalize() -> Digest {
    var copy = self
    var end = [UInt8](repeating: 0, count: (length % 64 < 56 ? 64 : 128) - Int(length % 64))
    end[0] = 0x80
    let bits = length &* 8
    for i in 0..<8 { end[end.count - 1 - i] = UInt8(truncatingIfNeeded: bits >> (8 * i)) }
    copy.update(data: end)
    var bytes = SIMD32<UInt8>()
    for i in 0..<32 { bytes[i] = UInt8(truncatingIfNeeded: copy.state[i / 4] >> (24 - 8 * (i % 4))) }
    return Digest(bytes: bytes)
  }

  private static let k: [UInt32] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ]

  private static func compress(_ state: inout SIMD8<UInt32>, _ data: UnsafeRawPointer, blocks: Int) {
    guard blocks > 0 else { return }
    @inline(__always) func turn(_ x: UInt32, _ n: UInt32) -> UInt32 { x &>> n | x &<< (32 &- n) }
    withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 64) { w in
      k.withUnsafeBufferPointer { k in
        for block in 0..<blocks {
          for i in 0..<16 { unsafe w[i] = UInt32(bigEndian: data.loadUnaligned(fromByteOffset: block &* 64 &+ i &* 4, as: UInt32.self)) }
          for i in 16..<64 {
            let x = unsafe w[i &- 15], y = unsafe w[i &- 2]
            let low = turn(x, 7) ^ turn(x, 18) ^ (x &>> 3), high = turn(y, 17) ^ turn(y, 19) ^ (y &>> 10)
            unsafe w[i] = w[i &- 16] &+ low &+ w[i &- 7] &+ high
          }
          var a = state[0], b = state[1], c = state[2], d = state[3], e = state[4], f = state[5], g = state[6], h = state[7]
          for i in 0..<64 {
            let one = h &+ (turn(e, 6) ^ turn(e, 11) ^ turn(e, 25)) &+ ((e & f) ^ (~e & g)) &+ (unsafe k[i] &+ w[i])
            let two = (turn(a, 2) ^ turn(a, 13) ^ turn(a, 22)) &+ ((a & b) ^ (a & c) ^ (b & c))
            (h, g, f, e, d, c, b, a) = (g, f, e, d &+ one, c, b, a, one &+ two)
          }
          state &+= SIMD8(a, b, c, d, e, f, g, h)
        }
      }
    }
  }
}
