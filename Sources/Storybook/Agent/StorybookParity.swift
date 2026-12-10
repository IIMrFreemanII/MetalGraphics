import CoreGraphics
import Foundation
import ImageIO
import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsLib

/// Runs `onIdle` once `timeout` seconds pass without a `touch`: one sleeping task, cancelled and
/// restarted on each touch, so nothing polls.
@MainActor
final class StorybookIdleTimer {
  var timeout: TimeInterval
  private let onIdle: @MainActor () -> Void
  private var task: Task<Void, Never>?

  init(timeout: TimeInterval, onIdle: @escaping @MainActor () -> Void) {
    self.timeout = timeout
    self.onIdle = onIdle
  }

  func touch() {
    task?.cancel()
    let nanoseconds = UInt64(max(timeout, 0) * 1_000_000_000)
    task = Task { [weak self] in
      try? await Task.sleep(nanoseconds: nanoseconds)
      guard !Task.isCancelled, let self else { return }
      self.task = nil
      self.onIdle()
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
  }

  var isArmed: Bool { task != nil }
}

/// The parity check: the retained story against its ImmediateStorybook copy, same args and
/// appearance, compared as `GoldenComparisonTests` compares (`ImageComparison`, content mode).
/// The first call starts a headless ImmediateStorybook this app owns; later calls reuse it until
/// it has been idle for ten minutes. See docs/AgentModulePlan.md, "Parity with ImmediateStorybook".
@MainActor
final class StorybookParity {
  static let shared = StorybookParity()

  /// Percent of compared pixels past which a story is said to differ.
  nonisolated static let maxShare = 2.0
  nonisolated static let idleSeconds: TimeInterval = 600
  /// The size of the headless ImmediateStorybook window, in points: the one its tests use.
  nonisolated static let windowSize = CGSize(width: 1600, height: 1000)

  /// The last comparison of a component, for the graph and `mg://parity/<Component>`.
  struct ComponentResult: Sendable {
    var story: String
    /// Percent of pixels that differ, by appearance ("light", "dark"); absent when the sizes differed.
    var shares: [String: Double] = [:]
    var sizeDiffered: Set<String> = []
    var detail: String
    var date: Date
    var diff: Data?
  }

  private(set) var results: [String: ComponentResult] = [:]
  /// Moves on with every comparison, for the graph's stamp.
  private(set) var revision = 0

  private let queue = DispatchQueue(label: "MetalGraphics.StorybookParity", qos: .userInitiated)
  private let backend = Backend()
  private var idle: StorybookIdleTimer!

  init(idleTimeout: TimeInterval = StorybookParity.idleSeconds) {
    idle = StorybookIdleTimer(timeout: idleTimeout) { [weak self] in self?.closeSession() }
  }

  var hasSession: Bool { backend.session != nil }

  func closeSession() {
    idle.cancel()
    let backend = backend
    queue.async { backend.close() }
  }

  // MARK: - Locating the executable

  /// The ImmediateStorybook executable: the `METALGRAPHICS_IMMEDIATE_STORYBOOK` override, else
  /// the sibling of the running app (or of the test bundle) in `folders`.
  nonisolated static func locate(environment: [String: String], folders: [URL]) -> URL? {
    let files = FileManager.default
    if let override = environment["METALGRAPHICS_IMMEDIATE_STORYBOOK"], !override.isEmpty {
      return files.isExecutableFile(atPath: override) ? URL(fileURLWithPath: override) : nil
    }
    for folder in folders {
      let url = folder.appendingPathComponent("ImmediateStorybook")
      if files.isExecutableFile(atPath: url.path) { return url }
    }
    return nil
  }

  static func executable(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
    var folders: [URL] = []
    if let main = Bundle.main.executableURL { folders.append(main.deletingLastPathComponent()) }
    folders.append(Bundle.main.bundleURL.deletingLastPathComponent())
    for bundle in Bundle.allBundles where bundle.bundleURL.pathExtension == "xctest" {
      folders.append(bundle.bundleURL.deletingLastPathComponent())
    }
    return locate(environment: environment, folders: folders)
  }

  /// Whether a file under the immediate UI or its Storybook is newer than the executable.
  nonisolated static func isStale(executable: URL, root: URL) -> Bool {
    let files = FileManager.default
    guard let built = (try? files.attributesOfItem(atPath: executable.path))?[.modificationDate] as? Date else { return false }
    for folder in ["Sources/ImmediateUI", "Sources/ImmediateStorybook"] {
      let url = root.appendingPathComponent(folder, isDirectory: true)
      guard let walker = files.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { continue }
      for case let file as URL in walker {
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
        if values?.isRegularFile == true, let date = values?.contentModificationDate, date > built { return true }
      }
    }
    return false
  }

