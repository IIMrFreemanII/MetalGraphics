import AppKit
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import MetalGraphicsAutomation
import XCTest

private struct Person: Identifiable {
  let id: Int
  let name: String
  let city: String
  let team: String
}

private final class TableFixture: @unchecked Sendable {
  var table: Table<Person>?
  var sorts = 0

  func scene() -> RetainedScene {
    RetainedScene("Table", id: "table", defaultSize: CGSize(width: 360, height: 200)) { [self] _ in
      let people = (0..<6).map { Person(id: $0, name: "Name \($0)", city: "City \($0)", team: "Team \($0)") }
      let table = Table(items: people, onSortOrderChange: { [unowned self] _ in self.sorts += 1 }) {
        TableColumn("Name", value: \.name)
        TableColumn("City", value: \.city)
        TableColumn("Team", value: \.team)
      }
      self.table = table
      return table
    }
  }

  /// The header's column-resize grips, left to right, as their hit rects.
  func grips() -> [HeadlessRect] {
    var found: [HeadlessRect] = []
    func walk(_ element: UIElement) {
      if let header = element as? TableHeader {
        found = header.dividers.map { HeadlessRect(origin: $0.hitPosition, size: $0.hitSize) }
        return
      }
      element.forEachChild(walk)
    }
    if let table { walk(table) }
    return found
  }

  /// The header's sort areas, left to right.
  func sortAreas() -> [HeadlessRect] {
    var found: [HeadlessRect] = []
    func walk(_ element: UIElement) {
      if let header = element as? TableHeader {
        found = header.tapAreas.map { HeadlessRect(origin: $0.hitPosition, size: $0.hitSize) }
        return
      }
      element.forEachChild(walk)
    }
    if let table { walk(table) }
    return found
  }
}

/// The header's column grips are a target an agent and a pointer can hit: wide enough for the
/// audit, and not under the sort areas beside them, so a press near an edge resizes, never sorts.
@MainActor
final class TableHeaderAuditTests: XCTestCase {
  func testTheHeaderAuditsClean() async throws {
    let fixture = TableFixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    let audit = try await backend.execute(["op": "audit", "kinds": ["small", "overlap", "unlabeled"]])
    XCTAssertEqual(audit["total"], 0, "\(audit)")
    // Each grip is named after the column it resizes.
    let grip = try await backend.execute(["op": "inspect", "label": "Resize Name"])
    let bounds = try XCTUnwrap(grip["elements"].array?.first?["bounds"])
    let expected = try XCTUnwrap(fixture.grips().first)
    XCTAssertEqual(bounds["x"].number ?? -1, Double(expected.origin.x), accuracy: 0.01, "\(grip)")
    XCTAssertEqual(bounds["width"].number ?? -1, Double(expected.size.x), accuracy: 0.01, "\(grip)")
    let city = try await backend.execute(["op": "inspect", "label": "Resize City"])
    XCTAssertEqual(city["elements"].array?.count, 1, "\(city)")
  }

  func testGripsAndSortAreasMeetWithoutOverlapping() throws {
    let fixture = TableFixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let grips = fixture.grips(), areas = fixture.sortAreas()
    XCTAssertEqual(grips.count, 2)
    XCTAssertEqual(areas.count, 3)
    for (index, grip) in grips.enumerated() {
      XCTAssertGreaterThanOrEqual(grip.size.x, 12, "grip \(index) is a 12 pt target")
      XCTAssertEqual(areas[index].max.x, grip.origin.x, accuracy: 0.01, "the sort area ends where grip \(index) starts")
      XCTAssertEqual(areas[index + 1].origin.x, grip.max.x, accuracy: 0.01, "the next sort area starts where grip \(index) ends")
    }
  }

  func testAPressNearAnEdgeResizesAndDoesNotSort() throws {
    let fixture = TableFixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let window = try XCTUnwrap(app.window("table"))
    let grip = try XCTUnwrap(fixture.grips().first)
    let before = try XCTUnwrap(fixture.sortAreas().first)
    // 5 pt left of the edge: inside the grip, outside an 8 pt one.
    let start = float2(grip.origin.x + grip.size.x * 0.5 - 5, grip.origin.y + grip.size.y * 0.5)
    window.drag(from: start, to: start + float2(30, 0))
    app.settle()
    let after = try XCTUnwrap(fixture.sortAreas().first)
    XCTAssertEqual(after.size.x - before.size.x, 30, accuracy: 0.5, "the first column grew by the drag")
    XCTAssertEqual(fixture.sorts, 0, "a press on the grip does not sort")

    // The middle of a title still sorts.
    window.click(at: float2(after.origin.x + after.size.x * 0.5, after.origin.y + after.size.y * 0.5))
    app.settle()
    XCTAssertEqual(fixture.sorts, 1)
  }
}
