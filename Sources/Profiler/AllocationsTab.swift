import Foundation
import MetalGraphicsLib
import ProfilerModel

/// The Allocations tab: the allocation count and bytes of each selected frame as two charts,
/// with their mean and maximum underneath.
final class AllocationsTab: SingleChildElement {
  private let slot: DockSlot<CaptureKey>

  override init() {
    slot = DockSlot(key: { ProfilerSession.shared.captureKey() }, build: { Self.build() })
    super.init()
    self.child = slot
  }

  private static func series(_ name: String, _ points: [(frame: Int, value: Int64)]) -> ChartSeriesStore {
    ChartSeriesStore(name: name, xs: points.map { Double($0.frame) }, ys: points.map { Double($0.value) })
  }

  private static func stats(_ points: [(frame: Int, value: Int64)]) -> (mean: Double, max: Double) {
    guard !points.isEmpty else { return (0, 0) }
    let values = points.map { Double($0.value) }
    return (values.reduce(0, +) / Double(values.count), values.max() ?? 0)
  }

  /// "1.2 MB", "340 KB"; bytes in the unit that keeps the number short.
  static func bytes(_ value: Double) -> String {
    if value >= 1_048_576 { return String(format: "%.1f MB", value / 1_048_576) }
    if value >= 1024 { return String(format: "%.0f KB", value / 1024) }
    return String(format: "%.0f B", value)
  }

  private static func build() -> UIElement {
    let model = ProfilerSession.shared.allocationsModel()
    guard !model.isEmpty else {
      return emptyTab("No allocation counters in this capture", "Record with allocations on (Record ▸ options) to count them.")
    }
    let counts = stats(model.counts)
    let bytes = stats(model.bytes)
    let frees = stats(model.frees)
    var caption = String(format: "Allocations: mean %.0f, max %.0f per frame", counts.mean, counts.max)
    caption += " · bytes: mean \(Self.bytes(bytes.mean)), max \(Self.bytes(bytes.max))"
    if !model.frees.isEmpty { caption += String(format: " · frees: mean %.0f per frame", frees.mean) }
    let countChart = Chart {
      LineMark(series("Allocations", model.counts)).foregroundStyle(.hue(.pink))
    }
    .chartTitle("Allocations per frame").chartLegend(.none).chartAnimation(0)
    let bytesChart = Chart {
      AreaMark(series("Bytes", model.bytes)).foregroundStyle(.hue(.purple))
      LineMark(series("Bytes", model.bytes)).foregroundStyle(.hue(.purple))
    }
    .chartTitle("Bytes per frame").chartLegend(.none).chartAnimation(0)
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 14) {
        VStack(alignment: .leading, spacing: 4) {
          Text("Allocations per frame").font(.subheadline).foregroundColor(.secondaryLabel)
          countChart.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        VStack(alignment: .leading, spacing: 4) {
          Text("Bytes per frame").font(.subheadline).foregroundColor(.secondaryLabel)
          bytesChart.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      Text(caption).font(.footnote).foregroundColor(.secondaryLabel).lineLimit(1)
    }.padding(Inset(left: 14, top: 8, right: 14, bottom: 8))
  }
}
