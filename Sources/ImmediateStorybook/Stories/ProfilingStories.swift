import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The Profiling group: the profiler's three data widgets, `ui.frameStrip`, `ui.timelineTrack`
/// and `ui.flameGraph` (`Sources/ImmediateUI/Widgets/Profiling.swift`), drawn over generated
/// frames (fixed seed). The retained Storybook has the same stories with the same names, args and
/// data (`Sources/Storybook/Stories/ProfilingStories.swift`). The data is made once; a steady
/// frame allocates nothing.
enum ProfilingStories {
  static func register(_ builder: inout CatalogBuilder) {
    let source: StaticString = "Sources/ImmediateUI/Widgets/Profiling.swift"
    builder.component(
      .profiling, "Frame strip",
      summary: "A bar per frame stacked by phase, with dashed 120 Hz and 60 Hz budgets, a dot over a frame past 60 Hz, faint idle frames and dashed wakes. Hover dims the others; click selects; drag selects a range; the wheel scrolls.",
      source: source, args: FrameStripStory.args, stories: FrameStripStory.stories, render: FrameStripStory.render, snippet: FrameStripStory.snippet
    )
    builder.component(
      .profiling, "Timeline track",
      summary: "One thread's nested zones on a time axis, a row per depth. Names show in boxes wider than 34 points, durations past 110. A drag or sideways scroll pans, Option and the wheel zooms.",
      source: source, args: TimelineStory.args, stories: TimelineStory.stories, render: TimelineStory.render, snippet: TimelineStory.snippet
    )
    builder.component(
      .profiling, "Flame graph",
      summary: "An icicle of aggregated zones: a box per call path, as wide as its share of the frame.",
      source: source, args: FlameStory.args, stories: FlameStory.stories, render: FlameStory.render, snippet: FlameStory.snippet
    )
  }
}

/// The generated frames, in the order of the profiler's phases: `ProfilingSampleData` of the core,
/// which the retained Storybook's stories read too.
typealias ProfilingSamples = ProfilingSampleData

/// What a story reported last, so Actions logs only a change.
final class ProfilingStoryState: @unchecked Sendable {
  var hovered = -1
}

enum FrameStripStory {
  static let selected = 0, maxMilliseconds = 1, height = 2
  static let state = ProfilingStoryState()

  static let args: [ArgSpec] = [
    .number("selected", -1...149, step: 1, -1, "The frame outlined, or -1 for none."),
    .number("maxMilliseconds", 10...40, step: 1, 20, "What a full-height bar means."),
    .number("height", 40...160, step: 4, 64, "The strip's height."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Default", layout: .padded, play: [.hover("Frames"), .expectAction("hover")]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let data = ProfilingSamples.frames
    let r = ui.frameStrip(
      "Frames", phases: data.phases, phaseCount: 7, kinds: data.kinds, hues: ProfilingSamples.phaseHues,
      selected: Int(args[number: selected]), maxMilliseconds: Float(args[number: maxMilliseconds]),
      height: Float(args[number: height]), .frame(width: 520)
    )
    if r.hovered != state.hovered {
      state.hovered = r.hovered
      if r.hovered >= 0 { env.action("hover", "frame \(r.hovered)") }
    }
    if r.clicked >= 0 { env.action("click", "frame \(r.clicked)") }
    if let range = r.range { env.action("range", "frames \(range.lowerBound)–\(range.upperBound - 1)") }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("let r = ui.frameStrip(\"Frames\", phases: phases, phaseCount: 7, kinds: kinds, hues: hues, first: first)\nfirst += r.scroll")
  }
}

enum TimelineStory {
  static let selected = 0, visibleMilliseconds = 1
  static let state = ProfilingStoryState()

  static let args: [ArgSpec] = [
    .number("selected", -1...119, step: 1, -1, "The zone outlined, or -1 for none."),
    .number("visibleMilliseconds", 4...130, step: 1, 24, "How much time the track shows."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Default", layout: .padded, play: [.hover("Main thread"), .expectAction("hover")]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let r = ui.timelineTrack(
      "Main thread", zones: ProfilingSamples.track, visibleStart: 0, visibleEnd: args[number: visibleMilliseconds],
      selected: Int(args[number: selected]), .frame(width: 560)
    )
    if r.hovered != state.hovered {
      state.hovered = r.hovered
      if r.hovered >= 0 { env.action("hover", ProfilingSamples.track.names[Int(ProfilingSamples.track.name[r.hovered])]) }
    }
    if r.clicked >= 0 { env.action("click", "zone \(r.clicked)") }
    if r.doubleClicked >= 0 { env.action("open", "zone \(r.doubleClicked)") }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("let r = ui.timelineTrack(\"Main thread\", zones: zones, visibleStart: t0, visibleEnd: t1)\nt0 += r.pan; t1 += r.pan")
  }
}

enum FlameStory {
  static let selected = 0
  static let state = ProfilingStoryState()

  static let args: [ArgSpec] = [
    .number("selected", -1...14, step: 1, -1, "The node outlined, or -1 for none."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Default", layout: .padded, play: [.hover("Flame"), .expectAction("hover")]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    let r = ui.flameGraph("Flame", nodes: ProfilingSamples.flame, selected: Int(args[number: selected]), .frame(width: 560))
    if r.hovered != state.hovered {
      state.hovered = r.hovered
      if r.hovered >= 0 { env.action("hover", ProfilingSamples.flame.names[Int(ProfilingSamples.flame.name[r.hovered])]) }
    }
    if r.clicked >= 0 { env.action("click", "node \(r.clicked)") }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("let r = ui.flameGraph(\"Flame\", nodes: nodes)")
  }
}
