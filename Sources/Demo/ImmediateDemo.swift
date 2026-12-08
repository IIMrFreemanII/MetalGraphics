import Foundation
import ImmediateUI
import Synchronization

/// The Demo's immediate-mode window (`AppScenes.immediate`): the same kind of screen as the
/// retained pages, written as one closure that runs every frame. A counter, a live frame counter
/// and a scrolling list. Its state is plain values; the window's thread is the only writer.
enum ImmediateDemo {
  /// What the window shows, read by `demo.immediateState`.
  static let clicks = Atomic<Int>(0)
  /// The form's values: written on the window's thread, read by `demo.immediateState`.
  static let form = Mutex(Form())

  struct Form: Sendable {
    var name = ""
    var notifications = true
    var volume: Float = 0.5
  }

  static func frame(_ ui: ImmediateContext) {
    let theme = ui.theme
    ui.vstack(.padding(theme.spacing.lg).spacing(theme.spacing.md).fill().alignment(.topLeading)) {
      ui.text("Immediate mode", role: .title2)
      ui.text("This window's UI is one closure, run every frame it is woken.", color: .secondaryLabel)
      ui.hstack(.spacing(theme.spacing.sm)) {
        if ui.button("Increment") { clicks.add(1, ordering: .relaxed) }
        if ui.button("Reset") { clicks.store(0, ordering: .relaxed) }
        ui.text("Clicks: \(clicks.load(ordering: .relaxed))")
      }
      var form = Self.form.withLock { $0 }
      ui.hstack(.spacing(theme.spacing.md)) {
        ui.textField("Name", text: &form.name, prompt: "Your name", .frame(width: 180))
        ui.toggle("Notifications", isOn: &form.notifications)
      }
      ui.slider("Volume", value: &form.volume, in: 0...1, .frame(width: 240))
      Self.form.withLock { $0 = form }
      ui.divider()
      ui.scroll("rows", .background(.controlBackground).cornerRadius(theme.radii.md)) {
        ui.vstack(.alignment(.leading).padding(theme.spacing.sm)) {
          for i in 0..<100 {
            ui.id(index: i) {
              ui.hstack(.frame(height: 22).spacing(theme.spacing.sm)) {
                ui.rect(.accent, .frame(width: 12, height: 12).cornerRadius(theme.radii.xs))
                ui.text("Row \(i)", .frame(width: 120, alignment: .leading))
                ui.text("detail \(i * 7)", color: .secondaryLabel)
              }
            }
          }
        }
      }
    }
  }
}
