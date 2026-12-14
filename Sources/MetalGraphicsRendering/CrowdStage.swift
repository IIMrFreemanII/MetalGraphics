import Foundation
import MetalGraphicsPhysics
import simd

/// Own the cross-root solve under MotionClock's document lock. The cached
/// result is independent of selection, overlays, camera and playback order.
public final class CrowdStage {
  typealias P = SIMD2<Float>
  struct Key: Equatable {
    let root: UUID, revision: UUID, transform: SceneTransform
    var generator: GeneratorInstance?
  }
  private var keys = [Key]()
  private var limbs = LimbContacts()
  private var lastTick = -1
  private var lastPreview = [ReachKey]()
  private var lastOwner: UUID?
  public func resolveLimbs(
    _ groups: [(SceneObject, CrowdTrack)], characters: [(SceneObject, ModelAnimator)],
    at t: Int, owner: UUID? = nil, preview: [ReachKey] = []
  ) throws {
    guard lastTick != t || lastPreview != preview || lastOwner != owner else { return }
    limbs.begin(t)
    for (root, track) in groups {
      if !track.settings.usesLimbs {
        track.lead?.limbPose = nil
        continue
      }
      for actor in track.detailed { limbs.add(actor.model, try actor.rest(root, t).transform) }
      if track.settings.foreground, let lead = track.lead {
        let p = root.transform.matrix * SIMD4(track.leadOrigin(lead, t), 1)
        var transform = root.transform
        transform.position = [p.x, p.y, p.z]
        limbs.add(lead, transform)
      }
    }
    for (o, actor) in characters {
      guard o.generator?.dynamics?.limbContacts == true else {
        actor.limbPose = nil
        continue
      }
      let d = contact(o.id, at: t).delta
      var transform = o.transform
      transform.position += V3(d.x, 0, d.y)
      limbs.add(actor, transform, owner == o.id ? preview : [])
    }
    limbs.solve()
    lastOwner = owner
    lastPreview = preview
    lastTick = t
  }
  private var offsets = [UUID: CrowdResponse]()
  public init() {}
  public func contact(_ id: UUID, at tick: Int) -> PedestrianContact {
    offsets[id]?.sample(tick) ?? PedestrianContact()
  }
  public func bind(
    _ groups: [(SceneObject, CrowdTrack)], characters: [(SceneObject, ModelAnimator)] = [],
    objects: [SceneObject] = []
  ) throws {
    for (root, track) in groups {
      let source = track.settings.terrainID.flatMap { id in
        objects.first { $0.id == id && $0.canSupportWalkers }
      }
      try track.bindFloor(source, to: root)
    }
    var next = groups.map { Key(root: $0.0.id, revision: $0.1.revision, transform: $0.0.transform) }
    next += characters.map {
      Key(
        root: $0.0.id, revision: $0.1.meshID, transform: $0.0.transform, generator: $0.0.generator)
    }
    for (_, track) in groups where track.settings.routesEnabled {
      for id in track.settings.obstacles ?? [] {
        if let o = objects.first(where: { $0.id == id && $0.canBlockWalkers }) {
          next.append(Key(root: id, revision: o.mesh?.id ?? o.id, transform: o.transform))
        }
      }
    }
    guard keys != next || groups.contains(where: { !$0.1.bound }) else { return }
    for (root, track) in groups { try track.navigate(root, objects) }
    var bodies = [Pedestrian]()
    var owners = [(UUID, Int, simd_float4x4)]()
    func planar(_ m: simd_float4x4, _ p: P, _ w: Float) -> P {
      let v = m * SIMD4(p.x, 0, p.y, w)
      return [v.x, v.z]
    }
    func size(_ m: simd_float4x4) -> Float { max(length(m.columns.0), length(m.columns.2)) }
    func character(
      _ id: UUID, _ animator: ModelAnimator, _ m: simd_float4x4, _ inverse: simd_float4x4,
      _ index: Int
    ) {
      let path = (0...720).map { t -> P in
        let point = m * SIMD4(animator.pathPosition(t), 1)
        return [point.x, point.z]
      }
      let scale = size(m)
      bodies.append(
        Pedestrian(
          start: path[0], velocity: .zero, level: m.columns.3.y, radius: 0.31 * scale,
          mass: 73 * scale * scale * scale, path: path))
      owners.append((id, index, inverse))
    }
    for (o, track) in groups where track.settings.physical {
      let m = o.transform.matrix
      let inverse = m.inverse
      let plan = track.plan
      // A single parallel formation with guaranteed lane separation and
      // no other actors does not need any history or broad phase.
      if groups.count == 1 && characters.isEmpty && !track.settings.foreground && plan.pairs == 0
        && track.routes.isEmpty
      {
        continue
      }
      for i in plan.slot.indices {
        let k = plan.slot[i]
        let a = plan.paths[k]
        let g = plan.gait[k]
        let e = plan.pushes[k]
        let s = size(m) * g.x
        if let route = track.routes[k] {
          let path = (0...720).map { planar(m, route.center($0, event: e), 1) }
          bodies.append(
            Pedestrian(
              start: path[0], velocity: .zero, level: m.columns.3.y, radius: 0.29 * s,
              mass: 72 * s * s * s, path: path))
          owners.append((o.id, k, inverse))
          continue
        }
        let push = P(a.w, -a.z) * (e.x / g.w)
        bodies.append(
          Pedestrian(
            start: planar(m, P(a.x, a.y), 1), velocity: planar(m, P(a.z, a.w), 0),
            push: planar(m, push, 0), time: e.y, level: m.columns.3.y, radius: 0.29 * s,
            mass: 72 * s * s * s))
        owners.append((o.id, k, inverse))
      }
      if track.settings.foreground {
        try track.setupLead(o)
        if let lead = track.lead {
          var origin = m
          origin.columns.3 = m * SIMD4<Float>(0, 0, 1.55, 1)
          character(o.id, lead, origin, inverse, -1)
        }
      }
    }
    if !bodies.isEmpty || characters.count > 1 {
      for (o, actor) in characters {
        let m = o.transform.matrix
        character(o.id, actor, m, matrix_identity_float4x4, -2)
      }
    }
    var surfaces = [UUID: (WalkerFloor, simd_float4x4)]()
    for (root, track) in groups
    where track.settings.physical
      && (track.settings.terrainID != nil || track.settings.ground != .flat)
    {
      surfaces[root.id] = (track.floor, root.transform.matrix)
    }
    func support(_ i: Int, _ p: P) -> Float {
      let (id, _, inverse) = owners[i]
      guard let (floor, m) = surfaces[id] else { return bodies[i].level }
      let q = inverse * SIMD4(p.x, bodies[i].level, p.y, 1)
      return (m * SIMD4(q.x, floor.height(q.x, q.z), q.z, 1)).y
    }
    let solve = try PedestrianWorld(bodies, support: surfaces.isEmpty ? nil : support)
    var lanes = [UUID: [Int: CrowdResponse]]()
    var contacts = [UUID: CrowdResponse]()
    for (i, values) in solve.tracks {
      let (id, k, inverse) = owners[i]
      var response = CrowdResponse()
      response.samples = values.map { input in
        var v = input
        v.delta = planar(inverse, v.delta, 0)
        v.velocity = planar(inverse, v.velocity, 0)
        return v
      }
      response.begin = values.firstIndex { $0.contacts > 0 } ?? 721
      response.end = values.lastIndex { $0.contacts > 0 } ?? -1
      if k == -2 { contacts[id] = response } else { lanes[id, default: [:]][k] = response }
    }
    for (_, track) in groups { track.bound = false }
    for (o, track) in groups {
      let local = lanes[o.id] ?? [:]
      let pairs = solve.encounters.filter {
        owners[Int($0.x)].0 == o.id || owners[Int($0.y)].0 == o.id
      }
      try track.install(local, pairs: pairs.count, world: solve)
    }
    lastTick = -1
    offsets = contacts
    keys = next
  }
}

