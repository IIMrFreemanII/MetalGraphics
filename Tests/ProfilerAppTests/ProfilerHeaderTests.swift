import Foundation
import ImageIO
import MetalGraphicsAutomation
import ProfilerModel
import ProfilerRuntime
import UniformTypeIdentifiers
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The header (the Profiler board's Header section): the target chip and its state, Record, the
/// Follow chip, the numbers and their popover, the icon buttons, and what a narrow window drops.
@MainActor
final class ProfilerHeaderTests: XCTestCase {
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private var discovery: URL!

  override func setUp() {
    super.setUp()
    ProfilerSession.shared.reset()
    discovery = URL(fileURLWithPath: "/tmp/mgh-\(UInt32.random(in: 0..<UInt32.max))", isDirectory: true)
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
    AutomationHost.settleForTesting = nil
    app.close()
    app = nil
    ProfilerSession.shared.reset()
    try? FileManager.default.removeItem(at: discovery)
    ProfilerDock.space.resetLayout()
    super.tearDown()
  }

  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let result = try await XCTUnwrap(ProfilerApp.automationCommands[name], name)(arguments)
    app.settle()
    return result
  }

  private var header: AutomationValue { ProfilerAutomation.inspect()["header"] }
  private var row: TitleRow { window.first(TitleRow.self)! }

  private func chip() throws -> ToggleChip { try XCTUnwrap(window.first(ToggleChip.self)) }

  /// The control whose `.help` is `text`: how the icon buttons and the status group are named.
  private func helped(_ text: String) throws -> ElementRef {
    let help = try XCTUnwrap(window.all(HelpElement.self).first { $0.text == text && $0.mounted }, text)
    return ElementRef(element: help, window: window)
  }

  private func button(_ help: String) throws -> Button {
    let ref = try helped(help)
    func isInside(_ e: UIElement) -> Bool {
      var p: UIElement? = e
      while let q = p {
        if q === ref.element { return true }
        p = q.parent
      }
      return false
    }
    return try XCTUnwrap(window.all(Button.self).first { isInside($0) }, help)
  }

  func testWithNothingAttachedTheHeaderSaysSo() throws {
    XCTAssertTrue(window.shows("No target"))
    XCTAssertTrue(window.shows("Not attached"))
    XCTAssertTrue(window.shows("Record"))
    XCTAssertTrue(window.shows("Follow"))
    XCTAssertTrue(try chip().isDisabled, "Follow does nothing until recording")
    XCTAssertTrue(try button("Save Capture…").isDisabled)
    XCTAssertFalse(try button("Compare with Baseline…").isDisabled)
    XCTAssertEqual(header["live"], .null)
    XCTAssertEqual(header["summaryOf"], .null)
    XCTAssertFalse(window.find(text: "Frame time").contains { $0.isShown })
    XCTAssertFalse(window.shows("0 dropped"), "the status line is gone")
  }

  func testACaptureShowsItsSummaryAndTheSparkline() async throws {
    _ = try await run("profiler.synthetic")
    let h = header
    XCTAssertEqual(h["summaryOf"], "capture")
    let text = try XCTUnwrap(h["live"]["text"].string)
    XCTAssertTrue(text.hasSuffix(" · 240 frames"), text)
    XCTAssertTrue(text.contains(" · p95 "), text)
    XCTAssertGreaterThan(h["live"]["sparkPoints"].number ?? 0, 10)
    XCTAssertLessThanOrEqual(h["live"]["sparkPoints"].number ?? 999, Double(HeaderStats.sparkPoints))
    let stats = try XCTUnwrap(ProfilerSession.shared.headerStats())
    XCTAssertTrue(window.shows(stats.meanText), "\(window.shownTexts)")
    XCTAssertTrue(window.shows(stats.restText(short: false)))
    XCTAssertTrue(window.shows(stats.secondText), "\(window.shownTexts)")
    XCTAssertEqual(window.all(ChartPlot.self).first { $0.title == "Frame time" }?.mounted, true)
    XCTAssertFalse(try button("Save Capture…").isDisabled)
    XCTAssertTrue(window.shows("Synthetic"), "the chip names the capture: \(window.shownTexts)")
  }

  func testASelectedRangeIsWhatTheNumbersSummarise() async throws {
    _ = try await run("profiler.synthetic")
    _ = try await run("profiler.selectFrames", ["from": 80, "to": 119])
    XCTAssertEqual(header["summaryOf"], "range")
    XCTAssertEqual(header["live"]["frames"].number, 40)
    XCTAssertTrue(window.shownTexts.contains { $0.hasPrefix("Range #80–#119 of 240") }, "\(window.shownTexts)")
  }

  func testTheStatusGroupOpensTheDetails() async throws {
    _ = try await run("profiler.synthetic")
    try helped("Status").tap()
    app.settle()
    XCTAssertTrue(ProfilerSession.shared.statusDetailsOpen)
    XCTAssertTrue(window.shows("Frame time · whole capture"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Connection"))
    XCTAssertTrue(window.shows("Reveal in Finder"))
    let details = try await run("profiler.statusDetails")
    XCTAssertEqual(details["open"], true)
    let titles = details["sections"].array?.compactMap { $0["title"].string } ?? []
    XCTAssertEqual(titles, ["Target", "Connection", "Frame time · whole capture", "Capture"])
    let closed = try await run("profiler.statusDetails", ["open": false])
    XCTAssertEqual(closed["open"], false)
    XCTAssertFalse(window.shows("Reveal in Finder"))
  }

  /// Recording an app that drew nothing in the last second reads "Idle", not zeros.
  func testARecordingThatDrawsNothingReadsIdle() {
    let idle = HeaderStats(
      source: .live, meanMs: 0, p95Ms: 0, fps: 0, frames: 0, total: 120, notDrawn: 0, bytes: 2_000_000, dropped: 0, seconds: 4,
      range: nil, spark: [])
    XCTAssertTrue(idle.isIdle)
    XCTAssertEqual(idle.meanText + idle.restText(short: false), "Idle · 0 fps")
    XCTAssertEqual(idle.secondText, "120 frames · 2.0 MB")
    var drawing = idle
    drawing.fps = 118
    drawing.meanMs = 8.34
    drawing.p95Ms = 11.2
    XCTAssertEqual(drawing.meanText + drawing.restText(short: false), "8.3 ms · p95 11.2 · 118 fps")
    XCTAssertEqual(drawing.meanText + drawing.restText(short: true), "8.3 ms · 118 fps")
    XCTAssertEqual(HeaderStats.clock(42), "0:42")
    XCTAssertEqual(HeaderStats.clock(3727), "1:02:07")
  }

  func testTheDetailsNeedFrames() async throws {
    do {
      _ = try await run("profiler.statusDetails", ["open": true])
      XCTFail("opened with no frames")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "no_frames")
    }
  }

  func testANoticeReplacesTheChipsStateLine() async throws {
    _ = try await run("profiler.synthetic")
    ProfilerSession.shared.setNotice("Could not open trace.mgtrace")
    app.settle()
    XCTAssertTrue(window.shows("▲ Could not open trace.mgtrace"), "\(window.shownTexts)")
    XCTAssertEqual(header["notice"], "Could not open trace.mgtrace")
    let details = try await run("profiler.statusDetails")
    XCTAssertEqual(details["notice"], "Could not open trace.mgtrace")
  }

  /// The parts drop in the board's order as the window narrows, and the actions always stay inside.
  func testNarrowWindowsDropPartsInOrder() async throws {
    _ = try await run("profiler.synthetic")
    let stats = try XCTUnwrap(ProfilerSession.shared.headerStats())
    let plot = try XCTUnwrap(window.all(ChartPlot.self).first { $0.title == "Frame time" })
    func spark() -> Bool { HeadlessQuery.isShown(plot, in: window) }
    XCTAssertTrue(spark())
    for (width, sparkShown, secondShown, short) in [(880, false, true, false), (760, false, false, false), (640, false, false, true), (1240, true, true, false)] {
      window.resize(to: SIMD2(Float(width), 700))
      app.settle()
      XCTAssertEqual(spark(), sparkShown, "sparkline at \(width)")
      XCTAssertEqual(window.shows(stats.secondText), secondShown, "second line at \(width)")
      XCTAssertEqual(window.shows(stats.restText(short: true)), short, "short numbers at \(width): \(window.shownTexts)")
      for label in ["Compare with Baseline…", "Save Capture…", "Record", "Follow"] {
        let element = label.hasSuffix("…") ? try helped(label).element : try window.control(labelled: label).element
        let frame = try XCTUnwrap(HeadlessQuery.bounds(of: element), label)
        XCTAssertLessThanOrEqual(frame.max.x, Float(width) + 0.5, "\(label) inside at \(width)")
      }
    }
  }

  func testCompareOpensTheCompareTabWithABaseline() async throws {
    _ = try await run("profiler.synthetic")
    _ = try await run("profiler.synthetic", ["baseline": true])
    try helped("Compare with Baseline…").tap()
    app.settle()
    XCTAssertEqual(ProfilerSession.shared.bottomTab, .compare)
  }

  /// Recording from a profiling server in this process: the chip says so, the elapsed time sits in
  /// Stop, the numbers are the last second's, and the Follow chip turns following off by pointer.
  func testWhileRecordingFollowIsAChipAndTheNumbersAreLive() throws {
    try ProfilerServer.start(app: "HeaderTest", directory: discovery)
    defer { ProfilerServer.stop() }
    let session = ProfilerSession.shared
    try session.attach(try XCTUnwrap(session.targets().first))
    try session.record(sampler: false, allocations: false)
    let emitter = Thread {
      let recorder = ProfilerRecorder.shared
      _ = recorder.registerCurrentThread(name: "Fake window", sampled: false)
      for _ in 0..<40 {
        recorder.emit(.frameBegin, nameID: 0, value: 1)
        recorder.emit(.zoneBegin, "update")
        Thread.sleep(forTimeInterval: 0.002)
        recorder.emit(.zoneEnd, "update")
        recorder.emit(.frameEnd, nameID: 0, value: 1, flags: ProfilerFrameFlags.drawn.rawValue)
        Thread.sleep(forTimeInterval: 0.004)
      }
    }
    emitter.start()
    let deadline = Date().addingTimeInterval(5)
    while session.withLock({ session.capture.frames.count < 10 }), Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    // Past the numbers' quarter-second throttle, so they show what arrived.
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    session.changed()
    app.settle()
    XCTAssertTrue(window.shows("Stop"))
    XCTAssertTrue(window.shows("0:00") || window.shows("0:01"), "\(window.shownTexts)")
    XCTAssertTrue(window.shownTexts.contains { $0.hasPrefix("Recording · pid ") }, "\(window.shownTexts)")
    XCTAssertEqual(header["summaryOf"], "live")
    XCTAssertTrue(header["live"]["text"].string?.hasSuffix(" fps") == true, "\(header)")
    XCTAssertFalse(try chip().isDisabled)
    XCTAssertTrue(session.follow)
    try window.tap("Follow")
    app.settle()
    XCTAssertFalse(session.follow)
    XCTAssertFalse(try chip().isOn)
    try window.tap("Follow")
    app.settle()
    XCTAssertTrue(session.follow)
    try session.stop()
    session.detach()
    app.settle()
    XCTAssertTrue(try chip().isDisabled)
  }

  func testTheHeaderInLightAndDark() async throws {
    _ = try await run("profiler.synthetic", ["seed": 7])
    for (theme, name) in [(Theme.light, "light"), (Theme.dark, "dark")] {
      window.context.setTheme(theme)
      app.settle()
      let image = window.snapshot(of: HeadlessRect(origin: .zero, size: SIMD2(window.size.x, TitleRow.height)))
      assertGolden(image, named: "header-\(name)")
    }
  }

  // MARK: Goldens

  private func assertGolden(_ image: CGImage, named name: String, file: StaticString = #filePath, line: UInt = #line) {
    let golden = URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
      .appendingPathComponent("__Snapshots__/ProfilerHeaderTests/\(name).png")
    let record = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "1"
    guard !record, let source = CGImageSourceCreateWithURL(golden as CFURL, nil),
          let expected = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      try? FileManager.default.createDirectory(at: golden.deletingLastPathComponent(), withIntermediateDirectories: true)
      if let destination = CGImageDestinationCreateWithURL(golden as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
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
      let actual = FileManager.default.temporaryDirectory.appendingPathComponent("ProfilerHeader-\(name)-actual.png")
      if let destination = CGImageDestinationCreateWithURL(actual as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
      XCTFail(String(format: "%@: %.2f%% of pixels differ. Actual: %@", name, fraction * 100, actual.path), file: file, line: line)
    }
  }

  private static func rgba(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(
      data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
  }
}
