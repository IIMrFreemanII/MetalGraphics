import Foundation
import simd

public enum BodyLimb: String, Codable, CaseIterable, Sendable {
  case leftArm, rightArm, leftLeg, rightLeg
  public var arm: Bool { self == .leftArm || self == .rightArm }
  var side: Float { self == .leftArm || self == .leftLeg ? 1 : -1 }
  public var limit: Float { (arm ? 145 : 150) * Float.pi / 180 }
}
public enum BodyHandle: String, Codable, Sendable { case target, pole, root }
public struct ReachKey: Codable, Equatable, Sendable {
  public var tick: Int
  public var limb: BodyLimb
  public var handle: BodyHandle
  public var value: SIMD3<Float>?
  public init(_ tick: Int, _ limb: BodyLimb, _ handle: BodyHandle, _ value: SIMD3<Float>?) {
    self.tick = tick
    self.limb = limb
    self.handle = handle
    self.value = value
  }
}
public struct BodyControls: Codable, Equatable, Sendable {
  public var limb: BodyLimb = .leftArm
  public var handle: BodyHandle = .target
  public var walk = false
  public var poses = [BodyLimb: LimbControl]()
  public var take = [ReachKey]()
  // Overdubs retain the lower control path for the return after release.
  public private(set) var backing: [[ReachKey]]?
  public var sampleCount: Int { (backing ?? []).reduce(take.count) { $0 + $1.count } }
  public mutating func keep(_ keys: [ReachKey]) throws {
    var next = self
    if !take.isEmpty { next.backing = (backing ?? []) + [take] }
    next.take = keys
    try next.validate()
    self = next
  }
  public mutating func clear(_ limb: BodyLimb) {
    take.removeAll { $0.limb == limb }
    backing = backing?.map { $0.filter { $0.limb != limb } }.filter { !$0.isEmpty }
    if backing?.isEmpty == true { backing = nil }
  }
  public init() {}
  public func validate() throws {
    func valid(_ p: SIMD3<Float>) -> Bool { abs(p.x) <= 20 && abs(p.y) <= 20 && abs(p.z) <= 20 }
    func ordered(_ take: [ReachKey]) -> Bool {
      take.count <= 721 * 8 && zip(take, take.dropFirst()).allSatisfy({ $0.tick <= $1.tick })
        && take.allSatisfy({
          (0...720).contains($0.tick) && $0.handle != .root && ($0.value.map(valid) ?? true)
        })
    }
    guard (backing?.count ?? 0) < 16, ordered(take), (backing ?? []).allSatisfy(ordered),
      poses.allSatisfy({ limb, c in
        valid(c.target) && valid(c.pole) && valid(c.axis) && valid(c.bend) && length(c.axis) > 0.001
          && length(c.bend) > 0.001 && (0...limb.limit).contains(c.flex)
      })
    else { throw StudioError.invalid("Invalid limb controls or take") }
  }
}
public struct LimbControl: Codable, Equatable, Sendable {
  public var fk = false
  public var target, pole, axis, bend: SIMD3<Float>
  public var flex: Float
  public init(matching frame: LimbFrame, fk: Bool) {
    self.fk = fk
    target = frame.end
    pole = frame.start + frame.bend * 0.6
    axis = normalize(frame.mid - frame.start)
    bend = frame.bend
    flex = frame.flex
  }
}
public struct LimbFrame: Sendable {
  public let start, mid, end, target, pole, bend: SIMD3<Float>
  public let flex: Float
  public var error: Float { distance(target, end) }
}
public struct BodyRig: Sendable {
  public typealias V = SIMD3<Float>
  let arms, legs, width, torso, head, grip, phase, stride, pace: Float
  public init(_ g: GeneratorInstance) throws {
    guard g.definition.geometry.recipe?.source == .biped else { throw GeometryInputError.points }
    try g.validate()
    let values = g.overrides
    func value(_ key: String, _ fallback: Float = 1) -> Float {
      values[key].map(Float.init) ?? fallback
    }
    arms = value("Arms")
    legs = value("Legs")
    width = value("Width")
    torso = value("Torso")
    head = value("Head")
    grip = value("Grip", 0.18)
    phase = value("Phase", 0)
    stride = value("Stride", 0.26)
    pace = value("Pace")
  }
  var hip: Float { 0.112 + 0.84 * legs }
  var shoulder: Float { hip + 0.49 * torso }
  func anchor(_ limb: BodyLimb) -> V {
    limb.arm ? [limb.side * 0.194 * width, shoulder, 0] : [limb.side * 0.097 * width, hip, 0]
  }
  func rest(_ limb: BodyLimb) -> V {
    limb.arm ? normalize(V(limb.side * 0.57, -0.82, 0)) : [0, -1, 0]
  }
  func lengths(_ limb: BodyLimb) -> SIMD2<Float> {
    limb.arm ? SIMD2(1.55, 1.38) * (0.197 * arms) : SIMD2(0.43, 0.41) * legs
  }
  func cycle(_ tick: Int) -> Float { Float(tick) * pace / 120 + phase }
  public func offset(_ controls: BodyControls, at tick: Int) -> V {
    guard controls.walk else { return .zero }
    let a = cycle(tick) * 2 * Float.pi
    return [0.021 * sin(a), -0.026 - 0.012 * cos(2 * a), 0]
  }
  private func input(
    _ keys: [ReachKey], _ limb: BodyLimb, _ handle: BodyHandle, _ tick: Int, base: V
  ) -> V? {
    var release: Int?
    for k in keys.reversed() where k.tick <= tick && k.limb == limb && k.handle == handle {
      if let value = k.value {
        guard let release else { return value }
        let f = min(1, Float(tick - release) / 24)
        return mix(value, base, t: V(repeating: f * f * (3 - 2 * f)))
      }
      release = k.tick
    }
    return nil
  }
  /// Resolve the actual bend plane separately from the handle. Straight and
  /// folded chains keep their last authored plane at the pole singularity.
  public func pose(
    _ limb: BodyLimb, _ controls: BodyControls, at tick: Int,
    preview: [ReachKey] = []
  ) -> LimbFrame {
    let d = lengths(limb)
    let a = anchor(limb) + offset(controls, at: tick)
    let defaultAxis = rest(limb)
    let preferred = V(0, 0, limb.arm ? -1 : 1)
    var target = a + defaultAxis * (d.x + d.y)
    if controls.walk {
      let phase = cycle(tick) + (limb.side < 0 ? 0.5 : 0)
      let f = phase - floor(phase)
      if limb.arm {
        let alpha = 2 * Float.pi * f
        let swing = stride * cos(alpha)
        target = a + normalize(V(0.31 * limb.side, -1, swing * 1.1 + 0.22)) * ((d.x + d.y) * 0.955)
      } else {
        // In-place step. Planted ankle stays in object space throughout stance.
        let u = max(0, 2 * f - 1)
        let lift = sin(.pi * u)
        target =
          anchor(limb) + V(0, -d.x - d.y + stride * 0.45 * lift, stride * sin(2 * .pi * u) * -0.42)
      }
    }
    let c = controls.poses[limb]
    var pole = c?.pole ?? (a + preferred * 0.6)
    if let c {
      target = c.target
      if c.fk {
        let x = normalize(c.axis)
        let y = perpendicular(c.bend, x, preferred)
        let direction = normalize(x * (d.x + d.y * cos(c.flex)) - y * (d.y * sin(c.flex)))
        let n = perpendicular(y, direction, preferred)
        let mid = a + x * d.x
        let end = mid + (x * cos(c.flex) - y * sin(c.flex)) * d.y
        target = end
        pole = a + n * 0.6
        if preview.isEmpty && controls.backing == nil
          && !controls.take.contains(where: { $0.limb == limb && $0.tick <= tick })
        {
          return LimbFrame(
            start: a, mid: mid, end: end, target: end, pole: pole, bend: n, flex: c.flex)
        }
      }
    }
    func resolve(_ h: BodyHandle, _ base: V) -> V {
      var path = base
      if let layers = controls.backing {
        for layer in layers { path = input(layer, limb, h, tick, base: path) ?? path }
      }
      let first = input(controls.take, limb, h, tick, base: path) ?? path
      return input(preview, limb, h, tick, base: first) ?? first
    }
    target = resolve(.target, target)
    pole = resolve(.pole, pole)
    let v = target - a
    let axis = length(v) < 1e-6 ? defaultAxis : normalize(v)
    let bend = perpendicular(pole - a, axis, c?.bend ?? preferred)
    let closest = sqrt(d.x * d.x + d.y * d.y + 2 * d.x * d.y * cos(limb.limit))
    let r = min(d.x + d.y, max(closest, length(v)))
    let h = (r * r + d.x * d.x - d.y * d.y) / (2 * r)
    let depth: Float = r >= d.x + d.y - 1e-7 ? 0 : sqrt(max(0, d.x * d.x - h * h))
    let mid = a + axis * (depth == 0 ? d.x : h) + bend * depth
    let end = a + axis * r
    let flex = min(limb.limit, atan2(depth, h) + atan2(depth, r - h))
    return LimbFrame(
      start: a, mid: mid, end: end, target: target, pole: pole, bend: bend, flex: flex)
  }
  private func perpendicular(_ p: V, _ axis: V, _ fallback: V) -> V {
    var n = p - dot(p, axis) * axis
    if length(n) < 0.0001 { n = fallback - dot(fallback, axis) * axis }
    if length(n) < 0.0001 { n = cross(axis, abs(axis.y) < 0.9 ? V(0, 1, 0) : V(1, 0, 0)) }
    return normalize(n)
  }
  func palette(_ controls: BodyControls, at tick: Int, preview: [ReachKey]) -> [SkinMatrix] {
    var result = [SkinMatrix]()
    result.reserveCapacity(13)
    func add(_ q: simd_quatf, from: V, to: V, bulge: Float = 0) {
      var m = simd_float4x4(q)
      m.columns.3 = SIMD4(to - q.act(from), 1)
      result.append(SkinMatrix(m, bulge))
    }
    let identity = simd_quatf(angle: 0, axis: [1, 0, 0])
    add(identity, from: .zero, to: offset(controls, at: tick))
    for limb in BodyLimb.allCases {
      let frame = pose(limb, controls, at: tick, preview: preview)
      let x = normalize(frame.mid - frame.start)
      let y = normalize(frame.end - frame.mid)
      let q = simd_quatf(from: rest(limb), to: x)
      let fore = simd_quatf(from: x, to: y) * q
      let lengths = lengths(limb)
      let base = anchor(limb)
      add(q, from: base, to: frame.start, bulge: sin(frame.flex * 0.5) * 0.014)
      add(fore, from: base + rest(limb) * lengths.x, to: frame.mid)
      add(
        limb.arm ? fore : identity, from: base + rest(limb) * (lengths.x + lengths.y), to: frame.end
      )
    }
    return result
  }
}
