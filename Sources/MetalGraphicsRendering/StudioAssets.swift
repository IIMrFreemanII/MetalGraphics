import Foundation
import MetalGraphicsGeometry
import MetalGraphicsMeshlets
import simd

public enum StudioError: LocalizedError {
  case invalid(String)
  public var errorDescription: String? {
    if case .invalid(let s) = self { return s }
    return nil
  }
}

/// Embedded, indexed triangle data. Edits create a new immutable version.
public struct SceneMesh: Codable, Equatable, Sendable {
  public let id: UUID
  public let positions: [SIMD3<Float>]
  public let normals: [SIMD3<Float>]
  public let uv: [SIMD2<Float>]
  public let indices: [UInt32]
  public let copies: PointCloud?
  /// The id of the mesh that has the same points and triangles, when this one only shows it elsewhere.
  private(set) var form: UUID?
  /// Says which points and triangles it has, however often they are shown.
  var formID: UUID { form ?? id }
  /// For each triangle, which of its sides only cut a face with more corners into triangles: bit 0 the side
  /// from its first corner to its second, bit 1 the next, bit 2 the last. The wireframe leaves them out.
  /// Empty when every triangle is a face.
  public internal(set) var inner: [UInt8]
  public init(
    positions: [SIMD3<Float>], normals: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = [],
    indices: [UInt32], copies: PointCloud? = nil, inner: [UInt8] = []
  ) throws {
    id = UUID()
    self.inner = inner
    self.positions = positions
    self.indices = indices
    self.copies = copies
    self.uv = uv.isEmpty ? Array(repeating: .zero, count: positions.count) : uv
    guard !positions.isEmpty, !indices.isEmpty, indices.count % 3 == 0, Streams.areInside(indices, count: positions.count)
    else { throw StudioError.invalid("Invalid triangle indices.") }
    if normals.isEmpty {
      var ns = [SIMD3<Float>](repeating: .zero, count: positions.count)
      for i in stride(from: 0, to: indices.count, by: 3) {
        let a = Int(indices[i])
        let b = Int(indices[i + 1])
        let c = Int(indices[i + 2])
        let n = cross(positions[b] - positions[a], positions[c] - positions[a])
        ns[a] += n
        ns[b] += n
        ns[c] += n
      }
      self.normals = ns.map { length_squared($0) > 0 ? normalize($0) : [0, 1, 0] }
    } else {
      self.normals = normals
    }
    try validate()
  }

  /// The same points and triangles, shown at other places.
  init(_ mesh: SceneMesh, copies: PointCloud?) {
    id = UUID()
    form = mesh.formID
    self.copies = copies
    (positions, normals, uv, indices, inner) = (mesh.positions, mesh.normals, mesh.uv, mesh.indices, mesh.inner)
  }

