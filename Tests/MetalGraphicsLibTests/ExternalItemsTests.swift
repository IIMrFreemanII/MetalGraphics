@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

// Files and images from outside the app: dropped on a `.dropDestination(for: ExternalItem.self)`,
// pasted into a `TextEditor` (`onPasteItems`), and the editor's `contentHeight`. Driven with the
// harness's `dropExternal`, `dragExternal`, `endExternalDrag` and `paste`.

@MainActor
final class ExternalItemsTests: XCTestCase {
  private let file = ExternalItem.file(URL(fileURLWithPath: "/tmp/a.txt"))
  private let image = ExternalItem.image(Data([0x89, 0x50, 0x4E, 0x47]))

  final class Log {
    var drops: [(items: [ExternalItem], location: float2)] = []
    var targeted: [Bool] = []
    var chipDrops = 0
  }

  private struct Chip {}

  /// A 100 x 100 destination for external items at the top left of the window.
  private func zone(_ log: Log) -> UIElement {
    Rectangle(float4(0.8, 0.8, 0.8, 1)).frame(width: 100, height: 100)
      .dropDestination(for: ExternalItem.self) { items, location in
        log.drops.append((items, location))
        return true
      } isTargeted: { log.targeted.append($0) }
  }

  func testADestinationReceivesTheDroppedItemsAndWhereTheyLanded() {
    let log = Log()
    let h = UIHarness { self.zone(log) }
    let target = h.first(DropDestinationBase.self)!

    h.dropExternal([self.file, self.image], at: target.position + float2(30, 40))

    XCTAssertEqual(log.drops.count, 1)
    XCTAssertEqual(log.drops.first?.items, [self.file, self.image])
    XCTAssertEqual(log.drops.first?.location, float2(30, 40))
    XCTAssertEqual(log.targeted, [true, false])
    XCTAssertFalse(h.context.isDragging)
  }

  func testTargetingFollowsTheExternalDrag() {
    let log = Log()
    let h = UIHarness { HStack(spacing: 20) { self.zone(log); Rectangle(.red).frame(width: 40, height: 40) } }
    let target = h.first(DropDestinationBase.self)!

    h.dragExternal([self.file], to: target.position + float2(10, 10))
    XCTAssertTrue(target.isTargetedNow)
    XCTAssertTrue(h.context.isDragging)
    h.dragExternal([self.file], to: float2(200, 200))
    XCTAssertFalse(target.isTargetedNow)
    h.dragExternal([self.file], to: target.position + float2(50, 50))
    XCTAssertTrue(target.isTargetedNow)
    h.endExternalDrag()
    XCTAssertFalse(target.isTargetedNow)
    XCTAssertFalse(h.context.isDragging)
    XCTAssertEqual(log.targeted, [true, false, true, false])
    XCTAssertTrue(log.drops.isEmpty)
  }

  func testADestinationForAnotherTypeIgnoresExternalDrops() {
    var chips = 0
    var targeted: [Bool] = []
    let h = UIHarness {
      Rectangle(float4(0.5, 0.5, 0.5, 1)).frame(width: 100, height: 100)
        .dropDestination(for: Chip.self) { _, _ in chips += 1; return true } isTargeted: { targeted.append($0) }
    }
    h.dropExternal([self.file], at: float2(50, 50))
    XCTAssertEqual(chips, 0)
    XCTAssertTrue(targeted.isEmpty)
  }

