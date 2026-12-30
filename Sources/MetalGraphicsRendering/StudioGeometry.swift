import Foundation
import MetalGraphicsMeshlets
import os
import simd

typealias StudioVertex = MetalGraphicsMeshlets.StudioVertex
typealias StudioBatch = MetalGraphicsMeshlets.StudioBatch
typealias SkinInput = MetalGraphicsMeshlets.SkinInput
@_spi(MeshletTesting) public typealias MeshletBuilder = MetalGraphicsMeshlets.MeshletBuilder

public enum StudioMode: String, CaseIterable, Sendable { case classic, realtime, pathTraced, auto }
/// How linear light becomes display colour. `classic` compresses each channel on its own; `filmic`
/// leaves colours as they are up to a bright white and keeps their hue in highlights. `agx` has room for far more light, and strong colours go towards white as they get bright, as on
/// film: only path traced pictures of an NVIDIA GPU have it, Metal draws `filmic` instead.
public enum ToneCurve: String, CaseIterable, Codable, Sendable { case classic, filmic, agx }
/// What a path traced picture is for. `reference` is drawn as plainly as can be, for others to be measured against, and `final` is for keeping; here both are the same.
/// `draft` and `live` are quick and less exact, for a look and for one frame after another. A renderer says in `offered` which of them it has.
public enum StudioQuality: String, CaseIterable, Sendable { case reference, final, draft, live }
/// How surfaces throw light in a path traced picture. `plain` is how the viewport shows them, and all that Metal draws. A `physical` one loses none of the light that should come back from
/// it, however rough it is, and shines at a flat angle only as much as a real one. A renderer says in `offered` which of them it has.
public enum StudioSurfaces: String, CaseIterable, Sendable { case plain, physical }
public struct StudioSettings: Equatable, Sendable {
  public var mode: StudioMode = .classic
  public var quality: StudioQuality = .final
  /// Nil is what the renderer usually has for that quality.
  public var surfaces: StudioSurfaces?
  /// Whether what stands for something round is as round as the picture shows it, however few triangles it is made of. Nil is what the renderer usually has for that quality: Metal draws the
  /// triangles.
  public var round: Bool?
  public var samples = 32
  /// A still is done before it has all its samples when none of its pixels is further off than that, in steps of 256 as a display shows them. Metal draws all of them.
  public var noise: Float?
  public var bounces = 5
  public var exposure: Float = 0
  public var tone: ToneCurve = .classic
  public var reflections = true
  /// Whether the viewport's reflections show the patterns of what they mirror, or its average.
  public var reflectedPatterns = true
  public var culling = true
  public var denoise = false
  public var aperture: Float = 0
  public var seed: UInt32 = 42
  public var photo = StudioPhoto()
  public init() {}
}

struct AssetKey: Hashable {
  let shape: SceneShape
  let id: UUID?
  let walkers:Int
  let moving: UUID?
  let paintID:UUID?
  /// Set for a surface whose relief is cut into triangles of its own.
  let relief: ReliefCut?
  /// Set for triangles that the GPU gives for each picture: how much room they have.
  let fluid: FluidRoom.Size?
  init(_ object: SceneObject, _ policy: ReliefPolicy = ReliefPolicy(), _ view: ReliefView? = nil) {
    relief = object.material.relief == nil ? nil : ReliefCut(object, policy, view)
    fluid = object.fluid?.size
    walkers=object.deformation?.walkers ?? 1
    shape = object.shape
    id = object.mesh?.id
    paintID = object.deformation?.paintID
    moving = object.deformation == nil && object.fluid == nil ? nil : object.id
  }
  /// Whether `other` is the same surface with the same relief, only somewhere else or seen from somewhere else.
  func isMoved(to other: AssetKey) -> Bool {
    guard let a = relief, let b = other.relief else { return false }
    return shape == other.shape && id == other.id && walkers == other.walkers && moving == other.moving && paintID == other.paintID
      && a.object == b.object && a.band == b.band && a.detail == b.detail && a.limit == b.limit && a.mapped == b.mapped && (a.view == nil) == (b.view == nil)
  }
}

/// What was worked out for the meshes that the scene showed last, so that a change repeats it only for the mesh that changed.
/// Several threads may ask at once.
final class GeometryStore: Sendable {
  let parts = MeshParts()
  private let skins = OSAllocatedUnfairLock<[AssetKey: (weights: [SkinWeight], inputs: [SkinInput])]>(initialState: [:])

