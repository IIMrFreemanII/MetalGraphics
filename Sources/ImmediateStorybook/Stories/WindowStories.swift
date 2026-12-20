import AppKit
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
    builder.component(
      .window, "NativeView",
      summary: "An AppKit view in the UI (a web view, a PDF, a terminal): laid out like a widget, cut to the clip around it, faded with it, hidden when not drawn. It draws above the UI, and a scroll over it is the view's.",
      source: "Sources/ImmediateUI/Widgets/NativeViews.swift",
      args: NativeViewStory.args, stories: NativeViewStory.stories, render: NativeViewStory.render,
      snippet: NativeViewStory.snippet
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
        // Beside the sidebar, not at the window's top left: the 38 pt bar, as in a page.
        ui.windowToolbar(inTitleBar: false) {
          ui.text(ImText(args[text: title]), role: .headline)
          ui.spacer()
          if ui.button("Run") { env.action("run") }
        }
        ui.text("Content", color: .secondaryLabel, .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center))
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("AppScene(\"Editor\", id: \"main\", chrome: .translucent) { ui in\n  ui.windowToolbar {\n    ui.text(\(swiftString(args[text: title])), role: .headline)\n    ui.spacer()\n    if ui.button(\"Run\") { run() }\n  }\n}")
  }
}

// MARK: - NativeView

enum NativeViewStory {
  static let scrolled = 0, opacity = 1

  static let args: [ArgSpec] = [
    .bool("scrolled", false, "Inside a scroll view, between rows: scroll it past the edge to see the view cut."),
    .number("opacity", 0 ... 1, step: 0.1, 1, "The opacity above it: the view fades with the UI."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Default"),
    StorySpec("In a scroll view", [("scrolled", .bool(true))]),
    StorySpec("Faded", [("opacity", .number(0.5))]),
  ]

  /// One host for the Storybook's life, its view made on the main thread when first shown.
  static let calendar = NativeViewHost(label: "Calendar", idealSize: CGSize(width: 260, height: 160)) {
    let picker = NSDatePicker()
    picker.datePickerStyle = .clockAndCalendar
    picker.datePickerElements = .yearMonthDay
    picker.dateValue = Date(timeIntervalSinceReferenceDate: 788_918_400)  // 1 January 2026
    return picker
  }

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    // Outlined: a headless frame (a golden) draws the place, not the AppKit view.
    let style = Style.none.frame(width: 260, height: 160).border(.separator, width: 0.5)
      .opacity(min(max(args[float: opacity], 0), 1))
    guard args[bool: scrolled] else {
      ui.nativeView(calendar, style)
      return
    }
    ui.scroll("story.nativeView", .frame(width: 300, height: 200).border(.separator, width: 0.5)) {
      ui.vstack(.spacing(8).padding(8).frame(maxWidth: .infinity, alignment: .leading)) {
        ui.text("Row 1")
        ui.text("Row 2")
        ui.text("Row 3")
        ui.nativeView(calendar, style)
        ui.text("Row 4")
        ui.text("Row 5")
        ui.text("Row 6")
      }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("let host = NativeViewHost(label: \"Calendar\") { NSDatePicker() }\nui.nativeView(host, .frame(width: 260, height: 160))")
  }
}
