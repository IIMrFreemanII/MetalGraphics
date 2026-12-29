import Foundation
import MetalGraphicsGeometry

/// What the node `varied` makes its number from.
enum Variation {
  /// The same on every machine and in every run.
  static func salt(_ ids: UUID...) -> UInt32 { salt(ids) }
  static func salt(_ ids: [UUID]) -> UInt32 { UInt32(truncatingIfNeeded: PolyID.operation(ids.map(\.uuidString).joined())) }
}

extension SceneObject {
  /// One number for each of its copies, or one for itself: what a `varied` node goes by. They are spread evenly over all 32 bits, and a renderer takes the upper 24. A copy keeps its own when others are added or go.
  public var variedNumbers: [UInt32] {
    let own = family ?? Variation.salt(id)
    guard let copies = mesh?.copies else { return [CopyPlaces.spread(own)] }
    if case .placed(let places) = copies { return (0..<places.count).map { CopyPlaces.spread(own ^ places.name($0)) } }
    return (0..<copies.count).map { CopyPlaces.spread(own ^ UInt32($0)) }
  }

  /// For an object of a `CopyGroup`: one number for each of its own copies, one when it has none. A renderer gets the number of the copy at place i as `CopyPlaces.spread(salt ^ places.name(i))`,
  /// which is what `variedNumbers` gives for the multiplied out object, in the same order.
  public var variedSalts: [UInt32] {
    let own = family ?? Variation.salt(id)
    guard let copies = mesh?.copies else { return [own] }
    if case .placed(let places) = copies { return (0..<places.count).map { own ^ CopyPlaces.spread(places.name($0)) } }
    return (0..<copies.count).map { own ^ CopyPlaces.spread(UInt32($0)) }
  }
}
