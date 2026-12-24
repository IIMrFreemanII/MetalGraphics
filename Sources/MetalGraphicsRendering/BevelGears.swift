import Foundation
import simd

/// A straight bevel gear for two shafts at a right angle. Its z axis runs from the point where both axes meet through the
/// gear to its back. All that is on its teeth points at that point, so one outline on a ball around it says it all; its
/// flanks are the involute of that ball, which passes the turning on evenly. The same value makes the mesh and tells the
/// machine how it runs.
public struct BevelGear: Codable, Equatable, Sendable {
  public var teeth: Int
  /// The teeth of the gear it runs with.
  public var partner: Int
  /// The module at the wide end, the length of the teeth, the hole's radius (0 is solid) and how far the back lies behind
  /// the teeth. In metres.
  public var module, width, bore, back: Float
  /// Degrees.
  public var pressure: Float
  /// The teeth moved outwards, in modules: as much as the partner's are moved inwards.
  public var shift: Float
  /// How much thinner than exact the teeth are, measured around the pitch circle at the wide end.
  public var play: Float
  /// The angle of the middle of the first tooth from the x axis, in degrees.
  public var turn: Float
  public init(
    teeth: Int, partner: Int, module: Float, width: Float, bore: Float = 0, back: Float = 0, pressure: Float = 20, shift: Float = 0, backlash: Float = 0.0001, turn: Float = 0
  ) {
    self.teeth = teeth
    self.partner = partner
    self.module = module
    self.width = width
    self.bore = bore
    self.back = back
    self.pressure = pressure
    self.shift = shift
    self.turn = turn
    play = backlash / 2 / cos(pressure * .pi / 180)
  }

  /// How far the wide end of the teeth is from where the axes meet.
  public var distance: Float { Float(cone.distance) }
  /// The pitch cone's half angle in degrees.
  public var angle: Float { Float(cone.pitch * 180 / .pi) }

  /// Angles from the axis, in radians.
  struct Cone {
    let distance, pitch, base, tip, root, pressure: Double
    /// Half of a tooth around the axis at the pitch cone.
    let half: Double
  }
  var cone: Cone {
    let m = Double(module), z = Double(teeth), a = Double(pressure) * .pi / 180, x = Double(shift)
    let far = m / 2 * (z * z + Double(partner * partner)).squareRoot(), pitch = atan(z / Double(partner))
    return Cone(
      distance: far, pitch: pitch, base: asin(sin(pitch) * cos(a)), tip: pitch + (1 + x) * m / far, root: pitch - (1.25 - x) * m / far, pressure: a,
      half: (.pi / 2 + 2 * x * tan(a) - Double(play) / m) / z)
  }
  /// How far the ball's involute has gone around the axis at an angle from it.
  static func involute(_ angle: Double, _ base: Double) -> Double {
    guard angle > base else { return 0 }
    return acos(min(1, cos(angle) / cos(base))) / sin(base) - acos(min(1, tan(base) / tan(angle)))
  }

  /// Around the ball, tooth by tooth: the angle from the axis, and around it. The first tooth's middle is at 0.
  func outline(flank: Int = 9, fillet: Int = 4) -> [SIMD2<Double>] {
    let c = cone, step = 2 * .pi / Double(teeth), zero = c.half + Self.involute(c.pitch, c.base)
    func half(_ a: Double) -> Double { zero - Self.involute(a, c.base) }
    // The corner at the bottom is round: a quarter of a module, or what the space has.
    let low = max(c.base, c.root), space = (step / 2 - half(low)) * sin(low), round = min(0.28 * Double(module) / c.distance, max(0, space) * 0.9)
    let start = max(c.base, c.root + round)
    var side = [SIMD2<Double>]()
    let foot = half(start), corner = round / sin(c.root + round / 2)
    for i in 0..<fillet {
      let t = Double(i) / Double(fillet) * .pi / 2
      side.append([c.root + round * (1 - cos(t)), foot + corner * (1 - sin(t))])
    }
    if start > c.root + round * 1.01 { side.append([c.root + round, foot]) }
    for i in 0...flank {
      // Closer together where it is bent most.
      let t = Double(i) / Double(flank), a = start + (c.tip - start) * t * (0.4 + 0.6 * t)
      side.append([a, half(a)])
    }
    var out = [SIMD2<Double>]()
    for tooth in 0..<teeth {
      let middle = Double(tooth) * step
      out += side.map { [$0.x, middle - $0.y] }
      out.append([c.tip, middle])
      out += side.reversed().map { [$0.x, middle + $0.y] }
      out.append([c.root, middle + step / 2])
    }
    return out
  }

