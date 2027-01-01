import Foundation
import MetalGraphicsGeometry
import MetalGraphicsPhysics
import simd

/// An object that is closed all around, shown while it is soft all through (`RigidSettings.soft`). It is filled with boxes, whose corners move, and its mesh goes along with these, with as much detail as it
/// has. What others meet is a surface of even triangles in its form, a little within it, so that what is drawn touches them. It stays one object with one mesh.
public struct ObjectSoft: Sendable {
  /// How far the surface that others meet lies within the one that is drawn, in metres: half as thick as cloth is at least.
  private static let within = ClothSettings.least / 2
  /// How many of its lines may find no way out again: as many as a mesh of others has that is closed but for some cracks.
  private static let open: Float = 0.01
  /// How fine and how even the surface is that others meet, and how long the sides of its boxes are, in metres.
  public let grain: SurfaceGrain, cell: Float
  /// How large all of it is, in m³.
  public let volume: Float
  /// Its boxes, in the object's own space; of one that is not as large along each of its axes in metres.
  private let filling: SoftFilling
  /// How many metres one unit of that space is.
  private let large: Float
  /// What others meet, and on which nodes its points hang.
  private let skin: [SIMD3<Float>], triangles: [SIMD3<UInt32>], ties: (joints: [SIMD4<UInt32>], shares: [SIMD4<Float>])
  /// The points of what is drawn, for those of the operations and between them.
  private let surface: SoftSurface, used: [Int], hung: (joints: [SIMD4<UInt32>], shares: [SIMD4<Float>]), shape: PolyMesh?
  private let mesh: SceneMesh, weights: [SkinWeight], paintID = UUID(), scale: SIMD3<Float>

  /// How long the sides of the boxes are of something so large, in m³, when nobody says.
  public static func usualCell(_ volume: Float) -> Float { cbrt(volume / RigidSoft.usual) }

  /// Throws with a sentence for what cannot be soft. Takes some time: not in a frame. `objects` are those of the scene, for a step that uses another one.
  public init(_ object: SceneObject, among objects: [SceneObject] = [], _ cook: GeometryCook = .shared) throws {
    guard object.mesh?.copies == nil else { throw GeometryFault("\(object.name) is many copies, so it cannot be soft.") }
    var own: SoftSurface, more: SceneMesh?, shape: PolyMesh?
    if ObjectCloth.isMade(object) {
      let made = try object.result(cook, among: objects).mesh
      guard !made.isCurve else { throw GeometryFault("\(object.name) is a curve, and there is nothing in it that could be soft.") }
      (own, shape) = (SoftSurface(made), made)
    } else if let mesh = object.mesh {
      own = SoftSurface(DrawnMesh(positions: mesh.positions, normals: mesh.normals, uv: mesh.uv, indices: mesh.indices, inner: mesh.inner))
      more = mesh.uv2.isEmpty && mesh.colors.isEmpty ? nil : mesh
    } else { own = SoftSurface(try object.startGeometry()) }
    guard !own.triangles.isEmpty else { throw GeometryFault("\(object.name) has no surface, so there is nothing in it that could be soft.") }
    let size = object.transform.scale, stretch = simd_abs(size), isEven = stretch.x == stretch.y && stretch.y == stretch.z
    guard stretch.min() > 1e-9 else { throw GeometryFault("\(object.name) is flat: one of its scales is 0.") }
    if !isEven { own.stretch(stretch) }
    let large = isEven ? stretch.x : 1, whole = abs(Self.volume(own)) * large * large * large
    let wanted = object.physics?.soft?.cell ?? Self.usualCell(whole)
    guard wanted.isFinite, wanted > 0 else { throw Self.isOpen(object) }
    let filling: SoftFilling
    do { filling = try SoftFilling(own.points, own.triangles, cell: wanted / large) } catch let fault {
      switch fault {
      case .empty: throw Self.isOpen(object)
      case .tooMany(let many): throw GeometryFault("\(object.name) would take \(many) boxes that are \(Self.centimetres(wanted)) long: make them larger.")
      }
    }
    guard filling.open <= Self.open else { throw Self.isOpen(object) }
    (self.shape, self.large, self.filling, scale) = (shape, large, filling, isEven ? size : simd_sign(size))
    volume = filling.volume * large * large * large
    let length = filling.size * large, cell = simd_reduce_add(length) / 3
    self.cell = cell

    // A thing no thicker than that would be turned inside out.
    let area = own.area * large * large, within = min(Self.within, 0.3 * volume / area)
    let met = try own.even(edge: cell / large), isOut = Self.volume(met) > 0
    skin = met.inset(by: (isOut ? within : -within) / large)
    // Out is out in the world too: of what is seen in a mirror triangles go the other way round.
    triangles = isOut == (size.x * size.y * size.z > 0) ? met.triangles : met.triangles.map { [$0.x, $0.z, $0.y] }
    ties = filling.ties(skin, met.triangles)
    grain = SurfaceGrain(skin.map { $0 * large }, triangles)

    // It can only bend between its corners where it has some.
    let drawn = own.split(longest: cell / large), all = drawn.drawn
    surface = drawn
    used = drawn.used
    hung = filling.ties(drawn.points, drawn.triangles)
    mesh = try SceneMesh(positions: all.positions, normals: all.normals, uv: all.uv, indices: all.indices, inner: all.inner,
                         uv2: more.map { $0.uv2.isEmpty ? [] : drawn.spread($0.uv2, overPoints: false) { ($0 + $1) / 2 } } ?? [],
                         colors: more.map { $0.colors.isEmpty ? [] : drawn.spread($0.colors, overPoints: false) { ($0 + $1) / 2 } } ?? [])
    let hung = hung
    weights = drawn.of.map { SkinWeight(squashed: hung.joints[Int($0)], hung.shares[Int($0)]) }
  }
  private static func isOpen(_ object: SceneObject) -> GeometryFault {
    GeometryFault("\(object.name) is not closed, so nothing is in it that could be soft. Close it with Fill, give it a thickness with Shell, or make it cloth.")
  }
  private static func centimetres(_ metres: Float) -> String { "\((metres * 10_000).rounded() / 100) cm".replacingOccurrences(of: ".0 cm", with: " cm") }
  /// How large what it closes around is: below 0 when it looks inwards.
  private static func volume(_ surface: SoftSurface) -> Float {
    let x = surface.points
    return Float(surface.triangles.reduce(0.0) { $0 + dot(SIMD3<Double>(x[Int($1.x)]), cross(SIMD3<Double>(x[Int($1.y)]), SIMD3<Double>(x[Int($1.z)]))) } / 6)
  }

