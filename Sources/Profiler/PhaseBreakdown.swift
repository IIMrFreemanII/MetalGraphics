import Foundation
import ImmediateUI
import ProfilerModel

/// The frame strip's phases, in the order they are stacked (bottom first), with the hue each is
/// drawn in.
enum Phase: Int, CaseIterable {
  case update, uiRender, gridMapping, gridBuffers, upload, encode, gpuWait

  static let count = 7

  /// The zone name each phase sums (`uiRender` sums "render" less what nests in it).
  var zoneName: String {
    switch self {
    case .update: "update"
    case .uiRender: "render"
    case .gridMapping: "gridMapping"
    case .gridBuffers: "gridBuffers"
    case .upload: "upload"
    case .encode: "encode"
    case .gpuWait: "gpuWait"
    }
  }

  var title: String {
    switch self {
    case .update: "update"
    case .uiRender: "uiRender"
    case .gridMapping: "gridMapping"
    case .gridBuffers: "gridBuffers"
    case .upload: "upload"
    case .encode: "encode"
    case .gpuWait: "gpuWait"
    }
  }

  var hue: ThemeHue {
    switch self {
    case .update: .blue
    case .uiRender: .indigo
    case .gridMapping: .teal
    case .gridBuffers: .mint
    case .upload: .green
    case .encode: .orange
    case .gpuWait: .gray
    }
  }

  static let hues: [ThemeHue] = allCases.map(\.hue)

  /// The hue of a top-level zone name: its phase's, `.gray` for a name that is none.
  static func hue(ofTopLevel name: String) -> ThemeHue {
    allCases.first { $0.zoneName == name }?.hue ?? .gray
  }
}

/// Each frame's time split by phase, kept up to date as frames arrive: what `ui.frameStrip`
/// draws. Frame-major, 7 values per frame. Only frames not yet computed are visited, so a live
/// capture costs the new frames per update.
struct PhaseCache {
  var phases: [Float] = []
  var kinds: [FrameKind] = []
  private var source: ObjectIdentifier?

  var frameCount: Int { self.kinds.count }

  /// Computes the frames `capture` has gained since the last call; all of them again for a
  /// different capture, or one with fewer frames than were computed.
  mutating func update(_ capture: Capture) {
    let identity = ObjectIdentifier(capture)
    let total = capture.frames.count
    if self.source != identity || total < self.kinds.count {
      self.phases.removeAll(keepingCapacity: true)
      self.kinds.removeAll(keepingCapacity: true)
      self.source = identity
    }
    guard total > self.kinds.count else { return }
    // Name ids once per call: a name the capture never saw sums to nothing.
    let ids = Phase.allCases.map { capture.nameID($0.zoneName) }
    let render = capture.nameID("render")
    self.phases.reserveCapacity(total * Phase.count)
    self.kinds.reserveCapacity(total)
    for index in self.kinds.count..<total {
      let frame = capture.frames[index]
      var sums = [Double](repeating: 0, count: Phase.count)
      var nested = 0.0
      if let thread = capture.thread(id: frame.thread) {
        let zones = thread.zones
        var i = Self.firstStart(atOrAfter: frame.start, in: zones.start)
        while i < zones.count, zones.start[i] <= frame.end {
          let name = zones.name[i]
          if let p = ids.firstIndex(where: { $0 == name }) {
            let end = min(zones.end[i], frame.end)
            if end > zones.start[i] {
              let ms = capture.milliseconds(end - zones.start[i])
              sums[p] += ms
              if p != Phase.update.rawValue, p != Phase.uiRender.rawValue,
                Self.hasAncestor(named: render, of: i, in: zones)
              {
                nested += ms
              }
            }
          }
          i += 1
        }
      }
      sums[Phase.uiRender.rawValue] = max(sums[Phase.uiRender.rawValue] - nested, 0)
      for p in 0..<Phase.count { self.phases.append(Float(sums[p])) }
      self.kinds.append(!frame.drawn ? .idle : frame.waking ? .wake : .drawn)
    }
  }

  private static func firstStart(atOrAfter ticks: UInt64, in starts: [UInt64]) -> Int {
    var lo = 0
    var hi = starts.count
    while lo < hi {
      let mid = (lo + hi) >> 1
      if starts[mid] < ticks { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }

  private static func hasAncestor(named name: UInt32?, of index: Int, in zones: ZoneTable) -> Bool {
    guard let name else { return false }
    var p = Int(zones.parent[index])
    while p >= 0 {
      if zones.name[p] == name { return true }
      p = Int(zones.parent[p])
    }
    return false
  }
}
