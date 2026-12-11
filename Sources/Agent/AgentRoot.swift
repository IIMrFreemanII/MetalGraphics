import AppKit
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import simd

/// The Agent window: the apps serving an agent link in a sidebar (click one to work on it) with the
/// connection's status under them, and the connected app's chat beside them, the chat panel the
/// apps used to dock, driving the app over the link. No board draws the Agent app yet; it is made
/// of the Components board's sidebar, links and chat panel. Built and updated on the window's
/// thread from `AgentAppModel.view`.
final class AgentRoot: SingleChildElement {
  private let appsList: VStack
  private let statusText = Text("").font(.subheadline).foregroundColor(.secondaryLabel).lineLimit(nil)
  private let detail = AgentDetailSlot()
  private let title: NavigationTitleElement
  private weak var context: UIContext?
  private var shown = AgentAppModel.View()

  override init() {
    let view = AgentAppModel.view
    let rows = Self.rows(view)
    let content: () -> [UIElement] = { rows }
    appsList = VStack(alignment: .leading, spacing: 0, content: content)
    title = detail.frame(maxWidth: .infinity, maxHeight: .infinity).navigationTitle(view.connected ?? "Agent")
    super.init()
    shown = view
    statusText.text = view.status
    detail.child = Self.content(view)
    child = NavigationSplitView {
      SidebarTitle("Agent")
      appsList
      Spacer()
      statusText.padding(Inset(left: 10, top: 8, right: 10, bottom: 12))
    } detail: {
      title
    }
  }

  static func rows(_ view: AgentAppModel.View) -> [UIElement] {
    var rows: [UIElement] = []
    if view.launchable.isEmpty {
      rows.append(Text("No apps").font(.callout).foregroundColor(.tertiaryLabel).padding(Inset(left: 10, top: 4, right: 10, bottom: 4)))
    }
    for app in view.launchable {
      guard let pid = app.pid else { continue }
      let isConnected = view.connectedApps.contains(app.app)
      let link = SidebarLink(app.app, icon: isConnected ? .checkmark : nil, selected: view.connected == app.app) {
        Task { @MainActor in try? AgentAppModel.shared.connect(app: app.app) }
      }.help("Work on \(app.app) (process \(pid))" + (isConnected ? " · connected" : ""))
      if isConnected {
        rows.append(link.contextMenu {
          MenuItem("Disconnect") { Task { @MainActor in AgentAppModel.shared.disconnect(app: app.app) } }
        })
      } else {
        rows.append(link)
      }
    }
    let stopped = view.launchable.filter { $0.pid == nil }
    if !stopped.isEmpty {
      rows.append(Text("Not running").font(.subheadline).foregroundColor(.tertiaryLabel)
        .padding(Inset(left: 10, top: 10, right: 10, bottom: 2)))
      for app in stopped {
        let link = SidebarLink(app.app) {
          Task { @MainActor in try? await AgentAppModel.shared.launch(app: app.app) }
        }.help("Launch \(app.app): build it and start it" + (app.folder.map { " (in \($0))" } ?? ""))
        if app.folder != nil {
          rows.append(link.contextMenu {
            MenuItem("Forget") { Task { @MainActor in AgentAppModel.shared.forgetApp(app.app) } }
          })
        } else {
          rows.append(link)
        }
      }
    }
    // An app in a package of its own, beside the library: pick its folder once.
    rows.append(SidebarLink("Add App Folder…", icon: .folder) {
      Task { @MainActor in AgentRoot.chooseAppFolder() }
    }.help("Add the apps of a Swift package in another folder"))
    if !view.sweeps.isEmpty {
      rows.append(Text("Sweeps").font(.subheadline).foregroundColor(.tertiaryLabel)
        .padding(Inset(left: 10, top: 10, right: 10, bottom: 2)))
      for sweep in view.sweeps {
        let paused = sweep.state == AgentSweepRun.State.paused.rawValue
        let link = SidebarLink("\(sweep.title) · \(sweep.done)/\(sweep.total) · $\(String(format: "%.2f", sweep.spentUSD))") {
          Task { @MainActor in AgentAppModel.shared.showSweep(app: sweep.app, chatID: sweep.chatID) }
        }.help("\(sweep.app): \(sweep.state)")
        rows.append(link.contextMenu {
          MenuItem(paused ? "Resume" : "Pause") {
            Task { @MainActor in
              guard let sweeper = AgentAppModel.shared.connections.first(where: { $0.app.app == sweep.app })?.sweeper else { return }
              if paused { sweeper.resume(sweep.runID) } else { sweeper.pause(sweep.runID) }
            }
          }
          MenuItem("Cancel") {
            Task { @MainActor in
              AgentAppModel.shared.connections.first(where: { $0.app.app == sweep.app })?.sweeper.cancel(sweep.runID)
            }
          }
        })
      }
    }
    return rows
  }

  /// "Add App Folder…": a folder panel (answerable through automation's `native dialog`), then
  /// `addApps(folder:)`.
  @MainActor static func chooseAppFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Add"
    panel.message = "Choose the folder of an app's Swift package."
    AutomationFileDialogs.begin(panel) { urls in
      guard let folder = urls?.first else { return }
      Task { @MainActor in
        do { try await AgentAppModel.shared.addApps(folder: folder) } catch {
          AgentAppModel.shared.lastFailure = "\(folder.lastPathComponent): \(error)"
        }
      }
    }
  }

  static func content(_ view: AgentAppModel.View) -> UIElement {
    if let panel = view.panel { return ChatPanel(host: panel) }
    let spacing = Theme.current.spacing
    return VStack(alignment: .center, spacing: spacing.sm) {
      Text("No app connected").font(.headline)
      Text(!view.launchable.isEmpty
           ? "Pick an app on the left: a running one connects, one that is not running is built and started first."
           : view.apps.isEmpty
           ? "Launch a debug build of the Storybook or the Renderer: it serves an agent link, and it shows up on the left."
           : "Pick an app on the left to work on it.")
        .font(.callout).foregroundColor(.secondaryLabel).lineLimit(nil).multilineTextAlignment(.center)
    }
    .frame(maxWidth: 360)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
    AgentAppModel.changes.add(self, token: 0)
  }

  override func unmount(_ context: UIContext) {
    AgentAppModel.changes.remove(self)
    self.context = nil
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    let view = AgentAppModel.view
    statusText.setText(view.status, context)
    if view.launchable != shown.launchable || view.apps != shown.apps || view.connected != shown.connected
        || view.connectedApps != shown.connectedApps || view.sweeps != shown.sweeps {
      appsList.replaceChildren(Self.rows(view), context)
    }
    if view.connection != shown.connection {
      detail.setChild(Self.content(view), context)
      title.setTitle(view.connected ?? "Agent", context)
    }
    shown = view
  }
}

/// Where the chat (or the empty state) goes.
final class AgentDetailSlot: SingleChildElement {}
