import MetalGraphicsCore
/// 64-bit hashing for ids and cache keys: a wyhash-style mix over bytes, seeded, so an id is the
/// hash of its key under its parent's id. Not cryptographic; fast on short labels.
@usableFromInline
enum IDHash {
  @usableFromInline static let p0: UInt64 = 0xa076_1d64_78bd_642f
  @usableFromInline static let p1: UInt64 = 0xe703_7ed1_a0b4_28db
  @usableFromInline static let p2: UInt64 = 0x8ebc_6af0_9c88_c6e3

  @inlinable
  static func mix(_ a: UInt64, _ b: UInt64) -> UInt64 {
    let product = a.multipliedFullWidth(by: b)
    return product.high ^ product.low
  }

  /// `bytes` hashed under `seed`.
  @inlinable
  static func hash(_ bytes: UnsafeRawBufferPointer, seed: UInt64) -> UInt64 {
    var h = seed ^ Self.p0
    var i = 0
    let n = bytes.count
    while i + 8 <= n {
      let word = bytes.loadUnaligned(fromByteOffset: i, as: UInt64.self)
      h = Self.mix(h ^ word, Self.p1)
      i += 8
    }
    var tail: UInt64 = 0
    var shift: UInt64 = 0
    while i < n {
      tail |= UInt64(bytes[i]) << shift
      shift += 8
      i += 1
    }
    h = Self.mix(h ^ tail ^ UInt64(truncatingIfNeeded: n), Self.p2)
    return h == 0 ? 1 : h
  }

  /// `value` hashed under `seed`: a loop index, a row's id.
  @inlinable
  static func hash(_ value: UInt64, seed: UInt64) -> UInt64 {
    let h = Self.mix(seed ^ Self.p0, value ^ Self.p1)
    return h == 0 ? 1 : h
  }
}
