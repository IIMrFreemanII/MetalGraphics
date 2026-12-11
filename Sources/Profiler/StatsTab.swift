import Foundation
import MetalGraphicsLib
import ProfilerModel

/// The Stats tab: a table of every zone's numbers over the selected frames. Clicking a header
/// sorts; clicking a row selects that zone (its first occurrence in the selected frame). Its
/// Phases view shows the UI threads' CPU time by phase instead, from the stack samples
/// (`Capture.phaseBreakdown`), which every recording has, SwiftUI's included.
final class StatsTab: SingleChildElement {
  private struct Key: Equatable {
    var capture: CaptureKey
    var sort: String
    var ascending: Bool
    var view: StatsView
    /// Phases only: drawn again as symbols resolve.
    var symbols: Int
  }

  private static let columns: [(id: String, comparator: KeyPathComparator<StatsRow>)] = [
    ("zone", KeyPathComparator(\StatsRow.zone)),
    ("count", KeyPathComparator(\StatsRow.count)),
    ("total", KeyPathComparator(\StatsRow.total)),
    ("self", KeyPathComparator(\StatsRow.selfMs)),
    ("mean", KeyPathComparator(\StatsRow.mean)),
    ("p95", KeyPathComparator(\StatsRow.p95)),
    ("max", KeyPathComparator(\StatsRow.max)),
  ]

  private let slot: DockSlot<Key>
  private var table: Table<StatsRow>?

  override init() {
    let box = Box()
    slot = DockSlot(
      key: {
        let s = ProfilerSession.shared
        let view = s.statsView
        return Key(capture: s.captureKey(), sort: s.statsSort, ascending: s.statsAscending, view: view,
                   symbols: view == .phases ? s.symbolRevision : 0)
      },
      build: { Self.build(box) },
      update: { context in
        // A zone picked elsewhere (the timeline, the flame graph) is highlighted here.
        if let name = ProfilerSession.shared.selectedZoneName, let table = box.table, table.items.contains(where: { $0.id == name }) {
          table.setSelection([name], context)
        }
      })
    super.init()
    self.box = box
    self.child = slot
  }

  /// What the slot's closures share with the table they made last.
  private final class Box {
    weak var table: Table<StatsRow>?
  }
  private var box: Box?

  private static func sorted(_ rows: [StatsRow], by column: String, ascending: Bool) -> [StatsRow] {
    var rows = rows
    switch column {
    case "zone": rows.sort { $0.zone < $1.zone }
    case "count": rows.sort { $0.count < $1.count }
    case "self": rows.sort { $0.selfMs < $1.selfMs }
    case "mean": rows.sort { $0.mean < $1.mean }
    case "p95": rows.sort { $0.p95 < $1.p95 }
    case "max": rows.sort { $0.max < $1.max }
    default: rows.sort { $0.total < $1.total }
    }
    return ascending ? rows : rows.reversed()
  }

  private static func number(_ value: Double) -> UIElement {
    Text(String(format: value < 0.1 && value > 0 ? "%.3f" : "%.2f", value)).font(.body).lineLimit(1)
  }

  /// The view switch, and what the view lists.
  private static func build(_ box: Box) -> UIElement {
    let session = ProfilerSession.shared
    let view = session.statsView
    let picker = Picker(
      "View", selection: view == .phases ? "Phases" : "Zones",
      onSelectionChange: Picker.adapt { (value: String) in
        deferred { ProfilerSession.shared.setStatsView(value == "Phases" ? .phases : .zones) }
      }
    ) {
      Text("Zones").tag("Zones")
      Text("Phases").tag("Phases")
    }.pickerStyle(.segmented)
    let note = view == .phases ? phaseNote(session.phaseBreakdown()) : session.selectionText
    let header = HStack(spacing: 10) {
      picker.frame(width: 250)
      Text(note).font(.footnote).foregroundColor(.secondaryLabel).lineLimit(1)
      Spacer()
    }.padding(Inset(left: 14, top: 6, right: 14, bottom: 6))
    return VStack(spacing: 0) {
      header
      (view == .phases ? phases() : zones(box)).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// "1 645 running samples, 0.25 ms apart · allocation and ARC 4.5 % · Main thread".
  private static func phaseNote(_ b: PhaseBreakdown) -> String {
    guard b.running > 0 else { return ProfilerSession.shared.selectionText }
    return String(format: "%d running samples, %.2f ms apart · allocation and ARC %.1f %% · ", b.running, b.intervalMs, b.allocationARCShare * 100)
      + b.threads.joined(separator: ", ")
  }

  private static func phases() -> UIElement {
    let rows = ProfilerSession.shared.phaseRows()
    guard rows.contains(where: { $0.samples > 0 }) else {
      return emptyTab("No running stack samples in these frames", "Record with the sampler on to see CPU time by phase.")
    }
    return Table(items: rows, selection: [], sortOrder: [], onSelectionChange: nil, onSortOrderChange: nil) {
      TableColumn("Phase") { Text($0.phase).font(.body).lineLimit(1) }
      TableColumn("Samples") { Text("\($0.samples)").font(.body).lineLimit(1) }.width(80).alignment(.trailing)
      TableColumn("Share") { Text(String(format: "%.1f %%", $0.share * 100)).font(.body).lineLimit(1) }.width(80).alignment(.trailing)
      TableColumn("ms / frame") { number($0.msPerFrame) }.width(90).alignment(.trailing)
    }
  }

  private static func zones(_ box: Box) -> UIElement {
    let session = ProfilerSession.shared
    let rows = session.statsRows()
    guard !rows.isEmpty else { return emptyTab("No zones in these frames", "Record a profiling build, or open a capture.") }
    let (column, ascending) = session.withLock { (session.statsSort, session.statsAscending) }
    var comparator = columns.first { $0.id == column }?.comparator ?? columns[2].comparator
    comparator.order = ascending ? .forward : .reverse
    let table = Table(
      items: sorted(rows, by: column, ascending: ascending),
      selection: session.selectedZoneName.map { [$0] } ?? [],
      sortOrder: [comparator],
      onSelectionChange: { ids in
        guard let name = ids.first else { return }
        deferred { ProfilerSession.shared.selectZone(named: name, in: ProfilerSession.shared.selectedFrame) }
      },
      onSortOrderChange: { order in
        guard var first = order.first else { return }
        let ascending = first.order == .forward
        first.order = .forward
        guard let id = columns.first(where: { $0.comparator == first })?.id else { return }
        deferred { ProfilerSession.shared.setStatsSort(id, ascending: ascending) }
      }
    ) {
      TableColumn("Zone", value: \.zone)
      TableColumn("Count", value: \.count) { Text("\($0.count)").font(.body).lineLimit(1) }.width(70).alignment(.trailing)
      TableColumn("Total", value: \.total) { number($0.total) }.width(80).alignment(.trailing)
      TableColumn("Self", value: \.selfMs) { number($0.selfMs) }.width(80).alignment(.trailing)
      TableColumn("Mean", value: \.mean) { number($0.mean) }.width(80).alignment(.trailing)
      TableColumn("p95", value: \.p95) { number($0.p95) }.width(80).alignment(.trailing)
      TableColumn("Max", value: \.max) { number($0.max) }.width(80).alignment(.trailing)
    }
    box.table = table
    return table
  }
}
