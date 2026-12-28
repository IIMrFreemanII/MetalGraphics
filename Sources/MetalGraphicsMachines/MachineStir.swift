import Foundation
import simd

/// What a machine does to the air around it at a tick: what of it is in the way, what its tyres rub off, and what comes out of its exhaust still burning. Metres, seconds and
/// grams, in the ground's space, as a `Scuff`. Whoever works out smoke and fire asks for it; nothing that the machine does depends on it.
public struct MachineStir: Equatable, Sendable {
  /// Something solid that goes through the air.
  public struct Body: Equatable, Sendable {
    public enum Form: Equatable, Sendable {
      case box(half: SIMD3<Float>)
      /// Its axle goes along y.
      case wheel(radius: Float, half: Float)
    }
    public var form: Form
    /// Its middle, and how that goes.
    public var place, speed: SIMD3<Float>
    public var turn: simd_quatf
    /// Radians a second around the axes of the ground's space.
    public var spin: SIMD3<Float>
  }
  /// Burning gas at the open end of an exhaust.
  public struct Jet: Equatable, Sendable {
    public var place, speed: SIMD3<Float>
    /// Where it flies to, of length 1.
    public var way: SIMD3<Float>
    public var radius: Float
    /// Of fuel and air together, in the tick. For a moment after a bang it is 0, and gas alone comes out.
    public var grams: Float
  }
  public struct Water: Equatable, Sendable {
    /// Millimetres.
    public var depth: Float
    /// Metres of each tyre's width that push it out of the way.
    public var width: Float
  }
  /// The frame of a vehicle and its wheels. None of a machine that stands.
  public var bodies = [Body]()
  /// By corner.
  public var scuffs = [Scuff]()
  /// Metres a second of its frame.
  public var speed = SIMD3<Float>.zero
  public var jet: Jet?
  /// The water that stands on all of its road. Nil for what drives on none that could be wet.
  public var water: Water?

  /// The same in another space, whose axes may be of another length, but all alike.
  public func placed(by m: simd_float4x4) -> MachineStir {
    let scale = simd_length(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z))
    guard scale > 0 else { return self }
    let axes = simd_float3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z), SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z), SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
    let turn = simd_quatf(simd_float3x3(columns: (axes.columns.0 / scale, axes.columns.1 / scale, axes.columns.2 / scale))).normalized
    func at(_ p: SIMD3<Float>) -> SIMD3<Float> { axes * p + SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z) }
    var next = self
    next.speed = axes * speed
    for i in bodies.indices {
      let b = bodies[i]
      let form: Body.Form = switch b.form {
      case .box(let half): .box(half: half * scale)
      case .wheel(let radius, let half): .wheel(radius: radius * scale, half: half * scale)
      }
      next.bodies[i] = Body(form: form, place: at(b.place), speed: axes * b.speed, turn: (turn * b.turn).normalized, spin: turn.act(b.spin))
    }
    for i in scuffs.indices where scuffs[i].touches {
      func flat(_ v: SIMD2<Float>) -> SIMD2<Float> { let w = turn.act([v.x, 0, v.y]); return [w.x, w.z] }
      next.scuffs[i] = Scuff(at: at(scuffs[i].at), burns: scuffs[i].burns, ahead: flat(scuffs[i].ahead), slides: scale * flat(scuffs[i].slides))
    }
    next.water?.width *= scale
    if let j = jet { next.jet = Jet(place: at(j.place), speed: axes * j.speed, way: turn.act(j.way), radius: scale * j.radius, grams: j.grams) }
    return next
  }
}

extension AfterBurn {
  /// How much of a bang gets out of the open end, and after how many seconds. The pipe cools a flame, and wool takes most of the rest.
  static func gets(out pipe: MachineVoice.Engine, silenced: Bool) -> (share: Double, after: Double, tube: MachineVoice.Tube) {
    let first = pipe.pipes.firstIndex { $0.can != nil } ?? pipe.pipes.count, tubes = silenced ? pipe.pipes[...] : pipe.pipes[..<max(1, first)]
    let long = tubes.reduce(0) { $0 + $1.length }
    return (exp(-long / 0.9) * (silenced && first < pipe.pipes.count ? 0.5 : 1), long / 400, tubes.last ?? pipe.header)
  }
}