  func testAnExternalDragCancelsAnInAppOneAndWinsUntilItEnds() {
    let log = Log()
    let h = UIHarness {
      HStack(spacing: 40) {
        Rectangle(.red).frame(width: 40, height: 40).draggable(ExternalItem.file(URL(fileURLWithPath: "/x")))
        self.zone(log)
      }
    }
    let source = h.first(DraggableElement.self)!
    let target = h.first(DropDestinationBase.self)!
    h.mouseDown(at: source.hitPosition + float2(5, 5))
    h.mouseDrag(to: source.hitPosition + float2(20, 20))
    XCTAssertTrue(h.context.isDragging)

    h.dragExternal([self.image], to: target.position + float2(10, 10))
    h.mouseDrag(to: target.position + float2(20, 20))
    h.mouseUp(at: target.position + float2(20, 20))
    XCTAssertTrue(log.drops.isEmpty, "The in-app drag was cancelled; its release drops nothing")
    XCTAssertTrue(h.context.isDragging, "The external drag goes on")
    h.endExternalDrag()
    XCTAssertFalse(h.context.isDragging)
  }

  func testPasteItemsReachTheFocusedEditorAndTextStillInserts() {
    var received: [[ExternalItem]] = []
    let editor = TextEditor(document: TextDocument("ab")).onPasteItems { items in
      received.append(items)
      return true
    }
    let h = UIHarness { editor }
    h.paste([self.image])
    XCTAssertTrue(received.isEmpty, "Not focused: nothing takes the items")

    h.click(at: float2(40, 20))
    h.paste([self.file, self.image])
    XCTAssertEqual(received, [[self.file, self.image]])
    XCTAssertEqual(editor.document.string, "ab")

    h.press(.end, modifiers: [])
    h.input.keyPresses.append(KeyPress(key: "v", characters: "v", modifiers: .command, phase: .down, keyCode: nil, pasteboard: "!"))
    h.step()
    XCTAssertEqual(received.count, 1, "A paste with text is a key, not items")
    XCTAssertTrue(editor.document.string.contains("!"))
  }

  func testAHandlerReturningFalseOrNoneTakesNothing() {
    let editor = TextEditor(document: TextDocument("ab"))
    let h = UIHarness { editor }
    h.click(at: float2(40, 20))
    h.paste([self.file])
    var asked = 0
    editor.onPasteItems = { _ in asked += 1; return false }
    h.paste([self.file])
    XCTAssertEqual(asked, 1)
    XCTAssertEqual(editor.document.string, "ab")
  }

  func testContentHeightGrowsWithLinesAndReportsOncePerChange() {
    var heights: [Float] = []
    let editor = TextEditor(document: TextDocument("one")).onContentHeightChange { heights.append($0) }
    let h = UIHarness(size: float2(320, 240)) { editor }
    let initial = editor.contentHeight
    XCTAssertGreaterThan(initial, 0)
    XCTAssertEqual(heights, [initial])

    h.step(frames: 5)
    XCTAssertEqual(heights.count, 1, "Idle frames report nothing")

    h.click(at: float2(40, 20))
    h.press(.return)
    h.step()
    XCTAssertGreaterThan(editor.contentHeight, initial)
    XCTAssertEqual(heights.count, 2)
    h.press(.return)
    h.step()
    XCTAssertEqual(heights.count, 3)
    XCTAssertEqual(heights.last, editor.contentHeight)
    XCTAssertEqual(heights, heights.sorted())

    // Typing within a line changes no height.
    h.type("x")
    h.step()
    XCTAssertEqual(heights.count, 3)
  }

  func testContentHeightCountsSoftWrappedLines() {
    let long = String(repeating: "word ", count: 40)
    let wide = TextEditor(document: TextDocument(long)).lineWrapping(.soft)
    _ = UIHarness(size: float2(600, 240)) { wide }
    let narrow = TextEditor(document: TextDocument(long)).lineWrapping(.soft)
    _ = UIHarness(size: float2(120, 240)) { narrow }
    XCTAssertGreaterThan(narrow.contentHeight, wide.contentHeight * 2)
  }

  func testAHandlerSetAfterLayoutIsToldTheCurrentHeight() {
    let editor = TextEditor(document: TextDocument("one\ntwo"))
    let h = UIHarness { editor }
    var heights: [Float] = []
    editor.setOnContentHeightChange({ heights.append($0) }, h.context)
    h.step()
    XCTAssertEqual(heights, [editor.contentHeight])
  }
}
