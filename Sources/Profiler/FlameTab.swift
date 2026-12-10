import Foundation
import ImmediateUI
import MetalGraphicsLib
import ProfilerModel

/// The Flame graph tab: the zones (or stack samples) of the selected frames merged by path into
/// one icicle. A click selects the zone, a double click shows only its subtree at full width.
final class FlameTab: SessionObserver {
  private let source: Picker
  private let selection: Text
  private let focus: Text
  private let reset: Button

  override init() {
    let session = ProfilerSession.shared
    source = Picker(
      "Source", selection: session.flameSource == .samples ? "Samples" : "Zones",
      onSelectionChange: Picker.adapt { (value: String) in session.setFlameSource(value == "Samples" ? .samples : .zones) }
    ) {
      Text("Zones").tag("Zones")
      Text("Samples").tag("Samples")
    }.pickerStyle(.segmented)
    selection = Text(session.selectionText).font(.footnote).foregroundColor(.secondaryLabel).lineLimit(1)
    focus = Text(session.flameFocusText).font(.footnote).foregroundColor(.tertiaryLabel).lineLimit(1)
    reset = Button("Reset") { session.setFlameFocus(nil) }.buttonStyle(.borderless).disabled(session.flameFocus == nil)
    super.init()
    let header = HStack(spacing: 10) {
      source.frame(width: 250)
      selection
      focus
      Spacer()
      // Keeps its one line in a narrow panel (the tab docked beside another); the texts give way.
      reset.fixedSize()
    }.padding(Inset(left: 14, top: 6, right: 14, bottom: 6))
    self.child = VStack(spacing: 0) {
      header
      SessionRegion(Self.frame).help("Flame graph panel").frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.sessionDidChange(context)
  }

  override func sessionDidChange(_ context: UIContext) {
    let s = ProfilerSession.shared
    source.setSelection(s.flameSource == .samples ? "Samples" : "Zones", context)
    selection.setText(s.selectionText, context)
    focus.setText(s.flameFocusText, context)
    reset.setDisabled(s.flameFocus == nil, context)
  }

  /// One frame of the graph, from the session's cached rows; clicks go back to the session.
  static func frame(_ ui: ImmediateContext, _ s: ProfilerSession) {
    let model = s.flameModel()
    guard model.rows.count > 0 else {
      ui.vstack(.fill().alignment(.center)) {
        ui.text(model.isSamples ? "No stack samples in these frames" : "No zones in these frames", role: .callout, color: .secondaryLabel)
        ui.text(
          model.isSamples ? "Record with the sampler on (Record ▸ options) to see where time goes." : "Record a profiling build, or open a capture.",
          role: .footnote, color: .tertiaryLabel)
      }
      return
    }
    let selected = s.flameSelectedIndex(model)
    ui.scroll("Flame rows", axis: .vertical, .fill()) {
      let result = ui.flameGraph("Flame graph", nodes: model.nodes, selected: selected)
      if result.clicked >= 0, result.clicked < model.rows.count, !model.isSamples {
        let row = model.rows[result.clicked]
        if !row.path.isEmpty { s.selectZone(named: row.name, in: s.selectedFrame) }
      }
      if result.doubleClicked >= 0, result.doubleClicked < model.rows.count {
        let row = model.rows[result.doubleClicked]
        s.setFlameFocus(row.path.isEmpty ? nil : row.path)
      }
    }
  }
}
