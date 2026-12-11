import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// The options controls take for the Storybook: button styles and roles, a text field's icon and
/// the secure field, the pill picker, a disclosure's binding, list rows, kind badges, a sidebar
/// link's icon. Goldens in light and dark, behaviour, and a steady frame's allocations.
@MainActor
final class ImmediateControlStylesTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var query = ""
    var secret = "hunter2"
    var level = 1
    var open = false
    var toggles = 0
    var clicks = 0
    var chosen: Int? = 3
  }

  // MARK: Screens

  nonisolated static let styles: [ImmediateContext.ButtonStyle] = [.bordered, .borderedProminent, .borderless, .plain]
  nonisolated static let names = ["Bordered", "Prominent", "Borderless", "Plain"]
  nonisolated static let letters: [ImText] = ["M", "P", "V", "C", "S", "E", "Pr", "?"]

  nonisolated static func level(_ i: Int) -> ImText { i == 0 ? "Low" : i == 1 ? "Medium" : "High" }

  nonisolated static func buttons(_ ui: ImmediateContext) {
    ui.vstack(.padding(16).spacing(10).frame(width: 590, alignment: .topLeading)) {
      for i in 0..<4 {
        let style = Self.styles[i]
        ui.id(index: i) {
          ui.hstack(.spacing(10)) {
            _ = ui.button(ImText(Self.names[i]), style: style)
            _ = ui.button(ImText("\(Self.names[i]) Delete"), style: style, role: .destructive)
            _ = ui.button(ImText("\(Self.names[i]) Cancel"), style: style, role: .cancel)
            _ = ui.button(ImText("Off \(i)"), style: style, .disabled())
          }
        }
      }
    }
  }

  nonisolated static func fields(_ model: Model) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.vstack(.padding(16).spacing(10).frame(width: 340, alignment: .topLeading)) {
        ui.textField("Search", text: &model.query, prompt: "Search", icon: .magnifier)
        ui.textField("Typed", text: &model.secret, icon: .document)
        ui.secureField("Password", text: &model.secret, prompt: "Password")
        ui.secureField("Empty password", text: &model.query, prompt: "Password")
        ui.picker("Level", selection: &model.level, count: 3, indicator: false) { Self.level($0) }
        ui.picker("", selection: &model.level, count: 3, indicator: false) { Self.level($0) }
        ui.picker("Arrows", selection: &model.level, count: 3) { Self.level($0) }
        ui.sidebar(.frame(width: 220, height: 80)) {
          _ = ui.sidebarLink("Documents", icon: .document, selected: true)
          _ = ui.sidebarLink("Search", icon: .magnifier, selected: false)
        }
      }
    }
  }

  nonisolated static func rows(_ ui: ImmediateContext) {
    ui.vstack(.padding(16).spacing(4).frame(width: 380, alignment: .topLeading)) {
      _ = ui.listRow("Plain row")
      _ = ui.listRow("Message", subtitle: "Sources/App/main.swift:2:1", detail: "main.swift")
      _ = ui.listRow("Cannot find 'x' in scope", status: .error)
      _ = ui.listRow("Variable never mutated", subtitle: "Sources/App/main.swift:9:5", status: .warning)
      _ = ui.listRow("Note: declared here", status: .note, indent: 14)
      _ = ui.listRow("Selected row", detail: "12", selected: true)
      _ = ui.listRow("Prominent row", subtitle: "A subtitle", detail: "detail", selected: true, prominent: true)
      _ = ui.listRow("Badge row", detail: "struct") { ui.kindBadge("S") }
      _ = ui.listRow("Method row") { ui.kindBadge("M") }
      _ = ui.listRow("Icon row", selected: true, prominent: true) { ui.icon(.document, color: .accentForeground) }
      ui.hstack(.spacing(6)) {
        for i in 0..<8 { ui.kindBadge(Self.letters[i]) }
        ui.kindBadge("X", color: .hue(.teal))
        ui.scrollIndicator(length: 40)
        ui.scrollIndicator(length: 40, vertical: false)
      }
    }
  }

  private func harness(_ theme: Theme, _ size: float2, _ frame: @escaping @Sendable (ImmediateContext) -> Void) -> ImmediateHarness {
    ImmediateHarness(size: size, theme: theme, frame)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }

  // MARK: Goldens

  func testButtonsLight() {
    let h = harness(.light, float2(620, 190), Self.buttons)
    h.step(frames: 5)
    assertSnapshot(h.snapshot(), named: "buttons-light", testCase: self)
  }

  func testButtonsDark() {
    let h = harness(.dark, float2(620, 190), Self.buttons)
    h.step(frames: 5)
    assertSnapshot(h.snapshot(), named: "buttons-dark", testCase: self)
  }

  func testFieldsLight() {
    let h = harness(.light, float2(380, 440), Self.fields(Model()))
    h.step(frames: 5)
    assertSnapshot(h.snapshot(), named: "fields-light", testCase: self)
  }

  func testFieldsDark() {
    let h = harness(.dark, float2(380, 440), Self.fields(Model()))
    h.step(frames: 5)
    assertSnapshot(h.snapshot(), named: "fields-dark", testCase: self)
  }

  func testRowsLight() {
    let h = harness(.light, float2(420, 440), Self.rows)
    h.step(frames: 5)
    assertSnapshot(h.snapshot(), named: "rows-light", testCase: self)
  }

  func testRowsDark() {
    let h = harness(.dark, float2(420, 440), Self.rows)
    h.step(frames: 5)
    assertSnapshot(h.snapshot(), named: "rows-dark", testCase: self)
  }

  // MARK: Behaviour

  func testSecureFieldReportsBulletsAndTypesIntoTheSecret() {
    let model = Model()
    model.secret = ""
    let h = harness(.light, float2(340, 100)) { ui in
      ui.vstack(.padding(16).frame(width: 340, alignment: .topLeading)) {
        ui.secureField("Password", text: &model.secret, prompt: "Password")
      }
    }
    h.tap("Password")
    for character in "abc" {
      h.input.keyPresses = [KeyPress(key: KeyEquivalent(character), characters: String(character), modifiers: [], phase: .down)]
      h.step()
      h.input.keyPresses = []
    }
    h.step()
    XCTAssertEqual(model.secret, "abc")
    let node = h.context.automationNodes().first { $0.label == "Password" }
    XCTAssertEqual(node?.role, .textField)
    XCTAssertEqual(node?.text, "\u{2022}\u{2022}\u{2022}", "automation sees bullets, never the secret")
    // Copy and cut do nothing: the text stays.
    h.input.keyPresses = [KeyPress(key: KeyEquivalent("a"), characters: "a", modifiers: .command, phase: .down)]
    h.step()
    h.input.keyPresses = [KeyPress(key: KeyEquivalent("x"), characters: "x", modifiers: .command, phase: .down)]
    h.step()
    h.input.keyPresses = []
    h.step()
    XCTAssertEqual(model.secret, "abc", "cut does nothing in a secure field")
  }

  func testDisclosureBindingTogglesAndReportsIt() {
    let model = Model()
    let h = harness(.light, float2(300, 140)) { ui in
      ui.vstack(.padding(16).frame(width: 300, alignment: .topLeading)) {
        if ui.disclosure("Advanced", isExpanded: &model.open, content: { ui.text("Inside") }) { model.toggles += 1 }
      }
    }
    func visible() -> Bool { h.context.automationNodes().contains { $0.label == "Inside" } }
    XCTAssertFalse(visible())
    h.tap("Advanced")
    h.step(frames: 3)
    XCTAssertTrue(model.open)
    XCTAssertEqual(model.toggles, 1, "true on the frame it toggled, once")
    XCTAssertTrue(visible())
    h.tap("Advanced")
    h.step(frames: 3)
    XCTAssertFalse(model.open)
    XCTAssertEqual(model.toggles, 2)
    XCTAssertFalse(visible())
    // The caller can open it too.
    model.open = true
    h.step()
    XCTAssertTrue(visible())
  }

  func testEveryButtonStyleStillClicks() {
    let model = Model()
    let styles: [ImmediateContext.ButtonStyle] = [.bordered, .borderedProminent, .borderless, .plain]
    let h = harness(.light, float2(400, 120)) { ui in
      ui.hstack(.padding(16).spacing(8)) {
        for (i, style) in styles.enumerated() {
          ui.id(index: i) {
            if ui.button(ImText("Style \(i)"), style: style, role: i == 1 ? .destructive : nil) { model.clicks += 1 }
          }
        }
      }
    }
    for i in 0..<4 { h.tap("Style \(i)") }
    XCTAssertEqual(model.clicks, 4)
  }

  func testListRowReportsClicksAndIsFoundByLabel() {
    let model = Model()
    let h = harness(.light, float2(300, 120)) { ui in
      ui.vstack(.padding(8).frame(width: 300, alignment: .topLeading)) {
        let row = ui.listRow("Open me", subtitle: "second line", detail: "d", status: .error, selected: model.chosen == 3) { ui.kindBadge("C") }
        if row.clicked { model.clicks += 1 }
        if row.doubleClicked { model.toggles += 1 }
      }
    }
    let node = h.context.automationNodes().first { $0.label == "Open me" }
    XCTAssertEqual(node?.role, .row)
    h.tap("Open me")
    XCTAssertEqual(model.clicks, 1)
  }

  func testKindBadgeColorsByLetter() {
    // The immediate and the String entry points agree.
    for letter in ["M", "P", "V", "C", "S", "E", "c", "Pr", "Z"] {
      var copy = letter
      let fromBytes = copy.withUTF8 { KindBadgeColor.color(forUTF8: $0) }
      XCTAssertEqual(fromBytes, KindBadgeColor.color(forLetter: letter), letter)
    }
  }

  func testIconedFieldStillEditsAndKeepsItsText() {
    let model = Model()
    let h = harness(.light, float2(340, 100)) { ui in
      ui.vstack(.padding(16).frame(width: 340, alignment: .topLeading)) {
        ui.textField("Search", text: &model.query, prompt: "Search", icon: .magnifier)
      }
    }
    h.tap("Search")
    h.input.keyPresses = [KeyPress(key: KeyEquivalent("q"), characters: "q", modifiers: [], phase: .down)]
    h.step()
    h.input.keyPresses = []
    h.step()
    XCTAssertEqual(model.query, "q")
    XCTAssertEqual(h.context.automationNodes().first { $0.label == "Search" }?.text, "q")
  }

  // MARK: Budget

  /// Release only: a steady frame of every option allocates nothing, each screen on its own so a
  /// failure names the culprit.
  func testSteadyFramesOfEveryOptionAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let model = Model()
    model.open = true
    let fields = Self.fields(model)  // made once: building the closure allocates
    let screens: [(String, @Sendable (ImmediateContext) -> Void)] = [
      ("buttons", { ui in Self.buttons(ui) }),
      ("fields", fields),
      ("rows", { ui in Self.rows(ui) }),
      ("disclosure", { ui in _ = ui.disclosure("Open", isExpanded: &model.open) { ui.text("Inside") } }),
      ("combined", { ui in
        ui.vstack(.padding(8).spacing(6).fill()) {
          Self.buttons(ui)
          fields(ui)
          Self.rows(ui)
          _ = ui.disclosure("Open", isExpanded: &model.open) { ui.text("Inside") }
        }
      }),
      ("animatedIcon", { ui in ui.animatedIcon(.chevronRight, active: true, speed: 0.5, tints: GlyphTints(), size: 12) }),
    ]
    for (name, screen) in screens {
      let h = ImmediateHarness(size: float2(620, 900), mode: .continuous, screen)
      h.step(frames: 10)
      let growths = ColumnStats.growths
      let graphics = h.graphics
      let input = h.input
      guard let count = AllocationCounter.measure({
        for _ in 0..<20 { h.content.update(size: h.size, input: input, graphics: graphics) }
      }) else {
        throw XCTSkip("the malloc zone can't be wrapped here")
      }
      let sanity = AllocationCounter.measure { _ = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8).deallocate() } ?? 0
      try XCTSkipIf(sanity == 0, "the counter sees no allocations here")
      XCTAssertEqual(count, 0, "\(name): a steady frame allocates nothing")
      XCTAssertEqual(ColumnStats.growths, growths, "\(name): no column grows")
    }
  }
}
