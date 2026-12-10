import Foundation

/// Generated profiler data (fixed seeds) for the stories of both Storybooks and the tests of
/// both UIs, as `ChartSamples` is for charts: 150 frames in the order of the profiler's phases,
/// 8 frames of one thread's zones, and the first frame's zones aggregated into a flame graph.
/// Made once, deterministically.
public enum ProfilingSampleData {
  public static let phaseHues: [ThemeHue] = [.blue, .indigo, .teal, .mint, .green, .orange, .gray]
  public static let frameCount = 150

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

  /// The zone totals: each zone's own time plus its children's.
  static func totals() -> [Double] {
    var totals = tree.map { $0.own }
    for i in stride(from: tree.count - 1, through: 0, by: -1) {
      var p = i - 1
      while p >= 0, tree[p].depth >= tree[i].depth { p -= 1 }
      if p >= 0 { totals[p] += totals[i] }
    }
    return totals
  }

  /// A frame's zones, each time scaled by `scale[root]`: the tree laid out from `origin`, the
  /// roots end to end. Appends to `zones` and returns where the frame ends.
  static func lay(_ zones: inout TimelineZones, names: inout [String], origin: Double, scale: [Double]) -> Double {
    let totals = self.totals()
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
  public static let frames: (phases: [Float], kinds: [FrameKind]) = {
    var g = Generator(state: 42)
    var phases: [Float] = []
    var kinds: [FrameKind] = []
    var roots: [Double] = []
    var depth0 = 0
    let totals = ProfilingSampleData.totals()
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
  public static let track: TimelineZones = {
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
  public static let flame: FlameNodes = {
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
