import Foundation
import ImmediateUI
import MetalGraphicsLib
import ProfilerModel
import ProfilerRuntime

/// The Redraws tab: the window's element tree shaded by how often each element laid out, drew
/// or redrew in the selected frames, a wireframe of the window shaded the same way, and, for the
/// selected element, why it redrew. Clicking a row or a rectangle selects the element.
final class RedrawsTab: SingleChildElement {
  private struct Key: Equatable {
    var capture: CaptureKey
    var frame: Int?
    var metric: RedrawMetric
    var element: UInt64?
  }

  static let treeWidth: Float = 300
  static let trailWidth: Float = 280

  private let slot: DockSlot<Key>

  override init() {
    slot = DockSlot(
      key: {
        let s = ProfilerSession.shared
        return s.withLock { Key(capture: s.captureKey(), frame: s.selectedFrame, metric: s.redrawMetric, element: s.selectedElement) }
      },
      build: { Self.build() })
    super.init()
    self.child = slot
  }

  /// The tint of an element with `value` of `peak`: a faint wash for none, up to strong.
  static func tint(_ value: Int, peak: Int) -> float4 {
    let share = peak > 0 ? Float(value) / Float(peak) : 0
    return .hue(.orange, alpha: 0.08 + 0.62 * share)
  }

  private static func build() -> UIElement {
    let s = ProfilerSession.shared
    let model = s.redrawModel()
    guard !model.rows.isEmpty || !model.extra.isEmpty else {
      return emptyTab("No redraws recorded", "Record a profiling build with the element tree on, or open a capture.")
    }
    let (metric, selected) = s.withLock { (s.redrawMetric, s.selectedElement) }
    let separator = 0.5 as Float
    return HStack(spacing: 0) {
      tree(model, metric: metric, selected: selected).frame(width: treeWidth).frame(maxHeight: .infinity)
      Rectangle(.separator).frame(width: separator)
      SessionRegion(Self.wireframe).help("Wireframe panel").frame(maxWidth: .infinity, maxHeight: .infinity)
      Rectangle(.separator).frame(width: separator)
      trail(model, selected: selected).frame(width: trailWidth).frame(maxHeight: .infinity)
    }
  }

  // MARK: Tree

  private static func swatch(_ value: Int, peak: Int) -> UIElement {
    Rectangle(.clear).frame(width: 10, height: 10).background(tint(value, peak: peak), in: UIShape.rect(cornerRadius: 2))
  }

  private static func row(_ r: RedrawRow, _ model: RedrawModel, metric: RedrawMetric, selected: UInt64?) -> UIElement {
    let value = r.value(metric)
    let element = r.element
    return ListRow(
      r.type, detail: value > 0 ? "\(value)" : nil, selected: selected == element, indent: Float(r.depth) * 12,
      action: { deferred { ProfilerSession.shared.selectElement(element) } },
      content: { swatch(value, peak: model.peak) }
    ).font(.callout).help(r.label.isEmpty ? r.type : "\(r.type) “\(r.label)”")
  }

  private static func tree(_ model: RedrawModel, metric: RedrawMetric, selected: UInt64?) -> UIElement {
    var items: [UIElement] = model.rows.map { row($0, model, metric: metric, selected: selected) }
    if !model.extra.isEmpty {
      items.append(Text("Not in the tree").font(.subheadline).foregroundColor(.secondaryLabel).padding(Inset(left: 8, top: 8, right: 0, bottom: 2)))
      items.append(contentsOf: model.extra.map { row($0, model, metric: metric, selected: selected) })
    }
    let picker = Picker(
      "Metric", selection: metric.title,
      onSelectionChange: Picker.adapt { (value: String) in
        guard let metric = RedrawMetric.allCases.first(where: { $0.title == value }) else { return }
        deferred { ProfilerSession.shared.setRedrawMetric(metric) }
      }
    ) {
      Text("Layout").tag("Layout")
      Text("Draw").tag("Draw")
      Text("Redraws").tag("Redraws")
    }.pickerStyle(.segmented)
    return VStack(alignment: .leading, spacing: 6) {
      picker
      ScrollView {
        VStack(alignment: .leading, spacing: 0, content: elements(items)).frame(maxWidth: .infinity, alignment: .topLeading)
      }
    }.padding(Inset(left: 8, top: 8, right: 8, bottom: 4))
  }

