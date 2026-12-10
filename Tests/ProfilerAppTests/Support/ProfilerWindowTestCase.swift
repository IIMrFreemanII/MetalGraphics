import Foundation
import ImageIO
import MetalGraphicsAutomation
import ProfilerModel
import ProfilerRuntime
import UniformTypeIdentifiers
import XCTest

import ImmediateBridge
@testable import MetalGraphicsLib
@testable import Profiler

/// The Profiler's window run in memory, for tests that drive it by pointer: its real scene, an
/// empty discovery folder, the default dock layout, and helpers for the immediate widgets (the
/// frame strip, the timeline tracks), recordings from a server in this process and goldens.
@MainActor
class ProfilerWindowTestCase: XCTestCase {
  var app: HeadlessApp!
  var window: HeadlessWindow!
  /// Where profiling builds are looked for: empty, unless a test starts a server in it. Short,
  /// as socket paths are limited to about a hundred bytes.
  var discovery: URL!
  var session: ProfilerSession { ProfilerSession.shared }

  override func setUp() {
    super.setUp()
    ProfilerSession.shared.reset()
    // The attach sheet's choices are the user's and survive reset(): start from the defaults.
    ProfilerSession.shared.launchApp = Launcher.apps[0]
    ProfilerSession.shared.launchConfiguration = "debug"
    ProfilerSession.shared.launchSampler = true
    discovery = URL(fileURLWithPath: "/tmp/mgt-\(UInt32.random(in: 0..<UInt32.max))", isDirectory: true)
    try? FileManager.default.createDirectory(at: discovery, withIntermediateDirectories: true)
    ProfilerSession.shared.discoveryDirectory = discovery
    ProfilerDock.space.resetLayout()
    app = HeadlessApp(scenes: [ProfilerApp.scene])
    app.manageDocking(ProfilerDock.space)
    window = app.launch()
    let headless = app!
    AutomationHost.settleForTesting = { _ = headless.settle(maxFrames: 120) }
    app.settle()
  }

  override func tearDown() {
    // Emitters still running would send their frames into the next test's recording.
    for thread in emitters { thread.cancel() }
    let deadline = Date().addingTimeInterval(5)
    while emitters.contains(where: { !$0.isFinished }), Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    emitters.removeAll()
    ProfilerSession.shared.detach()
    ProfilerServer.stop()
    AutomationHost.settleForTesting = nil
    app.close()
    app = nil
    ProfilerSession.shared.reset()
    try? FileManager.default.removeItem(at: discovery)
    ProfilerDock.space.resetLayout()
    super.tearDown()
  }

  // MARK: Commands and state

