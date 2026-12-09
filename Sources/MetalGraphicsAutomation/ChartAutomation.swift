import Foundation
import MetalGraphicsLib

/// The `chart.*` commands every app with charts serves: retained and immediate charts alike,
/// found by title in `ChartRegistry` and changed on their own thread through the engine's own
/// paths (what hover, a legend click, a scroll or a drag call). Each returns `chart.inspect`.
@MainActor public enum ChartAutomation {
  public static var commands: [String: AutomationHost.Command] {
    [
      "chart.list": { _ in ["charts": .array(ChartRegistry.shared.titles.map { .string($0) })] },
      "chart.inspect": { a in try await perform(a) { _ in [] } },
      "chart.hover": { a in
        let series = Int32(a["series"].number ?? 0)
        let point = Int(a["point"].number ?? -1)
        let at = a["at"].array?.compactMap(\.number)
        return try await perform(a) { t in
          if let at, at.count == 2 { return t.engine.pointerMoved(to: SIMD2(Float(at[0]), Float(at[1]))) }
          if point < 0 { return t.engine.pointerMoved(to: nil) }
          guard let p = t.engine.location(series: series, point: point) else { return [] }
          return t.engine.pointerMoved(to: p)
        }
      },
      "chart.toggleSeries": { a in
        guard let name = a["name"].string else { throw invalid("chart.toggleSeries needs name: a legend entry.") }
        let isolate = a["isolate"].bool ?? false
        let result = try await perform(a) { t in
          let count = t.engine.legendCount
          guard let k = (0..<count).first(where: { t.engine.legendItem($0).name.caseInsensitiveCompare(name) == .orderedSame }) else { return [] }
          return t.engine.toggleSeries(t.engine.legendItem(k).series, isolate: isolate)
        }
        let names = (result["series"].array ?? []).compactMap(\.string)
        guard names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
          throw AutomationError("series_not_found", "The chart has no legend entry \(name).", details: ["series": result["series"]])
        }
        return result
      },
      "chart.setZoom": { a in
        guard let from = a["from"].number, let to = a["to"].number else { throw invalid("chart.setZoom needs from and to, in x data units.") }
        return try await perform(a) { t in t.engine.setZoom(from, to) }
      },
      "chart.resetZoom": { a in try await perform(a) { t in t.engine.resetZoom() } },
      "chart.brush": { a in
        let from = a["from"].number, to = a["to"].number
        return try await perform(a) { t in t.engine.setBrush(from.flatMap { f in to.map { (f, $0) } }) }
      },
    ]
  }

  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_argument", message) }

  /// Runs `change` on the chart named by `chart` (its title) on its thread, reports what it
  /// changed to the chart's UI, and answers what `chart.inspect` would.
  static func perform(_ a: AutomationValue, _ change: @escaping @Sendable (any ChartAutomationTarget) -> ChartChange) async throws -> AutomationValue {
    guard let title = a["chart"].string else { throw invalid("Name the chart: chart, a title from chart.list.") }
    let result = await ChartRegistry.shared.perform(title) { target -> SnapshotBox in
      let c = change(target)
      target.automationDidChange(c)
      return SnapshotBox(target.engine.snapshot())
    }
    guard let snapshot = result?.snapshot else {
      throw AutomationError("chart_not_found", "No chart titled \(title).", details: ["charts": .array(ChartRegistry.shared.titles.map { .string($0) })])
    }
    await AutomationHost.settle()
    return value(snapshot, title: title)
  }

  struct SnapshotBox: @unchecked Sendable {
    let snapshot: ChartEngine.Snapshot
    init(_ snapshot: ChartEngine.Snapshot) { self.snapshot = snapshot }
  }

  static func value(_ s: ChartEngine.Snapshot, title: String) -> AutomationValue {
    [
      "chart": .string(title),
      "xDomain": .array(s.xDomain.map { .number($0) }),
      "yDomain": .array(s.yDomain.map { .number($0) }),
      "zoomed": .bool(s.isZoomed),
      "series": .array(s.series.map { .string($0) }),
      "hidden": .array(s.hidden.map { .string($0) }),
      "hover": s.hover.map { h in .object(h.mapValues { .number($0) }) } ?? .null,
      "tooltip": .array(s.tooltip.map { .string($0) }),
      "brush": s.brush.map { .array($0.map { .number($0) }) } ?? .null,
      "marks": .number(Double(s.marks)),
      "inputPoints": .number(Double(s.inputPoints)),
      "drawnPoints": .number(Double(s.drawnPoints)),
      "primitives": .number(Double(s.primitives)),
      "plot": .array(s.plot.map { .number(Double($0)) }),
    ]
  }
}
