import Foundation
import MetalGraphicsGeometry

/// What the node `varied` makes its number from.
enum Variation {
  /// A bijection (the last step of MurmurHash3), so two copies of one thing never get the same.
  static func mixed(_ n: UInt32) -> UInt32 {
    var h = n
    h ^= h >> 16
    h &*= 0x85eb_ca6b
    h ^= h >> 13
    h &*= 0xc2b2_ae35
    h ^= h >> 16
    return h
  }
  /// The same on every machine and in every run.
  static func salt(_ ids: UUID...) -> UInt32 { UInt32(truncatingIfNeeded: PolyID.operation(ids.map(\.uuidString).joined())) }
}

extension SceneObject {
  /// One number for each of its copies, or one for itself: what a `varied` node goes by. They are spread evenly over all 32 bits, and a renderer takes the upper 24. A copy keeps its own when others are added or go.
  public var variedNumbers: [UInt32] {
    let own = family ?? Variation.salt(id)
    guard let copies = mesh?.copies else { return [Variation.mixed(own)] }
    if case .placed(let places) = copies { return (0..<places.count).map { Variation.mixed(own ^ places.name($0)) } }
    return (0..<copies.count).map { Variation.mixed(own ^ UInt32($0)) }
  }
}
