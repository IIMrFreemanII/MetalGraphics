@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// The design system's smaller components, as the web mirror has them: a labelled `ListRow`,
/// `Tooltip`, `ToggleChip`, `StatusBar`, `InsertionLine`, `ScrollIndicator`, `SidebarTitle`,
/// `DockGap` and a pill `Picker`. Sizes, states, setters, and how they look light and dark.
@MainActor
final class DesignComponentsTests: XCTestCase {
  // MARK: - ListRow

  func testALabelledRowHasItsPartsInOrder() {
    let row = ListRow("cannot find 'nam' in scope", subtitle: "Greeter.swift:4:36", detail: "Error", status: .error, height: 38)
    let h = UIHarness(size: float2(400, 80)) { row }
    h.settle()
    let texts = h.all(Text.self).map(\.text)
    XCTAssertEqual(texts, ["cannot find 'nam' in scope", "Greeter.swift:4:36", "Error"])
    XCTAssertEqual(row.getSize().y, 38)
    // The status square comes first, 8 points, at the leading inset.
    let mark = try! XCTUnwrap(h.all(Background.self).first)
    XCTAssertEqual(mark.getSize(), float2(8, 8))
    let label = h.all(Text.self)[0]
    XCTAssertGreaterThan(label.position.x, 8 + 8 + 8)
    // The detail sits at the trailing edge.
    let detail = h.all(Text.self)[2]
    XCTAssertEqual(detail.position.x + detail.size.x, 400 - 8 - 8, accuracy: 1)
  }

  func testALabelledRowsPartsComeAndGo() {
    let row = ListRow("main.swift")
    let h = UIHarness(size: float2(300, 60)) { row }
    h.settle()
    XCTAssertEqual(h.all(Text.self).map(\.text), ["main.swift"])
    row.setSubtitle("Sources/App", h.context)
    row.setDetail("12 KB", h.context)
    row.setStatus(.warning, h.context)
    h.settle()
    XCTAssertEqual(h.all(Text.self).map(\.text), ["main.swift", "Sources/App", "12 KB"])
    XCTAssertEqual(h.all(Background.self).count, 1)
    row.setLabel("Greeter.swift", h.context)
    row.setSubtitle(nil, h.context)
    row.setStatus(nil, h.context)
    h.settle()
    XCTAssertEqual(h.all(Text.self).map(\.text), ["Greeter.swift", "12 KB"])
    XCTAssertEqual(h.all(Background.self).count, 0)
  }

  func testAccessoriesGoBetweenTheStatusAndTheLabel() {
    let badge = KindBadge("S", color: KindBadge.color(forLetter: "S"))
    let row = ListRow("Greeter", status: .note, content: { badge })
    let h = UIHarness(size: float2(300, 40)) { row }
    h.settle()
    let label = try! XCTUnwrap(h.all(Text.self).first { $0.text == "Greeter" })
    XCTAssertTrue(badge.mounted)
    XCTAssertLessThan(badge.position.x, label.position.x)
    XCTAssertEqual(KindBadge.color(forLetter: "Pr"), .hue(.indigo))
    XCTAssertEqual(KindBadge.color(forLetter: "?"), .hue(.gray))
  }

  // MARK: - Chips, tooltips, bars

  func testAToggleChipReportsAFlipAndShowsWhatItIsGiven() {
    var reported: [Bool] = []
    let chip = ToggleChip("Aa", isOn: false) { reported.append($0) }
    let h = UIHarness { chip }
    h.settle()
    h.click(at: float2(160, 120))
    XCTAssertEqual(reported, [true])
    XCTAssertFalse(chip.isOn, "controlled: it shows what it is given")
    chip.setIsOn(true, h.context)
    XCTAssertTrue(chip.isOn)
    XCTAssertTrue(h.context.needsRender)
  }

  func testAMultilineTooltipWrapsAt420() {
    let long = String(repeating: "A hover card wraps its text. ", count: 12)
    let tip = Tooltip(long, multiline: true)
    let h = UIHarness(size: float2(600, 300)) { tip }
    h.settle()
    let text = try! XCTUnwrap(h.all(Text.self).first)
    XCTAssertLessThanOrEqual(text.size.x, TooltipMetrics.maxWidth - 16)
    XCTAssertGreaterThan(text.size.y, 30, "several lines")
    let short = Tooltip("Build")
    let g = UIHarness { short }
    g.settle()
    XCTAssertEqual(try! XCTUnwrap(g.all(Text.self).first).size.y, 15, accuracy: 3)
  }

