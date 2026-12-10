import Foundation
import ImmediateUI
import ProfilerModel
import ProfilerRuntime

/// One thread's zones in the timeline window, as the track widget takes them.
struct TrackData {
  var thread: UInt32
  var name: String
  var subtitle: String
  var zones: TimelineZones
  /// Each zone's index in the thread's `ZoneTable`.
  var indices: [Int]
  /// Position in `zones` of the selected zone, or -1.
  var selected = -1
}

/// What the zone inspector shows for the selected zone.
struct ZoneInspectorModel: Equatable {
  struct Child: Equatable {
    var name: String
    var milliseconds: Double
    var ref: ZoneRef
  }

  struct Redraw: Equatable {
    var letter: String
    var title: String
    var detail: String
  }

  var name: String
  var hue: ThemeHue
  var path: String
  var durationMs: Double
  var selfMs: Double
  var frame: Int?
  var thread: String
  var frameCount: Int
  var count: Int
  var meanMs: Double
  var p95Ms: Double
  var maxMs: Double
  var histogram: [Int]
  var children: [Child]
  var redraws: [Redraw]
}

/// What the session derives for drawing, kept until the data or the view it came from changes.
struct DerivedCache {
  struct TrackKey: Equatable {
    var revision: Int
    var zones: Int
    var start: Double
    var end: Double
    var selected: Int
  }
  var tracks: [UInt32: (key: TrackKey, data: TrackData)] = [:]
  var gpu: (key: TrackKey, data: TimelineZones)?
  var inspectorKey: [Int]?
  var inspector: ZoneInspectorModel?
  var sampleHues: [UInt64: ThemeHue] = [:]
  /// The header's numbers, what they were made from and when (see ProfilerSession+Header).
  var header: (key: [Int], time: Double, value: HeaderStats?)?
  var pendingAddresses: Set<UInt64> = []
  var resolving = false
}

extension ProfilerSession {
  /// The hue of a stack sample's category.
  static func hue(of category: SampleCategory) -> ThemeHue {
    switch category {
    case .ownCode: .blue
    case .arc: .red
    case .exclusivity: .orange
    case .hashing: .yellow
    case .malloc: .pink
    case .coreText: .teal
    case .structCopies: .brown
    case .castsGenerics: .purple
    }
  }

  /// The hue a GPU pass is drawn in, by its name.
  static func gpuHue(_ name: String) -> ThemeHue {
    let n = name.lowercased()
    if n.contains("shape") { return .brown }
    if n.contains("text") { return .pink }
    if n.contains("vector") { return .yellow }
    if n.contains("glass") { return .purple }
    if n.contains("present") { return .teal }
    if n.contains("frame") { return .gray }
    if n.contains("scene") { return .indigo }
    return .gray
  }

  // MARK: Frames

  /// "mean 4.9 ms · p95 8.1 ms · 3 over budget · 2 wakes" for the selected range (all frames
  /// without one).
  var frameStatsText: String {
    self.withLock {
      guard !self.capture.frames.isEmpty else { return "no frames" }
      let s = self.capture.frameStats(self.frameRange)
      let mean = String(format: "%.1f", s.meanMs)
      let p95 = String(format: "%.1f", s.p95Ms)
      return "mean \(mean) ms · p95 \(p95) ms · \(s.slow) over budget · \(s.wakes) wake" + (s.wakes == 1 ? "" : "s")
    }
  }

  // MARK: Timeline

  /// The threads with zones in the window, each as the widget's columns. Zones narrower than about
  /// half a pixel are left out (the selected one never is); the result is cached until the data,
  /// the window or the selection change.
  func timelineTracks() -> [TrackData] {
    self.withLock {
      var tracks: [TrackData] = []
      let from = self.ticks(atMilliseconds: self.visibleStart)
      let to = self.ticks(atMilliseconds: self.visibleEnd)
      let minTicks = (to > from ? (to - from) : 1) / 2000
      for thread in self.capture.threads {
        let selected = self.selectedZone?.thread == thread.id ? self.selectedZone!.index : -1
        let key = DerivedCache.TrackKey(
          revision: self.capture.revision, zones: thread.zones.count, start: self.visibleStart, end: self.visibleEnd, selected: selected)
        if let cached = self.cache.tracks[thread.id], cached.key == key {
          if !cached.data.zones.start.isEmpty { tracks.append(cached.data) }
          continue
        }
        let data = self.buildTrack(thread, from: from, to: to, minTicks: minTicks, selected: selected)
        self.cache.tracks[thread.id] = (key, data)
        if !data.zones.start.isEmpty { tracks.append(data) }
      }
      return tracks
    }
  }

