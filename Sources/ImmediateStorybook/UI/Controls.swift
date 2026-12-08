import Foundation
import ImmediateUI
import MetalGraphicsCore

/// The Controls panel: a form with one row per arg of the shown story's component, each edited
/// with the widget its control kind asks for. An edit starts the story afresh (`revision`),
/// except a text: the field typed in keeps its focus, and the story reads the same args.
enum ControlsPanel {
  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let catalog = Catalog.shared
    let args = catalog.components[s.component].args
    ui.id("controls") {
      ui.scroll("controls.scroll", .fill()) {
        ui.form {
          ui.section {
            for i in 0 ..< Int(args.count) {
              let type = catalog.argTypes[Int(args.start) + i]
              ui.id(index: i) {
                ui.formRow(type.name) { control(ui, &s, type, i) }
              }
            }
          }
        }
      }
    }
  }

  private static func control(_ ui: ImmediateContext, _ s: inout StorybookState, _ type: ArgType, _ i: Int) {
    let catalog = Catalog.shared
    let theme = ui.theme
    switch type.control {
    case .text, .lines:
      var text = s.args[text: i]
      if ui.textField(type.name, text: &text, prompt: .empty, .frame(width: 260)) {
        s.args[text: i] = text
        s.edited(rebuild: false)
      }
    case .bool:
      var on = s.args[bool: i]
      if ui.toggle(.empty, isOn: &on, .help(type.name)) {
        s.args[bool: i] = on
        s.edited(rebuild: true)
        ui.requestFrame()
      }
    case .number(let lo, let hi, let step):
      var value = s.args[float: i]
      ui.hstack(.spacing(theme.spacing.md)) {
        if ui.slider(.empty, value: &value, in: lo ... hi, step: step, .frame(width: 180).help(type.name)) {
          s.args[float: i] = value
          s.edited(rebuild: true)
          ui.requestFrame()
        }
        ui.text("\(value, precision: step >= 1 ? 0 : 2)", role: .mono, color: .secondaryLabel, .frame(width: 40, alignment: .trailing))
      }
    case .options(let range):
      var index = s.args[option: i]
      let few = range.count <= 4
      // The title closure is written at the call: kept in a `let` first, it is boxed on the heap every frame.
      if ui.picker(.empty, selection: &index, count: Int(range.count), style: few ? .segmented : .menu,
                   few ? .help(type.name) : .frame(width: 200).help(type.name),
                   title: { ImText(catalog.optionNames[Int(range.start) + $0]) }) {
        s.args[option: i] = index
        s.edited(rebuild: true)
        ui.requestFrame()
      }
    case .date:
      var date = s.args[date: i]
      if ui.datePicker(.empty, date: &date, .help(type.name)) {
        s.args[date: i] = date
        s.edited(rebuild: true)
        ui.requestFrame()
      }
    case .color:
      var color = s.args[color: i]
      if ui.colorWell(.empty, color: &color, .help(type.name)) {
        s.args[color: i] = color
        s.edited(rebuild: true)
        ui.requestFrame()
      }
    }
  }
}

extension StorybookState {
  /// The args were edited in Controls: the canvas shows them (started afresh unless `rebuild`
  /// is false, for a text), the story's write-back detection starts from them, and they are kept.
  mutating func edited(rebuild: Bool) {
    self.previous = self.args
    if rebuild { self.revision += 1 }
    self.storeArgs()
  }
}
