import AppKit
import Carbon.HIToolbox
import MetalGraphicsLib
import MetalGraphicsAutomationProtocol
import simd

/// Automation of the application's real retained windows. Trees and frames are touched only
/// in their owner's mailbox; AppKit windows and native panels stay on the main actor.
@MainActor public final class LiveAutomation {
  /// Key presses are typed on the windows' threads: the key layout is read here, on the main one.
  public init() { HeadlessWindow.prepareKeyLayout() }

  /// Whether every window has nothing left to draw. Unlike `perf`, it leaves the frame counts
  /// alone, so a `wait` for idle does not take the frames a later `perf` reports.
  func isIdle() async -> Bool {
    for handle in WindowRegistry.live {
      let busy = try? await onRenderer(handle) { renderer in .bool(renderer.hasWork) }
      if busy?.bool == true { return false }
    }
    return true
  }

  public func execute(_ request: AutomationValue) async throws -> AutomationValue {
    let request = try await resolvingScene(request)
    switch request["op"].string {
    case "windows": return try await windows()
    case "native": return try NativeAutomation.execute(request)
    case "batch":
      guard let requests = request["requests"].array ?? request["actions"].array, requests.count <= 256 else {
        throw AutomationError("invalid_request", "batch needs at most 256 requests")
      }
      var results: [AutomationValue] = []
      for (index, requestChild) in requests.enumerated() {
        var child = requestChild
        guard child["op"].string != "batch" else { throw AutomationError("invalid_request", "Nested batches are unsupported") }
        if var object = child.object {
          if object["window"] == nil { object["window"] = request["window"] }
          if object["op"] == nil { object["op"] = "act" }
          child = .object(object)
        }
        do { results.append(try await execute(child)) }
        catch {
          let error = (error as? AutomationError) ?? AutomationError("operation_failed", error.localizedDescription)
          return ["completed": false, "failedIndex": .number(Double(index)), "results": .array(results), "error": error.value]
        }
      }
      return ["completed": true, "results": .array(results)]
    case "window": return try windowAction(request)
    case "audit":
      let targets = request["window"] == .null ? WindowRegistry.live : [try selectWindow(request)]
      var results: [AutomationValue] = []
      for handle in targets {
        let id = handle.automationID
        let inspector = inspector(id)
        let result = try await onRenderer(handle) { renderer in
          guard renderer.automationFrame() else { throw AutomationError("window_not_ready", "Window has no drawable size yet") }
          var result = inspector.audit(AutomationTree(renderer), size: renderer.windowSize, request: request).object!
          result["window"] = .string(id)
          result["scene"] = .string(renderer.scene.sceneID)
          return .object(result)
        }
        results.append(result)
      }
      return HeadlessAutomation.mergeAudits(results)
    case "perf":
      // With a duration, the app is left alone for that long: a window with nothing to do
      // pauses its frames, and draws none in it.
      let duration = request["duration"].number ?? 0
      guard duration.isFinite, duration >= 0, duration <= 60 else { throw AutomationError("invalid_argument", "duration must be between 0 and 60 seconds") }
      if duration > 0 {
        for handle in WindowRegistry.live { _ = try? await onRenderer(handle) { renderer in _ = renderer.automationStats?.take(); return .null } }
        try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
      }
      var windows: [AutomationValue] = []
      var idle = true
      for handle in WindowRegistry.live {
        let id = handle.automationID
        guard let item = try? await onRenderer(handle, { renderer in
          var item = HeadlessAutomation.statsValue(renderer.automationStats?.take())
          item["id"] = .string(id)
          item["scene"] = .string(renderer.scene.sceneID)
          item["paused"] = .bool(renderer.isPaused)
          item["idle"] = .bool(!renderer.hasWork)
          return .object(item)
        }) else { continue }
        if item["idle"].bool == false { idle = false }
        windows.append(item)
      }
      return ["windows": .array(windows), "idle": .bool(idle), "seconds": .number(duration)]
    case "inspect", "assert", "capture", "act": break
    default: throw AutomationError("unsupported_operation", "Unknown live operation")
    }
    let handle = try selectWindow(request)
    if request["op"].string == "act" {
      try ensureUnblocked(handle)
      WindowRegistry.view(for: handle)?.window?.makeKeyAndOrderFront(nil)
      if let shortcut = try await menuShortcut(request) { return shortcut }
    }
    let id = handle.automationID
    let inspector = inspector(id)
    return try await onRenderer(handle) { renderer in
      guard renderer.automationFrame() else { throw AutomationError("window_not_ready", "Window has no drawable size yet") }
      func completed(_ value: AutomationValue, _ level: String = "input") -> AutomationValue {
        var object = value.object ?? ["result": value]
        object["window"] = .string(id)
        object["revision"] = .number(Double(renderer.automationRevision))
        object["completion"] = .string(level)
        return .object(object)
      }
      switch request["op"].string {
      case "inspect":
        return completed(inspector.inspect(AutomationTree(renderer), size: renderer.windowSize, query: request))
      case "assert":
        return try completed(inspector.assertMatches(request, AutomationTree(renderer), size: renderer.windowSize))
      case "capture":
        guard let pixels = renderer.automationPixels() else {
          throw AutomationError("capture_unavailable", "Window closed, has no size, or exceeds the capture pixel limit")
        }
        var image = Self.image(width: pixels.width, height: pixels.height, bgra: pixels.bgra)
        if request["element"] != .null || request["label"] != .null {
          let rect = try inspector.bounds(request, AutomationTree(renderer), size: renderer.windowSize, hit: false)
          do {
            let margin = Float(request["margin"].number ?? 0)
            guard margin.isFinite, margin >= 0 else { throw AutomationError("invalid_argument", "Crop margin must be finite and nonnegative") }
            let crop = CGRect(x: CGFloat((rect.origin.x - margin) * pixels.scale), y: CGFloat((rect.origin.y - margin) * pixels.scale), width: CGFloat((rect.size.x + 2 * margin) * pixels.scale), height: CGFloat((rect.size.y + 2 * margin) * pixels.scale)).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard !crop.isEmpty, let cropped = image.cropping(to: crop) else { throw AutomationError("empty_crop", "Element is outside the window") }
            image = cropped
          }
        }
        return try completed(AutomationInspector.png(image), "gpu")
      default:
        try inspector.checkRefused(request, AutomationTree(renderer), size: renderer.windowSize)
        let report = try Self.act(request, inspector: inspector, renderer: renderer, handle: handle)
        if request["wait"].string == "gpu" {
          guard renderer.automationPixels() != nil else { throw AutomationError("capture_unavailable", "GPU completion is unavailable") }
          return completed(.object(report.merging(["ok": true]) { $1 }), "gpu")
        }
        return completed(.object(report.merging(["ok": true]) { $1 }))
      }
    }
  }

