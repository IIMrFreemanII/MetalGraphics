import Foundation
import MetalGraphicsLib
import ProfilerModel

/// The right panel: the selected zone's numbers, its statistics over the selected frames as a
/// histogram, its children, and the redraws in its frame. Rebuilt when the zone it shows changes.
final class ZoneInspector: SingleChildElement {
  static let width: Float = 300

  private let slot: SessionSlot<ZoneInspectorModel?>

  override init() {
    slot = SessionSlot(
      key: { ProfilerSession.shared.inspectorModel() },
      build: { Self.content(ProfilerSession.shared.inspectorModel()) })
    super.init()
    self.child = slot
  }

  private static func ms(_ value: Double) -> String {
    value >= 100 ? String(format: "%.0f ms", value) : value >= 1 ? String(format: "%.2f ms", value) : String(format: "%.3f ms", value)
  }

  private static func valueRow(_ label: String, _ value: String) -> UIElement {
    HStack(spacing: 8) {
      Text(label).font(.callout).foregroundColor(.secondaryLabel)
      Spacer()
      Text(value).font(.system(size: 12, design: .monospaced)).lineLimit(1)
    }
  }

  private static func section(_ title: String) -> UIElement {
    Text(title).font(.subheadline).foregroundColor(.secondaryLabel).padding(Inset(left: 0, top: 6, right: 0, bottom: 0))
  }

  static func content(_ model: ZoneInspectorModel?) -> UIElement {
    let session = ProfilerSession.shared
    let body: UIElement
    if let model {
      var items: [UIElement] = [
        HStack(spacing: 6) {
          Rectangle(.hue(model.hue)).frame(width: 8, height: 8)
          Text(model.name).font(.headline).lineLimit(1)
        },
        Text(model.path).font(.footnote).foregroundColor(.tertiaryLabel).lineLimit(2),
        valueRow("Duration", ms(model.durationMs)),
        valueRow("Self", ms(model.selfMs)),
        valueRow("Frame", model.frame.map { "#\($0)" } ?? "–"),
        valueRow("Thread", model.thread),
        section("Over \(model.frameCount) frames"),
        valueRow("Count", "\(model.count)"),
        valueRow("Mean", ms(model.meanMs)),
        valueRow("p95", ms(model.p95Ms)),
        valueRow("Max", ms(model.maxMs)),
        histogram(model),
      ]
      if !model.children.isEmpty {
        items.append(section("Children"))
        for child in model.children {
          // The click hands the selection over to the next turn: it rebuilds this list, so not while the row handles the click.
          let ref = child.ref
          items.append(
            ListRow(child.name, detail: ms(child.milliseconds), action: { deferred { session.selectZone(ref) } }).font(.callout))
        }
      }
      if !model.redraws.isEmpty {
        items.append(section("Redraws in this frame"))
        for redraw in model.redraws {
          items.append(
            ListRow(
              redraw.title, detail: redraw.detail, action: nil,
              content: { KindBadge(redraw.letter, color: redraw.letter == "L" ? .hue(.orange) : .hue(.blue)) }
            ).font(.callout))
        }
      }
      body = VStack(alignment: .leading, spacing: 6, content: elements(items))
    } else {
      body = Text("Click a zone in the timeline").font(.callout).foregroundColor(.secondaryLabel)
    }
    return VStack(alignment: .leading, spacing: 8) {
      Text("Zone").font(.headline)
      ScrollView {
        body.frame(maxWidth: .infinity, alignment: .topLeading)
      }
    }
    .padding(Inset(left: 14, top: 12, right: 14, bottom: 8))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  /// 16 bars of the zone's durations, from 0 to the longest, as tall as their counts.
  private static func histogram(_ model: ZoneInspectorModel) -> UIElement {
    let peak = max(model.histogram.max() ?? 0, 1)
    let height: Float = 44
    let bars: [UIElement] = model.histogram.map { count in
      VStack(spacing: 0) {
        Spacer()
        Rectangle(count == 0 ? .separator : .hue(model.hue, alpha: 0.8)).frame(height: count == 0 ? 1 : max(Float(count) / Float(peak) * height, 2))
      }.frame(maxWidth: .infinity)
    }
    return HStack(spacing: 2, content: elements(bars))
      .frame(height: height)
      .help("Durations of \(model.name), 0 to \(ms(model.maxMs))")
  }
}
