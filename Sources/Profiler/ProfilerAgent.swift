import AppGraph
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import ProfilerModel
import ProfilerRuntime

/// The Profiler's agent back end: the shared session (`MetalGraphicsAgent`) run with the
/// profile tools, the app graph and the chat store. The chat panel is the Claude tab; everything
/// else reaches it through the `chat.*`, `agent.*` and `graph.*` automation commands.
@MainActor
final class ProfilerAgent {
  static let shared = ProfilerAgent()

  /// The headless app the windows graph reads (nil in a live app); set when automation launches one.
  nonisolated(unsafe) static var headlessApp: HeadlessApp?

  let store: AgentChatStore
  let host: ProfilerAgentHost
  let session: AgentSession
  private var graphSession: (app: HeadlessApp?, graph: AppGraphSession)?

  init(store: AgentChatStore = .shared, environment: [String: String] = ProcessInfo.processInfo.environment,
       transportFactory: @escaping AgentTransportFactory = { ClaudeCLITransport() }) {
    self.store = store
    host = ProfilerAgentHost()
    session = AgentSession(store: store, host: host, environment: environment, transportFactory: transportFactory)
    host.agent = self
  }

  /// The live graph: the capture, the chat and the windows' controls. Made on first use, and again
  /// when a headless launch brings a new app.
  var graph: AppGraphSession {
    if let graphSession, graphSession.app === Self.headlessApp { return graphSession.graph }
    let graph = AppGraphSession(providers: [
      ProfilerGraphProvider(),
      ChatGraphProvider(store: store, catalog: ProfilerAgentHost.catalog),
      AgentEventGraphProvider(inbox: session.events),
      WindowsGraphProvider(app: Self.headlessApp),
    ])
    graphSession = (Self.headlessApp, graph)
    return graph
  }

  /// `chat.*`, `agent.*` and `graph.*`, merged into the app's commands.
  static var commands: [String: AutomationHost.Command] {
    AgentAutomation.commands { shared.session }
      .merging(AppGraphCommands.commands({ shared.graph }, baseline: { AgentCoreTools.endKey(shared.store.selectedChatID) })) { mine, _ in mine }
  }
}

/// What the shared session needs from the Profiler: its profile, prompt and tools.
@MainActor
final class ProfilerAgentHost: AgentSessionHost {
  weak var agent: ProfilerAgent?

  var appName: String { "Profiler" }
  var launchProfile: AgentLaunchProfile { AgentLaunchProfile(toolServer: "profiler") }
  var systemPrompt: String { Self.prompt + AgentPrompts.shared }
  var catalog: AgentToolCatalog { Self.catalog }
  var graph: AppGraphSession? { agent?.graph }

  static let prompt = """
  You are the assistant inside the Profiler, MetalGraphics' profiler. It shows a capture of a profiling build: frames, \
  zones per thread, stack samples, GPU passes, redraws with their causes and allocations. Your tools read the capture \
  on screen: profile_summary (frame times and the top zones), profile_frame (one frame's zones, GPU passes and \
  redraws), profile_spikes (the slowest frames and the zones that grew in them), profile_phases (CPU time by phase \
  from samples, for any UI, SwiftUI's included), profile_redraws (which elements \
  redrew and why), profile_compare (against the baseline) and profile_self (record this app's own frames). \
  profile_select points the user at a frame, a zone or a tab: after explaining a spike, select the frame so they can \
  see it. Quote numbers from the tools, name frames as #index and zones by name, and say when a capture has no data \
  for a question (no samples, no allocations, no baseline) rather than guessing.
  """

  static var definitions: [AgentToolDefinition] {
    typealias S = AgentSchema
    return [
      .init(name: "profile_summary",
            description: "The capture on screen: frames, drawn, duration, mean and p95 frame time, slow frames (over 16.7 ms), wakes, the top zones by total time, GPU mean, allocations per frame and dropped events. from and to (inclusive frame indices) narrow it; default: the selected frames, else all.",
            schema: S.object(["from": S.integer, "to": S.integer]), effect: .readOnly),
      .init(name: "profile_frame",
            description: "One frame: its index, duration, whether it drew or only woke, its zone tree (name, ms, self, depth; at most 200 zones), its GPU passes and the redraws in it.",
            schema: S.object(["frame": S.integer], required: ["frame"]), effect: .readOnly),
      .init(name: "profile_spikes",
            description: "The slowest frames (count, default 5) with the zones that grew most against their median.",
            schema: S.object(["count": S.integer]), effect: .readOnly),
      .init(name: "profile_redraws",
            description: "Which elements redrew in the selected frames (top 30, with layout and draw counts and the last cause), or, with element (an id from that list), why that element redrew: its trail of causes.",
            schema: S.object(["element": S.integer]), effect: .readOnly),
      .init(name: "profile_compare",
            description: "The capture on screen against the baseline: frame statistics of both and every zone's mean side by side, the biggest relative changes first. An error without a baseline.",
            schema: S.object([:]), effect: .readOnly),
      .init(name: "profile_phases",
            description: "The UI threads' CPU time by phase, from the stack samples: driver, state and diffing, layout, text, build drawing, encode and commit, GPU wait, run loop, profiler, other; each with samples, share and ms per frame, the share in malloc and ARC, and the commonest symbols of `other`. Works for any recording with samples, SwiftUI's included. from and to (inclusive frames) narrow it; baseline: true reads the baseline instead.",
            schema: S.object(["from": S.integer, "to": S.integer, "baseline": S.boolean]), effect: .readOnly),
      .init(name: "profile_select",
            description: "Shows something to the user in the Profiler: select a frame (frame), a zone by name in it (zone) and/or a bottom tab (tab: flame, stats, redraws, allocations, compare). Returns the new selection.",
            schema: S.object(["frame": S.integer, "zone": S.string, "tab": S.oneOf(BottomTab.allCases.map(\.rawValue))]), effect: .view),
    ]
  }

