import Foundation
import MetalGraphicsLib

/// The Profiler window's panels in a dock: the frames and timeline over the tabs, the zone
/// inspector beside both. A sash between each pair resizes them (drag it; the layout is written
/// once, on release, and saved with the dock layout). The panels draw their own headers, so the
/// dock shows no tab bars, and none can be closed.
enum ProfilerDock {
  static let host = "main"
  static let timelineKind = "timeline"
  static let detailsKind = "details"
  static let inspectorKind = "inspector"
  /// By default the tabs take this share of the height, and the inspector of the width.
  static let defaultDetails: Float = 0.4
  static let defaultInspector: Float = 0.26
  /// The shares `profiler.panels` accepts.
  static let sizes: ClosedRange<Float> = 0.1...0.9

  static let space = DockSpace(name: "profiler", kinds: [
    DockPanelKind(timelineKind, title: "Timeline", showsBar: false, closable: false) { _ in
      VStack(spacing: 0) {
        FramesView()
        Rectangle(.separator).frame(height: 0.5)
        TimelineView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    },
    DockPanelKind(detailsKind, title: "Details", showsBar: false, closable: false) { _ in BottomDock() },
    DockPanelKind(inspectorKind, title: "Zone", showsBar: false, closable: false) { _ in ZoneInspector() },
  ]) {
    var layout = DockLayout()
    let timeline = layout.addPanel(kind: timelineKind, title: "Timeline")
    let details = layout.addPanel(kind: detailsKind, title: "Details")
    let inspector = layout.addPanel(kind: inspectorKind, title: "Zone")
    layout.hosts = [DockHost(id: host, root: .row([
      .column([.group([timeline]), .group([details])], fractions: [1 - defaultDetails, defaultDetails]),
      .group([inspector]),
    ], fractions: [1 - defaultInspector, defaultInspector]))]
    return layout
  }

  /// The row (the inspector's width) and the column in it (the tabs' height), as the default
  /// layout makes them; nil if the layout no longer has that shape.
  private static func splits() -> (row: DockSplit, column: DockSplit)? {
    guard case .split(let row)? = space.layout.host(host)?.root, row.children.count == 2,
          case .split(let column) = row.children[0], column.children.count == 2 else { return nil }
    return (row, column)
  }

  /// The tabs' share of the height and the inspector's share of the width.
  static var panelSizes: (details: Float, inspector: Float) {
    guard let (row, column) = splits() else { return (defaultDetails, defaultInspector) }
    return (column.fractions[1], row.fractions[1])
  }

  /// Gives the tabs `details` of the height and the inspector `inspector` of the width, each
  /// left alone when nil: what dragging the sashes does.
  static func setPanelSizes(details: Float?, inspector: Float?) {
    guard let (row, column) = splits() else { return }
    if let details { space.setFractions([1 - details, details], of: column.id) }
    if let inspector { space.setFractions([1 - inspector, inspector], of: row.id) }
  }
}
