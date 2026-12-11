@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The Charts group's stories: each selects and draws in light and dark, every play function
/// passes (hover, legend toggles), and the first story of each component has a golden in both
/// looks.
final class ChartStoryTests: StorybookTestCase {
  private static let components = [
    "LineChart", "AreaChart", "BarChart", "Histogram", "ScatterChart", "Heatmap", "PieChart", "Gauge", "Sparkline", "StatTile",
    "StreamingChart", "Dashboard",
  ]

  private func stories(of component: String) -> [StoryID] {
    Catalog.shared.allStories.filter { $0.component == component }
  }

  private func canvasImage() -> CGImage {
    self.window.snapshot(of: self.canvasRect)
  }

  func testEveryStoryDrawsInLightAndDark() throws {
    var drawn = 0
    for component in Self.components {
      let stories = self.stories(of: component)
      XCTAssertFalse(stories.isEmpty, component)
      for id in stories {
        for appearance in [1, 2] {
          try StorybookAutomation.select(id.rawValue)
          Store.edit { $0.setAppearance(appearance) }
          self.settle()
          XCTAssertGreaterThan(self.canvasImage().width, 0, "\(id)")
          drawn += 1
        }
      }
    }
    XCTAssertGreaterThanOrEqual(drawn, 2 * 30)
  }

  func testComponentsAreInTheirGroupInOrder() {
    let names = Catalog.shared.componentNames
    var last = -1
    for name in Self.components {
      let i = names.firstIndex(of: name)
      XCTAssertNotNil(i, name)
      if let i {
        XCTAssertGreaterThan(i, last, "\(name) is out of order")
        last = i
      }
    }
  }

  func testEveryPlayFunctionPasses() async throws {
    var played = 0
    for component in Self.components {
      for id in self.stories(of: component) {
        let catalog = Catalog.shared
        let story = try XCTUnwrap(catalog.find(id)).story
        guard catalog.stories[story].play.count > 0 else { continue }
        try StorybookAutomation.select(id.rawValue)
        self.settle()
        let result = try await self.call("storybook.play")
        XCTAssertEqual(result["passed"], true, "\(id): \(result["results"])")
        played += 1
      }
    }
    XCTAssertGreaterThanOrEqual(played, 8)
  }

  func testChartCommandsDriveTheImmediateCharts() async throws {
    try StorybookAutomation.select("LineChart/Interactive")
    self.settle()
    var r = try await self.call("chart.inspect", ["chart": "Line chart"])
    XCTAssertEqual(r["series"], ["Series A", "Series B", "Series C"])
    r = try await self.call("chart.hover", ["chart": "Line chart", "series": 0, "point": 12])
    XCTAssertEqual(r["hover"]["index"], 12)
    r = try await self.call("chart.toggleSeries", ["chart": "Line chart", "name": "Series C"])
    XCTAssertEqual(r["hidden"], ["Series C"])
    r = try await self.call("chart.setZoom", ["chart": "Line chart", "from": 50, "to": 150])
    XCTAssertEqual(r["zoomed"], true)
    try StorybookAutomation.select("PieChart/Pie")
    self.settle()
    r = try await self.call("chart.toggleSeries", ["chart": "Pie chart", "name": "Rust"])
    XCTAssertEqual(r["hidden"], ["Rust"])
  }

  func testFirstStoryGoldens() throws {
    for component in Self.components {
      let id = try XCTUnwrap(self.stories(of: component).first)
      for (appearance, name) in [(1, "Light"), (2, "Dark")] {
        try StorybookAutomation.select(id.rawValue)
        Store.edit { $0.setAppearance(appearance) }
        self.settle()
        assertSnapshot(self.canvasImage(), named: "\(component)\(name)", testCase: self)
      }
    }
  }
}
