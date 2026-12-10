import Foundation
import MetalGraphicsLib
import ProfilerModel

/// The Stats tab: a table of every zone's numbers over the selected frames. Clicking a header
/// sorts; clicking a row selects that zone (its first occurrence in the selected frame).
final class StatsTab: SingleChildElement {
  private struct Key: Equatable {
    var capture: CaptureKey
    var sort: String
    var ascending: Bool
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
        return Key(capture: s.captureKey(), sort: s.statsSort, ascending: s.statsAscending)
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
    Text(String(format: "%.2f", value)).font(.body).lineLimit(1)
  }

  private static func build(_ box: Box) -> UIElement {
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