  // MARK: - Pure parts

  /// The pixels of `frame` (window points) in a capture of the window: the capture's size over
  /// the window's gives the scale, and the rect is kept inside the image.
  nonisolated static func cropRect(frame: CGRect, windowSize: CGSize, imageSize: CGSize) -> CGRect {
    guard windowSize.width > 0, windowSize.height > 0 else { return .zero }
    let sx = imageSize.width / windowSize.width, sy = imageSize.height / windowSize.height
    return CGRect(x: frame.minX * sx, y: frame.minY * sy, width: frame.width * sx, height: frame.height * sy)
      .integral.intersection(CGRect(origin: .zero, size: imageSize))
  }

  /// What to crop the immediate capture to, in window points: the story with `margin` around it,
  /// kept inside the canvas, as the retained side crops its own (`StorybookCanvas.capture`); the
  /// whole canvas when the immediate Storybook did not report the story.
  nonisolated static func storyCrop(canvas: CGRect, story: CGRect?, margin: CGFloat) -> CGRect {
    guard let story, !story.isEmpty else { return canvas }
    let around = story.insetBy(dx: -margin, dy: -margin).intersection(canvas)
    return around.isEmpty ? canvas : around
  }

  /// A check item for one appearance of a comparison.
  nonisolated static func item(_ appearance: String, _ result: ImageComparison.Result) -> AgentCheckRecord.Item {
    item(appearance, share: result.share, regions: result.regions.count, sizeDiffers: result.sizeDiffers,
         immediate: (result.actualBox.width, result.actualBox.height), retained: (result.referenceBox.width, result.referenceBox.height))
  }

  nonisolated static func item(_ appearance: String, share: Double?, regions: Int, sizeDiffers: Bool,
                               immediate: (Int, Int), retained: (Int, Int)) -> AgentCheckRecord.Item {
    if sizeDiffers || share == nil {
      return .init(title: appearance, passed: false, detail:
        "size differs: \(immediate.0)×\(immediate.1) (immediate) vs \(retained.0)×\(retained.1) (retained)")
    }
    let value = share ?? 0
    return .init(title: appearance, passed: value <= maxShare,
                 detail: String(format: "%.1f%% of pixels differ in %d region%@", value, regions, regions == 1 ? "" : "s"))
  }

  // MARK: - Comparing

  struct Compared {
    var appearance: String
    var retained: Data
    var immediate: Data
    var result: ImageComparison.Result
  }

  /// Compares the shown story (or `storyName`, shown for the call and put back) in each of
  /// `appearances`. Throws with the text the caller shows.
  func compare(story storyName: String?, appearances: [String]) async throws -> (id: StoryID, shots: [Compared], skipped: [String]) {
    let model = StorybookModel.shared
    let before = StorybookAgentHost.StoryState(story: model.selection.rawValue, args: model.args)
    if let storyName, StoryID(rawValue: storyName) != model.selection {
      try StorybookAutomation.select(storyName)
    }
    defer { try? before.restore() }
    let id = model.selection
    let args = model.args

    var retained: [(String, Data, CGFloat)] = []
    for appearance in appearances {
      guard let picture = await StorybookCanvas.capture(appearance: appearance == "dark" ? .dark : .light),
            let png = StorybookCanvas.png(picture.image) else {
        throw AutomationError("capture_unavailable", "The canvas could not be captured (Docs mode, or no window).")
      }
      retained.append((appearance, png, picture.scale))
    }

    guard let executable = Self.executable() else {
      throw AutomationError("no_immediate_storybook", "ImmediateStorybook is not built next to this app. Run `swift build --product ImmediateStorybook`, or set METALGRAPHICS_IMMEDIATE_STORYBOOK to its path.")
    }
    var needsBuild = false
    if let root = StorybookAgent.sourceRoot { needsBuild = Self.isStale(executable: executable, root: root) }
    idle.touch()
    let scale = Double(retained.first?.2 ?? 1)
    let plan = Plan(executable: executable.path, build: needsBuild, scale: scale, story: id.rawValue,
                    args: args.sorted { $0.key < $1.key }.map { ($0.key, StorybookAutomation.value($0.value)) },
                    appearances: appearances, margin: Double(StorybookCanvas.margin))
    let backend = backend
    let (immediates, skipped) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<([String: Data], [String]), Error>) in
      queue.async {
        continuation.resume(with: Result { try backend.shoot(plan) })
      }
    }
    idle.touch()

