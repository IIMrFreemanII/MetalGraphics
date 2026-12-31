import Foundation
import MetalGraphicsMachines
import MetalGraphicsPhysics
import simd

typealias V3 = SIMD3<Float>
private func validVector(_ v: V3) -> Bool { v.isFiniteVector && simd_abs(v).max() <= 10000 }
func rotation(_ degrees: V3) -> simd_quatf {
  let v = degrees * (Float.pi / 180)
  let x = simd_quatf(angle: v.x, axis: [1, 0, 0])
  let y = simd_quatf(angle: v.y, axis: [0, 1, 0])
  let z = simd_quatf(angle: v.z, axis: [0, 0, 1])
  return z * y * x
}
func euler(_ q: simd_quatf) -> V3 {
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
  init(p: V3, q: simd_quatf) {
    self.p = p
    self.q = q
  }
  init(_ position: V3, degrees: V3) { self.init(p: position, q: rotation(degrees)) }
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
  let slides: Bool
  /// A hinge that keeps turning at its drive's rate.
  let free: Bool
  /// What its control is kept from, and the slot of the control that says so.
  var floor: (slot: Int, limit: LinkedLimit)?
}
private struct Placement: Sendable {
  let parent: Int
  let local: Frame
  let key: String
  let size: V3
  let shape: SceneShape
  let mesh: SceneMesh?
  let name: String
  /// As the recipe has it, and its name there when it has one.
  let material: SceneMaterial
  var materialID: String?
  var group: String?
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

/// A part's geometry that could not be built, by the part's name.
public struct AssemblyBakeError: LocalizedError {
  public let name: String
  public let underlying: any Error
  public var errorDescription: String? { name + ": " + underlying.localizedDescription }
}
private func withinLimit(_ count: Int, _ limit: Int, _ what: String) throws {
  guard count > limit else { return }
  let style = IntegerFormatStyle<Int>(locale: Locale(identifier: "en_US"))
  throw StudioError.invalid(
    "\(count.formatted(style)) \(what); an assembly may have \(limit.formatted(style)).")
}

/// Compile topology, control references and inverse binds once, outside the display loop.
/// Encoded definitions include accepted prototype meshes. Decoding never evaluates Swift.
public final class AssemblyDefinition: Codable, Equatable, Sendable {
  /// Shared by live assembly editors and stored recipe validation.
  public static let maximumSourceBytes = 256 * 1024
  public let id: UUID
  /// Another one for every definition that is made, so that what was worked out from one is not taken for another's.
  public let revision = UUID()
  public let source: String
  public let recipe: Assembly
  public let controls: [RigControl]
  public let frameIDs: [String]
  public let socketIDs: [String]
  public let inverseBinds: [simd_float4x4]
  public let parents: [Int]
  public let depthRanges: [Range<Int>]
  public let meshes: [String: SceneMesh]
  /// The recipe's named materials, and their names in its order.
  public let materials: [String: SceneMaterial]
  public let materialIDs: [String]
  let actions: RigPlan
  let links: [Link]
  /// What moves it by forces, for a recipe with a `Machine`.
  let machine: MachineBuild?
  /// The parts that a control shows, when it is on or when it is off.
  let shownBy: [(part: Int, slot: Int, on: Bool)]
  /// The parts whose points follow controls.
  let shaped: [Int: ShapedPart]
  /// What controls set of the materials of some parts.
  let looks: [Int: [String: DriveSum]]
  fileprivate let placements: [Placement]
  func skinMesh(_ i: Int) -> SceneMesh? { placements[i].mesh }
  let frameIndex: [String: Int]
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
  /// The same with other meshes in place of some of its own, each under the name that it has in `meshes`: as another machine made them from this recipe.
  public convenience init(_ old: AssemblyDefinition, with meshes: [String: SceneMesh]) throws {
    try self.init(id: old.id, source: old.source, recipe: old.recipe, baked: old.meshes.merging(meshes) { $1 })
  }
  /// New identity for a cached definition. Retain its immutable geometry.
  public convenience init(copying old: AssemblyDefinition, id: UUID = UUID()) throws {
    try self.init(id: id, source: old.source, recipe: old.recipe, baked: old.meshes)
  }

