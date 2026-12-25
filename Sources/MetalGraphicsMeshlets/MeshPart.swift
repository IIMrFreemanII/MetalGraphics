import Synchronization
import simd

public struct StudioVertex: Hashable, Sendable {
  public var p, n: SIMD4<Float>
  /// Its place and its normal, packed as `studio::packNormal` does.
  public var rest: SIMD4<Float> {
    let v = SIMD3(n.x, n.y, n.z), o = v / max(abs(v.x) + abs(v.y) + abs(v.z), 1e-9)
    var e = SIMD2(o.x, o.y)
    if o.z < 0 { e = (1 - simd_abs(SIMD2(o.y, o.x))) * SIMD2(o.x >= 0 ? 1 : -1, o.y >= 0 ? 1 : -1) }
    func short(_ x: Float) -> UInt32 { UInt32(UInt16(bitPattern: Int16((min(1, max(-1, x)) * 32767).rounded()))) }
    return SIMD4(p.x, p.y, p.z, Float(bitPattern: short(e.x) | short(e.y) << 16))
  }
  @inlinable public init(_ position: SIMD3<Float>, _ normal: SIMD3<Float>, _ uv: SIMD2<Float>) {
    p = SIMD4(position, uv.x)
    n = SIMD4(normal, uv.y)
  }

  public static func made(_ positions: [SIMD3<Float>], _ normals: [SIMD3<Float>], _ uv: [SIMD2<Float>]) -> [StudioVertex] {
    [StudioVertex](unsafeUninitializedCapacity: positions.count) { out, count in
      for i in positions.indices { out.initializeElement(at: i, to: StudioVertex(positions[i], normals[i], uv[i])) }
      count = positions.count
    }
  }
}

/// A meshlet: the ball around it, then where its points begin and how many it has, and the same of its triangles.
public struct StudioBatch: Sendable {
  public var bounds: SIMD4<Float>
  public var range: SIMD4<UInt32>
}

/// A point of a bending surface: where it rests and which joints move it.
public struct SkinInput: Sendable {
  public var rest: StudioVertex
  public var refs: SIMD4<UInt32>
  public var weight: SIMD4<Float>
  public var vertex: UInt32
  public var bulge: Float
  public init(rest: StudioVertex, refs: SIMD4<UInt32>, weight: SIMD4<Float>, vertex: UInt32, bulge: Float) {
    self.rest = rest
    self.refs = refs
    self.weight = weight
    self.vertex = vertex
    self.bulge = bulge
  }
}

/// One mesh sorted into meshlets. Every number counts from the mesh's own beginning, so that the part can be put anywhere.
public final class MeshPart: Sendable {
  public let builder: MeshletBuilder
  /// The point behind each slot of a meshlet, and the slots of its triangles: six bits, then whether the side is inner.
  public let remap: [UInt32]
  public let local: [UInt8]
  public let batches: [StudioBatch]
  /// The triangle that each sorted one was, when asked for.
  public let source: [UInt32]
  public let scratchBytes: Int

  /// Throws what `goOn` throws, which is asked now and then.
  public init(_ vertices: [StudioVertex], _ indices: [UInt32], inner: [UInt8], builder: MeshletBuilder, trackIDs: Bool = false,
              goOn: () throws -> Void = {}) throws {
    var partition = MeshletPartition(vertices: vertices, indices: indices, builder: builder, inner: inner)
    var remap = [UInt32](), local = [UInt8](), batches = [StudioBatch](), source = [UInt32]()
    local.reserveCapacity(indices.count)
    while partition.hasNext {
      if batches.count & 255 == 0 { try goOn() }
      let offset = remap.count, first = local.count
      let bounds = partition.emit(remap: &remap, local: &local, ids: &source, trackIDs: trackIDs)
      batches.append(StudioBatch(bounds: bounds, range: [
        UInt32(offset), UInt32(remap.count - offset), UInt32(first), UInt32((local.count - first) / 3),
      ]))
    }
    self.builder = builder
    self.remap = remap
    self.local = local
    self.batches = batches
    self.source = source
    scratchBytes = partition.scratchBytes
  }
}

