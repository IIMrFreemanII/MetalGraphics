import Foundation
import simd

/// Each frame runs one ordered projection across the participating roots.
/// No actor consumes the next tick before all contacts at this tick resolve.
public final class AssemblyWorld {
  private final class Actor {
    let root: SceneObject, pose: AssemblyPose, solver: RigSolver, body: BalanceSolver
    let matrix, inverse: simd_float4x4
    let scale: Float
    var radii: [Float]
    var previous = [V3]()
    var predicted = [Frame]()
    var fixed = [Bool]()
    var neighbors = Set<Int>()
    init(_ root: SceneObject, _ pose: AssemblyPose, _ rig: RigSolver, _ body: BalanceSolver) {
      self.root = root
      self.pose = pose
      solver = rig
      self.body = body
      matrix = root.transform.matrix
      inverse = matrix.inverse
      scale = simd_abs(root.transform.scale).max()
      radii = rig.plan.radii
    }
    func world(_ p: V3) -> V3 {
      let v = matrix * SIMD4(p, 1)
      return [v.x, v.y, v.z]
    }
    func localDelta(_ p: V3) -> V3 {
      let v = inverse * SIMD4(p, 0)
      return [v.x, v.y, v.z]
    }
    func weight(_ i: Int) -> Float { fixed[i] ? 0 : 1 / body.spec.mass }
    func displace(_ i: Int, _ v: V3) {
      let delta = localDelta(v)
      solver.pressure[i] = max(solver.pressure[i], length(delta))
      body.p[i] += delta
      // Suppress energy injection from correcting an initially deep overlap.
      body.last[i] += delta * 0.78
    }
    func step(_ tick: Int) {
      previous = body.p
      solver.seek(tick, deferSheets: true)
      if solver.balance == nil {
        if tick == 0 {
          body.rest = solver.links.map { length($0.local.p) }
          body.p = solver.pose.map(\.p)
          body.last = body.p
        } else {
          for i in body.p.indices {
            let old = body.p[i]
            body.p[i] += (old - body.last[i]) * 0.72 + (solver.pose[i].p - old) * 0.18
            body.last[i] = old
          }
        }
      }
      if tick == 0 { previous = body.p }
      solver.diagnostics.activeGrasps = 0
      solver.diagnostics.brokenGrasps = 0
      solver.diagnostics.graspError = 0
      solver.diagnostics.sweptContacts = 0
      predicted = solver.pose
      fixed = Array(repeating: false, count: predicted.count)
      if !body.fallen { for j in body.spec.feet { fixed[j] = true } }
      if solver.balance == nil {
        for i in fixed.indices where solver.links[i].parent < 0 {
          fixed[i] = true
          body.p[i] = predicted[i].p
        }
      }
      neighbors.removeAll(keepingCapacity: true)
    }
    func anchor(_ i: Int, _ offset: V3) -> V3 {
      if offset == .zero { return world(body.p[i]) }
      var q = predicted[i].q
      if let child = solver.links.firstIndex(where: { $0.parent == i }) {
        let a = predicted[child].p - predicted[i].p
        let b = body.p[child] - body.p[i]
        if length_squared(a) > 1e-10 && length_squared(b) > 1e-10 {
          q = simd_quatf(from: normalize(a), to: normalize(b)) * q
        }
      }
      return world(body.p[i] + q.act(offset))
    }
    func constrain() {
      for i in solver.links.indices {
        let j = solver.links[i].parent
        if j >= 0 {
          let delta = body.p[i] - body.p[j]
          let len = length(delta)
          if len > 1e-8 {
            let c = delta * ((len - body.rest[i]) / len)
            if !fixed[i] { body.p[i] -= c * (fixed[j] ? 1 : 0.5) }
            if !fixed[j] { body.p[j] += c * (fixed[i] ? 1 : 0.5) }
          }
        }
        if solver.balance != nil { body.p[i].y = max(radii[i], body.p[i].y) }
      }
    }
    func finish(_ preparing: Bool) {
      var aligned = Set<Int>()
      for i in solver.pose.indices {
        solver.pose[i].p = body.p[i]
        let j = solver.links[i].parent
        guard j >= 0, !aligned.contains(j) else { continue }
        let a = predicted[i].p - predicted[j].p
        let b = body.p[i] - body.p[j]
        if length_squared(a) > 1e-10 && length_squared(b) > 1e-10 {
          solver.pose[j].q = simd_quatf(from: normalize(a), to: normalize(b)) * predicted[j].q
          aligned.insert(j)
        }
      }
      solver.diagnostics.actorContacts = neighbors.count
      solver.diagnostics.center = body.p.reduce(.zero, +) / Float(body.p.count)
      solver.measureTargets()
      solver.solveAnatomy()
      if preparing { solver.remember() } else { solver.solveSheets() }
    }
  }
  private struct Obstacle {
    let inverse, matrix: simd_float4x4
    let half, center: V3
    let shape: SceneShape
    init(_ o: SceneObject) {
      var transform = o.transform
      let scale = simd_abs(transform.scale)
      transform.scale = .one
      matrix = transform.matrix
      inverse = matrix.inverse
      shape = o.shape
      if let m = o.mesh {
        let b = m.bounds
        half = scale * (b.max - b.min) * 0.5
        center = (b.max + b.min) * o.transform.scale * 0.5
      } else {
        half = scale * 0.5
        center = .zero
      }
    }
    func sweep(_ w: SweptSpan) -> SweepHit? {
      func local(_ p: V3) -> V3 {
        let v = inverse * SIMD4(p, 1)
        return V3(v.x, v.y, v.z) - center
      }
      let span = SweptSpan(
        a: local(w.a), b: local(w.b), endA: local(w.endA), endB: local(w.endB), r: w.r, s: w.s)
      let radius = half.max()
      let hit =
        shape == .sphere
        ? span.sweep(SweptSpan(a: .zero, b: .zero, endA: .zero, endB: .zero, r: radius, s: radius))
        : span.sweepBox(shape == .plane ? V3(half.x, 0, half.z) : half)
      guard let hit else { return nil }
      let n = matrix * SIMD4(hit.normal, 0)
      return SweepHit(time: hit.time, u: hit.u, v: 0, normal: V3(n.x, n.y, n.z), depth: hit.depth)
    }
  }
  private struct Span {
    let actor, i, j: Int
    let sweep: SweptSpan
    let lo, hi: V3
    func touches(_ index: Int) -> Bool { i == index || j == index }
  }
  private struct Grip {
    let spec: Grasp
    let a, b: Actor
    let i, j: Int
    var lambda = V3.zero
    var broken = false
    func separation() -> V3 {
      let delta = a.anchor(i, spec.offset) - b.anchor(j, spec.targetOffset)
      let auto = spec.offset == .zero && spec.targetOffset == .zero
      let distance = spec.gap ?? (auto ? a.radii[i] * a.scale + b.radii[j] * b.scale : 0)
      let len = length(delta)
      return len > 1e-7 ? delta * ((len - distance) / len) : V3(-distance, 0, 0)
    }
    mutating func begin(_ tick: Int) {
      lambda = .zero
      if tick == 0 { broken = false }
      guard spec.active(at: tick), !broken else { return }
      if spec.breakDistance > 0 && length(separation()) > spec.breakDistance { broken = true }
      if !broken {
        a.fixed[i] = false
        b.fixed[j] = false
      }
    }
    mutating func project() {
      let x = a.weight(i)
      let y = b.weight(j)
      guard x + y > 0 else { return }
      let alpha = spec.compliance * 14400
      let delta = -(separation() + lambda * alpha) / (x + y + alpha)
      lambda += delta
      a.displace(i, delta * x)
      b.displace(j, -delta * y)
    }
    func report(_ tick: Int) {
      guard spec.active(at: tick) else { return }
      let gap = length(separation())
      for actor in [a, b] {
        if broken {
          actor.solver.diagnostics.brokenGrasps += 1
        } else {
          actor.solver.diagnostics.activeGrasps += 1
          actor.solver.diagnostics.graspError = max(actor.solver.diagnostics.graspError, gap)
        }
      }
    }
  }
  private var grips = [Grip](), active = [Int]()
  private var actors = [Actor](), obstacles = [Obstacle](), spans = [Span]()
  private var byID = [UUID: AssemblyPose]()
  private var tick = -1
  public private(set) var prepared = false
  public var count: Int { actors.count }
  public static func needed(_ objects: [SceneObject]) -> Bool {
    var count = 0
    var prop = false
    for o in objects {
      if o.grasps?.isEmpty == false { return true }
      if o.assembly?.pushControl != nil {
        count += 1
      } else if o.assembly == nil && o.rig == nil {
        prop = true
      }
    }
    return count > 1 || (prop && count > 0)
  }
  public init(_ objects: [SceneObject], previews: [UUID: [TargetSample]] = [:]) throws {
    var participants = Set<UUID>()
    for o in objects {
      for grip in o.grasps ?? [] {
        participants.insert(o.id)
        participants.insert(grip.target)
      }
    }
    if !participants.isEmpty { try RenderScene(objects: objects).validateGrasps() }
    for o in objects {
      if let a = o.assembly {
        if a.pushControl == nil && !participants.contains(o.id) { continue }
        let pose = try AssemblyPose(a, root: o, interacting: true)
        pose.preview(previews[o.id])
        guard let solver = pose.animation else { continue }
        let body = solver.balance ?? BalanceSolver(.init(hips: 0, feet: [], push: 0, mass: 20))
        actors.append(Actor(o, pose, solver, body))
        byID[o.id] = pose
      } else if o.rig == nil {
        obstacles.append(Obstacle(o))
      }
    }
    for a in actors {
      for g in a.root.grasps ?? [] {
        guard let b = actors.first(where: { $0.root.id == g.target }),
          let i = a.pose.instance.definition.frameIDs.firstIndex(of: g.source),
          let j = b.pose.instance.definition.frameIDs.firstIndex(of: g.frame)
        else { throw StudioError.invalid("Invalid grasp endpoint") }
        grips.append(Grip(spec: g, a: a, b: b, i: i, j: j))
      }
    }
  }
  public func pose(_ id: UUID) -> AssemblyPose? { byID[id] }
  private func held(_ a: Span, _ b: Span) -> Bool {
    for index in active {
      let g = grips[index]
      if actors[a.actor] === g.a && actors[b.actor] === g.b && a.touches(g.i) && b.touches(g.j) {
        return true
      }
      if actors[b.actor] === g.a && actors[a.actor] === g.b && b.touches(g.i) && a.touches(g.j) {
        return true
      }
    }
    return false
  }
  private func project(_ continuous: Bool) {
    spans.removeAll(keepingCapacity: true)
    for (k, actor) in actors.enumerated() {
      for i in actor.body.p.indices {
        let parent = actor.solver.links[i].parent
        let j = parent < 0 ? i : parent
        let p = actor.world(actor.body.p[i])
        let q = actor.world(actor.body.p[j])
        let start = continuous ? actor.world(actor.previous[i]) : p
        let end = continuous ? actor.world(actor.previous[j]) : q
        let path = SweptSpan(
          a: start, b: end, endA: p, endB: q, r: actor.radii[i] * actor.scale,
          s: actor.radii[j] * actor.scale)
        spans.append(Span(actor: k, i: i, j: j, sweep: path, lo: path.lower, hi: path.upper))
        for item in obstacles {
          guard let hit = item.sweep(path) else { continue }
          let x = actor.weight(i) * (1 - hit.u)
          let y = actor.weight(j) * hit.u
          let mass = x * (1 - hit.u) + y * hit.u
          guard mass > 1e-9 else { continue }
          let move = hit.normal * (hit.depth / mass)
          actor.displace(i, move * x)
          actor.displace(j, move * y)
          actor.solver.diagnostics.contacts += 1
          if hit.time > 0 { actor.solver.diagnostics.sweptContacts += 1 }
        }
      }
    }
    spans.sort { $0.lo.x < $1.lo.x }
    for i in spans.indices {
      let a = spans[i]
      for j in (i + 1)..<spans.count {
        let b = spans[j]
        if b.lo.x > a.hi.x { break }
        if any(a.hi .< b.lo) || any(b.hi .< a.lo) { continue }
        let left = actors[a.actor]
        let right = actors[b.actor]
        if left === right {
          if a.i == a.j || b.i == b.j || a.i == b.j || a.j == b.i || a.j == b.j { continue }
          if b.touches(left.solver.links[a.j].parent) || a.touches(left.solver.links[b.j].parent) {
            continue
          }
        } else if held(a, b) {
          continue
        }
        guard let hit = a.sweep.sweep(b.sweep) else { continue }
        let t = hit.u
        let h = hit.v
        let x = left.weight(a.i) * (1 - t)
        let y = left.weight(a.j) * t
        let z = right.weight(b.i) * (1 - h)
        let k = right.weight(b.j) * h
        let mass = x * (1 - t) + y * t + z * (1 - h) + k * h
        guard mass > 1e-9 else { continue }
        // A span initially touching can cross in one tick. Stop the
        // approaching component even when the first impact time is zero.
        let incoming = max(0, -dot(a.sweep.motion(t) - b.sweep.motion(h), hit.normal))
        let stop = min(hit.depth, incoming)
        let correction = stop + min(hit.depth - stop, 0.06) * 0.42
        let c = hit.normal * (correction / mass)
        left.displace(a.i, c * x)
        left.displace(a.j, c * y)
        right.displace(b.i, -c * z)
        right.displace(b.j, -c * k)
        if hit.time > 0 {
          left.solver.diagnostics.sweptContacts += 1
          if left !== right { right.solver.diagnostics.sweptContacts += 1 }
        }
        if left !== right {
          left.neighbors.insert(b.actor)
          right.neighbors.insert(a.actor)
        }
      }
    }
  }
  private func step(_ t: Int, _ cache: Bool) {
    for a in actors { a.step(t) }
    active.removeAll(keepingCapacity: true)
    for i in grips.indices {
      grips[i].begin(t)
      if grips[i].spec.active(at: t) && !grips[i].broken { active.append(i) }
    }
    for pass in 0..<4 {
      for actor in actors { actor.constrain() }
      if !active.isEmpty {
        for _ in 0..<3 {
          for actor in actors { actor.constrain() }
          for i in active { grips[i].project() }
        }
      }
      project(pass == 0 || pass == 3)
    }
    for g in grips { g.report(t) }
    for a in actors { a.finish(cache) }
  }
  public func prepareMetal() throws -> Bool {
    guard !prepared, tick < 0, !actors.isEmpty, actors.allSatisfy({ $0.solver.canCache }),
      actors.reduce(0, { $0 + $1.solver.diagnostics.particles + $1.solver.links.count }) <= 12288
    else { return false }
    for t in 0...720 { step(t, true) }
    for a in actors { try a.solver.complete() }
    prepared = true
    return true
  }
  public func evaluate(at time: Int) {
    let target = min(720, max(time, 0))
    if target == tick {
      for a in actors { a.pose.evaluate(a.root.transform, tick: tick) }
      return
    }
    if !prepared {
      if target < tick { tick = -1 }
      while tick < target {
        tick += 1
        step(tick, false)
      }
    }
    tick = target
    for a in actors {
      a.pose.invalidateFrame()
      a.pose.evaluate(a.root.transform, tick: tick)
    }
  }
}
