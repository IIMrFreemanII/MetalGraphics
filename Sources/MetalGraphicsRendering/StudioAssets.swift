import CryptoKit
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
  /// Another one each time that something has moved its copies, while the `id` stays: all that was made of the mesh still holds, but for where they are. Never saved.
  private(set) var moves: UUID?
  /// For each triangle, which of its sides only cut a face with more corners into triangles: bit 0 the side
  /// from its first corner to its second, bit 1 the next, bit 2 the last. The wireframe leaves them out.
  /// Empty when every triangle is a face.
  public internal(set) var inner: [UInt8]
  /// Texture coordinates of another set, for pictures that lie by those (`second` of an `image` node), and a colour at each point, in linear light, for the node `painted`. Empty when it has none. Only the
  /// path tracer on NVIDIA GPUs draws them, and what cuts, joins or bends a mesh to another one leaves them out.
  public let uv2: [SIMD2<Float>], colors: [SIMD3<Float>]
  public init(
    positions: [SIMD3<Float>], normals: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = [],
    indices: [UInt32], copies: PointCloud? = nil, inner: [UInt8] = [], uv2: [SIMD2<Float>] = [], colors: [SIMD3<Float>] = []
  ) throws {
    id = UUID()
    self.inner = inner
    (self.uv2, self.colors) = (uv2, colors)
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
    (uv2, colors) = (mesh.uv2, mesh.colors)
  }

  /// The same mesh while its copies are somewhere else.
  init(_ mesh: SceneMesh, movedTo places: CopyPlaces, _ moves: UUID) {
    (id, form, self.moves, copies) = (mesh.id, mesh.form, moves, .placed(places))
    (positions, normals, uv, indices, inner) = (mesh.positions, mesh.normals, mesh.uv, mesh.indices, mesh.inner)
    (uv2, colors) = (mesh.uv2, mesh.colors)
  }

  /// A mesh of this many points is saved as bytes: numbers written out take five times the room.
  static let packs = 100_000
  private enum Keys: String, CodingKey { case id, positions, normals, uv, indices, copies, packed, inner, uv2, colors }
  /// So many numbers to a point, little-endian.
  private static func bytes(_ values: some Sequence<Float>) -> Data { values.reduce(into: Data()) { data, v in withUnsafeBytes(of: v.bitPattern.littleEndian) { data.append(contentsOf: $0) } } }
  private static func numbers(_ data: Data?) -> [Float] {
    guard let data else { return [] }
    return data.withUnsafeBytes { raw in (0..<raw.count / 4).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) } }
  }
  /// The numbers of all points and corners, little-endian, one array after the other.
  private struct Packed: Codable { let points, corners: Int; let data: Data }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    if let shapes = decoder.userInfo[SceneShapes.key] as? SceneShapes {
      self = shapes.mesh(try c.decode(UUID.self, forKey: .id))
      return
    }
    id = try c.decode(UUID.self, forKey: .id)
    copies = try c.decodeIfPresent(PointCloud.self, forKey: .copies)
    inner = try c.decodeIfPresent(Data.self, forKey: .inner).map(Array.init) ?? []
    let more = Self.numbers(try c.decodeIfPresent(Data.self, forKey: .uv2)), painted = Self.numbers(try c.decodeIfPresent(Data.self, forKey: .colors))
    uv2 = (0..<more.count / 2).map { [more[2 * $0], more[2 * $0 + 1]] }
    colors = (0..<painted.count / 3).map { [painted[3 * $0], painted[3 * $0 + 1], painted[3 * $0 + 2]] }
    guard let packed = try c.decodeIfPresent(Packed.self, forKey: .packed) else {
      positions = try c.decode([SIMD3<Float>].self, forKey: .positions)
      normals = try c.decode([SIMD3<Float>].self, forKey: .normals)
      uv = try c.decode([SIMD2<Float>].self, forKey: .uv)
      indices = try c.decode([UInt32].self, forKey: .indices)
      return
    }
    let n = packed.points, size = n.multipliedReportingOverflow(by: 32), corners = packed.corners.multipliedReportingOverflow(by: 4)
    guard n > 0, packed.corners > 0, !size.overflow, !corners.overflow, packed.data.count == size.partialValue + corners.partialValue else {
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
    if let shapes = encoder.userInfo[SceneShapes.key] as? SceneShapes { return shapes.write(self) }
    try c.encodeIfPresent(copies, forKey: .copies)
    if !inner.isEmpty { try c.encode(Data(inner), forKey: .inner) }
    if !uv2.isEmpty { try c.encode(Self.bytes(uv2.lazy.flatMap { [$0.x, $0.y] }), forKey: .uv2) }
    if !colors.isEmpty { try c.encode(Self.bytes(colors.lazy.flatMap { [$0.x, $0.y, $0.z] }), forKey: .colors) }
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
  /// Puts all that it holds into a digest, as numbers.
  func add(to hash: inout SHA256, _ encoder: JSONEncoder) throws {
    hash.update(data: try encoder.encode([positions.count, indices.count, inner.count, uv2.count, colors.count]))
    StudioVertex.made(positions, normals, uv).withUnsafeBytes { hash.update(bufferPointer: $0) }
    indices.withUnsafeBytes { hash.update(bufferPointer: $0) }
    inner.withUnsafeBytes { hash.update(bufferPointer: $0) }
    uv2.withUnsafeBytes { hash.update(bufferPointer: $0) }
    // Between two of these there is a gap in which anything may be.
    colors.map { SIMD4($0, 0) }.withUnsafeBytes { hash.update(bufferPointer: $0) }
    if let copies { hash.update(data: try encoder.encode(copies)) }
  }
  /// Its copies have turns and sizes of their own.
  var isPlaced: Bool { if case .placed = copies { true } else { false } }
  var isPacked: Bool { positions.count >= Self.packs }

  func validate() throws {
    try copies?.validate()
    guard !positions.isEmpty, !indices.isEmpty, indices.count % 3 == 0,
      inner.isEmpty || inner.count == indices.count / 3,
      uv2.isEmpty || uv2.count == positions.count && uv2.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
      colors.isEmpty || colors.count == positions.count && colors.allSatisfy({ $0.isFiniteVector && $0.min() >= 0 }),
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
      if moves != nil {
        let box = localBounds
        return places.hit(o, d, box.min, box.max, hitPrototype)
      }
      let key = id.key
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
  /// The picture behind the camera. Setting it takes a made sky away.
  public var image: SceneImage? { didSet { made = nil } }
  public var strength: Float
  public var rotation: Float
  /// What `image` is worked out from when it is from no file.
  public private(set) var made: MadeSky?
  /// What only the camera sees behind the scene, in the sky's place.
  public var backdrop: Backdrop?
  /// Haze, mist or fog that lies over the whole scene. Drawn by the path tracer on NVIDIA GPUs only.
  public var mist: Mist?
  /// A photograph that only the camera sees, in the place of all that is behind the scene: as high as the picture, and in its middle. What stands in for its things (`SceneObject.standsIn`) looks
  /// like it too. Drawn by the path tracer on NVIDIA GPUs only.
  public var photo: ScenePhoto?

  public struct Backdrop: Codable, Equatable, Sendable {
    /// Display sRGB 0...1 at the lower and the upper edge of the picture.
    public var bottom, top: SIMD3<Float>
    /// 0...10000.
    public var strength: Float
    public init(bottom: SIMD3<Float>, top: SIMD3<Float>, strength: Float = 1) { (self.bottom, self.top, self.strength) = (bottom, top, strength) }

    private enum CodingKeys: String, CodingKey { case bottom, top, strength }
    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      self.init(
        bottom: try c.decode(SIMD3<Float>.self, forKey: .bottom), top: try c.decode(SIMD3<Float>.self, forKey: .top),
        strength: try c.decodeIfPresent(Float.self, forKey: .strength) ?? 1)
    }
    var isValid: Bool {
      [bottom, top].allSatisfy { $0.isFiniteVector && $0.min() >= 0 && $0.max() <= 1 } && (0...10000).contains(strength)
    }
  }

  /// Drops of water in the air, or dust: thickest at the ground, thinner further up.
  public struct Mist: Codable, Equatable, Sendable {
    /// How far one can see where it is thickest, in metres: from so far away a twentieth of a thing's light still gets here. 0.1...1000000.
    public var distance: Float
    /// Up to this height it is equally thick.
    public var base: Float
    /// So many metres further up a bit more than a third of it is left. Nil: 0.15 of the distance. 0.01...1000000.
    public var height: Float?
    /// Display sRGB 0...1: what a drop throws on of the light that falls on it. Water takes hardly any away, dust some of the blue.
    public var color: SIMD3<Float>
    /// How wide its drops are, in thousandths of a millimetre: 1 or 2 for haze, 10 for fog. The larger, the more light goes on almost as it came. 0.1...50.
    public var drops: Float

    public init(distance: Float = 100, base: Float = 0, height: Float? = nil, color: SIMD3<Float> = .one, drops: Float = 2) {
      (self.distance, self.base, self.height, self.color, self.drops) = (distance, base, height, color, drops)
    }
    /// How much of the light a metre takes away where it is thickest: from e of it, one is left after 1 / density metres.
    public var density: Float { 3 / distance }
    /// `height`, or what is usual for the distance.
    public var fade: Float { height ?? max(0.15 * distance, 0.01) }

    private enum CodingKeys: String, CodingKey { case distance, base, height, color, drops }
    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self), usual = Self()
      self.init(
        distance: try c.decode(Float.self, forKey: .distance), base: try c.decodeIfPresent(Float.self, forKey: .base) ?? usual.base, height: try c.decodeIfPresent(Float.self, forKey: .height),
        color: try c.decodeIfPresent(SIMD3<Float>.self, forKey: .color) ?? usual.color, drops: try c.decodeIfPresent(Float.self, forKey: .drops) ?? usual.drops)
    }
    /// What is wrong with its numbers, or nil.
    public var problem: String? {
      if !(0.1...1_000_000).contains(distance) { return "distance must be in 0.1...1000000 metres." }
      if !(-1_000_000...1_000_000).contains(base) { return "base must be in -1000000...1000000 metres." }
      if let height, !(0.01...1_000_000).contains(height) { return "height must be in 0.01...1000000 metres." }
      if !color.isFiniteVector || color.min() < 0 || color.max() > 1 { return "color must have components in 0...1." }
      return (0.1...50).contains(drops) ? nil : "drops must be in 0.1...50 thousandths of a millimetre."
    }
  }

  public init(image: SceneImage? = nil, strength: Float = 1, rotation: Float = 0) {
    self.image = image
    self.strength = strength
    self.rotation = rotation
  }

  /// Works out the sky's picture. Strength, rotation, backdrop, mist and photograph stay.
  public mutating func make(_ sky: MadeSky) throws {
    image = try sky.picture()
    made = sky
  }
  /// The picture of a file, in place of a made sky.
  public mutating func show(_ image: SceneImage?) { self.image = image }

  /// A made picture is the same when what it is made from is.
  public static func == (a: Self, b: Self) -> Bool {
    a.strength == b.strength && a.rotation == b.rotation && a.made == b.made && a.backdrop == b.backdrop && a.mist == b.mist && a.photo == b.photo && (a.made != nil || a.image == b.image)
  }

  private enum CodingKeys: String, CodingKey { case image, strength, rotation, made, backdrop, mist, photo }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let made = try c.decodeIfPresent(MadeSky.self, forKey: .made)
    self.init(
      image: made == nil ? try c.decodeIfPresent(SceneImage.self, forKey: .image) : nil,
      strength: try c.decode(Float.self, forKey: .strength), rotation: try c.decode(Float.self, forKey: .rotation))
    if let made { try make(made) }
    backdrop = try c.decodeIfPresent(Backdrop.self, forKey: .backdrop)
    mist = try c.decodeIfPresent(Mist.self, forKey: .mist)
    photo = try c.decodeIfPresent(ScenePhoto.self, forKey: .photo)
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    if made == nil { try c.encodeIfPresent(image, forKey: .image) }
    try c.encode(strength, forKey: .strength)
    try c.encode(rotation, forKey: .rotation)
    try c.encodeIfPresent(made, forKey: .made)
    try c.encodeIfPresent(backdrop, forKey: .backdrop)
    try c.encodeIfPresent(mist, forKey: .mist)
    try c.encodeIfPresent(photo, forKey: .photo)
  }
}
