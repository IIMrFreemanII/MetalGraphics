import XCTest
@testable import __APP__Core

final class TaskListTests: XCTestCase {
  func testAddTrimsAndAdvancesTheRevision() throws {
    var list = TaskList()
    let item = try list.add("  Buy milk ")
    XCTAssertEqual(item.title, "Buy milk")
    XCTAssertEqual(list.items, [item])
    XCTAssertEqual(list.revision, 1)
  }

  func testAnEmptyTitleIsRefused() {
    var list = TaskList()
    XCTAssertThrowsError(try list.add("   ")) { XCTAssertEqual($0 as? TaskList.Failure, .emptyTitle) }
    XCTAssertEqual(list.revision, 0)
  }

  func testRemoveByID() throws {
    var list = TaskList()
    let first = try list.add("One")
    let second = try list.add("Two")
    try list.remove(id: first.id)
    XCTAssertEqual(list.items, [second])
    XCTAssertThrowsError(try list.remove(id: first.id)) { XCTAssertEqual($0 as? TaskList.Failure, .notFound(first.id)) }
  }

  func testIDsAreNotReused() throws {
    var list = TaskList()
    let first = try list.add("One")
    try list.remove(id: first.id)
    XCTAssertNotEqual(try list.add("Two").id, first.id)
  }
}
