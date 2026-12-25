import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

/// A box of quads with its corners at ±`half`, every side cut in n rows, every point there once.
func box(_ half: SIMD3<Float> = .one, _ n: Int = 1) -> PolyMesh {
  var points = [SIMD3<Float>](), number = [SIMD3<Int>: Int](), faces = [[Int]]()
  func point(_ at: SIMD3<Int>) -> Int {
    if let old = number[at] { return old }
    points.append((SIMD3<Float>(at) / Float(n) * 2 - 1) * half)
    number[at] = points.count - 1
    return points.count - 1
  }
  for axis in 0..<3 { for side in [0, n] { for i in 0..<n { for j in 0..<n {
    let u = (axis + 1) % 3, v = (axis + 2) % 3
    let ring = [(i, j), (i + 1, j), (i + 1, j + 1), (i, j + 1)].map { a, b in
      var at = SIMD3<Int>.zero
      at[axis] = side; at[u] = a; at[v] = b
      return point(at)
    }
    faces.append(side == 0 ? ring.reversed() : ring)
  } } } }
  return PolyMesh(points: points, faces: faces)
}

/// Quads in the plane y = 0, n a side and `size` long.
func sheet(_ n: Int, _ size: Float = 1) -> PolyMesh {
  var points = [SIMD3<Float>](), faces = [[Int]]()
  for z in 0...n { for x in 0...n { points.append([Float(x) / Float(n) * size - size / 2, 0, Float(z) / Float(n) * size - size / 2]) } }
  for z in 0..<n { for x in 0..<n { let a = z * (n + 1) + x; faces.append([a, a + n + 1, a + n + 2, a + 1]) } }
  return PolyMesh(points: points, faces: faces)
}

func input(_ kind: OperationKind, _ settings: [String: WiredValue] = [:], _ mesh: PolyMesh = PolyMesh(points: [], faces: []),
           picks: [String: PolyPick] = [:], id: String? = nil) -> OperationInput {
  OperationInput(GeometryNode(id: id ?? kind.rawValue, kind: kind, settings: settings), mesh, picks: picks)
}

/// Closed, every side facing out, every identity there once, every array as long as it should be.
func assertSolid(_ mesh: PolyMesh, euler: Int = 2, file: StaticString = #filePath, line: UInt = #line) throws {
  try mesh.check()
  let topology = PolyTopology(mesh)
  XCTAssertTrue(topology.isClosed, "not closed", file: file, line: line)
  XCTAssertEqual(topology.euler(mesh), euler, file: file, line: line)
  XCTAssertGreaterThan(mesh.volume, 0, "inside out", file: file, line: line)
  XCTAssertEqual(Set(mesh.pointIDs).count, mesh.pointCount, "two points with one identity", file: file, line: line)
  XCTAssertEqual(Set(mesh.faceIDs).count, mesh.faceCount, "two faces with one identity", file: file, line: line)
}

func fault(_ work: () throws -> Void) -> String? {
  do { try work(); return nil } catch { return error.localizedDescription }
}