  /// What bends the points of a surface, counted from its own beginning.
  func skin(_ key: AssetKey, _ weights: [SkinWeight], _ vertices: [StudioVertex]) -> [SkinInput] {
    if let kept = skins.withLock({ $0[key] }), kept.weights == weights { return kept.inputs }
    let made = weights.enumerated().map { j, w in
      SkinInput(rest: vertices[j], refs: w.joints, weight: w.factors, vertex: UInt32(j), bulge: w.bulge)
    }
    skins.withLock { $0[key] = (weights, made) }
    return made
  }

  func keep(only keys: Set<AssetKey>, _ parts: Set<MeshParts.Key>) {
    self.parts.keep(only: parts)
    skins.withLock { $0 = $0.filter { keys.contains($0.key) } }
  }
}

/// A surface with relief: what it is cut from, and where the GPU writes its share of each stream.
struct ReliefAsset {
  let key: AssetKey
  /// The object whose material moves the points.
  let object: Int
  /// Its patches, points and seeds among those of all relief.
  var patches: Range<Int>
  var points = 0..<0, seeds = 0..<0
  /// Whether it bends; then where its matrices start, and its points among those that bend.
  var bends = false, joint = 0, still = 0
}

/// Triangles that the GPU gives: which object's, and where they and their points go. `points` counts from the first point after all others.
struct FluidAsset { let key: AssetKey, object: Int, points: Range<Int> }

struct StudioGeometry {
  /// They come last of all.
  private(set) var fluids = [FluidAsset]()
  private(set) var fluidPoints = 0, fluidFaces = 0
  /// The triangles of every surface with relief, after all the meshes that stay as they are.
  var relief = [ReliefAsset]()
  var cuts = ReliefPlan.Streams()
  /// How many of the points of relief are on surfaces that bend.
  private(set) var stills = 0
  /// How much larger than asked the triangles of relief had to become to stay below the limit.
  private(set) var reliefGrowth: Float = 1
  var bindings=[SkinInput]()
  /// Where the points of bending surfaces lie before they bend, with their packed normals, and what turns
  /// the number of a point into that of its rest. Patterns stick to these.
  var rests = [SIMD4<Float>]()
  var restOffsets = [AssetKey: UInt32]()
  var movingBatches=[UInt32]()
  var walkerRanges=[SIMD4<UInt32>]()
  var paletteCount=0
  var vertices = [StudioVertex]()
  var indices = [UInt32]()
  var remap = [UInt32]()
  var local = [UInt8]()
  var batches = [StudioBatch]()
  var spans = [AssetKey: Range<Int>]()
  private var groups = [AssetKey: Range<Int>]()
  var jobs = [SIMD2<UInt32>]()
  /// How many of the jobs are for copies with a turn of their own.
  private(set) var turnedJobs = 0
  // One packed local translation + object index per copy. Vertex/index data stays shared. The copies with a turn and a size of their
  // own come after all others, from `turnedStart` on, and have a second entry for it.
  var placements = [SIMD4<Float>]()
  /// Of each object, which of its `moves` its places are.
  let moves: [UUID?]
  private(set) var turnedStart = 0
  /// The first copy of each object, counted as if every copy had one entry.
  private(set) var firstCopies = [Int]()
  var gridSpecs = [SIMD4<UInt32>]()

  private(set) var scratchBytes = 0
  private(set) var sourceTriangles = [UInt32]()

  /// `shape` when every mesh has been sorted that way.
  private(set) var builder: MeshletBuilder