  /// Share validated bakes when their immutable prototype is identical.
  /// Changing even one control point invalidates that prototype only. With an `id` of its own it is another assembly.
  public convenience init(updating old: AssemblyDefinition, source: String, recipe: Assembly, id: UUID? = nil) throws {
    try self.init(id: id ?? old.id, source: source, recipe: recipe, baked: nil, previous: old)
  }

  private init(id: UUID, source: String, recipe: Assembly, baked: [String: SceneMesh]?,
               previous: AssemblyDefinition? = nil) throws {
    func validID(_ key: String) -> Bool {
      !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && key.utf8.count <= 96
    }
    guard validID(recipe.name) else {
      throw StudioError.invalid("Give the assembly a name of up to 96 bytes.")
    }
    try withinLimit(source.utf8.count, Self.maximumSourceBytes, "bytes of source")
    try withinLimit(recipe.nodes.count, 4096, "nodes")
    var parameters = [RigControl]()
    var parts = [Part]()
    var sockets = [String]()
    var materials = [String: SceneMaterial]()
    var prototypes = [String: Geometry]()
    var frames = [String: Joint]()
    var ops = [RigOperator]()
    var machine: Machine?
    var densities = [String: Double]()
    var ids = Set<String>()
    let moves = recipe.nodes.contains { if case .machine = $0 { true } else { false } }
    for item in recipe.nodes {
      let key: String
      switch item {
      case .control(let c):
        key = c.id
        guard c.min.isFinite, c.max.isFinite, c.min < c.max, c.min >= (-10000), c.max <= 10000,
          c.value >= c.min, c.value <= c.max
        else { throw StudioError.invalid("Invalid range for \(c.id)") }
        try c.check(c.keys ?? [], machine: moves)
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
        guard p.geometry.operated == nil else { throw GeometryInputError.unlaid }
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
      case .material(let m):
        guard validID(m.id) else { throw StudioError.invalid("Invalid material ID \(m.id)") }
        // Materials have names of their own, so a part may be called what it is made of.
        key = "@material/" + m.id
        do { materials[m.id] = try SceneMaterial(m.finish) } catch {
          throw StudioError.invalid("Material \(m.id): " + error.localizedDescription)
        }
        densities[m.id] = Double(m.density ?? 7850)
        guard densities[m.id]! >= 0, densities[m.id]! < 30000 else { throw StudioError.invalid("Material \(m.id) has an impossible density.") }
      case .machine(let m):
        guard machine == nil else { throw StudioError.invalid("An assembly has one Machine; put all of it in there.") }
        machine = m
        continue
      }
      guard validID(key), !key.hasPrefix("@socket/"), !key.hasPrefix("@surface/"),
        ids.insert(key).inserted
      else {
        throw StudioError.invalid("Duplicate or invalid assembly ID \(key)")
      }
    }
    guard !parts.isEmpty else { throw StudioError.invalid("The assembly has no parts.") }
    try withinLimit(parameters.count, 64, "controls")
    try withinLimit(prototypes.count, 512, "prototypes")
    try withinLimit(frames.count, 1024, "joints and sockets")
    let slots = Dictionary(uniqueKeysWithValues: parameters.enumerated().map { ($1.id, $0) })
    var floors = [Int: (slot: Int, limit: LinkedLimit)]()
    for (i, c) in parameters.enumerated() {
      if let press = c.press, !(0.01...10).contains(press) { throw StudioError.invalid("\(c.id) must stay pressed for 0.01 to 10 seconds.") }
      guard let limit = c.lowest else { continue }
      guard let other = slots[limit.control], other != i, parameters[other].lowest == nil,
        (1...32).contains(limit.points.count),
        zip(limit.points, limit.points.dropFirst()).allSatisfy({ $0.x < $1.x }),
        limit.points.allSatisfy({ $0.x.isFinite && $0.y >= c.min && $0.y <= c.max })
      else {
        throw StudioError.invalid(
          "The lowest value of \(c.id) needs another control without one of its own, and points in order within \(c.min)...\(c.max).")
      }
      floors[i] = (other, limit)
    }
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
            [d.gain, d.offset, d.amplitude, d.cycles, d.phase, d.rate ?? 0].allSatisfy({ abs($0) <= 10000 })
          else { throw StudioError.invalid("Invalid drive for \(j.id)") }
        }
        let local = Frame(p: j.position, q: rotation(j.rotation))
        compiled.append(
          Link(
            parent: parent, slot: slot, local: local, axis: normalize(j.axis),
            limits: [j.lower, j.upper], drive: j.drive, slides: j.slides,
            free: !j.slides && j.drive?.rate != nil && j.upper - j.lower >= 360, floor: floors[slot]))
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
      do {
        let mesh = try baked?[key] ?? sheet.mesh()
        try mesh.validate()
        guard mesh.positions.count == sheet.weights.count else {
          throw StudioError.invalid("Invalid sheet topology")
        }
        assets[key] = mesh
      } catch { throw AssemblyBakeError(name: sheet.id, underlying: error) }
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
    for i in work.indices {
      let key = work[i].key
      do { reusable[key] = try results.get(i) } catch {
        let part = parts.first { $0.shape == .mesh(key) }?.name
        throw AssemblyBakeError(
          name: part.map { $0 == key ? key : "\($0) (\(key))" } ?? key, underlying: error)
      }
    }
    for (key, mesh) in reusable {
      total += mesh.positions.count
      assets[key] = mesh
    }
    try withinLimit(total, 4_000_000, "vertices in its prototypes")
    var placements = [Placement]()
    var switched = [(part: Int, slot: Int, on: Bool)]()
    for part in parts {
      let named = part.material.flatMap { materials[$0] }
      guard part.material == nil || named != nil else {
        throw StudioError.invalid("Missing material \(part.material!) of part \(part.id)")
      }
      var material = named ?? SceneMaterial(
        baseColor: part.color, roughness: part.roughness ?? 0.32, metallic: part.metallic ?? 0.26,
        emission: part.emission ?? .zero, emissionStrength: part.strength ?? 0)
      if named == nil {
        material.transmission = part.transmission
        material.ior = part.ior
      }
      guard material.isValid else {
        throw StudioError.invalid("Invalid material for part " + part.id)
      }
      guard let parent = index[part.parent], validID(part.name), validVector(part.position),
        validVector(part.rotation), validVector(part.size), part.size.min() > 0
      else { throw StudioError.invalid("Invalid placement or parent of \(part.id)") }
      if let group = part.group {
        guard validID(group), group.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
          !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }) else {
          throw StudioError.invalid("Invalid group of \(part.id): use names with a slash between, as Left arm/Forearm.")
        }
      }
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
          size: part.size, shape: shape, mesh: mesh, name: part.name, material: material,
          materialID: part.material, group: part.group))
      for (name, on) in [(part.when, true), (part.unless, false)] {
        guard let name else { continue }
        guard let slot = slots[name] else { throw StudioError.invalid("\(part.id) is shown by the control \(name), which does not exist.") }
        switched.append((placements.count - 1, slot, on))
      }
    }
    shownBy = switched
    actions = try plan.binding(placements.map { $0.mesh }, rest)
    var shaped = [Int: ShapedPart]()
    for (i, drives) in plan.shapes {
      guard case .mesh(let key) = parts[i].shape, let geometry = prototypes[key], let mesh = assets[key] else { continue }
      shaped[i] = try ShapedPart(drives, geometry, mesh, part: parts[i].name)
    }
    self.shaped = shaped
    looks = plan.looks
    if let machine {
      let weightless = Set(parts.lazy.filter { $0.when != nil }.map(\.id))
      guard actions.empty else { throw StudioError.invalid("A machine cannot have limbs, skins, cloth or balance. Springs may use an aim.") }
      self.machine = try MachineBuild(
        machine, links: compiled, names: index, ids: ordered,
        pieces: placements.map {
          .init(id: $0.key, parent: $0.parent, local: $0.local, size: $0.size, shape: $0.shape, mesh: $0.mesh,
            density: weightless.contains($0.key) ? 0 : $0.materialID.map { densities[$0]! } ?? 7850)
        }, controls: parameters, slots: slots)
    } else { self.machine = nil }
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
    self.materials = materials
    materialIDs = recipe.nodes.compactMap { if case .material(let m) = $0 { m.id } else { nil } }
  }
  /// A part of the assembly, for a list of what it consists of.
  public struct PartInfo: Sendable {
    public let id, name: String
    /// The joint or socket it sits on, as an index into `frameIDs`.
    public let frame: Int
    /// `Part.group`, or the one that all grouped parts on its joint share.
    public let group: String?
    /// The named material it wears, and its material when it has one of its own.
    public let materialID: String?
    public let material: SceneMaterial
    /// Nil for a box or a sphere.
    public let mesh: SceneMesh?
    public let shape: SceneShape
    public let size: SIMD3<Float>
  }

  /// The parts in the recipe's order. Built anew for each call: keep the result.
  public var parts: [PartInfo] {
    var groups = [Int: Set<String>]()
    for p in placements { if let group = p.group { groups[p.parent, default: []].insert(group) } }
    return placements.map { p in
      PartInfo(
        id: p.key, name: p.name, frame: p.parent, group: p.group ?? groups[p.parent].flatMap { $0.count == 1 ? $0.first : nil },
        materialID: p.materialID, material: p.material, mesh: p.mesh, shape: p.shape, size: p.size)
    }
  }

  /// The box about each of some parts with all at rest, in the space in which its machine says where things are, as `MachineVoice` does.
  public func machineBounds(of parts: Set<String>) -> [String: (min: SIMD3<Float>, max: SIMD3<Float>)] {
    let base = machine?.drawn.map(\.matrix.inverse) ?? matrix_identity_float4x4
    var out = [String: (min: SIMD3<Float>, max: SIMD3<Float>)]()
    for p in placements where parts.contains(p.key) {
      let box = p.mesh?.bounds ?? (min: SIMD3(repeating: -0.5), max: SIMD3(repeating: 0.5)), m = base * inverseBinds[p.parent].inverse * p.local.matrix
      var low = SIMD3<Float>(repeating: .infinity), high = -low
      for k in 0..<8 {
        let q = m * SIMD4(SIMD3(k & 1 == 0 ? box.min.x : box.max.x, k & 2 == 0 ? box.min.y : box.max.y, k & 4 == 0 ? box.min.z : box.max.z) * p.size, 1)
        (low, high) = (simd_min(low, SIMD3(q.x, q.y, q.z)), simd_max(high, SIMD3(q.x, q.y, q.z)))
      }
      out[p.key] = (low, high)
    }
    return out
  }

  /// Points of all parts but the `hidden` ones, by their place in the recipe, with all at rest, in the same space: at most 32 of each, those that lie farthest out, so that the hull around them is about that
  /// around the parts.
  func machineCorners(but hidden: Set<Int>) -> [SIMD3<Float>] {
    let base = machine?.drawn.map(\.matrix.inverse) ?? matrix_identity_float4x4, cube = (0..<8).map { SIMD3<Float>($0 & 1 == 0 ? -0.5 : 0.5, $0 & 2 == 0 ? -0.5 : 0.5, $0 & 4 == 0 ? -0.5 : 0.5) }
    return placements.enumerated().filter { !hidden.contains($0.offset) }.flatMap { _, p -> [SIMD3<Float>] in
      let m = base * inverseBinds[p.parent].inverse * p.local.matrix
      var points = p.mesh?.positions ?? cube
      if points.count > 32, case .convex(let few) = RigidShape.convex(fitting: points, corners: 32) { points = few }
      return points.map {
        let q = m * SIMD4($0 * p.size, 1)
        return SIMD3(q.x, q.y, q.z)
      }
    }
  }

  /// The scene object that a part is drawn as, for the assembly placed as object `root`. What is
  /// attached to a socket is the part "@socket/" and the socket's name.
  public static func objectID(of part: String, in root: UUID) -> UUID {
    var bytes = root.uuid
    var hash: UInt64 = 14_695_981_039_346_656_037
    for b in part.utf8 { hash = (hash ^ UInt64(b)) &* 1_099_511_628_211 }
    withUnsafeMutableBytes(of: &bytes) { raw in
      for i in 0..<8 { raw[8 + i] ^= UInt8(truncatingIfNeeded: hash >> (i * 8)) }
    }
    return UUID(uuid: bytes)
  }

  /// The names of the materials its parts wear, by part.
  public var partMaterials: [String: String] {
    Dictionary(placements.compactMap { p in p.materialID.map { (p.key, $0) } }, uniquingKeysWith: { a, _ in a })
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
  /// Motion this placement gives its controls, instead of the recipe's keys. A control held by an
  /// override keeps its keys but does not follow them. An empty list stops the recipe's keys.
  public let keys: [String: [RigKey]]?
  /// This placement's own version of some of the recipe's named materials.
  public let materials: [String: SceneMaterial]?
  /// A named material as this placement wears it.
  public func material(_ id: String) -> SceneMaterial? { materials?[id] ?? definition.materials[id] }
  /// The same placement with other materials. An empty list goes back to the recipe's.
  public func wearing(_ materials: [String: SceneMaterial]) throws -> AssemblyInstance {
    try AssemblyInstance(
      definition, overrides: overrides, attachments: attachments, take: take, pushTick: pushTick,
      paint: paint, brush: brush, keys: keys, materials: materials.isEmpty ? nil : materials)
  }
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
      t[i] += value(of: definition.controls[r.controls[i]], at: tick)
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
    paint: [String: WeightLayer]? = nil, brush: SkinBrush? = nil,
    keys: [String: [RigKey]]? = nil, materials: [String: SceneMaterial]? = nil
  ) throws {
    self.keys = keys
    self.materials = materials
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
    for (key, list) in keys ?? [:] {
      guard let c = definition.controls.first(where: { $0.id == key }) else {
        throw StudioError.invalid("Unknown control \(key)")
      }
      try c.check(list, machine: definition.machine != nil)
    }
    for (key, material) in materials ?? [:] {
      guard definition.materials[key] != nil else { throw StudioError.invalid("Unknown material \(key)") }
      guard material.isValid else { throw StudioError.invalid("Invalid material \(key)") }
      if let graph = material.graph { _ = try graph.resolve(material) }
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

  /// Painting only changes the skin binding, and a material only the look. Keep the current simulation,
  /// including prepared cloth trajectories, while the pointer moves.
  public func updateBinding(_ next: AssemblyInstance) throws -> Bool {
    guard instance.definition == next.definition,
      instance.overrides == next.overrides, instance.attachments == next.attachments,
      instance.take == next.take, instance.pushTick == next.pushTick, instance.keys == next.keys
    else { return false }
    try next.checkPaint()
    if instance.paint != next.paint {
      animation?.plan.skins = next.paintedPlan().skins
      invalidateFrame()
    }
    let dressed = instance.materials == next.materials
    instance = next
    if !dressed {
      for (i, part) in placements.enumerated() {
        if let id = part.materialID, let m = next.material(id) { objects[i].material = m }
      }
    }
    return true
  }
  private var layerMeshes = [AnatomyMesh]()
  private var layerObjects = [SceneObject]()
  public var displayedObjects: [SceneObject] {
    guard layerObjects.isEmpty else { return layerObjects }
    let hidden = hiddenParts
    return hidden.isEmpty ? objects : objects.indices.filter { !hidden.contains($0) }.map { objects[$0] }
  }
  /// The parts, by their place in `objects`, that a control hides where the pose is shown.
  public var hiddenParts: Set<Int> {
    Set(instance.definition.shownBy.lazy.filter { (self.values[$0.slot] > 0.5) != $0.on }.map(\.part))
  }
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
  private var values: [Float]
  private var curves: [(slot: Int, curve: ControlCurve)]
  private var held = [(slot: Int, still: Float, samples: [ControlSample])]()
  /// What a machine's rider works while they ride, and how the placement has it.
  private var ridden = [(slot: Int, still: Float)]()
  /// The machine that moves it, with the past it has gone through.
  let run: MachineRun?
  private var part = 0.0
  /// What a vehicle finds around it, and where it stood when its machine began.
  public let surroundings: SceneSurroundings
  let stood: VehiclePlace?
  /// Where the loose things around it are now, in the scene, by their object.
  public private(set) var strewn = [UUID: (position: SIMD3<Float>, rotation: SIMD3<Float>)]()
  /// Where they are at any tick that its machine has got to, without posing it there. Nil for a later one.
  public func strewn(at tick: Int) -> [UUID: (position: SIMD3<Float>, rotation: SIMD3<Float>)]? {
    guard let run, let stood else { return [:] }
    guard tick <= run.known else { return nil }
    return Dictionary(uniqueKeysWithValues: zip(surroundings.loose, run.reading(at: tick).reading.loose).map { thing, place in
      let at = stood.outside(place)
      return (thing.id, (at.position, euler(at.turn)))
    })
  }
  /// Whether its machine began among these surroundings, in this place. Without any, the place does not matter.
  public func fits(_ s: SceneSurroundings, at root: SceneTransform) -> Bool { surroundings == s && (s.isEmpty || run == nil || stood?.root == root) }
  /// What the machine did where it is shown, and which tick that was.
  private var seen: (reading: MachineReading, tick: Int)?
  /// What is steered by hand while it runs, by control.
  public private(set) var steering: [String: [ControlSample]] = [:]
  /// Seconds a machine may take to get where it is shown. After that it goes on in the background, and `caught` is
  /// called as it gets on. Nil waits for it.
  public var patience: Double?
  public var caught: (@Sendable (Int) -> Void)?
  private var links: [Frame]
  private var shaped: [Int: ShapeMotion]
  private let placements: [Placement]
  private var paint: StatePaint?
  private(set) var last: SceneTransform?
  private var tick: Int?
  public private(set) var evaluations = 0
  /// `still` leaves a machine at rest. `among` is what a vehicle stands on, knocks over and follows. `keeping` is an earlier pose of the same object, whose machine goes on.
  public init(
    _ instance: AssemblyInstance, root: SceneObject, interacting: Bool = false, still: Bool = false, among surroundings: SceneSurroundings = SceneSurroundings(),
    keeping old: AssemblyPose? = nil
  ) throws {
    try instance.validate()
    self.instance = instance
    rootID = root.id
    self.surroundings = surroundings
    let definition = instance.definition
    values = definition.controls.map { instance.given($0, at: 0) }
    curves = instance.curves
    stood = definition.machine?.drawn.map { VehiclePlace(root: root.transform, drawn: $0) }
    if let build = definition.machine, !still {
      guard !interacting, (root.anatomyLayer ?? .surface) == .surface else { throw StudioError.invalid("\(root.name) is a machine: it has no anatomy and cannot be held.") }
      if let old, let past = old.run, old.instance.definition == definition, old.fits(surroundings, at: root.transform) { run = past } else {
        var model = build.model
        model.world = try stood?.world(surroundings)
        run = try MachineRun(model, led: surroundings.isAmongBodies)
      }
      steering = old?.steering ?? [:]
      run!.steer(Self.controls(instance, curves, steering))
    } else { run = nil }
    animation =
      definition.actions.empty && !interacting && (root.anatomyLayer ?? .surface) == .surface
      ? nil
      : RigSolver(
        instance.paintedPlan(), definition.links, values, instance.take, instance.pushTick ?? 24,
        curves: curves)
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
    shaped = definition.shaped.mapValues(ShapeMotion.init)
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
      let id = AssemblyDefinition.objectID(of: part.key, in: root.id)
      guard ids.insert(id).inserted else { throw StudioError.invalid("Conflicting part identity.") }
      var child = SceneObject(
        shape: part.shape, name: root.name + " / " + part.name, id: id,
        material: part.materialID.flatMap { instance.materials?[$0] } ?? part.material)
      child.mesh = part.mesh
      child.body = SceneBody(root: root.id, link: part.parent)
      // One assembly has one number: a car whose paint varies has one colour.
      child.family = Variation.salt(root.id)
      objects.append(child)
    }
    if run != nil, let build = definition.machine, build.model.chassis != nil {
      paint = StatePaint(build, links: definition.links, names: definition.frameIndex, parts: placements.map { ($0.parent, $0.materialID) })
    }
    release()
  }
  /// The machine that runs in it, for what follows it along the timeline, as its sound does.
  public var machine: MachineRun? { run }
  /// From the space in which a machine says where its parts are, `MachineVoice`, to the scene.
  public func machinePlace(_ root: SceneTransform) -> simd_float4x4 {
    guard let stood, instance.definition.machine?.model.chassis != nil else { return root.matrix }
    return (surroundings.isEmpty ? root : stood.root).matrix * stood.drawn.matrix
  }
  /// What its machine does to the air around it at a tick, in the scene. Nil without a machine, and for a tick that it has not got to. Without `bodies` those are left out.
  public func stir(at tick: Int, _ root: SceneTransform, bodies: Bool = true) -> MachineStir? { run?.stir(at: tick, bodies: bodies)?.placed(by: machinePlace(root)) }
  /// What the machine did where it was last shown.
  var shown: (MachineReading, Int)? { seen.map { ($0.reading, $0.tick) } }
  /// Steers a machine by hand: from each sample's tick on, until the next.
  public func steer(_ samples: [String: [ControlSample]]) {
    guard let run, samples != steering else { return }
    let first = Set(samples.keys).union(steering.keys).compactMap { key -> Int? in
      let old = steering[key] ?? [], new = samples[key] ?? [], same = zip(old, new).prefix { $0 == $1 }.count
      return [old.dropFirst(same).first?.tick, new.dropFirst(same).first?.tick].compactMap { $0 }.min()
    }.min() ?? 0
    steering = samples
    release()
    run.steer(Self.controls(instance, curves, steering), from: first)
    tick = nil
  }
  /// The controls as the placement has them, and which of them a hand holds.
  private func release() {
    let controls = instance.definition.controls
    values = controls.map { instance.given($0, at: 0) }
    held = controls.enumerated().compactMap { i, c in steering[c.id].flatMap { $0.isEmpty ? nil : (i, values[i], $0) } }
    ridden = instance.definition.machine?.ridden.map { ($0, values[$0]) } ?? []
  }
  /// A placement that differs only in how its controls are set goes on with the machine it has. Everything up to the
  /// first difference stays as it was.
  public func retake(_ next: AssemblyInstance) -> Bool {
    guard let run, instance.definition == next.definition, instance.attachments == next.attachments, instance.materials == next.materials
    else { return false }
    instance = next
    curves = next.curves
    release()
    run.steer(Self.controls(next, curves, steering))
    tick = nil
    return true
  }
  public func matrix(for id: String) -> simd_float4x4? {
    guard let i = instance.definition.frameIndex[id], let last else { return nil }
    return last.matrix * links[i].matrix
  }
  /// `part` of the way to the next tick, for a machine.
  public func evaluate(_ root: SceneTransform, tick: Int, part: Double = 0) {
    guard last != root || self.tick != tick || self.part != part else { return }
    last = root
    self.tick = tick
    self.part = part
    evaluations += 1
    let definition = instance.definition
    var turned = [Int: Frame]()
    if let run, let machine = definition.machine {
      let now = run.reading(at: tick, part: part, patience: patience, progress: caught)
      seen = now
      // It is still on its way: the next call asks again.
      if now.tick != tick { self.tick = nil }
      turned = machine.frames(now.reading, definition.links)
      if let stood {
        for (thing, place) in zip(surroundings.loose, now.reading.loose) {
          let at = stood.outside(place)
          strewn[thing.id] = (at.position, euler(at.turn))
        }
      }
    }
    if let animation {
      animation.seek(tick)
      links = animation.pose
      for i in layerMeshes.indices {
        layerObjects[i].transform = root
        layerObjects[i].deformation = layerMeshes[i].motion(animation)
      }
    } else {
      for (slot, still) in ridden { values[slot] = still }
      for c in curves { values[c.slot] = c.curve.value(Float(tick) / 120) }
      // What a hand holds also moves the joints that follow a control, as a throttle does.
      for (slot, still, samples) in held {
        if let v = samples.held(at: tick) { values[slot] = v } else if !curves.contains(where: { $0.slot == slot }) { values[slot] = still }
      }
      // So does what a rider works.
      if let seen { for (slot, v) in seen.reading.ridden { values[slot] = Float(v) } }
      for range in definition.depthRanges {
        for i in range {
          let link = definition.links[i]
          let frame = turned[i] ?? link.posed(link.amount(values, tick))
          links[i] = link.parent < 0 ? frame : links[link.parent].child(frame)
        }
      }
      definition.actions.aim(&links)
    }
    let orientation = rotation(root.rotation)
    for i in placements.indices {
      let part = placements[i]
      if let looks = definition.looks[i] {
        let now = animation?.values ?? values, set = looks.mapValues { $0.amount(now, at: Float(tick) / 120) }
        if objects[i].driven != set { objects[i].driven = set }
      }
      if let motion = animation?.deform(i, definition.inverseBinds) {
        objects[i].deformation = motion
        objects[i].transform = root
        continue
      }
      if shaped[i] != nil { objects[i].deformation = shaped[i]!.at(animation?.values ?? values, tick) }
      let (local, size) =
        definition.actions.stretched(i, part.local, part.size, links) ?? (part.local, part.size)
      let relative = links[part.parent].child(local)
      objects[i].transform = SceneTransform(
        position: root.position + orientation.act(relative.p * root.scale),
        rotation: euler(orientation * relative.q), scale: root.scale * size)
    }
    if let paint, let seen, let v = seen.reading.vehicle {
      paint.paint(v, values, marked: (run?.marks(at: seen.tick)?.count ?? 0) > 0, &objects)
    }
  }
  /// Whether this machine leaves anything in a scene: `leaveTraces`.
  public var leaves: Bool { instance.definition.isVehicle }
  /// Shows in a scene what a vehicle does to the ground: water as deep as it drives through, and the marks of its tyres. Marks lie on
  /// what is marked as ground and, where nothing is, on planes that lie level where it stands.
  public func leaveTraces(in scene: inout RenderScene) {
    guard let seen, let vehicle = seen.reading.vehicle, let run, let last, let drawn = stood?.drawn else { return }
    let depth = vehicle.water
    if let (trail, count) = run.marks(at: seen.tick), count > 0 {
      // The machine began where the vehicle stood then, unless nothing is around it: then it takes its road along.
      let root = surroundings.isEmpty ? last : stood!.root
      scene.traces.append(RoadTraces(trail: trail, marks: count, place: root.matrix * drawn.matrix))
    }
    let marks = !scene.traces.isEmpty
    guard depth > 0 || marks else { return }
    let marked = surroundings.groundIDs
    for i in scene.objects.indices {
      let o = scene.objects[i], t = o.transform
      let level = marked.isEmpty && o.shape == .plane && o.assembly == nil && abs(t.position.y - last.position.y) < 0.03 && rotation(t.rotation).act(V3(0, 1, 0)).y > 0.999
      guard marked.contains(o.id) || level else { continue }
      var state = o.state ?? SurfaceState()
      state.water = max(state.water, Float(depth))
      state.road = state.road || marks
      scene.objects[i].state = state
    }
  }
}
