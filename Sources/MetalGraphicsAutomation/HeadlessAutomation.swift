import AppKit
import MetalGraphicsLib
import MetalGraphicsAutomationProtocol
import simd

/// Deterministic automation session backed by the application's actual retained scenes.
@MainActor public final class HeadlessAutomation {
  public let app: HeadlessApp
  private var revision = 0
  private var closed = false

  public init(app: HeadlessApp) { self.app = app }

  private func window(_ request: AutomationValue) throws -> HeadlessWindow {
    let windows = app.windows.filter(\.isOpen)
    if let id = request["window"].string {
      if let exact = windows.first(where: { $0.scene.id.uuidString == id }) { return exact }
      let matching = windows.filter { $0.sceneID == id }
      if matching.count == 1 { return matching[0] }
      if matching.count > 1 { throw AutomationError("ambiguous_window", "Several windows share this scene. Use the window UUID.") }
      throw AutomationError("window_not_found", "Window is closed or does not exist.")
    }
    guard windows.count == 1 else { throw AutomationError("window_required", "Choose a window ID from windows.") }
    return windows[0]
  }

  private func inspector(_ window: HeadlessWindow) -> AutomationInspector {
    AutomationInspectors.inspector(window.scene.id.uuidString)
  }

  private func metadata(_ result: AutomationValue) -> AutomationValue {
    var result = result.object ?? ["result": result]
    result["automationRevision"] = .number(Double(revision))
    if result["revision"] == nil { result["revision"] = .number(Double(revision)) }
    result["time"] = .number(app.now)
    result["frames"] = .number(Double(app.frames))
    result["idle"] = .bool(app.isIdle)
    if result["completion"] == nil { result["completion"] = "input" }
    return .object(result)
  }

