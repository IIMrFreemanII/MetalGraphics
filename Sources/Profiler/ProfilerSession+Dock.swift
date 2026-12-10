import Foundation
import ImmediateUI
import MetalGraphicsLib
import ProfilerModel
import ProfilerRuntime

/// What a dock tab's content depends on: the capture, how many frames it has (rounded, so a live
/// capture rebuilds a tab every few dozen frames, not every one) and the frames selected.
struct CaptureKey: Equatable {
  var capture: ObjectIdentifier
  var frames: Int
  var lower: Int
  var upper: Int
}

/// One row of the flame graph, as `ui.flameGraph` takes them, with what a click needs.
struct FlameModel {
  var nodes = FlameNodes()
  /// The rows drawn, in the order of `nodes`; `path` is from the capture's root, whatever the focus.
  var rows: [FlameRow] = []
  var isSamples = false
  /// "240 frames (#1120–#1359)".
  var title = ""
}

/// One element of the Redraws tab: a node of the tree, or one that redrew but is not in it.
struct RedrawRow: Equatable {
  var element: UInt64
  var type: String
  var label: String
  var depth: Int
  var count: Int
  var layouts: Int
  var renders: Int
  /// x, y, width, height in the window's points.
  var frame: SIMD4<Float>
  var inTree: Bool

  func value(_ metric: RedrawMetric) -> Int {
    switch metric {
    case .layout: self.layouts
    case .draw: self.renders
    case .redraws: self.count
    }
  }
}

struct RedrawModel {
  var rows: [RedrawRow] = []
  var extra: [RedrawRow] = []
  var size = SIMD2<Float>(1, 1)
  var peak = 0
  var windowName = ""
}

/// A zone's numbers over the selected frames, one row of the Stats table.
struct StatsRow: Identifiable, Sendable {
  var id: String { self.zone }
  var zone: String
  var count: Int
  var total: Double
  var selfMs: Double
  var mean: Double
  var p95: Double
  var max: Double
}

/// A counter over the selected frames: the Allocations tab.
struct AllocationsModel {
  var counts: [(frame: Int, value: Int64)] = []
  var bytes: [(frame: Int, value: Int64)] = []
  var frees: [(frame: Int, value: Int64)] = []

  var isEmpty: Bool { self.counts.isEmpty && self.bytes.isEmpty }
}

/// Two captures side by side: the Compare tab.
struct CompareModel {
  var aName = ""
  var bName = ""
  var a = FrameStats()
  var b = FrameStats()
  var rows: [CompareRow] = []
  var aAllocations = 0.0
  var bAllocations = 0.0
}

/// The tabs' derived data, kept until what it came from changes.
struct DockCache {
  struct FlameKey: Equatable {
    var capture: CaptureKey
    var source: FlameSource
    var focus: [String]?
    /// `symbolRevision`: samples drawn with hex names are made again once resolved.
    var symbols: Int
  }
  struct RedrawKey: Equatable {
    var capture: CaptureKey
    var frame: Int
    var metric: RedrawMetric
  }
  struct CompareKey: Equatable {
    var capture: CaptureKey
    var baseline: ObjectIdentifier
    var swapped: Bool
  }
  var flame: (key: FlameKey, model: FlameModel)?
  var redraws: (key: RedrawKey, model: RedrawModel)?
  var compare: (key: CompareKey, model: CompareModel)?
  struct PhaseKey: Equatable {
    var capture: CaptureKey
    var symbols: Int
  }
  struct BaselinePhaseKey: Equatable {
    var baseline: ObjectIdentifier
    var symbols: Int
  }
  var phases: (key: PhaseKey, model: PhaseBreakdown)?
  var baselinePhases: (key: BaselinePhaseKey, model: PhaseBreakdown)?
}

/// One phase of the Stats tab's Phases view.
struct PhaseRow: Identifiable, Sendable {
  var id: String { self.phase }
  var phase: String
  var samples: Int
  var share: Double
  var msPerFrame: Double
}

extension ProfilerSession {
  /// A live capture's count rounded down to a multiple of 25 from 25 on.
  static func bucket(_ count: Int) -> Int { count < 25 ? count : count / 25 * 25 }

  func captureKey() -> CaptureKey {
    self.withLock {
      CaptureKey(
        capture: ObjectIdentifier(self.capture), frames: Self.bucket(self.capture.frames.count),
        lower: self.frameRange?.lowerBound ?? -1, upper: self.frameRange?.upperBound ?? -1)
    }
  }

