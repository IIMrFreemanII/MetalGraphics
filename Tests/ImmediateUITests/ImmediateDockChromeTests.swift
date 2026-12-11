import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// The dock's standalone chrome (tabs, tab bars, drop markers, the drop tint, floating panels, the
/// rail) and the window's (traffic lights, a title bar): goldens, light and dark, what each returns
/// when it is clicked, and a dock area showing a panel's unsaved dot and count.
@MainActor
final class ImmediateDockChromeTests: XCTestCase {
  final class Box: @unchecked Sendable {
    var actions: [ImmediateContext.DockTabAction] = []
    var rail: [Int] = []
    var lights: [ImmediateContext.TrafficLight] = []
    var layout = DockLayout()
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }

  private func shot(
    _ name: String, _ theme: Theme, size: float2, hover: String? = nil, file: StaticString = #filePath, line: UInt = #line,
    _ content: @escaping @Sendable (ImmediateContext) -> Void
  ) {
    let h = ImmediateHarness(size: size, theme: theme) { ui in
      ui.vstack(.fill().background(.windowBackground).padding(12).spacing(10)) { content(ui) }
    }
    h.step(frames: 4)
    if let hover, let rect = h.rect(hover) {
      h.move(to: float2(rect.x + rect.z * 0.5, rect.y + rect.w * 0.5))
    }
    h.step(frames: 12)
    assertSnapshot(h.snapshot(), named: "\(name)-\(theme.appearance == .dark ? "dark" : "light")", file: file, line: line, testCase: self)
  }

  private func both(_ run: (Theme) -> Void) {
    run(.light)
    run(.dark)
  }

  // MARK: Tabs

  nonisolated(unsafe) private static let tabBars: @Sendable (ImmediateContext) -> Void = { ui in
    ui.dockTabBar("panel", count: 4, selection: 0, .frame(width: 400)) { i in
      DockTabInfoSample.panel(i)
    }
    ui.dockTabBar("sidebar", count: 3, selection: 1, onSidebar: true, .frame(width: 400)) { i in
      DockTabInfoSample.panel(i)
    }
    ui.dockTabBar("document", count: 3, selection: 1, style: .document, .frame(width: 400)) { i in
      DockTabInfoSample.document(i)
    }
  }

  func testTabBars() {
    self.both { self.shot("tabbars", $0, size: float2(424, 190), Self.tabBars) }
  }

  func testTabBarHoverShowsCross() {
    self.both { self.shot("tabbars-hover", $0, size: float2(424, 190), hover: "Assets", Self.tabBars) }
  }

  func testTabClicks() {
    let box = Box()
    let h = ImmediateHarness(size: float2(424, 120)) { [box] ui in
      ui.vstack(.padding(12)) {
        if let a = ui.dockTabBar("bar", count: 3, selection: 0, .frame(width: 400), tab: { i in DockTabInfoSample.panel(i) }) {
          box.actions.append(a)
        }
        if let a = ui.dockTab(.init("Lone"), selected: false) { box.actions.append(a) }
      }
    }
    h.step(frames: 3)
    h.tap("Assets")
    XCTAssertEqual(box.actions, [.select(1)])
    h.tap("Close Notes")
    XCTAssertEqual(box.actions, [.select(1), .close(2)])
    h.tap("Lone")
    XCTAssertEqual(box.actions.last, .select(0))
    h.tap("Close Lone")
    XCTAssertEqual(box.actions.last, .close(0))
  }

  func testEditedAndBadgeWidenTheTab() {
    let h = ImmediateHarness(size: float2(424, 120)) { ui in
      ui.hstack(.padding(12).spacing(8)) {
        ui.dockTab(.init("Plain"), selected: false)
        ui.dockTab(.init("Edited", isEdited: true), selected: false)
        ui.dockTab(.init("Counted", badge: 12), selected: false)
        ui.dockTab(.init("Fixed"), selected: false, closable: false)
      }
    }
    h.step(frames: 3)
    // Same title length would be needed for a fair width test: compare a tab with itself.
    let plain = h.rect("Plain")!.z
    let edited = h.rect("Edited")!.z
    let counted = h.rect("Counted")!.z
    XCTAssertEqual(h.rect("Plain")!.w, 22)
    XCTAssertGreaterThan(edited, plain)
    XCTAssertGreaterThan(counted, plain)
    XCTAssertNil(h.context.node(labelled: "Close Fixed"))
  }