  public func execute(_ request: AutomationValue) async throws -> AutomationValue {
    guard !closed else { throw AutomationError("session_closed", "This automation session is closed.") }
    guard let op = request["op"].string else { throw AutomationError("invalid_argument", "op is required.") }
    switch op {
    case "window":
      switch request["action"].string {
      case "open":
        guard let scene = request["scene"].string, app.scenes.contains(where: { $0.id == scene }) else { throw AutomationError("scene_not_found", "Choose a declared scene ID.") }
        let opened = app.open(id: scene)
        app.settle(maxFrames: 120); revision += 1
        return metadata(["window": .string(opened.scene.id.uuidString)])
      case "resize":
        let size = request["size"].array
        let width = try Self.integer(size?.first ?? request["width"], default: 900, range: 1...8192)
        let height = try Self.integer(size?.count == 2 ? size![1] : request["height"], default: 600, range: 1...8192)
        guard Double(width * height) * Double(app.pixelsPerPoint * app.pixelsPerPoint) <= 16_777_216 else { throw AutomationError("invalid_argument", "The headless target must not exceed 16 million pixels.") }
        let target = try window(request)
        target.resize(to: float2(Float(width), Float(height)))
      case "close": try window(request).close()
      case "activate": app.makeKey(try window(request))
      default: throw AutomationError("unsupported_action", "Window action must be open, resize, close, or activate.")
      }
      revision += 1
      app.settle(maxFrames: 120)
      return metadata(["completed": true])
    case "windows":
      return metadata(["windows": .array(app.windows.map { window in
        ["id": .string(window.scene.id.uuidString), "scene": .string(window.sceneID), "title": .string(window.title), "size": [.number(Double(window.size.x)), .number(Double(window.size.y))], "width": .number(Double(window.size.x)), "height": .number(Double(window.size.y)), "visible": .bool(window.isVisible), "key": .bool(window.isKey)]
      })])
    case "step":
      if request["settle"].bool == true {
        let maximum = try Self.integer(request["maxFrames"], default: 120, range: 1...600)
        let settled = app.settle(maxFrames: maximum) != nil
        revision += 1
        return metadata(["settled": .bool(settled)])
      }
      let frames = try Self.integer(request["frames"], default: 1, range: 1...600)
      let dt = request["dt"].number ?? 1.0 / 60
      guard dt.isFinite, dt >= 0, dt <= 60 else { throw AutomationError("invalid_argument", "dt must be between 0 and 60 seconds.") }
      app.step(frames: frames, dt)
      revision += 1
      return metadata(["stepped": .number(Double(frames))])
    case "batch":
      guard let steps = request["actions"].array ?? request["steps"].array, steps.count <= 200 else { throw AutomationError("invalid_argument", "batch requires at most 200 actions.") }
      var results: [AutomationValue] = []
      for (index, step) in steps.enumerated() {
        var fields = step.object ?? [:]
        guard step["op"].string != "batch" else { throw AutomationError("invalid_argument", "Nested batches are unsupported.") }
        if fields["window"] == nil { fields["window"] = request["window"] }
        do { results.append(try await execute(.object(fields))) }
        catch {
          let failure = (error as? AutomationError) ?? AutomationError("operation_failed", error.localizedDescription)
          return metadata(["completed": false, "failedIndex": .number(Double(index)), "results": .array(results), "error": failure.value])
        }
      }
      return metadata(["completed": true, "results": .array(results)])
    case "close" where request["window"] == .null:
      app.close(); closed = true; revision += 1
      return metadata(["closed": true])
    case "command":
      throw AutomationError("unsupported_command", "Native AppKit commands are unavailable in headless mode. Register an application command.")
    case "audit":
      let targets = request["window"] == .null ? app.windows.filter(\.isOpen) : [try window(request)]
      var results: [AutomationValue] = []
      for window in targets {
        let inspector = inspector(window)
        var result = window.perform { inspector.audit(AutomationTree(window.renderer), size: window.size, request: request) }.object!
        result["window"] = .string(window.scene.id.uuidString)
        result["scene"] = .string(window.sceneID)
        results.append(.object(result))
      }
      return metadata(Self.mergeAudits(results))
    case "perf":
      // With a duration, the app is left alone for that long of its own time: an app with
      // nothing to do draws no frames in it.
      let duration = request["duration"].number ?? 0
      guard duration.isFinite, duration >= 0, duration <= 60 else { throw AutomationError("invalid_argument", "duration must be between 0 and 60 seconds.") }
      if duration > 0 {
        for window in app.windows where window.isOpen { _ = window.automationStats?.take() }
        app.step(frames: max(1, Int((duration * 60).rounded())), 1.0 / 60)
      }
      let windows: [AutomationValue] = app.windows.filter(\.isOpen).map { window in
        var item = Self.statsValue(window.automationStats?.take())
        item["id"] = .string(window.scene.id.uuidString)
        item["scene"] = .string(window.sceneID)
        return .object(item)
      }
      return metadata(["windows": .array(windows), "idle": .bool(app.isIdle), "seconds": .number(duration)])
    case "native":
      // The session's menu bar and the native panels its menus open, as in a live session.
      let result = try NativeAutomation.execute(request)
      revision += 1
      return metadata(result)
    case "inspect", "assert", "capture", "act", "close":
      let window = try window(request)
      if op == "act", let shortcut = try await menuShortcut(request, window: window) { return shortcut }
      let inspector = inspector(window)
      if op == "inspect" {
        return metadata(window.perform { inspector.inspect(AutomationTree(window.renderer), size: window.size, query: request) })
      }
      if op == "assert" {
        return try metadata(window.perform { try inspector.assertMatches(request, AutomationTree(window.renderer), size: window.size) })
      }
      if op == "capture" {
        var image = window.snapshot()
        if request["element"] != .null || request["label"] != .null {
          let rect = try window.perform { () throws -> HeadlessRect in
            try inspector.bounds(request, AutomationTree(window.renderer), size: window.size, hit: false)
          }
          let scale = CGFloat(app.pixelsPerPoint)
          let margin = request["margin"].number ?? 0
          guard margin.isFinite, margin >= 0, margin <= 8192 else { throw AutomationError("invalid_argument", "Crop margin must be between 0 and 8192 points.") }
          let crop = CGRect(x: (CGFloat(rect.origin.x) - margin) * scale, y: (CGFloat(rect.origin.y) - margin) * scale, width: (CGFloat(rect.size.x) + 2 * margin) * scale, height: (CGFloat(rect.size.y) + 2 * margin) * scale).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
          guard !crop.isEmpty, let cropped = image.cropping(to: crop) else { throw AutomationError("no_geometry", "Element lies outside the image.") }
          image = cropped
        }
        var result = try AutomationInspector.png(image).object!
        result["completion"] = "gpu"
        return metadata(.object(result))
      }
      let heldInput = ["mouseDown", "keyDown", "pointer"].contains(request["action"].string ?? "")
      let maximum = try Self.integer(request["settleFrames"], default: heldInput ? 0 : 120, range: 0...600)
      var report: [String: AutomationValue] = [:]
      if op == "close" { window.close() }
      else {
        report = try app.withDeferredRendering { try act(request, window: window, inspector: inspector) }
      }
      revision += 1
      let settled = app.settle(maxFrames: maximum) != nil
      if op == "act", request["wait"].string == "gpu", window.isOpen { window.completeRendering() }
      let result: [String: AutomationValue] = ["completed": true, "settled": .bool(settled), "completion": request["wait"].string == "gpu" ? "gpu" : "input"]
      return metadata(.object(result.merging(report) { $1 }))
    default: throw AutomationError("unsupported_operation", "Unknown operation \(op).")
    }
  }