  /// "240 frames (#1120–#1359)": the frames the tabs read, the selected range or all of them.
  var selectionText: String {
    self.withLock {
      let count = self.capture.frames.count
      guard count > 0 else { return "no frames" }
      let range = self.frameRange ?? 0..<count
      let lo = max(range.lowerBound, 0), hi = min(range.upperBound, count)
      guard hi > lo else { return "no frames" }
      return "\(hi - lo) frame\(hi - lo == 1 ? "" : "s") (#\(lo)–#\(hi - 1))"
    }
  }

  // MARK: Flame graph

  /// The aggregated rows the flame graph draws, for the selected frames and focus; cached.
  func flameModel() -> FlameModel {
    self.withLock {
      let key = DockCache.FlameKey(
        capture: self.captureKey(), source: self.flameSource, focus: self.flameFocus,
        symbols: self.flameSource == .samples ? self.symbolRevision : 0)
      if let cached = self.dock.flame, cached.key == key { return cached.model }
      let model = self.buildFlame()
      self.dock.flame = (key, model)
      return model
    }
  }

  private func buildFlame() -> FlameModel {
    let samples = self.flameSource == .samples
    if samples { self.prefetchSymbols() }
    var all = samples
      ? self.capture.sampleFlameRows(self.frameRange, symbols: self.displaySymbols)
      : self.capture.flameRows(self.frameRange)
    // Without frames or zones the graph is a lone root: nothing to show.
    if all.count == 1, all[0].totalMs == 0 { all = [] }
    var shares: [Double] = all.map { $0.x1 - $0.x0 }
    var rows = all
    if let focus = self.flameFocus, let base = all.first(where: { $0.path == focus }) {
      let n = focus.count
      let width = base.x1 - base.x0
      var kept: [FlameRow] = []
      var keptShares: [Double] = []
      for (i, row) in all.enumerated() where row.path.count >= n && Array(row.path.prefix(n)) == focus {
        var r = row
        r.depth -= n
        r.x0 = width > 0 ? (row.x0 - base.x0) / width : 0
        r.x1 = width > 0 ? (row.x1 - base.x0) / width : 0
        kept.append(r)
        keptShares.append(shares[i])
      }
      rows = kept
      shares = keptShares
    }
    var nodes = FlameNodes()
    nodes.depth.reserveCapacity(rows.count)
    for (i, row) in rows.enumerated() {
      let hue: ThemeHue
      if row.path.isEmpty && self.flameFocus == nil {
        hue = .gray
      } else if samples {
        hue = Self.hue(of: Capture.category(of: row.name))
      } else {
        hue = Phase.hue(ofTopLevel: row.path.first ?? "")
      }
      nodes.depth.append(UInt8(min(max(row.depth, 0), 255)))
      nodes.x0.append(Float(row.x0))
      nodes.x1.append(Float(row.x1))
      nodes.hue.append(hue)
      nodes.name.append(Int32(nodes.names.count))
      nodes.names.append(row.name)
      nodes.detail.append(Int32(nodes.names.count))
      nodes.names.append(samples ? String(format: "%.0f %%", shares[i] * 100) : String(format: "%.2f ms", row.totalMs))
    }
    return FlameModel(nodes: nodes, rows: rows, isSamples: samples, title: self.selectionText)
  }

  /// The row of `model` that is the selected zone, or -1 (a samples graph has none).
  func flameSelectedIndex(_ model: FlameModel) -> Int {
    self.withLock {
      guard !model.isSamples, let ref = self.selectedZone, let thread = self.capture.thread(id: ref.thread),
        ref.index >= 0, ref.index < thread.zones.count
      else { return -1 }
      let zones = thread.zones
      var path: [String] = []
      var p = ref.index
      while p >= 0 {
        path.append(self.capture.name(zones.name[p]))
        p = Int(zones.parent[p])
      }
      path.reverse()
      return model.rows.firstIndex { $0.path == path } ?? -1
    }
  }

  /// "frame › update › layout": the focused subtree's path, empty without a focus.
  var flameFocusText: String {
    self.withLock {
      if self.flameSource == .samples, self.symbolsPending { return "Symbolicating…" }
      guard let focus = self.flameFocus else { return "" }
      return ([self.flameSource == .samples ? "all samples" : "frame"] + focus).joined(separator: " › ")
    }
  }

