import Foundation
import simd

/// A pose constraint, evaluated after the root impulse solve. Corrections are
/// in world metres. The source muscle states remain immutable for seeking.
public struct LimbContactReport: Sendable {
  public internal(set) var count = 0, selfCount = 0
  public internal(set) var fingerMask: UInt16 = 0
  public var fingers: [String] {
    FingerAxis.labels.indices.compactMap {
      fingerMask & (1 << $0) == 0 ? nil : FingerAxis.labels[$0]
    }
  }
  public internal(set) var depth: Float = 0, residual: Float = 0
  public internal(set) var point = SIMD3<Float>.zero
  public init() {}
}

struct LimbContacts {
  private struct Capsule {
    let a, b: V3
    let radius: Float
    let actor, limb, section: Int
  }
  private struct Bounds {
    var low = V3(repeating: Float.infinity)
    var high = V3(repeating: -Float.infinity)
    func overlaps(_ b: Bounds) -> Bool {
      !any(high .< b.low) && !any(b.high .< low)
    }
  }
  private var bounds = [Bounds]()
  private struct Actor {
    let model: ModelAnimator, rig: BodyRig
    let world, local: simd_float4x4
    let scale: Float
    var pose: BodySample
    var report = LimbContactReport()
  }
  private struct Correction {
    var elbow = V3.zero, hand = V3.zero
    var count: Float = 0
  }
  private struct Digit {
    var shift = V3.zero
    var rotation = identityQ
    var hits: Float = 0
    var matrix = SkinMatrix(matrix_identity_float4x4)
  }
  private var digits = [Digit]()
  private var starts = [Int]()
  private var pairs = [SIMD2<Int>]()
  private var actors = [Actor]()
  private var segments = [Capsule]()
  private var corrections = [Correction]()
  private let limbs = BodyLimb.allCases
  private var tick = 0
  private let iterations = 10

  mutating func begin(_ t: Int) {
    actors.removeAll(keepingCapacity: true)
    digits.removeAll(keepingCapacity: true)
    pairs.removeAll(keepingCapacity: true)
    tick = t
  }

  mutating func add(_ model: ModelAnimator, _ transform: SceneTransform, _ preview: [ReachKey] = [])
  {
    guard let active = model.active else { return }
    let pose = active.sample(tick, model.generator.body ?? BodyControls(), preview)
    for _ in 0..<10 { digits.append(Digit()) }
    let m = transform.matrix
    actors.append(
      Actor(
        model: model, rig: active.rig, world: m, local: m.inverse,
        scale: transform.scale.max(), pose: pose))
  }

  private func point(_ m: simd_float4x4, _ p: V3, _ w: Float = 1) -> V3 {
    let v = m * SIMD4(p, w)
    return [v.x, v.y, v.z]
  }

  private mutating func build() {
    segments.removeAll(keepingCapacity: true)
    starts.removeAll(keepingCapacity: true)
    bounds.removeAll(keepingCapacity: true)
    corrections.removeAll(keepingCapacity: true)
    for (i, actor) in actors.enumerated() {
      starts.append(segments.count)
      let pose = actor.pose
      var box = Bounds()
      func capsule(_ a: V3, _ b: V3, _ radius: Float, _ limb: Int, _ section: Int) {
        let p = point(actor.world, a)
        let q = point(actor.world, b)
        let r = actor.scale * radius
        box.low = simd_min(box.low, simd_min(p, q) - r)
        box.high = simd_max(box.high, simd_max(p, q) + r)
        segments.append(Capsule(a: p, b: q, radius: r, actor: i, limb: limb, section: section))
      }
      let head = pose.sockets["head"]!
      capsule(pose.root, pose.root + (head - pose.root) * 0.68, 0.157 * actor.rig.width, -1, 0)
      capsule(head, head, 0.128 * actor.rig.head, -1, 1)
      for (j, key) in limbs.enumerated() {
        let f = pose.limbs[key]!
        corrections.append(Correction())
        capsule(f.start, f.mid, key.arm ? 0.063 : 0.092, j, 0)
        capsule(f.mid, f.end, key.arm ? 0.054 : 0.071, j, 1)
        let tip: V3
        if key.arm {
          tip = f.end + normalize(f.end - f.mid) * (actor.model.fingers.count == 10 ? 0.087 : 0.142)
        } else {
          tip = f.end + pose.palette[3 + j * 3].rotate(V3(0, -0.047, 0.155))
        }
        capsule(f.end, tip, key.arm ? 0.055 : 0.073, j, 2)
      }
      for (n, d) in actor.model.fingers.enumerated() {
        let hand = n / 5
        let offset = i * 10 + n
        let m = pose.palette[3 + 3 * hand]
        let pivot = m.rotate(d.base) + V3(m.t.x, m.t.y, m.t.z)
        let q =
          digits[offset].rotation
          * (pose.rotations[hand == 0 ? "leftHand" : "rightHand"] ?? identityQ)
        digits[offset].shift = .zero
        digits[offset].hits = 0
        digits[offset].matrix = skinPose(d.base, pivot, q)
        capsule(pivot, pivot + q.act(d.tip - d.base), d.radius, hand, n + 3)
      }
      bounds.append(box)
    }
    starts.append(segments.count)
  }