  /// A mesh of this many points is saved as bytes: numbers written out take five times the room.
  static let packs = 100_000
  private enum Keys: String, CodingKey { case id, positions, normals, uv, indices, copies, packed, inner }
  /// The numbers of all points and corners, little-endian, one array after the other.
  private struct Packed: Codable { let points, corners: Int; let data: Data }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    id = try c.decode(UUID.self, forKey: .id)
    copies = try c.decodeIfPresent(PointCloud.self, forKey: .copies)
    inner = try c.decodeIfPresent(Data.self, forKey: .inner).map(Array.init) ?? []
    guard let packed = try c.decodeIfPresent(Packed.self, forKey: .packed) else {
      positions = try c.decode([SIMD3<Float>].self, forKey: .positions)
      normals = try c.decode([SIMD3<Float>].self, forKey: .normals)
      uv = try c.decode([SIMD2<Float>].self, forKey: .uv)
      indices = try c.decode([UInt32].self, forKey: .indices)
      return
    }
    let n = packed.points, size = n.multipliedReportingOverflow(by: 32), more = packed.corners.multipliedReportingOverflow(by: 4)
    guard n > 0, packed.corners > 0, !size.overflow, !more.overflow, packed.data.count == size.partialValue + more.partialValue else {
      throw StudioError.invalid("Malformed packed mesh.")
    }
    (positions, normals, uv, indices) = packed.data.withUnsafeBytes { raw in
      func value(_ i: Int) -> Float { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))) }
      func three(_ first: Int) -> [SIMD3<Float>] { (0..<n).map { [value(first + 3 * $0), value(first + 3 * $0 + 1), value(first + 3 * $0 + 2)] } }
      return (three(0), three(3 * n), (0..<n).map { [value(6 * n + 2 * $0), value(6 * n + 2 * $0 + 1)] },
              (0..<packed.corners).map { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: (8 * n + $0) * 4, as: UInt32.self)) })
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Keys.self)
    try c.encode(id, forKey: .id)
    try c.encodeIfPresent(copies, forKey: .copies)
    if !inner.isEmpty { try c.encode(Data(inner), forKey: .inner) }
    guard isPacked else {
      try c.encode(positions, forKey: .positions)
      try c.encode(normals, forKey: .normals)
      try c.encode(uv, forKey: .uv)
      try c.encode(indices, forKey: .indices)
      return
    }
    var words = [UInt32]()
    words.reserveCapacity(positions.count * 8 + indices.count)
    for list in [positions, normals] { for v in list { for k in 0..<3 { words.append(v[k].bitPattern.littleEndian) } } }
    for v in uv { words.append(v.x.bitPattern.littleEndian); words.append(v.y.bitPattern.littleEndian) }
    for i in indices { words.append(i.littleEndian) }
    try c.encode(Packed(points: positions.count, corners: indices.count, data: words.withUnsafeBytes { Data($0) }), forKey: .packed)
  }
  /// Its copies have turns and sizes of their own.
  var isPlaced: Bool { if case .placed = copies { true } else { false } }
  var isPacked: Bool { positions.count >= Self.packs }

  func validate() throws {
    try copies?.validate()
    guard !positions.isEmpty, !indices.isEmpty, indices.count % 3 == 0,
      inner.isEmpty || inner.count == indices.count / 3,
      Streams.areValid(positions, normals, uv, indices)
    else { throw StudioError.invalid("Malformed indexed mesh.") }
  }

  public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
    let base = localBounds
    guard let copies else { return base }
    switch copies {
    case .grid: return (base.min + copies[0], base.max + copies[copies.count - 1])
    case .points(let points):
      let lo = points.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
      let hi = points.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
      return (base.min + lo, base.max + hi)
    case .placed(let places): return places.bounds(of: base.min, base.max)
    }
  }

  private var localBounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
    positions.reduce((SIMD3<Float>(repeating: .infinity), SIMD3<Float>(repeating: -.infinity))) {
      (simd_min($0.0, $1), simd_max($0.1, $1))
    }
  }

  func hit(_ o: SIMD3<Float>, _ d: SIMD3<Float>) -> Float? {
    guard let copies else { return hitPrototype(o, d) }
    if case .placed(let places) = copies {
      let key = id as NSUUID
      let rays = Self.copyRays.object(forKey: key) ?? {
        let box = localBounds, made = CopyRays(places, box.min, box.max)
        Self.copyRays.setObject(made, forKey: key)
        return made
      }()
      return rays.hit(o, d, hitPrototype)
    }
    let box = localBounds
    var nearest = Float.infinity
    for i in 0..<copies.count {
      let origin = o - copies[i]
      let a = (box.min - origin) / d
      let b = (box.max - origin) / d
      if simd_min(a, b).max() > min(simd_max(a, b).min(), nearest) || simd_max(a, b).min() < 0 {
        continue
      }
      if let t = hitPrototype(origin, d) { nearest = min(t, nearest) }
    }
    return nearest.isFinite ? nearest : nil
  }

  private nonisolated(unsafe) static let copyRays = NSCache<NSUUID, CopyRays>()

  private func hitPrototype(_ o: SIMD3<Float>, _ d: SIMD3<Float>) -> Float? {
    indices.count < MeshRays.least ? Self.hit(positions, indices, indices.indices, o, d) : MeshRays.of(self).hit(positions, indices, o, d)?.distance
  }

  /// Where the ray meets the mesh as `motion` moves it: cloth and skin are not where they were made.
  func hit(_ o: SIMD3<Float>, _ d: SIMD3<Float>, moved motion: VertexMotion) -> Float? {
    guard motion.weights.count == positions.count else { return nil }
    return Self.hit(positions.indices.map { motion.vertex($0, of: self).position }, indices, indices.indices, o, d)
  }

  /// Against the triangles whose corners are `range` of the indices.
  static func hit(_ positions: [SIMD3<Float>], _ indices: [UInt32], _ range: Range<Int>, _ o: SIMD3<Float>, _ d: SIMD3<Float>) -> Float? {
    nearest(positions, indices, range, o, d)?.distance
  }

  /// The same, with the number of the triangle.
  static func nearest(_ positions: [SIMD3<Float>], _ indices: [UInt32], _ range: Range<Int>, _ o: SIMD3<Float>,
                      _ d: SIMD3<Float>) -> (distance: Float, triangle: Int)? {
    var closest = Float.infinity, triangle = -1
    for i in stride(from: range.lowerBound, to: range.upperBound, by: 3) {
      let a = positions[Int(indices[i])]
      let e = positions[Int(indices[i + 1])] - a
      let f = positions[Int(indices[i + 2])] - a
      let p = cross(d, f)
      let det = dot(p, e)
      if abs(det) < 1e-10 { continue }
      let t = o - a
      let u = dot(t, p) / det
      if u < 0 || u > 1 { continue }
      let q = cross(t, e)
      let v = dot(d, q) / det
      let distance = dot(f, q) / det
      if v >= 0 && u + v <= 1 && distance >= 0 && distance < closest { (closest, triangle) = (distance, i / 3) }
    }
    return triangle >= 0 ? (closest, triangle) : nil
  }
}

extension SceneImage {
  /// Scene-linear RGBA half pixels, row by row from the top.
  public init(width: Int, height: Int, pixels: Data) throws {
    self.init(id: UUID(), width: width, height: height, pixels: pixels)
    guard valid else { throw StudioError.invalid("Invalid image data.") }
  }
  var valid: Bool {
    guard (1...16384).contains(width), (1...16384).contains(height), average.isFiniteVector else { return false }
    return file.map { !$0.isEmpty && role != nil } ?? (pixels.count == width * height * 8)
  }
}

public struct StudioWorld: Codable, Equatable, Sendable {
  public var image: SceneImage?
  public var strength: Float
  public var rotation: Float
  public init(image: SceneImage? = nil, strength: Float = 1, rotation: Float = 0) {
    self.image = image
    self.strength = strength
    self.rotation = rotation
  }
}
