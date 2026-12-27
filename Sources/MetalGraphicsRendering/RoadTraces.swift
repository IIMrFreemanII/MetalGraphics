import MetalGraphicsMachines
import simd

/// The marks that a vehicle's tyres leave on the road where it is shown. Never saved.
public struct RoadTraces: Equatable, Sendable {
  public let trail: SkidTrail
  /// How many of the trail's marks there are by now.
  public let marks: Int
  /// From the ground's space, in metres, into the scene.
  public let place: simd_float4x4

  /// The marks, in the order in which they came.
  public var pieces: [SkidMark] {
    var all = [SkidMark]()
    trail.read(0..<marks) { all = Array($0) }
    return all
  }

  public static func == (a: Self, b: Self) -> Bool { a.trail === b.trail && a.marks == b.marks && a.place == b.place }
}
