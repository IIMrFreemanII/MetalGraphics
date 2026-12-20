@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import ReactiveUI
import simd
import XCTest
import MetalGraphicsTesting

/// One turn of a test transcript: its id and how tall its row is.
struct TranscriptTurn : Identifiable, Equatable {
  let id: Int
  var height: Float
}

/// A transcript in a body over a `@State` array: appends go through `insertRow`.
@Component
final class TranscriptPage : SingleChildElement {
  @State var turns: [TranscriptTurn] = (0..<30).map { TranscriptTurn(id: $0, height: 40) }

  @UIElementBuilder var body: [UIElement] {
    ChatTranscript("Page", items: self.turns) { turn in
      Rectangle(.fill).frame(height: turn.height)
    }
  }
}

@MainActor
final class ChatTranscriptTests: XCTestCase {
  /// A transcript of `count` turns, each row a rectangle of its turn's height (varied unless
  /// `uniform`), and the rectangles by id.
  private final class Fixture {
    var rows: [Int: Rectangle] = [:]
    var frames: [Int: Frame] = [:]
    let transcript: ChatTranscript<TranscriptTurn>
    let h: UIHarness

    init(count: Int, size: float2 = float2(400, 300), uniform: Bool = false) {
      let turns = (0..<count).map { TranscriptTurn(id: $0, height: uniform ? 50 : Float(30 + ($0 * 37) % 90)) }
      var rows: [Int: Rectangle] = [:]
      var frames: [Int: Frame] = [:]
      let transcript = ChatTranscript(items: turns) { turn in
        let rect = Rectangle(.fill)
        rows[turn.id] = rect
        let frame = rect.frame(height: turn.height)
        frames[turn.id] = frame
        return frame
      }
      self.transcript = transcript
      self.h = UIHarness(size: size) { transcript }
      _ = self.h.settle()
      self.rows = rows
      self.frames = frames
      // Rows made after init are recorded too.
      self.lookup = { id in rows[id] }
      self.frameLookup = { id in frames[id] }
    }

    var lookup: (Int) -> Rectangle? = { _ in nil }
    var frameLookup: (Int) -> Frame? = { _ in nil }

    /// Row `id`'s top, from the transcript's top, in the window.
    func top(_ id: Int) -> Float? {
      guard let row = self.lookup(id), row.mounted else { return nil }
      return row.position.y - self.transcript.scrollView.position.y
    }
  }

  func testItStartsAtTheBottomAndFollowsARowThatGrows() throws {
    let f = Fixture(count: 200)
    let t = f.transcript
    XCTAssertTrue(t.isPinnedToBottom)
    XCTAssertGreaterThan(t.scrollableHeight, 1000)
    XCTAssertEqual(t.offset, t.scrollableHeight, accuracy: 0.5, "at the bottom")
    XCTAssertTrue(t.builtRows.contains(199))
    // The last row grows, as a streaming reply does.
    let last = try XCTUnwrap(f.frameLookup(199))
    for height in stride(from: Float(100), through: 600, by: 100) {
      last.setHeight(height, f.h.context)
      XCTAssertNotNil(f.h.settle())
      XCTAssertEqual(t.offset, t.scrollableHeight, accuracy: 0.5, "still at the bottom at \(height)")
    }
    let bottom = try XCTUnwrap(f.top(199)) + 600
    XCTAssertEqual(bottom + ChatTranscriptMetrics.contentInset, 300, accuracy: 0.5, "the last row's end is in view")
    XCTAssertTrue(f.h.all(Button.self).isEmpty, "no Jump to latest while pinned")
  }

  func testScrollingUpUnpinsShowsJumpToLatestAndItsClickPinsAgain() throws {
    let f = Fixture(count: 200)
    let t = f.transcript
    f.h.scroll(by: float2(0, 400), at: float2(200, 150))
    XCTAssertNotNil(f.h.settle())
    XCTAssertFalse(t.isPinnedToBottom)
    let jump = try XCTUnwrap(f.h.all(Text.self).first { $0.text == ChatTranscriptMetrics.jumpTitle })
    let offset = t.offset
    // A turn appended while scrolled up leaves the view where it is.
    t.insertRow(TranscriptTurn(id: 1000, height: 80), at: t.rowCount, f.h.context)
    XCTAssertNotNil(f.h.settle())
    XCTAssertEqual(t.offset, offset, accuracy: 0.5)
    f.h.click(at: jump.position + jump.size * 0.5)
    XCTAssertNotNil(f.h.settle())
    XCTAssertTrue(t.isPinnedToBottom)
    XCTAssertEqual(t.offset, t.scrollableHeight, accuracy: 0.5)
    XCTAssertNil(f.h.all(Text.self).first { $0.text == ChatTranscriptMetrics.jumpTitle && $0.mounted })
    // Scrolling back to the bottom by hand pins it too.
    f.h.scroll(by: float2(0, 200), at: float2(200, 150))
    XCTAssertFalse(t.isPinnedToBottom)
    f.h.scroll(by: float2(0, -400), at: float2(200, 150))
    XCTAssertTrue(t.isPinnedToBottom)
  }