  // MARK: Stats

  func statsRows() -> [StatsRow] {
    self.withLock {
      self.capture.zoneStats(self.frameRange).map {
        StatsRow(zone: $0.name, count: $0.count, total: $0.totalMs, selfMs: $0.selfMs, mean: $0.meanMs, p95: $0.p95Ms, max: $0.maxMs)
      }
    }
  }

  /// The name of the selected zone, for the Stats table's highlight.
  var selectedZoneName: String? {
    self.withLock {
      guard let ref = self.selectedZone, let thread = self.capture.thread(id: ref.thread), ref.index >= 0, ref.index < thread.zones.count
      else { return nil }
      return self.capture.name(thread.zones.name[ref.index])
    }
  }

  // MARK: Redraws

  /// The element tree to show: the latest one of the selected frame's window at or before the
  /// frame, else the latest of any.
  func elementTree() -> ProfilerChunk.Tree? {
    self.withLock {
      let trees = self.capture.trees
      guard !trees.isEmpty else { return nil }
      if let index = self.selectedFrame, self.capture.frames.indices.contains(index) {
        let frame = self.capture.frames[index]
        if let tree = trees.last(where: { $0.window == frame.window && $0.time <= frame.end }) { return tree }
      }
      return trees.last
    }
  }

  func redrawModel() -> RedrawModel {
    self.withLock {
      let key = DockCache.RedrawKey(capture: self.captureKey(), frame: self.selectedFrame ?? -1, metric: self.redrawMetric)
      if let cached = self.dock.redraws, cached.key == key { return cached.model }
      let model = self.buildRedraws()
      self.dock.redraws = (key, model)
      return model
    }
  }

  private func buildRedraws() -> RedrawModel {
    let summary = Dictionary(
      self.capture.redrawSummary(self.frameRange).map { ($0.element, $0) }, uniquingKeysWith: { a, _ in a })
    var model = RedrawModel()
    var seen = Set<UInt64>()
    if let tree = self.elementTree() {
      model.windowName = self.capture.windows[tree.window] ?? ""
      let ids = Set(tree.nodes.map(\.id))
      var children: [UInt64: [Int]] = [:]
      var roots: [Int] = []
      for (i, node) in tree.nodes.enumerated() {
        if node.parent != 0, ids.contains(node.parent) { children[node.parent, default: []].append(i) } else { roots.append(i) }
      }
      var width: Float = 0, height: Float = 0
      func visit(_ index: Int, depth: Int) {
        let node = tree.nodes[index]
        let s = summary[node.id]
        seen.insert(node.id)
        model.rows.append(
          RedrawRow(
            element: node.id, type: node.type, label: node.label, depth: depth, count: s?.count ?? 0, layouts: s?.layouts ?? 0,
            renders: s?.renders ?? 0, frame: SIMD4(node.x, node.y, node.w, node.h), inTree: true))
        width = max(width, node.x + node.w)
        height = max(height, node.y + node.h)
        for child in children[node.id] ?? [] { visit(child, depth: depth + 1) }
      }
      for root in roots { visit(root, depth: 0) }
      model.size = SIMD2(max(width, 1), max(height, 1))
    }
    for s in summary.values.sorted(by: { $0.count != $1.count ? $0.count > $1.count : $0.element < $1.element })
    where !seen.contains(s.element) {
      model.extra.append(
        RedrawRow(
          element: s.element, type: s.type, label: "", depth: 0, count: s.count, layouts: s.layouts, renders: s.renders,
          frame: .zero, inTree: false))
    }
    model.peak = (model.rows + model.extra).map { $0.value(self.redrawMetric) }.max() ?? 0
    return model
  }

  // MARK: Allocations

  func allocationsModel() -> AllocationsModel {
    self.withLock {
      AllocationsModel(
        counts: self.capture.counterPerFrame("malloc.count", self.frameRange),
        bytes: self.capture.counterPerFrame("malloc.bytes", self.frameRange),
        frees: self.capture.counterPerFrame("free.count", self.frameRange))
    }
  }

  // MARK: Compare

