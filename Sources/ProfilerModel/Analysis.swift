import Foundation
import ProfilerRuntime

// What a capture says: frame statistics, zone aggregates, flame graphs, sample categories,
// redraw summaries, comparisons, spikes. Frame ranges are index ranges into `Capture.frames`;
// nil means all of them. Percentiles are nearest-rank.

public struct FrameStats: Equatable {
  public var frames: Int
  public var drawn: Int
  public var meanMs: Double
  public var p50Ms: Double
  public var p95Ms: Double
  public var maxMs: Double
  public var slow: Int
  public var wakes: Int
  public var histogram: [Int]
  public init(frames: Int = 0, drawn: Int = 0, meanMs: Double = 0, p50Ms: Double = 0, p95Ms: Double = 0, maxMs: Double = 0, slow: Int = 0, wakes: Int = 0, histogram: [Int] = Array(repeating: 0, count: 32)) {
    self.frames = frames
    self.drawn = drawn
    self.meanMs = meanMs
    self.p50Ms = p50Ms
    self.p95Ms = p95Ms
    self.maxMs = maxMs
    self.slow = slow
    self.wakes = wakes
    self.histogram = histogram
  }
}

public struct ZoneStat: Equatable {
  public var name: String
  public var count: Int
  public var totalMs: Double
  public var selfMs: Double
  public var meanMs: Double
  public var p50Ms: Double
  public var p95Ms: Double
  public var maxMs: Double
}

public struct FlameRow: Equatable {
  public var depth: Int
  public var name: String
  public var x0: Double
  public var x1: Double
  public var totalMs: Double
  public var selfMs: Double
  /// The names from the outermost zone (or stack frame) down to this row; empty for the root.
  public var path: [String]
}

public enum SampleCategory: String, CaseIterable, Codable {
  case ownCode = "own code"
  case arc = "ARC"
  case exclusivity
  case structCopies = "struct copies"
  case hashing
  case castsGenerics = "casts, generics"
  case malloc
  case coreText = "Core Text, CF"
}

public struct ElementRedraws: Equatable {
  public var element: UInt64
  public var type: String
  public var count: Int
  public var layouts: Int
  public var renders: Int
  public var lastCause: String
}

public struct RedrawTrailEntry: Equatable {
  public var frame: Int?
  public var time: UInt64
  /// "layout" or "render".
  public var kind: String
  public var cause: String
  public var flags: ProfilerRedrawFlags
}

public struct SpikeZone: Equatable {
  public var name: String
  public var ms: Double
  public var medianMs: Double
}

public struct Spike: Equatable {
  public var frame: Int
  public var ms: Double
  public var zones: [SpikeZone]
}

public struct ZoneSummary: Codable, Equatable {
  public var name: String
  public var count: Int
  public var totalMs: Double
  public var selfMs: Double
  public var meanMs: Double
  public var p95Ms: Double
}

public struct CaptureSummary: Codable, Equatable {
  public var app: String
  public var frames: Int
  public var drawn: Int
  public var durationMs: Double
  public var meanMs: Double
  public var p95Ms: Double
  public var slow: Int
  public var wakes: Int
  public var topZones: [ZoneSummary]
  public var gpuMeanMs: Double
  public var allocationsPerFrame: Double
  public var dropped: Int
}

public struct CompareRow: Equatable {
  public var name: String
  public var aMeanMs: Double
  public var bMeanMs: Double
  public var deltaPercent: Double
  public var aCount: Int
  public var bCount: Int
}

public struct CompareResult: Equatable {
  public var a: FrameStats
  public var b: FrameStats
  public var rows: [CompareRow]
}

/// A run of one thread's zones (or samples) to look at: indices `lo..<hi`, only those that end
/// by `limit`.
struct ZoneSegment {
  var thread: CaptureThread
  var lo: Int
  var hi: Int
  var limit: UInt64
}

