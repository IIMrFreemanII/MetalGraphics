import Foundation
import MetalGraphicsLib
import ProfilerModel

/// The sheet over the window: the profiling builds running now to attach to, and the apps this
/// checkout can build with profiling and launch.
final class AttachSheet: SessionObserver {
  private let commandText = Text("").font(.system(size: 11, design: .monospaced)).foregroundColor(.tertiaryLabel).lineLimit(2)
  private var rows: [(row: ListRow, target: ProfilerTarget)] = []
  private var chosen: ProfilerTarget?

  override init() {
    let s = ProfilerSession.shared
    super.init()
    let targets = s.targets()
    chosen = targets.first
    let running: [UIElement] = targets.isEmpty
      ? [Text("No profiling builds are running.").font(.callout).foregroundColor(.tertiaryLabel)]
      : targets.map { target in
        let row = ListRow(
          "\(target.app)", detail: "pid \(target.pid) · \(target.configuration)", selected: target == chosen, action: nil,
          content: { KindBadge(String(target.app.prefix(1)), color: KindBadge.color(forLetter: String(target.app.prefix(1)))) })
        rows.append((row, target))
        return row
      }
    for entry in rows {
      entry.row.action = { [unowned self] in self.choose(entry.target) }
    }
    let appOptions: [UIElement] = Launcher.apps.map { Text($0).tag($0) }
    let appPicker = Picker(
      "App", selection: s.launchApp, onSelectionChange: Picker.adapt { (value: String) in s.setLaunch(app: value) }
    , content: elements(appOptions)).pickerStyle(.menu)
    let configurationPicker = Picker(
      "Configuration", selection: s.launchConfiguration,
      onSelectionChange: Picker.adapt { (value: String) in s.setLaunch(configuration: value) }
    ) {
      Text("Debug").tag("debug")
      Text("Release").tag("release")
    }.pickerStyle(.segmented)
    let samplerToggle = Toggle("Stack sampler", isOn: s.launchSampler, onIsOnChange: { s.setLaunch(sampler: $0) })
    self.child = VStack(alignment: .leading, spacing: 10) {
      Text("Attach to an App").font(.headline)
      Text("A profiling build serves a socket while it runs. Attach to one that is running, or build one here and launch it.")
        .font(.callout).foregroundColor(.secondaryLabel).lineLimit(3)
      Text("Running").font(.subheadline).foregroundColor(.secondaryLabel)
      VStack(alignment: .leading, spacing: 2, content: elements(running))
      Text("Launch").font(.subheadline).foregroundColor(.secondaryLabel)
      appPicker
      configurationPicker
      samplerToggle
      commandText
      HStack(spacing: 8) {
        Spacer()
        Button("Cancel") { s.setAttachSheet(false) }
        Button("Build & Launch") {
          s.setAttachSheet(false)
          s.launch(app: s.launchApp, configuration: s.launchConfiguration, sampler: s.launchSampler)
        }
        Button("Attach") { [unowned self] in
          s.setAttachSheet(false)
          if let target = self.chosen {
            inBackground { try s.attach(target) }
          }
        }.buttonStyle(.borderedProminent)
      }
    }
    .frame(width: 460)
  }

  private func choose(_ target: ProfilerTarget) {
    guard let context else { return }
    chosen = target
    for entry in rows { entry.row.setSelected(entry.target == target, context) }
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.sessionDidChange(context)
  }

  override func sessionDidChange(_ context: UIContext) {
    let s = ProfilerSession.shared
    let (app, configuration) = s.withLock { (s.launchApp, s.launchConfiguration) }
    commandText.setText(Launcher.commandLine(app: app, configuration: configuration), context)
  }
}