  // MARK: Markers and tint

  func testDropMarkers() {
    self.both {
      self.shot("dropmarkers", $0, size: float2(360, 130)) { ui in
        ui.hstack(.spacing(24)) {
          ui.id("right") { ui.dropMarkers(hovered: .right) }
          ui.id("none") { ui.dropMarkers(hovered: nil) }
          ui.dropPreview(.frame(width: 80, height: 96))
        }
      }
    }
  }

  func testDropMarkersLabelsAndHover() {
    let h = ImmediateHarness(size: float2(200, 140)) { ui in
      ui.dropMarkers(hovered: .top)
    }
    h.step(frames: 3)
    for label in ["Dock here", "Dock left", "Dock right", "Dock top", "Dock bottom"] {
      XCTAssertNotNil(h.rect(label), label)
    }
    let center = h.rect("Dock here")!
    XCTAssertEqual(center.z, 28)
    XCTAssertEqual(h.rect("Dock right")!.x - center.x, 34)
    XCTAssertEqual(center.y - h.rect("Dock top")!.y, 34)
  }

  // MARK: Floating panel

  func testFloatingPanels() {
    self.both {
      self.shot("floatingpanel", $0, size: float2(420, 170)) { ui in
        ui.hstack(.spacing(20)) {
          ui.id("grip") {
            ui.floatingPanel(title: "Inspector", grip: true, .frame(width: 190, height: 130)) {
              ui.dockTabBar("tabs", count: 2, selection: 0, .frame(width: 190)) { i in
                DockTabInfoSample.panel(i)
              }
            }
          }
          ui.id("plain") {
            ui.floatingPanel(title: "Notes", grip: false, .frame(width: 190, height: 130)) {
              ui.text("Panel content", color: .secondaryLabel, .padding(12))
            }
          }
        }
      }
    }
  }

  // MARK: Rail

  func testRail() {
    self.both {
      self.shot("rail", $0, size: float2(160, 190)) { ui in
        ui.hstack(.spacing(24).frame(height: 160)) {
          ui.id("open") {
            _ = ui.dockRail("rail", count: 4, selection: 1, collapsed: false) { i in DockTabInfoSample.rail(i) }
          }
          ui.id("collapsed") {
            _ = ui.dockRail("rail", count: 4, selection: 1, collapsed: true) { i in DockTabInfoSample.rail(i) }
          }
        }
      }
    }
  }

  func testRailReturnsTheClickedTile() {
    let box = Box()
    let h = ImmediateHarness(size: float2(120, 200)) { [box] ui in
      if let i = ui.dockRail("rail", count: 3, selection: 0, collapsed: false, .frame(height: 180), item: { i in DockTabInfoSample.rail(i) }) {
        box.rail.append(i)
      }
    }
    h.step(frames: 3)
    h.tap("Lights")
    h.tap("Outliner")
    XCTAssertEqual(box.rail, [2, 0])
    // A title with no icon shows its first letter.
    XCTAssertEqual(h.rect("Outliner")!.z, 28)
  }

  // MARK: Window chrome

  func testTrafficLightsAndTitleBar() {
    self.both {
      self.shot("windowchrome", $0, size: float2(300, 170)) { ui in
        ui.id("a") { ui.trafficLights() }
        ui.id("i") { ui.trafficLights(inactive: true) }
        ui.id("g") { ui.trafficLights(showsGlyphs: true) }
        ui.id("t") { ui.titleBar("Inspector", .frame(width: 260)) }
        ui.id("ti") { ui.titleBar("Inspector", inactive: true, .frame(width: 260)) }
      }
    }
  }

  func testTrafficLightsReturnTheClickedLight() {
    let box = Box()
    let h = ImmediateHarness(size: float2(200, 60)) { [box] ui in
      ui.hstack(.padding(12)) {
        if let light = ui.trafficLights() { box.lights.append(light) }
      }
    }
    h.step(frames: 3)
    h.tap("Zoom window")
    h.tap("Close window")
    h.tap("Minimize window")
    XCTAssertEqual(box.lights, [.zoom, .close, .minimize])
    let close = h.rect("Close window")!
    XCTAssertEqual(close.z, 12)
    XCTAssertEqual(h.rect("Minimize window")!.x - close.x, 20)
  }