  /// A ⌘ or ⌃ key runs the enabled menu item with that shortcut, as in a live session, and the
  /// window never sees the key. The request waits until the item's handler returns, or until it
  /// opens a modal (a Save panel), which `native dialogs` then answers; then the windows settle.
  private func menuShortcut(_ request: AutomationValue, window: HeadlessWindow) async throws -> AutomationValue? {
    guard let (item, path) = try NativeAutomation.shortcut(for: request) else { return nil }
    app.makeKey(window)
    let run = NativeAutomation.invoke(item)
    let deadline = Date().addingTimeInterval(5)
    while !run.finished, NSApp.modalWindow == nil, Date() < deadline {
      try await Task.sleep(nanoseconds: 2_000_000)
    }
    revision += 1
    let settled = app.settle(maxFrames: 120) != nil
    return metadata([
      "menu": .array(path.map(AutomationValue.string)), "completed": .bool(run.finished),
      "modal": .bool(NSApp.modalWindow != nil), "settled": .bool(settled),
    ])
  }

  /// Every open window's labelled elements, for an action's `changes`.
  func snapshots() -> AutomationWindowSnapshots {
    AutomationWindowSnapshots(windows: app.windows.filter(\.isOpen).map { window in
      let inspector = inspector(window)
      let snapshot = window.perform { inspector.snapshot(AutomationTree(window.renderer), size: window.size) }
      return .init(id: window.scene.id.uuidString, scene: window.sceneID, title: window.title, snapshot: snapshot)
    })
  }

  /// The open windows and the storage each would reopen with, for `state save`.
  func savedWindows() -> [AutomationValue] {
    app.windows.filter(\.isOpen).map { window in
      ["scene": .string(window.sceneID), "storage": .string(window.persisted),
       "size": [.number(Double(window.size.x)), .number(Double(window.size.y))]]
    }
  }

  /// Closes every window and opens those a saved state lists, with their storage.
  func reopen(_ windows: [(sceneID: String, storage: String)]) {
    for window in app.windows.reversed() where window.isOpen { window.close() }
    AutomationInspectors.keep([])
    app.launch(restoring: windows)
    app.settle(maxFrames: 120)
    revision += 1
  }

  /// One frame of the fake clock, between the polls of a `wait`.
  func advance() {
    app.step()
    revision += 1
  }

  nonisolated static func statsValue(_ report: AutomationFrameStats.Report?) -> [String: AutomationValue] {
    guard let report else { return ["frames": 0, "drawn": 0] }
    // The mean and max are of the steady frames; the first after idle are `wakes`.
    let steady = report.frames - report.wakes
    func ms(_ value: Double) -> AutomationValue { .number((value * 1000).rounded() / 1000) }
    var value: [String: AutomationValue] = [
      "frames": .number(Double(report.frames)), "drawn": .number(Double(report.drawn)),
      "meanMilliseconds": ms(steady == 0 ? 0 : report.totalMilliseconds / Double(steady)),
      "maxMilliseconds": ms(report.maxMilliseconds), "slow": .number(Double(report.slow))]
    if report.wakes > 0 {
      value["wakes"] = .number(Double(report.wakes))
      value["wakeMaxMilliseconds"] = ms(report.wakeMaxMilliseconds)
    }
    return value
  }

  /// One audit's issues from several windows', each issue saying whose it is.
  nonisolated static func mergeAudits(_ results: [AutomationValue]) -> AutomationValue {
    if results.count == 1 { return results[0] }
    var issues: [AutomationValue] = [], counts: [String: Double] = [:], total = 0.0, truncated = false
    for result in results {
      for issue in result["issues"].array ?? [] {
        var object = issue.object ?? [:]
        object["window"] = result["window"]
        issues.append(.object(object))
      }
      for (kind, count) in result["counts"].object ?? [:] { counts[kind, default: 0] += count.number ?? 0 }
      total += result["total"].number ?? 0
      truncated = truncated || result["truncated"].bool == true
    }
    return ["issues": .array(issues), "counts": .object(counts.mapValues(AutomationValue.number)), "total": .number(total), "truncated": .bool(truncated)]
  }

  func completeCommand(_ value: AutomationValue) -> AutomationValue {
    revision += 1
    app.settle(maxFrames: 120)
    return metadata(value)
  }

  nonisolated static func integer(_ value: AutomationValue, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
    guard value != .null else { return fallback }
    guard let number = value.number, number.isFinite, number.rounded() == number,
          number >= Double(range.lowerBound), number <= Double(range.upperBound) else {
      throw AutomationError("invalid_argument", "Expected an integer in \(range).")
    }
    return Int(number)
  }