final class FlameNode {
  let name: String
  var total = 0.0
  var own = 0.0
  var children: [FlameNode] = []
  var lookup: [String: FlameNode] = [:]
  init(_ name: String) { self.name = name }
  func child(_ name: String) -> FlameNode {
    if let c = self.lookup[name] { return c }
    let c = FlameNode(name)
    self.lookup[name] = c
    self.children.append(c)
    return c
  }
}

func percentile(_ sorted: [Double], _ p: Double) -> Double {
  guard !sorted.isEmpty else { return 0 }
  let rank = Int((p * Double(sorted.count)).rounded(.up)) - 1
  return sorted[min(sorted.count - 1, max(0, rank))]
}

func median(_ values: [Double]) -> Double {
  guard !values.isEmpty else { return 0 }
  let s = values.sorted()
  let n = s.count
  return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
}

/// First index in `0..<array.count` whose element is >= `value` (array ascending).
func lowerBound(_ array: [UInt64], _ value: UInt64) -> Int {
  var lo = 0
  var hi = array.count
  while lo < hi {
    let mid = (lo + hi) >> 1
    if array[mid] < value { lo = mid + 1 } else { hi = mid }
  }
  return lo
}

/// First index whose element is > `value`.
func upperBound(_ array: [UInt64], _ value: UInt64) -> Int {
  var lo = 0
  var hi = array.count
  while lo < hi {
    let mid = (lo + hi) >> 1
    if array[mid] <= value { lo = mid + 1 } else { hi = mid }
  }
  return lo
}

extension Capture {
  func clamp(_ range: Range<Int>?) -> Range<Int> {
    let all = 0..<self.frames.count
    guard let range else { return all }
    let lo = min(max(range.lowerBound, 0), all.upperBound)
    let hi = min(max(range.upperBound, lo), all.upperBound)
    return lo..<hi
  }

  // MARK: Frames

  public func frameStats(_ frames: Range<Int>? = nil) -> FrameStats {
    let range = self.clamp(frames)
    var stats = FrameStats()
    stats.frames = range.count
    var durations: [Double] = []
    for i in range {
      let f = self.frames[i]
      if f.drawn { stats.drawn += 1 }
      if f.waking {
        stats.wakes += 1
        continue
      }
      if f.drawn { durations.append(self.milliseconds(from: f.start, to: f.end)) }
    }
    guard !durations.isEmpty else { return stats }
    durations.sort()
    stats.meanMs = durations.reduce(0, +) / Double(durations.count)
    stats.p50Ms = percentile(durations, 0.5)
    stats.p95Ms = percentile(durations, 0.95)
    stats.maxMs = durations[durations.count - 1]
    for d in durations {
      if d > 1000.0 / 60.0 { stats.slow += 1 }
      stats.histogram[min(31, Int(d))] += 1
    }
    return stats
  }

  // MARK: Zones

  /// The zone runs behind a frame range: each frame's slice of its thread's zones, or every
  /// thread's whole table.
  func zoneSegments(_ frames: Range<Int>?) -> [ZoneSegment] {
    if frames == nil {
      return self.threads.map { ZoneSegment(thread: $0, lo: 0, hi: $0.zones.count, limit: .max) }
    }
    var out: [ZoneSegment] = []
    for i in self.clamp(frames) {
      let f = self.frames[i]
      guard let thread = self.thread(id: f.thread) else { continue }
      let lo = lowerBound(thread.zones.start, f.start)
      let hi = upperBound(thread.zones.start, f.end)
      out.append(ZoneSegment(thread: thread, lo: lo, hi: hi, limit: f.end))
    }
    return out
  }

