import Foundation
import simd

public struct RigDiagnostics: Sendable {
  public internal(set) var reachError: Float = 0
  public internal(set) var torque: Float = 0
  public internal(set) var contraction: Float = 0
  public internal(set) var response = "kinematic"
  public internal(set) var center = SIMD3<Float>.zero
  public internal(set) var particles = 0
  public internal(set) var tissueError: Float = 0
  public internal(set) var tissueExpansion: Float = 0
  public internal(set) var clothContacts = 0
  public internal(set) var actorContacts = 0
  public internal(set) var contacts = 0
  public internal(set) var activeGrasps = 0, brokenGrasps = 0, sweptContacts = 0
  public internal(set) var graspError: Float = 0, skinSlide: Float = 0, tendonStrain: Float = 0
  public internal(set) var angles = [Float]()
}
private func unit(_ v: Float) -> Float { min(1, max(0, v)) }
private struct MuscleState {
  var volume = MuscleVolume()
  var angle: Float = 0, speed: Float = 0, flex: Float = 0, ext: Float = 0, torque: Float = 0,
    bulge: Float = 0
  mutating func advance(_ m: RigPlan.Motor, _ link: Link, _ values: [Float]) {
    let axis = link.axis
    let q = simd_quatf(angle: angle, axis: axis)
    let mirrored = normalize(cross(axis, m.insertion).safeDirection)
    let b = q.act(m.insertion)
    let end = q.act(mirrored * 0.05 + m.insertion)
    flex += (unit(values[m.flex]) - flex) * 0.15
    ext += (unit(values[m.extend]) - ext) * 0.15
    torque = 0
    for sign: Float in [1, -1] {
      let activation = sign > 0 ? flex : ext
      let attach = sign > 0 ? end : b - q.act(mirrored * 0.05)
      let origin = m.origin + sign * mirrored * 0.085
      let route = origin - attach
      let span = max(0.0001, length(route))
      let rest = max(0.0001, distance(origin, m.insertion + sign * mirrored * 0.05))
      let shortening = dot(cross(axis, attach) * speed, route / span)
      let ratio = span / rest
      let tension =
        activation * max(0.12, 1 - 1.6 * (ratio - 1) * (ratio - 1))
        * max(0.1, min(1.5, 1 - shortening * 0.45))
      let passive = max(0, ratio - 1.05) * 0.38
      torque += dot(cross(attach, route / span), axis) * m.force * (tension + passive)
      if sign > 0 {
        volume.step(lengthRatio: ratio, activation: activation, velocity: speed)
        bulge = max(-0.6, min(1.5, volume.expansion * 2.2))
      }
    }
    let load = max(0, values[m.load])
    let inertia: Float = 0.052 + load * 0.075
    let gravity = (0.24 + load) * 9.81 * 0.28 * sin(angle)
    speed += (torque - gravity - speed * (0.65 + 0.7 * (flex + ext))) / (inertia * 120)
    speed = min(15, max(-15, speed))
    angle += speed / 120
    let clamped = min(link.limits.y * (.pi / 180), max(link.limits.x * (.pi / 180), angle))
    if clamped != angle {
      speed = 0
      angle = clamped
    }
  }
}
extension SIMD3 where Scalar == Float {
  fileprivate var safeDirection: Self { length_squared(self) > 1e-12 ? self : Self(1, 0, 0) }
}

