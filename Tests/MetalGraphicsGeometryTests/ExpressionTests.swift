@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class ExpressionTests: XCTestCase {
  private func work(_ text: String, _ mesh: PolyMesh = sheet(4), _ domain: PolyDomain = .point) throws -> [Float] {
    try MeshExpression(text, ExpressionGround(mesh, domain, PolyTopology(mesh))).work()
  }
  private func one(_ text: String) throws -> Float { try XCTUnwrap(work(text).first) }

  func testArithmetic() throws {
    for (text, value) in [("1 + 2 * 3", 7), ("(1 + 2) * 3", 9), ("7 - 2 - 1", 4), ("8 / 4 / 2", 1), ("-2 * -3", 6), ("7 % 3", 1), ("-1 % 3", 2), ("1.5e2", 150), (".5", 0.5),
                          ("3 > 2 && 2 > 3", 0), ("3 > 2 || 2 > 3", 1), ("!0", 1), ("1 < 2 ? 5 : 6", 5), ("0 ? 1 : 0 ? 2 : 3", 3), ("2 == 2", 1), ("2 != 2", 0), ("2 <= 2", 1),
                          ("min(4, 2, 3)", 2), ("max(4, 2)", 4), ("clamp(3)", 1), ("clamp(3, 0, 2)", 2), ("mix(1, 3, 0.5)", 2), ("smoothstep(0, 2, 1)", 0.5), ("fit(5, 0, 10, 1, 3)", 2),
                          ("abs(-3)", 3), ("floor(-1.5)", -2), ("ceil(1.2)", 2), ("round(1.5)", 2), ("sign(-4)", -1), ("sqrt(9)", 3), ("pow(2, 3)", 8), ("fract(1.25)", 0.25),
                          ("length(vector(3, 4, 0))", 5), ("dot(vector(1), vector(1, 2, 3))", 6), ("cross(vector(1, 0, 0), vector(0, 1, 0)).z", 1),
                          ("distance(vector(1), vector(1, 1, 3))", 2), ("length(normalize(vector(2, 5, 3)))", 1), ("count", 25)] as [(String, Float)] {
      XCTAssertEqual(try one(text), value, accuracy: 1e-5, text)
    }
    XCTAssertEqual(try one("wave(0.25)"), 1, accuracy: 1e-5)
    XCTAssertEqual(try one("sin(pi / 2)"), 1, accuracy: 1e-5)
  }

  func testItReadsTheMesh() throws {
    var mesh = sheet(4)
    XCTAssertEqual(try work("position + normal * 2", mesh), mesh.positions.flatMap { [$0.x, $0.y + 2, $0.z] })
    XCTAssertEqual(try work("position.x", mesh), mesh.positions.map(\.x))
    XCTAssertEqual(try work("number", mesh, .face), (0..<16).map(Float.init))
    XCTAssertEqual(try work("position", mesh, .face).count, 48)
    mesh.columns["wear"] = PolyColumn(.point, .number, mesh.positions.map { $0.x > 0 ? 1 : 0 })
    mesh.columns["corner.uv"] = PolyColumn(.corner, .pair, mesh.corners.indices.flatMap { [Float($0), 0.5] })
    mesh.groups["front"] = PolyPick(.face, (0..<16).map { $0 < 3 })
    XCTAssertEqual(try work("wear * 2", mesh), mesh.positions.map { $0.x > 0 ? 2 : 0 })
    XCTAssertEqual(try work("corner.uv.x", mesh, .corner), mesh.corners.indices.map(Float.init))
    XCTAssertEqual(try work("front", mesh, .face).reduce(0, +), 3)
    // From points to faces it is the mean.
    XCTAssertEqual(try work("wear", mesh, .face)[2], 0.5)
  }

  func testChanceStaysWithTheElement() throws {
    let few = sheet(4), a = try work("random()", few), b = try work("random(1)", few)
    XCTAssertTrue(a.allSatisfy { $0 >= 0 && $0 < 1 })
    XCTAssertNotEqual(a, b)
    XCTAssertEqual(a, try work("random()", few))
    var turned = few
    turned.pointIDs.reverse()
    XCTAssertEqual(try work("random()", turned), a.reversed())
    let noise = try work("noise(position * 7)", sheet(30))
    XCTAssertLessThan(noise.min()!, -0.2)
    XCTAssertGreaterThan(noise.max()!, 0.2)
  }

  func testFaultsSayWhereAndWhat() throws {
    for (text, words) in [("", "Write an expression, such as position.y * 2. (letter 1)"), ("1 +", "The expression ends too early; here comes a number, a name or \"(\". (letter 4)"),
                          ("positon.x", "There is no \"positon.x\" here. Did you mean \"position\"? (letter 1)"), ("1 + wav(2)", "There is no \"wav\" here. Did you mean \"wave\"? (letter 5)"),
                          ("position.w", "A vector has .x, .y and .z, no \".w\". (letter 1)"), ("sin(1, 2)", "\"sin\" takes 1 value, not 2. (letter 1)"),
                          ("position > 1", "Only numbers can be compared; take .x, .y or .z, or length(…). (letter 10)"), ("sin + 1", "\"sin\" needs brackets: sin(…). (letter 1)"),
                          ("2 ^ 3", "\"^\" means nothing here. Write pow(a, b). (letter 3)"), ("position(1)", "\"position\" is a value and takes no brackets. (letter 1)"),
                          ("(1 + 2", "The expression ends too early; here comes \")\". (letter 7)"), ("1 2", "\"2\" is in the wrong place. (letter 3)"), ("length(3)", "\"length\" takes a vector, such as position. (letter 1)")] {
      XCTAssertEqual(fault { _ = try self.work(text) }, words, text)
    }
    XCTAssertEqual(fault { _ = try self.work("1 / position.y") }, "This gives no number at point 0: it divides by 0, or takes a root or logarithm of nothing.")
    // Nothing that can be typed goes down with the app.
    XCTAssertEqual(fault { _ = try self.work(String(repeating: "(", count: 1900)) }, "Too many brackets in each other. (letter 65)")
    XCTAssertEqual(fault { _ = try self.work(String(repeating: "-", count: 1900) + "1") }, "Too many signs in a row. (letter 64)")
    XCTAssertEqual(fault { _ = try self.work("1" + String(repeating: "+1", count: 900)) }, "This is too long. (letter 514)")
  }

  /// Many elements go over several threads and give the same as one after another.
  func testLargeMeshesGiveTheSame() throws {
    let mesh = sheet(120)
    let values = try work("position.x * 2 + (number % 7) * position.z", mesh)
    for i in stride(from: 0, to: mesh.pointCount, by: 101) {
      XCTAssertEqual(values[i], mesh.positions[i].x * 2 + Float(i % 7) * mesh.positions[i].z, accuracy: 1e-5)
    }
  }
}