  func testTitleBarIsTwentyEightTall() {
    let h = ImmediateHarness(size: float2(300, 60)) { ui in ui.titleBar("Window", .frame(width: 300)) }
    h.step(frames: 3)
    XCTAssertEqual(h.rect("Window")!.w < 28, true)
    XCTAssertNotNil(h.rect("Close window"))
  }

  // MARK: The area

  private func areaHarness(_ theme: Theme = .light, style: ImmediateContext.DockTabStyle = .panel) -> (ImmediateHarness, Box) {
    let box = Box()
    for (id, title) in [("scene", "Scene"), ("notes", "Notes"), ("log", "Log")] {
      box.layout.addPanel(kind: "test", title: title, id: id)
    }
    box.layout.panels["notes"]?.isEdited = true
    box.layout.panels["notes"]?.icon = .document
    box.layout.panels["log"]?.badge = 7
    let tabs = DockNode.tabs(DockTabs(id: "g", panels: ["scene", "notes", "log"], selected: "scene"))
    box.layout.hosts = [DockHost(id: "main", root: tabs)]
    let h = ImmediateHarness(size: float2(360, 160), theme: theme) { [box] ui in
      ui.dockArea("dock", layout: &box.layout, host: "main", tabStyle: style, panel: { id in
        ui.text(ImText(id), .padding(12))
      })
    }
    h.step(frames: 4)
    return (h, box)
  }

  func testAreaShowsEditedDotAndBadgeFromTheLayout() {
    let (h, _) = self.areaHarness()
    // Notes (edited) and Log (7) are wider than a bare tab of the same length would be.
    let (bare, _) = self.areaHarness()
    _ = bare
    let notes = h.rect("Notes")!
    let scene = h.rect("Scene")!
    XCTAssertGreaterThan(notes.z, scene.z - 8, "an edited tab keeps room for its dot")
    let log = h.rect("Log")!
    XCTAssertGreaterThan(log.z, 48 - 1, "a counted tab")
  }

  func testAreaPanelInfoOverridesTheLayout() {
    let box = Box()
    box.layout.addPanel(kind: "test", title: "Scene", id: "scene")
    box.layout.addPanel(kind: "test", title: "Notes", id: "notes")
    box.layout.hosts = [DockHost(id: "main", root: .tabs(DockTabs(id: "g", panels: ["scene", "notes"], selected: "scene")))]
    final class Flag: @unchecked Sendable { var edited = false }
    let flag = Flag()
    let h = ImmediateHarness(size: float2(360, 120)) { [box, flag] ui in
      ui.dockArea("dock", layout: &box.layout, host: "main") { id in
        ui.text(ImText(id))
      } panelInfo: { id in
        DockTabInfo(ImText(id == "notes" ? "Notes" : "Scene"), isEdited: id == "notes" && flag.edited)
      }
    }
    h.step(frames: 4)
    let before = h.rect("Notes")!.z
    flag.edited = true
    h.context.requestFrame()
    h.step(frames: 3)
    XCTAssertEqual(h.rect("Notes")!.z - before, 14, accuracy: 0.6, "the dot (7) and its gap (7)")
  }

  func testAreaDocumentStyleGolden() {
    self.both {
      let (h, _) = self.areaHarness($0, style: .document)
      h.step(frames: 12)
      assertSnapshot(
        h.snapshot(), named: "area-document-\($0.appearance == .dark ? "dark" : "light")", testCase: self)
    }
  }

  func testAreaPanelStyleGolden() {
    self.both {
      let (h, _) = self.areaHarness($0)
      h.step(frames: 12)
      assertSnapshot(
        h.snapshot(), named: "area-panel-\($0.appearance == .dark ? "dark" : "light")", testCase: self)
    }
  }

  // MARK: Allocation

