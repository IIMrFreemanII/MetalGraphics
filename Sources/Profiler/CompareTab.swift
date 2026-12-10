import Foundation
import MetalGraphicsLib
import ProfilerModel

/// One zone of the Compare table: its mean in A and in B and how far it moved.
struct CompareTableRow: Identifiable, Sendable {
  var id: String { self.zone }
  var zone: String
  var a: Double
  var b: Double
  var delta: Double
}

/// The Compare tab: the capture on screen against a baseline: the frame-time histograms over
/// each other, the headline numbers as "a → b (±x %)" and every zone's mean side by side.
final class CompareTab: SingleChildElement {
  private struct Key: Equatable {
    var capture: CaptureKey
    var baseline: String?
    var only: Bool
    var swapped: Bool
    var by: CompareBy
    /// By phase only: drawn again as symbols resolve.
    var symbols: Int
  }

  private let slot: DockSlot<Key>

  override init() {
    slot = DockSlot(
      key: {
        let s = ProfilerSession.shared
        return s.withLock {
          Key(capture: s.captureKey(), baseline: s.baseline.map { "\(ObjectIdentifier($0).hashValue)" }, only: s.compareOnlyChanged,
              swapped: s.compareSwapped, by: s.compareBy, symbols: s.compareBy == .phases ? s.symbolRevision : 0)
        }
      },
      build: { Self.build() })
    super.init()
    self.child = slot
  }

  // MARK: Content