  // MARK: Wireframe

  /// One frame of the window's wireframe: each element's rectangle, tinted by its count, the
  /// selected one outlined in the accent colour.
  static func wireframe(_ ui: ImmediateContext, _ s: ProfilerSession) {
    let model = s.redrawModel()
    let (metric, selected) = s.withLock { (s.redrawMetric, s.selectedElement) }
    guard !model.rows.isEmpty else {
      ui.vstack(.fill().alignment(.center)) {
        ui.text("No element tree for this window", role: .callout, color: .secondaryLabel)
      }
      return
    }
    // One unit is a point of the window; a screen point is `1 / scale` units.
    let rect = ui.lastRect("Window wireframe")
    let scale = max(rect.map { min($0.z / model.size.x, $0.w / model.size.y) } ?? 0.3, 0.01)
    var clicked: UInt64?
    ui.canvas("Window wireframe", width: model.size.x, height: model.size.y, mode: .fit, .fill()) { c in
      for row in model.rows where row.frame.z > 0 && row.frame.w > 0 {
        let origin = float2(row.frame.x, row.frame.y)
        let size = float2(row.frame.z, row.frame.w)
        let fill = c.rect(origin: origin, size: size, cornerRadius: 2).fill(RedrawsTab.tint(row.value(metric), peak: model.peak))
        if fill.clicked { clicked = row.element }
        c.rect(origin: origin, size: size, cornerRadius: 2).stroke(.separator, lineWidth: 1 / scale)
      }
      // The outline last, so no neighbour covers it.
      if let selected, let row = model.rows.first(where: { $0.element == selected }) {
        c.rect(origin: float2(row.frame.x, row.frame.y), size: float2(row.frame.z, row.frame.w), cornerRadius: 2)
          .stroke(.accent, lineWidth: 1.5 / scale)
      }
    }
    if let clicked { s.selectElement(clicked) }
  }

  // MARK: Trail

  private static func causeKind(_ flags: ProfilerRedrawFlags, kind: String) -> String {
    if flags.contains(.state) { return "state write" }
    if flags.contains(.animation) { return "animation" }
    if flags.contains(.fromChild) { return "from a child" }
    return kind
  }

  private static func trail(_ model: RedrawModel, selected: UInt64?) -> UIElement {
    let s = ProfilerSession.shared
    guard let selected, let row = (model.rows + model.extra).first(where: { $0.element == selected }) else {
      return VStack(alignment: .leading, spacing: 4) {
        Text("Why it redrew").font(.headline)
        Text("Select an element to see what invalidated it").font(.callout).foregroundColor(.secondaryLabel)
      }.padding(Inset(left: 14, top: 12, right: 14, bottom: 8)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    let trail = s.withLock { Array(s.capture.redrawTrail(element: selected, s.frameRange).prefix(100)) }
    let items: [UIElement] = trail.map { entry in
      let letter = entry.kind == "layout" ? "L" : "R"
      return ListRow(
        entry.cause.isEmpty ? "unknown" : entry.cause, subtitle: causeKind(entry.flags, kind: entry.kind),
        detail: "\(entry.frame.map { "#\($0)" } ?? "–") · \(entry.kind)", height: 38, spacing: 8,
        content: { KindBadge(letter, color: letter == "L" ? .hue(.blue) : .hue(.orange)) })
    }
    return VStack(alignment: .leading, spacing: 4) {
      Text("Why it redrew").font(.headline)
      HStack(spacing: 6) {
        Text(row.type).font(.callout)
        Text("\(row.count) redraws · \(row.layouts) layout · \(row.renders) draw").font(.footnote).foregroundColor(.secondaryLabel).lineLimit(1)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 0, content: elements(items)).frame(maxWidth: .infinity, alignment: .topLeading)
      }
    }.padding(Inset(left: 14, top: 12, right: 14, bottom: 4)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}