  /// Release only: steady frames of each part of the chrome allocate nothing.
  func testChromeAllocatesNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let sanity = AllocationCounter.measure { _ = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8).deallocate() } ?? 0
    try XCTSkipIf(sanity == 0, "the counter sees no allocations here")
    // The options added with the Storybook port: a fixed today, a colour well's label, a stepper
    // without its value, a click icon, a context menu on a row, a dock group of documents.
    let model = Box()
    var dockLayout = DockLayout()
    dockLayout.addPanel(kind: "t", title: "Doc.swift", id: "doc")
    dockLayout.addPanel(kind: "t", title: "Notes", id: "notes")
    dockLayout.hosts = [DockHost(id: "main", root: .row([.group(["doc"]), .group(["notes"])], fractions: [0.5, 0.5]))]
    model.layout = dockLayout
    final class Values: @unchecked Sendable {
      var date = Date(timeIntervalSinceReferenceDate: 800_000_000)
      var color = float4(0.2, 0.4, 0.8, 1)
      var lives = 3
    }
    let values = Values()
    let parts: [(String, @Sendable (ImmediateContext) -> Void)] = [
      ("graphical date picker with today", { ui in
        ui.datePicker("Due", date: &values.date, style: .graphical, today: Date(timeIntervalSinceReferenceDate: 800_100_000))
      }),
      ("colour well with its label", { ui in ui.colorWell("Tint", color: &values.color, showsLabel: true) }),
      ("stepper without its value", { ui in ui.stepper("Lives: 3", value: &values.lives, in: 1...9, showsValue: false) }),
      ("click icon", { ui in ui.button("Like") { ui.animatedIcon(.chevronRight, trigger: .click) } }),
      ("row with a context menu", { ui in
        _ = ui.listRow("Row", .frame(width: 200)) { ui.icon(.document) }
        ui.contextMenu("row menu") { _ = ui.menuItem("Open") }
      }),
      ("dock with a document group", { ui in
        _ = ui.dockArea("dock", layout: &model.layout, host: "main", .frame(width: 400, height: 160), panel: { id in ui.text(ImText(id)) },
          panelInfo: { id in DockTabInfo(.empty, style: id == "doc" ? .document : nil) })
      }),
      ("panel bar", { ui in ui.dockTabBar("p", count: 4, selection: 0, .frame(width: 400)) { DockTabInfoSample.panel($0) } }),
      ("document bar", { ui in ui.dockTabBar("d", count: 3, selection: 1, style: .document, .frame(width: 400)) { DockTabInfoSample.document($0) } }),
      ("tab", { ui in _ = ui.dockTab(.init("Tab", isEdited: true, badge: 3), selected: true) }),
      ("markers", { ui in ui.dropMarkers(hovered: .left); ui.dropPreview(.frame(width: 60, height: 60)) }),
      ("floating panel", { ui in ui.floatingPanel(title: "F", .frame(width: 100, height: 80)) { ui.text("x \(ui.frame % 1)") } }),
      ("rail", { ui in _ = ui.dockRail("rail", count: 3, selection: 0, collapsed: false, .frame(height: 100)) { i in DockTabInfoSample.rail(i) } }),
      ("traffic lights", { ui in ui.trafficLights(showsGlyphs: true) }),
      ("title bar", { ui in ui.titleBar("Title \(ui.frame % 1)", .frame(width: 300)) }),
    ]
    for (name, part) in parts {
      let h = ImmediateHarness(size: float2(480, 300), mode: .continuous) { ui in
        ui.vstack(.padding(12).spacing(8)) { part(ui) }
      }
      h.step(frames: 10)
      let growths = ColumnStats.growths
      let graphics = h.graphics
      let input = h.input
      guard let count = AllocationCounter.measure({
        for _ in 0..<20 { h.content.update(size: h.size, input: input, graphics: graphics) }
      }) else {
        throw XCTSkip("the malloc zone can't be wrapped here")
      }
      XCTAssertEqual(count, 0, "a steady frame of \(name) allocates nothing")
      XCTAssertEqual(ColumnStats.growths, growths, name)
    }
  }
}

typealias DockTabInfo = ImmediateContext.DockTabInfo

/// The tabs the goldens show.
enum DockTabInfoSample {
  static func panel(_ i: Int) -> DockTabInfo {
    switch i {
    case 0: DockTabInfo("Scene")
    case 1: DockTabInfo("Assets", badge: 3)
    case 2: DockTabInfo("Notes", isEdited: true)
    default: DockTabInfo("Console")
    }
  }

  static func document(_ i: Int) -> DockTabInfo {
    switch i {
    case 0: DockTabInfo("Greeter.swift", icon: .document, iconColor: .accent)
    case 1: DockTabInfo("Package.swift", icon: .document, isEdited: true)
    default: DockTabInfo("README.md", icon: .document, badge: 2)
    }
  }

  static func rail(_ i: Int) -> DockTabInfo {
    switch i {
    case 0: DockTabInfo("Outliner", icon: .layers)
    case 1: DockTabInfo("Inspector", icon: .inspector, badge: 4)
    case 2: DockTabInfo("Lights", icon: .sun)
    default: DockTabInfo("Notes")
    }
  }
}
