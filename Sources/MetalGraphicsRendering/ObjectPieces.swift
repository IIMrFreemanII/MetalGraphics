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