  static let refusals = AgentUITools.Refusals.standard

  static var catalog: AgentToolCatalog {
    AgentToolCatalog(definitions: definitions + AgentUITools.definitions + [AgentLogCapture.definition] + AgentCoreTools.all)
  }

  func summary(_ tool: String, _ a: AutomationValue) -> String {
    switch tool {
    case "profile_summary":
      guard a["from"] != .null || a["to"] != .null else { return "selected frames" }
      return "#\(a["from"].number.map { String(Int($0)) } ?? "0")–#\(a["to"].number.map { String(Int($0)) } ?? "end")"
    case "profile_frame": return a["frame"].number.map { "#\(Int($0))" } ?? ""
    case "profile_spikes": return "\(a["count"].number.map { Int($0) } ?? 5) slowest"
    case "profile_redraws": return a["element"].number.map { "element \(Int($0))" } ?? "all elements"
    case "profile_compare": return "against the baseline"
    case "profile_phases": return (a["baseline"].bool ?? false) ? "the baseline by phase" : "CPU by phase"
    case "profile_select": return [a["frame"].number.map { "#\(Int($0))" }, a["zone"].string, a["tab"].string].compactMap { $0 }.joined(separator: " · ")
    default: return AgentUITools.summary(tool, a) ?? AgentLogCapture.summary(tool, a) ?? AgentCoreTools.summary(tool, a) ?? ""
    }
  }

  func approvalTitle(_ tool: String, _ a: AutomationValue) -> String {
    AgentUITools.approvalTitle(tool, a) ?? (tool == "profile_select" ? "Show that in the Profiler?" : "Allow \(tool)?")
  }

  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    (AgentReferenceSnapshot(reference: reference, label: reference.id, snapshot: [:]), nil)
  }

  func call(_ tool: String, arguments a: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    if tool.hasPrefix("profile_"), tool != ProfileSelfTool.name { return ProfilerQueries.call(tool, a) }
    if tool == AgentLogCapture.definition.name {
      return AgentLogCapture.shared.call(tool, a, chatID: turn.chatID, turnStart: turn.started) ?? .text("Unknown tool \(tool).", isError: true)
    }
    if let outcome = await AgentUITools.call(tool, a, refusals: Self.refusals) { return outcome }
    return .text("Unknown tool \(tool).", isError: true)
  }
}

/// What the profile tools and the `profiler.*` query commands read from the session, as values.
enum ProfilerQueries {
  private static var session: ProfilerSession { .shared }

  static func call(_ tool: String, _ a: AutomationValue) -> AgentToolOutcome {
    do {
      switch tool {
      case "profile_summary": return .json(try summary(from: a["from"].number.map { Int($0) }, to: a["to"].number.map { Int($0) }))
      case "profile_frame":
        guard let index = a["frame"].number.map({ Int($0) }) else { throw AutomationError.invalid("frame must be a frame index.") }
        return .json(try frameDetail(index))
      case "profile_spikes": return .json(try spikes(count: a["count"].number.map { Int($0) } ?? 5))
      case "profile_redraws": return .json(try redraws(element: a["element"].number.map { UInt64($0) }))
      case "profile_compare": return .json(try compare())
      case "profile_phases":
        let frames = try range(from: a["from"].number.map { Int($0) }, to: a["to"].number.map { Int($0) })
        return .json(try phases(frames: frames, baseline: a["baseline"].bool ?? false))
      case "profile_select": return .json(try select(frame: a["frame"].number.map { Int($0) }, zone: a["zone"].string, tab: a["tab"].string))
      default: return .text("Unknown tool \(tool).", isError: true)
      }
    } catch {
      return .text((error as? AutomationError)?.message ?? "\(error)", isError: true)
    }
  }

