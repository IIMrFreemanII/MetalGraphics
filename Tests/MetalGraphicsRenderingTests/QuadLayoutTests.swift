import Foundation
import MetalGraphicsRendering
import XCTest
import simd

/// Quads that a recipe asks for (docs/QuadLayout.md), on a vertebra: a body, an arch round a canal and seven limbs.
final class QuadLayoutTests: XCTestCase {
  typealias V = SIMD3<Float>

  /// A limb of the vertebra: from, to, radius at both ends.
  struct Limb { var from, to: V; var thick, thin: Float }
  static let limbs: [Limb] = [
    Limb(from: [0, 0.2, -0.95], to: [0, -0.45, -2.25], thick: 0.2, thin: 0.13),            // the spine that can be felt
    Limb(from: [0.55, 0.12, -0.5], to: [1.75, 0.3, -0.95], thick: 0.2, thin: 0.14),
    Limb(from: [-0.55, 0.12, -0.5], to: [-1.75, 0.3, -0.95], thick: 0.2, thin: 0.14),
    Limb(from: [0.55, 0.1, -0.62], to: [0.62, 0.85, -0.85], thick: 0.21, thin: 0.17),
    Limb(from: [-0.55, 0.1, -0.62], to: [-0.62, 0.85, -0.85], thick: 0.21, thin: 0.17),
    Limb(from: [0.5, 0.05, -0.72], to: [0.48, -0.75, -1], thick: 0.2, thin: 0.16),
    Limb(from: [-0.5, 0.05, -0.72], to: [-0.48, -0.75, -1], thick: 0.2, thin: 0.16),
  ]
  static let vertebra: SignedVolume = {
    /// A body with a waist and flat ends, round along their rims.
    let side = SignedVolume { p in
      let waist = 0.92 + 0.26 * p.y * p.y
      return (length(SIMD2(p.x / (1.02 * waist), (p.z - 0.62) / (0.72 * waist))) - 1) * 0.72
    }
    let body = side.intersect(SignedVolume { abs($0.y) - 0.55 }, .round(0.12))
    let arch = SignedVolume { p in
      let q = SIMD2(p.x / 1.05, p.z + 0.32), h = (p.y - 0.1) / 1.7
      return length(SIMD2(length(q) - 0.62, h)) - 0.17
    }
    let canal = SignedVolume { p in length(SIMD2(p.x / 1.05, p.z + 0.3)) - 0.42 }
    var all = body.union(arch, blend: 0.22)
    for limb in limbs {
      let tapered = SignedVolume { p in
        let d = limb.to - limb.from, t = min(1, max(0, dot(p - limb.from, d) / length_squared(d)))
        return distance(p, limb.from + d * t) - (limb.thick + (limb.thin - limb.thick) * t)
      }
      all = all.union(tapered, blend: 0.18)
    }
    return all.subtract(canal, .smooth(0.12))
  }()
  static func solid() throws -> SurfaceModel {
    try vertebra.remesh(minimum: [-2.05, -1.05, -2.5], maximum: [2.05, 1.15, 1.5], resolution: 96, settled: true)
  }
  /// Rows round every limb and round the canal, and along the rims of the body.
  static func asked(_ solid: SurfaceModel, edge: Float) throws -> Geometry {
    let rims = [Float(0.52), -0.52].map { y in
      QuadLayout.Curve((0..<96).map { i in
        let a = Float(i) / 96 * 2 * .pi
        return V(0.98 * cos(a), y, 0.62 + 0.69 * sin(a))
      }.filter { $0.z > 0.1 }, strength: 0.6)
    }
    let round = limbs.map { limb in
      let d = limb.to - limb.from
      return QuadLayout.Rings(center: limb.from, axis: d, radius: 0...0.3, along: 0.45 * length(d)...length(d), strength: 0.5)
    }
    return try solid.geometry().inQuads(edge: edge, along: rims, around: round)
  }