  private func buildTrack(_ thread: CaptureThread, from: UInt64, to: UInt64, minTicks: UInt64, selected: Int) -> TrackData {
    let zones = thread.zones
    var names: [String] = []
    var localName: [UInt32: Int32] = [:]
    var table = TimelineZones()
    var indices: [Int] = []
    var position = -1
    let capEnd = max(self.capture.endTicks, to)
    for i in self.capture.zoneIndices(thread: thread, from: from, to: to) {
      let end = zones.end[i] == .max ? capEnd : zones.end[i]
      if end - min(end, zones.start[i]) < minTicks, i != selected { continue }
      var top = i
      while zones.parent[top] >= 0 { top = Int(zones.parent[top]) }
      let id = zones.name[i]
      let local: Int32
      if let known = localName[id] {
        local = known
      } else {
        local = Int32(names.count)
        names.append(self.capture.name(id))
        localName[id] = local
      }
      if i == selected { position = indices.count }
      table.start.append(self.ms(zones.start[i]))
      table.end.append(self.ms(end))
      table.depth.append(UInt8(min(Int(zones.depth[i]), 255)))
      table.hue.append(Phase.hue(ofTopLevel: self.capture.name(zones.name[top])))
      table.name.append(local)
      indices.append(i)
    }
    table.names = names
    let frame = self.capture.frames.first { $0.thread == thread.id }
    let subtitle = frame.flatMap { self.capture.windows[$0.window] } ?? "\(thread.zones.count) zones"
    return TrackData(thread: thread.id, name: thread.name.isEmpty ? "Thread \(thread.id)" : thread.name, subtitle: subtitle, zones: table, indices: indices, selected: position)
  }

  /// The GPU passes overlapping the window, depth 0, hued by pass name.
  func gpuTrack() -> TimelineZones {
    self.withLock {
      let key = DerivedCache.TrackKey(
        revision: self.capture.revision, zones: self.capture.gpuPasses.count, start: self.visibleStart, end: self.visibleEnd, selected: -1)
      if let cached = self.cache.gpu, cached.key == key { return cached.data }
      let from = self.ticks(atMilliseconds: self.visibleStart)
      let to = self.ticks(atMilliseconds: self.visibleEnd)
      var table = TimelineZones()
      var names: [String] = []
      var local: [UInt32: Int32] = [:]
      for pass in self.capture.gpuPasses where pass.end >= from && pass.start <= to {
        let id: Int32
        if let known = local[pass.name] {
          id = known
        } else {
          id = Int32(names.count)
          names.append(self.capture.name(pass.name))
          local[pass.name] = id
        }
        table.start.append(self.ms(pass.start))
        table.end.append(self.ms(pass.end))
        table.depth.append(0)
        table.hue.append(Self.gpuHue(names[Int(id)]))
        table.name.append(id)
      }
      table.names = names
      self.cache.gpu = (key, table)
      return table
    }
  }