  func testAStatusBarIs24High() {
    let bar = StatusBar(position: "Ln 2, Col 11", problem: "", file: "Greeter.swift")
    let h = UIHarness(size: float2(400, 100)) { VStack { Spacer(); bar } }
    h.settle()
    XCTAssertEqual(bar.getSize().y, StatusBarMetrics.height)
    bar.setProblem("The file changed on disk.", h.context)
    h.settle()
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "The file changed on disk." })
  }

  func testSmallPiecesTakeTheirSizes() {
    let line = InsertionLine(indent: 12)
    let bar = ScrollIndicator(length: 80)
    let gap = DockGap(vertical: true)
    let h = UIHarness(size: float2(300, 200)) {
      HStack(alignment: .top, spacing: 10) {
        line.frame(width: 100)
        bar
        gap.frame(height: 60)
      }
    }
    h.settle()
    XCTAssertEqual(line.getSize(), float2(100, InsertionLine.thickness))
    XCTAssertEqual(bar.getSize(), float2(5, 80))
    XCTAssertEqual(gap.getSize(), float2(1, 60))
  }

  func testAPickerCanDropItsChevrons() {
    let plain = Picker("", selection: 0, content: { Text("Oct 1, 2026").tag(0) }).menuIndicator(.hidden)
    let chevrons = Picker("", selection: 0, content: { Text("Oct 1, 2026").tag(0) })
    let h = UIHarness { VStack(alignment: .leading, spacing: 8) { plain; chevrons } }
    h.settle()
    XCTAssertLessThan(plain.getSize().x, chevrons.getSize().x, "no ⌃⌄ tile")
  }

  // MARK: - Navigation

  func testAPagesToolbarItemsShowInItsBarAndTap() {
    var taps = 0
    let h = UIHarness(size: float2(480, 200)) {
      NavigationStack {
        Text("Page")
          .navigationTitle("Stories")
          .toolbar {
            Button("Canvas") {}
          } trailing: {
            Button("Reset") { taps += 1 }
          }
      }
    }
    h.settle()
    let bar = try! XCTUnwrap(h.first(StackNavigationBar.self))
    let reset = try! XCTUnwrap(h.all(Text.self).first { $0.text == "Reset" })
    let canvas = try! XCTUnwrap(h.all(Text.self).first { $0.text == "Canvas" })
    let title = try! XCTUnwrap(h.all(Text.self).first { $0.text == "Stories" })
    XCTAssertLessThan(reset.position.y, bar.size.y, "in the bar")
    XCTAssertGreaterThan(reset.position.x, title.position.x + title.size.x)
    XCTAssertLessThan(canvas.position.x, title.position.x)
    h.click(at: reset.position + reset.size * 0.5)
    XCTAssertEqual(taps, 1)
  }

  private func barWithItems(width: Float, outline: @escaping () -> Void = {}) -> UIHarness {
    UIHarness(size: float2(width, 200)) {
      NavigationStack {
        Text("Page")
          .navigationTitle("AnimationStress — 100")
          .toolbar {
            Button("Canvas") {}
            Button("Docs") {}
          } trailing: {
            Button("Outline", action: outline)
            Button("Reset") {}
          }
      }
    }
  }

  func testANarrowBarLeavesOutWhatHasNoRoomRatherThanOverlapIt() throws {
    // Wide: the title and every item, none over another.
    let wide = self.barWithItems(width: 720)
    wide.settle()
    var bar = try XCTUnwrap(wide.first(StackNavigationBar.self))
    XCTAssertTrue(bar.showsTitle)
    XCTAssertEqual(bar.shownTrailingItems.count, 2)
    XCTAssertFalse(try XCTUnwrap(wide.all(Text.self).first { $0.text == "AnimationStress — 100" }).isTruncated)

    // Narrower: the title is cut to the room between the items, and then not drawn; the items stay.
    for width: Float in [300, 280, 260] {
      let narrow = self.barWithItems(width: width)
      narrow.settle()
      bar = try XCTUnwrap(narrow.first(StackNavigationBar.self))
      XCTAssertEqual(bar.shownTrailingItems.count, 2, "at \(width)")
      try self.assertNoOverlap(narrow)
    }
    let narrow = self.barWithItems(width: 250)
    narrow.settle()
    XCTAssertFalse(try XCTUnwrap(narrow.first(StackNavigationBar.self)).showsTitle, "less than its minimum room")

    // Too narrow for all the items: the innermost trailing item goes first, then the next;
    // the leading ones stay.
    var outlineTaps = 0
    let tight = self.barWithItems(width: 210) { outlineTaps += 1 }
    tight.settle()
    bar = try XCTUnwrap(tight.first(StackNavigationBar.self))
    XCTAssertFalse(bar.showsTitle)
    let shown = bar.shownTrailingItems.compactMap { ($0 as? Button)?.title?.text }
    XCTAssertEqual(shown, ["Reset"], "the outermost kept")
    try self.assertNoOverlap(tight)
    // An item left out is not hit either.
    let outline = try XCTUnwrap(tight.all(Text.self).first { $0.text == "Outline" })
    tight.click(at: outline.position + outline.size * 0.5)
    XCTAssertEqual(outlineTaps, 0)
  }

  /// The drawn items' boxes do not meet.
  private func assertNoOverlap(_ h: UIHarness, file: StaticString = #filePath, line: UInt = #line) throws {
    let bar = try XCTUnwrap(h.first(StackNavigationBar.self))
    let leading = ["Canvas", "Docs"].compactMap { name in h.all(Text.self).first { $0.text == name } }
    let trailing = bar.shownTrailingItems.compactMap { $0 as? Button }.compactMap(\.title)
    var boxes = (leading + trailing).map { ($0.position.x, $0.position.x + $0.size.x) }
    if bar.showsTitle {
      XCTAssertGreaterThanOrEqual(bar.titleFrame.size.x, StackNavigationBar.minimumTitleWidth, file: file, line: line)
      boxes.append((bar.titleFrame.position.x, bar.titleFrame.position.x + bar.titleFrame.size.x))
    }
    boxes.sort { $0.0 < $1.0 }
    for (a, b) in zip(boxes, boxes.dropFirst()) {
      XCTAssertLessThanOrEqual(a.1, b.0, "items overlap: \(boxes)", file: file, line: line)
    }
    XCTAssertLessThanOrEqual(boxes.last?.1 ?? 0, bar.size.x, file: file, line: line)
  }

  func testSidebarAndNavigationBarInPlace() {
    let link = SidebarLink("Form", icon: .document, selected: true)
    let h = UIHarness(size: float2(480, 300)) {
      HStack(alignment: .top, spacing: 0) {
        Sidebar(title: "Demos") {
          SidebarLink("Text")
          link
        }
        .frame(height: 300)
        NavigationBar("Form", back: "Demos") {} trailing: { Button("Done") {} }
      }
    }
    h.settle()
    XCTAssertEqual(h.first(Sidebar.self)?.getSize().x, NavigationMetrics.sidebarWidth)
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "‹ Demos" })
    XCTAssertEqual(link.getSize().y, NavigationMetrics.sidebarRowHeight)
  }

  // MARK: - Looks

  private func gallery() -> UIElement {
    VStack(alignment: .leading, spacing: 10) {
      SidebarTitle("Problems")
      ListRow("cannot find 'nam' in scope", subtitle: "Sources/App/Greeter.swift:4:36", status: .error, height: 38, spacing: 10)
      ListRow("result unused", subtitle: "Sources/App/main.swift:2:1", status: .warning, selected: true, height: 38, spacing: 10)
      ListRow("print(_:)", detail: "Void", selected: true, selectionStyle: .prominent, margin: 0, spacing: 8, content: {
        KindBadge("M", color: KindBadge.color(forLetter: "M"))
      })
      HStack(spacing: 6) {
        ToggleChip("Aa", isOn: true)
        ToggleChip("Word", isOn: false)
        ToggleChip(".*", isOn: true)
        Spacer()
        Tooltip("Build and run (⌘R)")
      }
      .padding(Inset(horizontal: 8))
      InsertionLine(indent: 8)
      HStack(spacing: 10) {
        ScrollIndicator(length: 40)
        DockGap().frame(height: 40)
        Tooltip("let greeting: String\nThe text to print.", multiline: true)
      }
      .padding(Inset(horizontal: 8))
      StatusBar(position: "Ln 4, Col 36", problem: "1 error", file: "Greeter.swift")
    }
    .frame(width: 420)
    .padding(Inset(vertical: 12, horizontal: 0))
    .background(.contentBackground)
  }

  func testLooks() {
    let h = UIHarness(size: float2(420, 380)) { self.gallery() }
    h.settle()
    assertSnapshot(h.snapshot(), named: "components-light", testCase: self)
    h.context.setTheme(.dark)
    h.settle()
    assertSnapshot(h.snapshot(), named: "components-dark", testCase: self)
    h.context.setTheme(.light)
  }
}
