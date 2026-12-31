import Compression
import Foundation
import MetalGraphicsGeometry
import simd

/// A shot uses the shared 120 Hz time base. Live six-second rigs can repeat
/// while an imported clip spans the full duration.
public struct ShotTiming: Codable, Sendable, Equatable {
  public static let rates = [12, 15, 20, 24, 30, 40, 60, 120]
  public var fps = 30
  public var ticks = 720
  public init() {}
  public var step: Int { 120 / fps }
  public var last: Int { ticks / step }
  public func validate() throws {
    guard Self.rates.contains(fps), (1...72000).contains(ticks), ticks % step == 0 else {
      throw StudioError.invalid(
        "Choose a supported rate and a whole number of frames up to 600 seconds.")
    }
  }
}

/// Immutable, independently compressed samples. Topology and joint binding
/// are stored once. No worker, generator or physics state is needed to seek.
public struct AnimationClip: Codable, Sendable, Equatable {
  public let id: UUID
  public let fps: Int
  public let first: Int
  public let meshID: UUID?
  public private(set) var transforms = [SceneTransform]()
  private struct Look: Codable, Sendable, Equatable {
    let color, emission: SIMD3<Float>
    let roughness, metallic, strength: Float
    /// What controls had set of the material.
    let driven: [String: Float]?
    init(_ m: SceneMaterial, _ driven: [String: Float]? = nil) {
      self.driven = driven
      color = m.baseColor
      emission = m.emission
      strength = m.emissionStrength
      metallic = m.metallic
      roughness = m.roughness
    }
    func apply(_ m: inout SceneMaterial) {
      m.baseColor = color
      m.emission = emission
      m.emissionStrength = strength
      m.roughness = roughness
      m.metallic = metallic
    }
  }
  private var looks: [Look]?
  private var weights: [SkinWeight]
  private let walkers: Int?
  private let joints: Int
  private var blocks = [Data]()
  /// Where the copies of a set on the object are at each sample.
  private struct Strewn: Codable, Sendable, Equatable {
    /// Which of its sets, and how many copies that has.
    let set, count: Int
    var blocks: [Data]
  }
  /// Only for sets that something has moved.
  private var strewn: [Strewn]?
  public var count: Int { transforms.count }
  public var matrixCount: Int { joints }
  /// How many copies on the object go their own ways.
  public var copyCount: Int { strewn?.reduce(0) { $0 + $1.count } ?? 0 }
  public var byteCount: Int { blocks.reduce(0) { $0 + $1.count } + (strewn ?? []).reduce(0) { $1.blocks.reduce($0) { $0 + $1.count } } + transforms.count * 36 }
  public var endTick: Int { (first + count - 1) * (120 / fps) }
  public func index(at tick: Int) -> Int {
    min(count - 1, max(0, tick / (120 / fps) - first))
  }

