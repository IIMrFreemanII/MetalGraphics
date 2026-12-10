import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The header by pointer, against a profiling server in this process: the Target menu and what it
/// lists, attaching from it, Record and Stop, and the elapsed time inside Stop.
final class ProfilerHeaderPointerTests: ProfilerWindowTestCase {
  override func setUp() {
    super.setUp()
    // Record by pointer records with the sheet's sampler choice: off, so this process's threads
    // are not sampled.
    session.launchSampler = false
  }

  override func tearDown() {
    session.launchSampler = true
    super.tearDown()
  }

  func testTheTargetMenuWithNothingRunning() throws {
    let menu = try openTargetMenu()
    for item in ["No running targets", "Attach…", "Launch…", "Open Capture…", "Save Capture…", "Open Baseline…"] {
      XCTAssertTrue(menu.shows(item), "\(item) in \(menu.shownTexts)")
    }
    try menuItem("Attach…", in: menu).tap()
    app.settle()
    XCTAssertTrue(session.attachSheetOpen)
  }

  /// A running build is listed by name and pid; picking it attaches.
  func testARunningBuildIsListedAndPickingItAttaches() throws {
    try ProfilerServer.start(app: "MenuTest", directory: discovery)
    let item = "MenuTest · pid \(getpid())"
    let menu = try openTargetMenu()
    XCTAssertTrue(menu.shows(item), "\(menu.shownTexts)")
    XCTAssertFalse(menu.shows("No running targets"))
    try menuItem(item, in: menu).tap()
    XCTAssertTrue(waitFor(3) { self.session.status == .attached }, "\(session.status)")
    XCTAssertEqual(session.target?.app, "MenuTest")
    app.settle()
    XCTAssertTrue(window.shows("MenuTest"), "the chip names it: \(window.shownTexts)")
  }

  /// Record without a target opens the attach sheet; attached, it records, the elapsed time
  /// counts inside Stop, and Stop ends the recording.
  func testRecordAndStopByPointer() throws {
    try window.tap("Record")
    app.settle()
    XCTAssertTrue(session.attachSheetOpen, "nothing to record yet")
    try window.tap("Cancel")
    app.settle()

    try ProfilerServer.start(app: "RecordTest", directory: discovery)
    try session.attach(try XCTUnwrap(session.targets().first))
    app.settle()
    try window.tap("Record")
    XCTAssertTrue(waitFor(3) { self.session.status == .recording }, "\(session.status)")
    app.settle()
    XCTAssertTrue(window.shows("Stop"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("0:00"), "the elapsed time starts at zero: \(window.shownTexts)")
    // The elapsed time is the wall clock's: a second later it reads 0:01.
    XCTAssertTrue(waitFor(2.5) {
      self.session.changed()
      return self.window.shows("0:01")
    }, "\(window.shownTexts)")

    try window.tap("Stop")
    XCTAssertTrue(waitFor(3) { self.session.status == .attached }, "\(session.status)")
    app.settle()
    XCTAssertTrue(window.shows("Record"))
    XCTAssertFalse(window.shows("0:01"), "the elapsed time goes with Stop")
  }
}