  /// Closest segment parameters, including parallel bones and point spheres.
  private func nearest(_ a: Capsule, _ b: Capsule) -> SIMD2<Float> {
    let u = a.b - a.a
    let v = b.b - b.a
    let d = a.a - b.a
    let aa = dot(u, u)
    let bb = dot(u, v)
    let cc = dot(v, v)
    let dd = dot(u, d)
    let ee = dot(v, d)
    let det = aa * cc - bb * bb
    var s: Float = det > 1e-10 ? min(1, max(0, (bb * ee - cc * dd) / det)) : 0
    let t: Float = cc > 1e-10 ? min(1, max(0, (ee + bb * s) / cc)) : 0
    if aa > 1e-10 { s = min(1, max(0, (bb * t - dd) / aa)) }
    return [s, t]
  }

  private func movable(_ a: Capsule) -> Bool {
    a.limb >= 0 && (a.limb < 2 || a.section < 2 || !actors[a.actor].pose.contacts[a.limb - 2])
  }
  private mutating func move(_ a: Capsule, _ t: Float, _ v: V3) {
    let k = 4 * a.actor + a.limb
    let d = point(actors[a.actor].local, v, 0)
    if a.section >= 3 {
      let digit = a.actor * 10 + a.section - 3
      digits[digit].shift += d / max(0.3, t)
      digits[digit].hits += 1
      // A contact close to the knuckle also needs wrist travel.
      corrections[k].hand += d * (1 - 0.68 * t)
      corrections[k].count += 1
      return
    }
    let f: Float = a.section == 0 ? 0 : a.section == 1 ? t : 1
    corrections[k].hand += d * (0.55 + 0.65 * f)
    corrections[k].elbow += d * (1.5 - 1.15 * f)
    corrections[k].count += 1
  }

  private mutating func test(_ a: Capsule, _ b: Capsule, _ pass: Int) {
    if a.limb < 0 && b.limb < 0 { return }
    let same = a.actor == b.actor
    if same {
      if a.limb == b.limb { return }
      // Ignore the normal overlap between the torso and its attached joints.
      if a.limb < 0 && (b.section == 0 || (b.limb >= 2 && a.section == 0)) { return }
      if a.limb >= 2 && b.limb >= 2 && a.section == 0 && b.section == 0 { return }
    }
    let radius = a.radius + b.radius
    if any(simd_max(a.a, a.b) + radius .< simd_min(b.a, b.b))
      || any(simd_max(b.a, b.b) + radius .< simd_min(a.a, a.b))
    {
      return
    }
    let t = nearest(a, b)
    let p = a.a + (a.b - a.a) * t.x
    let q = b.a + (b.b - b.a) * t.y
    let gap = distance(p, q)
    let depth = radius - gap
    guard depth > 0.0001 else { return }
    do {
      func record(_ i: Int) {
        actors[i].report.residual = max(actors[i].report.residual, depth)
        if pass == 0 {
          actors[i].report.count += 1
          if a.actor == i && a.section >= 3 { actors[i].report.fingerMask |= 1 << (a.section - 3) }
          if b.actor == i && b.section >= 3 { actors[i].report.fingerMask |= 1 << (b.section - 3) }
          if same { actors[i].report.selfCount += 1 }
          if depth > actors[i].report.depth {
            actors[i].report.depth = depth
            actors[i].report.point = (p + q) * 0.5
          }
        }
      }
      record(a.actor)
      if !same { record(b.actor) }
    }
    if pass == iterations { return }
    let n = gap > 0.00001 ? (p - q) / gap : V3(1, 0, 0)
    let x = movable(a)
    let y = movable(b)
    let push = n * (min(depth, 0.08) * (x && y ? 0.5 : 1))
    if x { move(a, t.x, push) }
    if y { move(b, t.y, -push) }
  }