extension CrowdTrack {
  func install(_ lanes: [Int: CrowdResponse], pairs: Int, world: PedestrianWorld) throws {
    var contacts = lanes
    if settings.usesLimbs {
      for key in lanes.keys { contacts[key]?.planLanding = true }
    }
    leadResponse = contacts.removeValue(forKey: -1) ?? CrowdResponse()
    responses = contacts
    physicalPairs = pairs
    livePairs = world.pairs
    residual = world.penetration
    tick = -1
    prepared = false
    let plan = self.plan
    let c = settings
    var chosen = plan.slot.indices.filter { c.edits[$0]?.quality == .detailed }
    if chosen.count < c.budget {
      var candidates = [(Int, Float)]()
      for i in plan.slot.indices {
        let k = plan.slot[i]
        guard plan.pushes[k].z == 0 else { continue }
        let w = plan.windows[k]
        let a = plan.paths[k]
        let contact = contacts[k]?.begin
        guard contact != nil || w.x <= 6 || w.z <= 6 else { continue }
        let p = SIMD2(a.x - c.focusX, a.y - c.focusZ)
        let v = SIMD2(a.z, a.w)
        let closest =
          plan.routeDistance[k] ?? length(p + v * max(0, min(6, -dot(p, v) / dot(v, v))))
        let score = contact.map { Float($0) / 120 - 100 } ?? (plan.pushes[k].x != 0 ? -10 : closest)
        candidates.append((i, score))
      }
      candidates.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
      chosen += candidates.prefix(c.budget - chosen.count).map { $0.0 }
    }
    detailed.removeAll()
    for i in chosen.sorted() {
      let k = plan.slot[i]
      let route = CrowdRoute(
        path: plan.paths[k], gait: plan.gait[k], event: plan.pushes[k], windows: plan.windows[k],
        ground: floor, navigation: routes[k], response: contacts[k] ?? CrowdResponse())
      let animator = try ModelAnimator(walker: Self.binding.get())
      animator.drive(route)
      detailed.append(FeaturedWalker(index: i, slot: k, route: route, model: animator))
    }
    bound = true
  }
}

struct FeaturedWalker {
  let index, slot: Int
  let route: CrowdRoute
  let model: ModelAnimator
  func rest(_ root: SceneObject, _ t: Int) throws -> SceneObject {
    var pose = RigPose(root: root)
    let (_, mesh) = try CrowdTrack.character.get()
    pose.add(
      RigPart(
        "Walker " + String(index), route.origin(t), V3(repeating: route.gait.x), .one, mesh: mesh),
      orientation: route.orientation(t))
    return pose.parts[0]
  }
  func parts(_ root: SceneObject, _ t: Int) throws -> [SceneObject] {
    var body = try rest(root, t)
    try model.apply(&body, at: t)
    return [body] + model.parts(body, at: t)
  }
}
