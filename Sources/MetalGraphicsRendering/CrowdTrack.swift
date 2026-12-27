import Foundation
import MetalGraphicsPhysics
import simd

public struct WalkerSample: Sendable {
  public let index: Int
  public let origin, velocity: SIMD2<Float>
  public let root, leftFoot, rightFoot: SIMD3<Float>
  public let pace, phase, scale, heading, initialPhase, blend, displacement: Float
  public let contacts: Int
  public let goal: SIMD2<Float>, route: [SIMD2<Float>], blocked: Bool
  public let contact: PedestrianContact
  public let limbs: LimbContactReport
  public let featured: Bool
  public let gain, ground, leftHeight, rightHeight: Float
  public var quality: CrowdQuality { gain > 0 ? .detailed : blend > 0 ? .reduced : .crowd }
}
public struct CrowdReport: Sendable {
  public let tick, total, columns, reduced, transitioning, encounters: Int
  public let foreground, prepared: Bool
  public let kernelMilliseconds: Double
  public let bufferBytes, templateVertices, templateTriangles, distant, vertices, triangles: Int
  public let actor: WalkerSample
  public let featured, full, physicalPairs, colliding: Int
  public let penetration: Float
  public let terrainBound: Bool
}
/// One immutable template and one Metal solve per root and simulation tick.
/// The detailed foreground rig stays separate from the pedestrian palette.
public final class CrowdTrack {
  public private(set) var settings: CrowdSettings
  public private(set) var phase: Float
  var plan: CrowdPlan
  var routes = [Int: WalkPath]()
  func navigate(_ root: SceneObject, _ objects: [SceneObject]) throws {
    routes.removeAll(keepingCapacity: true)
    guard settings.routesEnabled else { return }
    // Recompute from the authored lanes when an obstacle moves away.
    if !plan.routeDistance.isEmpty { plan = CrowdPlan(settings, phase: phase) }
    let inverse = root.transform.matrix.inverse
    let blocks = (settings.obstacles ?? []).compactMap { id in
      objects.first { $0.id == id && $0.canBlockWalkers }.map { WalkNavigation.Block($0, inverse) }
    }
    for i in plan.slot.indices {
      let k = plan.slot[i]
      let a = plan.paths[k]
      let g = plan.gait[k]
      let start = SIMD2(a.x, a.y)
      let dir = SIMD2(a.z, a.w)
      let custom = settings.edits[i]?.goal
      let goal = custom ?? (start + dir * 6)
      let planner = WalkNavigation(
        blocks: blocks, floor: floor, radius: 0.36 * g.x, scale: g.x,
        missing: settings.terrainID != nil && imported == nil)
      if let path = planner.plan(start, goal, dir / g.w, custom: custom != nil) {
        routes[k] = path
        let focus = path.focus([settings.focusX, settings.focusZ], settings.radius)
        plan.routeDistance[k] = focus.distance
        plan.windows[k].x = focus.begin
        plan.windows[k].y = focus.end
      }
    }
    if !routes.isEmpty {
      // Routed encounters use the solved contacts. Remove predictions
      // for straight lanes, retaining authored impulse windows.
      for k in plan.windows.indices {
        let event = plan.pushes[k]
        plan.windows[k].z = event.x == 0 ? 20 : event.y - 0.23
        plan.windows[k].w = event.x == 0 ? -20 : event.y + 1.65
      }
    }
    kernel.setWindows(plan.windows)
    surface = try settings.ground.mesh(plan, settings.elevation, routes: routes)

  }
  private var kernel: CrowdKernel
  var revision = UUID(), bound = false
  var detailed = [FeaturedWalker]()
  var responses = [Int: CrowdResponse]()
  var leadResponse = CrowdResponse()
  var physicalPairs = 0, livePairs = [Int](), residual = [Float]()
  private var surface: SceneMesh?
  private var imported: CrowdSurface?
  var floor: WalkerFloor {
    WalkerFloor(shape: settings.ground, relief: settings.elevation, surface: imported)
  }
  private var floorKey: FloorKey?
  struct FloorKey: Equatable { let mesh: UUID, terrain: SceneTransform, group: SceneTransform }
  func bindFloor(_ source: SceneObject?, to root: SceneObject) throws {
    let key = source.flatMap { o in
      o.mesh.map { FloorKey(mesh: $0.id, terrain: o.transform, group: root.transform) }
    }
    guard key != floorKey else { return }
    let grid = try source.flatMap { o in
      try o.mesh.map {
        try CrowdSurface(mesh: $0, matrix: root.transform.matrix.inverse * o.transform.matrix)
      }
    }
    kernel = try CrowdKernel(plan, settings, surface: grid)
    imported = grid
    floorKey = key
    bound = false
    tick = -1
  }
  private let template: CrowdMesh, distantMesh: CrowdMesh
  private var distantMatrices = [SkinMatrix]()
  var tick = -1
  private var matrices = [SkinMatrix](), reports = [SIMD4<Float>]()
  public internal(set) var prepared = false
  var lead: ModelAnimator?
  private var leadObject: SceneObject?
  static let character = Result { () throws -> (GeneratorInstance, SceneMesh) in
    let def = GeneratorDefinition(source: "Geometry.biped()", geometry: .biped())
    var g = GeneratorInstance(
      def, overrides: ["Head": 0.87, "Arms": 1.045, "Legs": 1.055, "Torso": 1.05, "Width": 1.025])
    g.secondary = SecondaryControls(.portrait)
    g.secondary?.cap = true
    g.dynamics = BodyDynamics()
    g.body = BodyControls()
    return (g, try def.geometry.mesh(overrides: g.overrides))
  }
  static let binding = Result { () throws -> ModelAnimator.WalkerBinding in
    let (g, mesh) = try character.get()
    var body = SceneObject(shape: .mesh)
    body.mesh = mesh
    body.generator = g
    return try ModelAnimator.WalkerBinding(ModelAnimator(body))
  }
  public init(_ c: CrowdSettings, phase: Float = 0) throws {
    try c.validate()
    guard (0...1).contains(phase) else { throw StudioError.invalid("Invalid crowd phase.") }
    settings = c
    self.phase = phase
    plan = CrowdPlan(c, phase: phase)
    kernel = try CrowdKernel(plan, c)
    surface = try c.ground.mesh(plan, c.elevation)
    template = try CrowdMesh.shared.get()
    distantMesh = try CrowdMesh.distant.get()
  }
  /// Keep the lead's prepared motion and vertex binding during route edits.
  public func configure(_ c: CrowdSettings, phase: Float) throws {
    guard settings != c || self.phase != phase else { return }
    try c.validate()
    guard (0...1).contains(phase) else { throw StudioError.invalid("Invalid crowd phase.") }
    var old = settings
    old.actor = c.actor
    if old != c || self.phase != phase {
      let next = CrowdPlan(c, phase: phase)
      let surface = try c.ground.mesh(next, c.elevation)
      kernel = try CrowdKernel(next, c, surface: imported)
      self.surface = surface
      revision = UUID()
      bound = false
      plan = next
      tick = -1
      prepared = false
      self.phase = phase
    }
    settings = c
  }
  private func solve(_ index: Int, root: SceneObject? = nil) throws {
    if !bound {
      let o = root ?? SceneObject(shape: .cube)
      try CrowdStage().bind([(o, self)])
    }
    let t = max(0, min(720, index))
    if tick == t { return }
    (distantMatrices, matrices, reports) = try kernel.evaluate(
      t, distant: plan.distant, contacts: responses, routes: routes)
    tick = t
  }
  public func prepare(_ root: SceneObject) throws {
    try solve(0, root: root)
    for actor in detailed { try actor.model.prepare() }
    if settings.foreground {
      try setupLead(root)
      try lead?.prepare()
    }
    prepared = true
  }
  func leadOrigin(_ lead: ModelAnimator, _ t: Int) -> V3 {
    let d = leadResponse.sample(t).delta
    let p = lead.pathPosition(t)
    return V3(d.x, floor.height(p.x + d.x, p.z + 1.55 + d.y), 1.55 + d.y)
  }
  func setupLead(_ root: SceneObject) throws {
    if lead != nil { return }
    let (g, mesh) = try Self.character.get()
    var pose = RigPose(root: root)
    pose.add(RigPart("Lead", [0, 0, 1.55], .one, .one, mesh: mesh))
    var body = pose.parts[0]
    body.generator = g
    lead = try ModelAnimator(walker: Self.binding.get())
    leadObject = body
  }
  public func objects(_ root: SceneObject, at t: Int) throws -> [SceneObject] {
    try solve(t, root: root)
    var pose = RigPose(root: root)
    func add(_ name: String, _ model: CrowdMesh, _ palette: [SkinMatrix]) {
      guard !palette.isEmpty else { return }
      let motion = VertexMotion(
        weights: model.weights, matrices: palette, walkerCount: palette.count / 12)
      pose.add(
        RigPart(name, .zero, .one, .one, mesh: model.mesh), metal: 0, roughness: 0.72,
        motion: motion)
    }
    func remaining(_ palette: [SkinMatrix], _ start: Int) -> [SkinMatrix] {
      if detailed.isEmpty { return palette }
      var result = palette
      for lane in detailed.map(\.slot).sorted(by: >) {
        let k = (lane - start) * 12
        if k >= 0 && k < result.count { result.removeSubrange(k..<(k + 12)) }
      }
      return result
    }
    add("Walkers", template, remaining(matrices, plan.distant))
    add("Distant", distantMesh, remaining(distantMatrices, 0))
    if let surface {
      pose.add(
        RigPart("Terrain", .zero, .one, [0.32, 0.46, 0.40], mesh: surface), metal: 0,
        roughness: 0.88)
    }
    var parts = pose.parts
    if root.rig?.debug == true {
      let w = try walker(settings.actor, at: tick)
      let color =
        w.contact.contacts > 0 || w.limbs.count > 0
        ? V3(1, 0.12, 0.055)
        : w.gain > 0
          ? V3(0.47, 0.96, 0.24) : V3(0.105, 0.82, 1) * (1 - w.blend) + V3(1, 0.51, 0.055) * w.blend
      var marks = RigPose(root: root)
      marks.add(
        RigPart(
          "Footprint", [w.root.x, w.ground + 0.009, w.root.z], [0.79, 0.79, 0.009], color,
          mesh: MachineMeshes.wheel), orientation: simd_quatf(angle: Float.pi / 2, axis: [1, 0, 0]))
      marks.add(
        RigPart(
          "Locator", w.root + V3(0, 1.035 * w.scale, 0), V3(repeating: 0.124), color, 0, .sphere))
      parts.append(contentsOf: marks.parts)
    }
    for i in parts.indices where parts[i].deformation != nil {
      parts[i].material.baseMap = template.atlas
    }
    for actor in detailed { parts.append(contentsOf: try actor.parts(root, tick)) }
    if settings.foreground {
      try setupLead(root)
      if let lead, var body = leadObject {
        var rig = RigPose(root: root)
        rig.add(RigPart("Lead", leadOrigin(lead, tick), .one, .one, mesh: body.mesh))
        body.transform = rig.parts[0].transform
        body.name = rig.parts[0].name
        try lead.apply(&body, at: tick)
        body.generator = nil
        parts.append(body)
        parts.append(contentsOf: lead.parts(body, at: tick))
      }
    }
    return parts
  }
  public func walker(_ index: Int, at t: Int) throws -> WalkerSample {
    guard plan.paths.indices.contains(index) else {
      throw StudioError.invalid("Walker index outside the crowd.")
    }
    try solve(t)
    let slot = plan.slot[index]
    let a = plan.paths[slot]
    let g = plan.gait[slot]
    let r = reports[slot]
    func point(_ j: Int) -> V3 {
      let m =
        slot < plan.distant
        ? distantMatrices[slot * 12 + j].t : matrices[(slot - plan.distant) * 12 + j].t
      return [m.x, m.y, m.z]
    }
    let actor = detailed.first { $0.slot == slot }
    let contact = responses[slot]?.sample(tick) ?? PedestrianContact()
    func elevation(_ j: Int) -> Float {
      let p = point(j)
      return floor.height(p.x, p.z)
    }
    let path = routes[slot]
    let time = Float(tick) / 120
    let direction = path?.direction(time) ?? SIMD2(a.z, a.w) / g.w
    let velocity = path.map { direction * ($0.length / 6) } ?? SIMD2(a.z, a.w)
    let goal = settings.edits[index]?.goal ?? SIMD2(a.x + 6 * a.z, a.y + 6 * a.w)
    return WalkerSample(
      index: index, origin: [a.x, a.y], velocity: velocity + contact.velocity,
      root: point(0), leftFoot: point(4),
      rightFoot: point(9), pace: g.y, phase: r.y, scale: g.x, heading: atan2(a.z, a.w),
      initialPhase: g.z, blend: r.x, displacement: r.w, contacts: Int(r.z), goal: goal,
      route: path?.nodes ?? [], blocked: path?.blocked ?? false, contact: contact,
      limbs: actor?.model.limbReport(at: tick) ?? LimbContactReport(), featured: actor != nil,
      gain: actor?.route.frame(tick).gain ?? 0, ground: elevation(0),
      leftHeight: elevation(4), rightHeight: elevation(9))
  }
  public func inspect(_ index: Int, at t: Int) throws -> CrowdReport {
    let actor = try walker(index, at: t)
    var active = 0
    var blend = 0
    for v in reports where v.x > 0 {
      active += 1
      if v.x < 1 { blend += 1 }
    }
    let full = detailed.count { $0.route.frame(tick).gain > 0 }
    return CrowdReport(
      tick: tick, total: settings.count, columns: plan.columns, reduced: max(0, active - full),
      transitioning: blend, encounters: routes.isEmpty ? plan.pairs : physicalPairs,
      foreground: settings.foreground,
      prepared: prepared, kernelMilliseconds: kernel.milliseconds, bufferBytes: kernel.bytes,
      templateVertices: template.mesh.positions.count,
      templateTriangles: template.mesh.indices.count / 3, distant: plan.distant,
      vertices: (settings.count - plan.distant) * template.mesh.positions.count + plan.distant
        * distantMesh.mesh.positions.count,
      triangles: ((settings.count - plan.distant) * template.mesh.indices.count + plan.distant
        * distantMesh.mesh.indices.count) / 3, actor: actor, featured: detailed.count, full: full,
      physicalPairs: physicalPairs, colliding: livePairs[tick], penetration: residual[tick],
      terrainBound: imported != nil)
  }
}