/// An articulated particle at each joint, with active pose drives and planted
/// feet. The capture point determines which side to step to and loss of support.
final class BalanceSolver {
  let spec: RigPlan.Body
  var p = [V3](), last = [V3](), rest = [Float]()
  var stepFoot: Int?, stepStart = 0, stepDistance: Float = 0
  var missedSupport = false
  var fallen = false, offset = V3.zero
  init(_ spec: RigPlan.Body) { self.spec = spec }
  func advance(
    _ pose: inout [Frame], _ links: [Link], _ radii: [Float], _ push: Float, _ tick: Int,
    _ pushTick: Int,
    _ info: inout RigDiagnostics
  ) {
    let f = spec.feet
    if tick == 0 {
      p = pose.map(\.p)
      last = p
      rest = links.map { length($0.local.p) }
      stepFoot = nil
      stepStart = 0
      stepDistance = 0
      fallen = false
      missedSupport = false
      offset = .zero
    }
    let root = spec.hips
    let center = p.reduce(.zero, +) / Float(p.count)
    let v = (center - last.reduce(.zero, +) / Float(p.count)) * 120
    let left = f.min { p[$0].x < p[$1].x }!
    let right = f.max { p[$0].x < p[$1].x }!
    let capture = center.x + v.x * sqrt(max(0.1, center.y) / 9.81)
    let beyond = capture - min(p[right].x + 0.05, max(p[left].x - 0.05, capture))
    if tick > pushTick && stepFoot == nil && abs(beyond) > 0.025 {
      stepFoot = beyond < 0 ? left : right
      stepStart = tick
      // If the measured capture point lies beyond the longest possible
      // stride, the step cannot arrest the center of mass.
      let reach: Float = 0.48
      missedSupport = abs(beyond) > reach
      stepDistance = min(reach, max(-reach, beyond * 1.2))
    }
    let phase = unit(Float(tick - stepStart) / 38)
    if stepFoot != nil && tick - stepStart > 12
      && (center.x > p[right].x + 0.46 || center.x < p[left].x - 0.46 || p[root].y < 0.4)
    {
      fallen = true
    }
    if missedSupport && tick - stepStart >= 38 { fallen = true }
    offset.x = stepDistance * phase * 0.45
    info.response =
      fallen ? "fallen" : stepFoot != nil ? (phase < 1 ? "stepping" : "recovered") : "balancing"
    var fixed = [Bool](repeating: false, count: p.count)
    for i in p.indices {
      let old = p[i]
      if !fallen && f.contains(i) {
        p[i] = pose[i].p
        if stepFoot == i { p[i] += V3(stepDistance * phase, sin(.pi * phase) * 0.16, 0) }
        fixed[i] = true
      } else if tick > 0 {
        let velocity = (p[i] - last[i]) * (fallen ? 0.996 : 0.971)
        let force: V3 = fallen ? [0, -9.81, 0] : (pose[i].p + offset - p[i]) * 63
        p[i] += velocity + force / 14400
        if tick == max(1, pushTick) { p[i].x += min(15, max(-15, push / spec.mass)) / 120 }
      }
      last[i] = old
    }
    info.contacts = 0
    info.actorContacts = 0
    for iteration in 0..<8 {
      for i in links.indices where links[i].parent >= 0 {
        let j = links[i].parent
        let delta = p[i] - p[j]
        let len = length(delta)
        if len < 1e-7 { continue }
        let corr = delta * ((len - rest[i]) / len)
        if !fixed[i] { p[i] -= corr * (fixed[j] ? 1 : 0.5) }
        if !fixed[j] { p[j] += corr * (fixed[i] ? 1 : 0.5) }
      }
      // The distance between grandparent and child is a bending constraint.
      // Preserve a compliant target angle under load, relax when falling.
      for i in links.indices {
        let j = links[i].parent
        guard j >= 0 else { continue }
        let k = links[j].parent
        guard k >= 0 else { continue }
        let span = p[i] - p[k]
        let d = length(span)
        let target = distance(pose[i].p, pose[k].p)
        if d > 1e-7 {
          let c = span * ((d - target) / d * (fallen ? 0.025 : 0.11))
          if !fixed[i] { p[i] -= c * (fixed[k] ? 1 : 0.5) }
          if !fixed[k] { p[k] += c * (fixed[i] ? 1 : 0.5) }
        }
      }
      for i in p.indices where p[i].y <= radii[i] {
        p[i].y = radii[i]
        if iteration == 7 {
          info.contacts += 1
          last[i] += (p[i] - last[i]) * 0.48
        }
      }
    }
    // Orient the rigid spans toward their new child while preserving axial twist.
    let original = pose
    var aligned = Set<Int>()
    for i in links.indices {
      pose[i].p = p[i]
      let j = links[i].parent
      guard j >= 0, !aligned.contains(j) else { continue }
      let a = original[i].p - original[j].p
      let b = p[i] - p[j]
      if length_squared(a) > 1e-8 && length_squared(b) > 1e-8 {
        pose[j].q = simd_quatf(from: normalize(a), to: normalize(b)) * original[j].q
        aligned.insert(j)
      }
    }
    info.center = p.reduce(.zero, +) / Float(p.count)
  }
}

