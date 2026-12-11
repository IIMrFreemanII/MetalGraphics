import MetalGraphicsLib
import MetalGraphicsTesting
import XCTest
@testable import __APP__

/// The app's real scene in a `HeadlessApp`: what a user does, by label, with a fake clock.
@MainActor
final class EndToEndTests: XCTestCase {
  private var app: HeadlessApp!

  override func setUp() {
    super.setUp()
    AppModel.shared.reset()
    self.app = HeadlessApp(scenes: [__APP__App.scene])
    self.app.launch()
  }

  override func tearDown() {
    self.app.close()
    self.app = nil
    super.tearDown()
  }

  private var main: HeadlessWindow { self.app.window("main")! }

  func testAddingAndDeletingATask() throws {
    try self.main.type("Buy milk", into: "New task")
    try self.main.tap("Add")
    XCTAssertTrue(self.main.shows("Buy milk"))
    XCTAssertTrue(self.main.shows("1 tasks"))
    try self.main.tap("Delete", in: "Buy milk")
    XCTAssertFalse(self.main.shows("Buy milk"))
    XCTAssertEqual(AppModel.shared.list.items, [])
  }

  func testTheWindowGoesIdle() {
    XCTAssertNotNil(self.app.settle())
  }

  func testLooksInLightAndDark() throws {
    try AppActions.add("Buy milk")
    try AppActions.add("Write the plan")
    self.app.settle()
    assertSnapshot(self.main.snapshot(), named: "tasks-light", testCase: self)
    self.main.context.setTheme(.dark)
    self.app.settle()
    assertSnapshot(self.main.snapshot(), named: "tasks-dark", testCase: self)
  }
}
