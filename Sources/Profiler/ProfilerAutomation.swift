import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib
import ProfilerModel
import ProfilerRuntime

/// The `profiler.*` commands: each one calls the session method the window's own controls call.
/// Their results read the session after the windows have taken in the change.
enum ProfilerAutomation {
  private static var session: ProfilerSession { .shared }

  static func invalid(_ message: String) -> AutomationError {
    AutomationError("invalid_argument", message)
  }

  private static func int(_ a: AutomationValue, _ key: String) -> Int? {
    a[key].number.map { Int($0) }
  }

  private static func url(_ a: AutomationValue, _ key: String = "path") throws -> URL {
    guard let path = a[key].string, path.hasPrefix("/") else { throw invalid("\(key) must be an absolute path.") }
    return URL(fileURLWithPath: path)
  }

  private static func target(_ a: AutomationValue) throws -> ProfilerTarget {
    let targets = session.targets()
    if let pid = int(a, "pid") {
      guard let found = targets.first(where: { Int($0.pid) == pid }) else { throw AutomationError("not_found", "No profiling build with pid \(pid) is running.") }
      return found
    }
    if let app = a["app"].string {
      guard let found = targets.first(where: { $0.app == app }) else { throw AutomationError("not_found", "No profiling build of \(app) is running.") }
      return found
    }
    throw invalid("attach needs a pid or an app.")
  }

  private static func targetJSON(_ t: ProfilerTarget) -> AutomationValue {
    ["app": .string(t.app), "pid": .number(Double(t.pid)), "configuration": .string(t.configuration), "socket": .string(t.socket)]
  }

  /// (The host adds `frames`, `time` and `idle` to every result, so the capture's frame count is `frameCount`.)
  static func inspect() -> AutomationValue {
    session.withLock {
      let s = session
      var out: [String: AutomationValue] = [
        "status": .string(s.status.name), "statusText": .string(s.status.text), "captureName": .string(s.captureName),
        "frameCount": .number(Double(s.capture.frames.count)),
        "drawn": .number(Double(s.capture.frames.filter(\.drawn).count)),
        "sessions": .number(Double(s.capture.sessions.count)), "threads": .number(Double(s.capture.threads.count)),
        "follow": .bool(s.follow), "tab": .string(s.bottomTab.rawValue),
        "visible": ["start": .number(s.visibleStart), "end": .number(s.visibleEnd)],
        "revision": .number(Double(s.revision)), "dropped": .number(Double(s.capture.dropped)),
        "attachSheet": .bool(s.attachSheetOpen), "flameSource": .string(s.flameSource.rawValue),
        "redrawMetric": .string(s.redrawMetric.rawValue),
        "statsView": .string(s.statsView.rawValue), "compareBy": .string(s.compareBy.rawValue),
      ]
      if let focus = s.flameFocus { out["flameFocus"] = .array(focus.map { .string($0) }) }
      if let element = s.selectedElement { out["selectedElement"] = .number(Double(element)) }
      if let t = s.target { out["target"] = ["app": .string(t.app), "pid": .number(Double(t.pid))] }
      if let url = s.captureURL { out["captureURL"] = .string(url.path) }
      if let frame = s.selectedFrame { out["selectedFrame"] = .number(Double(frame)) }
      if let r = s.frameRange { out["range"] = ["from": .number(Double(r.lowerBound)), "to": .number(Double(r.upperBound - 1))] }
      if let z = s.selectedZone, let thread = s.capture.thread(id: z.thread), z.index < thread.zones.count {
        out["selectedZone"] = ["thread": .number(Double(z.thread)), "index": .number(Double(z.index)), "name": .string(s.capture.name(thread.zones.name[z.index]))]
      }
      if let name = s.baselineName { out["baseline"] = .string(name) }
      if let notice = s.notice { out["notice"] = .string(notice) }
      out["header"] = headerJSON()
      out["panels"] = panelsJSON()
      out["tabGroups"] = tabGroupsJSON()
      return .object(out)
    }
  }