  private static func number(_ value: Double) -> AutomationValue { .number((value * 1000).rounded() / 1000) }

  private static func stats(_ s: FrameStats) -> AutomationValue {
    ["frames": .number(Double(s.frames)), "drawn": .number(Double(s.drawn)), "meanMs": number(s.meanMs), "p50Ms": number(s.p50Ms),
     "p95Ms": number(s.p95Ms), "maxMs": number(s.maxMs), "slow": .number(Double(s.slow)), "wakes": .number(Double(s.wakes))]
  }

  /// A range from inclusive frame indices; with neither, the selected range (nil: all frames).
  private static func range(from: Int?, to: Int?) throws -> Range<Int>? {
    let count = session.withLock { session.capture.frames.count }
    guard from != nil || to != nil else { return session.withLock { session.frameRange } }
    let lo = from ?? 0
    let hi = (to ?? count - 1) + 1
    guard lo >= 0, hi > lo, hi <= count else { throw AutomationError.invalid("from and to must be frames of the capture (0...\(count - 1)).") }
    return lo..<hi
  }

  static func summary(from: Int?, to: Int?) throws -> AutomationValue {
    let frames = try range(from: from, to: to)
    return try session.withLock {
      let summary = session.capture.summary(frames)
      var value = try JSONDecoder().decode(AutomationValue.self, from: JSONEncoder().encode(summary))
      let line = String(format: "%d frames · mean %.1f ms · p95 %.1f ms", summary.frames, summary.meanMs, summary.p95Ms)
      value = .object((value.object ?? [:]).merging(["text": .string(line)]) { a, _ in a })
      return value
    }
  }

  static func frameDetail(_ index: Int) throws -> AutomationValue {
    try session.withLock {
      let capture = session.capture
      guard capture.frames.indices.contains(index) else {
        throw AutomationError.invalid("frame must be 0..<\(capture.frames.count).")
      }
      let f = capture.frames[index]
      var out: [String: AutomationValue] = [
        "frame": .number(Double(index)), "ms": number(capture.milliseconds(from: f.start, to: f.end)), "drawn": .bool(f.drawn),
        "waking": .bool(f.waking), "window": .string(capture.windows[f.window] ?? ""),
      ]
      var zones: [AutomationValue] = []
      if let thread = capture.thread(id: f.thread) {
        let table = thread.zones
        let indices = capture.zoneIndices(thread: thread, from: f.start, to: f.end)
        var childTotal: [Int: Double] = [:]
        func duration(_ i: Int) -> Double {
          capture.milliseconds(from: table.start[i], to: table.end[i] == .max ? capture.endTicks : table.end[i])
        }
        for i in indices where table.parent[i] >= 0 { childTotal[Int(table.parent[i]), default: 0] += duration(i) }
        for i in indices.prefix(200) {
          let ms = duration(i)
          zones.append(["name": .string(capture.name(table.name[i])), "ms": number(ms), "selfMs": number(max(ms - (childTotal[i] ?? 0), 0)),
                        "depth": .number(Double(table.depth[i]))])
        }
        out["zoneCount"] = .number(Double(indices.count))
      }
      out["zones"] = .array(zones)
      out["gpuPasses"] = .array(capture.gpuPasses(frame: index).map {
        ["name": .string(capture.name($0.name)), "ms": number(capture.milliseconds(from: $0.start, to: $0.end))]
      })
      out["redraws"] = .array(capture.redraws.filter { $0.time >= f.start && $0.time <= f.end }.prefix(50).map {
        ["element": .number(Double($0.element)), "type": .string(capture.name($0.type)), "cause": .string(capture.name($0.cause)),
         "kind": .string($0.flags.contains(.layout) ? "layout" : "render")]
      })
      return .object(out)
    }
  }

  static func spikes(count: Int) throws -> AutomationValue {
    guard (1...50).contains(count) else { throw AutomationError.invalid("count must be 1...50.") }
    return session.withLock {
      let spikes = session.capture.spikes(session.frameRange, count: count)
      return ["spikes": .array(spikes.map { spike in
        ["frame": .number(Double(spike.frame)), "ms": number(spike.ms),
         "zones": .array(spike.zones.map { ["name": .string($0.name), "ms": number($0.ms), "medianMs": number($0.medianMs)] })]
      })]
    }
  }

  private static func causeKind(_ flags: ProfilerRedrawFlags) -> String {
    if flags.contains(.state) { return "state write" }
    if flags.contains(.animation) { return "animation" }
    if flags.contains(.fromChild) { return "from a child" }
    return flags.contains(.layout) ? "layout" : "render"
  }

