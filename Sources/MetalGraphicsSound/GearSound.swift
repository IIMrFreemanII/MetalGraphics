import Foundation
import MetalGraphicsMachines
import simd

/// What shakes a housing from inside: teeth that pass a load on, dogs that strike and rub, cones and plates that slip.
///
/// Two gears hum because the teeth in contact are now more and now fewer. How much that changes follows from how they are cut: the share of a tooth's pitch over
/// which they touch along their height, and with slanted teeth along their width (Velex, "Modulation of mesh stiffness", formula 26). The wheels are too heavy
/// to follow it at once, so the bearings feel it: hardly when they turn slowly, wholly once the teeth pass faster than the wheels can swing on them.
struct GearSound {
  typealias Notes = CaseSound.Notes
  private struct Mesh {
    /// Columns: the angle of the first gear, and the force between the teeth in N.
    var angle, force: Int
    /// Teeth for a radian of it.
    var teeth: Double
    /// By how much the stiffness changes with the teeth, and with twice to eight times their number.
    var waves: SIMD8<Double>
    /// How the wheels swing on their teeth.
    var k, a1, a2: Double
    var reach: Notes
    /// Kept: two pushes and two swings.
    var at: Int
  }
  /// Something that knocks with its force and hisses while it slips. Columns: the force, and the speeds of both sides.
  private struct Rub {
    var force: Int, speeds: (Int, Int)?
    /// N for each unit of the force that knock, N that rub, and the metres that a radian of slipping goes.
    var knocks, rubs, radius: Double
    var reach: Notes
  }
  private var meshes = [Mesh](), rubs = [Rub]()
  private let noise: SoundNoise
  /// How much of what follows from the teeth's number is left: their tips are ground back a little, so that they take their load softly, which spares the
  /// quick changes most. Chosen.
  private static let relief = SIMD8<Double>(1, 1 / 2, 1 / 3, 1 / 4, 1 / 5, 1 / 6, 1 / 7, 1 / 8) * 0.5
  /// Of the force that rubs, how much shakes: chosen. Dry plates and cones in oil hiss softly, the ends of dogs grate.
  private static let hiss = 0.01, grate = 0.05

  init(_ memory: SoundMemory, _ ear: inout SoundEar, _ model: MachineModel, works: [Int], seed: Int) {
    noise = SoundNoise(memory, seed: seed)
    for (n, i) in works.enumerated() {
      let reach = CaseSound.reach((Double(n) + 0.5) / Double(works.count), seed: seed)
      switch model.couplings[i] {
      case .gears(let g):
        // What both wheels weigh along the line on which the teeth push.
        let weighs = 1 / (g.radii.x * g.radii.x / Self.turns(model.bodies[g.first]) + g.radii.y * g.radii.y / Self.turns(model.bodies[g.second]))
        let hertz = min(0.4 * Air.rate, (g.stiffness / weighs).squareRoot() / (2 * .pi)), w = tan(.pi * hertz / Air.rate), z = max(0.1, g.damping), d = 1 + 2 * z * w + w * w
        meshes.append(
          Mesh(
            angle: ear.hears(.place(g.first)), force: ear.hears(.force(i)), teeth: g.radii.x / g.pitch, waves: Self.waves(g.contactRatio, g.overlap) * Self.relief, k: 1 / d,
            a1: 2 * (w * w - 1) / d, a2: (1 - 2 * z * w + w * w) / d, reach: reach, at: memory.take(4)))
      case .dogs(let d):
        let speeds = (ear.hears(.speed(d.gear)), ear.hears(.speed(d.shaft)))
        rubs.append(Rub(force: ear.hears(.force(i)), speeds: nil, knocks: 2 / d.radius, rubs: 0, radius: 0, reach: reach))
        rubs.append(Rub(force: ear.hears(.faces(i)), speeds: speeds, knocks: 1, rubs: Self.grate, radius: d.radius, reach: reach))
      case .synchro(let s):
        rubs.append(Rub(force: ear.hears(.force(i)), speeds: (ear.hears(.speed(s.gear)), ear.hears(.speed(s.shaft))), knocks: 1, rubs: Self.hiss, radius: 0.03, reach: reach))
      case .clutch(let a, let b, _, _), .pulledClutch(let a, let b, _, _, _):
        rubs.append(Rub(force: ear.hears(.force(i)), speeds: (ear.hears(.speed(a)), ear.hears(.speed(b))), knocks: 0, rubs: Self.hiss / 0.09, radius: 0.09, reach: reach))
      case .notches(let a, _, _):
        rubs.append(Rub(force: ear.hears(.force(i)), speeds: nil, knocks: model.bodies[a].slides ? 1 : 50, rubs: 0, radius: 0, reach: reach))
      default: break
      }
    }
  }

  /// kg·m² about its own axis.
  private static func turns(_ b: MachineBody) -> Double {
    let axis = simd_normalize(b.axis), off = b.center - axis * simd_dot(b.center, axis)
    return max(1e-9, simd_dot(axis, b.inertia * axis) + b.mass * simd_length_squared(off))
  }
  /// The part of the mean stiffness by which that of the teeth swings, for one to eight times their number.
  static func waves(_ along: Double, _ across: Double) -> SIMD8<Double> {
    func sinc(_ x: Double) -> Double { abs(x) < 1e-9 ? 1 : sin(.pi * x) / (.pi * x) }
    var w = SIMD8<Double>.zero
    for k in 1...8 { w[k - 1] = 2 * sinc(Double(k) * along) * sinc(Double(k) * across) }
    return w
  }

  /// Adds the pushes on the housing, in N, to every sample of a span.
  func play(_ m: UnsafeMutablePointer<Double>, _ span: SoundSpan, into pushes: UnsafeMutablePointer<Notes>) {
    for g in meshes {
      let s = m + g.at
      let quiet = span.quiet(g.force)
      if quiet, abs(s[2]) + abs(s[3]) < 1e-3 {
        for i in 0..<4 { s[i] = 0 }
        continue
      }
      // What is faster than the samples is left out, before it comes back as something slow.
      let pace = abs(span.rows.2[g.angle] - span.rows.1[g.angle]) * g.teeth / max(span.seconds, 1e-12)
      var waves = g.waves
      for k in 0..<8 { waves[k] *= min(1, max(0, 10 - Double(k + 1) * pace / (0.045 * Air.rate))) }
      for i in 0..<span.count {
        let load = span.value(g.force, i), passed = span.value(g.angle, i) * g.teeth, turn = (passed - passed.rounded()) * 2 * .pi
        let c = 2 * cos(turn)
        // The cosines of one to eight times the angle, each from the two before.
        var c0 = 1.0, c1 = c / 2, wave = 0.0
        for k in 0..<8 {
          wave += waves[k] * c1
          (c0, c1) = (c1, c * c1 - c0)
        }
        let x = load * wave, y = g.k * (x - 2 * s[0] + s[1]) - g.a1 * s[2] - g.a2 * s[3]
        (s[1], s[0], s[3], s[2]) = (s[0], x, s[2], y)
        pushes[i] += g.reach * Float(load + y)
      }
    }
    for r in rubs where !span.quiet(r.force) {
      for i in 0..<span.count {
        let force = span.value(r.force, i)
        var push = force * r.knocks
        if let (a, b) = r.speeds {
          let slips = abs(span.value(a, i) - span.value(b, i)) * r.radius
          push += force * r.rubs * min(1, slips) * noise.next(m)
        }
        pushes[i] += r.reach * Float(push)
      }
    }
  }
}
