import MetalGraphicsMachines
import simd

/// What a vehicle has left behind where it is shown: marks on the road. Never saved.
public struct RoadTraces: Equatable, Sendable {
  let trail: SkidTrail
  /// How many of the trail's marks there are by now.
  public let marks: Int
  /// From the ground's space, in metres, into the scene.
  let place: simd_float4x4

  /// The marks, in the order in which they came.
  public var pieces: [SkidMark] {
    var all = [SkidMark]()
    trail.read(0..<marks) { all = Array($0) }
    return all
  }

  public static func == (a: Self, b: Self) -> Bool { a.trail === b.trail && a.marks == b.marks && a.place == b.place }
}