  /// Per zone of the segment (index - lo): its duration in ticks (`.max` when it is open or
  /// outlasts the segment) and its self time.
  func zoneTimes(_ s: ZoneSegment) -> (duration: [UInt64], own: [UInt64]) {
    let z = s.thread.zones
    var duration = [UInt64](repeating: .max, count: max(0, s.hi - s.lo))
    var own = [UInt64](repeating: 0, count: duration.count)
    for i in s.lo..<max(s.lo, s.hi) {
      let end = z.end[i]
      if end == .max || end > s.limit { continue }
      let d = end - z.start[i]
      duration[i - s.lo] = d
      own[i - s.lo] &+= d
      let p = Int(z.parent[i])
      // A parent starts before its children, so it is already counted: take the child off.
      if p >= s.lo, p < s.hi { own[p - s.lo] = own[p - s.lo] &- d }
    }
    return (duration, own)
  }

  public func zoneStats(_ frames: Range<Int>? = nil) -> [ZoneStat] {
    struct Accum {
      var count = 0
      var total: UInt64 = 0
      var own: UInt64 = 0
      var durations: [Double] = []
    }
    var table: [UInt32: Accum] = [:]
    for segment in self.zoneSegments(frames) {
      let (duration, own) = self.zoneTimes(segment)
      let names = segment.thread.zones.name
      for k in 0..<duration.count where duration[k] != .max {
        let name = names[segment.lo + k]
        table[name, default: Accum()].count += 1
        table[name]!.total &+= duration[k]
        table[name]!.own &+= own[k]
        table[name]!.durations.append(self.milliseconds(duration[k]))
      }
    }
    var out: [ZoneStat] = []
    out.reserveCapacity(table.count)
    for (name, a) in table {
      let sorted = a.durations.sorted()
      let total = self.milliseconds(a.total)
      out.append(ZoneStat(
        name: self.name(name), count: a.count, totalMs: total, selfMs: self.milliseconds(a.own),
        meanMs: total / Double(a.count), p50Ms: percentile(sorted, 0.5), p95Ms: percentile(sorted, 0.95),
        maxMs: sorted.last ?? 0))
    }
    out.sort { $0.totalMs != $1.totalMs ? $0.totalMs > $1.totalMs : $0.name < $1.name }
    return out
  }

  public func zoneStat(_ name: String, frames: Range<Int>? = nil) -> ZoneStat? {
    self.zoneStats(frames).first { $0.name == name }
  }

  /// Indices of `thread`'s zones that overlap [from, to): binary search for the first zone
  /// starting at or after `from`, plus its open ancestors and any earlier zone still running at
  /// `from`.
  public func zoneIndices(thread: CaptureThread, from: UInt64, to: UInt64) -> [Int] {
    let z = thread.zones
    let first = lowerBound(z.start, from)
    var running: [Int] = []
    var j = first - 1
    while j >= 0 {
      if z.end[j] > from { running.append(j) }
      j = Int(z.parent[j])
    }
    running.reverse()
    var out = running
    var i = first
    while i < z.count, z.start[i] < to {
      out.append(i)
      i += 1
    }
    return out
  }

  // MARK: Flame graphs

  func flatten(_ root: FlameNode, rootWeight: Double, unit: Double) -> [FlameRow] {
    var rows: [FlameRow] = []
    func emit(_ node: FlameNode, depth: Int, x0: Double, x1: Double, path: [String]) {
      rows.append(FlameRow(depth: depth, name: node.name, x0: x0, x1: x1, totalMs: node.total * unit, selfMs: node.own * unit, path: path))
      var cursor = x0
      for child in node.children {
        let width = rootWeight > 0 ? child.total / rootWeight : 0
        let cx1 = min(cursor + width, x1)
        emit(child, depth: depth + 1, x0: cursor, x1: cx1, path: path + [child.name])
        cursor = cx1
      }
    }
    emit(root, depth: 0, x0: 0, x1: 1, path: [])
    return rows
  }

