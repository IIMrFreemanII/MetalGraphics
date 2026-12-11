import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// The chat group's chips and cards (`referenceChip`, `toolCallCard`, `planChecklist`,
/// `chatComposer`): goldens in light and dark, what a click returns, and the release allocation
/// budget.
@MainActor
final class ImmediateChatCardTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var chip: ImmediateContext.ReferenceChipEvent?
    var expanded = false
    var toggles = 0
    var action: ImmediateContext.ChatComposerAction?
    var running = false
    var canSend = true
    var targeted = false
  }

  // MARK: Screens

  static func chips(_ model: Model) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.padding(12).spacing(8).alignment(.topLeading)) {
        ui.hstack(.spacing(8)) {
          if let event = ui.referenceChip(letter: "O", hue: .orange, label: "Cube", removable: true) { model.chip = event }
          _ = ui.referenceChip(letter: "L", hue: .yellow, label: "Key Light")
          _ = ui.referenceChip(letter: "S", hue: .indigo, label: "Scene.metal:40-80")
        }
        ui.hstack(.spacing(8)) {
          _ = ui.referenceChip(letter: "O", hue: .gray, label: "Old Sphere", state: .deleted(note: "Deleted in this turn"))
          _ = ui.referenceChip(letter: "O", hue: .orange, label: "Box", state: .renamed(previous: "Cube"), removable: true)
        }
      }
    }
  }

  static func card(_ model: Model, status: ImmediateContext.ToolCallStatus = .succeeded) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.padding(12).spacing(8).alignment(.topLeading).frame(width: 480)) {
        if ui.toolCallCard(
          name: "update_objects", summary: "Cube \u{2192} red", status: status, duration: 0.4, expanded: &model.expanded,
          arguments: "{\n  \"id\": \"cube\"\n}", result: "1 object updated", hasFooter: true,
          footer: { _ = ui.referenceChip(letter: "O", hue: .orange, label: "Cube") })
        { model.toggles += 1 }
      }
    }
  }

  static func plan(done: Int) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.padding(12).alignment(.topLeading).frame(width: 380)) {
        ui.planChecklist(title: "Plan", count: 3) { i in
          let text: ImText = i == 0 ? "Read Scene.metal" : (i == 1 ? "Add the shadow pass" : "Run the tests")
          return (text, i < done ? .completed : (i == done ? .inProgress : .pending))
        }
      }
    }
  }

  static func composer(_ model: Model) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.padding(12).alignment(.topLeading).frame(width: 540)) {
        if let action = ui.chatComposer(
          "Message", editorHeight: 40, running: model.running, canSend: model.canSend, targeted: model.targeted,
          notice: model.targeted ? "Drop to attach" : nil, hasAttachments: true,
          editor: { ui.text("Make the cube red") },
          attachments: { _ = ui.referenceChip(letter: "O", hue: .orange, label: "Cube") },
          accessories: { ui.pressable("Claude Sonnet") { ui.text("Claude Sonnet", lineLimit: 1) } })
        { model.action = action }
      }
    }
  }

  // MARK: Goldens

  func testGoldens() {
    for theme in [Theme.light, Theme.dark] {
      let tag = theme.appearance == .dark ? "dark" : "light"
      var h = ImmediateHarness(size: float2(460, 80), theme: theme, Self.chips(Model()))
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "chips-\(tag)", testCase: self)
      let open = Model()
      open.expanded = true
      h = ImmediateHarness(size: float2(500, 220), theme: theme, Self.card(open))
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "toolcall-\(tag)", testCase: self)
      h = ImmediateHarness(size: float2(400, 150), theme: theme, Self.plan(done: 1))
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "plan-\(tag)", testCase: self)
      let running = Model()
      running.running = true
      running.targeted = true
      h = ImmediateHarness(size: float2(560, 190), theme: theme, Self.composer(running))
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "composer-\(tag)", testCase: self)
    }
  }

  // MARK: Behaviour

  func testChipTapAndRemove() {
    let model = Model()
    let h = ImmediateHarness(size: float2(460, 80), Self.chips(model))
    h.tap("Cube")
    XCTAssertEqual(model.chip, .tapped)
    model.chip = nil
    h.tap("Remove Cube")
    XCTAssertEqual(model.chip, .removed)
  }

  func testChipsShowTheirNoteOnHoverLabel() {
    let h = ImmediateHarness(size: float2(460, 80), Self.chips(Model()))
    XCTAssertNotNil(h.context.node(labelled: "Deleted in this turn"))
    XCTAssertNotNil(h.context.node(labelled: "Was \u{201C}Cube\u{201D}"))
    XCTAssertNil(h.context.node(labelled: "Remove Key Light"), "only a removable chip has a \u{2715}")
  }

  func testToolCardExpandsOnAHeaderTap() {
    let model = Model()
    let h = ImmediateHarness(size: float2(500, 220), Self.card(model))
    XCTAssertNil(h.context.node(labelled: "Arguments"))
    h.tap("update_objects")
    h.step(frames: 2)
    XCTAssertTrue(model.expanded)
    XCTAssertEqual(model.toggles, 1)
    XCTAssertNotNil(h.context.node(labelled: "Arguments"))
    XCTAssertNotNil(h.context.node(labelled: "Result"))
    XCTAssertNotNil(h.context.node(labelled: "1 object updated"))
    h.tap("update_objects")
    h.step(frames: 2)
    XCTAssertFalse(model.expanded)
    XCTAssertNil(h.context.node(labelled: "Arguments"))
  }

  func testPlanCountsTheCompletedSteps() {
    let h = ImmediateHarness(size: float2(400, 150), Self.plan(done: 2))
    XCTAssertNotNil(h.context.node(labelled: "2 of 3"))
    XCTAssertNotNil(h.context.node(labelled: "Add the shadow pass"))
  }

  func testComposerSendAndStop() {
    let model = Model()
    let h = ImmediateHarness(size: float2(560, 190), Self.composer(model))
    XCTAssertNil(h.context.node(labelled: "Stop"), "Stop shows only while running")
    h.tap("Send")
    XCTAssertEqual(model.action, .send)
    model.action = nil
    model.running = true
    h.step(frames: 2)
    h.tap("Stop")
    XCTAssertEqual(model.action, .stop)
    model.action = nil
    h.tap("Send")
    XCTAssertEqual(model.action, .send, "while running Send still works")
  }

  func testSendIsDisabledWhenItCannotSend() {
    let model = Model()
    model.canSend = false
    let h = ImmediateHarness(size: float2(560, 190), Self.composer(model))
    h.tap("Send")
    XCTAssertNil(model.action)
    model.canSend = true
    h.step(frames: 2)
    h.tap("Send")
    XCTAssertEqual(model.action, .send)
  }

  // MARK: Budget

  /// Release only: a steady frame with every component, open and running, allocates nothing.
  func testSteadyFramesAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let model = Model()
    model.expanded = true
    model.running = true
    model.targeted = true
    let chips = Self.chips(model), card = Self.card(model), plan = Self.plan(done: 1), composer = Self.composer(model)
    let h = ImmediateHarness(size: float2(600, 700), mode: .continuous) { ui in
      ui.vstack(.alignment(.topLeading)) {
        chips(ui)
        card(ui)
        plan(ui)
        composer(ui)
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
    XCTAssertEqual(count, 0, "a steady frame with the chat cards allocates nothing")
    XCTAssertEqual(ColumnStats.growths, growths)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