    var shots: [Compared] = []
    for (appearance, png, _) in retained {
      guard let immediate = immediates[appearance] else { continue }
      var options = ImageComparison.Options.report
      options.wantRegions = true
      options.wantDiffImage = true
      let result = try ImageComparison.compare(actual: immediate, reference: png, options: options)
      shots.append(Compared(appearance: appearance, retained: png, immediate: immediate, result: result))
    }
    record(id, shots)
    return (id, shots, skipped)
  }

  private func record(_ id: StoryID, _ shots: [Compared]) {
    var entry = ComponentResult(story: id.rawValue, detail: "", date: Date(), diff: nil)
    for shot in shots {
      entry.shares[shot.appearance] = shot.result.share
      if shot.result.sizeDiffers { entry.sizeDiffered.insert(shot.appearance) }
      if let diff = shot.result.diffPNG { entry.diff = diff }
    }
    entry.detail = shots.map { "\($0.appearance): \(Self.item($0.appearance, $0.result).detail ?? "")" }.joined(separator: "; ")
    var merged = results[id.component]
    if var previous = merged, previous.story == id.rawValue {
      previous.shares.merge(entry.shares) { _, new in new }
      previous.sizeDiffered.subtract(entry.shares.keys)
      previous.sizeDiffered.formUnion(entry.sizeDiffered)
      previous.detail = entry.detail
      previous.date = entry.date
      previous.diff = entry.diff ?? previous.diff
      merged = previous
    } else {
      merged = entry
    }
    results[id.component] = merged
    revision += 1
  }

  // MARK: - The second process

  struct Plan: Sendable {
    var executable: String
    var build: Bool
    var scale: Double
    var story: String
    var args: [(String, AutomationValue)]
    var appearances: [String]
    /// Points kept around the story when cropping, as the retained capture keeps (`StorybookCanvas.margin`).
    var margin: Double = 16
  }

  /// The launcher and its one session. Every call runs on `StorybookParity.queue`, one at a time
  /// (the launcher is not thread-safe, and the socket calls block).
  final class Backend: @unchecked Sendable {
    private let launcher = AutomationLauncher()
    private(set) var session: AutomationValue?
    private var connection: AutomationConnection?
    private var sessionScale = 0.0
    private var sessionExecutable = ""

    func close() {
      if let session { try? launcher.close(session["session"].string ?? "", app: session) }
      session = nil
      connection = nil
    }

    private func ensure(_ plan: Plan) throws -> AutomationConnection {
      if let connection, session != nil, sessionScale == plan.scale, sessionExecutable == plan.executable,
         (try? connection.call(["op": "windows"]))?["error"] == .null {
        return connection
      }
      close()
      var arguments: [String: AutomationValue] = [
        "executable": .string(plan.executable), "mode": "headless", "build": .bool(plan.build),
        "width": .number(Double(StorybookParity.windowSize.width)), "height": .number(Double(StorybookParity.windowSize.height)),
        "scale": .number(plan.scale),
      ]
      arguments["theme"] = "light"
      let value: AutomationValue
      do { value = try launcher.launch(.object(arguments)) } catch {
        let error = error as? AutomationError
        let log = error?.details["output"].string.map { "\n" + $0 } ?? ""
        throw AutomationError("launch_failed", "ImmediateStorybook did not start: \(error?.message ?? "unknown")." + log, details: error?.details ?? .null)
      }
      guard let name = value["session"].string, let socket = value["socket"].string else {
        throw AutomationError("launch_failed", "ImmediateStorybook published no session.")
      }
      let connection = try launcher.connection(for: name, socket: socket)
      self.connection = connection
      session = value
      sessionScale = plan.scale
      sessionExecutable = plan.executable
      return connection
    }

    private func call(_ connection: AutomationConnection, _ request: AutomationValue) throws -> AutomationValue {
      let response = try connection.call(request)
      if response["error"] != .null {
        throw AutomationError(response["error"]["code"].string ?? "operation", response["error"]["message"].string ?? "The call failed.")
      }
      return response
    }

    private func command(_ connection: AutomationConnection, _ name: String, _ arguments: AutomationValue = .null) throws -> AutomationValue {
      try call(connection, ["op": "command", "name": .string(name), "arguments": arguments])
    }

    /// Shows the story with its args and captures its canvas in each appearance. Returns the PNGs
    /// by appearance and the args the immediate side did not take.
    func shoot(_ plan: Plan) throws -> ([String: Data], [String]) {
      let connection = try ensure(plan)
      _ = try command(connection, "storybook.setMode", ["mode": "canvas"])
      _ = try command(connection, "storybook.select", ["story": .string(plan.story)])
      var skipped: [String] = []
      for (name, value) in plan.args {
        do { _ = try command(connection, "storybook.setArg", ["name": .string(name), "value": value]) } catch {
          skipped.append(name)
        }
      }
      var shots: [String: Data] = [:]
      for appearance in plan.appearances {
        _ = try command(connection, "storybook.setAppearance", ["appearance": .string(appearance)])
        let frame = try command(connection, "storybook.canvasFrame")
        guard let x = frame["x"].number, let y = frame["y"].number, let w = frame["width"].number, let h = frame["height"].number else {
          throw AutomationError("canvas_not_shown", "ImmediateStorybook did not report its canvas.")
        }
        let windows = try call(connection, ["op": "windows"])
        guard let window = windows["windows"].array?.first, let windowID = window["id"].string,
              let width = window["width"].number, let height = window["height"].number else {
          throw AutomationError("no_window", "ImmediateStorybook has no window.")
        }
        let capture = try call(connection, ["op": "capture", "window": .string(windowID)])
        guard let base64 = capture["image"].string, let data = Data(base64Encoded: base64),
              let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
          throw AutomationError("capture_failed", "ImmediateStorybook returned no picture.")
        }
        let s = frame["story"]
        let story = s["x"].number.flatMap { sx in s["y"].number.flatMap { sy in s["width"].number.flatMap { sw in s["height"].number.map { sh in
          CGRect(x: sx, y: sy, width: sw, height: sh) } } } }
        let area = StorybookParity.storyCrop(canvas: CGRect(x: x, y: y, width: w, height: h), story: story, margin: CGFloat(plan.margin))
        let crop = StorybookParity.cropRect(frame: area, windowSize: CGSize(width: width, height: height),
                                            imageSize: CGSize(width: image.width, height: image.height))
        guard !crop.isEmpty, let cropped = image.cropping(to: crop), let png = StorybookCanvas.png(cropped) else {
          throw AutomationError("no_geometry", "The canvas lies outside ImmediateStorybook's window.")
        }
        shots[appearance] = png
      }
      return (shots, skipped)
    }
  }
}

