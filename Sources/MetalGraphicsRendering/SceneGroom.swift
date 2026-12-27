import Foundation
import MetalGraphicsEffects
import MetalGraphicsHair
import simd

/// Hair that grows on another object. The object that has it stands for the hair: its own shape is not drawn.
public struct SceneGroom: Codable, Equatable, Sendable {
  /// The object that it grows on.
  public var on: UUID
  /// Which part of that object, by its name, when it is made of several.
  public var part: String?
  public var graph: GroomGraph
  public var look: HairLook
  /// What the Picture nodes of the graph ask for, by name.
  public var pictures: [String: GroomPicture]
  /// What its Guide Curves nodes ask for, by name, in the coordinates of the surface that hair is planted on.
  public var curves: [String: GroomCurves]

  public init(on: UUID, part: String? = nil, graph: GroomGraph = .standard, look: HairLook = .brown, pictures: [String: GroomPicture] = [:], curves: [String: GroomCurves] = [:]) {
    (self.on, self.part, self.graph, self.look, self.pictures, self.curves) = (on, part, graph, look, pictures, curves)
  }

  private enum Key: String, CodingKey { case on, part, graph, look, pictures, curves }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Key.self)
    on = try c.decode(UUID.self, forKey: .on)
    part = try c.decodeIfPresent(String.self, forKey: .part)
    graph = try c.decode(GroomGraph.self, forKey: .graph)
    look = try c.decode(HairLook.self, forKey: .look)
    pictures = try c.decodeIfPresent([String: GroomPicture].self, forKey: .pictures) ?? [:]
    curves = try c.decodeIfPresent([String: GroomCurves].self, forKey: .curves) ?? [:]
    try validate()
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Key.self)
    try c.encode(on, forKey: .on)
    try c.encodeIfPresent(part, forKey: .part)
    try c.encode(graph, forKey: .graph)
    try c.encode(look, forKey: .look)
    if !pictures.isEmpty { try c.encode(pictures, forKey: .pictures) }
    if !curves.isEmpty { try c.encode(curves, forKey: .curves) }
  }
  public func validate() throws {
    try graph.validate()
    try look.validate()
  }
}

/// Where the hair of a scene stands: the skins it grows on and what was worked out for them, kept from one change to the next.
///
/// `cook` waits for the GPU: never on the main thread or in a frame. Any thread may ask, one at a time gets its turn.
public final class GroomRoom: @unchecked Sendable {
  /// A groom with the surfaces it needs. Equal orders give equal hair.
  public struct Order: Equatable, Sendable {
    public let graph: GroomGraph
    public let pictures: [String: GroomPicture]
    public let curves: [String: GroomCurves]
    /// The form that hair is planted on, and the one it is styled on: the same triangles.
    public let planted, form: SceneMesh
    /// Cubes, balls and planes have no mesh of their own.
    private static let shapes = PrimitiveMeshes.shared.shapes.compactMapValues { shape in
      try? SceneMesh(positions: shape.vertices.map { SIMD3($0.p.x, $0.p.y, $0.p.z) }, normals: shape.vertices.map { SIMD3($0.n.x, $0.n.y, $0.n.z) },
                     uv: shape.vertices.map { SIMD2($0.p.w, $0.n.w) }, indices: shape.indices)
    }
    static func surface(of object: SceneObject) -> SceneMesh? {
      guard !object.isStandIn, let mesh = object.mesh ?? shapes[object.shape], mesh.copies == nil else { return nil }
      return mesh
    }
    public static func == (a: Order, b: Order) -> Bool {
      a.planted.id == b.planted.id && a.form.id == b.form.id && a.graph == b.graph && a.pictures == b.pictures && a.curves == b.curves
    }

    /// `object` is the one that hair grows on, as the scene has it: not moved by a pose. Nil when it has no surface.
    public init?(_ groom: SceneGroom, on object: SceneObject, planted: SceneMesh? = nil) {
      guard let mesh = Self.surface(of: object) else { return nil }
      graph = groom.graph
      pictures = groom.pictures
      curves = groom.curves
      form = mesh
      self.planted = planted.flatMap { $0.positions.count == mesh.positions.count && $0.indices == mesh.indices ? $0 : nil } ?? mesh
    }
  }

  let maker: GroomCook
  private let lock = NSLock()
  private var skins = [(id: UUID, skin: HairSkin, solid: HairSolid)]()
  private static let kept = 8

  public init(_ maker: GroomCook) { self.maker = maker }

  /// Nil when nothing grows: no way to Output, or no skin inside the hairline.
  public func cook(_ order: Order) throws -> Groomed? {
    let form = try skin(order.form), planted = order.planted.id == order.form.id ? form : try skin(order.planted)
    return try maker.cook(GroomOrder(order.graph, skin: planted.skin, form: form.skin, solid: form.solid, pictures: order.pictures, curves: order.curves))
  }

  /// The hair on `object` as a pose has moved and bent it. At rest that is the hair as it was worked out, and costs nothing.
  public func strands(_ hair: Groomed, _ order: Order, on object: SceneObject) throws -> HairStrands {
    guard let mesh = object.mesh, mesh.positions.count == order.form.positions.count else { return hair.strands }
    if let motion = object.deformation, motion.walkers == 1, motion.count == mesh.positions.count {
      return try maker.follow(hair, hair.watched.map { motion.vertex(Int($0), of: mesh).position })
    }
    // A mesh that a pose has given another form has another id.
    guard mesh.id != order.form.id else { return hair.strands }
    return try maker.follow(hair, hair.watched.map { mesh.positions[Int($0)] })
  }

  func skin(_ mesh: SceneMesh) throws -> (skin: HairSkin, solid: HairSolid) {
    if let old = lock.withLock({ skins.first { $0.id == mesh.id } }) { return (old.skin, old.solid) }
    let skin = try HairSkin(positions: mesh.positions, normals: mesh.normals, uv: mesh.uv, indices: mesh.indices)
    let solid = HairSolid { low, high in HairBody(positions: skin.positions, indices: skin.indices, low: low, high: high) }
    return lock.withLock {
      if let old = skins.first(where: { $0.id == mesh.id }) { return (old.skin, old.solid) }
      if skins.count >= Self.kept { skins.removeFirst() }
      skins.append((mesh.id, skin, solid))
      return (skin, solid)
    }
  }
}

extension HairBody {
  /// What of a closed surface is between two corners. Nil when it is open or not there: then nothing keeps hair out of it.
  convenience init?(positions: [SIMD3<Float>], indices: [UInt32], low: SIMD3<Float>, high: SIMD3<Float>) {
    let cell = min(max(simd_reduce_max(high - low) / 160, 0.0005), 0.005)
    guard let field = try? SolidField(positions: positions, indices: indices, cell: cell, most: 6 << 20, part: (low, high)) else { return nil }
    self.init(origin: field.origin, cell: field.cell, count: field.count, distances: field.distances)
  }
}

extension SceneObject {
  /// Whether it only stands for something else, an effect or hair, and has no surface of its own.
  public var isStandIn: Bool { effect != nil || groom != nil }

  /// The form that hair on it is planted on: that of its recipe with nothing set, so that every hair keeps its place while the body changes. Nil when it has no recipe.
  public func plantedMesh() throws -> SceneMesh? {
    guard let generator, !generator.overrides.isEmpty else { return nil }
    return try generator.definition.geometry.mesh()
  }
}