  /// What the header shows: the state and any notice, and its numbers (the last second's while
  /// recording, else the capture's or the selected range's; null with no frames).
  private static func headerJSON() -> AutomationValue {
    let s = session
    var out: [String: AutomationValue] = [
      "state": .string(s.status.name), "notice": s.notice.map { .string($0) } ?? .null,
      "follow": .bool(s.follow), "followEnabled": .bool(s.isRecording), "detailsOpen": .bool(s.statusDetailsOpen),
    ]
    if let h = s.headerStats() {
      out["summaryOf"] = .string(h.source.rawValue)
      out["live"] = [
        "meanMs": .number(h.meanMs), "p95Ms": .number(h.p95Ms), "fps": .number(Double(h.fps)), "frames": .number(Double(h.frames)),
        "total": .number(Double(h.total)), "notDrawn": .number(Double(h.notDrawn)), "elapsedSeconds": .number(s.elapsedSeconds),
        "bytes": .number(Double(h.bytes)), "dropped": .number(Double(h.dropped)), "sparkPoints": .number(Double(h.spark.count)),
        "text": .string(h.meanText + h.restText(short: false)), "second": .string(h.secondText + h.droppedText),
      ]
    } else {
      out["summaryOf"] = .null
      out["live"] = .null
    }
    return .object(out)
  }

  /// The details popover's fields.
  static func statusDetailsJSON() -> AutomationValue {
    let d = session.statusDetails()
    return [
      "state": .string(d.state), "elapsed": d.elapsed.map { .string($0) } ?? .null, "notice": d.notice.map { .string($0) } ?? .null,
      "open": .bool(session.statusDetailsOpen),
      "sections": .array(d.sections.map { section in
        ["title": .string(section.title), "rows": .array(section.rows.map { row in
          ["title": .string(row.title), "value": .string(row.value), "warns": .bool(row.warns)]
        })]
      }),
    ]
  }

  /// The tabs' share of the window's height and the inspector's of its width; null once the
  /// panels are moved out of the default arrangement.
  private static func panelsJSON() -> AutomationValue {
    guard let sizes = ProfilerDock.panelSizes else { return .null }
    return ["details": .number(Double(sizes.details)), "inspector": .number(Double(sizes.inspector))]
  }

  /// Each dock group holding a tab: its host ("main", or a window of its own), its tabs in order
  /// and the one in front.
  private static func tabGroupsJSON() -> AutomationValue {
    let layout = ProfilerDock.space.layout
    var groups: [(id: String, value: AutomationValue)] = []
    for tab in BottomTab.allCases {
      guard let panel = ProfilerDock.panel(tab, in: layout), let group = layout.tabs(holding: panel),
            !groups.contains(where: { $0.id == group.id }) else { continue }
      let tabs = group.panels.compactMap { layout.panels[$0].map(\.kind) }
      groups.append((group.id, [
        "host": .string(layout.host(containing: panel)?.id ?? ""),
        "tabs": .array(tabs.map { .string($0) }),
        "front": .string(group.shown.flatMap { layout.panels[$0]?.kind } ?? ""),
      ]))
    }
    return .array(groups.map(\.value))
  }

  /// The tab a command names in `key`.
  private static func tab(_ a: AutomationValue, _ key: String = "tab") throws -> BottomTab {
    guard let name = a[key].string, let tab = BottomTab(rawValue: name) else {
      throw invalid("\(key) must be one of \(BottomTab.allCases.map(\.rawValue).joined(separator: ", ")).")
    }
    return tab
  }

  private static func statsJSON(_ s: FrameStats) -> AutomationValue {
    [
      "count": .number(Double(s.frames)), "drawn": .number(Double(s.drawn)), "meanMs": .number(s.meanMs), "p50Ms": .number(s.p50Ms),
      "p95Ms": .number(s.p95Ms), "maxMs": .number(s.maxMs), "slow": .number(Double(s.slow)), "wakes": .number(Double(s.wakes)),
    ]
  }

  private static func flameSource(_ a: AutomationValue) throws -> FlameSource? {
    guard let name = a["source"].string else { return nil }
    guard let source = FlameSource(rawValue: name) else { throw invalid("source must be zones or samples.") }
    return source
  }

  /// `from`/`to` (inclusive frame indices) as a range; nil when neither is given.
  private static func range(_ a: AutomationValue) throws -> Range<Int>? {
    let from = int(a, "from"), to = int(a, "to")
    guard from != nil || to != nil else { return nil }
    let count = session.capture.frames.count
    let lo = from ?? 0
    let hi = (to ?? count - 1) + 1
    guard lo >= 0, hi > lo, hi <= count else { throw invalid("from and to must be frames of the capture (0...\(count - 1)).") }
    return lo..<hi
  }