// MARK: - The tool

extension StorybookAgent {
  func parityCompare(_ a: AutomationValue) async throws -> AgentToolOutcome {
    let appearances: [String]
    switch a["appearance"].string {
    case nil, "light"?: appearances = ["light"]
    case "dark"?: appearances = ["dark"]
    case "both"?: appearances = ["light", "dark"]
    default: throw AutomationError.invalid("appearance must be light, dark or both.")
    }
    let parity = StorybookParity.shared
    let (id, shots, skipped) = try await parity.compare(story: a["story"].string, appearances: appearances)
    let items = shots.map { StorybookParity.item($0.appearance, $0.result) }
    let passed = items.allSatisfy(\.passed)
    let note = skipped.isEmpty ? "" : "The immediate story did not take these args: \(skipped.joined(separator: ", "))."
    var results: [AutomationValue] = []
    for (shot, item) in zip(shots, items) {
      let r = shot.result
      var fields: [String: AutomationValue] = [
        "appearance": .string(shot.appearance), "share": r.share.map { .number(($0 * 100).rounded() / 100) } ?? .null,
        "sizeDiffers": .bool(r.sizeDiffers), "passed": .bool(item.passed), "detail": .string(item.detail ?? ""),
        "regions": .array(r.regions.map { ["x": .number(Double($0.x)), "y": .number(Double($0.y)),
                                           "width": .number(Double($0.width)), "height": .number(Double($0.height))] }),
      ]
      if r.sizeDiffers { fields["note"] = .string(r.note) }
      results.append(.object(fields))
    }
    var content: [AutomationValue] = []
    let summary: AutomationValue = ["story": .string(id.rawValue), "passed": .bool(passed), "unit": "share is the percent of pixels that differ",
                                    "results": .array(results), "skippedArgs": .array(skipped.map { .string($0) }), "note": .string(note)]
    content.append(["type": "text", "text": .string(AgentPrompts.encode(summary) ?? "{}")])
    var images: [Data] = []
    for shot in shots {
      for (label, png) in [("retained", shot.retained), ("immediate", shot.immediate)] {
        content.append(["type": "text", "text": .string("\(id.rawValue), \(shot.appearance), \(label)")])
        content.append(["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"])
      }
      images += [shot.retained, shot.immediate]
      if let diff = shot.result.diffPNG { images.append(diff) }
    }
    var outcome = AgentToolOutcome(content: content)
    outcome.check = (title: "Parity \(id.rawValue)", items: items, images: images, subject: .parity(id.component))
    outcome.touched = [.story(id.component, id.story), .parity(id.component)]
    outcome.summary = id.rawValue
    if !passed {
      let detail = ([note] + items.filter { !$0.passed }.map { "\($0.title): \($0.detail ?? "")" }).filter { !$0.isEmpty }.joined(separator: "\n")
      session.post(kind: "check_failed", title: "Parity \(id.rawValue) differs", detail: detail, subject: .parity(id.component),
                   toRunningTurn: true)
    }
    return outcome
  }
}
