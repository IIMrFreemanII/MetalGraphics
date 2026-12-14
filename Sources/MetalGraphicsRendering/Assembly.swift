import Foundation
import simd

typealias V3 = SIMD3<Float>
private func validVector(_ v: V3) -> Bool { v.isFiniteVector && simd_abs(v).max() <= 10000 }
private func rotation(_ degrees: V3) -> simd_quatf {
  let v = degrees * (Float.pi / 180)
  let x = simd_quatf(angle: v.x, axis: [1, 0, 0])
  let y = simd_quatf(angle: v.y, axis: [0, 1, 0])
  let z = simd_quatf(angle: v.z, axis: [0, 0, 1])
  return z * y * x
}
private func euler(_ q: simd_quatf) -> V3 {
  let m = simd_float3x3(q)
  let y = asin(min(1, max(-1, -m[0].z)))
  if abs(m[0].z) > 0.999999 {
    return V3(0, y, atan2(-m[1].x, m[1].y)) * (180 / Float.pi)
  }
  return V3(atan2(m[1].z, m[2].z), y, atan2(m[0].y, m[0].x)) * (180 / Float.pi)
}
struct Frame: Sendable {
  var p: V3
  var q: simd_quatf
  func child(_ local: Self) -> Self { Self(p: p + q.act(local.p), q: simd_normalize(q * local.q)) }
  var matrix: simd_float4x4 {
    var m = simd_float4x4(q)
    m.columns.3 = SIMD4(p, 1)
    return m
  }
}
struct Link: Sendable {
  let parent, slot: Int
  let local: Frame
  let axis: V3
  let limits: SIMD2<Float>
  let drive: Drive?
}
private struct Placement: Sendable {
  let parent: Int
  let local: Frame
  let key: String
  let size: V3
  let shape: SceneShape
  let mesh: SceneMesh?
  let name: String
  let material: SceneMaterial
}

private final class MeshBakes: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [Result<SceneMesh,Error>?]
  init(count: Int) { values = Array(repeating: nil, count: count) }
  func set(_ result: Result<SceneMesh,Error>, at index: Int) {
    lock.withLock { values[index] = result }
  }
  func get(_ index: Int) throws -> SceneMesh { try lock.withLock { try values[index]!.get() } }
}

