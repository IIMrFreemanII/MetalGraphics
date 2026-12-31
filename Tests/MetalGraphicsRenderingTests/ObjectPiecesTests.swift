import MetalGraphicsGeometry
import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Objects of many pieces, shown while each piece goes its own way.
final class ObjectPiecesTests: ScenePixelsTestCase {
  private typealias V = SIMD3<Float>

  /// Boxes as one mesh, each with corners of its own.
  private func boxes(_ boxes: [(at: SIMD3<Float>, half: SIMD3<Float>)]) throws -> SceneMesh {
    var positions = [V](), normals = [V](), uv = [SIMD2<Float>](), indices = [UInt32]()
    for (at, half) in boxes {
      for axis in 0..<3 {
        for side in [Float(-1), 1] {
          let first = UInt32(positions.count), a = (axis + 1) % 3, b = (axis + 2) % 3
          for (u, v) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] {
            var p = V.zero, n = V.zero
            (p[axis], p[a], p[b], n[axis]) = (side, u, v, side)
            positions.append(at + p * half)
            normals.append(n)
            uv.append([u, v])
          }
          indices += (side > 0 ? [0, 1, 2, 0, 2, 3] : [0, 2, 1, 0, 3, 2]).map { first + $0 }
        }
      }
    }
    return try SceneMesh(positions: positions, normals: normals, uv: uv, indices: indices)
  }

  /// Three bricks in a row, and where their bodies are after a while.
  private func wall(_ scale: SIMD3<Float>) throws -> (object: SceneObject, pieces: ObjectPieces, middles: [V], turns: [simd_quatf]) {
    var object = SceneObject(shape: .mesh, transform: .init(position: [0.2, 0.1, -0.1], rotation: [20, 35, -10], scale: scale), material: SceneMaterial(baseColor: [0.7, 0.4, 0.2]))
    object.mesh = try boxes([([-0.75, 0, 0], [0.24, 0.3, 0.2]), ([-0.25, 0, 0], [0.26, 0.2, 0.2]), ([0.3, 0, 0], [0.25, 0.3, 0.25])])
    var pieces = try XCTUnwrap(ObjectPieces(object)), middles = [V](), turns = [simd_quatf]()
    let q = object.transform.turn
    for (k, piece) in pieces.pieces.enumerated() {
      // Bodies are turned in their pieces as they like.
      let box = try XCTUnwrap(piece.box), own = simd_quatf(angle: Float(k), axis: normalize([1, 2, Float(k)]))
      pieces.ways.add(middle: box.middle, turn: own)
      middles.append(object.transform.position + q.act(box.middle * pieces.scale))
      turns.append(q * own)
    }
    return (object, pieces, middles, turns)
  }
  private let moved: [(by: SIMD3<Float>, turn: simd_quatf)] = [([-0.4, 0.3, 0.2], simd_quatf(angle: 0.9, axis: [0, 0, 1])), ([0, -0.5, 0.1], simd_quatf(angle: -2, axis: normalize([1, 1, 0]))),
                                                                ([0.3, 0.4, -0.2], simd_quatf(angle: 2.5, axis: normalize([0.2, 1, -1])))]

  func testEachPieceGoesWithItsBody() throws {
    func point(_ m: simd_float4x4, _ p: V) -> V {
      let q = m * SIMD4(p, 1)
      return [q.x, q.y, q.z]
    }
    func upright(_ m: simd_float4x4, _ n: V) -> V {
      let q = m.inverse.transpose * SIMD4(n, 0)
      return normalize([q.x, q.y, q.z])
    }
    for scale in [V.one, [0.8, 0.8, 0.8], [1.5, 0.7, 1.1], [-1, 1, 1], [-0.9, -0.9, -0.9], [1.2, -0.8, 1]] {
      let (object, pieces, middles, turns) = try wall(scale)
      XCTAssertEqual(pieces.pieces.count, 3)
      // Only a stretch asks for other points.
      XCTAssertEqual(pieces.scale, abs(scale).max() == abs(scale).min() ? scale : sign(scale))
      func shown(_ at: [V], _ turned: [simd_quatf]) -> SceneObject {
        var out = object
        pieces.show(on: &out, at.map { SIMD4($0, 7) }, turned.map(\.vector))
        return out
      }
      let rest = object.transform.matrix, still = shown(middles, turns), now = shown(zip(middles, moved).map { $0 + $1.by }, zip(turns, moved).map { $1.turn * $0 })
      for (shown, isStill) in [(still, true), (now, false)] {
        let mesh = try XCTUnwrap(shown.mesh), motion = try XCTUnwrap(shown.deformation), own = try XCTUnwrap(object.mesh)
        XCTAssertEqual(mesh.id == own.id, abs(scale).max() == abs(scale).min())
        for i in own.positions.indices {
          let k = i / 24
          var at = point(rest, own.positions[i]), normal = upright(rest, own.normals[i])
          if !isStill { (at, normal) = (middles[k] + moved[k].by + moved[k].turn.act(at - middles[k]), moved[k].turn.act(normal)) }
          let (q, m) = motion.vertex(i, of: mesh)
          XCTAssertLessThan(distance(point(shown.transform.matrix, q), at), 2e-6, "\(scale) \(i)")
          XCTAssertLessThan(distance(upright(shown.transform.matrix, m), normal), 5e-6, "\(scale) \(i)")
        }
      }
    }
  }

  /// The pieces look as they would as objects of their own, and the mesh is only made once.
  func testPiecesAreDrawnWhereTheyAre() throws {
    let gpu = try gpu(), other = try self.gpu()
    let floor = SceneObject(shape: .plane, transform: .init(position: [0, -0.9, 0], scale: [6, 1, 6]))
    for scale in [V.one, [1.5, 0.7, -1.1]] {
      let (object, pieces, middles, turns) = try wall(scale)
      func scene(_ t: Float) -> RenderScene {
        var out = object
        pieces.show(on: &out, zip(middles, moved).map { SIMD4($0 + t * $1.by, 1) }, zip(turns, moved).map { (simd_quatf(angle: t * $1.turn.angle, axis: $1.turn.axis) * $0).vector })
        return RenderScene(objects: [floor, out])
      }
      let apart = try [([-0.75, 0, 0], [0.24, 0.3, 0.2]), ([-0.25, 0, 0], [0.26, 0.2, 0.2]), ([0.3, 0, 0], [0.25, 0.3, 0.25])].enumerated().map { (k, box: (at: V, half: V)) in
        var one = object
        one.id = UUID()
        one.mesh = try boxes([(.zero, box.half)])
        let turn = moved[k].turn * object.transform.turn, m = simd_float3x3(turn)
        one.transform.position = middles[k] + moved[k].by
        one.transform.rotation = euler(simd_quatf(m))
        return one
      }
      for (mode, shading) in [(StudioMode.classic, SceneShading.lit), (.realtime, .lit), (.pathTraced, .lit), (.classic, .normals)] {
        let still = try pixels(gpu, scene(0), mode, shading), builds = gpu.geometryBuilds
        XCTAssertLessThan(different(still, try pixels(other, RenderScene(objects: [floor, object]), mode, shading)), 12, "\(scale) \(mode) \(shading)")
        _ = try pixels(gpu, scene(0.5), mode, shading)
        let now = try pixels(gpu, scene(1), mode, shading)
        XCTAssertLessThan(different(now, try pixels(other, RenderScene(objects: [floor] + apart), mode, shading)), 12, "\(scale) \(mode) \(shading)")
        XCTAssertGreaterThan(different(now, still), 1000)
        XCTAssertEqual(gpu.geometryBuilds, builds)
      }
    }
  }

  /// While a shutter is open pieces and copies go straight from one tick to the next.
  func testTheyGoStraightBetweenTwoTicks() throws {
    let (object, pieces, middles, turns) = try wall([1.5, 0.7, -1.1])
    func shown(_ t: Float) -> SceneObject {
      var out = object
      pieces.show(on: &out, zip(middles, moved).map { SIMD4($0 + t * $1.by, 1) }, zip(turns, moved).map { (simd_quatf(angle: 0.1 * t * $1.turn.angle, axis: $1.turn.axis) * $0).vector })
      return out
    }
    let a = shown(0), b = shown(1), between = a.toward(b, 0.25), mesh = try XCTUnwrap(a.mesh)
    XCTAssertEqual(between.mesh?.id, mesh.id)
    XCTAssertEqual(a.toward(b, 0).deformation, a.deformation)
    for i in mesh.positions.indices {
      let from = a.deformation!.vertex(i, of: mesh).position, to = b.deformation!.vertex(i, of: mesh).position, at = between.deformation!.vertex(i, of: mesh).position
      XCTAssertGreaterThan(distance(from, to), 0.1)
      XCTAssertLessThan(distance(at, from + (to - from) * 0.25), 1e-6)
    }
    // By less than anybody could see it is where it was.
    XCTAssertTrue(a.isNear(a.toward(b, 1e-6)))
    XCTAssertFalse(a.isNear(a.toward(b, 0.01)))
    XCTAssertFalse(a.isNear(object), "One that is not shown by its pieces is another.")
    var gone = a
    gone.go(as: b)
    XCTAssertEqual(gone.deformation, b.deformation)
    // Copies keep their size, and take the shorter way round.
    var rest = CopyPlaces()
    rest.add([1, 2, 3], simd_quatf(angle: 3, axis: [0, 1, 0]), size: 0.5)
    rest.add([-1, 0, 0], simd_quatf(angle: 0.4, axis: [1, 0, 0]), size: 2)
    var later = CopyPlaces()
    later.add([1, 0, 3], simd_quatf(angle: -3, axis: [0, 1, 0]), size: 0.5)
    later.add([-1, 0, 0], simd_quatf(angle: 0.4, axis: [1, 0, 0]), size: 2)
    var owner = SceneObject(shape: .cube), there = owner
    owner.copies = [ObjectCopies(of: UUID(), places: rest)]
    there.copies = [owner.copies[0].moved(to: later)]
    let half = owner.toward(there, 0.5).copies[0]
    XCTAssertTrue(half.isSame(as: owner.copies[0]))
    XCTAssertEqual(half.atRest, owner.copies[0])
    XCTAssertEqual(half.places.positions, [[1, 1, 3], [-1, 0, 0]])
    XCTAssertEqual(half.places.size(0), 0.5, accuracy: 1e-6)
    XCTAssertEqual(abs(half.places.turn(0).act([1, 0, 0]).x), 1, accuracy: 1e-6)
    XCTAssertEqual(half.places.turns[1], rest.turns[1])
    XCTAssertEqual(owner.toward(owner, 0.5).copies, owner.copies)
  }

  func testPiecesThatShareCornersAreParted() throws {
    // Two boxes that touch at an edge, whose corners there are the same vertices.
    let two = try boxes([([-0.5, 0, 0], [0.5, 0.5, 0.5]), ([0.5, 1, 0], [0.5, 0.5, 0.5])])
    var seen = [V: UInt32](), points = [V](), indices = [UInt32]()
    for i in two.indices {
      let p = two.positions[Int(i)]
      if seen[p] == nil { seen[p] = UInt32(points.count); points.append(p) }
      indices.append(seen[p]!)
    }
    XCTAssertEqual(points.count, 14)
    var object = SceneObject(shape: .mesh)
    object.mesh = try SceneMesh(positions: points, indices: indices)
    var pieces = try XCTUnwrap(ObjectPieces(object))
    XCTAssertEqual(pieces.pieces.count, 2)
    for piece in pieces.pieces { pieces.ways.add(middle: try XCTUnwrap(piece.box).middle, turn: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) }
    pieces.show(on: &object, [[-0.5, 0, 0, 0], [0.5, 3, 0, 0]], Array(repeating: [0, 0, 0, 1], count: 2))
    XCTAssertEqual(object.mesh?.positions.count, 16)
    let bounds = (0..<16).map { object.deformation!.vertex($0, of: object.mesh!).position.y }
    XCTAssertEqual(bounds.sorted(), Array(repeating: -0.5, count: 4) + Array(repeating: 0.5, count: 4) + Array(repeating: 2.5, count: 4) + Array(repeating: 3.5, count: 4))
  }

  func testWhatHasNoPieces() throws {
    XCTAssertNil(ObjectPieces(SceneObject(shape: .cube)))
    var many = SceneObject(shape: .mesh)
    many.mesh = try SceneMesh(boxes([(.zero, .one)]), copies: .points([.zero, [3, 0, 0]]))
    XCTAssertNil(ObjectPieces(many))
  }
}
