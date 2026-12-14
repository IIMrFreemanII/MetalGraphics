import Foundation
import MetalGraphicsPhysics
import simd

/// Editable controls independent of geometry topology. No executable code
/// or derived poses are stored in a scene.
public struct BodyDynamics: Codable, Sendable, Equatable {
  public var flex: Float = 0.56, extend: Float = 0.18, load: Float = 2.5, routing: Float = 0.037,
    force: Float = 620, passive: Float = 0.55
  public var contactsEnabled: Bool?
  public var limbContacts: Bool?
  public var impulse: Float = 0
  public var tick = 120
  public var travel = true, receive = false, terrain = true
  public var trot: Float = 2.5, ground: Float = 0.044, head: Float = 0.35, wag: Float = 0.65,
    pace: Float = 1, phase: Float = 0
  public init() {}
  func validate() throws {
    guard (0...1).contains(flex), (0...1).contains(extend), (0...5).contains(load),
      (0.015...0.055).contains(routing), (0...1200).contains(force), (0...1).contains(passive),
      abs(impulse) <= 20, (0...720).contains(tick),
      (0...6).contains(trot), (0...0.075).contains(ground), abs(head) <= 1, (0...1).contains(wag),
      (0.6...1.8).contains(pace), (0...1).contains(phase)
    else { throw StudioError.invalid("Body control outside its valid range.") }
  }
}
public struct BodySample: Sendable {
  public var secondary: SecondarySample?
  public var response = "standing"
  public var root = SIMD3<Float>.zero
  public var feet = [SIMD3<Float>](), joints = [SIMD3<Float>](), contacts = [Bool](),
    clearance = [Float]()
  public var sockets = [String: SIMD3<Float>]()
  public var angles = [Float](), torques = [Float](), activations = [SIMD2<Float>](),
    bulges = [Float]()
  public var blend: Float = 0, headAngle: Float = 0, tailAngle: Float = 0
  public var reachError: Float = 0
  public var received = false
  public var elbow: MuscleSample?
  public var pair: TendonPair?
  public var prepared = false
  var palette = [SkinMatrix]()
  var rotations = [String: simd_quatf]()
  var limbs = [BodyLimb: LimbFrame]()
  public func limb(_ key: BodyLimb) -> LimbFrame? { limbs[key] }
  mutating func socket(_ key: String, _ p: SIMD3<Float>, _ q: simd_quatf = identityQ) {
    sockets[key] = p
    rotations[key] = q
  }
}
let identityQ = simd_quatf(angle: 0, axis: [1, 0, 0])
func skinPose(
  _ anchor: SIMD3<Float>, _ position: SIMD3<Float>, _ rotation: simd_quatf, _ bulge: Float = 0
) -> SkinMatrix {
  var m = simd_float4x4(rotation)
  m.columns.3 = SIMD4(position - rotation.act(anchor), 1)
  return SkinMatrix(m, bulge)
}
func smoothStep(_ x: Float) -> Float {
  let u = min(1, max(0, x))
  return u * u * (3 - 2 * u)
}
extension GeneratorInstance {
  public var isQuadruped: Bool { definition.geometry.recipe?.source == .quadruped }
  public var bodySockets: [String] {
    if isBiped { return ["leftHand", "rightHand", "head", "back"] }
    if isQuadruped { return ["head", "back", "tail"] }
    return []
  }
  func validateBody() throws {
    try secondary?.validate(self)
    if let dynamics {
      try dynamics.validate()
      guard
        isBiped || isQuadruped
          || (definition.geometry.recipe?.source == .arm && driven != true
            && abs(dynamics.impulse) <= 2)
      else { throw GeometryInputError.points }
    }
    for (key, socket) in props ?? [:] {
      let t = socket.transform
      guard bodySockets.contains(key), socket.material.isValid, t.scale.min() > 0,
        [t.position, t.rotation, t.scale].allSatisfy({
          $0.isFiniteVector && simd_abs($0).max() <= 10000
        })
      else { throw StudioError.invalid("Invalid generated body socket") }
      try socket.mesh.validate()
    }
  }
}
