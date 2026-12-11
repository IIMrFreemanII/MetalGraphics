import AppKit
import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// Files from the window: the real buttons and menu items, with the open and save panels and
/// the Finder answered by the test. Damaged and foreign files, saving while recording, Reveal in
/// Finder, and Compare asking for a baseline.
final class ProfilerFilesTests: ProfilerWindowTestCase {
  private var opened: [NSOpenPanel] = []
  private var saved: [NSSavePanel] = []
  private var revealed: [URL] = []
  private var answerOpen: URL?
  private var answerSave: URL?
  private var files: [URL] = []

  override func setUp() {
    super.setUp()
    ProfilerFiles.chooseToOpen = { [unowned self] panel, done in
      self.opened.append(panel)
      done(self.answerOpen)
    }
    ProfilerFiles.chooseToSave = { [unowned self] panel, done in
      self.saved.append(panel)
      done(self.answerSave)
    }
    ProfilerFiles.reveal = { [unowned self] url in self.revealed.append(url) }
  }

  override func tearDown() {
    ProfilerFiles.chooseToOpen = { panel, done in AutomationFileDialogs.begin(panel) { done($0?.first) } }
    ProfilerFiles.chooseToSave = { panel, done in AutomationFileDialogs.begin(panel) { done($0) } }
    ProfilerFiles.reveal = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    for file in files { try? FileManager.default.removeItem(at: file) }
    super.tearDown()
  }

  /// A path named `name` in a folder of its own.
  private func file(_ name: String) -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("profiler-files-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    files.append(folder)
    return folder.appendingPathComponent(name)
  }

  /// A synthetic capture saved to a file of its own.
  private func savedCapture(frames: Int = 60, seed: UInt64 = 1, name: String = "capture.mgtrace") throws -> URL {
    let url = file(name)
    try SyntheticCapture.make(frames: frames, seed: seed).save(to: url)
    return url
  }

  private var noticeShown: Bool { window.shownTexts.contains { $0.hasPrefix("▲") } }

  func testOpenCaptureFromTheEmptyState() throws {
    answerOpen = try savedCapture(name: "Demo run.mgtrace")
    try window.tap("Open Capture…")
    XCTAssertTrue(waitFor(3) { self.opened.count == 1 }, "the open panel opens")
    XCTAssertEqual(frameCount, 60)
    XCTAssertEqual(session.captureURL, answerOpen)
    XCTAssertEqual(session.captureName, "Demo run.mgtrace")
    XCTAssertNil(session.notice)
    XCTAssertFalse(window.shows("Open Capture…"), "the empty state is gone")
  }

  func testACancelledPanelChangesNothing() async throws {
    try await run("profiler.synthetic")
    answerOpen = nil
    try chooseFromTargetMenu("Open Capture…")
    XCTAssertTrue(waitFor(3) { self.opened.count == 1 }, "the open panel opens")
    XCTAssertEqual(session.captureName, "Synthetic")
    XCTAssertEqual(frameCount, 240)
  }

  /// A file cut short opens with the frames it still holds, and no notice.
  func testADamagedCaptureOpensWhatItHolds() throws {
    let whole = try savedCapture(frames: 120)
    let bytes = try Data(contentsOf: whole)
    let cut = file("cut.mgtrace")
    try bytes.prefix(bytes.count * 2 / 3).write(to: cut)
    answerOpen = cut
    try window.tap("Open Capture…")
    XCTAssertTrue(waitFor(3) { self.opened.count == 1 }, "the open panel opens")
    XCTAssertGreaterThan(frameCount, 0)
    XCTAssertLessThan(frameCount, 120)
    XCTAssertNil(session.notice)
    XCTAssertTrue(window.shownTexts.contains { $0.contains("\(frameCount) frames") }, "\(window.shownTexts)")
  }