  /// A and B: the baseline and the capture on screen, or the other way round when swapped; nil
  /// without a baseline.
  func compareModel() -> CompareModel? {
    self.withLock {
      guard let baseline = self.baseline else { return nil }
      let key = DockCache.CompareKey(capture: self.captureKey(), baseline: ObjectIdentifier(baseline), swapped: self.compareSwapped)
      if let cached = self.dock.compare, cached.key == key { return cached.model }
      let baselineName = self.baselineName ?? "Baseline"
      var model = CompareModel()
      func mean(_ capture: Capture, _ range: Range<Int>?) -> Double {
        let values = capture.counterPerFrame("malloc.count", range).map { Double($0.value) }
        return values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
      }
      if self.compareSwapped {
        model.aName = self.captureName
        model.bName = baselineName
        let result = Capture.compare(self.capture, self.frameRange, baseline, nil)
        (model.a, model.b, model.rows) = (result.a, result.b, result.rows)
        model.aAllocations = mean(self.capture, self.frameRange)
        model.bAllocations = mean(baseline, nil)
      } else {
        model.aName = baselineName
        model.bName = self.captureName
        let result = Capture.compare(baseline, nil, self.capture, self.frameRange)
        (model.a, model.b, model.rows) = (result.a, result.b, result.rows)
        model.aAllocations = mean(baseline, nil)
        model.bAllocations = mean(self.capture, self.frameRange)
      }
      self.dock.compare = (key, model)
      return model
    }
  }

  /// The compare rows the tab shows: `compareOnlyChanged` keeps those that moved by more than 5 %.
  func compareRows(_ model: CompareModel) -> [CompareRow] {
    self.withLock {
      self.compareOnlyChanged ? model.rows.filter { abs($0.deltaPercent) > 5 } : model.rows
    }
  }

  // MARK: Phases

  /// The capture's UI-thread CPU time by phase over the selected frames, named with what is
  /// resolved so far (`prefetchSymbols` resolves the rest and draws again).
  func phaseBreakdown() -> PhaseBreakdown {
    self.prefetchSymbols()
    let symbols = self.displaySymbols
    let revision = self.symbolRevision
    return self.withLock {
      let key = DockCache.PhaseKey(capture: self.captureKey(), symbols: revision)
      if let cached = self.dock.phases, cached.key == key { return cached.model }
      let model = self.capture.phaseBreakdown(self.frameRange, symbols: symbols)
      self.dock.phases = (key, model)
      return model
    }
  }

  /// The baseline's, over all its frames; nil with no baseline.
  func baselinePhaseBreakdown() -> PhaseBreakdown? {
    guard let symbols = self.baselineDisplaySymbols else { return nil }
    let revision = self.symbolRevision
    return self.withLock {
      guard let baseline = self.baseline else { return nil }
      let key = DockCache.BaselinePhaseKey(baseline: ObjectIdentifier(baseline), symbols: revision)
      if let cached = self.dock.baselinePhases, cached.key == key { return cached.model }
      let model = baseline.phaseBreakdown(nil, symbols: symbols)
      self.dock.baselinePhases = (key, model)
      return model
    }
  }

  func phaseRows() -> [PhaseRow] {
    self.phaseBreakdown().rows.map { PhaseRow(phase: $0.phase.rawValue, samples: $0.samples, share: $0.share, msPerFrame: $0.msPerFrame) }
  }

  /// Compare by phase: each phase's milliseconds per frame in A and in B (A is the baseline
  /// unless swapped), phases with no samples on either side left out; with Only ±5%, only
  /// those that moved more.
  func comparePhaseRows() -> [CompareTableRow] {
    guard let baseline = self.baselinePhaseBreakdown() else { return [] }
    let capture = self.phaseBreakdown()
    let (swapped, only) = self.withLock { (self.compareSwapped, self.compareOnlyChanged) }
    let (a, b) = swapped ? (capture, baseline) : (baseline, capture)
    return FramePhase.allCases.compactMap { phase in
      let x = a.row(phase)?.msPerFrame ?? 0, y = b.row(phase)?.msPerFrame ?? 0
      guard (a.row(phase)?.samples ?? 0) + (b.row(phase)?.samples ?? 0) > 0 else { return nil }
      let delta = x == 0 ? (y > 0 ? 100 : 0) : (y - x) / x * 100
      if only && abs(delta) <= 5 { return nil }
      return CompareTableRow(zone: phase.rawValue, a: x, b: y, delta: delta)
    }
  }
}