  /// A closed solid.
  public func surface() -> PolygonSurface {
    let c = cone, rim = outline(), n = rim.count, first = Double(turn) * .pi / 180
    var points = [SIMD3<Float>](), faces = [[Int]]()
    func ring(_ make: (Int) -> SIMD3<Double>) -> Int {
      for i in 0..<n { points.append(SIMD3<Float>(make(i))) }
      return points.count - n
    }
    func teeth(_ r: Double) -> Int {
      ring { i in
        let a = rim[i].x, b = rim[i].y + first
        return r * SIMD3(sin(a) * cos(b), sin(a) * sin(b), cos(a))
      }
    }
    let begin = rim[0].y
    func circle(_ r: Double, _ z: Double) -> Int {
      ring { i in
        let b = begin + first + 2 * .pi * Double(i) / Double(n)
        return SIMD3(r * cos(b), r * sin(b), z)
      }
    }
    func band(_ a: Int, _ b: Int) { for i in 0..<n { faces.append([a + i, a + (i + 1) % n, b + (i + 1) % n, b + i]) } }
    func pole(_ a: Int, _ z: Double, up: Bool) {
      points.append(SIMD3<Float>(0, 0, Float(z)))
      for i in 0..<n { faces.append(up ? [a + i, a + (i + 1) % n, points.count - 1] : [a + (i + 1) % n, a + i, points.count - 1]) }
    }
    let near = c.distance - Double(width), inner = teeth(near), outer = teeth(c.distance), low = near * cos(c.root), high = c.distance * cos(c.root)
    // From the narrow end over the teeth to the wide end, then the back and the hole.
    band(inner, outer)
    let edge = c.distance * sin(c.root), top = high + Double(back)
    var last = outer
    if back > 0 {
      let next = circle(edge, top)
      band(last, next)
      last = next
    }
    if bore > 0 {
      let far = circle(Double(bore), top), close = circle(Double(bore), low)
      band(last, far)
      band(far, close)
      band(close, inner)
    } else {
      pole(last, top, up: true)
      pole(inner, low, up: false)
    }
    return PolygonSurface(points: points, primitives: faces)
  }
  public func geometry() throws -> Geometry { try SurfaceModel(surface()).geometry(creaseAngle: 32) }

  // MARK: Two gears

  /// Where two bevel gears touch, taken at the middle of their teeth.
  public func contact(with other: BevelGear) throws -> Gear.Contact {
    let a = cone, b = other.cone
    guard teeth == other.partner, partner == other.teeth, abs(module - other.module) < module * 1e-4, abs(pressure - other.pressure) < 1e-3 else {
      throw GearError("one has \(teeth) teeth for \(partner) of module \(module * 1000) mm, the other \(other.teeth) for \(other.partner) of \(other.module * 1000) mm")
    }
    guard abs(shift + other.shift) < 1e-4 else { throw GearError("their teeth must be moved by the same, one outwards and one inwards, not \(shift) and \(other.shift)") }
    let length = Double(min(width, other.width)), middle = 1 - length / 2 / a.distance, m = Double(module) * middle, lean = sin(a.pressure)
    guard length > 0, length < a.distance / 2 else { throw GearError("their teeth must be shorter than half of \(a.distance * 1000) mm") }
    // On the cones at their backs they run as gears side by side do, with more teeth.
    func size(_ g: BevelGear, _ c: Cone) -> (pitch: Double, base: Double, tip: Double) {
      let r = m * Double(g.teeth) / 2 / cos(c.pitch)
      return (r, r * cos(c.pressure), r + (1 + Double(g.shift)) * m)
    }
    let one = size(self, a), two = size(other, b), span = (one.pitch + two.pitch) * lean
    func along(_ r: Double, _ base: Double) -> Double { max(0, r * r - base * base).squareRoot() }
    let from = span - along(two.tip, two.base), to = min(along(one.tip, one.base), span), pitch = .pi * m * cos(a.pressure)
    guard from > -0.02 * m else { throw GearError("the teeth of the larger one reach under the flanks of the smaller. Move its teeth outwards more than \(shift) modules") }
    guard to - from > pitch else { throw GearError("their teeth lose touch") }
    return Gear.Contact(
      first: m * Double(teeth) / 2 * cos(a.pressure), second: m * Double(other.teeth) / 2 * cos(a.pressure), backlash: Double(play + other.play) * middle * cos(a.pressure),
      pitch: pitch, ratio: (to - from) / pitch, overlap: 0, approach: max(0, from), span: span)
  }
  /// This gear turned so that a tooth of the other stands in the middle of one of its spaces. The angles say where each
  /// gear's partner lies around its own z axis, in degrees from its x axis.
  public func meshed(with other: BevelGear, at own: Float, from theirs: Float) -> BevelGear {
    var out = self
    let step = 360 / Double(teeth), past = Double(other.turn) - Double(theirs)
    let mine = Double(own) - past * Double(other.teeth) / Double(teeth) + step / 2
    out.turn = Float(mine - (mine / step).rounded() * step)
    return out
  }
}
