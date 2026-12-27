import MetalGraphicsMachines
import simd

/// What a machine leaves behind where it is shown: marks on the road, smoke over it, and fire at its exhaust. Never saved.
public struct RoadTraces: Equatable, Sendable {
  /// Nil for what stands.
  public let trail: SkidTrail?
  /// How many of the trail's marks there are by now.
  public let marks: Int
  /// What there is of smoke and fire now, in the ground's space.
  public let smoke: [SmokePuff]
  /// The time in seconds while there is smoke, which moves on in itself; else 0.
  public let seconds: Float
  /// From the ground's space, in metres, into the scene.
  public let place: simd_float4x4

  /// The marks, in the order in which they came.
  public var pieces: [SkidMark] {
    var all = [SkidMark]()
    trail?.read(0..<marks) { all = Array($0) }
    return all
  }

  public static func == (a: Self, b: Self) -> Bool { a.trail === b.trail && a.marks == b.marks && a.place == b.place && a.seconds == b.seconds && a.smoke == b.smoke }
}
