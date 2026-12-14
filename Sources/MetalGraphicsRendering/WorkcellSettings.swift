import Foundation
import simd

/// Authored inputs only. Solver rows, the two-way reaction pass and meshes
/// are rebuilt locally and never serialized into an editable scene.
public struct WorkcellSettings: Equatable, Codable, Sendable {
  public var mass: Float = 1
  public var grip: Float = 38
  public var hold: Float = 32
  public var impulse: Float = 5
  public var tick = 500
  public var release: Int?
  public var tether: Float = 0.18
  public var payloadID: UUID?
  // Missing fields in earlier editable scenes retain the original block and a full grasp.
  public var size: Float?
  public var friction: Float?
  public var curl: [SIMD3<Float>]?
  public var automaticClosure: Bool?
  public var side: Float { size ?? 0.18 }
  public var coefficient: Float { friction ?? 1.1 }
  public var limits: [SIMD3<Float>] { curl ?? Array(repeating: .one, count: 5) }
  public var automatic: Bool { automaticClosure ?? true }
  public init() {}
  public func validate() throws {
    guard (0.09...0.18).contains(side), (0...2).contains(coefficient),
      limits.count == 5, limits.allSatisfy({ v in
        (0...1).contains(v.x) && (0...1).contains(v.y) && (0...1).contains(v.z)
      })
    else { throw StudioError.invalid("Use a 9–18 cm block, friction 0–2 and five joint triples in 0–1.") }
    guard (0.1...8).contains(mass), (0...120).contains(grip), (0...120).contains(hold),
      (-20...20).contains(impulse), (0...719).contains(tick),
      (360...720).contains(release ?? 720), (0...1).contains(tether)
    else { throw StudioError.invalid("Invalid workcell load, grip, tether, push or release.") }
  }
}
extension MotionRig {
  public var workcellInput: WorkcellSettings? {
    kind == .workcell ? workcell ?? WorkcellSettings() : nil
  }
  var workcellBounds: (min: SIMD3<Float>, max: SIMD3<Float>)? {
    kind == .workcell ? ([-2.18,0,-0.6],[2.65,2.25,0.6]) : nil
  }
}