/// Compile topology, control references and inverse binds once, outside the display loop.
/// Encoded definitions include accepted prototype meshes. Decoding never evaluates Swift.
public final class AssemblyDefinition: Codable, Equatable, Sendable {
  /// Shared by live assembly editors and stored recipe validation.
  public static let maximumSourceBytes = 128 * 1024
  public let id: UUID
  public let source: String
  public let recipe: Assembly
  public let controls: [RigControl]
  public let frameIDs: [String]
  public let socketIDs: [String]
  public let inverseBinds: [simd_float4x4]
  public let parents: [Int]
  public let depthRanges: [Range<Int>]
  public let meshes: [String: SceneMesh]
  let actions: RigPlan
  fileprivate let links: [Link]
  fileprivate let placements: [Placement]
  func skinMesh(_ i: Int) -> SceneMesh? { placements[i].mesh }
  fileprivate let frameIndex: [String: Int]
  public var partIDs: [String] { placements.map(\.key) }
  public static func == (a: AssemblyDefinition, b: AssemblyDefinition) -> Bool {
    a === b
      || (a.id == b.id && a.source == b.source && a.recipe == b.recipe && a.meshes == b.meshes)
  }
  private enum Keys: String, CodingKey { case id, source, recipe, meshes, version }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Keys.self)
    try c.encode(1, forKey: .version)
    try c.encode(id, forKey: .id)
    try c.encode(source, forKey: .source)
    try c.encode(recipe, forKey: .recipe)
    try c.encode(meshes, forKey: .meshes)
  }
  public convenience required init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    guard try c.decode(Int.self, forKey: .version) == 1 else {
      throw StudioError.invalid("Unsupported assembly version.")
    }
    try self.init(
      id: c.decode(UUID.self, forKey: .id), source: c.decode(String.self, forKey: .source),
      recipe: c.decode(Assembly.self, forKey: .recipe),
      baked: c.decode([String: SceneMesh].self, forKey: .meshes))
  }
  public convenience init(id: UUID = UUID(), source: String, recipe: Assembly) throws {
    try self.init(id: id, source: source, recipe: recipe, baked: nil)
  }
  /// New identity for a cached definition. Retain its immutable geometry.
  public convenience init(copying old: AssemblyDefinition, id: UUID = UUID()) throws {
    try self.init(id: id, source: old.source, recipe: old.recipe, baked: old.meshes)
  }

  /// Share validated bakes when their immutable prototype is identical.
  /// Changing even one control point invalidates that prototype only.
  public convenience init(updating old: AssemblyDefinition, source: String, recipe: Assembly) throws {
    try self.init(id: old.id, source: source, recipe: recipe, baked: nil, previous: old)
  }

  private init(id: UUID, source: String, recipe: Assembly, baked: [String: SceneMesh]?,
               previous: AssemblyDefinition? = nil) throws {
    func validID(_ key: String) -> Bool {
      !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && key.utf8.count <= 96
    }
    guard source.utf8.count <= Self.maximumSourceBytes, validID(recipe.name),
      (1...4096).contains(recipe.nodes.count)
    else { throw StudioError.invalid("Invalid assembly size or name.") }
    var parameters = [RigControl]()
    var parts = [Part]()
    var sockets = [String]()
    var prototypes = [String: Geometry]()
    var frames = [String: Joint]()
    var ops = [RigOperator]()
    var ids = Set<String>()
    for item in recipe.nodes {
      let key: String
      switch item {
      case .control(let c):
        key = c.id
        guard c.min.isFinite, c.max.isFinite, c.min < c.max, c.min >= (-10000), c.max <= 10000,
          c.value >= c.min, c.value <= c.max
        else { throw StudioError.invalid("Invalid range for \(c.id)") }
        parameters.append(c)
      case .joint(let j):
        key = j.id
        frames[key] = j
      case .socket(let s):
        key = s.id
        sockets.append(key)
        frames[key] = Joint(key, parent: s.parent, at: s.position, rotation: s.rotation)
      case .prototype(let p):
        key = p.id
        prototypes[key] = p.geometry
      case .operation(let op):
        ops.append(op)
        if case .drape(let id, let parent, _, _, _, _, _, _, let color, _) = op {
          key = id
          parts.append(Part(id, .mesh("@surface/" + id), on: parent, color: color))
        } else {
          continue
        }
      case .part(let p):
        key = p.id
        parts.append(p)
      }
      guard validID(key), !key.hasPrefix("@socket/"), !key.hasPrefix("@surface/"),
        ids.insert(key).inserted
      else {
        throw StudioError.invalid("Duplicate or invalid assembly ID \(key)")
      }
    }
    guard !parts.isEmpty, parameters.count <= 64, prototypes.count <= 128, frames.count <= 1024
    else { throw StudioError.invalid("Check assembly part, joint and control counts.") }
    let slots = Dictionary(uniqueKeysWithValues: parameters.enumerated().map { ($1.id, $0) })
    var index = [String: Int]()
    var ordered = [String]()
    var compiled = [Link]()
    var ranges = [Range<Int>]()
    var rest = [Frame]()
    while !frames.isEmpty {
      let ready = frames.values.filter { j in j.parent.map { index[$0] != nil } ?? true }.sorted {
        $0.id < $1.id
      }
      guard !ready.isEmpty, ranges.count < 128 else {
        throw StudioError.invalid(
          "Cyclic, missing or too deep parent near \(frames.keys.sorted().first!)")
      }
      ranges.append(ordered.count..<(ordered.count + ready.count))
      for j in ready {
        guard validVector(j.position), validVector(j.rotation), validVector(j.axis),
          length_squared(j.axis) > 1e-12,
          j.lower.isFinite, j.upper.isFinite, j.lower <= j.upper, abs(j.lower) <= 36000,
          abs(j.upper) <= 36000
        else { throw StudioError.invalid("Invalid joint \(j.id)") }
        let parent = j.parent.flatMap { index[$0] } ?? -1
        let slot = j.drive.flatMap { slots[$0.control] } ?? -1
        if let d = j.drive {
          guard slot >= 0,
            [d.gain, d.offset, d.amplitude, d.cycles, d.phase].allSatisfy({ abs($0) <= 10000 })
          else { throw StudioError.invalid("Invalid drive for \(j.id)") }
        }
        let local = Frame(p: j.position, q: rotation(j.rotation))
        compiled.append(
          Link(
            parent: parent, slot: slot, local: local, axis: normalize(j.axis),
            limits: [j.lower, j.upper], drive: j.drive))
        rest.append(parent < 0 ? local : rest[parent].child(local))
        index[j.id] = ordered.count
        ordered.append(j.id)
        frames[j.id] = nil
      }
    }
    var assets = [String: SceneMesh]()
    var total = 0
    let plan = try RigPlan(ops, index, compiled, slots, parts, rest)
    for sheet in plan.sheets {
      let key = "@surface/" + sheet.id
      let mesh = try baked?[key] ?? sheet.mesh()
      try mesh.validate()
      guard mesh.positions.count == sheet.weights.count else {
        throw StudioError.invalid("Invalid sheet topology")
      }
      assets[key] = mesh
    }
    if let baked, Set(baked.keys) != Set(prototypes.keys).union(assets.keys) {
      throw StudioError.invalid("Prototype set changed.")
    }
    var reusable = [String: SceneMesh]()
    if let previous {
      for case .prototype(let prototype) in previous.recipe.nodes
        where prototypes[prototype.id] == prototype.geometry {
        reusable[prototype.id] = previous.meshes[prototype.id]
      }
    }
    let pending = prototypes.filter { reusable[$0.key] == nil }.sorted { $0.key < $1.key }
    let work = pending
    let results = MeshBakes(count: work.count)
    let lanes = min(work.count, 6, ProcessInfo.processInfo.activeProcessorCount)
    // Preserve errors in key order and bound peak memory for large assemblies.
    let bake: @Sendable (Int) -> Void = { lane in
      for i in stride(from: lane, to: work.count, by: lanes) {
        let (key, model) = work[i]
        let result = Result<SceneMesh,Error> {
          _ = try model.parameters()
          let mesh = try baked?[key] ?? model.mesh()
          try mesh.validate()
          return mesh
        }
        results.set(result, at: i)
      }
    }
    if lanes > 1 && work.count >= 8 {
      DispatchQueue.concurrentPerform(iterations: lanes, execute: bake)
    } else {
      for lane in 0..<lanes { bake(lane) }
    }
    for i in work.indices { reusable[work[i].key] = try results.get(i) }
    for (key, mesh) in reusable {
      total += mesh.positions.count
      guard total <= 4_000_000 else {
        throw StudioError.invalid("Assembly prototype budget exceeded.")
      }
      assets[key] = mesh
    }
    var placements = [Placement]()
    for part in parts {
      let material = SceneMaterial(
        baseColor: part.color, roughness: part.roughness ?? 0.32, metallic: part.metallic ?? 0.26,
        emission: part.emission ?? .zero, emissionStrength: part.strength ?? 0)
      guard material.isValid else {
        throw StudioError.invalid("Invalid material for part " + part.id)
      }
      guard let parent = index[part.parent], validID(part.name), validVector(part.position),
        validVector(part.rotation), validVector(part.size), part.size.min() > 0
      else { throw StudioError.invalid("Invalid placement or parent of \(part.id)") }
      var mesh: SceneMesh?
      let shape: SceneShape
      switch part.shape {
      case .sphere: shape = .sphere
      case .box: shape = .cube
      case .mesh(let key):
        guard let m = assets[key] else { throw StudioError.invalid("Missing prototype \(key)") }
        mesh = m
        shape = .mesh
      }
      placements.append(
        Placement(
          parent: parent, local: Frame(p: part.position, q: rotation(part.rotation)), key: part.id,
          size: part.size, shape: shape, mesh: mesh, name: part.name, material: material))
    }
    actions = try plan.binding(placements.map { $0.mesh }, rest)
    self.id = id
    self.recipe = recipe
    self.source = source
    self.placements = placements
    controls = parameters
    frameIndex = index
    frameIDs = ordered
    socketIDs = sockets.sorted()
    links = compiled
    depthRanges = ranges
    parents = compiled.map(\.parent)
    inverseBinds = rest.map { $0.matrix.inverse }
    meshes = assets
  }
}
public struct SocketMesh: Codable, Equatable, Sendable {
  public let mesh: SceneMesh
  public let material: SceneMaterial
  public let transform: SceneTransform
  public init(
    mesh: SceneMesh, material: SceneMaterial, transform: SceneTransform = SceneTransform()
  ) {
    self.mesh = mesh
    self.material = material
    self.transform = transform
  }
}
public struct AssemblyInstance: Codable, Equatable, Sendable {
  public let definition: AssemblyDefinition
  public let overrides: [String: Float]
  public let attachments: [String: SocketMesh]
  public let take: [TargetSample]?
  public let pushTick: Int?
  public let paint: [String: WeightLayer]?
  public let brush: SkinBrush?
  public var pushControl: String? {
    definition.actions.body.map { definition.controls[$0.push].id }
  }
  public var reachControls: [String] {
    guard let r = definition.actions.reaches.first, r.controls[0] >= 0, r.controls[1] >= 0 else {
      return []
    }
    return [definition.controls[r.controls[0]].id, definition.controls[r.controls[1]].id]
  }
  public var reachBase: SIMD3<Float> { definition.actions.reaches.first?.target ?? .zero }
  public func target(_ tick: Int) -> SIMD3<Float>? {
    guard let r = definition.actions.reaches.first, !reachControls.isEmpty else { return nil }
    var t = r.target
    for i in 0..<3 where r.controls[i] >= 0 {
      let c = definition.controls[r.controls[i]]
      t[i] += overrides[c.id] ?? c.value
    }
    if let v = take?.last(where: { $0.tick <= tick })?.value {
      t.x = v.x
      t.y = v.y
    }
    return t
  }
  public init(
    _ definition: AssemblyDefinition, overrides: [String: Float] = [:],
    attachments: [String: SocketMesh] = [:], take: [TargetSample]? = nil, pushTick: Int? = nil,
    paint: [String: WeightLayer]? = nil, brush: SkinBrush? = nil
  ) throws {
    self.definition = definition
    self.overrides = overrides
    self.take = take
    self.pushTick = pushTick
    self.paint = paint
    self.brush = brush
    self.attachments = attachments
    try validate()
  }
  public func validate() throws {
    try checkPaint()
    if let pushTick {
      guard (0...720).contains(pushTick), pushControl != nil else {
        throw StudioError.invalid("Invalid push tick")
      }
    }
    if let take {
      guard !reachControls.isEmpty, take.count <= 721,
        zip(take, take.dropFirst()).allSatisfy({ $0.tick < $1.tick }),
        take.allSatisfy({
          (0...720).contains($0.tick)
            && ($0.value.map { abs($0.x) <= 10000 && abs($0.y) <= 10000 } ?? true)
        })
      else { throw StudioError.invalid("Invalid IK take") }
    }
    for (key, value) in overrides {
      guard let c = definition.controls.first(where: { $0.id == key }), value >= c.min,
        value <= c.max
      else { throw StudioError.invalid("Unknown or out-of-range control \(key)") }
    }
    for (key, attachment) in attachments {
      let t = attachment.transform
      guard definition.socketIDs.contains(key), attachment.material.isValid,
        validVector(t.position), validVector(t.rotation), validVector(t.scale), t.scale.min() > 0
      else { throw StudioError.invalid("Invalid or missing socket \(key)") }
      try attachment.mesh.validate()
    }
  }
}