/// The parts of the meshes a scene showed last, so that a change sorts only the mesh that changed.
public final class MeshParts: Sendable {
  public struct Key: Hashable, Sendable {
    let mesh: String
    public let builder: MeshletBuilder
    /// `mesh` names what it was made of: another name for every other mesh.
    public init(_ mesh: String, _ builder: MeshletBuilder) {
      self.mesh = mesh
      self.builder = builder
    }
  }
  private struct Store { var parts: [Key: MeshPart] = [:], made = 0 }
  private let store = Mutex(Store())

  public init() {}

  /// How many were made so far, not taken from what was there.
  public var made: Int { store.withLock { $0.made } }
  public func find(_ key: Key) -> MeshPart? { store.withLock { $0.parts[key] } }
  public func add(_ part: MeshPart, _ key: Key) {
    store.withLock {
      $0.parts[key] = part
      $0.made += 1
    }
  }
  public func keep(only keys: Set<Key>) { store.withLock { $0.parts = $0.parts.filter { keys.contains($0.key) } } }
}

/// The loops that join parts into the streams of a scene. Here they are fast in debug builds too.
public enum Streams {
  public static func append(_ values: [UInt32], plus offset: UInt32, to out: inout [UInt32]) {
    let first = out.count
    out.append(contentsOf: values)
    if offset == 0 { return }
    out.withUnsafeMutableBufferPointer { for i in first..<$0.count { $0[i] &+= offset } }
  }

  public static func append(_ batches: [StudioBatch], remap: Int, local: Int, to out: inout [StudioBatch]) {
    let first = out.count, step = SIMD4<UInt32>(UInt32(remap), 0, UInt32(local), 0)
    out.append(contentsOf: batches)
    out.withUnsafeMutableBufferPointer { for i in first..<$0.count { $0[i].range &+= step } }
  }

  public static func append(_ inputs: [SkinInput], joint: UInt32, vertex: UInt32, to out: inout [SkinInput]) {
    let first = out.count
    out.append(contentsOf: inputs)
    out.withUnsafeMutableBufferPointer {
      for i in first..<$0.count {
        $0[i].refs &+= SIMD4(repeating: joint)
        $0[i].vertex += vertex
      }
    }
  }

  public static func appendRests(_ vertices: [StudioVertex], to out: inout [SIMD4<Float>]) {
    out.reserveCapacity(out.count + vertices.count)
    for v in vertices { out.append(v.rest) }
  }

  /// Every group once for each copy.
  public static func appendJobs(_ copies: Range<Int>, _ groups: Range<Int>, to out: inout [SIMD2<UInt32>], goOn: () throws -> Void) rethrows {
    for copy in copies {
      if copy & 4095 == 0 { try goOn() }
      for group in groups { out.append([UInt32(copy), UInt32(group)]) }
    }
  }

  /// The bit in a job that says that its copy has a turn of its own: `TURN` in Studio.metal.
  public static let turned: UInt32 = 0x4000_0000

  /// The same for copies with a turn of their own, which have two entries each from `first` on.
  public static func appendJobs(turned first: Int, count: Int, _ groups: Range<Int>, to out: inout [SIMD2<UInt32>], goOn: () throws -> Void) rethrows {
    out.reserveCapacity(out.count + count * groups.count)
    for copy in 0..<count {
      if copy & 4095 == 0 { try goOn() }
      for group in groups { out.append([turned | UInt32(first + 2 * copy), UInt32(group)]) }
    }
  }

  /// What `count` instances of a ray's scene are called: each by its entry, from `first` on.
  public static func appendNames(turned first: Int, count: Int, to out: inout [UInt32]) {
    out.reserveCapacity(out.count + count)
    for copy in 0..<count { out.append(turned | UInt32(first + 2 * copy)) }
  }

  public static func areInside(_ indices: [UInt32], count: Int) -> Bool {
    for i in indices where i >= count { return false }
    return true
  }

  /// Whether the arrays describe triangles: every corner a point, every number finite, no normal without length.
  public static func areValid(_ positions: [SIMD3<Float>], _ normals: [SIMD3<Float>], _ uv: [SIMD2<Float>], _ indices: [UInt32]) -> Bool {
    guard normals.count == positions.count, uv.count == positions.count, areInside(indices, count: positions.count) else { return false }
    for i in positions.indices {
      let sum = positions[i] * 0 + normals[i] * 0, flat = uv[i] * 0
      guard sum == .zero, flat == .zero, length_squared(normals[i]) > 0 else { return false }
    }
    return true
  }
}