  private enum CodingKeys: String, CodingKey { case id, fps, first, meshID, transforms, looks, weights, skin, walkers, joints, blocks, strewn }
  /// With more points than this a file has what binds them as packed numbers: as words they would take minutes.
  private static let many = 50_000
  /// Whether an app from before version 11 of scene files cannot read it.
  var isPacked: Bool { weights.count > Self.many }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    (id, fps, first) = (try c.decode(UUID.self, forKey: .id), try c.decode(Int.self, forKey: .fps), try c.decode(Int.self, forKey: .first))
    meshID = try c.decodeIfPresent(UUID.self, forKey: .meshID)
    transforms = try c.decode([SceneTransform].self, forKey: .transforms)
    looks = try c.decodeIfPresent([Look].self, forKey: .looks)
    walkers = try c.decodeIfPresent(Int.self, forKey: .walkers)
    joints = try c.decode(Int.self, forKey: .joints)
    blocks = try c.decode([Data].self, forKey: .blocks)
    strewn = try c.decodeIfPresent([Strewn].self, forKey: .strewn)
    guard let skin = try c.decodeIfPresent(Data.self, forKey: .skin) else {
      weights = try c.decode([SkinWeight].self, forKey: .weights)
      return
    }
    // For each point four joints, their shares and its bulge.
    weights = try skin.unpacked().withUnsafeBytes { raw in
      guard raw.count % 36 == 0 else { throw StudioError.invalid("Invalid animated mesh binding.") }
      return (0..<raw.count / 36).map { i in
        func at<T>(_ k: Int, _: T.Type) -> T { raw.loadUnaligned(fromByteOffset: 36 * i + 4 * k, as: T.self) }
        var weight = SkinWeight(0, 0, 0, at(8, Float.self))
        weight.joints = [at(0, UInt32.self), at(1, UInt32.self), at(2, UInt32.self), at(3, UInt32.self)]
        weight.factors = [at(4, Float.self), at(5, Float.self), at(6, Float.self), at(7, Float.self)]
        return weight
      }
    }
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(fps, forKey: .fps)
    try c.encode(first, forKey: .first)
    try c.encodeIfPresent(meshID, forKey: .meshID)
    try c.encode(transforms, forKey: .transforms)
    try c.encodeIfPresent(looks, forKey: .looks)
    try c.encodeIfPresent(walkers, forKey: .walkers)
    try c.encode(joints, forKey: .joints)
    try c.encode(blocks, forKey: .blocks)
    try c.encodeIfPresent(strewn, forKey: .strewn)
    guard isPacked else { return try c.encode(weights, forKey: .weights) }
    let flat = weights.flatMap { w in (0..<4).map { w.joints[$0] } + (0..<4).map { w.factors[$0].bitPattern } + [w.bulge.bitPattern] }
    try c.encode(flat.withUnsafeBytes { Data($0) }.packed(), forKey: .skin)
  }

  public init(_ part: SceneObject, fps: Int, first: Int) throws {
    guard ShotTiming.rates.contains(fps), (0...600 * fps).contains(first) else {
      throw StudioError.invalid("Invalid clip range.")
    }
    self.fps = fps
    self.first = first
    id = UUID()
    meshID = part.mesh?.id
    weights = part.deformation?.weights ?? []
    walkers = part.deformation?.walkerCount
    joints = part.deformation?.matrices.count ?? 0
    try append(part)
  }
  public mutating func append(_ part: SceneObject) throws {
    guard first + count <= 600 * fps, part.mesh?.id == meshID,
      part.deformation?.walkerCount == walkers,
      part.deformation?.weights ?? [] == weights,
      (part.deformation?.matrices.count ?? 0) == joints, holdsCopies(of: part)
    else {
      throw StudioError.invalid("Animation changed topology or binding on \(part.name).")
    }
    for (n, copies) in part.copies.enumerated() {
      let known = strewn?.firstIndex { $0.set == n }
      guard known != nil || copies.isMoved else { continue }
      let now = try copies.places.data.packed()
      if let known {
        strewn![known].blocks.append(now)
        continue
      }
      // So far they were where they had been put.
      let before = count == 0 ? [] : Array(repeating: try copies.atRest.places.data.packed(), count: count)
      strewn = (strewn ?? []) + [Strewn(set: n, count: copies.places.count, blocks: before + [now])]
    }
    if let d = part.deformation {
      let raw = d.matrices.withUnsafeBytes { Data($0) }
      let compressed = try raw.packed()
      blocks.append(compressed)
    }
    let look = Look(part.material, part.driven)
    if let first = looks?.first, looks?.count == 1, look != first && count > 1 {
      looks = Array(repeating: first, count: count)
    }
    if looks == nil {
      looks = [look]
    } else if looks?.count != 1 || looks?.first != look {
      looks?.append(look)
    }
    transforms.append(part.transform)
  }

  /// Whether an object has the copies of which this knows the ways.
  private func holdsCopies(of part: SceneObject) -> Bool {
    (strewn ?? []).allSatisfy { part.copies.indices.contains($0.set) && part.copies[$0.set].places.count == $0.count }
  }
  /// Its object has lost its copies.
  mutating func forgetCopies() { strewn = nil }

  func validate(_ part: SceneObject) throws {
    guard ShotTiming.rates.contains(fps), (0...600 * fps).contains(first), count > 0,
      count <= 600 * fps + 1 - first, part.mesh?.id == meshID,
      part.physics.map({ $0.mass == 0 && $0.joints.isEmpty }) ?? true, part.assembly == nil, part.rig == nil, part.generator == nil,
      holdsCopies(of: part), (strewn ?? []).allSatisfy({ $0.blocks.count == count }),
      transforms.allSatisfy({ t in
        t.position.isFiniteVector && t.scale.isFiniteVector && t.rotation.isFiniteVector
          && t.scale.x != 0 && t.scale.y != 0 && t.scale.z != 0
      })
    else { throw StudioError.invalid("Invalid animation track.") }
    if let looks {
      guard looks.count == 1 || looks.count == count,
        looks.allSatisfy({ look in
          var material = SceneMaterial()
          look.apply(&material)
          return material.isValid
        })
      else { throw StudioError.invalid("Invalid animated material.") }
    }
    if joints == 0 && weights.isEmpty && blocks.isEmpty && walkers == nil { return }
    guard (1...2_000_000).contains(joints), blocks.count == count,
      weights.count == part.mesh?.positions.count, part.mesh?.copies == nil,
      walkers.map({ (1...5000).contains($0) && $0 * 12 == joints }) ?? true,
      weights.allSatisfy({ w in
        w.joints.max() < UInt32(walkers == nil ? joints : 12) && w.bulge.isFinite
          && w.factors.min() >= 0 && abs(w.factors.sum() - 1) < 0.001
      })
    else { throw StudioError.invalid("Invalid animated mesh binding.") }
  }

  public func motion(at index: Int) throws -> VertexMotion? {
    guard joints > 0 else { return nil }
    guard blocks.indices.contains(index), (1...2_000_000).contains(joints), !blocks[index].isEmpty
    else { throw StudioError.invalid("Missing animation sample.") }
    let bytes = joints * MemoryLayout<SkinMatrix>.stride
    let matrices = try [SkinMatrix](unsafeUninitializedCapacity: joints) { buf, written in
      try blocks[index].withUnsafeBytes { raw in
        let out = UnsafeMutableRawBufferPointer(buf).bindMemory(to: UInt8.self)
        let n = compression_decode_buffer(
          out.baseAddress!, bytes, raw.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil,
          COMPRESSION_LZFSE)
        guard n == bytes,
          out.withUnsafeBytes({ $0.bindMemory(to: Float.self).allSatisfy(\.isFinite) })
        else { throw StudioError.invalid("Corrupt animation palette.") }
      }
      written = joints
    }
    return VertexMotion(weights: weights, matrices: matrices, paintID: id, walkerCount: walkers)
  }

  /// The copies on its object as they are at a sample, or nil where none of them goes its own way.
  public func copies(at index: Int, of part: SceneObject) throws -> [ObjectCopies]? {
    guard let strewn else { return nil }
    guard transforms.indices.contains(index), holdsCopies(of: part) else { throw StudioError.invalid("The animation needs its original copies.") }
    var copies = part.copies
    for set in strewn {
      guard set.blocks.indices.contains(index), let places = CopyPlaces(try set.blocks[index].unpacked(), names: copies[set.set].places.names),
            places.count == set.count else { throw StudioError.invalid("Corrupt places of copies.") }
      copies[set.set] = copies[set.set].moved(to: places)
    }
    return copies
  }

  /// `motion` and `copies` are what this has for the sample. Without `copies` those on the object stay where they were put.
  public func apply(_ part: inout SceneObject, index: Int, motion: VertexMotion?, copies: [ObjectCopies]? = nil) throws {
    guard part.mesh?.id == meshID, transforms.indices.contains(index) else {
      throw StudioError.invalid("The animation needs its original mesh.")
    }
    let base = transforms[0]
    let edit = part.transform
    part.transform = transforms[index]
    part.transform.position += edit.position - base.position
    part.transform.rotation += edit.rotation - base.rotation
    part.transform.scale *= edit.scale / base.scale
    if let looks, looks.count > 1 { looks[index].apply(&part.material) }
    part.driven = looks.flatMap { $0.count > 1 ? $0[index].driven : $0.first?.driven }
    part.deformation = motion
    if let copies { part.copies = copies }
    part.clip = nil
  }
}

