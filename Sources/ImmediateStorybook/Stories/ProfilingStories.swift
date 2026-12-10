import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The Profiling group: the profiler's three data widgets, `ui.frameStrip`, `ui.timelineTrack`
/// and `ui.flameGraph` (`Sources/ImmediateUI/Widgets/Profiling.swift`), drawn over generated
/// frames (fixed seed). The retained Storybook has none of them. The data is made once; a steady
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

/// The generated frames, in the order of the profiler's phases.
enum ProfilingSamples {
  static let phaseHues: [ThemeHue] = [.blue, .indigo, .teal, .mint, .green, .orange, .gray]
  static let frameCount = 150

  /// A frame's zone tree in pre-order: name, depth, hue, own milliseconds. A zone's time is its
  /// own plus its children's.
  static let tree: [(name: String, depth: UInt8, hue: ThemeHue, own: Double)] = [
    ("update", 0, .blue, 0.25),
    ("hitTest", 1, .blue, 0.5),
    ("animations", 1, .blue, 0.6),
    ("layout", 1, .blue, 0.3),
    ("DockArea.layout", 2, .blue, 0.8),
    ("TextEditor.layout", 2, .blue, 0.4),
    ("EditorLayout.shape", 3, .blue, 0.7),
    ("render", 0, .indigo, 0.2),
    ("paintOrder", 1, .indigo, 0.4),
    ("glass", 1, .indigo, 0.6),
    ("gridMapping", 0, .teal, 0.3),
    ("gridBuffers", 0, .mint, 0.4),
    ("upload", 0, .green, 0.3),
    ("encode", 0, .orange, 0.9),
    ("gpuWait", 0, .gray, 2.5),
  ]

  struct Generator {
    var state: UInt64
    mutating func next() -> Double {
      self.state = self.state &* 6364136223846793005 &+ 1442695040888963407
      return Double(self.state >> 33) / Double(1 << 31)
    }
  }

  /// A frame's zones, each time scaled by `scale[root]`: the tree laid out from `origin`, the
  /// roots end to end. Appends to `zones` and returns where the frame ends.
  static func lay(_ zones: inout TimelineZones, names: inout [String], origin: Double, scale: [Double]) -> Double {
    var totals = tree.map { $0.own }
    for i in stride(from: tree.count - 1, through: 0, by: -1) {
      var p = i - 1
      while p >= 0, tree[p].depth >= tree[i].depth { p -= 1 }
      if p >= 0 { totals[p] += totals[i] }
    }
    var root = -1
    var cursor = [Double](repeating: origin, count: 8)
    for (i, zone) in tree.enumerated() {
      if zone.depth == 0 {
        root += 1
        cursor[0] = (i == 0 ? origin : cursor[0])
      }
      let ms = totals[i] * scale[root]
      let start = cursor[Int(zone.depth)]
      let nameIndex: Int32
      if let at = names.firstIndex(of: zone.name) { nameIndex = Int32(at) } else {
        names.append(zone.name)
        nameIndex = Int32(names.count - 1)
      }
      zones.start.append(start)
      zones.end.append(start + ms)
      zones.depth.append(zone.depth)
      zones.hue.append(zone.hue)
      zones.name.append(nameIndex)
      // Children start a little in, one after another.
      cursor[Int(zone.depth) + 1] = start + zone.own * scale[root] * 0.5
      cursor[Int(zone.depth)] = start + ms
    }
    return cursor[0]
  }

  /// Phase milliseconds per frame (frame-major), and the kinds.
  static let frames: (phases: [Float], kinds: [FrameKind]) = {
    var g = Generator(state: 42)
    var phases: [Float] = []
    var kinds: [FrameKind] = []
    var roots: [Double] = []
    var depth0 = 0
    var totals = tree.map { $0.own }
    for i in stride(from: tree.count - 1, through: 0, by: -1) {
      var p = i - 1
      while p >= 0, tree[p].depth >= tree[i].depth { p -= 1 }
      if p >= 0 { totals[p] += totals[i] }
    }
    for (i, zone) in tree.enumerated() where zone.depth == 0 { roots.append(totals[i]); depth0 += 1 }
    for f in 0..<frameCount {
      let idle = f % 23 == 11
      let wake = f == 12 || f == 73 || f == 130
      let spike = f == 37 || f == 91
      for p in 0..<depth0 {
        var ms = roots[p] * (0.85 + g.next() * 0.3)
        if spike, p == 0 || p == 5 { ms *= 4 }
        if idle { ms = p == 0 ? 0.3 : 0.05 }
        if wake, p == 0 { ms *= 1.8 }
        phases.append(Float(ms))
      }
      kinds.append(idle ? .idle : wake ? .wake : .drawn)
    }
    return (phases, kinds)
  }()

  /// A run of frames on one thread, 16.67 ms apart.
  static let track: TimelineZones = {
    var g = Generator(state: 7)
    var zones = TimelineZones()
    var names: [String] = []
    for f in 0..<8 {
      let scale = (0..<7).map { _ in 0.85 + g.next() * 0.3 }
      _ = lay(&zones, names: &names, origin: Double(f) * 16.67, scale: scale)
    }
    zones.names = names
    return zones
  }()

  /// The first frame's zones, aggregated: each as a share of the frame.
  static let flame: FlameNodes = {
    var zones = TimelineZones()
    var names: [String] = []
    let end = lay(&zones, names: &names, origin: 0, scale: [Double](repeating: 1, count: 7))
    var nodes = FlameNodes()
    nodes.names = names
    for i in 0..<zones.count {
      nodes.depth.append(zones.depth[i])
      nodes.x0.append(Float(zones.start[i] / end))
      nodes.x1.append(Float(zones.end[i] / end))
      nodes.hue.append(zones.hue[i])
      nodes.name.append(zones.name[i])
      nodes.names.append(String(format: "%.2f ms", locale: Locale(identifier: "en_US_POSIX"), zones.end[i] - zones.start[i]))
      nodes.detail.append(Int32(nodes.names.count - 1))
    }
    return nodes
  }()
}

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
