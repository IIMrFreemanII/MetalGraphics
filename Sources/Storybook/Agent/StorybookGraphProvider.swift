import AppGraph
import Foundation
import MetalGraphicsAgent
import MetalGraphicsLib

/// The app graph's Storybook: groups, components, stories with their args and goldens, the
/// canvas panel they are shown in, and the last hot reload (`mg://reload`). Read again only
/// when the catalog, the selection, the args, the last check or the last reload moved.
/// See docs/AppGraph.md.
@MainActor
final class StorybookGraphProvider: AppGraphProvider {
  let key = "storybook"
  private unowned let agent: StorybookAgent

  init(agent: StorybookAgent) {
    self.agent = agent
  }

  /// A number that changes when the set of stories does (a count and a fold of their names).
  static func catalogRevision(_ catalog: StoryCatalog) -> Int {
    var hash = 5381
    for id in catalog.allStories {
      for byte in id.rawValue.utf8 { hash = (hash &* 33) &+ Int(byte) }
    }
    return hash
  }

  func stamp() async -> AppGraphStamp? {
    let model = StorybookModel.shared
    return AppGraphStamp(Self.catalogRevision(StoryRegistry.catalog()), model.selection, model.revision, model.formRevision,
                         model.mode.rawValue, model.appearance.rawValue, agent.checkRevision,
                         StorybookReloadStatus.shared.revision, StorybookParity.shared.revision)
  }

  func contribute(into builder: inout AppGraphBuilder) async {
    let model = StorybookModel.shared
    let catalog = StoryRegistry.catalog()
    let root = StorybookAgent.sourceRoot
    let canvasPanel = StorybookDock.space.layout.panels.first { $0.value.kind == "canvas" }.map { "mg://panel/" + $0.key }
    var groups: Set<StoryGroup> = []
    var withGolden = 0
    var stories = 0
    for component in catalog.components {
      let componentID = AgentReference.component(component.name).uri
      let groupID = "mg://group/" + component.group.rawValue
      if groups.insert(component.group).inserted {
        builder.node(groupID, kind: "group", label: component.group.rawValue, group: "storybook")
      }
      let first = component.stories[0]
      let hasGolden = StorybookGolden.hasGolden(component.id(of: first), root: root)
      builder.node(componentID, kind: "component", label: component.name, group: component.group.rawValue, attributes: [
        ("summary", AppGraphText.clip(component.summary, 160)), ("source", component.source), ("web", component.webName ?? ""),
        ("golden", hasGolden ? "light, dark" : "none"), ("stories", "\(component.stories.count)"),
      ])
      builder.edge(groupID, componentID, "contains")
      if let parity = StorybookParity.shared.results[component.name] {
        let parityID = AgentReference.parity(component.name).uri
        func percent(_ appearance: String) -> String {
          if parity.sizeDiffered.contains(appearance) { return "size differs" }
          return parity.shares[appearance].map { String(format: "%.2f%%", $0) } ?? ""
        }
        builder.node(parityID, kind: "parity", label: "\(component.name) parity", group: component.group.rawValue, attributes: [
          ("story", parity.story), ("light", percent("light")), ("dark", percent("dark")),
          ("checked", ISO8601DateFormatter().string(from: parity.date)),
        ])
        builder.edge(componentID, parityID, "has_parity")
      }
      for story in component.stories {
        stories += 1
        let id = component.id(of: story)
        let storyID = AgentReference.story(id.component, id.story).uri
        let selected = id == model.selection
        builder.node(storyID, kind: "story", label: id.rawValue, group: component.group.rawValue, attributes: [
          ("layout", "\(story.layout)"), ("play", story.play.isEmpty ? "" : "\(story.play.count) steps"),
          ("selected", selected ? "true" : ""),
        ], volatile: ["selected"])
        builder.edge(componentID, storyID, "has_story")
        let defaults = component.args(for: story).values
        for arg in component.argTypes {
          let argID = AgentReference.arg(id.component, id.story, arg.name).uri
          let current = selected ? model.args[arg.name] : nil
          builder.node(argID, kind: "arg", label: arg.name, group: component.group.rawValue, attributes: [
            ("type", arg.typeName), ("control", Self.controlName(arg.control)),
            ("default", (defaults[arg.name] ?? arg.defaultValue).display),
            ("current", current?.display ?? ""),
          ], volatile: ["current"])
          builder.edge(storyID, argID, "has_arg")
        }
        if selected, let canvasPanel { builder.edge(storyID, canvasPanel, "shown_in") }
        if story.name == first.name, hasGolden {
          withGolden += 1
          for appearance in ["light", "dark"] {
            let goldenID = AgentReference.golden(id.component, id.story, dark: appearance == "dark").uri
            let last = agent.lastGolden[id.rawValue]?[appearance]
            builder.node(goldenID, kind: "golden", label: "\(id.rawValue) \(appearance)", group: component.group.rawValue, attributes: [
              ("status", last?.status.rawValue ?? ""),
              ("score", last.map { String(format: "%.4f", 1 - $0.fraction) } ?? ""),
              ("compared", last == nil ? "" : "true"),
            ])
            builder.edge(storyID, goldenID, "has_golden")
          }
        }
      }
    }
    builder.summary("storybook: \(catalog.components.count) components, \(stories) stories (\(withGolden) with goldens) · shown \(model.selection.rawValue) · \(model.appearance.rawValue.lowercased()) · \(model.mode.rawValue.lowercased())")

    let reload = StorybookReloadStatus.shared.last
    builder.node("mg://reload", kind: "reload", label: reload == nil ? "no hot reload yet" : "last hot reload", group: "storybook", attributes: reload.map { r in
      [("files", r.files.joined(separator: ", ")), ("errors", AppGraphText.clip(r.errors.joined(separator: " | "), 300)),
       ("needsRelaunch", r.needsRelaunch ? "true" : ""), ("reason", r.reason),
       ("time", ISO8601DateFormatter().string(from: r.date))]
    } ?? [])
    if let reload {
      for file in reload.files {
        let source = AgentReference.source(file).uri
        builder.tombstone(source, kind: "source", label: file)
        builder.edge("mg://reload", source, "injected")
      }
      if reload.needsRelaunch || !reload.errors.isEmpty {
        builder.summary("reload: " + (reload.needsRelaunch ? "a relaunch is needed" : "failed: \(AppGraphText.clip(reload.errors.first ?? "", 80))"))
      }
    }
  }

  static func controlName(_ control: ControlKind) -> String {
    switch control {
    case .text: "text"
    case .lines: "lines"
    case .bool: "bool"
    case .number: "number"
    case .options: "options"
    case .date: "date"
    case .color: "color"
    }
  }
}
