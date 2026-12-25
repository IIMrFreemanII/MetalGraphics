import simd

/// The lines that show the form of a mesh: its sharp edges, and the rim that it has from where one looks.
public struct PolyOutline: Sendable {
  private struct Soft { var ends: SIMD2<Int32>, place: SIMD3<Float>, one: SIMD3<Float>, two: SIMD3<Float> }
  private let positions: [SIMD3<Float>]
  private let sharp: [[Int32]]
  private let soft: [Soft]
  public let bounds: (min: SIMD3<Float>, max: SIMD3<Float>)

  public init(_ mesh: PolyMesh) {
    let topology = PolyTopology(mesh), shown = mesh.shownEdges(topology)
    positions = mesh.positions
    bounds = mesh.bounds
    let area = (0..<mesh.faceCount).map(mesh.areaVector)
    var hard = [SIMD2<Int32>](), soft = [Soft]()
    for e in topology.edges.indices {
      let c = Int(topology.cornerOf[e]), t = Int(topology.twin[c])
      if shown[e] || t < 0 { hard.append(topology.edges[e]); continue }
      let one = area[Int(topology.faceOf[c])], two = area[Int(topology.faceOf[t])]
      // Two sides of one flat face have no rim between them.
      if dot(one, two) > 0, length_squared(cross(one, two)) <= 1e-12 * length_squared(one) * length_squared(two) { continue }
      soft.append(Soft(ends: topology.edges[e], place: mesh.positions[Int(topology.edges[e].x)], one: one, two: two))
    }
    self.soft = soft
    sharp = Self.chained(hard) + mesh.lines.map { $0.isClosed ? $0.points + [$0.points[0]] : $0.points }
  }

  /// Lines through several places each, a closed one with its first place again at the end. `eye` is a place, or without
  /// perspective the direction to the viewer.
  public func lines(from eye: SIMD3<Float>, isDirection: Bool = false) -> [[SIMD3<Float>]] {
    var rim = [SIMD2<Int32>]()
    for edge in soft {
      let way = isDirection ? eye : eye - edge.place
      if (dot(edge.one, way) > 0) != (dot(edge.two, way) > 0) { rim.append(edge.ends) }
    }
    return (sharp + Self.chained(rim)).map { $0.map { positions[Int($0)] } }
  }

  /// Edges one after another where just two of them meet.
  static func chained(_ edges: [SIMD2<Int32>]) -> [[Int32]] {
    var at = [Int32: [Int]]()
    for (e, ends) in edges.enumerated() {
      at[ends.x, default: []].append(e)
      at[ends.y, default: []].append(e)
    }
    var used = [Bool](repeating: false, count: edges.count), chains = [[Int32]]()
    func walk(_ from: Int32, _ e: Int) {
      var chain = [from], here = from, next: Int? = e
      while let e = next {
        used[e] = true
        here = edges[e].x == here ? edges[e].y : edges[e].x
        chain.append(here)
        let around = at[here]!
        next = around.count == 2 ? around.first { !used[$0] } : nil
      }
      chains.append(chain)
    }
    // First those with an end, then the closed ones.
    for (e, ends) in edges.enumerated() where !used[e] {
      if at[ends.x]!.count != 2 { walk(ends.x, e) } else if at[ends.y]!.count != 2 { walk(ends.y, e) }
    }
    for (e, ends) in edges.enumerated() where !used[e] { walk(ends.x, e) }
    return chains
  }
}