  /// Zones of the selected frames (as `zoneStats`), merged by path from depth 0 under a synthetic
  /// root named "frame" whose total is the sum of the frames' durations.
  public func flameRows(_ frames: Range<Int>? = nil) -> [FlameRow] {
    let root = FlameNode("frame")
    for segment in self.zoneSegments(frames) {
      let (duration, own) = self.zoneTimes(segment)
      let z = segment.thread.zones
      var nodes = [FlameNode?](repeating: nil, count: duration.count)
      for k in 0..<duration.count where duration[k] != .max {
        let p = Int(z.parent[segment.lo + k]) - segment.lo
        let parent = p >= 0 && p < nodes.count ? (nodes[p] ?? root) : root
        let node = parent.child(self.name(z.name[segment.lo + k]))
        node.total += self.milliseconds(duration[k])
        node.own += self.milliseconds(own[k])
        nodes[k] = node
      }
    }
    var rootTotal = 0.0
    let range = self.clamp(frames)
    if frames == nil && self.frames.isEmpty {
      rootTotal = root.children.reduce(0) { $0 + $1.total }
    } else {
      for i in range { rootTotal += self.milliseconds(from: self.frames[i].start, to: self.frames[i].end) }
    }
    root.total = rootTotal
    return self.flatten(root, rootWeight: rootTotal, unit: 1)
  }

  /// The sample runs behind a frame range, and the time they span in milliseconds.
  func sampleSegments(_ frames: Range<Int>?) -> (segments: [(thread: CaptureThread, lo: Int, hi: Int)], spanMs: Double) {
    var out: [(thread: CaptureThread, lo: Int, hi: Int)] = []
    var span = 0.0
    if self.clamp(frames).isEmpty && (frames == nil || self.frames.isEmpty) {
      for t in self.threads where t.samples.count > 0 { out.append((t, 0, t.samples.count)) }
      span = self.milliseconds(from: self.startTicks, to: self.endTicks)
      return (out, span)
    }
    for i in self.clamp(frames) {
      let f = self.frames[i]
      span += self.milliseconds(from: f.start, to: f.end)
      guard let t = self.thread(id: f.thread) else { continue }
      out.append((t, lowerBound(t.samples.time, f.start), upperBound(t.samples.time, f.end)))
    }
    return (out, span)
  }

  /// The same over samples on the frames' threads within the frames' time spans, stacks
  /// outermost first, under a root named "all samples". A row's `totalMs` is its samples times
  /// the interval estimated as the span over the sample count; x is in sample counts.
  public func sampleFlameRows(_ frames: Range<Int>? = nil, symbols: SymbolResolving) -> [FlameRow] {
    let (segments, span) = self.sampleSegments(frames)
    let root = FlameNode("all samples")
    var names: [UInt64: String] = [:]
    for s in segments {
      let table = s.thread.samples
      for i in s.lo..<max(s.lo, s.hi) {
        var node = root
        node.total += 1
        let first = Int(table.first[i])
        let depth = Int(table.depth[i])
        var k = depth - 1
        while k >= 0 {
          let address = table.addresses[first + k]
          let name: String
          if let cached = names[address] {
            name = cached
          } else {
            name = symbols.symbol(address)
            names[address] = name
          }
          node = node.child(name)
          node.total += 1
          k -= 1
        }
        node.own += 1
      }
    }
    let unit = root.total > 0 ? span / root.total : 0
    return self.flatten(root, rootWeight: root.total, unit: unit)
  }

  // MARK: Sample categories