  @MainActor static var commands: [String: AutomationHost.Command] {
    var c: [String: AutomationHost.Command] = [:]
    c["profiler.inspect"] = { _ in inspect() }
    c["profiler.panels"] = { a in
      let range = ProfilerDock.sizes
      func share(_ key: String) throws -> Float? {
        guard let value = a[key].number else { return nil }
        guard range.contains(Float(value)) else { throw invalid("\(key) must be between \(range.lowerBound) and \(range.upperBound).") }
        return Float(value)
      }
      let details = try share("details"), inspector = try share("inspector")
      guard details != nil || inspector != nil else { throw invalid("Give details, inspector or both.") }
      guard ProfilerDock.setPanelSizes(details: details, inspector: inspector) else {
        throw AutomationError("layout_changed", "The panels were moved out of the default arrangement; profiler.resetLayout puts them back.")
      }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.moveTab"] = { a in
      let moved = try tab(a)
      let layout = ProfilerDock.space.layout
      guard let panel = ProfilerDock.panel(moved, in: layout) else { throw invalid("No panel shows \(moved.rawValue).") }
      let target: DockTarget
      if a["window"].bool == true {
        target = .newHost("\(ProfilerDock.host)-\(moved.rawValue)-\(DockLayout.newID())")
      } else {
        guard let name = a["to"].string else { throw invalid("Give to (a tab, timeline or inspector) or window: true.") }
        let kind = BottomTab(rawValue: name)?.rawValue ?? (["timeline", "inspector"].contains(name) ? name : nil)
        guard let kind, let other = layout.panels.first(where: { $0.value.kind == kind })?.key,
              let group = layout.tabs(holding: other) else {
          throw invalid("to must be a tab (\(BottomTab.allCases.map(\.rawValue).joined(separator: ", "))), timeline or inspector.")
        }
        let zoneName = a["zone"].string ?? "center"
        guard let zone = DockZone(rawValue: zoneName) else { throw invalid("zone must be center, left, right, top or bottom.") }
        guard other != panel || zone != .center else { throw invalid("A tab cannot be moved into its own group's middle.") }
        target = .node(group.id, zone)
      }
      guard ProfilerDock.space.move(.panel(panel), to: target) != nil else {
        throw AutomationError("move_refused", "The dock refused that move.")
      }
      session.setTab(moved)
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.resetLayout"] = { _ in
      ProfilerDock.space.resetLayout()
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.list"] = { _ in ["targets": .array(session.targets().map(targetJSON))] }
    c["profiler.attach"] = { a in
      let target = try target(a)
      do { try session.attach(target) } catch { throw AutomationError("attach_failed", "\(error)") }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.detach"] = { _ in
      session.detach()
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.launch"] = { a in
      guard let app = a["app"].string, Launcher.apps.contains(app) else { throw invalid("app must be one of \(Launcher.apps.joined(separator: ", ")).") }
      let configuration = a["configuration"].string ?? "debug"
      guard ["debug", "release"].contains(configuration) else { throw invalid("configuration must be debug or release.") }
      session.launch(app: app, configuration: configuration, sampler: a["sampler"].bool ?? true)
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.record"] = { a in
      do { try session.record(sampler: a["sampler"].bool ?? true, allocations: a["allocations"].bool ?? true) } catch {
        throw AutomationError("record_failed", "\(error)")
      }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.stop"] = { _ in
      do { try session.stop() } catch { throw AutomationError("stop_failed", "\(error)") }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.statusDetails"] = { a in
      if let open = a["open"].bool {
        guard !open || !session.capture.frames.isEmpty else { throw AutomationError("no_frames", "The details need a capture with frames.") }
        session.setStatusDetailsOpen(open)
        await AutomationHost.settle()
      }
      return statusDetailsJSON()
    }
    c["profiler.follow"] = { a in
      guard let on = a["on"].bool else { throw invalid("on must be true or false.") }
      session.setFollow(on)
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.open"] = { a in
      do { try session.open(try url(a)) } catch let error as AutomationError { throw error } catch {
        throw AutomationError("open_failed", "\(error)")
      }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.save"] = { a in
      do { try session.save(to: try url(a)) } catch let error as AutomationError { throw error } catch {
        throw AutomationError("save_failed", "\(error)")
      }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.openBaseline"] = { a in
      do { try session.openBaseline(try url(a)) } catch let error as AutomationError { throw error } catch {
        throw AutomationError("open_failed", "\(error)")
      }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.synthetic"] = { a in
      let frames = int(a, "frames") ?? 240
      guard (1...20000).contains(frames) else { throw invalid("frames must be 1...20000.") }
      let seed = UInt64(a["seed"].number ?? 1)
      if a["baseline"].bool == true {
        session.setBaseline(SyntheticCapture.make(frames: frames, seed: seed), name: "Synthetic baseline")
      } else {
        session.loadSynthetic(frames: frames, seed: seed)
      }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.selectFrames"] = { a in
      let count = session.capture.frames.count
      if let frame = int(a, "frame") {
        guard (0..<count).contains(frame) else { throw invalid("frame must be 0..<\(count).") }
        session.selectFrame(frame)
      } else if a["from"] != .null || a["to"] != .null {
        session.selectRange(try range(a))
      } else {
        session.selectRange(nil)
        session.selectFrame(nil)
      }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.selectZone"] = { a in
      guard let name = a["name"].string else { throw invalid("name is required.") }
      let frame = int(a, "frame")
      guard session.selectZone(named: name, in: frame) else {
        throw AutomationError("not_found", "No zone named \(name) in \(frame.map { "frame \($0)" } ?? "the selected frame").")
      }
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.timeline"] = { a in
      guard let start = a["start"].number, let end = a["end"].number, end > start else { throw invalid("start and end are milliseconds with end > start.") }
      session.setTimeline(start: start, end: end)
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.tab"] = { a in
      session.setTab(try tab(a))
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.frames"] = { a in statsJSON(session.capture.frameStats(try range(a))) }
    c["profiler.zones"] = { a in
      let top = int(a, "top") ?? 20
      let stats = session.capture.zoneStats(try range(a)).prefix(max(top, 0))
      return ["zones": .array(stats.map {
        ["name": .string($0.name), "count": .number(Double($0.count)), "totalMs": .number($0.totalMs), "selfMs": .number($0.selfMs),
         "meanMs": .number($0.meanMs), "p95Ms": .number($0.p95Ms), "maxMs": .number($0.maxMs)]
      })]
    }
    c["profiler.spikes"] = { a in
      let count = int(a, "count") ?? 5
      guard (1...100).contains(count) else { throw invalid("count must be 1...100.") }
      let spikes = session.capture.spikes(count: count)
      return ["spikes": .array(spikes.map { spike in
        ["frame": .number(Double(spike.frame)), "ms": .number(spike.ms),
         "zones": .array(spike.zones.map { ["name": .string($0.name), "ms": .number($0.ms), "medianMs": .number($0.medianMs)] })]
      })]
    }
    c["profiler.flame"] = { a in
      let source = try flameSource(a) ?? session.flameSource
      // Samples are named from what is resolved so far (never waiting for atos); the rest is
      // resolved in the background, and `symbolicating` says whether that is still going.
      if source == .samples { session.prefetchSymbols() }
      let rows = session.withLock {
        source == .samples ? session.capture.sampleFlameRows(session.frameRange, symbols: session.displaySymbols) : session.capture.flameRows(session.frameRange)
      }
      // The widest rows first, at most `limit` (default 200): a deep sampled graph has thousands.
      let limit = max(1, a["limit"].number.map { Int($0) } ?? 200)
      let shown = rows.count <= limit ? rows : Array(rows.enumerated().sorted {
        ($0.element.x1 - $0.element.x0, -$0.offset) > ($1.element.x1 - $1.element.x0, -$1.offset)
      }.prefix(limit).sorted { $0.offset < $1.offset }.map(\.element))
      return ["source": .string(source.rawValue), "symbolicating": .bool(session.symbolsPending),
              "total": .number(Double(rows.count)), "rows": .array(shown.map {
        ["depth": .number(Double($0.depth)), "name": .string($0.name), "x0": .number($0.x0), "x1": .number($0.x1),
         "totalMs": .number($0.totalMs), "selfMs": .number($0.selfMs)]
      })]
    }
    c["profiler.flameSource"] = { a in
      guard let source = try flameSource(a) else { throw invalid("source must be zones or samples.") }
      session.setFlameSource(source)
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.flameFocus"] = { a in
      var path: [String]?
      if a["path"] != .null {
        guard let items = a["path"].array, items.allSatisfy({ $0.string != nil }) else {
          throw invalid("path must be an array of zone names (empty resets).")
        }
        path = items.compactMap(\.string)
      }
      session.setFlameFocus(path)
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.redraws"] = { a in
      try ProfilerQueries.redraws(element: a["element"].number.map { UInt64($0) })
    }
    c["profiler.selectElement"] = { a in
      guard let element = a["element"].number, element >= 0 else { throw invalid("element must be an element id from profiler.redraws.") }
      session.selectElement(UInt64(element))
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.compare"] = { a in
      guard let by = a["by"].string else { return try ProfilerQueries.compare() }
      guard let value = CompareBy(rawValue: by) else { throw invalid("by must be zones or phases.") }
      guard value == .phases else { return try ProfilerQueries.compare() }
      guard session.withLock({ session.baseline }) != nil else {
        throw AutomationError("no_baseline", "No baseline is loaded. Open one with Compare ▸ Open Baseline…, or keep this capture as the baseline.")
      }
      // Resolved in full first, as `profiler.phases` does, so the rows name no hex addresses.
      _ = try ProfilerQueries.phases(frames: nil, baseline: true)
      _ = try ProfilerQueries.phases(frames: session.withLock { session.frameRange }, baseline: false)
      return ["rows": .array(session.comparePhaseRows().map {
        ["phase": .string($0.zone), "aMsPerFrame": .number($0.a), "bMsPerFrame": .number($0.b), "deltaPercent": .number($0.delta)]
      })]
    }
    c["profiler.phases"] = { a in
      try ProfilerQueries.phases(frames: try range(a) ?? session.withLock { session.frameRange }, baseline: a["baseline"].bool ?? false)
    }
    c["profiler.statsView"] = { a in
      guard let value = a["view"].string.flatMap(StatsView.init(rawValue:)) else { throw invalid("view must be zones or phases.") }
      session.setStatsView(value)
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.compareBy"] = { a in
      guard let value = a["by"].string.flatMap(CompareBy.init(rawValue:)) else { throw invalid("by must be zones or phases.") }
      session.setCompareBy(value)
      await AutomationHost.settle()
      return inspect()
    }
    c["profiler.useAsBaseline"] = { _ in
      do { try session.useCaptureAsBaseline() } catch { throw AutomationError("baseline_failed", "\(error)") }
      await AutomationHost.settle()
      return inspect()
    }
    c["state.save"] = { _ in
      session.withLock {
        var out: [String: AutomationValue] = ["tab": .string(session.bottomTab.rawValue), "follow": .bool(session.follow),
                                              "statsView": .string(session.statsView.rawValue), "compareBy": .string(session.compareBy.rawValue)]
        if let url = session.captureURL { out["captureURL"] = .string(url.path) }
        if let frame = session.selectedFrame { out["selectedFrame"] = .number(Double(frame)) }
        if let r = session.frameRange { out["range"] = ["from": .number(Double(r.lowerBound)), "to": .number(Double(r.upperBound - 1))] }
        return .object(out)
      }
    }
    c["state.restore"] = { a in
      if let path = a["captureURL"].string, FileManager.default.fileExists(atPath: path) {
        try? session.open(URL(fileURLWithPath: path))
      }
      let count = session.capture.frames.count
      if let frame = int(a, "selectedFrame"), (0..<count).contains(frame) { session.selectFrame(frame) }
      if a["range"] != .null, let from = int(a["range"], "from"), let to = int(a["range"], "to"), from >= 0, to >= from, to < count {
        session.selectRange(from..<(to + 1))
      }
      if let name = a["tab"].string, let tab = BottomTab(rawValue: name) { session.setTab(tab) }
      if let follow = a["follow"].bool { session.setFollow(follow) }
      if let view = a["statsView"].string.flatMap(StatsView.init(rawValue:)) { session.setStatsView(view) }
      if let by = a["compareBy"].string.flatMap(CompareBy.init(rawValue:)) { session.setCompareBy(by) }
      await AutomationHost.settle()
      return inspect()
    }
    return c
  }
}