  mutating func solve() {
    guard !actors.isEmpty else { return }
    // Cache candidate pairs for all projection passes. Sort by the low
    // end of the reach interval to discard distant rigs before segment tests.
    let order = actors.indices.sorted {
      let l = actors[$0]
      let r = actors[$1]
      let x = point(l.world, l.pose.root).x - 1.8 * l.scale
      let y = point(r.world, r.pose.root).x - 1.8 * r.scale
      return x == y ? $0 < $1 : x < y
    }
    for (k, i) in order.enumerated() {
      let a = actors[i]
      let p = point(a.world, a.pose.root)
      for j in order[k...] {
        let b = actors[j]
        let q = point(b.world, b.pose.root)
        if q.x - 1.8 * b.scale > p.x + 1.8 * a.scale { break }
        if distance(p, q) <= 1.8 * (a.scale + b.scale) { pairs.append([min(i, j), max(i, j)]) }
      }
    }
    for pass in 0...iterations {
      for i in actors.indices { actors[i].report.residual = 0 }
      build()
      for pair in pairs {
        let i = pair.x
        let j = pair.y
        if i != j && !bounds[i].overlaps(bounds[j]) { continue }
        for k in starts[i]..<starts[i + 1] {
          for l in max(starts[j], k + 1)..<starts[j + 1] { test(segments[k], segments[l], pass) }
        }
      }
      if pass == iterations { break }
      var changed = false
      for k in digits.indices where digits[k].hits > 0 {
        let d = actors[k / 10].model.fingers[k % 10]
        let axis = digits[k].matrix.rotate(d.tip - d.base)
        let target = axis + digits[k].shift / digits[k].hits
        guard length_squared(target) > 1e-9 else { continue }
        let q = simd_quatf(from: normalize(axis), to: normalize(target)) * digits[k].rotation
        digits[k].rotation = q.angle > 0.68 ? simd_slerp(identityQ, q, 0.68 / q.angle) : q
        changed = true
      }
      for i in corrections.indices where corrections[i].count > 0 {
        let k = i / 4
        let j = i % 4
        let key = limbs[j]
        let old = actors[k].pose.limbs[key]!
        let d = corrections[i]
        let planted = j >= 2 && actors[k].pose.contacts[j - 2]
        var end = planted ? old.end : old.end + d.hand / d.count
        if j >= 2 { end.y = max(end.y, old.end.y) }
        let next = actors[k].rig.solve(
          key, from: old.start, to: end, hint: old.mid + d.elbow / d.count)
        let rig = actors[k].rig
        actors[k].pose.correct(next, rig, key, j)
        changed = true
      }
      if !changed { break }
    }
    for (i, a) in actors.enumerated() {
      let matrices =
        a.model.fingers.count == 10 ? digits[(10 * i)..<(10 * i + 10)].map(\.matrix) : []
      a.model.limbPose = (tick, a.pose, a.report, matrices)
    }
  }
}

extension BodySample {
  fileprivate mutating func correct(_ f: LimbFrame, _ rig: BodyRig, _ key: BodyLimb, _ j: Int) {
    let upper = normalize(f.mid - f.start)
    let lower = normalize(f.end - f.mid)
    let q = simd_quatf(from: rig.rest(key), to: upper)
    let r = simd_quatf(from: upper, to: lower) * q
    let a = rig.anchor(key)
    let d = rig.lengths(key)
    let axis = rig.rest(key)
    let k = 1 + j * 3
    palette[k] = skinPose(a, f.start, q, palette[k].t.w)
    palette[k + 1] = skinPose(a + axis * d.x, f.mid, r, palette[k + 1].t.w)
    let tip = a + axis * (d.x + d.y)
    if key.arm {
      palette[k + 2] = skinPose(tip, f.end, r)
      socket(j == 0 ? "leftHand" : "rightHand", f.end + r.act(axis * 0.081), r)
    } else {
      let delta = f.end - limbs[key]!.end
      palette[k + 2].t += SIMD4(delta, 0)
      feet[j - 2] += delta
      joints[j - 2] = f.mid
      clearance[j - 2] += delta.y
    }
    limbs[key] = f
  }
}
