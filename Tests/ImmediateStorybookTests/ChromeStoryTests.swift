@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The Navigation, Docking, Window and Editor groups' stories: every story selects and draws in
/// both appearances, every play function passes, and the first story of each component has a golden.
final class ChromeStoryTests: StorybookTestCase {
  private static let components: [String] = [
    "Sidebar", "SidebarLink", "NavigationBar", "Toolbar", "SidebarTitle", "NavigationSplitView",
    "DockTabBar", "DockTab", "FloatingPanel", "DropMarkers", "DropPreview", "DockGap", "DockArea", "DockRail",
    "TrafficLights", "TitleBar", "Window",
    "CodeEditor", "FindBar",
  ]

  private func stories(of component: String) -> [StoryID] {
    Catalog.shared.allStories.filter { $0.component == component }
  }

  private func show(_ id: StoryID, appearance: Int) throws {
    try StorybookAutomation.select(id.rawValue)
    Store.edit { $0.setAppearance(appearance) }
    self.settle()
  }

  func testTheCatalogHasEveryComponentAndItsStoriesInOrder() {
    let expected: [String: [String]] = [
      "Sidebar": ["Links"], "SidebarLink": ["Selected", "Plain"], "NavigationBar": ["With back"], "Toolbar": ["In a stack"],
      "SidebarTitle": ["With links"], "NavigationSplitView": ["Mail"],
      "DockTabBar": ["Documents", "Panels"], "DockTab": ["Document", "Edited", "Count"], "FloatingPanel": ["With grip", "Single"],
      "DropMarkers": ["Right", "None"], "DropPreview": ["Right half"], "DockGap": ["Between panes"], "DockArea": ["Workspace"],
      "DockRail": ["Open", "Collapsed"], "TrafficLights": ["Active", "Hover", "Inactive"], "TitleBar": ["Default"],
      "Window": ["Translucent"], "CodeEditor": ["Swift"], "FindBar": ["Find and replace", "No results"],
    ]
    for name in Self.components {
      XCTAssertEqual(self.stories(of: name).map(\.story), expected[name], name)
    }
    let order = Catalog.shared.componentNames.filter { Self.components.contains($0) }
    XCTAssertEqual(order, Self.components, "sidebar order")
  }

  func testEveryStoryDrawsInLightAndDark() throws {
    for name in Self.components {
      for id in self.stories(of: name) {
        for appearance in [1, 2] {
          try self.show(id, appearance: appearance)
          let image = self.window.snapshot(of: self.canvasRect)
          XCTAssertGreaterThan(image.width, 0, "\(id)")
        }
      }
    }
  }

  func testEveryPlayFunctionPasses() async throws {
    var played = 0
    for name in Self.components {
      for id in self.stories(of: name) {
        let (_, story) = Catalog.shared.find(id)!
        guard Catalog.shared.stories[story].play.count > 0 else { continue }
        _ = try await self.call("storybook.select", ["story": .string(id.rawValue)])
        let result = try await self.call("storybook.play")
        XCTAssertEqual(result["passed"], true, "\(id): \(result["results"])")
        played += 1
      }
    }
    XCTAssertGreaterThanOrEqual(played, 1)
  }

  // MARK: Behaviour

  func testFindBarCountComesFromItsText() {
    XCTAssertEqual(FindBarStory.parse("4 of 8").current, 3)
    XCTAssertEqual(FindBarStory.parse("4 of 8").total, 8)
    XCTAssertEqual(FindBarStory.parse("No results").total, 0)
    XCTAssertEqual(FindBarStory.parse("12 of 120").total, 120)
  }

  func testTheRailFoldsOnItsShownTileAndOpensOnAnother() async throws {
    _ = try await self.call("storybook.select", ["story": "DockRail/Open"])
    try await self.tap("Outliner")
    var state = try await self.call("storybook.inspect")
    XCTAssertEqual(state["args"]["collapsed"], true, "the shown tile folds the group")
    try await self.tap("Inspector")
    state = try await self.call("storybook.inspect")
    XCTAssertEqual(state["args"]["collapsed"], false, "another tile opens it")
  }

  func testTabBarSelectionWritesBack() async throws {
    _ = try await self.call("storybook.select", ["story": "DockTabBar/Documents"])
    try await self.tap("main.swift")
    let state = try await self.call("storybook.inspect")
    XCTAssertEqual(state["args"]["selection"], 1)
  }

  func testSidebarSelectionWritesBack() async throws {
    _ = try await self.call("storybook.select", ["story": "Sidebar/Links"])
    try await self.tap("Docking")
    let state = try await self.call("storybook.inspect")
    XCTAssertEqual(state["args"]["selection"], "Docking")
  }

  func testTrafficLightsLogTheirClicks() async throws {
    _ = try await self.call("storybook.select", ["story": "TrafficLights/Active"])
    try await self.tap("Minimize window")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "minimize")
  }

  // MARK: Goldens

  private func golden(_ component: String) throws {
    let first = try XCTUnwrap(self.stories(of: component).first)
    for (appearance, suffix) in [(1, "Light"), (2, "Dark")] {
      try self.show(first, appearance: appearance)
      assertSnapshot(self.window.snapshot(of: self.canvasRect), named: "\(component)\(suffix)", testCase: self)
    }
  }

  func testGoldenSidebar() throws { try self.golden("Sidebar") }
  func testGoldenSidebarLink() throws { try self.golden("SidebarLink") }
  func testGoldenNavigationBar() throws { try self.golden("NavigationBar") }
  func testGoldenToolbar() throws { try self.golden("Toolbar") }
  func testGoldenSidebarTitle() throws { try self.golden("SidebarTitle") }
  func testGoldenNavigationSplitView() throws { try self.golden("NavigationSplitView") }
  func testGoldenDockTabBar() throws { try self.golden("DockTabBar") }
  func testGoldenDockTab() throws { try self.golden("DockTab") }
  func testGoldenFloatingPanel() throws { try self.golden("FloatingPanel") }
  func testGoldenDropMarkers() throws { try self.golden("DropMarkers") }
  func testGoldenDropPreview() throws { try self.golden("DropPreview") }
  func testGoldenDockGap() throws { try self.golden("DockGap") }
  func testGoldenDockArea() throws { try self.golden("DockArea") }
  func testGoldenDockRail() throws { try self.golden("DockRail") }
  func testGoldenTrafficLights() throws { try self.golden("TrafficLights") }
  func testGoldenTitleBar() throws { try self.golden("TitleBar") }
  func testGoldenWindow() throws { try self.golden("Window") }
  func testGoldenCodeEditor() throws { try self.golden("CodeEditor") }
  func testGoldenFindBar() throws { try self.golden("FindBar") }
}