extension CrowdSettings {
  /// F frames the entire six-second authored route, including the lead.
  var shotBounds: (min: V3, max: V3)? {
    guard (try? validate()) != nil else { return nil }
    let plan = CrowdPlan(self, phase: 0)
    var lo = V3(repeating: Float.infinity)
    var hi = -lo
    for a in plan.paths {
      let p = V3(a.x, 0, a.y)
      let end = p + V3(a.z, 0, a.w) * 6
      lo = simd_min(lo, simd_min(p, end))
      hi = simd_max(hi, simd_max(p, end))
    }
    if routesEnabled {
      for e in edits.values {
        if let p = e.goal {
          lo = simd_min(lo, V3(p.x, 0, p.y))
          hi = simd_max(hi, V3(p.x, 0, p.y))
        }
      }
    }
    if foreground {
      lo = simd_min(lo, .zero)
      hi = simd_max(hi, [0, 0, 4])
    }
    return (lo - V3(0.65, 0, 0.65), hi + V3(1, 2.2 + (ground == .flat ? 0 : elevation), 1))
  }
}

extension VertexMotion {
  /// Ordinary ray picks see the same animated triangles as X-Ray selection.
  /// Reject whole walkers against a conservative sphere before skinning.
  func walkerHit(_ mesh: SceneMesh, count: Int, origin: V3, direction: V3) -> Float? {
    let dd = length_squared(direction)
    guard dd > 0, weights.count == mesh.positions.count, matrices.count == count * 12 else {
      return nil
    }
    var nearest = Float.infinity
    var positions = [V3](repeating: .zero, count: weights.count)
    for i in 0..<count {
      let offset = i * 12
      let p = matrices[offset].t
      let delta = V3(p.x, p.y, p.z) - origin
      let closest = min(nearest, max(0, dot(direction, delta) / dd))
      if length_squared(delta - direction * closest) > 1.44 { continue }
      for j in positions.indices {
        let m = matrices[offset + Int(weights[j].joints.x)]
        positions[j] = m.rotate(mesh.positions[j]) + V3(m.t.x, m.t.y, m.t.z)
      }
      for k in stride(from: 0, to: mesh.indices.count, by: 3) {
        let a = positions[Int(mesh.indices[k])]
        let u = positions[Int(mesh.indices[k + 1])] - a
        let v = positions[Int(mesh.indices[k + 2])] - a
        let h = cross(direction, v)
        let det = dot(u, h)
        if abs(det) < 1e-8 { continue }
        let d = origin - a
        let x = dot(d, h) / det
        if x < 0 || x > 1 { continue }
        let q = cross(d, u)
        let y = dot(direction, q) / det
        if y < 0 || x + y > 1 { continue }
        let t = dot(v, q) / det
        if t >= 0 { nearest = min(nearest, t) }
      }
    }
    return nearest.isFinite ? nearest : nil
  }
}
