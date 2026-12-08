import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The window group's components, with the retained Storybook's component, story and arg
/// names, drawn with ImmediateUI.
enum WindowStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .window, "TrafficLights",
      summary: "Close, minimise and zoom: 12 pt dots 20 apart, glyphs on hover, grey when the window is not key.",
      source: "Sources/ImmediateUI/Widgets/WindowChrome.swift",
      args: TrafficLightsStory.args, stories: TrafficLightsStory.stories, render: TrafficLightsStory.render,
      snippet: TrafficLightsStory.snippet
    )
    builder.component(
      .window, "TitleBar", summary: "A floating panel's or a dock window's own bar: 28 tall, the lights and a centred title.",
      source: "Sources/ImmediateUI/Widgets/WindowChrome.swift",
      args: TitleBarStory.args, stories: TitleBarStory.stories, render: TitleBarStory.render, snippet: TitleBarStory.snippet
    )
    builder.component(
      .window, "Window",
      summary: "A window's frame as the canvas draws it: a sidebar under the traffic lights, a unified toolbar, and the content. The real one is an NSWindow with chrome: .translucent.",
      source: "Sources/MetalGraphicsCore/Window/AppScene.swift",
      args: WindowStory.args, stories: WindowStory.stories, render: WindowStory.render, snippet: WindowStory.snippet
    )
  }
}

// MARK: - TrafficLights

enum TrafficLightsStory {
  static let inactive = 0, glyphs = 1

  static let args: [ArgSpec] = [
    .bool("inactive", false, "Grey, in a window that is not key."),
    .bool("glyphs", false, "Show the glyphs, as on hover."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Active"),
    StorySpec("Hover", [("glyphs", .bool(true))]),
    StorySpec("Inactive", [("inactive", .bool(true))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    switch ui.trafficLights(inactive: args[bool: inactive], showsGlyphs: args[bool: glyphs]) {
    case .close: env.action("close")
    case .minimize: env.action("minimize")
    case .zoom: env.action("zoom")
    case nil: break
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("if let light = ui.trafficLights(inactive: \(args[bool: inactive]), showsGlyphs: \(args[bool: glyphs])) { window.perform(light) }")
  }
}

// MARK: - TitleBar

enum TitleBarStory {
  static let title = 0

  static let args: [ArgSpec] = [.text("title", "Notes", "Its title.")]

  static let stories: [StorySpec] = [StorySpec("Default", layout: .padded)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.titleBar(ImText(args[text: title]), .frame(width: 420))
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.titleBar(\(swiftString(args[text: title])))")
  }
}

// MARK: - Window

enum WindowStory {
  static let title = 0

  static let args: [ArgSpec] = [.text("title", "Editor", "The toolbar's title.")]

  static let stories: [StorySpec] = [StorySpec("Translucent", layout: .padded)]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    ui.hstack(.spacing(0).cornerRadius(10).clipped().border(.separator, width: 0.5)) {
      ui.sidebar(.frame(height: 300)) {
        // The title bar's row, where the traffic lights sit.
        ui.hstack(.frame(maxWidth: .infinity, alignment: .leading).frame(height: 28).padding(leading: 2)) { ui.trafficLights() }
        ui.sidebarLink("Sources", icon: .folder, selected: true)
        ui.sidebarLink("Greeter.swift", icon: .document, selected: false)
        ui.sidebarLink("main.swift", icon: .document, selected: false)
      }
      ui.vstack(.frame(width: 420, height: 300).spacing(0).background(.contentBackground)) {
        ui.navigationBar(
          ImText(args[text: title]),
          trailing: { if ui.button("Run") { env.action("run") } })
        ui.text("Content", color: .secondaryLabel, .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center))
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("AppScene(\"Editor\", id: \"main\", chrome: .translucent) { ui in … }")
  }
}