  func testTheVisibleRowStaysStillWhenRowsAboveItGrow() throws {
    let f = Fixture(count: 200, uniform: true)
    let t = f.transcript
    t.scrollToRow(at: 100, anchor: .top, f.h.context)
    XCTAssertNotNil(f.h.settle())
    let first = try XCTUnwrap(t.firstVisibleRow)
    XCTAssertEqual(first.index, 100)
    let before = try XCTUnwrap(f.top(100))
    // A row above it, built in the overscan, grows by 120.
    let above = try XCTUnwrap(f.frameLookup(98))
    XCTAssertTrue(above.mounted)
    above.setHeight(170, f.h.context)
    XCTAssertNotNil(f.h.settle())
    XCTAssertEqual(try XCTUnwrap(f.top(100)), before, accuracy: 0.5, "the row in view did not move")
    // Rows inserted above it, the same.
    t.insertRow(TranscriptTurn(id: 5000, height: 50), at: 0, f.h.context)
    t.insertRow(TranscriptTurn(id: 5001, height: 50), at: 0, f.h.context)
    XCTAssertNotNil(f.h.settle())
    XCTAssertEqual(try XCTUnwrap(f.top(100)), before, accuracy: 0.5)
    // Turned off, the content moves with what grew, and with the estimate of every unbuilt row
    // above, which the new length moves too.
    t.keepsVisibleRowStill = false
    t.scroll(by: 1, f.h.context)
    XCTAssertNotNil(f.h.settle())
    let still = try XCTUnwrap(f.top(100))
    try XCTUnwrap(f.frameLookup(98)).setHeight(270, f.h.context)
    XCTAssertNotNil(f.h.settle())
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(f.top(100)) - still, 100)
  }

  func testScrollToReachesARowNotBuiltYet() throws {
    let f = Fixture(count: 2000)
    let t = f.transcript
    XCTAssertFalse(t.builtRows.contains(500))
    XCTAssertTrue(t.scrollTo(id: 500, anchor: .top, f.h.context))
    XCTAssertNotNil(f.h.settle())
    XCTAssertTrue(t.builtRows.contains(500))
    XCTAssertEqual(try XCTUnwrap(f.top(500)), ChatTranscriptMetrics.contentInset * 0, accuracy: 1, "its top at the view's top")
    XCTAssertFalse(t.isPinnedToBottom)
    XCTAssertEqual(t.firstVisibleRow?.index, 500)
    XCTAssertTrue(t.scrollTo(id: 1200, anchor: .center, f.h.context))
    XCTAssertNotNil(f.h.settle())
    let top = try XCTUnwrap(f.top(1200))
    let height = Float(30 + (1200 * 37) % 90)
    XCTAssertEqual(top + height * 0.5, 150, accuracy: 1, "centred")
    XCTAssertFalse(t.scrollTo(id: 99_999, f.h.context))
  }

  func testSentToTheTopBeforeItsFirstLayoutItShowsJumpToLatest() throws {
    let turns = (0..<40).map { TranscriptTurn(id: $0, height: 50) }
    let transcript = ChatTranscript(items: turns) { turn in Rectangle(.fill).frame(height: turn.height) }
    let mount = TranscriptMountProbe(transcript) { context in transcript.scrollToRow(at: 0, context) }
    let h = UIHarness(size: float2(400, 300)) { mount }
    XCTAssertNotNil(h.settle())
    XCTAssertFalse(transcript.isPinnedToBottom)
    XCTAssertEqual(transcript.firstVisibleRow?.index, 0)
    XCTAssertNotNil(h.all(Text.self).first { $0.text == ChatTranscriptMetrics.jumpTitle && $0.mounted })
  }

  func testAtRestItDrawsNothingAndOnlyBuildsNearTheView() {
    let f = Fixture(count: 2000)
    XCTAssertLessThan(f.transcript.builtRows.count, 40)
    let renders = f.h.renders
    f.h.step(frames: 30)
    XCTAssertEqual(f.h.renders, renders)
  }

  func testABodysStateArrayAppendsThroughInsertRow() throws {
    let page = TranscriptPage()
    let h = UIHarness(size: float2(400, 300)) { page }
    let t = try XCTUnwrap(h.first(ChatTranscript<TranscriptTurn>.self))
    XCTAssertEqual(t.rowCount, 30)
    XCTAssertEqual(t.label, "Page")
    page.turns.append(TranscriptTurn(id: 30, height: 200))
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(t.rowCount, 31)
    XCTAssertEqual(t.offset, t.scrollableHeight, accuracy: 0.5, "pinned: the new turn is in view")
    XCTAssertTrue(t.builtRows.contains(30))
  }

  func testTheRegistryFindsItByLabel() {
    let f = Fixture(count: 10)
    XCTAssertTrue(AnyChatTranscript.registry.labels.contains("Transcript"))
    XCTAssertEqual(f.transcript.rowIDString(at: 3), "3")
  }

  func testGolden() {
    let turns = (0..<12).map { TranscriptTurn(id: $0, height: 0) }
    let transcript = ChatTranscript(items: turns) { turn in
      ChatMessage(role: turn.id % 2 == 0 ? .user : .assistant, title: turn.id % 2 == 0 ? "You" : "Claude") {
        Text(turn.id % 2 == 0 ? "Question \(turn.id / 2 + 1)?" : "Answer \(turn.id / 2 + 1), at some length so it wraps onto a second line.")
      }
    }
    let h = UIHarness(size: float2(360, 320)) { transcript }
    XCTAssertNotNil(h.settle())
    h.scroll(by: float2(0, 300), at: float2(180, 160))
    XCTAssertNotNil(h.settle())
    assertSnapshot(h.snapshot(), named: "transcript-scrolled-up-light", testCase: self)
    h.context.setTheme(.dark)
    defer { h.context.setTheme(.light) }
    XCTAssertNotNil(h.settle())
    assertSnapshot(h.snapshot(), named: "transcript-scrolled-up-dark", testCase: self)
  }
}

/// Runs `setup` when mounted, before the first layout: as a story does.
final class TranscriptMountProbe : SingleChildElement {
  private let setup: (UIContext) -> Void
  init(_ element: UIElement, setup: @escaping (UIContext) -> Void) {
    self.setup = setup
    super.init()
    self.child = element
  }
  override func onMount(_ context: UIContext) { self.setup(context) }
}