  /// The samples in the window as (milliseconds, hue), thinned to about `limit`. Addresses not
  /// yet named are drawn as own code and resolved in the background.
  func sampleLane(limit: Int = 600) -> [(ms: Double, hue: ThemeHue)] {
    self.withLock {
      guard let thread = self.capture.threads.first(where: { $0.samples.count > 0 }) else { return [] }
      let table = thread.samples
      let from = self.ticks(atMilliseconds: self.visibleStart)
      let to = self.ticks(atMilliseconds: self.visibleEnd)
      var i = lowerBound(table.time, from)
      var hi = i
      while hi < table.count, table.time[hi] <= to { hi += 1 }
      let stride = max((hi - i) / limit, 1)
      var out: [(Double, ThemeHue)] = []
      var wanted: [UInt64] = []
      while i < hi {
        if table.depth[i] > 0 {
          let address = table.addresses[Int(table.first[i])]
          if let hue = self.cache.sampleHues[address] {
            out.append((self.ms(table.time[i]), hue))
          } else if self.symbolsAreInstant {
            let category = Capture.category(of: self.symbols.symbol(address))
            let hue = Self.hue(of: category)
            self.cache.sampleHues[address] = hue
            out.append((self.ms(table.time[i]), hue))
          } else {
            wanted.append(address)
            out.append((self.ms(table.time[i]), .blue))
          }
        }
        i += stride
      }
      if !wanted.isEmpty { self.resolveInBackground(wanted) }
      return out
    }
  }

  private func resolveInBackground(_ addresses: [UInt64]) {
    cache.pendingAddresses.formUnion(addresses.filter { self.cache.sampleHues[$0] == nil })
    guard !cache.resolving, !cache.pendingAddresses.isEmpty, let symbolicator = self.symbols as? Symbolicator else { return }
    cache.resolving = true
    let batch = Array(cache.pendingAddresses.prefix(400))
    DispatchQueue.global(qos: .utility).async { [self] in
      symbolicator.prefetch(batch)
      let hues = batch.map { (address: $0, hue: Self.hue(of: Capture.category(of: symbolicator.symbol($0)))) }
      self.withLock {
        for (address, hue) in hues {
          self.cache.sampleHues[address] = hue
          self.cache.pendingAddresses.remove(address)
        }
        self.cache.resolving = false
        self.changed()
      }
    }
  }

  /// A counter's points in the window as (milliseconds, value), thinned to about `limit`.
  func counterLane(_ name: String, limit: Int = 600) -> (points: [(ms: Double, value: Double)], maximum: Double) {
    self.withLock {
      guard let series = self.capture.counters[name] else { return ([], 0) }
      let from = self.ticks(atMilliseconds: self.visibleStart)
      let to = self.ticks(atMilliseconds: self.visibleEnd)
      // One point before the window, so the line enters from the left.
      var i = max(lowerBound(series.time, from) - 1, 0)
      var hi = i
      while hi < series.time.count, series.time[hi] <= to { hi += 1 }
      if hi < series.time.count { hi += 1 }
      let stride = max((hi - i) / limit, 1)
      var points: [(Double, Double)] = []
      var maximum = 0.0
      while i < hi {
        let v = Double(series.value[i])
        points.append((self.ms(series.time[i]), v))
        maximum = max(maximum, v)
        i += stride
      }
      return (points, maximum)
    }
  }

  var hasSamples: Bool {
    self.withLock { self.capture.threads.contains { $0.samples.count > 0 } }
  }

  /// The ruler's ticks: a round step giving about `count` marks across the window.
  func rulerTicks(count: Int = 8) -> (step: Double, first: Double) {
    self.withLock {
      let span = max(self.visibleEnd - self.visibleStart, 0.0001)
      let raw = span / Double(max(count, 1))
      let magnitude = pow(10, floor(log10(raw)))
      let unit = [1.0, 2.0, 5.0, 10.0].first { $0 * magnitude >= raw } ?? 10
      let step = unit * magnitude
      return (step, ceil(self.visibleStart / step) * step)
    }
  }

  // MARK: Inspector

  /// What the inspector shows for the selected zone; nil without a (valid) selection.
  func inspectorModel() -> ZoneInspectorModel? {
    self.withLock {
      guard let ref = self.selectedZone, let thread = self.capture.thread(id: ref.thread), ref.index >= 0, ref.index < thread.zones.count
      else { return nil }
      let range = self.frameRange
      // Stats over many frames are recomputed as the capture grows by a few dozen frames, not every one.
      let key = [ref.index, Int(ref.thread), range?.lowerBound ?? -1, range?.upperBound ?? -1, self.capture.frames.count / 25]
      if self.cache.inspectorKey == key { return self.cache.inspector }
      let model = self.buildInspector(ref, thread, range)
      self.cache.inspectorKey = key
      self.cache.inspector = model
      return model
    }
  }

