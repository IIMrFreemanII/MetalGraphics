import Foundation
import MetalGraphicsGeometry
import simd

/// An object whose mesh is many things beside each other, as the bricks of a wall and what something broke into are, shown while each of them goes its own way. It stays one object with one mesh.
public struct ObjectPieces: Sendable {
  /// Their points as the shown mesh has them: with `scale`, then the object's turn and place, they are in the world.
  public let pieces: [MeshPieces.Piece]
  /// Of the shown object. A stretch is in the points, so that here only a mirror is left of it, and what is evenly larger or smaller stays as it was.
  public let scale: SIMD3<Float>
  /// Where the pieces' bodies are in the mesh: one for each has to be added before anything is shown.
  public var ways = PieceWays()
  private let mesh: SceneMesh
  private let weights: [SkinWeight], paintID = UUID()

  /// Nil for what has no mesh of its own, or one that bends or is there many times.
  public init?(_ object: SceneObject) {
    guard let own = object.mesh, own.copies == nil, object.deformation == nil else { return nil }
    let size = object.transform.scale, isEven = abs(size.x) == abs(size.y) && abs(size.y) == abs(size.z)
    var shown = own
    if !isEven {
      var stretched = object
      stretched.transform.scale = simd_abs(size)
      guard let made = stretched.scaledMesh() else { return nil }
      shown = made
    }
    let found = MeshPieces(positions: shown.positions, indices: shown.indices)
    if !found.doubled.isEmpty {
      func more<T>(_ values: [T]) -> [T] { values.isEmpty ? [] : values + found.doubled.map { values[Int($0)] } }
      guard let made = try? SceneMesh(positions: more(shown.positions), normals: more(shown.normals), uv: more(shown.uv), indices: found.indices, inner: shown.inner,
                                      uv2: more(shown.uv2), colors: more(shown.colors)) else { return nil }
      shown = made
    }
    (pieces, mesh, scale) = (found.list, shown, isEven ? size : simd_sign(size))
    weights = found.ofVertex.map { SkinWeight(Int($0), Int($0), 0) }
  }

  /// The object with every piece where its body is: `middles` has their places in its first three numbers, `turns` their quaternions, both in the world.
  public func show(on object: inout SceneObject, _ middles: [SIMD4<Float>], _ turns: [SIMD4<Float>]) {
    precondition(ways.count == pieces.count)
    object.shape = .mesh
    object.mesh = mesh
    object.transform.scale = scale
    let joints = ways.joints(middles, turns, from: object.transform.position, object.transform.turn, scale)
    object.deformation = VertexMotion(weights: weights, matrices: joints.withUnsafeBytes { Array($0.bindMemory(to: SkinMatrix.self)) }, paintID: paintID)
  }
}

extension SceneObject {
  /// What it is made of on the way from here to where the same object has it a moment later: its copies, and its points where these go by joints. Its own place stays. Between two ticks all of them
  /// go straight.
  public func toward(_ there: SceneObject, _ part: Float) -> SceneObject {
    guard part > 0 else { return self }
    var object = self
    if copies.count == there.copies.count { for i in copies.indices { object.copies[i] = copies[i].toward(there.copies[i], part) } }
    if let from = deformation, let to = there.deformation, from.matrices.count == to.matrices.count, from.matrices != to.matrices {
      let joints = PieceWays.between(from.joints, to.joints, part)
      object.deformation = VertexMotion(weights: from.weights, matrices: joints.withUnsafeBytes { Array($0.bindMemory(to: SkinMatrix.self)) }, paintID: from.paintID, walkerCount: from.walkerCount)
    }
    return object
  }
  /// Whether its copies, and its pieces where it is shown by them, are where the same object has them at another moment, but for a hundredth of a millimetre: what has come to rest trembles by less.
  public func isNear(_ there: SceneObject) -> Bool {
    guard copies.count == there.copies.count, zip(copies, there.copies).allSatisfy({ $0 == $1 || $0.of == $1.of && $0.places.isNear($1.places, 1e-5) }) else { return false }
    guard let from = deformation, let to = there.deformation else { return (deformation == nil) == (there.deformation == nil) }
    return from.matrices == to.matrices || PieceWays.areNear(from.joints, to.joints, 1e-5)
  }
  /// Has its copies, and its points where these go by joints, where the same object has them at another moment. Its own place stays.
  public mutating func go(as there: SceneObject) {
    copies = there.copies
    if deformation != nil, let motion = there.deformation { deformation = motion }
  }
}