  /// Whether much of it is thinner than its boxes, which then are more air than anything else: there it is stiffer than it should be.
  public var isThin: Bool { filling.fill.reduce(0, +) < 0.4 * Float(filling.fill.count) }
  /// How many boxes it has, and how many nodes these have.
  public var boxes: Int { filling.cells.count }
  public var nodes: Int { filling.nodes.count }

  /// The nodes that a pin holds, by their numbers, where the object is now: those that carry the points it names. For what `near` says see `ObjectCloth.points(of:on:near:)`.
  public func nodes(of pin: RigidCloth.Pin, on object: SceneObject, near: (_ places: [SIMD3<Float>], _ within: Float) throws -> [Int]) throws -> [Int] {
    let place = object.transform.position, turn = object.transform.turn
    let points = PinnedPoints(object: object, shape: shape, used: used, places: surface.points.map { place + turn.act(scale * $0) }, rim: SurfaceRim(surface.points, surface.triangles), side: cell)
    let named = try points.named(pin, spread: { surface.spread($0, overPoints: true) { $0 && $1 } }, near: near)
    var isHeld = [Bool](repeating: false, count: filling.nodes.count)
    for i in named {
      let most = simd_reduce_max(hung.shares[i])
      // A point goes with up to four nodes. One that has next to nothing of it would hold what lies beside.
      for k in 0..<4 where hung.shares[i][k] > min(0.25, 0.99 * most) { isHeld[Int(hung.joints[i][k])] = true }
    }
    return isHeld.indices.filter { isHeld[$0] }
  }

  /// Where its nodes are in the world, where the object is now.
  public func places(of object: SceneObject) -> [SIMD3<Float>] {
    let place = object.transform.position, turn = object.transform.turn
    return filling.nodes.map { place + turn.act(scale * $0) }
  }
  /// It among solid bodies, where the object is now, held by these. What `pins` name are nodes.
  public func body(of object: SceneObject, pins: [ClothPin] = []) -> BodyCloth {
    let physics = object.physics ?? RigidSettings(mass: 1), soft = physics.soft ?? RigidSoft(), place = object.transform.position, turn = object.transform.turn, x = places(of: object)
    var speeds: [SIMD3<Float>]?
    if physics.velocity != .zero || physics.angular != .zero {
      var middle = SIMD3<Float>.zero
      for (cell, fill) in zip(filling.cells, filling.fill) { for k in 0..<8 { middle += x[Int(cell[k])] * (fill / 8) } }
      middle /= filling.fill.reduce(0, +)
      speeds = x.map { physics.velocity + cross(physics.angular, $0 - middle) }
    }
    // Seen in a mirror, the upper end of a box along an axis is the lower one.
    let turned = (scale.x < 0 ? 1 : 0) | (scale.y < 0 ? 2 : 0) | (scale.z < 0 ? 4 : 0)
    let cells = turned == 0 ? filling.cells : filling.cells.map { cell in
      var other = cell
      for k in 0..<8 { other[k] = cell[k ^ turned] }
      return other
    }
    let inside = BodyFilling(size: filling.size * large, cells: cells, fill: filling.fill, nodes: x, speeds: speeds, joints: ties.joints, shares: ties.shares, settings: soft.material)
    return BodyCloth(id: object.id, points: skin.map { place + turn.act(scale * $0) }, triangles: triangles, pins: pins, settles: Int((soft.settles * 120).rounded()), group: physics.group, mask: physics.mask,
                     filling: inside)
  }

  /// How its mesh bends while its nodes are at these places.
  public func motion(of object: SceneObject, _ nodes: [SIMD3<Float>]) -> VertexMotion {
    let matrices = filling.joints(nodes, from: object.transform.position, object.transform.turn, scale)
    return VertexMotion(weights: weights, matrices: matrices.withUnsafeBytes { Array($0.bindMemory(to: SkinMatrix.self)) }, paintID: paintID)
  }
  /// The object as it is while it bends like that.
  public func show(on object: inout SceneObject, _ motion: VertexMotion) {
    object.shape = .mesh
    object.mesh = mesh
    object.transform.scale = scale
    object.deformation = motion
  }
  /// The object as it is while its nodes are at these places.
  public func show(on object: inout SceneObject, _ nodes: [SIMD3<Float>]) { show(on: &object, motion(of: object, nodes)) }
}