  @discardableResult
  func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let result = try await XCTUnwrap(ProfilerApp.automationCommands[name], name)(arguments)
    app.settle()
    return result
  }

  var inspect: AutomationValue { ProfilerAutomation.inspect() }

  // MARK: Immediate widgets

  /// The immediate widget labelled `label` (the `Frames` strip, a timeline track by its thread's
  /// name, `GPU`…), in window points: not the text of the same name heading its row.
  func item(_ label: String) -> AutomationItem? {
    window.all(ImmediateRegion.self).filter(\.mounted).lazy.flatMap { $0.automationItems() }
      .first { $0.label == label && $0.visible && $0.type != "Text" }
  }

  func itemLabels() -> [String] {
    window.all(ImmediateRegion.self).filter(\.mounted).flatMap { $0.automationItems() }.compactMap(\.label)
  }

  /// The strip's bars start 40 points in, 7 apart: the middle of column `column`'s bar.
  func stripPoint(column: Int) throws -> float2 {
    let r = try XCTUnwrap(item("Frames"), "the frame strip").bounds
    return float2(r.x + 40 + Float(column) * 7 + 3, r.y + r.w - 6)
  }

  /// How many bars the strip has room for.
  func stripColumns() throws -> Int {
    let r = try XCTUnwrap(item("Frames")).bounds
    return max(Int((r.z - 40) / 7), 0)
  }

  /// The x of `ms` on a timeline track's bounds, for the session's visible window.
  func x(ofMilliseconds ms: Double, in bounds: float4) -> Float {
    let start = session.visibleStart, end = session.visibleEnd
    return bounds.x + Float((ms - start) / (end - start)) * bounds.z
  }

  /// The control whose `.help` is `text`.
  func helped(_ text: String) throws -> ElementRef {
    let help = try XCTUnwrap(window.all(HelpElement.self).first { $0.text == text && $0.mounted }, text)
    return ElementRef(element: help, window: window)
  }

  /// Opens the target chip's menu by pointer: the window it is shown in (its own, or over the
  /// Profiler's).
  func openTargetMenu(file: StaticString = #filePath, line: UInt = #line) throws -> HeadlessWindow {
    try helped("Target").tap()
    app.settle()
    let shown = app.presentation(over: window) ?? window!
    XCTAssertTrue(shown.shows("Open Capture…"), "the Target menu: \(shown.shownTexts)", file: file, line: line)
    return shown
  }

  /// The item titled `title` of an open menu in `shown`: not a text of the same name under it.
  func menuItem(_ title: String, in shown: HeadlessWindow) throws -> ElementRef {
    let inMenu = shown.find(text: title).first { ref in
      var e: UIElement? = ref.element
      while let current = e {
        if current is MenuItem { return true }
        e = current.parent
      }
      return false
    }
    return try XCTUnwrap(inMenu, "menu item \(title)")
  }

  /// Picks `item` from the Target menu.
  func chooseFromTargetMenu(_ item: String) throws {
    let menu = try openTargetMenu()
    try menuItem(item, in: menu).tap()
    app.settle()
  }

  // MARK: Recording in this process

  /// Starts a profiling server in this process for `app`, attaches the shared session and
  /// records (no sampler, no allocation hook), waiting for the recording's hello.
  func startRecording(app name: String = "WindowTest") throws {
    try ProfilerServer.start(app: name, directory: discovery)
    try session.attach(try XCTUnwrap(session.targets().first { $0.app == name }, "the server is listed"))
    try session.record(sampler: false, allocations: false)
    XCTAssertTrue(waitFor(3) { self.session.withLock { !self.session.capture.sessions.isEmpty } }, "the recording started")
  }

  /// A thread that emits `count` drawn frames, each holding an `update` zone that holds a
  /// `layout` one, `interval` seconds apart.
  @discardableResult
  func emitFrames(_ count: Int, interval: TimeInterval = 0.002, thread name: String = "Fake window") -> Thread {
    let thread = Thread {
      let recorder = ProfilerRecorder.shared
      _ = recorder.registerCurrentThread(name: name, sampled: false)
      for _ in 0..<count where !Thread.current.isCancelled {
        recorder.emit(.frameBegin, nameID: 0, value: 1)
        recorder.emit(.zoneBegin, "update")
        recorder.emit(.zoneBegin, "layout")
        Thread.sleep(forTimeInterval: interval / 2)
        recorder.emit(.zoneEnd, "layout")
        recorder.emit(.zoneEnd, "update")
        recorder.emit(.frameEnd, nameID: 0, value: 1, flags: ProfilerFrameFlags.drawn.rawValue)
        Thread.sleep(forTimeInterval: interval / 2)
      }
    }
    thread.start()
    emitters.append(thread)
    return thread
  }

  /// The emitters started, stopped at the end of the test.
  private var emitters: [Thread] = []

  /// Runs the main run loop (and the app's frames) until `condition` holds, at most `seconds`.
  func waitFor(_ seconds: Double, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      app.settle()
    }
    return condition()
  }

  var frameCount: Int { session.withLock { session.capture.frames.count } }

  // MARK: Goldens

  /// Compares `image` with `__Snapshots__/<folder>/<name>.png` next to the calling file
  /// (`RECORD_SNAPSHOTS=1` records it), allowing 0.2 % of pixels to differ by more than 8.
  func assertGolden(
    _ image: CGImage, named name: String, folder: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let golden = URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
      .appendingPathComponent("__Snapshots__/\(folder)/\(name).png")
    let record = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "1"
    guard !record, let source = CGImageSourceCreateWithURL(golden as CFURL, nil),
      let expected = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
      try? FileManager.default.createDirectory(at: golden.deletingLastPathComponent(), withIntermediateDirectories: true)
      Self.write(image, to: golden)
      XCTFail("Recorded \(golden.path). Look at it, then run again.", file: file, line: line)
      return
    }
    guard expected.width == image.width, expected.height == image.height else {
      XCTFail("\(name): size \(image.width)x\(image.height), golden is \(expected.width)x\(expected.height)", file: file, line: line)
      return
    }
    let a = Self.rgba(expected), b = Self.rgba(image)
    var differing = 0
    for i in stride(from: 0, to: a.count, by: 4) {
      for c in 0..<3 where abs(Int(a[i + c]) - Int(b[i + c])) > 8 {
        differing += 1
        break
      }
    }
    let fraction = Double(differing) / Double(image.width * image.height)
    if fraction > 0.002 {
      let actual = FileManager.default.temporaryDirectory.appendingPathComponent("\(folder)-\(name)-actual.png")
      Self.write(image, to: actual)
      XCTFail(String(format: "%@: %.2f%% of pixels differ. Actual: %@", name, fraction * 100, actual.path), file: file, line: line)
    }
  }

  static func write(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
  }

  static func rgba(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(
      data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
  }
}

extension AutomationValue {
  /// A number as an Int, for comparing counts and indices.
  var int: Int? { self.number.map { Int($0) } }
  var double: Double? { self.number }
}
