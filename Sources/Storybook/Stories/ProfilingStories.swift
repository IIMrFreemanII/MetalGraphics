import Foundation
import MetalGraphicsLib
import simd

/// The Profiling group: the profiler's three data widgets, `FrameStrip`, `TimelineTrack` and
/// `FlameGraph`, over generated frames (`ProfilingSampleData`, fixed seed). The immediate
/// Storybook has the same components, stories and args
/// (`Sources/ImmediateStorybook/Stories/ProfilingStories.swift`), drawn by the same engines.
enum ProfilingStories {
  static let all: [ComponentStories] = [frameStrip, timelineTrack, flameGraph]

  // MARK: Frame strip

  static let frameStrip = ComponentStories(
    .profiling, "Frame strip",
    summary: "A bar per frame stacked by phase, with dashed 120 Hz and 60 Hz budgets, a dot over a frame past 60 Hz, faint idle frames and dashed wakes. Hover dims the others; click selects; drag selects a range; the wheel scrolls.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Profiling/FrameStrip.swift",
    args: [
      ArgType("selected", .number(-1...149, step: 1), .number(-1), "The frame outlined, or -1 for none."),
      ArgType("maxMilliseconds", .number(10...40, step: 1), .number(20), "What a full-height bar means."),
      ArgType("height", .number(40...160, step: 4), .number(64), "The strip's height."),
    ],
    stories: [
      Story("Default", layout: .padded, play: [.hover("Frames"), .expectAction("hover")]),
    ],
    render: { args, context in
      let data = ProfilingSampleData.frames
      let hover = context.action("hover", String.self)
      let click = context.action("click", String.self)
      let range = context.action("range", String.self)
      let strip = FrameStrip(
        phases: data.phases, phaseCount: 7, kinds: data.kinds, hues: ProfilingSampleData.phaseHues,
        selected: Int(args.number("selected")), maxMilliseconds: args.float("maxMilliseconds"), label: "Frames"
      )
      .stripHeight(args.float("height"))
      .onHoverFrame { frame in if let frame { hover("frame \(frame)") } }
      .onSelectFrame { click("frame \($0)") }
      .onSelectRange { range("frames \($0.lowerBound)–\($0.upperBound - 1)") }
      return strip.frame(width: 520)
    },
    snippet: { _ in
      "FrameStrip(phases: phases, phaseCount: 7, kinds: kinds, hues: hues)\n  .first(first)\n  .onScrollFrames { first += $0 }"
    }
  )

  // MARK: Timeline track

  static let timelineTrack = ComponentStories(
    .profiling, "Timeline track",
    summary: "One thread's nested zones on a time axis, a row per depth. Names show in boxes wider than 34 points, durations past 110. A drag or sideways scroll pans, Option and the wheel zooms.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Profiling/TimelineTrack.swift",
    args: [
      ArgType("selected", .number(-1...119, step: 1), .number(-1), "The zone outlined, or -1 for none."),
      ArgType("visibleMilliseconds", .number(4...130, step: 1), .number(24), "How much time the track shows."),
    ],
    stories: [
      Story("Default", layout: .padded, play: [.hover("Main thread"), .expectAction("hover")]),
    ],
    render: { args, context in
      let zones = ProfilingSampleData.track
      let hover = context.action("hover", String.self)
      let click = context.action("click", String.self)
      let open = context.action("open", String.self)
      let track = TimelineTrack(zones: zones, label: "Main thread")
        .visible(start: 0, end: args.number("visibleMilliseconds"))
        .selected(Int(args.number("selected")))
        .onHoverZone { zone in if let zone { hover(zones.names[Int(zones.name[zone])]) } }
        .onSelectZone { click("zone \($0)") }
        .onDoubleClickZone { open("zone \($0)") }
      return track.frame(width: 560)
    },
    snippet: { _ in
      "TimelineTrack(zones: zones)\n  .visible(start: t0, end: t1)\n  .onPan { t0 += $0; t1 += $0 }"
    }
  )

  // MARK: Flame graph

  static let flameGraph = ComponentStories(
    .profiling, "Flame graph",
    summary: "An icicle of aggregated zones: a box per call path, as wide as its share of the frame.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Profiling/FlameGraph.swift",
    args: [
      ArgType("selected", .number(-1...14, step: 1), .number(-1), "The node outlined, or -1 for none."),
    ],
    stories: [
      Story("Default", layout: .padded, play: [.hover("Flame"), .expectAction("hover")]),
    ],
    render: { args, context in
      let nodes = ProfilingSampleData.flame
      let hover = context.action("hover", String.self)
      let click = context.action("click", String.self)
      let graph = FlameGraph(nodes: nodes, selected: Int(args.number("selected")), label: "Flame")
        .onHoverNode { node in if let node { hover(nodes.names[Int(nodes.name[node])]) } }
        .onSelectNode { click("node \($0)") }
      return graph.frame(width: 560)
    },
    snippet: { _ in
      "FlameGraph(nodes: nodes)"
    }
  )
}
