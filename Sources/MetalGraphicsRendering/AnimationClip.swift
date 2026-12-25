import Compression
import Foundation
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
  public var count: Int { transforms.count }
  public var matrixCount: Int { joints }
  public var byteCount: Int { blocks.reduce(0) { $0 + $1.count } + transforms.count * 36 }
  public var endTick: Int { (first + count - 1) * (120 / fps) }
  public func index(at tick: Int) -> Int {
    min(count - 1, max(0, tick / (120 / fps) - first))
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
      (part.deformation?.matrices.count ?? 0) == joints
    else {
      throw StudioError.invalid("Animation changed topology or binding on \(part.name).")
    }
    if let d = part.deformation {
      let raw = d.matrices.withUnsafeBytes { Data($0) }
      let compressed = try (raw as NSData).compressed(using: .lzfse) as Data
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

  func validate(_ part: SceneObject) throws {
    guard ShotTiming.rates.contains(fps), (0...600 * fps).contains(first), count > 0,
      count <= 600 * fps + 1 - first, part.mesh?.id == meshID,
      part.physics == nil, part.assembly == nil, part.rig == nil, part.generator == nil,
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

  public func apply(_ part: inout SceneObject, index: Int, motion: VertexMotion?) throws {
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
    part.clip = nil
  }
}

extension SceneObject {
  public mutating func installClip(_ track: AnimationClip) throws {
    generator = nil
    physics = nil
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
    let palette = stride(from: 0, to: columns.count, by: 4).map { i in
      SkinMatrix(
        simd_float4x4(columns: (columns[i], columns[i + 1], columns[i + 2], columns[i + 3])))
    }
    deformation = VertexMotion(weights: binding, matrices: palette)
  }
}