  private func inspector(_ id: String) -> AutomationInspector { AutomationInspectors.inspector(id) }

  /// Every window's labelled elements, for an action's `changes`. Each is read after a frame,
  /// so input and posted model changes have reached its tree.
  func snapshots() async -> AutomationWindowSnapshots {
    var windows: [AutomationWindowSnapshots.Window] = []
    for handle in WindowRegistry.live {
      let id = handle.automationID
      let inspector = inspector(id)
      let title = WindowRegistry.view(for: handle)?.window?.title ?? ""
      let read = SnapshotBox()
      _ = try? await onRenderer(handle) { renderer in
        renderer.automationFrame()
        read.snapshot = inspector.snapshot(AutomationTree(renderer), size: renderer.windowSize)
        read.scene = renderer.scene.sceneID
        return .null
      }
      windows.append(.init(id: id, scene: read.scene, title: title, snapshot: read.snapshot))
    }
    return AutomationWindowSnapshots(windows: windows)
  }

  private func windows() async throws -> AutomationValue {
    let live = WindowRegistry.live
    let ids = Set(live.map(\.automationID))
    AutomationInspectors.keep(ids)
    var result: [AutomationValue] = []
    for handle in live {
      let view = WindowRegistry.view(for: handle)
      let window = view?.window
      let metadata: AutomationValue = ["id": .string(handle.automationID), "title": .string(window?.title ?? ""), "visible": .bool(window?.isVisible ?? false), "key": .bool(window?.isKeyWindow ?? false), "parent": handle.parent.map { .string($0.automationID) } ?? .null]
      do {
        let item = try await onRenderer(handle) { renderer in
          var item = metadata.object!
          item["scene"] = .string(renderer.scene.sceneID)
          item["size"] = [.number(Double(renderer.windowSize.x)), .number(Double(renderer.windowSize.y))]
          return .object(item)
        }
        result.append(item)
      } catch { // A closing window must not prevent discovery of the remaining windows.
        var item = metadata.object!
        item["error"] = .string(error.localizedDescription)
        result.append(.object(item))
      }
    }
    return ["windows": .array(result), "capabilities": ["inspect", "act", "batch", "capture", "assert", "native", "window"]]
  }

