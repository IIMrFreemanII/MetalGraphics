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
    var about = false
    /// The inspector shown in a window of its own (`presentInWindow`).
    var inspector = false
    var level = 1
    var tint = float4(0.2, 0.45, 0.9, 1)  // design: the demo's sample colour, data not UI
    var due = Date(timeIntervalSinceReferenceDate: 800_000_000)
  }

  private static let levels: [ImText] = ["Easy", "Normal", "Hard"]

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
      ui.menu("Actions") {
        if ui.menuItem("Add Ten") { clicks.add(10, ordering: .relaxed) }
        ui.menuDivider()
        if ui.menuItem("About") { form.about = true }
      }
      ui.sheet("about", isPresented: form.about, onDismiss: { form.about = false }) {
        ui.vstack(.spacing(theme.spacing.md).frame(width: 280)) {
          ui.text("Immediate mode", role: .headline)
          ui.text("Drawn by a closure that runs every frame the window is woken.", color: .secondaryLabel)
          if ui.button("Close") { form.about = false }
        }
      }
      // A presentation in a window of its own: its content runs in that window's frames, read
      // through the shared form.
      if ui.button("Inspector Window") { form.inspector = true }
      ui.presentInWindow(
        "Inspector", kind: .sheet, isPresented: form.inspector, style: .floating, title: "Inspector",
        onDismiss: { form.inspector = false },
        content: { ui in
          let values = Self.form.withLock { $0 }
          ui.vstack(.padding(ui.theme.spacing.lg).spacing(ui.theme.spacing.sm).frame(width: 260).alignment(.leading)) {
            ui.text("Inspector", role: .headline)
            ui.text("Name: \(values.name)")
            ui.text("Clicks: \(clicks.load(ordering: .relaxed))")
            if ui.button("Add One") { clicks.add(1, ordering: .relaxed) }
          }
        }
      )
      ui.hstack(.spacing(theme.spacing.md)) {
        ui.textField("Name", text: &form.name, prompt: "Your name", .frame(width: 180))
        ui.toggle("Notifications", isOn: &form.notifications)
      }
      ui.slider("Volume", value: &form.volume, in: 0...1, .frame(width: 240))
      // The pickers: a menu, a colour well and a date, each found by its label.
      ui.hstack(.spacing(theme.spacing.lg)) {
        ui.picker("Level", selection: &form.level, count: 3, .frame(width: 180), title: { Self.levels[$0] })
        ui.colorPicker("Tint", color: &form.tint, .frame(width: 120))
        ui.datePicker("Due", date: &form.due, .frame(width: 300))
      }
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