  static func redraws(element: UInt64?) throws -> AutomationValue {
    session.withLock {
      let capture = session.capture
      let range = session.frameRange
      if let element {
        let trail = capture.redrawTrail(element: element, range)
        return ["element": .number(Double(element)), "count": .number(Double(trail.count)),
                "trail": .array(trail.prefix(100).map {
                  ["frame": $0.frame.map { .number(Double($0)) } ?? .null, "kind": .string($0.kind),
                   "cause": .string($0.cause.isEmpty ? "unknown" : $0.cause), "why": .string(causeKind($0.flags))]
                })]
      }
      let summary = capture.redrawSummary(range)
      return ["elements": .array(summary.prefix(30).map {
        ["element": .number(Double($0.element)), "type": .string($0.type), "count": .number(Double($0.count)),
         "layouts": .number(Double($0.layouts)), "renders": .number(Double($0.renders)), "lastCause": .string($0.lastCause)]
      }), "total": .number(Double(summary.count))]
    }
  }

  static func compare() throws -> AutomationValue {
    guard let model = session.compareModel() else {
      throw AutomationError("no_baseline", "No baseline is loaded. Open one with Compare ▸ Open Baseline…, or keep this capture as the baseline.")
    }
    return ["a": .string(model.aName), "b": .string(model.bName), "aStats": stats(model.a), "bStats": stats(model.b),
            "allocationsPerFrame": ["a": number(model.aAllocations), "b": number(model.bAllocations)],
            "rows": .array(model.rows.prefix(60).map {
              ["name": .string($0.name), "aMeanMs": number($0.aMeanMs), "bMeanMs": number($0.bMeanMs),
               "deltaPercent": number($0.deltaPercent), "aCount": .number(Double($0.aCount)), "bCount": .number(Double($0.bCount))]
            })]
  }

  /// A phase breakdown as JSON.
  static func phasesJSON(_ b: PhaseBreakdown) -> AutomationValue {
    ["threads": .array(b.threads.map { .string($0) }), "frames": .number(Double(b.frames)),
     "running": .number(Double(b.running)), "waiting": .number(Double(b.waiting)), "intervalMs": number(b.intervalMs),
     "allocationARCShare": number(b.allocationARCShare),
     "rows": .array(b.rows.map {
       ["phase": .string($0.phase.rawValue), "samples": .number(Double($0.samples)), "share": number($0.share), "msPerFrame": number($0.msPerFrame)]
     }),
     "unmatched": .array(b.unmatched.map { ["symbol": .string($0.symbol), "samples": .number(Double($0.samples))] })]
  }

  /// The capture's (or the baseline's) breakdown, every symbol resolved first: `atos` runs off
  /// the session's lock, on addresses copied under it.
  static func phases(frames: Range<Int>?, baseline: Bool) throws -> AutomationValue {
    if baseline {
      guard let capture = session.withLock({ session.baseline }) else {
        throw AutomationError("no_baseline", "No baseline is loaded. Open one with Compare ▸ Open Baseline…, or keep this capture as the baseline.")
      }
      let symbols: SymbolResolving
      if capture.images.isEmpty {
        symbols = SyntheticCapture.symbols
      } else {
        let symbolicator = Symbolicator(images: capture.images, process: capture.sessions.last?.pid)
        symbolicator.prefetch(capture.frameThreadAddresses)
        symbols = symbolicator
      }
      return phasesJSON(capture.phaseBreakdown(nil, symbols: symbols))
    }
    let symbols = session.symbols
    if let symbolicator = symbols as? Symbolicator {
      symbolicator.prefetch(session.withLock { session.capture.frameThreadAddresses })
    }
    return phasesJSON(session.withLock { session.capture.phaseBreakdown(frames, symbols: symbols) })
  }

  static func select(frame: Int?, zone: String?, tab: String?) throws -> AutomationValue {
    if let frame {
      let count = session.withLock { session.capture.frames.count }
      guard (0..<count).contains(frame) else { throw AutomationError.invalid("frame must be 0..<\(count).") }
      session.selectFrame(frame)
    }
    if let zone {
      guard session.selectZone(named: zone, in: nil) else {
        throw AutomationError("not_found", "No zone named \(zone) in \(frame.map { "frame \($0)" } ?? "the selected frame").")
      }
    }
    if let tab {
      guard let value = BottomTab(rawValue: tab) else {
        throw AutomationError.invalid("tab must be one of \(BottomTab.allCases.map(\.rawValue).joined(separator: ", ")).")
      }
      session.setTab(value)
    }
    return session.withLock {
      var out: [String: AutomationValue] = ["tab": .string(session.bottomTab.rawValue)]
      if let frame = session.selectedFrame { out["selectedFrame"] = .number(Double(frame)) }
      if let name = session.selectedZoneName { out["selectedZone"] = .string(name) }
      return .object(out)
    }
  }
}