  nonisolated(unsafe) private static let categoryPatterns: [(SampleCategory, NSRegularExpression)] = {
    let table: [(SampleCategory, String)] = [
      (.arc, #"swift_(retain|release|bridgeObject|unknownObject)|RefCount|incrementSlow|doDecrementSlow"#),
      (.exclusivity, #"swift_(begin|end)Access"#),
      (.structCopies, #"initializeWithCopy|outlined init with copy|outlined destroy|assignWithCopy|ValueWitnesses.*destroy"#),
      (.hashing, #"Dictionary|Hasher|RawDictionaryStorage|_NativeSet|Set\."#),
      (.castsGenerics, #"dynamicCast|isClassOr|getAssociatedConformance|conformsTo|getGenericMetadata"#),
      (.malloc, #"malloc|_xzm|\bfree\b|swift_allocObject|swift_deallocObject"#),
      (.coreText, #"OTL::|\bCT|TTypesetter|TOpenType|TKerning|TShaping|TRun|std::|\bCF|_CF|objc_|NSAttribute|UIFoundation"#),
    ]
    return table.map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }
  }()

  /// The category of a symbol: the first pattern that matches (copied from
  /// Tools/bench/profile.py), else own code.
  public static func category(of symbol: String) -> SampleCategory {
    let range = NSRange(symbol.startIndex..., in: symbol)
    for (category, regex) in self.categoryPatterns where regex.firstMatch(in: symbol, range: range) != nil {
      return category
    }
    return .ownCode
  }

  /// The share of samples by their leaf symbol's category: every category, largest first.
  public func sampleCategories(_ frames: Range<Int>? = nil, symbols: SymbolResolving) -> [(category: SampleCategory, fraction: Double)] {
    var counts: [SampleCategory: Int] = [:]
    var total = 0
    var byAddress: [UInt64: SampleCategory] = [:]
    for s in self.sampleSegments(frames).segments {
      let table = s.thread.samples
      for i in s.lo..<max(s.lo, s.hi) where table.depth[i] > 0 {
        let address = table.addresses[Int(table.first[i])]
        let category: SampleCategory
        if let cached = byAddress[address] {
          category = cached
        } else {
          category = Self.category(of: symbols.symbol(address))
          byAddress[address] = category
        }
        counts[category, default: 0] += 1
        total += 1
      }
    }
    let rows = SampleCategory.allCases.enumerated().map { (i: $0.offset, category: $0.element, fraction: total > 0 ? Double(counts[$0.element] ?? 0) / Double(total) : 0) }
    return rows.sorted { $0.fraction != $1.fraction ? $0.fraction > $1.fraction : $0.i < $1.i }.map { ($0.category, $0.fraction) }
  }

  // MARK: Redraws

  /// The frames' spans, merged, or nil for no restriction.
  private func spans(_ frames: Range<Int>?) -> [(UInt64, UInt64)]? {
    guard frames != nil else { return nil }
    var raw = self.clamp(frames).map { (self.frames[$0].start, self.frames[$0].end) }
    raw.sort { $0.0 < $1.0 }
    var merged: [(UInt64, UInt64)] = []
    for s in raw {
      if let last = merged.last, s.0 <= last.1 {
        merged[merged.count - 1].1 = max(last.1, s.1)
      } else {
        merged.append(s)
      }
    }
    return merged
  }

  private func inSpans(_ spans: [(UInt64, UInt64)]?, _ t: UInt64) -> Bool {
    guard let spans else { return true }
    var lo = 0
    var hi = spans.count
    while lo < hi {
      let mid = (lo + hi) >> 1
      if spans[mid].0 <= t { lo = mid + 1 } else { hi = mid }
    }
    return lo > 0 && spans[lo - 1].1 >= t
  }

  public func redrawSummary(_ frames: Range<Int>? = nil) -> [ElementRedraws] {
    let spans = self.spans(frames)
    struct Accum {
      var type: UInt32 = 0
      var count = 0
      var layouts = 0
      var lastTime: UInt64 = 0
      var lastCause: UInt32 = 0
    }
    var table: [UInt64: Accum] = [:]
    for r in self.redraws where self.inSpans(spans, r.time) {
      var a = table[r.element] ?? Accum()
      a.count += 1
      if r.flags.contains(.layout) { a.layouts += 1 }
      a.type = r.type
      if r.time >= a.lastTime {
        a.lastTime = r.time
        a.lastCause = r.cause
      }
      table[r.element] = a
    }
    var out = table.map {
      ElementRedraws(
        element: $0.key, type: self.name($0.value.type), count: $0.value.count, layouts: $0.value.layouts,
        renders: $0.value.count - $0.value.layouts, lastCause: self.name($0.value.lastCause))
    }
    out.sort { $0.count != $1.count ? $0.count > $1.count : $0.element < $1.element }
    return out
  }

  /// The frame whose span holds `time`, if any.
  func frame(containing time: UInt64) -> Int? {
    var lo = 0
    var hi = self.frames.count
    while lo < hi {
      let mid = (lo + hi) >> 1
      if self.frames[mid].end < time { lo = mid + 1 } else { hi = mid }
    }
    var i = lo
    while i < min(lo + 8, self.frames.count) {
      if self.frames[i].start <= time { return i }
      i += 1
    }
    return nil
  }

  public func redrawTrail(element: UInt64, _ frames: Range<Int>? = nil) -> [RedrawTrailEntry] {
    let spans = self.spans(frames)
    var out: [RedrawTrailEntry] = []
    for r in self.redraws where r.element == element && self.inSpans(spans, r.time) {
      out.append(RedrawTrailEntry(
        frame: self.frame(containing: r.time), time: r.time, kind: r.flags.contains(.layout) ? "layout" : "render",
        cause: self.name(r.cause), flags: r.flags))
    }
    return out.sorted { $0.time > $1.time }
  }

  // MARK: Counters and GPU

  public func counterPerFrame(_ name: String, _ frames: Range<Int>? = nil) -> [(frame: Int, value: Int64)] {
    guard let series = self.counters[name] else { return [] }
    var out: [(frame: Int, value: Int64)] = []
    for i in self.clamp(frames) {
      let k = upperBound(series.time, self.frames[i].end)
      if k > 0 { out.append((i, series.value[k - 1])) }
    }
    return out
  }

  /// The passes of the frame's window starting after the frame's encode began and before the next
  /// frame of that window starts.
  public func gpuPasses(frame: Int) -> [GPUPass] {
    guard self.frames.indices.contains(frame) else { return [] }
    let f = self.frames[frame]
    var next = UInt64.max
    var i = frame + 1
    while i < self.frames.count {
      if self.frames[i].window == f.window {
        next = self.frames[i].start
        break
      }
      i += 1
    }
    var out: [GPUPass] = []
    var k = self.gpuPassIndex(from: f.start)
    while k < self.gpuPasses.count, self.gpuPasses[k].start < next {
      if self.gpuPasses[k].window == f.window { out.append(self.gpuPasses[k]) }
      k += 1
    }
    return out
  }

  private func gpuPassIndex(from time: UInt64) -> Int {
    var lo = 0
    var hi = self.gpuPasses.count
    while lo < hi {
      let mid = (lo + hi) >> 1
      if self.gpuPasses[mid].start < time { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }

  // MARK: Spikes

  /// The slowest drawn, non-waking frames, each with the zones that ran longest compared with
  /// their median over the range.
  public func spikes(_ frames: Range<Int>? = nil, count: Int = 5) -> [Spike] {
    let range = self.clamp(frames)
    let candidates = range.filter { self.frames[$0].drawn && !self.frames[$0].waking }
    // Per frame, the total time of each zone name within it.
    var perFrame: [Int: [UInt32: UInt64]] = [:]
    var byName: [UInt32: [Double]] = [:]
    for i in candidates {
      var totals: [UInt32: UInt64] = [:]
      for segment in self.zoneSegments(i..<(i + 1)) {
        let (duration, _) = self.zoneTimes(segment)
        let names = segment.thread.zones.name
        for k in 0..<duration.count where duration[k] != .max { totals[names[segment.lo + k], default: 0] += duration[k] }
      }
      perFrame[i] = totals
      for (name, ticks) in totals { byName[name, default: []].append(self.milliseconds(ticks)) }
    }
    let medians = byName.mapValues { median($0) }
    let slowest = candidates.sorted {
      let a = self.frames[$0].end - self.frames[$0].start
      let b = self.frames[$1].end - self.frames[$1].start
      return a != b ? a > b : $0 < $1
    }.prefix(max(0, count))
    return slowest.map { i in
      var zones: [SpikeZone] = []
      for (name, ticks) in perFrame[i] ?? [:] {
        let ms = self.milliseconds(ticks)
        let med = medians[name] ?? 0
        if ms - med > 0 { zones.append(SpikeZone(name: self.name(name), ms: ms, medianMs: med)) }
      }
      zones.sort { ($0.ms - $0.medianMs) != ($1.ms - $1.medianMs) ? ($0.ms - $0.medianMs) > ($1.ms - $1.medianMs) : $0.name < $1.name }
      return Spike(frame: i, ms: self.milliseconds(from: self.frames[i].start, to: self.frames[i].end), zones: Array(zones.prefix(5)))
    }
  }

  // MARK: Summary and compare

  public func summary(_ frames: Range<Int>? = nil, top: Int = 10) -> CaptureSummary {
    let range = self.clamp(frames)
    let stats = self.frameStats(frames)
    var duration = 0.0
    if frames == nil {
      duration = self.milliseconds(from: self.startTicks, to: self.endTicks)
    } else if !range.isEmpty {
      let start = range.map { self.frames[$0].start }.min()!
      let end = range.map { self.frames[$0].end }.max()!
      duration = self.milliseconds(from: start, to: end)
    }
    let zones = self.zoneStats(frames).prefix(max(0, top)).map {
      ZoneSummary(name: $0.name, count: $0.count, totalMs: $0.totalMs, selfMs: $0.selfMs, meanMs: $0.meanMs, p95Ms: $0.p95Ms)
    }
    var gpuTotals: [Double] = []
    for i in range {
      let passes = self.gpuPasses(frame: i)
      if !passes.isEmpty { gpuTotals.append(passes.reduce(0) { $0 + self.milliseconds(from: $1.start, to: $1.end) }) }
    }
    let allocations = self.counterPerFrame("malloc.count", frames).map { Double($0.value) }
    return CaptureSummary(
      app: self.app ?? "", frames: stats.frames, drawn: stats.drawn, durationMs: duration, meanMs: stats.meanMs,
      p95Ms: stats.p95Ms, slow: stats.slow, wakes: stats.wakes, topZones: Array(zones),
      gpuMeanMs: gpuTotals.isEmpty ? 0 : gpuTotals.reduce(0, +) / Double(gpuTotals.count),
      allocationsPerFrame: allocations.isEmpty ? 0 : allocations.reduce(0, +) / Double(allocations.count),
      dropped: self.dropped)
  }

  /// Zone means of two captures side by side, the biggest relative changes first.
  public static func compare(_ a: Capture, _ aFrames: Range<Int>?, _ b: Capture, _ bFrames: Range<Int>?) -> CompareResult {
    let za = Dictionary(a.zoneStats(aFrames).map { ($0.name, $0) }, uniquingKeysWith: { x, _ in x })
    let zb = Dictionary(b.zoneStats(bFrames).map { ($0.name, $0) }, uniquingKeysWith: { x, _ in x })
    var rows: [CompareRow] = []
    for name in Set(za.keys).union(zb.keys) {
      let am = za[name]?.meanMs ?? 0
      let bm = zb[name]?.meanMs ?? 0
      let delta: Double
      if am == 0 {
        delta = bm > 0 ? 100 : 0
      } else {
        delta = (bm - am) / am * 100
      }
      rows.append(CompareRow(name: name, aMeanMs: am, bMeanMs: bm, deltaPercent: delta, aCount: za[name]?.count ?? 0, bCount: zb[name]?.count ?? 0))
    }
    rows.sort { abs($0.deltaPercent) != abs($1.deltaPercent) ? abs($0.deltaPercent) > abs($1.deltaPercent) : $0.name < $1.name }
    return CompareResult(a: a.frameStats(aFrames), b: b.frameStats(bFrames), rows: rows)
  }
}