extension SceneObject {
  /// From now on it goes its way along the track. What others lay on before pushes them then; what was loose is moved by nothing else any more.
  public mutating func installClip(_ track: AnimationClip) throws {
    generator = nil
    copies = copies.map(\.atRest)
    if physics?.mass != 0 || physics?.joints.isEmpty == false { physics = nil }
    rig = nil
    assembly = nil
    anatomyLayer = nil
    grasps = nil
    deformation = nil
    try track.validate(self)
    transform = track.transforms[0]
    clip = track
  }

  /// Stable rest geometry for exchanging primitives with external DCCs.
  public func triangleMesh() throws -> SceneMesh {
    if let mesh { return mesh }
    let source = PrimitiveMeshes.shared
    guard let span = source.spans[shape] else { throw StudioError.invalid("Missing mesh.") }
    let v = source.vertices[span]
    return try SceneMesh(
      positions: v.map { [$0.position.x, $0.position.y, $0.position.z] },
      normals: v.map { [$0.normal.x, $0.normal.y, $0.normal.z] },
      indices: (0..<UInt32(v.count)).map { $0 }, inner: source.innerSides(shape))
  }

  /// Import fixed-topology point samples via the same Metal skinning path.
  public mutating func setPointSample(_ positions: [SIMD3<Float>], normals: [SIMD3<Float>]) throws {
    guard let mesh, mesh.positions.count == positions.count, normals.count == positions.count,
      positions.count <= 2_000_000
    else { throw StudioError.invalid("Point cache topology changed.") }
    var matrices = [SkinMatrix]()
    matrices.reserveCapacity(positions.count)
    for i in positions.indices {
      guard positions[i].isFiniteVector, normals[i].isFiniteVector else {
        throw StudioError.invalid("Invalid point sample.")
      }
      let q =
        length_squared(normals[i]) > 1e-12
        ? simd_quatf(from: normalize(mesh.normals[i]), to: normalize(normals[i]))
        : simd_quatf(real: 1, imag: .zero)
      var m = simd_float4x4(q)
      m.columns.3 = SIMD4(positions[i] - q.act(mesh.positions[i]), 1)
      matrices.append(SkinMatrix(m))
    }
    let weights = deformation?.weights ?? positions.indices.map { SkinWeight($0, $0, 0) }
    deformation = VertexMotion(weights: weights, matrices: matrices)
  }
}