final class RigSolver {
  var plan: RigPlan
  let links: [Link]
  private(set) var values: [Float]
  private let curves: [(slot: Int, curve: ControlCurve)]
  private var current = -1
  var pose: [Frame]
  private var angles: [Float]
  var tissues: [TissuePose]
  var pressure: [Float]
  private var dynamics: [TissueDynamics]
  private var muscles: [MuscleState]
  let balance: BalanceSolver?
  private var sheets = [Int: SheetSolver]()
  var diagnostics = RigDiagnostics()
  let take: [TargetSample]?, pushTick: Int
  private(set) var preview: [TargetSample]?
  func replacePreview(_ samples: [TargetSample]?) {
    let old = preview ?? take ?? []
    let new = samples ?? take ?? []
    if ready || old.filter({ $0.tick <= current }) != new.filter({ $0.tick <= current }) {
      current = -1
    }
    preview = samples
  }
  init(
    _ plan: RigPlan, _ links: [Link], _ values: [Float], _ take: [TargetSample]?, _ pushTick: Int,
    curves: [(slot: Int, curve: ControlCurve)] = []
  ) {
    self.curves = curves
    self.take = take
    self.pushTick = pushTick
    tissues = Array(repeating: TissuePose(), count: links.count)
    dynamics = Array(repeating: TissueDynamics(), count: links.count)
    pressure = Array(repeating: 0, count: links.count)
    self.plan = plan
    self.links = links
    self.values = values
    pose = links.map(\.local)
    angles = Array(repeating: 0, count: links.count)
    muscles = Array(repeating: MuscleState(), count: plan.motors.count)
    balance = plan.body.map(BalanceSolver.init)
    for d in plan.sheets {
      sheets[d.part] = SheetSolver(d)
      diagnostics.particles += d.rest.count
    }
  }
  private var staging = [
    (frames: [Frame], muscles: [MuscleState], tissues: [TissuePose], info: RigDiagnostics)
  ]()
  var canCache: Bool {
    links.count <= 128 && plan.sheets.allSatisfy { $0.rest.count <= 256 }
      && diagnostics.particles <= 1024 && steadyWind
  }
  /// Prepared cloth is solved under one wind.
  private var steadyWind: Bool {
    !plan.sheets.contains { sheet in curves.contains { $0.slot == sheet.wind } }
  }
  func remember() { staging.append((pose, muscles, tissues, diagnostics)) }
  func complete() throws {
    var frames = staging
    staging = []
    var data = [Int: [V3]]()
    for d in plan.sheets {
      let (points, hits) = try MetalCloth.prepare(d, frames.map { $0.frames }, wind: values[d.wind])
      data[d.part] = points
      for t in 0...720 { frames[t].info.clothContacts += hits[t] }
    }
    trajectories = data
    shots = frames
  }
  private var shots = [
    (frames: [Frame], muscles: [MuscleState], tissues: [TissuePose], info: RigDiagnostics)
  ]()
  private var trajectories = [Int: [V3]]()
  var ready: Bool { !shots.isEmpty && preview == nil }
  func prepare() throws -> Bool {
    guard !sheets.isEmpty, canCache else { return false }
    if ready { return true }
    var skeleton = plan
    skeleton.sheets = []
    let solver = RigSolver(skeleton, links, values, take, pushTick, curves: curves)
    var frames = [
      (frames: [Frame], muscles: [MuscleState], tissues: [TissuePose], info: RigDiagnostics)
    ]()
    for t in 0...720 {
      solver.seek(t)
      var info = solver.diagnostics
      info.particles = diagnostics.particles
      frames.append((solver.pose, solver.muscles, solver.tissues, info))
    }
    staging = frames
    try complete()
    return true
  }
  func solveAnatomy() {
    diagnostics.skinSlide = 0
    diagnostics.tendonStrain = 0
    for i in pose.indices {
      let j = links[i].parent
      if j < 0 { continue }
      let span = pose[i].p - pose[j].p
      let len = length(span)
      guard len > 1e-6 else { continue }
      let angle = links[i].slides ? 0 : angles[i]
      var drives = SIMD2<Float>(max(0, angle) / 180, max(0, -angle) / 180)
      if let k = plan.motors.firstIndex(where: { $0.joint == i }) {
        drives = SIMD2(muscles[k].flex, muscles[k].ext)
      }
      let ratio = max(0.5, min(1.5, len / max(0.0001, length(links[i].local.p))))
      dynamics[i].advance(
        plan.profiles[i], span / len, (pose[i].p + pose[j].p) * 0.5, ratio, drives, pressure[i],
        tissues[j].sleeve, current == 0)
      tissues[i] = dynamics[i].output
      diagnostics.skinSlide = max(diagnostics.skinSlide, abs(tissues[i].slide))
      diagnostics.tendonStrain = max(diagnostics.tendonStrain, tissues[i].tension)
      pressure[i] = 0
    }
  }
  func solveSheets() {
    diagnostics.clothContacts = 0
    for sheet in sheets.values {
      sheet.solve(pose, values[sheet.pattern.wind], current)
      diagnostics.clothContacts += sheet.contacts
    }
  }
  func seek(_ requested: Int, deferSheets: Bool = false) {
    let target = max(0, min(720, requested))
    if ready {
      let shot = shots[target]
      pose = shot.frames
      muscles = shot.muscles
      tissues = shot.tissues
      diagnostics = shot.info
      for (id, sheet) in sheets {
        let n = sheet.pattern.rest.count
        if let data = trajectories[id] { sheet.x = Array(data[(n * target)..<(n * (target + 1))]) }
      }
      current = target
      return
    }
    if target == current { return }
    if target < current { current = -1 }
    if balance == nil && muscles.isEmpty && sheets.isEmpty && plan.empty { current = target - 1 }
    while current < target {
      current += 1
      for c in curves { values[c.slot] = c.curve.value(Float(current) / 120) }
      for i in links.indices { angles[i] = links[i].amount(values, current) }
      diagnostics.torque = 0
      diagnostics.contraction = 0
      diagnostics.tissueError = 0
      diagnostics.tissueExpansion = 0
      for i in muscles.indices {
        let m = plan.motors[i]
        if current == 0 {
          muscles[i] = MuscleState()
        } else {
          muscles[i].advance(m, links[m.joint], values)
        }
        angles[m.joint] = muscles[i].angle * (180 / .pi)
        diagnostics.torque += muscles[i].torque
        diagnostics.contraction = max(diagnostics.contraction, muscles[i].flex)
        diagnostics.tissueError = max(diagnostics.tissueError, muscles[i].volume.volumeError)
        diagnostics.tissueExpansion = max(diagnostics.tissueExpansion, muscles[i].volume.expansion)
      }
      forward()
      diagnostics.reachError = 0
      for (index, goal) in plan.reaches.enumerated() {
        let mix = unit(values[goal.mix])
        if mix <= 0 { continue }
        var target = goal.target
        for i in 0..<3 where goal.controls[i] >= 0 { target[i] += values[goal.controls[i]] }
        if index == 0, let v = (preview ?? take)?.last(where: { $0.tick <= current })?.value {
          target.x = v.x
          target.y = v.y
        }
        let initial = goal.chain.map { angles[$0] }
        for _ in 0..<10 {
          if distance_squared(target, pose[goal.tip].p) < 1e-7 { break }
          for j in goal.chain {
            let axis = pose[j].q.act(links[j].axis)
            let a = pose[goal.tip].p - pose[j].p
            let b = target - pose[j].p
            let x = dot(a, b) - dot(axis, a) * dot(axis, b)
            let y = dot(axis, cross(a, b))
            if abs(x) + abs(y) < 1e-9 { continue }
            let v = angles[j] + atan2(y, x) * (180 / .pi)
            angles[j] = links[j].limited(v)
            forward()
          }
        }
        for (k, j) in goal.chain.enumerated() {
          angles[j] = initial[k] + mix * (angles[j] - initial[k])
        }
        forward()
      }
      if let balance {
        balance.advance(
          &pose, links, plan.radii, values[balance.spec.push], current, pushTick, &diagnostics)
      }
      plan.aim(&pose)
      if !deferSheets {
        solveAnatomy()
        solveSheets()
      }
    }
    measureTargets()
  }
  func measureTargets() {
    diagnostics.reachError = 0
    for (index, goal) in plan.reaches.enumerated() {
      var t = goal.target
      for i in 0..<3 where goal.controls[i] >= 0 { t[i] += values[goal.controls[i]] }
      if index == 0, let v = (preview ?? take)?.last(where: { $0.tick <= current })?.value {
        t.x = v.x
        t.y = v.y
      }
      diagnostics.reachError = max(diagnostics.reachError, distance(pose[goal.tip].p, t))
    }
    diagnostics.angles = angles
  }
  private func forward() {
    for i in links.indices {
      let link = links[i]
      let local = link.posed(angles[i])
      pose[i] = link.parent < 0 ? local : pose[link.parent].child(local)
    }
  }
  func deform(_ part: Int, _ inverse: [simd_float4x4]) -> VertexMotion? {
    if let s = sheets[part] { return s.motion() }
    guard let skin = plan.skins[part] else { return nil }
    var matrices = [SkinMatrix]()
    for (idx, i) in skin.chain.enumerated() {
      let next = skin.chain[min(idx + 1, skin.chain.count - 1)]
      let amount =
        plan.motors.firstIndex(where: { $0.joint == next }).map { muscles[$0].bulge } ?? 0
      let tissue = tissues[next]
      let delta = pose[next].p - pose[i].p
      let len = max(0.0001, length(delta))
      let shift = (tissue.shear + delta * (tissue.slide / len)) / (len * 0.09)
      matrices.append(
        SkinMatrix(pose[i].matrix * inverse[i], amount * 0.45 + tissue.dermis / (len * 0.09), shift)
      )
    }
    return VertexMotion(weights: skin.weights, matrices: matrices, paintID: skin.paintID)
  }
}