  func testAVertebraInQuads() throws {
    let solid = try Self.solid(), asked = try Self.asked(solid, edge: 0.06)
    // What a recipe hands over is data, and survives as such; nothing is drawn from it before it is laid.
    XCTAssertEqual(try JSONDecoder().decode(Geometry.self, from: JSONEncoder().encode(asked)), asked)
    XCTAssertThrowsError(try asked.buildModel()) { XCTAssertEqual($0 as? GeometryInputError, .unlaid) }
    let made = try asked.laid(), surface = try XCTUnwrap(made.surface)
    XCTAssertNil(made.quads)
    XCTAssertEqual(try made.laid(), made)
    XCTAssertNoThrow(try made.buildModel())
    if let path = ProcessInfo.processInfo.environment["QUADS_OUT"] { try JSONEncoder().encode(["old": solid.surface, "new": surface]).write(to: URL(fileURLWithPath: path)) }

    XCTAssertTrue(surface.primitives.allSatisfy { $0.count == 4 })
    let edges = try surface.halfEdges()
    XCTAssertTrue(edges.allSatisfy { $0.twin != nil }, "open")
    XCTAssertEqual(surface.points.count - edges.count / 2 + surface.primitives.count, 0, "one piece with one canal")
    var around = [Int](repeating: 0, count: surface.points.count), square = 0, turned = 0
    for face in surface.primitives {
      let p = face.map { surface.points[$0] }, up = cross(p[2] - p[0], p[3] - p[1])
      for k in 0..<4 {
        around[face[k]] += 1
        let a = p[(k + 1) % 4] - p[k], b = p[(k + 3) % 4] - p[k]
        if dot(cross(a, b), up) <= 0 { turned += 1 }
        if abs(dot(normalize(a), normalize(b))) < 0.5 { square += 1 }
      }
    }
    XCTAssertEqual(turned, 0)
    XCTAssertGreaterThan(Double(square) / Double(edges.count), 0.98)
    XCTAssertLessThan(around.count { $0 != 4 }, 110, "seven limb ends take 28 at least")
    XCTAssertLessThan(surface.points.map { abs(Self.vertebra.sample($0)) }.max()!, 0.02, "off the bone")

    // Rows go round each limb: halfway out, half the edges run across its axis and half along it.
    for limb in Self.limbs {
      let d = limb.to - limb.from, axis = normalize(d)
      var good = 0, all = 0
      for e in edges {
        let a = surface.points[e.origin], b = surface.points[edges[e.next].origin], m = (a + b) / 2, t = dot(m - limb.from, axis) / length(d)
        guard (0.6...0.85).contains(t), length(m - limb.from - axis * dot(m - limb.from, axis)) < 0.3 else { continue }
        let c = abs(dot(normalize(b - a), axis))
        all += 1
        if c < 0.25 || c > 0.94 { good += 1 }
      }
      XCTAssertGreaterThan(all, 40)
      XCTAssertGreaterThan(Double(good) / Double(all), 0.85, "limb to \(limb.to)")
    }
  }

  /// An assembly's prototypes are laid too, and one without the wish keeps what it had.
  func testAssembliesAreLaid() throws {
    let ball = try SignedVolume.sphere(.zero, radius: 0.5).remesh(minimum: [-0.6, -0.6, -0.6], maximum: [0.6, 0.6, 0.6], resolution: 24).geometry()
    let assembly = Assembly("Two") {
      Prototype("quads", ball.inQuads(edge: 0.08))
      Prototype("plain", ball)
      Joint("root")
      Part("a", .mesh("quads"), on: "root")
      Part("b", .mesh("plain"), on: "root")
    }
    let laid = try assembly.laid()
    XCTAssertEqual(laid.nodes.count, assembly.nodes.count)
    var made = [String: Geometry]()
    for case .prototype(let p) in laid.nodes { made[p.id] = p.geometry }
    XCTAssertEqual(made["plain"], ball)
    XCTAssertNil(made["quads"]?.quads)
    XCTAssertEqual(made["quads"]?.surface?.primitives.allSatisfy { $0.count == 4 }, true)
    XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: assembly))
    XCTAssertNoThrow(try AssemblyDefinition(source: "", recipe: laid))
  }
}
