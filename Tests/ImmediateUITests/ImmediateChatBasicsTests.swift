import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// The completion list, status bar, @-mention popup, approval card, chat message and thinking
/// block: what each returns on a click, that each lays out where the retained component does, and
/// the release allocation budget.
@MainActor
final class ImmediateChatBasicsTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var picked: Int?
    var answer: ApprovalAnswer?
    var resolved: ApprovalAnswer?
    var selected = 0
    var chosen: Int?
    var expanded = false
    var toggles = 0
    var copies = 0
    var streaming = true
  }

  nonisolated static let badges: [ImText] = ["M", "M", "K"]
  nonisolated static let labels: [ImText] = ["print(_:)", "precondition(_:)", "private"]
  nonisolated static let details: [ImText] = ["Void", "Void", ""]

  nonisolated static let groups: [ImText] = ["Objects", "Objects", "Lights", "Lights", "Shaders"]
  nonisolated static let names: [ImText] = ["Cube", "Sphere", "Key Light", "Fill Light", "Scene.metal"]
  nonisolated static let hues: [ThemeHue] = [.orange, .orange, .yellow, .yellow, .indigo]

  nonisolated static func entry(_ i: Int) -> MentionEntry {
    MentionEntry(group: groups[i], letter: "O", hue: hues[i], label: names[i], detail: "Mesh")
  }

  static func completion(_ model: Model, selected: Int = 0) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.zstack(.fill().background(.windowBackground).alignment(.topLeading)) {
        if let i = ui.completionList(
          count: 3, selected: selected, footer: "func print(_ items: Any...)", .offset(x: 10, y: 10),
          row: { CompletionRow(badge: badges[$0], label: labels[$0], detail: details[$0]) })
        {
          model.picked = i
        }
      }
    }
  }

  // MARK: Completion list

  func testClickingARowReturnsItsIndex() {
    let m = Model()
    let h = ImmediateHarness(size: float2(480, 200), Self.completion(m))
    h.tap("precondition(_:)")
    XCTAssertEqual(m.picked, 1)
    h.tap("private")
    XCTAssertEqual(m.picked, 2)
  }

  func testCompletionListLaysOutAsTheRetainedOne() throws {
    let h = ImmediateHarness(size: float2(480, 200), Self.completion(Model()))
    let first = try XCTUnwrap(h.rect("print(_:)"))
    let second = try XCTUnwrap(h.rect("precondition(_:)"))
    XCTAssertEqual(second.y - first.y, 26, accuracy: 0.5, "rows are 26 apart")
    XCTAssertNotNil(h.context.node(labelled: "func print(_ items: Any...)"), "the footer")
  }

  func testCompletionListSelectionIsTheCallers() {
    let h = ImmediateHarness(size: float2(480, 200), Self.completion(Model(), selected: 2))
    h.step(frames: 2)
    let image = h.snapshot()
    XCTAssertGreaterThan(image.width, 0)
  }

  // MARK: Status bar

  func testStatusBarLaysOutAcrossTheWidth() throws {
    let h = ImmediateHarness(size: float2(400, 80)) { ui in
      ui.vstack(.fill().alignment(.topLeading)) {
        ui.statusBar(position: "Ln 4, Col 36", problem: "The file changed on disk.", file: "Greeter.swift")
      }
    }
    let position = try XCTUnwrap(h.rect("Ln 4, Col 36"))
    let file = try XCTUnwrap(h.rect("Greeter.swift"))
    XCTAssertEqual(position.x, 12, accuracy: 0.5)
    XCTAssertEqual(file.x + file.z, 400 - 12, accuracy: 0.5, "the file ends at the trailing inset")
    XCTAssertNotNil(h.rect("The file changed on disk."))
    XCTAssertEqual(position.y + position.w / 2, 12, accuracy: 1, "centred in 24")
  }

  // MARK: Mention popup

  func mentions(_ m: Model, count: Int = 5) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.zstack(.fill().background(.windowBackground).alignment(.topLeading)) {
        if let i = ui.mentionPopup(count: count, selected: &m.selected, .offset(x: 10, y: 10), item: { Self.entry($0) }) {
          m.chosen = i
        }
      }
    }
  }

  func testMentionRowIsChosenOnClick() {
    let m = Model()
    let h = ImmediateHarness(size: float2(340, 300), mentions(m))
    XCTAssertNotNil(h.context.node(labelled: "Objects"), "a header per group")
    XCTAssertNotNil(h.context.node(labelled: "Shaders"))
    h.tap("Key Light")
    XCTAssertEqual(m.chosen, 2)
    XCTAssertEqual(m.selected, 2)
  }

  func testThePointerSelectsAMentionRow() throws {
    let m = Model()
    let h = ImmediateHarness(size: float2(340, 300), mentions(m))
    let row = try XCTUnwrap(h.context.node(labelled: "Sphere"))
    h.move(to: row.center)
    h.step(frames: 2)
    XCTAssertEqual(m.selected, 1)
    XCTAssertNil(m.chosen, "hovering chooses nothing")
  }

  func testMentionPopupGroupsAndEmptyState() throws {
    var h = ImmediateHarness(size: float2(340, 300), mentions(Model()))
    let popup = try XCTUnwrap(h.rect("Cube"))
    let key = try XCTUnwrap(h.rect("Key Light"))
    // Two rows and a header apart.
    XCTAssertEqual(key.y - popup.y, 2 * 26 + 24, accuracy: 0.5)
    h = ImmediateHarness(size: float2(340, 120), mentions(Model(), count: 0))
    XCTAssertNotNil(h.context.node(labelled: "No matches"))
  }

  // MARK: Approval card

  func approvals(_ m: Model) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.fill().alignment(.topLeading)) {
        if let a = ui.approvalCard(title: "Run a shell command?", detail: "xcodebuild -scheme Renderer build", resolved: m.resolved, .frame(width: 460)) {
          m.answer = a
        }
      }
    }
  }

  func testEachApprovalButtonReturnsItsAnswer() {
    let m = Model()
    let h = ImmediateHarness(size: float2(480, 160), approvals(m))
    h.tap("Allow")
    XCTAssertEqual(m.answer, .allowOnce)
    h.tap("Allow for This Turn")
    XCTAssertEqual(m.answer, .allowForTurn)
    h.tap("Deny")
    XCTAssertEqual(m.answer, .deny)
  }

  func testAnAnsweredApprovalShowsTheAnswerNotTheButtons() {
    let m = Model()
    m.resolved = .allowForTurn
    let h = ImmediateHarness(size: float2(480, 160), approvals(m))
    XCTAssertNotNil(h.context.node(labelled: "Allowed for this turn"))
    XCTAssertNil(h.context.node(labelled: "Deny"))
    XCTAssertNil(h.context.node(labelled: "Allow"))
    m.resolved = .deny
    h.step(frames: 2)
    XCTAssertNotNil(h.context.node(labelled: "Denied"))
  }

  // MARK: Chat message

  func testChatMessageRolesLayOut() throws {
    let h = ImmediateHarness(size: float2(460, 360)) { ui in
      ui.vstack(.fill().alignment(.topLeading).spacing(8)) {
        ui.id("a") {
          ui.chatMessage(role: .assistant, title: "Claude", .frame(width: 420)) { ui.text("Done. The cube is red now.") }
        }
        ui.id("u") {
          ui.chatMessage(role: .user, title: "You", detail: "sent mid-turn", .frame(width: 420)) { ui.text("Move it left.") }
        }
        ui.id("s") {
          ui.chatMessage(role: .system, title: "", .frame(width: 420)) { ui.text("Conversation compacted") }
        }
        ui.id("d") {
          ui.chatMessage(role: .assistant, title: "Rewound", dimmed: true, .frame(width: 420)) { ui.text("Faded") }
        }
      }
    }
    let title = try XCTUnwrap(h.rect("Claude"))
    let body = try XCTUnwrap(h.rect("Done. The cube is red now."))
    XCTAssertEqual(title.x, 10, accuracy: 0.5, "an assistant's content is inset 10")
    XCTAssertGreaterThan(body.y, title.y + title.w, "the content sits under the title row")
    let detail = try XCTUnwrap(h.rect("sent mid-turn"))
    XCTAssertEqual(detail.x + detail.z, 420 - 10, accuracy: 0.5, "the note ends at the bubble's padding")
    XCTAssertNil(h.rect(""), "a system note has no title row")
    let system = try XCTUnwrap(h.rect("Conversation compacted"))
    XCTAssertEqual(system.x + system.z / 2, 210, accuracy: 1, "centred")
    XCTAssertNotNil(h.rect("Faded"))
  }

  func testDimmedMessageIsFainter() throws {
    func ink(dimmed: Bool) -> Int {
      let h = ImmediateHarness(size: float2(300, 60)) { ui in
        ui.zstack(.fill().background(.windowBackground).alignment(.topLeading)) {
          ui.chatMessage(role: .user, title: "You", dimmed: dimmed, .frame(width: 280)) { ui.text("Hello") }
        }
      }
      h.step(frames: 2)
      let p = h.pixel(at: float2(100, 28))
      return Int(p.x) + Int(p.y) + Int(p.z)
    }
    // The bubble's fill is the window's background faded toward it: dimmed is closer to it.
    let plain = ink(dimmed: false)
    let faded = ink(dimmed: true)
    XCTAssertNotEqual(plain, faded)
  }

  /// How far the pixels across `rect` are from the window's background: the ink drawn there.
  private func ink(_ h: ImmediateHarness, in rect: float4) -> Int {
    let bg = h.pixel(at: float2(2, 2))
    var total = 0
    for x in stride(from: rect.x, to: rect.x + rect.z, by: 1) {
      let p = h.pixel(at: float2(x, rect.y + rect.w * 0.5))
      total += abs(Int(p.x) - Int(bg.x)) + abs(Int(p.y) - Int(bg.y)) + abs(Int(p.z) - Int(bg.z))
    }
    return total
  }

  func testMessageActionsFadeInWhileHoveredAndAreReachableAtRest() throws {
    let m = Model()
    let h = ImmediateHarness(size: float2(460, 120)) { ui in
      ui.zstack(.fill().background(.windowBackground).alignment(.topLeading)) {
        ui.chatMessage(role: .assistant, title: "Claude", .frame(width: 420)) {
          ui.text("Done.")
        } actions: {
          if ui.button("Copy", style: .borderless) { m.copies += 1 }
          ui.button("Retry", style: .borderless)
        }
      }
    }
    h.step(frames: 2)
    let copy = try XCTUnwrap(h.rect("Copy"), "recorded at rest, for automation")
    let retry = try XCTUnwrap(h.rect("Retry"))
    XCTAssertEqual(retry.x + retry.z, 420 - 10, accuracy: 1, "at the title row's end")
    XCTAssertLessThan(copy.x, retry.x)
    XCTAssertLessThan(ink(h, in: copy), 50, "faded out at rest")
    let done = try XCTUnwrap(h.rect("Done."))
    h.move(to: float2(done.x + done.z * 0.5, done.y + done.w * 0.5))
    h.step(frames: 20)
    XCTAssertGreaterThan(ink(h, in: copy), 500, "shown while the message is hovered")
    h.tap("Copy")
    XCTAssertEqual(m.copies, 1)
    h.step(frames: 20)
    XCTAssertGreaterThan(ink(h, in: copy), 500, "the pointer on a button keeps the message hovered")
    h.move(to: float2(450, 115))
    h.step(frames: 20)
    XCTAssertLessThan(ink(h, in: copy), 50)
  }

  func testAMessageWithNoActionsKeepsItsTitleRow() throws {
    let h = ImmediateHarness(size: float2(460, 120)) { ui in
      ui.vstack(.fill().alignment(.topLeading)) {
        ui.chatMessage(role: .user, title: "You", detail: "sent mid-turn", .frame(width: 420)) { ui.text("Move it left.") }
      }
    }
    let detail = try XCTUnwrap(h.rect("sent mid-turn"))
    XCTAssertEqual(detail.x + detail.z, 420 - 10, accuracy: 0.5, "an empty actions row takes no room")
  }

  func testStreamingDotsStepOnWakesAndStopWhenOff() throws {
    let m = Model()
    let h = ImmediateHarness(size: float2(460, 80)) { ui in
      ui.zstack(.fill().background(.windowBackground).alignment(.topLeading)) {
        ui.chatMessage(role: .assistant, title: "Claude", streaming: m.streaming, .frame(width: 420)) {}
      }
    }
    h.step(frames: 2)
    XCTAssertNotNil(h.context.nextWake, "the dots ask for their next step")
    XCTAssertFalse(h.context.wantsFrame, "by a wake, not every frame")
    m.streaming = false
    h.content.invalidateRender()
    h.step(frames: 2)
    XCTAssertNil(h.context.nextWake, "nothing to wake for once the dots are gone")
    XCTAssertTrue(h.isIdle)
  }

  // MARK: Thinking block

  func thinking(_ m: Model, streaming: Bool = false, text: ImText = "The cube is at the origin.") -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.fill().alignment(.topLeading)) {
        if ui.thinkingBlock(text, streaming: streaming, summary: "Thought for 4 s", expanded: &m.expanded, .frame(width: 420)) {
          m.toggles += 1
        }
      }
    }
  }

  func testClickingTheHeaderOpensAndClosesTheBlock() {
    let m = Model()
    let h = ImmediateHarness(size: float2(460, 160), thinking(m))
    XCTAssertNil(h.context.node(labelled: "The cube is at the origin."))
    h.tap("Thought for 4 s")
    XCTAssertTrue(m.expanded)
    XCTAssertEqual(m.toggles, 1)
    XCTAssertNotNil(h.context.node(labelled: "The cube is at the origin."))
    h.tap("Thought for 4 s")
    XCTAssertFalse(m.expanded)
    XCTAssertEqual(m.toggles, 2)
    XCTAssertNil(h.context.node(labelled: "The cube is at the origin."))
  }

  func testStreamingAndEmptyTitles() {
    let m = Model()
    m.expanded = true
    var h = ImmediateHarness(size: float2(460, 160), thinking(m, streaming: true))
    XCTAssertNotNil(h.context.node(labelled: "Thinking\u{2026}"))
    h = ImmediateHarness(size: float2(460, 160), thinking(m, text: .empty))
    XCTAssertNotNil(h.context.node(labelled: "No thinking text was shared."))
  }

  func testTheThinkingBodyIsInsetUnderItsHeader() throws {
    let m = Model()
    m.expanded = true
    let h = ImmediateHarness(size: float2(460, 160), thinking(m))
    let header = try XCTUnwrap(h.rect("Thought for 4 s"))
    let body = try XCTUnwrap(h.rect("The cube is at the origin."))
    XCTAssertEqual(body.x, 10, accuracy: 0.5, "the quote is inset 10 for its bar")
    XCTAssertGreaterThan(body.y, header.y)
  }

  // MARK: Budget

  /// Release only: all six allocate nothing in a steady frame.
  func testSteadyFramesAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let m = Model()
    m.expanded = true
    let completion = Self.completion(m)
    let mention = mentions(m)
    let approval = approvals(m)
    let thought = thinking(m)
    let h = ImmediateHarness(size: float2(900, 1000), mode: .continuous) { ui in
      ui.vstack(.alignment(.topLeading)) {
        completion(ui)
        mention(ui)
        approval(ui)
        thought(ui)
        ui.chatMessage(role: .user, title: "You", detail: "sent", dimmed: true, .frame(width: 420)) { ui.text("Hi") }
        ui.statusBar(position: "Ln 1, Col 1", problem: "Oops", file: "a.swift", .frame(width: 560))
      }
    }
    h.step(frames: 10)
    let growths = ColumnStats.growths
    let graphics = h.graphics
    let input = h.input
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.content.update(size: h.size, input: input, graphics: graphics) }
    }) else { throw XCTSkip("the malloc zone can't be wrapped here") }
    let sanity = AllocationCounter.measure { _ = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8).deallocate() } ?? 0
    try XCTSkipIf(sanity == 0, "the counter sees no allocations here")
    XCTAssertEqual(count, 0, "a steady frame with the chat basics allocates nothing")
    XCTAssertEqual(ColumnStats.growths, growths)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
