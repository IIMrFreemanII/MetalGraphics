import XCTest
import ProfilerRuntime
@testable import ProfilerModel

final class SyntheticCaptureTests: XCTestCase {
  func testSameSeedSameBytesAndOtherSeedsDiffer() {
    XCTAssertEqual(SyntheticCapture.data(seed: 1), SyntheticCapture.data(seed: 1))
    XCTAssertNotEqual(SyntheticCapture.data(seed: 1), SyntheticCapture.data(seed: 2))
  }

  func testShape() {
    let c = SyntheticCapture.make()
    XCTAssertEqual(c.app, "Editor")
    XCTAssertEqual(c.sessions.count, 1)
    XCTAssertTrue(c.isEnded)
    XCTAssertEqual(c.frames.count, 240)
    XCTAssertEqual(c.frames.filter(\.drawn).count, 238)
    XCTAssertEqual(c.frames.filter(\.waking).count, 2)
    XCTAssertEqual(c.threads.map(\.name).sorted(), ["Main thread", "Window Editor"])
    XCTAssertEqual(c.windows[1], "Editor")
    XCTAssertEqual(c.trees.count, 1)
    XCTAssertEqual(c.trees[0].nodes.count, 12)
    XCTAssertEqual(Set(c.counters.keys), ["shapes", "dirtyCells", "malloc.count", "malloc.bytes"])
    XCTAssertEqual(c.gpuPasses.count, 238 * 3)
    XCTAssertEqual(c.marks.count, 1)
    XCTAssertEqual(c.dropped, 0)
    let ends = c.frames.map(\.end)
    XCTAssertEqual(ends, ends.sorted())
    let ids = Set(c.trees[0].nodes.map(\.id))
    XCTAssertTrue([101, 102, 103, 104].allSatisfy { ids.contains($0) })
  }

  func testZoneNamesAndNesting() {
    let c = SyntheticCapture.make()
    let window = c.threads.first { $0.name == "Window Editor" }!
    let names = Set(window.zones.name.map { c.name($0) })
    XCTAssertEqual(names, [
      "update", "hitTest", "animations", "layout", "DockArea.layout", "TextEditor.layout", "EditorLayout.shape",
      "render", "paintOrder", "glass", "gridMapping", "gridBuffers", "upload", "encode", "gpuWait",
    ])
    XCTAssertTrue(window.zones.end.allSatisfy { $0 != .max })
    let shape = (0..<window.zones.count).first { c.name(window.zones.name[$0]) == "EditorLayout.shape" }!
    XCTAssertEqual(window.zones.depth[shape], 3)
    XCTAssertEqual(c.name(window.zones.name[Int(window.zones.parent[shape])]), "TextEditor.layout")
  }

  func testSamplesUseKnownAddresses() {
    let c = SyntheticCapture.make()
    let window = c.threads.first { $0.name == "Window Editor" }!
    XCTAssertGreaterThan(window.samples.count, 1900)
    let symbols = SyntheticCapture.symbols
    XCTAssertTrue(window.samples.addresses.allSatisfy { !symbols.symbol($0).hasPrefix("0x") })
  }

  func testFramesAreAbout8msApartAndFitTheirPeriod() {
    let c = SyntheticCapture.make()
    for (a, b) in zip(c.frames, c.frames.dropFirst()) {
      XCTAssertLessThan(a.end, b.start)
    }
    XCTAssertEqual(c.milliseconds(from: c.frames[0].start, to: c.frames[1].start), 8.3333, accuracy: 0.01)
  }

  func testFewerFramesStillDecode() {
    let c = SyntheticCapture.make(frames: 5, seed: 3)
    XCTAssertEqual(c.frames.count, 5)
    XCTAssertTrue(c.isEnded)
  }
}