/// Reuse topology and part templates across frames. Only the packed control values,
/// world frames and instance transforms vary during playback.
public final class AssemblyPose {
  public private(set) var instance: AssemblyInstance

  /// Painting only changes the skin binding. Keep the current simulation,
  /// including prepared cloth trajectories, while the pointer moves.
  public func updateBinding(_ next: AssemblyInstance) throws -> Bool {
    guard instance.definition == next.definition,
      instance.overrides == next.overrides, instance.attachments == next.attachments,
      instance.take == next.take, instance.pushTick == next.pushTick
    else { return false }
    try next.checkPaint()
    if instance.paint != next.paint {
      animation?.plan.skins = next.paintedPlan().skins
      invalidateFrame()
    }
    instance = next
    return true
  }
  private var layerMeshes = [AnatomyMesh]()
  private var layerObjects = [SceneObject]()
  public var displayedObjects: [SceneObject] { layerObjects.isEmpty ? objects : layerObjects }
  public let layer: AnatomyLayer
  public let rootID: UUID
  public private(set) var objects: [SceneObject] = []
  let animation: RigSolver?
  func invalidateFrame() { tick = nil }
  public var prepared: Bool { animation?.ready == true }
  public func prepareMetal() throws -> Bool {
    guard try animation?.prepare() == true else { return false }
    last = nil
    tick = nil
    return true
  }
  public func preview(_ samples: [TargetSample]?) {
    guard let animation, animation.preview != samples else { return }
    animation.replacePreview(samples)
    tick = nil
  }
  public var diagnostics: RigDiagnostics? { animation?.diagnostics }
  private let values: [Float]
  private var links: [Frame]
  private let placements: [Placement]
  private var last: SceneTransform?
  private var tick: Int?
  public private(set) var evaluations = 0
  public init(_ instance: AssemblyInstance, root: SceneObject, interacting: Bool = false) throws {
    try instance.validate()
    self.instance = instance
    rootID = root.id
    let definition = instance.definition
    values = definition.controls.map { instance.overrides[$0.id] ?? $0.value }
    animation =
      definition.actions.empty && !interacting && (root.anatomyLayer ?? .surface) == .surface
      ? nil
      : RigSolver(
        instance.paintedPlan(), definition.links, values, instance.take, instance.pushTick ?? 24)
    layer = root.anatomyLayer ?? .surface
    var shown: [AnatomyLayer]
    switch layer {
    case .surface: shown = []
    case .cutaway: shown = [.bone, .tendon, .muscle, .fascia, .fat, .skin]
    case .tendon: shown = [.bone, .tendon]
    case .muscle: shown = [.bone, .tendon, .muscle]
    default: shown = [layer]
    }
    for kind in shown {
      let surface = try AnatomyMesh(kind, definition.links, cutaway: layer == .cutaway)
      layerMeshes.append(surface)
      var bytes = root.id.uuid
      bytes.8 ^= 0x44
      bytes.11 ^= 0xad
      bytes.15 ^= UInt8(AnatomyLayer.allCases.firstIndex(of: kind)! + 1)
      var obj = SceneObject(
        shape: .mesh, name: root.name + " / " + kind.rawValue, id: UUID(uuid: bytes),
        color: kind.color)
      obj.mesh = surface.mesh
      layerObjects.append(obj)
    }
    links = definition.links.map(\.local)
    var placements = definition.placements
    for id in definition.socketIDs {
      guard let a = instance.attachments[id], let index = definition.frameIndex[id] else {
        continue
      }
      let t = a.transform
      placements.append(
        Placement(
          parent: index, local: Frame(p: t.position, q: rotation(t.rotation)), key: "@socket/" + id,
          size: t.scale, shape: .mesh, mesh: a.mesh, name: id, material: a.material))
    }
    self.placements = placements
    var ids = Set<UUID>()
    for part in placements {
      var bytes = root.id.uuid
      var hash: UInt64 = 14_695_981_039_346_656_037
      for b in part.key.utf8 { hash = (hash ^ UInt64(b)) &* 1_099_511_628_211 }
      withUnsafeMutableBytes(of: &bytes) { raw in
        for i in 0..<8 { raw[8 + i] ^= UInt8(truncatingIfNeeded: hash >> (i * 8)) }
      }
      let id = UUID(uuid: bytes)
      guard ids.insert(id).inserted else { throw StudioError.invalid("Conflicting part identity.") }
      var child = SceneObject(
        shape: part.shape, name: root.name + " / " + part.name, id: id, material: part.material)
      child.mesh = part.mesh
      objects.append(child)
    }
  }
  public func matrix(for id: String) -> simd_float4x4? {
    guard let i = instance.definition.frameIndex[id], let last else { return nil }
    return last.matrix * links[i].matrix
  }
  public func evaluate(_ root: SceneTransform, tick: Int) {
    guard last != root || self.tick != tick else { return }
    last = root
    self.tick = tick
    evaluations += 1
    let definition = instance.definition
    if let animation {
      animation.seek(tick)
      links = animation.pose
      for i in layerMeshes.indices {
        layerObjects[i].transform = root
        layerObjects[i].deformation = layerMeshes[i].motion(animation)
      }
    } else {
      for range in definition.depthRanges {
        for i in range {
          let link = definition.links[i]
          let degrees = link.angle(values, tick)
          var frame = link.local
          if degrees != 0 {
            frame.q = frame.q * simd_quatf(angle: degrees * (.pi / 180), axis: link.axis)
          }
          links[i] = link.parent < 0 ? frame : links[link.parent].child(frame)
        }
      }
    }
    let orientation = rotation(root.rotation)
    for i in placements.indices {
      let part = placements[i]
      if let motion = animation?.deform(i, definition.inverseBinds) {
        objects[i].deformation = motion
        objects[i].transform = root
        continue
      }
      let relative = links[part.parent].child(part.local)
      objects[i].transform = SceneTransform(
        position: root.position + orientation.act(relative.p * root.scale),
        rotation: euler(orientation * relative.q), scale: root.scale * part.size)
    }
  }
}