  private static func build() -> UIElement {
    let s = ProfilerSession.shared
    guard let model = s.compareModel() else { return noBaseline() }
    let byPhase = s.withLock { s.compareBy == .phases }
    let separator = 0.5 as Float
    return VStack(spacing: 0) {
      header(model).padding(Inset(left: 14, top: 8, right: 14, bottom: 6))
      HStack(spacing: 0) {
        summary(model).frame(width: 380).frame(maxHeight: .infinity)
        Rectangle(.separator).frame(width: separator)
        (byPhase ? phaseTable(s.comparePhaseRows()) : table(s.compareRows(model))).frame(maxWidth: .infinity, maxHeight: .infinity)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private static func noBaseline() -> UIElement {
    let s = ProfilerSession.shared
    let hasFrames = s.withLock { !s.capture.frames.isEmpty }
    return VStack(alignment: .center, spacing: 10) {
      Text("Compare with a baseline").font(.callout).foregroundColor(.secondaryLabel)
      Text("Open an earlier capture, or keep this one to compare the next recording against it.")
        .font(.footnote).foregroundColor(.tertiaryLabel).lineLimit(2)
      HStack(spacing: 8) {
        Button("Open Baseline…") { onMain { ProfilerFiles.open(baseline: true) } }
        Button("Use This Capture as Baseline") {
          do { try s.useCaptureAsBaseline() } catch { s.setNotice("Could not keep a baseline: \(error)") }
        }.disabled(!hasFrames)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private static func chip(_ letter: String, _ name: String, color: float4) -> UIElement {
    HStack(spacing: 6) {
      Rectangle(color).frame(width: 10, height: 10)
      Text("\(letter)  \(name)").font(.callout).lineLimit(1)
    }
  }

  private static func header(_ model: CompareModel) -> UIElement {
    let s = ProfilerSession.shared
    let only = s.withLock { s.compareOnlyChanged }
    let chipToggle = ToggleChip("Only ±5%", isOn: only) { on in deferred { ProfilerSession.shared.setCompareOnlyChanged(on) } }
    let byPhase = s.withLock { s.compareBy == .phases }
    let phaseToggle = ToggleChip("By phase", isOn: byPhase) { on in deferred { ProfilerSession.shared.setCompareBy(on ? .phases : .zones) } }
      .help("Compare CPU time by phase, from samples: works across UIs with no zones in common")
    return HStack(spacing: 14) {
      chip("A", model.aName, color: .hue(.gray))
      chip("B", model.bName, color: .accent)
      Spacer()
      phaseToggle
      chipToggle
      Button("Swap") { deferred { ProfilerSession.shared.setCompareSwapped(!ProfilerSession.shared.compareSwapped) } }.buttonStyle(.bordered)
    }
  }

  // MARK: Summary

  private static func percent(_ a: Double, _ b: Double) -> Double {
    a == 0 ? (b > 0 ? 100 : 0) : (b - a) / a * 100
  }

  /// "a → b (±x %)", green when `b` is lower (faster, fewer) and red when higher.
  private static func line(_ title: String, _ a: Double, _ b: Double, format: String) -> UIElement {
    let delta = percent(a, b)
    let color: float4 = abs(delta) < 0.05 ? .secondaryLabel : (delta < 0 ? .success : .destructive)
    let value = String(format: "\(format) → \(format) (%+.1f %%)", a, b, delta)
    return HStack(spacing: 8) {
      Text(title).font(.callout).foregroundColor(.secondaryLabel)
      Spacer()
      Text(value).font(.system(size: 12, design: .monospaced)).foregroundColor(color).lineLimit(1)
    }
  }

  private static func summary(_ model: CompareModel) -> UIElement {
    let bins = max(
      (model.a.histogram.lastIndex { $0 > 0 } ?? 0) + 1, (model.b.histogram.lastIndex { $0 > 0 } ?? 0) + 1, 8)
    let n = min(bins, model.a.histogram.count)
    func store(_ name: String, _ histogram: [Int]) -> ChartSeriesStore {
      ChartSeriesStore(name: name, xs: (0..<n).map(Double.init), ys: (0..<n).map { Double(histogram[$0]) })
    }
    let chart = Chart {
      BarMark(store("A", model.a.histogram)).foregroundStyle(.hue(.gray))
      BarMark(store("B", model.b.histogram)).foregroundStyle(.accent)
    }
    .chartCategories((0..<n).map { "\($0)" }).chartTitle("Frame times").chartLegend(.none).chartAnimation(0)
    return VStack(alignment: .leading, spacing: 4) {
      Text("Frame time, 1 ms bins").font(.subheadline).foregroundColor(.secondaryLabel)
      chart.frame(maxWidth: .infinity, maxHeight: .infinity)
      line("Mean ms", model.a.meanMs, model.b.meanMs, format: "%.2f")
      line("p95 ms", model.a.p95Ms, model.b.p95Ms, format: "%.2f")
      line("Slow frames", Double(model.a.slow), Double(model.b.slow), format: "%.0f")
      line("Allocations per frame", model.aAllocations, model.bAllocations, format: "%.0f")
    }.padding(Inset(left: 14, top: 4, right: 14, bottom: 8))
  }

  // MARK: Table

  /// Compare by phase: milliseconds per frame of each phase in A and in B.
  private static func phaseTable(_ rows: [CompareTableRow]) -> UIElement {
    guard !rows.isEmpty else {
      return emptyTab("No phase to compare", "Both captures need running stack samples; with Only ±5% on, none moved that much.")
    }
    func ms(_ value: Double) -> UIElement { Text(String(format: "%.3f", value)).font(.body).lineLimit(1) }
    return Table(items: rows, selection: [], sortOrder: [], onSelectionChange: nil, onSortOrderChange: nil) {
      TableColumn("Phase") { Text($0.zone).font(.body).lineLimit(1) }
      TableColumn("A ms/frame") { ms($0.a) }.width(90).alignment(.trailing)
      TableColumn("B ms/frame") { ms($0.b) }.width(90).alignment(.trailing)
      TableColumn("Δ %") { row in
        Text(String(format: "%+.1f", row.delta)).font(.body).lineLimit(1)
          .foregroundColor(abs(row.delta) < 0.05 ? .secondaryLabel : (row.delta < 0 ? .success : .destructive))
      }.width(80).alignment(.trailing)
    }
  }

  private static func table(_ rows: [CompareRow]) -> UIElement {
    guard !rows.isEmpty else { return emptyTab("No zone moved by more than 5 %", "Switch off Only ±5% to see every zone.") }
    let items = rows.map { CompareTableRow(zone: $0.name, a: $0.aMeanMs, b: $0.bMeanMs, delta: $0.deltaPercent) }
    func ms(_ value: Double) -> UIElement { Text(String(format: "%.2f", value)).font(.body).lineLimit(1) }
    return Table(
      items: items, selection: [], sortOrder: [],
      onSelectionChange: { ids in
        guard let name = ids.first else { return }
        deferred { ProfilerSession.shared.selectZone(named: name, in: ProfilerSession.shared.selectedFrame) }
      },
      onSortOrderChange: nil
    ) {
      TableColumn("Zone") { Text($0.zone).font(.body).lineLimit(1) }
      TableColumn("A mean") { ms($0.a) }.width(80).alignment(.trailing)
      TableColumn("B mean") { ms($0.b) }.width(80).alignment(.trailing)
      TableColumn("Δ %") { row in
        Text(String(format: "%+.1f", row.delta)).font(.body).lineLimit(1)
          .foregroundColor(abs(row.delta) < 0.05 ? .secondaryLabel : (row.delta < 0 ? .success : .destructive))
      }.width(80).alignment(.trailing)
    }
  }
}
