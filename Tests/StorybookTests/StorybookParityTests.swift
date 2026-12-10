import AppGraph
import CoreGraphics
@testable import MetalGraphicsAgent
import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Storybook
import XCTest

/// The parity check's parts that need no second process, then one end-to-end run against a real
/// headless ImmediateStorybook (`STORYBOOK_PARITY_LIVE=1`, after `swift build --product ImmediateStorybook`).
final class StorybookParityTests: StorybookTestCase {
  override func setUp() {
    super.setUp()
    StorybookCanvas.headlessApp = self.app
  }

  override func tearDown() {
    StorybookCanvas.headlessApp = nil
    super.tearDown()
  }

  func testCropRectScalesTheCanvasFrameToThePicture() {
    // A 1600x1000 window captured at 2x, a canvas of 1000x400 at (20, 60).
    let crop = StorybookParity.cropRect(frame: CGRect(x: 20, y: 60, width: 1000, height: 400),
                                        windowSize: CGSize(width: 1600, height: 1000), imageSize: CGSize(width: 3200, height: 2000))
    XCTAssertEqual(crop, CGRect(x: 40, y: 120, width: 2000, height: 800))
    // Kept inside the picture.
    let outside = StorybookParity.cropRect(frame: CGRect(x: 1500, y: 900, width: 400, height: 400),
                                           windowSize: CGSize(width: 1600, height: 1000), imageSize: CGSize(width: 1600, height: 1000))
    XCTAssertEqual(outside, CGRect(x: 1500, y: 900, width: 100, height: 100))
    XCTAssertEqual(StorybookParity.cropRect(frame: CGRect(x: 0, y: 0, width: 1, height: 1), windowSize: .zero,
                                            imageSize: CGSize(width: 10, height: 10)), .zero)
  }

  func testTheImmediateSideIsCroppedToItsStoryWithTheRetainedMargin() {
    let canvas = CGRect(x: 240, y: 69, width: 860, height: 340)
    // The story with 16 points around it, as the retained capture keeps.
    XCTAssertEqual(StorybookParity.storyCrop(canvas: canvas, story: CGRect(x: 600, y: 100, width: 16, height: 16), margin: 16),
                   CGRect(x: 584, y: 84, width: 48, height: 48))
    // Kept inside the canvas.
    XCTAssertEqual(StorybookParity.storyCrop(canvas: canvas, story: CGRect(x: 245, y: 75, width: 100, height: 20), margin: 16),
                   CGRect(x: 240, y: 69, width: 121, height: 42))
    // No story reported (an older ImmediateStorybook): the whole canvas, as before.
    XCTAssertEqual(StorybookParity.storyCrop(canvas: canvas, story: nil, margin: 16), canvas)
  }

  func testCheckItemPassesUnderTheThresholdAndSaysWhy() {
    func item(_ share: Double?, _ regions: Int = 0, sizeDiffers: Bool = false, _ name: String = "light") -> AgentCheckRecord.Item {
      StorybookParity.item(name, share: share, regions: regions, sizeDiffers: sizeDiffers, immediate: (320, 180), retained: (300, 200))
    }
    var result = item(0.4, 1)
    XCTAssertTrue(result.passed)
    XCTAssertEqual(result.title, "light")
    XCTAssertEqual(result.detail, "0.4% of pixels differ in 1 region")
    XCTAssertTrue(item(StorybookParity.maxShare, 0, "dark").passed)
    result = item(4.1, 3, "dark")
    XCTAssertFalse(result.passed)
    XCTAssertEqual(result.detail, "4.1% of pixels differ in 3 regions")
    result = item(nil, sizeDiffers: true)
    XCTAssertFalse(result.passed)
    XCTAssertEqual(result.detail, "size differs: 320×180 (immediate) vs 300×200 (retained)")
  }

