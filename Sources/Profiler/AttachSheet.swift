import Foundation
import MetalGraphicsLib
import ProfilerModel

/// The sheet over the window: the profiling builds running now to attach to, and the apps this
/// checkout can build with profiling and launch.
final class AttachSheet: SessionObserver {
  private let commandText = Text("").font(.system(size: 11, design: .monospaced)).foregroundColor(.tertiaryLabel).lineLimit(2)
  private var rows: [(row: ListRow, target: ProfilerTarget)] = []
  private var chosen: ProfilerTarget?
  /// Controlled by the session: a click reports the choice, `sessionDidChange` shows it.
  private let appPicker: Picker
  private let configurationPicker: Picker
  private let samplerToggle: Toggle

  override init() {
    let s = ProfilerSession.shared
    let appOptions: [UIElement] = Launcher.apps.map { Text($0).tag($0) }
    appPicker = Picker(
      "App", selection: s.launchApp, onSelectionChange: Picker.adapt { (value: String) in s.setLaunch(app: value) }
    , content: elements(appOptions)).pickerStyle(.menu)
    configurationPicker = Picker(
      "Configuration", selection: s.launchConfiguration,
      onSelectionChange: Picker.adapt { (value: String) in s.setLaunch(configuration: value) }
    ) {
      Text("Debug").tag("debug")
      Text("Release").tag("release")
    }.pickerStyle(.segmented)
    samplerToggle = Toggle("Stack sampler", isOn: s.launchSampler, onIsOnChange: { s.setLaunch(sampler: $0) })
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
    // With nothing running, building is the way forward; with a build running, attaching to it.
    let nothingRunning = targets.isEmpty
    let launchButton = Button("Build & Launch") {
      s.setAttachSheet(false)
      let (app, configuration, sampler) = s.withLock { (s.launchApp, s.launchConfiguration, s.launchSampler) }
      s.launch(app: app, configuration: configuration, sampler: sampler)
    }
    let attachButton = Button("Attach") { [unowned self] in
      s.setAttachSheet(false)
      if let target = self.chosen {
        inBackground { try s.attach(target) }
      }
    }.disabled(nothingRunning)
    _ = (nothingRunning ? launchButton : attachButton).buttonStyle(.borderedProminent)
    self.child = SheetLayout(title: "Attach to an App") {
      Text("A profiling build serves a socket while it runs. Attach to one that is running, or build one here and launch it.")
        .font(.callout).foregroundColor(.secondaryLabel).lineLimit(3)
      Text("Running").font(.subheadline).foregroundColor(.secondaryLabel)
      VStack(alignment: .leading, spacing: 2, content: elements(running))
      Text("Launch").font(.subheadline).foregroundColor(.secondaryLabel)
      appPicker
      configurationPicker
      samplerToggle
      commandText
    } actions: {
      Button("Cancel", role: .cancel) { s.setAttachSheet(false) }
      launchButton
      attachButton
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
    let (app, configuration, sampler) = s.withLock { (s.launchApp, s.launchConfiguration, s.launchSampler) }
    appPicker.setSelection(app, context)
    configurationPicker.setSelection(configuration, context)
    samplerToggle.setIsOn(sampler, context)
    commandText.setText(Launcher.commandLine(app: app, configuration: configuration), context)
  }
}
