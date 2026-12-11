import Foundation
import ProfilerRuntime

/// Where a frame's CPU time goes, in terms every UI shares, so a SwiftUI recording reads next to
/// a retained or an immediate one (docs/UIProfileComparisonPlan.md, "The phase table").
public enum FramePhase: String, CaseIterable, Codable, Sendable {
  /// The benchmark's own tick (`driver` zone): the scenario changing its model.
  case driver
  /// Working out what changed: state writes, diffing, the immediate frame closure, SwiftUI's
  /// attribute graph and `body`s, hit testing, animations.
  case state = "state, diffing"
  case layout
  /// Shaping and measuring text (Core Text), wherever it runs.
  case text
  /// Turning the laid-out tree into something to draw: paint order, display lists, shapes.
  case drawing = "build drawing"
  /// Handing it over: buffers, encoding, Core Animation's commit.
  case commit = "encode, commit"
  /// Waiting for the GPU (`gpuWait`): only its running part counts, as everywhere.
  case gpuWait = "GPU wait"
  /// The run loop's own machinery: waking, going back to sleep, dispatching to sources and
  /// observers, with nothing of the app's below it.
  case runLoop = "run loop"
  /// The recording's own work on the thread (the profiler's runtime): reported so a reader can
  /// take it out, never part of the UI's cost.
  case profiler
  /// None of the above, listed by symbol in `PhaseBreakdown.unmatched`.
  case other
}

/// One recording's UI-thread samples by `FramePhase`.
public struct PhaseBreakdown: Codable, Equatable, Sendable {
  public struct Row: Codable, Equatable, Sendable {
    public var phase: FramePhase
    public var samples: Int
    /// Of the running samples.
    public var share: Double
    /// `samples` × the sampling interval over the frames: milliseconds per frame.
    public var msPerFrame: Double
  }

  public struct Symbol: Codable, Equatable, Sendable {
    public var symbol: String
    public var samples: Int
    public init(symbol: String, samples: Int) {
      self.symbol = symbol
      self.samples = samples
    }
  }

  /// The threads counted: those the frames ran on (SwiftUI's main thread; each MetalGraphics
  /// window's thread).
  public var threads: [String]
  public var frames: Int
  /// Samples taken while the thread ran, and while it waited (not counted in `rows`).
  public var running: Int
  public var waiting: Int
  /// The median gap between a thread's samples, in milliseconds.
  public var intervalMs: Double
  /// Every phase, in `FramePhase` order.
  public var rows: [Row]
  /// The share of running samples whose leaf is in malloc or ARC: a cost across every phase.
  public var allocationARCShare: Double
  /// The commonest leaf symbols of the samples in `other`, most first.
  public var unmatched: [Symbol]
  /// Sampled milliseconds per frame by the precise zone each running sample fell in, ignoring
  /// symbols (Core Text in a layout zone counts as layout): what `zonePhaseTimes` measures
  /// exactly, to check the sampling against.
  public var byZoneMsPerFrame: [String: Double] = [:]

  public func row(_ phase: FramePhase) -> Row? { self.rows.first { $0.phase == phase } }
}

/// Exact time per frame by phase from zones (retained and immediate recordings), to check the
/// sampled breakdown against.
public struct ZonePhaseTimes: Codable, Equatable, Sendable {
  public var frames: Int
  /// Milliseconds per frame by phase; phases no zone maps to are absent.
  public var msPerFrame: [String: Double]
}

public enum PhaseTable {
  /// A zone's phase, and whether it is precise (it wraps exactly that work, as our UIs' zones
  /// do) or coarse (SwiftUI's `commit` zone, around Core Animation's whole commit observer, in
  /// which SwiftUI may do all of its work): a coarse zone decides only when no symbol does.
  public static func zone(_ name: String) -> (phase: FramePhase, precise: Bool)? {
    switch name {
    case "driver": (.driver, true)
    case "update", "hitTest", "animations", "record", "interaction", "hash": (.state, true)
    case "layout", "immediateLayout": (.layout, true)
    case "render", "paintOrder", "draw", "gridMapping", "gridBuffers": (.drawing, true)
    case "upload", "encode": (.commit, true)
    case "gpuWait": (.gpuWait, true)
    case "commit": (.commit, false)
    default: nil
    }
  }

  /// How specific a symbol rule is. In a stack, the innermost match of the most specific tier
  /// decides: a layout function under the attribute graph is layout, and the attribute graph
  /// under Core Animation's commit is state.
  public enum Tier: Int, Comparable, Sendable {
    /// Names one kind of work (a layout, Core Text, a display list, a `body`).
    case specific = 0
    /// SwiftUI's attribute graph: it runs bodies and layouts alike, so only when nothing
    /// more specific is on the stack.
    case graph = 1
    /// Only frames around everything (Core Animation's commit, the run loop's observers).
    case outer = 2
    public static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
  }