  /// A `window` that names a scene with one open window (`"immediate"`) instead of a window ID,
  /// as headless sessions take it: rewritten to that window's ID.
  private func resolvingScene(_ request: AutomationValue) async throws -> AutomationValue {
    guard let id = request["window"].string, var fields = request.object else { return request }
    let live = WindowRegistry.live
    guard !live.contains(where: { $0.automationID == id }) else { return request }
    var matching: [String] = []
    for handle in live {
      if let scene = try? await onRenderer(handle, { renderer in AutomationValue.string(renderer.scene.sceneID) }), scene.string == id {
        matching.append(handle.automationID)
      }
    }
    if matching.count > 1 { throw AutomationError("ambiguous_window", "Several windows share this scene. Use the window id.") }
    guard let only = matching.first else { return request }
    fields["window"] = .string(only)
    return .object(fields)
  }

  private func selectWindow(_ request: AutomationValue) throws -> WindowHandle {
    let live = WindowRegistry.live
    if let id = request["window"].string {
      guard let handle = live.first(where: { $0.automationID == id }) else { throw AutomationError("window_not_found", "No live window with id \(id)") }
      return handle
    }
    if let key = live.first(where: { WindowRegistry.view(for: $0)?.window?.isKeyWindow == true }) { return key }
    guard live.count == 1, let only = live.first else { throw AutomationError("window_required", "Specify a window id from windows") }
    return only
  }

  private func ensureUnblocked(_ handle: WindowHandle) throws {
    guard let window = WindowRegistry.view(for: handle)?.window else { throw AutomationError("window_closed", "Window has no native host") }
    if let modal = NSApp.modalWindow, modal !== window {
      throw AutomationError("window_blocked", "A native modal dialog is active; use native dialogs/dialog")
    }
    if window.attachedSheet != nil { throw AutomationError("window_blocked", "A sheet is active over this window; address the sheet or native dialog") }
  }

  private func windowAction(_ request: AutomationValue) throws -> AutomationValue {
    if request["action"].string == "open", let scene = request["scene"].string {
      Windows.open(id: scene)
      return ["ok": true, "queued": true]
    }
    let handle = try selectWindow(request)
    guard let window = WindowRegistry.view(for: handle)?.window else { throw AutomationError("window_closed", "Window has no native host") }
    switch request["action"].string {
    case "activate": try ensureUnblocked(handle); NSApp.activate(); window.makeKeyAndOrderFront(nil)
    case "resize":
      try ensureUnblocked(handle)
      let size = try AutomationInspector.point(request["size"])
      guard size.x > 0, size.y > 0, size.x <= 16384, size.y <= 16384 else { throw AutomationError("invalid_size", "Size must be positive and at most 16384 points") }
      // No smaller than the scene lets a user make it, as in a headless session.
      let minimum = window.contentMinSize
      window.setContentSize(NSSize(width: max(CGFloat(size.x), minimum.width), height: max(CGFloat(size.y), minimum.height)))
    case "close": try ensureUnblocked(handle); window.performClose(nil)
    default: throw AutomationError("unsupported_action", "Window action must be open, activate, resize or close")
    }
    return ["ok": true, "window": .string(handle.automationID)]
  }