  /// With a `store`, meshes that were sorted before are not sorted again. `refined` takes the better sorting where it is there.
  init(
    _ objects: [SceneObject], builder: MeshletBuilder = .production, trackIDs: Bool = false,
    store: GeometryStore = GeometryStore(), refined: Bool = false, policy: ReliefPolicy = ReliefPolicy(), view: ReliefView? = nil, cancelled: (() -> Bool)? = nil
  ) throws {
    self.builder = objects.contains(where: { $0.mesh != nil }) ? builder : .source
    moves = objects.map { $0.mesh?.moves }
    var used = Set<MeshParts.Key>(), allShaped = true
    let goOn = { if cancelled?() == true { throw CancellationError() } }
    let primitives = PrimitiveMeshes.shared
    let keys = objects.map { AssetKey($0, policy, view) }
    var plans = [ReliefPlan]()
    for (i, object) in objects.enumerated() {
      if cancelled?() == true { throw CancellationError() }
      let key = keys[i]
      if key.fluid != nil {
        fluids.append(FluidAsset(key: key, object: i, points: 0..<0))
      } else if let cut = key.relief {
        relief.append(ReliefAsset(key: key, object: i, patches: 0..<0, bends: object.deformation != nil, joint: paletteCount))
        paletteCount += object.deformation?.matrices.count ?? 0
        if let mesh = object.mesh {
          try mesh.validate()
          let skin = object.deformation?.weights
          guard skin == nil || skin!.count == mesh.positions.count else { throw StudioError.invalid("Invalid deformation size") }
          plans.append(try timed("relief plan") {
            try ReliefPlan(
              positions: mesh.positions, normals: mesh.normals, uv: mesh.uv, indices: mesh.indices[...], cut: cut.shape,
              bends: skin.map { zip($0, mesh.normals).map { ReliefBend(joints: $0.joints, shares: $0.factors, bulge: $0.bulge, normal: $1) } } ?? [], cancelled: cancelled)
          })
        } else if let span = primitives.spans[object.shape] {
          let corners = primitives.vertices[span]
          plans.append(try ReliefPlan(
            positions: corners.map { SIMD3($0.position.x, $0.position.y, $0.position.z) },
            normals: corners.map { SIMD3($0.normal.x, $0.normal.y, $0.normal.z) },
            uv: corners.map { [$0.position.x + 0.5, $0.position.z + 0.5] }, indices: Array(0..<UInt32(corners.count))[...], cut: cut.shape,
            cancelled: cancelled))
        } else { throw StudioError.invalid("Mesh data unavailable.") }
      } else if groups[key] == nil {
        let start = indices.count, vertexBase = vertices.count, firstRemap = remap.count, begin = batches.count, firstLocal = local.count
        let own: [StudioVertex], corners: [UInt32], inner: [UInt8], name: String
        if let mesh = object.mesh {
          (corners, inner, name) = (mesh.indices, mesh.inner, mesh.formID.uuidString)
          own = StudioVertex.made(mesh.positions, mesh.normals, mesh.uv)
        } else if let shape = primitives.shapes[object.shape] {
          (own, corners, inner, name) = (shape.vertices, shape.indices, primitives.innerSides(object.shape), object.shape.rawValue)
        } else {
          throw StudioError.invalid("Mesh data unavailable.")
        }
        let part = try { () throws -> MeshPart in
          let better = MeshParts.Key(name, .shape), usual = MeshParts.Key(name, object.mesh == nil ? .source : builder)
          if refined, object.mesh != nil, let part = store.parts.find(better) {
            used.insert(better)
            return part
          }
          if object.mesh != nil { allShaped = allShaped && builder == .shape }
          used.insert(usual)
          if !trackIDs, let part = store.parts.find(usual) { return part }
          try object.mesh?.validate()
          let part = try MeshPart(own, corners, inner: inner, builder: usual.builder, trackIDs: trackIDs, goOn: goOn)
          store.parts.add(part, usual)
          return part
        }()
        scratchBytes = max(scratchBytes, part.scratchBytes)
        vertices.append(contentsOf: own)
        Streams.append(corners, plus: UInt32(vertexBase), to: &indices)
        Streams.append(part.remap, plus: UInt32(vertexBase), to: &remap)
        local.append(contentsOf: part.local)
        Streams.append(part.batches, remap: firstRemap, local: firstLocal, to: &batches)
        if trackIDs { Streams.append(part.source, plus: UInt32(start / 3), to: &sourceTriangles) }
        spans[key] = start..<indices.count
        if let d=object.deformation {
          guard d.weights.count == own.count else {throw StudioError.invalid("Invalid deformation size")}
          Streams.append(store.skin(key, d.weights, own), joint: UInt32(paletteCount), vertex: UInt32(vertexBase), to: &bindings)
          // A crowd's figures share one rest, and have no patterns that stick.
          if d.walkers == 1 {
            restOffsets[key] = UInt32(rests.count) &- UInt32(vertexBase)
            Streams.appendRests(own, to: &rests)
          }
          if d.walkers>1 {
            // Repeat only the writable vertex destinations and index spans.
            // Rest vertices, joint bindings and meshlet connectivity stay shared.
            let n=d.weights.count, extra=d.walkers-1
            guard d.matrices.count==12*d.walkers, extra<=4999 else {throw StudioError.invalid("Invalid crowd palette")}
            walkerRanges.append([UInt32(bindings.count-n),UInt32(n),UInt32(extra),12])
            let triangles=indices.count-start, maps=remap.count-firstRemap, groupCount=batches.count-begin
            vertices.append(contentsOf:repeatElement(StudioVertex(.zero,.zero,.zero),count:extra*n))
            indices.reserveCapacity(indices.count+extra*triangles)
            batches.reserveCapacity(batches.count+extra*groupCount)
            remap.reserveCapacity(remap.count+extra*maps)
            for k in 1...extra {
              if k & 127 == 0 && cancelled?() == true { throw CancellationError() }
              let step=UInt32(k*n)
              for j in start..<(start+triangles) {indices.append(indices[j]+step)}
              for j in firstRemap..<(firstRemap+maps) {remap.append(remap[j]+step)}
              for j in begin..<(begin+groupCount) {
                var batch=batches[j]
                batch.range.x+=UInt32(k*maps)
                batches.append(batch)
              }
              if trackIDs {
                let base=start/3
                for j in 0..<(triangles/3) {sourceTriangles.append(sourceTriangles[base+j]+UInt32(k*triangles/3))}
              }
            }
            spans[key]=start..<indices.count
          }
          movingBatches.append(contentsOf:(begin..<batches.count).map(UInt32.init))
          paletteCount+=d.matrices.count
        }
        groups[key] = begin..<batches.count
      }
    }
    if refined, allShaped, objects.contains(where: { $0.mesh != nil }) { self.builder = .shape }
    store.keep(only: Set(keys), used)
    try place(plans, policy.limit, cancelled)
    for (k, fluid) in fluids.enumerated() {
      let first = indices.count + 3 * (cuts.faces + fluidFaces), size = fluid.key.fluid!
      // Meshlets know nothing of it: rays find it.
      (spans[fluid.key], groups[fluid.key]) = (first..<(first + 3 * size.triangles), 0..<0)
      fluids[k] = FluidAsset(key: fluid.key, object: fluid.object, points: fluidPoints..<(fluidPoints + size.vertices))
      fluidPoints += size.vertices
      fluidFaces += size.triangles
    }
    gridSpecs = Array(repeating: .zero, count: objects.count)
    firstCopies = Array(repeating: 0, count: objects.count)
    for (i, object) in objects.enumerated() {
      let copies = object.mesh?.copies, count = copies?.count ?? 1, start = placements.count
      if case .placed = copies { continue }
      let range = groups[keys[i]]!
      try check(count, range.count, entries: count)
      if case .grid(let columns, let rows, let spacing) = copies {
        gridSpecs[i] = [UInt32(start), UInt32(columns), UInt32(rows), spacing.bitPattern]
      }
      firstCopies[i] = start
      if case .points(let p) = copies {
        for position in p { placements.append(SIMD4(position, Float(i))) }
      } else {
        placements.append(contentsOf: repeatElement(SIMD4(0,0,0,Float(i)), count: count))
      }
      try Streams.appendJobs(start..<(start + count), range, to: &jobs, goOn: goOn)
    }
    turnedStart = placements.count
    for (i, object) in objects.enumerated() {
      guard case .placed(let places) = object.mesh?.copies else { continue }
      let range = groups[keys[i]]!, start = placements.count
      try check(places.count, range.count, entries: 2 * places.count)
      firstCopies[i] = turnedStart + (start - turnedStart) / 2
      places.append(owner: Float(i), to: &placements)
      try Streams.appendJobs(turned: start, count: places.count, range, to: &jobs, goOn: goOn)
      turnedJobs += places.count * range.count
    }
  }