extension VertexMotion {
  public var jointIndices: [SIMD4<UInt32>] { weights.map(\.joints) }
  public var jointWeights: [SIMD4<Float>] { weights.map(\.factors) }
  public var jointColumns: [SIMD4<Float>] { matrices.flatMap { [$0.x, $0.y, $0.z, $0.t] } }
  public var instances: Int { walkers }
}

extension SceneObject {
  /// Retain linear-blend skins from Blender when evaluated samples confirm
  /// the source modifiers can be represented by a joint palette alone.
  public mutating func setSkinSample(
    joints: [SIMD4<UInt32>], factors: [SIMD4<Float>], columns: [SIMD4<Float>]
  ) throws {
    guard let mesh, joints.count == mesh.positions.count, factors.count == joints.count,
      !columns.isEmpty, columns.count % 4 == 0, columns.count <= 4 * 65535,
      columns.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite })
    else { throw StudioError.invalid("Invalid imported skin size.") }
    var binding = [SkinWeight]()
    binding.reserveCapacity(joints.count)
    for i in joints.indices {
      guard joints[i].max() < UInt32(columns.count / 4), factors[i].min() >= 0,
        abs(factors[i].sum() - 1) < 0.001
      else { throw StudioError.invalid("Invalid imported joint reference.") }
      var weight = SkinWeight(0, 0, 0)
      weight.joints = joints[i]
      weight.factors = factors[i]
      binding.append(weight)
    }
    deformation = VertexMotion(weights: binding, matrices: Self.palette(columns))
  }
  /// Moves the joints of a skin that it has already, which stays bound as it is.
  public mutating func moveJoints(_ columns: [SIMD4<Float>]) throws {
    guard let old = deformation, columns.count == 4 * old.matrices.count,
      columns.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite })
    else { throw StudioError.invalid("Invalid joints.") }
    deformation = VertexMotion(weights: old.weights, matrices: Self.palette(columns), walkerCount: old.walkerCount)
  }
  private static func palette(_ columns: [SIMD4<Float>]) -> [SkinMatrix] {
    stride(from: 0, to: columns.count, by: 4).map { SkinMatrix(simd_float4x4(columns: (columns[$0], columns[$0 + 1], columns[$0 + 2], columns[$0 + 3]))) }
  }
}