  /// What the result says of where it pressed, when that is not the target's middle (`AutomationReach`).
  private func act(_ request: AutomationValue, window: HeadlessWindow, inspector: AutomationInspector) throws -> [String: AutomationValue] {
    var report: [String: AutomationValue] = [:]
    let action = request["action"].string ?? ""
    if AutomationInspector.refusal(request) != nil {
      try window.perform { try inspector.checkRefused(request, AutomationTree(window.renderer), size: window.size) }
    }
    func target() throws -> float2 {
      if request["point"] != .null { return try AutomationInspector.point(request["point"]) }
      return try window.perform {
        try inspector.bounds(request, AutomationTree(window.renderer), size: window.size, hit: true).center
      }
    }
    // Where a press lands on the target, not on what covers it.
    func pressed() throws -> float2 {
      if request["point"] != .null { return try AutomationInspector.point(request["point"]) }
      let reach = try AutomationReach(request, inspector)
      while true {
        if let point = try window.perform({ try reach.next(AutomationTree(window.renderer), size: window.size) }) {
          report = reach.report
          return point
        }
        app.step()
      }
    }
    switch action {
    case "click", "drag", "mouseDown", "mouseUp", "pointer":
      let p = try ["click", "drag", "mouseDown"].contains(action) ? pressed() : target()
      let button = try AutomationInput.button(request["button"])
      let modifiers = try AutomationInspector.modifiers(request["modifiers"])
      let end = action == "drag" ? try AutomationInspector.point(request["to"]) : p
      let steps = try Self.integer(request["steps"], default: 8, range: 1...120)
      // A double or triple click: the presses after the first carry their count, as AppKit's do.
      let count = action == "click" ? try Self.integer(request["count"], default: 1, range: 1...3) : 1
      func frame(_ events: [InputEvent]) {
        events.forEach(window.send)
        app.step()
      }
      let inView = HeadlessRect(origin: .zero, size: window.size).contains(p)
      if action == "pointer" { frame([.pointer(p, inView: inView)]); break }
      if action != "mouseUp" {
        frame(AutomationInput.flags(modifiers) + [.pointer(p, inView: inView), .mouseDown(button, p, inView: inView, clickCount: 1)])
      }
      if action == "drag" {
        for step in 1...steps {
          let next = p + (end - p) * Float(step) / Float(steps)
          frame([.pointer(next, inView: HeadlessRect(origin: .zero, size: window.size).contains(next))])
        }
      }
      if action != "mouseDown" {
        frame([.mouseUp(button, end, inView: HeadlessRect(origin: .zero, size: window.size).contains(end))])
        for click in stride(from: 2, through: count, by: 1) {
          frame([.mouseDown(button, p, inView: inView, clickCount: click)])
          frame([.mouseUp(button, p, inView: inView)])
        }
        let releases = AutomationInput.flags(modifiers, releasing: true)
        if !releases.isEmpty { frame(releases) }
      }
    case "type":
      guard let text = request["text"].string, text.count <= 100_000 else { throw AutomationError("invalid_argument", "type requires text of at most 100000 characters.") }
      if request["element"] != .null || request["label"] != .null || request["point"] != .null { window.click(at: try pressed()) }
      window.type(text)
    case "key": window.press(try AutomationInspector.key(request["key"]), modifiers: try AutomationInspector.modifiers(request["modifiers"]))
    case "keyDown", "keyUp":
      let event = try AutomationInput.key(request)
      let flags = AutomationInput.flags(event.modifiers, releasing: action == "keyUp")
      if action == "keyDown" { flags.forEach(window.send) }
      window.send(action == "keyDown" ? .keyDown(event) : .keyUp(event))
      if action == "keyUp" { flags.forEach(window.send) }
      app.step()
    case "scroll":
      let delta = try AutomationInspector.point(request["delta"])
      // Held modifiers (⌘ to zoom a canvas) are down for the scroll and released after it.
      let modifiers = try AutomationInspector.modifiers(request["modifiers"])
      AutomationInput.flags(modifiers).forEach(window.send)
      window.scroll(by: delta, at: try target())
      AutomationInput.flags(modifiers, releasing: true).forEach(window.send)
    case "swipe", "pinch", "smartZoom":
      let events = try AutomationInput.gesture(request), p = try target()
      let modifiers = try AutomationInspector.modifiers(request["modifiers"])
      AutomationInput.flags(modifiers).forEach(window.send)
      window.move(to: p)
      for event in events {
        window.send(event)
        app.step()
      }
      AutomationInput.flags(modifiers, releasing: true).forEach(window.send)
    default: throw AutomationError("unsupported_action", "Unknown action \(action).")
    }
    return report
  }
}