  func testExecutableLookupHonoursTheOverrideThenTheFolders() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parity-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    XCTAssertNil(StorybookParity.locate(environment: [:], folders: [folder]))
    let sibling = folder.appendingPathComponent("ImmediateStorybook")
    FileManager.default.createFile(atPath: sibling.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    XCTAssertEqual(StorybookParity.locate(environment: [:], folders: [URL(fileURLWithPath: "/nonexistent"), folder])?.path, sibling.path)
    let other = folder.appendingPathComponent("other")
    FileManager.default.createFile(atPath: other.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    XCTAssertEqual(StorybookParity.locate(environment: ["METALGRAPHICS_IMMEDIATE_STORYBOOK": other.path], folders: [folder])?.path, other.path)
    // An override that is not an executable is not silently replaced by the sibling.
    XCTAssertNil(StorybookParity.locate(environment: ["METALGRAPHICS_IMMEDIATE_STORYBOOK": "/nonexistent"], folders: [folder]))
  }

  func testStaleWhenASourceIsNewerThanTheExecutable() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("parity-\(UUID().uuidString)", isDirectory: true)
    let sources = root.appendingPathComponent("Sources/ImmediateStorybook", isDirectory: true)
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = sources.appendingPathComponent("A.swift")
    try "x".write(to: file, atomically: true, encoding: .utf8)
    let executable = root.appendingPathComponent("ImmediateStorybook")
    try "x".write(to: executable, atomically: true, encoding: .utf8)
    let now = Date()
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-100)], ofItemAtPath: file.path)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: executable.path)
    XCTAssertFalse(StorybookParity.isStale(executable: executable, root: root))
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(100)], ofItemAtPath: file.path)
    XCTAssertTrue(StorybookParity.isStale(executable: executable, root: root))
  }

  func testIdleTimerFiresOnceAfterTheLastTouch() async throws {
    var fired = 0
    let timer = StorybookIdleTimer(timeout: 0.15) { fired += 1 }
    timer.touch()
    try await Task.sleep(nanoseconds: 80_000_000)
    timer.touch()  // restarts the wait
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertEqual(fired, 0)
    XCTAssertTrue(timer.isArmed)
    try await Task.sleep(nanoseconds: 200_000_000)
    XCTAssertEqual(fired, 1)
    XCTAssertFalse(timer.isArmed)
    timer.touch()
    timer.cancel()
    try await Task.sleep(nanoseconds: 250_000_000)
    XCTAssertEqual(fired, 1)
  }

  func testNothingComparedYetSnapshotsAsUncompared() async throws {
    let (snapshot, image) = await StorybookAgent.shared.host.snapshot(.parity("NoSuchComponent"), chat: StorybookAgent.shared.store.selectedChat)
    XCTAssertEqual(snapshot.snapshot["compared"], false)
    XCTAssertNil(image)
  }

  // MARK: - End to end

  /// Launches the built ImmediateStorybook headless and compares Button/Styles, light.
  func testLiveButtonStylesLight() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["STORYBOOK_PARITY_LIVE"] == "1", "set STORYBOOK_PARITY_LIVE=1")
    let parity = StorybookParity.shared
    defer { parity.closeSession() }
    let agent = StorybookAgent.shared
    let call = try XCTUnwrap(StorybookApp.automationCommands["agent.call"])
    let result = try await call(["tool": "parity_compare", "arguments": ["appearance": "light", "story": "Button/Styles"]])
    let text = (result["content"].array ?? []).compactMap { $0["type"].string == "text" ? $0["text"].string : nil }.joined(separator: "\n")
    XCTAssertEqual(result["isError"], false, text)
    XCTAssertEqual(result["touched"].array?.contains("mg://parity/Button"), true)
    let pictures = (result["content"].array ?? []).filter { $0["type"].string == "image" }
    XCTAssertEqual(pictures.count, 2, "both pictures come back")
    // Both cropped to the story: about the same size, not the immediate window's whole canvas.
    let widths = pictures.compactMap { $0["data"].string.flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:))?.representations.first?.pixelsWide }
    XCTAssertEqual(widths.count, 2)
    if widths.count == 2 { XCTAssertLessThan(Double(max(widths[0], widths[1])) / Double(max(1, min(widths[0], widths[1]))), 1.25, "\(widths)") }
    print("PARITY LIVE: \(text)")
    XCTAssertTrue(text.contains("\"share\""), text)
    let last = try XCTUnwrap(parity.results["Button"])
    XCTAssertNotNil(last.shares["light"] ?? nil)
    XCTAssertEqual(self.model.selection.rawValue != "", true)
    // The graph and the snapshot carry it.
    let (snapshot, _) = await agent.host.snapshot(.parity("Button"), chat: agent.store.selectedChat)
    XCTAssertEqual(snapshot.snapshot["compared"], true)
  }
}