  /// The symbol rules, first match wins within a symbol. Text comes first, so Core Text under a
  /// layout or a zone is text.
  public static let rules: [(phase: FramePhase, tier: Tier, pattern: String)] = [
    (.profiler, .specific, #"ProfilerImages|ProfilerRecorder|ProfilerSampler|ProfilerAllocations|ProfilerThreadBuffer|ProfilerHooks"#),
    (.text, .specific, #"OTL::|\bCT[A-Z][A-Za-z]+|\bT(Typesetter|Line|Run|OpenType|Shaping|Kerning|Font|Glyph)|CoreText|TextLayout|NSStringDrawing|TextShaper|shapeText|GlyphRun"#),
    (.layout, .specific, #"sizeThatFits|placeSubviews|LayoutComputer|StackLayout|LayoutEngine|explicitAlignment|_PaddingLayout|_FrameLayout|_FlexFrameLayout|LazyStack|LazyLayout|ViewGeometry|DynamicLayout|calcSize|calcPosition|layoutSize|LayoutPass|lengthAndSpacing|placement\("#),
    (.drawing, .specific, #"DisplayList|\bRB::|RBDisplayList|RBDrawable|CA::Layer::display|drawInContext|\bCG[A-Z][A-Za-z]+|Graphics2D|paintOrder|ShapeStyle.*render|_ViewRendererHost.*render"#),
    (.commit, .specific, #"CA::Render::|CA::Context::commit|commit_transaction|CA::Layer::commit|MTLCommandBuffer|encodeCompute|AGXG|IOGPU"#),
    (.state, .specific, #"\.body\.getter|body\.getter|ObservationRegistrar|withObservationTracking|ObservationTracking|ForEachState|AnimatorState|AnimationState|PropertyList|StoredLocation|DynamicProperty|GraphHost|ViewGraph|__modelDidChange|ListRows|setItems"#),
    (.state, .graph, #"\bAG::|\bAGGraph|\bAGSubgraph|\bAGAttribute"#),
    (.commit, .outer, #"CA::Transaction::commit|CA::Transaction::|CFRUNLOOP_IS_CALLING_OUT_TO_AN_OBSERVER"#),
    // Only within `runLoopReach` frames of the leaf: the run loop with only system calls under
    // it. Anything deeper under a run loop is the app's, and stays `other` until a rule names it.
    (.runLoop, .outer, #"__CFRunLoopServiceMachPort|__CFRunLoopRun\b|_CFRunLoopRunSpecific|__CFRunLoopDoObservers|__CFRunLoopDoSources0|__CFRunLoopDoTimers|_DPSNextEvent|ReceiveNextEventCommon"#),
  ]

  /// How close to the leaf a `runLoop` frame must be to count. A run loop's wait is five frames
  /// deep: the trap, `mach_msg2_internal`, `mach_msg_overwrite`, `mach_msg`, then
  /// `__CFRunLoopServiceMachPort` at depth 4.
  public static let runLoopReach = 5

  nonisolated(unsafe) static let compiled: [(phase: FramePhase, tier: Tier, regex: NSRegularExpression)] =
    rules.map { ($0.phase, $0.tier, try! NSRegularExpression(pattern: $0.pattern)) }

  /// The first rule a symbol matches.
  public static func match(_ symbol: String) -> (phase: FramePhase, tier: Tier)? {
    let range = NSRange(symbol.startIndex..., in: symbol)
    for rule in compiled where rule.regex.firstMatch(in: symbol, range: range) != nil {
      return (rule.phase, rule.tier)
    }
    return nil
  }
}

extension Capture {
  /// The threads frames ran on: the UI threads.
  public var frameThreads: [CaptureThread] {
    var seen = Set<UInt32>()
    var out: [CaptureThread] = []
    for f in self.frames where seen.insert(f.thread).inserted {
      if let t = self.thread(id: f.thread) { out.append(t) }
    }
    return out
  }

  /// Every running sample on the UI threads, by phase. A sample's phase: the profiler's own
  /// frames, or Core Text, anywhere on its stack decide first; else the innermost precise zone
  /// open on its thread at its time; else the innermost symbol of the most specific tier
  /// (`PhaseTable.rules`); else a coarse zone; else `other`. Samples outside frames count too
  /// (the driver runs between them), as the thread's CPU time does.
  /// `frames` narrows it to the time from the first of those frames' start to the last one's
  /// end; nil: the whole recording.
  public func phaseBreakdown(_ frames: Range<Int>? = nil, symbols: SymbolResolving, unmatchedTop: Int = 15) -> PhaseBreakdown {
    let threads = self.frameThreads
    let span = self.phaseSpan(frames)
    var counts: [FramePhase: Int] = [:]
    var running = 0, allocationARC = 0
    var unmatched: [UInt64: Int] = [:]
    var categoryOf: [UInt64: SampleCategory] = [:]
    var byZone: [FramePhase: Int] = [:]
    let classified = self.classifySamples(threads: threads, span: span, symbols: symbols) { phase, zoneName, table, i in
      running += 1
      if let zone = zoneName.flatMap(PhaseTable.zone), zone.precise { byZone[zone.phase, default: 0] += 1 }
      counts[phase, default: 0] += 1
      let leaf = table.addresses[Int(table.first[i])]
      let category = categoryOf[leaf] ?? {
        let c = Capture.category(of: symbols.symbol(leaf))
        categoryOf[leaf] = c
        return c
      }()
      if category == .malloc || category == .arc { allocationARC += 1 }
      if phase == .other { unmatched[leaf, default: 0] += 1 }
    }
    let interval = classified.intervalMs
    let frames = self.phaseFrameCount(threads, span)
    let rows = FramePhase.allCases.map { phase -> PhaseBreakdown.Row in
      let n = counts[phase] ?? 0
      return .init(phase: phase, samples: n, share: running > 0 ? Double(n) / Double(running) : 0,
                   msPerFrame: frames > 0 ? Double(n) * interval / Double(frames) : 0)
    }
    var bySymbol: [String: Int] = [:]
    for (a, n) in unmatched { bySymbol[symbols.symbol(a), default: 0] += n }
    let sorted: [(key: String, value: Int)] = bySymbol.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
    var breakdown = PhaseBreakdown(
      threads: threads.map(\.name), frames: frames, running: running, waiting: classified.waiting, intervalMs: interval,
      rows: rows, allocationARCShare: running > 0 ? Double(allocationARC) / Double(running) : 0,
      unmatched: sorted.prefix(unmatchedTop).map { .init(symbol: $0.key, samples: $0.value) })
    if frames > 0 {
      breakdown.byZoneMsPerFrame = Dictionary(uniqueKeysWithValues: byZone.map { ($0.key.rawValue, Double($0.value) * interval / Double(frames)) })
    }
    return breakdown
  }

  /// Each running sample on the UI threads with its phase, the innermost mapped zone open at
  /// it (if any) and its stack's symbols (innermost first): what `mgtrace stacks` groups, to
  /// extend the rules, and what the rule tests' fixtures are cut from.
  public func phaseStacks(symbols: SymbolResolving) -> [(phase: FramePhase, zone: String?, stack: [String])] {
    var out: [(phase: FramePhase, zone: String?, stack: [String])] = []
    _ = self.classifySamples(threads: self.frameThreads, span: nil, symbols: symbols) { phase, zone, table, i in
      let first = Int(table.first[i])
      out.append((phase, zone, (0..<Int(table.depth[i])).map { symbols.symbol(table.addresses[first + $0]) }))
    }
    return out
  }

  /// The ticks from the first of `frames`' start to the last one's end; nil for everything.
  func phaseSpan(_ frames: Range<Int>?) -> (UInt64, UInt64)? {
    guard let frames else { return nil }
    let r = self.clamp(frames)
    guard !r.isEmpty else { return (1, 0) }
    return (self.frames[r.lowerBound].start, self.frames[r.upperBound - 1].end)
  }

  /// How many frames ran on `threads` within `span`.
  func phaseFrameCount(_ threads: [CaptureThread], _ span: (UInt64, UInt64)?) -> Int {
    self.frames.filter { f in
      threads.contains { $0.id == f.thread } && (span.map { f.start >= $0.0 && f.end <= $0.1 } ?? true)
    }.count
  }

  /// Calls `body` with the phase of every running sample on `threads`; returns the waiting
  /// samples' count and the median sampling interval.
  private func classifySamples(
    threads: [CaptureThread], span: (UInt64, UInt64)?, symbols: SymbolResolving,
    _ body: (FramePhase, String?, SampleTable, Int) -> Void
  ) -> (waiting: Int, intervalMs: Double) {
    var waiting = 0
    var ruleOf: [UInt64: (phase: FramePhase, tier: PhaseTable.Tier)?] = [:]
    var zoneOf: [UInt32: (phase: FramePhase, precise: Bool)?] = [:]
    var gaps: [UInt64] = []
    func rule(_ address: UInt64) -> (phase: FramePhase, tier: PhaseTable.Tier)? {
      if let known = ruleOf[address] { return known }
      let found = PhaseTable.match(symbols.symbol(address))
      ruleOf[address] = found
      return found
    }
    func zone(_ name: UInt32) -> (phase: FramePhase, precise: Bool)? {
      if let known = zoneOf[name] { return known }
      let found = PhaseTable.zone(self.name(name))
      zoneOf[name] = found
      return found
    }
    for t in threads {
      let table = t.samples
      let zones = t.zones
      // Zones open at each sample, walked forward with the samples (both ordered by time).
      var open: [Int] = []
      var nextZone = 0
      for i in 0..<table.count {
        let time = table.time[i]
        if i > 0, time > table.time[i - 1] { gaps.append(time - table.time[i - 1]) }
        while nextZone < zones.count, zones.start[nextZone] <= time { open.append(nextZone); nextZone += 1 }
        open.removeAll { zones.end[$0] <= time }
        if let span, time < span.0 || time > span.1 { continue }
        if i < table.waiting.count, table.waiting[i] { waiting += 1; continue }
        guard table.depth[i] > 0 else { continue }
        let first = Int(table.first[i]), depth = Int(table.depth[i])
        // Symbols: the innermost match of the best tier; the profiler or Core Text anywhere.
        var best: (phase: FramePhase, tier: PhaseTable.Tier)?
        var overriding: FramePhase?
        for k in 0..<depth {
          guard let r = rule(table.addresses[first + k]) else { continue }
          if r.phase == .runLoop, k > PhaseTable.runLoopReach { continue }
          if r.phase == .text || r.phase == .profiler { overriding = r.phase; break }
          if best == nil || r.tier < best!.tier { best = r }
        }
        var zonePhase: (phase: FramePhase, precise: Bool)?
        var zoneName: String?
        for z in open.reversed() {
          if let p = zone(zones.name[z]) { zonePhase = p; zoneName = self.name(zones.name[z]); break }
        }
        let phase: FramePhase
        if let overriding {
          phase = overriding
        } else if let z = zonePhase, z.precise {
          phase = z.phase
        } else if let b = best, b.tier != .outer {
          phase = b.phase
        } else if let z = zonePhase {
          phase = z.phase
        } else if let b = best {
          phase = b.phase
        } else {
          phase = .other
        }
        body(phase, zoneName, table, i)
      }
    }
    return (waiting, gaps.isEmpty ? 0 : self.milliseconds(gaps.sorted()[gaps.count / 2]))
  }

  /// Every address on the UI threads' running samples, for `Symbolicator.prefetch` before
  /// `phaseBreakdown`.
  public var frameThreadAddresses: [UInt64] {
    var all = Set<UInt64>()
    for t in self.frameThreads {
      let table = t.samples
      for i in 0..<table.count where !(i < table.waiting.count && table.waiting[i]) {
        let first = Int(table.first[i])
        for k in 0..<Int(table.depth[i]) { all.insert(table.addresses[first + k]) }
      }
    }
    return Array(all)
  }

  /// Exact milliseconds per frame by phase from the UI threads' zones: each zone's self time
  /// goes to its phase, or to its nearest mapped ancestor's.
  public func zonePhaseTimes(_ frames: Range<Int>? = nil) -> ZonePhaseTimes {
    let threads = self.frameThreads
    let span = self.phaseSpan(frames)
    var totals: [String: Double] = [:]
    for t in threads {
      let z = t.zones
      for i in 0..<z.count where z.end[i] != UInt64.max && (span.map { z.start[i] >= $0.0 && z.end[i] <= $0.1 } ?? true) {
        var own = self.milliseconds(from: z.start[i], to: z.end[i])
        // Less the children's time: a zone's self time.
        var j = i + 1
        while j < z.count, z.start[j] < z.end[i] {
          if z.parent[j] == Int32(i), z.end[j] != UInt64.max { own -= self.milliseconds(from: z.start[j], to: z.end[j]) }
          j += 1
        }
        var k = Int32(i)
        var phase: FramePhase?
        while k >= 0 {
          if let p = PhaseTable.zone(self.name(z.name[Int(k)])) { phase = p.phase; break }
          k = z.parent[Int(k)]
        }
        if let phase { totals[phase.rawValue, default: 0] += max(own, 0) }
      }
    }
    let count = self.phaseFrameCount(threads, span)
    return ZonePhaseTimes(frames: count, msPerFrame: totals.mapValues { count > 0 ? $0 / Double(count) : 0 })
  }
}