  private func check(_ copies: Int, _ groups: Int, entries: Int) throws {
    guard entries <= 4_100_000 - placements.count, groups <= (16_000_000 - jobs.count) / copies else {
      throw StudioError.invalid("Too many copies or meshlet jobs. Simplify the prototype.")
    }
  }

  /// Settles how fine relief is cut and gives every surface its place in the streams. The CPU's own
  /// arrays end before them.
  private mutating func place(_ plans: [ReliefPlan], _ limit: Int, _ cancelled: (() -> Bool)?) throws {
    guard !plans.isEmpty else { return }
    let growth = ReliefPlan.growth(plans, limit: limit)
    reliefGrowth = growth
    for (i, var plan) in plans.enumerated() {
      try plan.finish(growth: growth, cancelled: cancelled)
      let faces = indices.count / 3 + cuts.faces, group = batches.count + cuts.patches.count
      relief[i].patches = cuts.patches.count..<(cuts.patches.count + plan.patches.count)
      spans[relief[i].key] = 3 * faces..<3 * (faces + plan.faces)
      groups[relief[i].key] = group..<(group + plan.patches.count)
      relief[i].points = cuts.points..<(cuts.points + plan.points)
      relief[i].seeds = cuts.seeds.count..<(cuts.seeds.count + plan.seeds.count)
      if relief[i].bends {
        relief[i].still = stills
        stills += plan.points
      }
      cuts.append(plan, joint: UInt32(relief[i].joint))
    }
  }

}
