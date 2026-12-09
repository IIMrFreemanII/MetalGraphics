import MetalGraphicsAutomation
@testable import Storybook
import XCTest

/// The `chart.*` commands over the Storybook's retained charts: list, inspect, hover, toggle a
/// series, zoom, brush, and the errors.
final class ChartAutomationTests: StorybookTestCase {
  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookAutomation.commands[name], name)
    let result = try await command(arguments)
    XCTAssertNotNil(self.app.settle())
    return result
  }

  func testChartCommandsDriveTheLineChart() async throws {
    _ = try await run("storybook.select", ["story": "LineChart/Interactive"])
    let list = try await run("chart.list")
    XCTAssertTrue((list["charts"].array ?? []).contains("Line chart"))

    var r = try await run("chart.inspect", ["chart": "Line chart"])
    XCTAssertEqual(r["series"], ["Series A", "Series B", "Series C"])
    XCTAssertEqual(r["inputPoints"], 1200)

    r = try await run("chart.hover", ["chart": "Line chart", "series": 1, "point": 30])
    XCTAssertEqual(r["hover"]["index"], 30)
    XCTAssertEqual(r["tooltip"].array?.first, "30")

    r = try await run("chart.toggleSeries", ["chart": "Line chart", "name": "Series B"])
    XCTAssertEqual(r["hidden"], ["Series B"])
    XCTAssertEqual(self.model.actions.first?.name, "toggled Series B", "reported as a legend click is")

    r = try await run("chart.setZoom", ["chart": "Line chart", "from": 100, "to": 200])
    XCTAssertEqual(r["zoomed"], true)
    XCTAssertEqual(r["xDomain"].array?.first?.number ?? 0, 100, accuracy: 0.5)
    r = try await run("chart.resetZoom", ["chart": "Line chart"])
    XCTAssertEqual(r["zoomed"], false)

    r = try await run("chart.brush", ["chart": "Line chart", "from": 50, "to": 90])
    XCTAssertEqual(r["brush"], [50, 90])
    r = try await run("chart.brush", ["chart": "Line chart"])
    XCTAssertEqual(r["brush"], .null)
  }

  func testChartCommandErrors() async throws {
    _ = try await run("storybook.select", ["story": "LineChart/Multi-series"])
    do {
      _ = try await run("chart.inspect", ["chart": "No such chart"])
      XCTFail("expected chart_not_found")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "chart_not_found")
    }
    do {
      _ = try await run("chart.toggleSeries", ["chart": "Line chart", "name": "Nope"])
      XCTFail("expected series_not_found")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "series_not_found")
    }
  }
}
