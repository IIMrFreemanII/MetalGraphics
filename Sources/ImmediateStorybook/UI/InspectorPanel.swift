import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// What the Inspector shows: a flat copy of the story capture's nodes, taken by the canvas while
/// the panel is on screen, and the labels as strings (made only when the nodes changed). The
/// copy's arrays keep their capacity, so a steady frame allocates nothing. Touched only under
/// `Store.state`.
final class InspectorModel: @unchecked Sendable {
  var snapshot = NodeSnapshot()
  /// Per node of `snapshot`: its label.
  private(set) var labels: [String] = []
  /// The row whose rect the canvas outlines.
  var selection: Int?
  /// The `StorybookState.revision` the snapshot is of: a new story clears the selection.
  var revision = -1
  private var bytes: [UInt8] = []
  private var ranges: [Range<Int32>] = []
  private var rects: [float4] = []

  var count: Int { self.snapshot.count }

  /// After the snapshot was taken: rebuilds `labels` when the nodes' labels differ from last time.
  /// True when the nodes differ at all (a label or a frame): the snapshot is of the frame before,
  /// so the caller asks for one more to catch up with the story.
  @discardableResult
  func refresh() -> Bool {
    let s = self.snapshot
    let same = s.count == self.labels.count && s.rect == self.rects
    if same, s.labelBytes == self.bytes, s.labelRange == self.ranges { return false }
    self.rects.removeAll(keepingCapacity: true)
    self.rects.append(contentsOf: s.rect)
    if s.labelBytes == self.bytes, s.labelRange == self.ranges, s.count == self.labels.count { return true }
    self.bytes.removeAll(keepingCapacity: true)
    self.bytes.append(contentsOf: s.labelBytes)
    self.ranges.removeAll(keepingCapacity: true)
    self.ranges.append(contentsOf: s.labelRange)
    self.labels = (0 ..< s.count).map { s.label($0) }
    if let selection, selection >= s.count { self.selection = nil }
    return true
  }

  /// The selected node's rect, if there is one (x, y, width, height, window points).
  var selectedRect: float4? {
    guard let i = self.selection, i < self.snapshot.count else { return nil }
    return self.snapshot.rect[i]
  }
}

/// The Inspector panel: the story's nodes as a tree, each with its kind, label and frame; a click
/// outlines it on the canvas. The canvas takes the snapshot (it must be at the capture's id
/// nesting) while this panel was drawn last frame.
enum InspectorPanel {
  static let rowHeight: Float = 22
  static let kindNames: [ImText] = [
    "root", "vstack", "hstack", "zstack", "spacer", "text", "shape", "scroll", "list", "divider", "icon", "custom",
    "image", "canvas", "fits",
  ]

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    s.inspectorWanted = true
    // The canvas snapshots from next frame on.
    if !s.snapshotWanted { ui.requestFrame() }
    let model = s.inspector
    let theme = ui.theme
    let count = model.count
    ui.id("inspector") {
      ui.vstack(.fill().alignment(.topLeading)) {
        ui.hstack(.frame(maxWidth: .infinity).padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs).alignment(.leading)) {
          ui.text("\(count) nodes", role: .footnote, color: .secondaryLabel)
          ui.spacer()
          if count > 0 { ui.text("Click a row to outline it on the canvas", role: .footnote, color: .tertiaryLabel) }
        }
        ui.divider()
        if count == 0 {
          ui.vstack(.fill().alignment(.center)) {
            ui.text(s.mode == 1 ? "The Inspector shows the canvas, not the docs." : "Nothing to inspect.", role: .footnote, color: .secondaryLabel)
          }
        } else {
          var selection = model.selection
          let changed = ui.outline(
            "inspector.tree", count: count,
            depth: { Int(model.snapshot.depth[$0]) },
            hasChildren: { $0 + 1 < count && model.snapshot.depth[$0 + 1] > model.snapshot.depth[$0] },
            isExpanded: { _ in true }, selection: &selection, rowHeight: rowHeight, .fill(), onToggle: { _ in }
          ) { i in
            ui.hstack(.spacing(theme.spacing.sm).alignment(.leading)) {
              ui.text(kindNames[Int(model.snapshot.kind[i].rawValue)], role: .monoSmall, color: .secondaryLabel, lineLimit: 1, .frame(width: 56, alignment: .leading))
              if !model.labels[i].isEmpty { ui.text(ImText(model.labels[i]), lineLimit: 1) }
              ui.spacer()
              let r = model.snapshot.rect[i]
              ui.text("\(r.x, precision: 0), \(r.y, precision: 0)  \(r.z, precision: 0)×\(r.w, precision: 0)", role: .monoSmall, color: .secondaryLabel, lineLimit: 1)
            }
          }
          if changed { model.selection = selection }
        }
      }
    }
  }
}