  /// A file that is not a capture: the capture on screen stays, and the header says why.
  func testAFileThatIsNotACaptureIsANotice() async throws {
    try await run("profiler.synthetic")
    let text = file("notes.mgtrace")
    try Data("not a trace".utf8).write(to: text)
    answerOpen = text
    try chooseFromTargetMenu("Open Capture…")
    XCTAssertTrue(waitFor(3) { self.session.notice != nil }, "a notice")
    XCTAssertEqual(session.captureName, "Synthetic")
    XCTAssertEqual(frameCount, 240)
    XCTAssertTrue(session.notice?.hasPrefix("Could not open \(text.lastPathComponent)") == true, "\(session.notice ?? "nil")")
    XCTAssertTrue(noticeShown, "\(window.shownTexts)")
    // The command says so too.
    do {
      try await run("profiler.open", ["path": .string(text.path)])
      XCTFail("opened a file that is not a capture")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "open_failed")
    }
    // A capture that opens clears the notice.
    answerOpen = try savedCapture()
    try chooseFromTargetMenu("Open Capture…")
    XCTAssertTrue(waitFor(3) { self.session.notice == nil }, "a capture that opens clears the notice")
  }

  /// Compare with no baseline asks for one; once it is open the same button shows the Compare tab.
  func testCompareWithoutABaselineAsksForOne() async throws {
    try await run("profiler.synthetic")
    answerOpen = try savedCapture(seed: 9, name: "before.mgtrace")
    try helped("Compare with Baseline…").tap()
    XCTAssertTrue(waitFor(3) { self.opened.count == 1 }, "the open panel opens")
    XCTAssertNotNil(session.baseline)
    XCTAssertEqual(session.baselineName, "before.mgtrace")
    try helped("Compare with Baseline…").tap()
    app.settle()
    XCTAssertEqual(opened.count, 1, "no second panel")
    XCTAssertEqual(session.bottomTab, .compare)
    let compare = try await run("profiler.compare")
    XCTAssertFalse(compare["rows"].array?.isEmpty ?? true)
  }

  /// Saving while recording writes the frames so far; the recording goes on.
  func testSavingWhileRecordingKeepsRecording() throws {
    try startRecording(app: "SaveWhile")
    emitFrames(10)
    XCTAssertTrue(waitFor(3) { self.frameCount >= 10 })
    answerSave = file("while.mgtrace")
    try helped("Save Capture…").tap()
    // The panel opens from a posted task: under a loaded parallel test run that took over 3 s.
    XCTAssertTrue(waitFor(10) { self.saved.count == 1 }, "the save panel opens")
    XCTAssertEqual(saved.first?.nameFieldStringValue, "SaveWhile.mgtrace")
    let written = try Capture.load(try XCTUnwrap(answerSave))
    XCTAssertGreaterThanOrEqual(written.frames.count, 10)
    XCTAssertEqual(session.status, .recording)
    let before = frameCount
    emitFrames(10)
    XCTAssertTrue(waitFor(3) { self.frameCount >= before + 10 }, "frames still arrive")
  }

  /// A save that fails is a notice; the capture is untouched.
  func testASaveThatFailsIsANotice() async throws {
    try await run("profiler.synthetic")
    answerSave = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/x.mgtrace")
    try helped("Save Capture…").tap()
    XCTAssertTrue(waitFor(3) { self.saved.count == 1 }, "the save panel opens")
    XCTAssertTrue(session.notice?.hasPrefix("Could not save x.mgtrace") == true, "\(session.notice ?? "nil")")
    XCTAssertEqual(frameCount, 240)
  }

  /// Reveal in Finder, in the details, shows the capture's file; it is disabled with no file.
  func testRevealInFinderShowsTheCaptureFile() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.statusDetails", ["open": true])
    let disabled = try XCTUnwrap(window.all(Button.self).first { $0.title?.text == "Reveal in Finder" && $0.mounted })
    XCTAssertTrue(disabled.isDisabled, "a synthetic capture has no file")
    try await run("profiler.statusDetails", ["open": false])

    let url = try savedCapture()
    try await run("profiler.open", ["path": .string(url.path)])
    try await run("profiler.statusDetails", ["open": true])
    try window.tap("Reveal in Finder")
    XCTAssertTrue(waitFor(3) { !self.revealed.isEmpty })
    XCTAssertEqual(revealed, [url])
  }

  /// The details' Save Capture… saves too, with the capture's name offered.
  func testTheDetailsSaveButtonSaves() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.statusDetails", ["open": true])
    answerSave = file("details.mgtrace")
    let save = try XCTUnwrap(window.all(Button.self).first { $0.title?.text == "Save Capture…" && $0.mounted })
    try ElementRef(element: save, window: window).tap()
    XCTAssertTrue(waitFor(3) { self.saved.count == 1 }, "the save panel opens")
    XCTAssertEqual(saved.first?.nameFieldStringValue, "Synthetic.mgtrace")
    XCTAssertEqual(try Capture.load(try XCTUnwrap(answerSave)).frames.count, 240)
  }
}