  private func buildInspector(_ ref: ZoneRef, _ thread: CaptureThread, _ range: Range<Int>?) -> ZoneInspectorModel {
    let zones = thread.zones
    let i = ref.index
    let name = self.capture.name(zones.name[i])
    let end = zones.end[i] == .max ? self.capture.endTicks : zones.end[i]
    let duration = self.capture.milliseconds(from: zones.start[i], to: end)
    var childTotal = 0.0
    var children: [ZoneInspectorModel.Child] = []
    var k = i + 1
    while k < zones.count, zones.start[k] < end {
      if Int(zones.parent[k]) == i {
        let childEnd = zones.end[k] == .max ? end : zones.end[k]
        let ms = self.capture.milliseconds(from: zones.start[k], to: childEnd)
        childTotal += ms
        children.append(.init(name: self.capture.name(zones.name[k]), milliseconds: ms, ref: ZoneRef(thread: ref.thread, index: k)))
      }
      k += 1
    }
    var path: [String] = []
    var p = i
    while p >= 0 {
      path.append(self.capture.name(zones.name[p]))
      p = Int(zones.parent[p])
    }
    var top = i
    while zones.parent[top] >= 0 { top = Int(zones.parent[top]) }
    let frame = self.frameIndex(containing: zones.start[i], thread: ref.thread)
    let stat = self.capture.zoneStat(name, frames: range)
    // The histogram: the durations of every zone of this name in the frames, in 16 bins.
    var durations: [Double] = []
    if let id = self.capture.nameID(name) {
      let frames = self.capture.frames
      let span = range.map { max($0.lowerBound, 0)..<min($0.upperBound, frames.count) } ?? 0..<frames.count
      for f in span {
        let fr = frames[f]
        guard let t = self.capture.thread(id: fr.thread) else { continue }
        var z = lowerBound(t.zones.start, fr.start)
        while z < t.zones.count, t.zones.start[z] <= fr.end {
          if t.zones.name[z] == id, t.zones.end[z] != .max { durations.append(self.capture.milliseconds(from: t.zones.start[z], to: t.zones.end[z])) }
          z += 1
        }
      }
    }
    var histogram = [Int](repeating: 0, count: 16)
    if let top = durations.max(), top > 0 {
      for d in durations { histogram[min(Int(d / top * 16), 15)] += 1 }
    }
    var redraws: [ZoneInspectorModel.Redraw] = []
    if let frame {
      let f = self.capture.frames[frame]
      for r in self.capture.redraws where r.time >= f.start && r.time <= f.end {
        let detail = self.capture.name(r.cause)
        redraws.append(.init(letter: r.flags.contains(.layout) ? "L" : "R", title: self.capture.name(r.type), detail: detail.isEmpty ? "unknown" : detail))
        if redraws.count == 8 { break }
      }
    }
    let selectedFrames = range?.count ?? self.capture.frames.count
    return ZoneInspectorModel(
      name: name, hue: Phase.hue(ofTopLevel: self.capture.name(zones.name[top])), path: path.reversed().joined(separator: " › "),
      durationMs: duration, selfMs: max(duration - childTotal, 0), frame: frame,
      thread: thread.name.isEmpty ? "Thread \(thread.id)" : thread.name, frameCount: selectedFrames,
      count: stat?.count ?? 0, meanMs: stat?.meanMs ?? 0, p95Ms: stat?.p95Ms ?? 0, maxMs: stat?.maxMs ?? 0,
      histogram: histogram, children: Array(children.prefix(12)), redraws: redraws)
  }

  /// The frame of `thread` whose span holds `ticks`.
  func frameIndex(containing ticks: UInt64, thread: UInt32) -> Int? {
    let frames = self.capture.frames
    var lo = 0
    var hi = frames.count
    while lo < hi {
      let mid = (lo + hi) >> 1
      if frames[mid].end < ticks { lo = mid + 1 } else { hi = mid }
    }
    var i = lo
    while i < min(lo + 8, frames.count) {
      if frames[i].start <= ticks, frames[i].thread == thread { return i }
      i += 1
    }
    return nil
  }
}