  /// A ⌘ or ⌃ key goes to the menu bar first, as a real key press does: an enabled item with that
  /// shortcut runs (after this returns, in case it opens a modal), and the window never sees the
  /// key. With no such item, or `menu: false`, the key goes to the window.
  /// A ⌘ or ⌃ key runs the enabled menu item with that shortcut, as a real press does. The
  /// request waits until the item's handler returns, or until it opens a modal (a Save panel),
  /// which `native dialogs` then answers; so the next request, a batch's next step too, sees
  /// what the item did.
  private func menuShortcut(_ request: AutomationValue) async throws -> AutomationValue? {
    guard let (item, path) = try NativeAutomation.shortcut(for: request) else { return nil }
    let run = NativeAutomation.invoke(item)
    let deadline = Date().addingTimeInterval(5)
    while !run.finished, NSApp.modalWindow == nil, Date() < deadline {
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    return ["ok": true, "menu": .array(path.map(AutomationValue.string)), "completed": .bool(run.finished),
            "modal": .bool(NSApp.modalWindow != nil), "completion": "input"]
  }

  /// What the result says of where it pressed, when that is not the target's middle (`AutomationReach`).
  private nonisolated static func act(_ request: AutomationValue, inspector: AutomationInspector, renderer: RootViewRenderer, handle: WindowHandle) throws -> [String: AutomationValue] {
    var report: [String: AutomationValue] = [:]
    // The window acted on is the key window for its tree, as a click on it would make it: an
    // app in the background (a session launched behind other apps, a locked screen) has no key
    // window, and a tree that is not key ignores a right click on a canvas and its keys
    // (`Input.isWindowKey`). The pointer stays where it is.
    handle.send(.becomeKey(pointer: nil))
    func frame(_ events: [InputEvent]) throws {
      for event in events { handle.send(event) }
      guard renderer.automationFrame() else { throw AutomationError("window_not_ready", "Window cannot process a frame") }
    }
    func point() throws -> float2 {
      if request["point"] != .null { return try AutomationInspector.point(request["point"]) }
      return try inspector.bounds(request, AutomationTree(renderer), size: renderer.windowSize, hit: true).center
    }
    // Where a press lands on the target, not on what covers it.
    func pressed() throws -> float2 {
      if request["point"] != .null { return try AutomationInspector.point(request["point"]) }
      let reach = try AutomationReach(request, inspector)
      while true {
        if let point = try reach.next(AutomationTree(renderer), size: renderer.windowSize) {
          report = reach.report
          return point
        }
        try frame([])
      }
    }
    func click(_ p: float2, count: Int = 1) throws {
      let inView = HeadlessRect(origin: .zero, size: renderer.windowSize).contains(p)
      try frame([.pointer(p, inView: inView)])
      try frame([.mouseDown(.left, p, inView: inView, clickCount: count)])
      try frame([.mouseUp(.left, p, inView: inView)])
    }
    func press(_ key: KeyEquivalent, characters: String? = nil, modifiers: NSEvent.ModifierFlags = [], pasteboard: String? = nil) throws {
      let own = String(key.character)
      let event = InputEvent.Key(keyCode: HeadlessWindow.keyCode(for: key), characters: characters ?? HeadlessWindow.typedCharacters(for: key, modifiers: modifiers), charactersIgnoringModifiers: own, modifiers: modifiers, pasteboard: pasteboard)
      let flags: [(NSEvent.ModifierFlags, UInt16)] = [(.command, UInt16(kVK_Command)), (.shift, UInt16(kVK_Shift)), (.option, UInt16(kVK_Option)), (.control, UInt16(kVK_Control))]
      var held: NSEvent.ModifierFlags = []
      var events: [InputEvent] = []
      for (flag, code) in flags where modifiers.contains(flag) { held.insert(flag); events.append(.flagsChanged(keyCode: code, flags: held)) }
      events.append(.keyDown(event))
      try frame(events)
      events = [.keyUp(event)]
      for (flag, code) in flags.reversed() where modifiers.contains(flag) { held.remove(flag); events.append(.flagsChanged(keyCode: code, flags: held)) }
      try frame(events)
    }
    switch request["action"].string {
    case "click", "drag", "mouseDown", "mouseUp", "pointer":
      let p = try ["click", "drag", "mouseDown"].contains(request["action"].string ?? "") ? pressed() : point()
      let button = try AutomationInput.button(request["button"])
      let modifiers = try AutomationInspector.modifiers(request["modifiers"])
      let end = request["action"].string == "drag" ? try AutomationInspector.point(request["to"]) : p
      let steps = try HeadlessAutomation.integer(request["steps"], default: 8, range: 1...120)
      let inView = HeadlessRect(origin: .zero, size: renderer.windowSize).contains(p)
      let action = request["action"].string!
      // A double or triple click: the presses after the first carry their count, as AppKit's do.
      let count = action == "click" ? try HeadlessAutomation.integer(request["count"], default: 1, range: 1...3) : 1
      if action == "pointer" { try frame([.pointer(p, inView: inView)]); break }
      if action != "mouseUp" {
        try frame(AutomationInput.flags(modifiers) + [.pointer(p, inView: inView), .mouseDown(button, p, inView: inView, clickCount: 1)])
      }
      if action == "drag" {
        for step in 1...steps {
          let next = p + (end - p) * Float(step) / Float(steps)
          try frame([.pointer(next, inView: HeadlessRect(origin: .zero, size: renderer.windowSize).contains(next))])
        }
      }
      if action != "mouseDown" {
        try frame([.mouseUp(button, end, inView: HeadlessRect(origin: .zero, size: renderer.windowSize).contains(end))])
        for click in stride(from: 2, through: count, by: 1) {
          try frame([.mouseDown(button, p, inView: inView, clickCount: click)])
          try frame([.mouseUp(button, p, inView: inView)])
        }
        let releases = AutomationInput.flags(modifiers, releasing: true)
        if !releases.isEmpty { try frame(releases) }
      }
    case "type":
      guard let text = request["text"].string, text.count <= 100_000 else { throw AutomationError("invalid_text", "type needs text of at most 100000 characters") }
      if request["element"] != .null || request["label"] != .null || request["point"] != .null { try click(pressed()) }
      // Paste uses the same key/text route as the native view and avoids one frame per character.
      try press("v", modifiers: .command, pasteboard: text)
    case "key": try press(AutomationInspector.key(request["key"]), modifiers: AutomationInspector.modifiers(request["modifiers"]))
    case "keyDown", "keyUp":
      let event = try AutomationInput.key(request)
      if request["action"].string == "keyDown" {
        try frame(AutomationInput.flags(event.modifiers) + [.keyDown(event)])
      } else {
        try frame([.keyUp(event)] + AutomationInput.flags(event.modifiers, releasing: true))
      }
    case "scroll":
      let p = try point(), delta = try AutomationInspector.point(request["delta"])
      // Held modifiers (⌘ to zoom a canvas) are down for the scroll and released after it.
      let modifiers = try AutomationInspector.modifiers(request["modifiers"])
      try frame(AutomationInput.flags(modifiers) + [.pointer(p, inView: true)])
      try frame([.scroll(lines: delta / 12, points: delta)])
      if !modifiers.isEmpty { try frame(AutomationInput.flags(modifiers, releasing: true)) }
    case "swipe", "pinch", "smartZoom":
      let events = try AutomationInput.gesture(request), p = try point()
      let modifiers = try AutomationInspector.modifiers(request["modifiers"])
      try frame(AutomationInput.flags(modifiers) + [.pointer(p, inView: true)])
      for event in events { try frame([event]) }
      if !modifiers.isEmpty { try frame(AutomationInput.flags(modifiers, releasing: true)) }
    default: throw AutomationError("unsupported_action", "Action must be click, type, key, drag, scroll, swipe, pinch, smartZoom, pointer, mouseDown, mouseUp, keyDown or keyUp")
    }
    return report
  }

  private func onRenderer(_ handle: WindowHandle, _ work: @escaping @Sendable (RootViewRenderer) throws -> AutomationValue) async throws -> AutomationValue {
    try await AutomationRendererHop.run(handle, timeout: 5, work)
  }

  private nonisolated static func image(width: Int, height: Int, bgra: [UInt8]) -> CGImage {
    let data = Data(bgra) as CFData
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue), provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }
}

/// A window's snapshot, written on its thread and read once the read finished.
private final class SnapshotBox: @unchecked Sendable {
  var snapshot = AutomationSnapshot()
  var scene = ""
}
