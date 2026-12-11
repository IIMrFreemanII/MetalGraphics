import Foundation
import ImmediateUI
import MetalGraphicsLib
import ProfilerModel
import ProfilerRuntime

/// A zone picked in the timeline: its thread and its index in that thread's `ZoneTable`.
struct ZoneRef: Equatable {
  var thread: UInt32
  var index: Int
}

/// The tabs of the bottom dock. (No chat tab: the chat is the Agent app's, which drives the
/// Profiler over its agent link.)
enum BottomTab: String, CaseIterable {
  case flame, stats, redraws, allocations, compare

  var title: String {
    switch self {
    case .flame: "Flame graph"
    case .stats: "Stats"
    case .redraws: "Redraws"
    case .allocations: "Allocations"
    case .compare: "Compare"
    }
  }
}

/// What the flame graph aggregates.
enum FlameSource: String {
  case zones, samples
}

/// What the Stats tab lists: every zone, or the UI threads' CPU time by phase (from samples).
enum StatsView: String, CaseIterable {
  case zones, phases
}

/// What the Compare table matches A and B by: zone names, or phases (which also compares
/// recordings with no zones in common, such as SwiftUI's against ours).
enum CompareBy: String, CaseIterable {
  case zones, phases
}

/// What the Redraws tab counts per element.
enum RedrawMetric: String, CaseIterable {
  case layout, draw, redraws

  var title: String {
    switch self {
    case .layout: "Layout"
    case .draw: "Draw"
    case .redraws: "Redraws"
    }
  }
}

/// The profiler's single source of truth: the capture on screen, where it came from (a live
/// connection, a file, a synthetic one), what is selected and which part of the timeline shows.
/// The window and the `profiler.*` commands both change it through the same methods.
///
/// The windows read it on their own threads and the commands, tests and the connection's reader
/// thread write it, so it is not main-actor bound: every access takes `lock` (`withLock`; a
/// window's frame holds it while it reads), and a change tells the windows through `changes`.
/// Live data is coalesced into at most 30 notifications a second.
final class ProfilerSession: @unchecked Sendable {
  static let shared = ProfilerSession()
  /// The windows reading the session (each on its own thread).
  static let changes = ModelObservers()

  enum Status: Equatable {
    case idle
    case attached
    case recording
    case launching(String)
    case reconnecting
    case failed(String)

    var name: String {
      switch self {
      case .idle: "idle"
      case .attached: "attached"
      case .recording: "recording"
      case .launching: "launching"
      case .reconnecting: "reconnecting"
      case .failed: "failed"
      }
    }

    var text: String {
      switch self {
      case .idle: "Not connected"
      case .attached: "Attached"
      case .recording: "Recording"
      case .launching(let progress): progress
      case .reconnecting: "Reconnecting…"
      case .failed(let message): message
      }
    }
  }

  struct Failure: Error, CustomStringConvertible {
    var description: String
  }

  private let lock = NSRecursiveLock()

  // MARK: State

  private(set) var capture = Capture()
  private(set) var captureName = "Untitled"
  private(set) var captureURL: URL?
  private(set) var status = Status.idle
  private(set) var target: ProfilerTarget?
  private var connection: ProfilerConnection?
  private(set) var launchedPID: Int32?
  private(set) var follow = true
  private(set) var selectedFrame: Int?
  private(set) var frameRange: Range<Int>?
  private(set) var firstVisibleFrame = 0
  /// Set when the selected frame should be scrolled into view; the strip clears it.
  private(set) var revealFrame = false
  private(set) var selectedZone: ZoneRef?
  private(set) var visibleStart = 0.0
  private(set) var visibleEnd = 100.0
  /// The tab under the timeline last brought to the front (the dock's, kept in step by
  /// `ProfilerDock`).
  private(set) var bottomTab = ProfilerDock.frontTab
  private(set) var flameSource = FlameSource.zones
  private(set) var selectedElement: UInt64?
  /// The zone the flame graph shows only the subtree of, as names from the outermost down; nil for all.
  private(set) var flameFocus: [String]?
  private(set) var redrawMetric = RedrawMetric.redraws
  /// The Stats table's sort: a column's id and its direction.
  private(set) var statsSort = "total"
  private(set) var statsAscending = false
  private(set) var statsView = StatsView.zones
  /// Whether Compare shows only zones that changed by more than 5 %, and which capture is A.
  private(set) var compareOnlyChanged = false
  private(set) var compareSwapped = false
  private(set) var compareBy = CompareBy.zones
  private(set) var baseline: Capture?
  private(set) var baselineName: String?
  /// Advances on any change a window must draw again for.
  private(set) var revision = 0
  /// Where profiling builds are looked for: the folder they publish in.
  var discoveryDirectory: URL = ProfilerServer.directory
  private(set) var phases = PhaseCache()
  /// Bytes of recording received from the app (a loaded file counts its size).
  private(set) var bytesReceived = 0
  private(set) var recordingStartedAt: Date? {
    didSet { if recordingStartedAt != oldValue { self.restartClock() } }
  }
  /// While recording, a change once a second, so the elapsed time in Stop counts even when the
  /// app sends nothing (an idle app draws no frames).
  private var clock: DispatchSourceTimer?
  private(set) var attachSheetOpen = false
  /// Whether the header's details popover is open.
  private(set) var statusDetailsOpen = false
  /// The last thing that went wrong (a file that would not open, a refused request); the status
  /// line shows it until something succeeds.
  private(set) var notice: String?
  /// What the attach sheet's launch section has chosen.
  var launchApp = Launcher.apps[0]
  var launchConfiguration = "debug"
  var launchSampler = true
  var launcher = Launcher()
  /// Whether the user zoomed or panned since a frame was selected: then following frames and
  /// reselecting leave the window alone.
  private var timelineMoved = false
  private var reconnectToken = UUID()
  /// How long a lost connection is looked for again (an app relaunching), in seconds.
  var reconnectWindow: TimeInterval = 30
  private var lastNotify = 0.0
  private var notifyScheduled = false
  private var syntheticSymbols = false
  private var cachedSymbolicator: (images: Int, value: Symbolicator)?
  private var symbolicating = false
  private var symbolsDone = 0
  /// How many sample addresses of each thread (by index: threads are only appended) background
  /// symbolication has taken, so the next takes only what arrived since, and none when nothing did.
  private var prefetchedAddresses: [Int] = []
  /// The derived data windows draw from, cached by what it depends on (see ProfilerSession+Data).
  var cache = DerivedCache()
  /// The same for the bottom dock's tabs (see ProfilerSession+Dock).
  var dock = DockCache()

  init() {}

  /// Runs `body` with the session held: how a window reads several values consistently.
  func withLock<T>(_ body: () throws -> T) rethrows -> T {
    try self.lock.withLock(body)
  }

  /// Puts the session back as a new launch finds it: for a relaunch in tests and smoke runs.
  func reset() {
    self.lock.withLock {
      self.detach()
      self.reconnectToken = UUID()
      self.capture = Capture()
      self.prefetchedAddresses = []
      self.cachedSymbolicator = nil
      self.captureName = "Untitled"
      self.captureURL = nil
      self.status = .idle
      self.follow = true
      self.selectedFrame = nil
      self.frameRange = nil
      self.firstVisibleFrame = 0
      self.selectedZone = nil
      self.visibleStart = 0
      self.visibleEnd = 100
      self.bottomTab = ProfilerDock.frontTab
      self.flameSource = .zones
      self.selectedElement = nil
      self.flameFocus = nil
      self.redrawMetric = .redraws
      self.statsSort = "total"
      self.statsAscending = false
      self.statsView = .zones
      self.compareOnlyChanged = false
      self.compareSwapped = false
      self.compareBy = .zones
      self.baselineSymbolState = nil
      self.baseline = nil
      self.baselineName = nil
      self.phases = PhaseCache()
      self.bytesReceived = 0
      self.recordingStartedAt = nil
      self.attachSheetOpen = false
      self.statusDetailsOpen = false
      self.notice = nil
      self.timelineMoved = false
      self.syntheticSymbols = false
      self.cache = DerivedCache()
      self.dock = DockCache()
      self.changed()
    }
  }

  // MARK: Notifying

  /// Starts the clock's ticks a whole second after the recording started, or stops them.
  private func restartClock() {
    self.clock?.cancel()
    self.clock = nil
    guard let started = self.recordingStartedAt else { return }
    let timer = DispatchSource.makeTimerSource(queue: .main)
    let first = max(1 - Date().timeIntervalSince(started), 0)
    timer.schedule(deadline: .now() + first + 0.01, repeating: 1, leeway: .milliseconds(20))
    timer.setEventHandler { [weak self] in self?.changed() }
    timer.resume()
    self.clock = timer
  }

  /// Something the user or a command changed: windows redraw now.
  func changed() {
    self.lock.withLock {
      self.revision += 1
      self.lastNotify = ProcessInfo.processInfo.systemUptime
      Self.changes.notify()
    }
  }

  /// Data arrived: windows redraw at most 30 times a second, the last change always shown.
  private func dataChanged() {
    self.revision += 1
    let now = ProcessInfo.processInfo.systemUptime
    let interval = 1.0 / 30
    if now - self.lastNotify >= interval {
      self.lastNotify = now
      Self.changes.notify()
    } else if !self.notifyScheduled {
      self.notifyScheduled = true
      DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [self] in
        self.lock.withLock {
          self.notifyScheduled = false
          self.lastNotify = ProcessInfo.processInfo.systemUptime
          Self.changes.notify()
        }
      }
    }
  }

  // MARK: Time

  /// Milliseconds from the start of the capture.
  func ms(_ ticks: UInt64) -> Double {
    self.capture.milliseconds(from: self.capture.startTicks, to: ticks)
  }

  /// Ticks at `milliseconds` from the start of the capture.
  func ticks(atMilliseconds milliseconds: Double) -> UInt64 {
    let perTick = self.capture.milliseconds(1_000_000) / 1_000_000
    guard perTick > 0 else { return self.capture.startTicks }
    return self.capture.startTicks &+ UInt64(max(milliseconds, 0) / perTick)
  }

  /// The capture's length in milliseconds.
  var durationMs: Double { self.ms(self.capture.endTicks) }

  var isRecording: Bool { self.status == .recording }

  /// Seconds recorded: since Record while recording, else the capture's length.
  var elapsedSeconds: Double {
    if self.isRecording, let started = self.recordingStartedAt { return Date().timeIntervalSince(started) }
    return self.durationMs / 1000
  }

  // MARK: Connecting

  func targets() -> [ProfilerTarget] {
    ProfilerDiscovery.targets(in: self.discoveryDirectory)
  }

  /// Connects to `target` and starts an empty capture named after the app.
  func attach(_ target: ProfilerTarget) throws {
    try self.attach(target, freshCapture: true)
  }

  private func attach(_ target: ProfilerTarget, freshCapture: Bool) throws {
    let connection = ProfilerConnection(target: target)
    connection.onData = { [weak self, weak connection] data in
      guard let self, let connection else { return }
      self.receive(data, from: connection)
    }
    connection.onClose = { [weak self, weak connection] in
      guard let self, let connection else { return }
      self.connectionClosed(connection)
    }
    try connection.connect()
    do {
      _ = try connection.request("hello")
    } catch {
      connection.close()
      throw error
    }
    self.lock.withLock {
      if let old = self.connection {
        self.connection = nil
        old.close()
      }
      self.reconnectToken = UUID()
      self.connection = connection
      self.target = target
      self.status = .attached
      if freshCapture {
        self.adopt(Capture(), name: target.app, url: nil)
      }
      self.changed()
    }
  }

  /// Starts recording on the attached app. Follow turns on: the strip shows the newest frame.
  func record(sampler: Bool = true, allocations: Bool = true) throws {
    guard let connection = self.lock.withLock({ self.connection }) else { throw Failure(description: "Not attached to an app.") }
    _ = try connection.request("start", ["sampler": sampler, "allocations": allocations])
    self.lock.withLock {
      self.status = .recording
      self.follow = true
      self.recordingStartedAt = Date()
      self.changed()
    }
  }

  func stop() throws {
    guard let connection = self.lock.withLock({ self.connection }) else { throw Failure(description: "Not attached to an app.") }
    _ = try connection.request("stop")
    self.lock.withLock {
      self.status = .attached
      self.recordingStartedAt = nil
      self.changed()
    }
  }

  /// Closes the connection; the capture stays.
  func detach() {
    self.lock.withLock {
      self.reconnectToken = UUID()
      if let connection = self.connection {
        self.connection = nil
        connection.close()
      }
      self.target = nil
      self.recordingStartedAt = nil
      if case .launching = self.status {} else if self.status != .idle {
        self.status = .idle
      }
      self.changed()
    }
  }

  private func receive(_ data: Data, from connection: ProfilerConnection) {
    self.lock.withLock {
      guard self.connection === connection else { return }
      self.capture.append(data)
      self.bytesReceived += data.count
      self.phases.update(self.capture)
      if self.follow, self.status == .recording { self.followNewest() }
      self.dataChanged()
    }
  }

  /// Selects the newest drawn frame, as Live does.
  private func followNewest() {
    let frames = self.capture.frames
    var i = frames.count - 1
    let floor = max(frames.count - 64, 0)
    while i >= floor, !frames[i].drawn { i -= 1 }
    guard i >= floor, i != self.selectedFrame else { return }
    self.selectedFrame = i
    self.selectedZone = nil
    if !self.timelineMoved { self.fitTimeline(toFrame: i) }
  }

  /// The connection ended: an app that relaunches comes back under a new pid, so look for one of
  /// its name for 30 s and record into the same capture; else stay idle with what was captured.
  private func connectionClosed(_ connection: ProfilerConnection) {
    struct Lost {
      var app: String
      var pid: Int32?
      var recording: Bool
      var sampler: Bool
      var allocations: Bool
    }
    let (lost, token, window) = self.lock.withLock { () -> (Lost?, UUID, TimeInterval) in
      guard self.connection === connection else { return (nil, self.reconnectToken, 0) }
      self.connection = nil
      let recording = self.status == .recording
      let app = self.target?.app
      self.recordingStartedAt = nil
      self.status = app == nil ? .idle : .reconnecting
      self.changed()
      // The recording comes back as it was: the same sampler and allocation hook.
      let last = self.capture.sessions.last
      let lost = app.map {
        Lost(app: $0, pid: self.target?.pid, recording: recording, sampler: last?.sampler ?? true, allocations: last?.allocations ?? true)
      }
      return (lost, self.reconnectToken, self.reconnectWindow)
    }
    guard let lost else { return }
    DispatchQueue.global(qos: .utility).async { [self] in
      let deadline = Date().addingTimeInterval(window)
      while Date() < deadline {
        guard self.lock.withLock({ self.reconnectToken == token }) else { return }
        if let found = self.targets().first(where: { $0.app == lost.app && $0.pid != lost.pid }) {
          do {
            try self.attach(found, freshCapture: false)
            if lost.recording { try self.record(sampler: lost.sampler, allocations: lost.allocations) }
            return
          } catch {}
        }
        Thread.sleep(forTimeInterval: min(0.5, window / 4))
      }
      self.lock.withLock {
        guard self.reconnectToken == token else { return }
        self.status = .idle
        self.target = nil
        self.changed()
      }
    }
  }

  // MARK: Launching

  /// Builds a profiling build of `app`, starts it, waits for it to publish its socket (30 s), then
  /// attaches and records. Returns at once; `status` carries the progress.
  func launch(app: String, configuration: String = "debug", sampler: Bool = true) {
    self.lock.withLock {
      self.status = .launching("Building \(app)…")
      self.changed()
    }
    let launcher = self.launcher
    Task.detached { [self] in
      do {
        let binary = try await launcher.build(app: app, configuration: configuration) { line in
          self.lock.withLock {
            if case .launching = self.status {
              self.status = .launching(line)
              self.changed()
            }
          }
        }
        self.lock.withLock {
          self.status = .launching("Launching \(app)…")
          self.changed()
        }
        let pid = try launcher.launch(binary)
        self.lock.withLock { self.launchedPID = pid }
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
          if let target = self.targets().first(where: { $0.pid == pid }) {
            try self.attach(target)
            try self.record(sampler: sampler)
            return
          }
          try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw Failure(description: "\(app) did not start serving the profiler within 30 s.")
      } catch {
        self.lock.withLock {
          self.status = .failed("\(error)")
          self.changed()
        }
      }
    }
  }

  // MARK: Captures

  /// Makes `capture` the one on screen: selections cleared, the slowest of the last 240 frames
  /// selected.
  private func adopt(_ capture: Capture, name: String, url: URL?) {
    self.capture = capture
    self.prefetchedAddresses = []
    self.cachedSymbolicator = nil
    self.captureName = name
    self.captureURL = url
    self.phases = PhaseCache()
    self.phases.update(capture)
    self.cache = DerivedCache()
    self.selectedFrame = nil
    self.frameRange = nil
    self.selectedZone = nil
    self.selectedElement = nil
    self.flameFocus = nil
    self.firstVisibleFrame = 0
    self.timelineMoved = false
    self.bytesReceived = 0
    self.visibleStart = 0
    self.visibleEnd = min(max(self.durationMs, 1), 50)
    let frames = capture.frames
    if !frames.isEmpty {
      var slowest = -1
      var longest = -1.0
      for i in max(frames.count - 240, 0)..<frames.count where frames[i].drawn && !frames[i].waking {
        let d = capture.milliseconds(from: frames[i].start, to: frames[i].end)
        if d > longest {
          longest = d
          slowest = i
        }
      }
      if slowest >= 0 { self.selectFrame(slowest) }
    }
  }

  /// Opens a saved capture (detaching from any app).
  func open(_ url: URL) throws {
    let capture = try Capture.load(url)
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    self.lock.withLock {
      self.detach()
      self.syntheticSymbols = false
      self.adopt(capture, name: url.lastPathComponent, url: url)
      self.bytesReceived = size
      self.changed()
    }
  }

  func save(to url: URL) throws {
    try self.lock.withLock {
      try self.capture.save(to: url)
      self.captureURL = url
      self.captureName = url.lastPathComponent
      self.changed()
    }
  }

  func openBaseline(_ url: URL) throws {
    let capture = try Capture.load(url)
    self.setBaseline(capture, name: url.lastPathComponent)
  }

  func setBaseline(_ capture: Capture, name: String) {
    self.lock.withLock {
      self.compareSwapped = false
      self.baseline = capture
      self.baselineName = name
      self.changed()
    }
  }

  /// Replaces the capture with generated frames: for demos, tests and smoke checks.
  func loadSynthetic(frames: Int = 240, seed: UInt64 = 1) {
    self.lock.withLock {
      self.detach()
      self.syntheticSymbols = true
      self.adopt(SyntheticCapture.make(frames: frames, seed: seed), name: "Synthetic", url: nil)
      self.changed()
    }
  }

  // MARK: Selection

  /// Selects frame `i` (nil clears) and frames the timeline on it.
  func selectFrame(_ i: Int?) {
    self.lock.withLock {
      if let i, self.capture.frames.indices.contains(i) {
        self.selectedFrame = i
        self.revealFrame = true
        self.timelineMoved = false
        self.fitTimeline(toFrame: i)
      } else {
        self.selectedFrame = nil
      }
      self.selectedZone = nil
      self.changed()
    }
  }

  func selectRange(_ range: Range<Int>?) {
    self.lock.withLock {
      if let range {
        let hi = min(range.upperBound, self.capture.frames.count)
        let lo = max(range.lowerBound, 0)
        self.frameRange = lo < hi ? lo..<hi : nil
      } else {
        self.frameRange = nil
      }
      self.changed()
    }
  }

  func selectZone(_ ref: ZoneRef?) {
    self.lock.withLock {
      self.selectedZone = ref
      self.changed()
    }
  }

  /// Selects the first zone called `name` inside `frame`'s span (the selected frame's when nil) on
  /// the frame's thread. False when there is none.
  @discardableResult
  func selectZone(named name: String, in frame: Int? = nil) -> Bool {
    self.lock.withLock {
      guard let index = frame ?? self.selectedFrame, self.capture.frames.indices.contains(index),
        let id = self.capture.nameID(name)
      else { return false }
      let f = self.capture.frames[index]
      guard let thread = self.capture.thread(id: f.thread) else { return false }
      let zones = thread.zones
      var i = lowerBound(zones.start, f.start)
      while i < zones.count, zones.start[i] <= f.end {
        if zones.name[i] == id {
          if frame != nil, frame != self.selectedFrame { self.selectFrame(frame) }
          self.selectedZone = ZoneRef(thread: f.thread, index: i)
          self.changed()
          return true
        }
        i += 1
      }
      return false
    }
  }

  func setFollow(_ on: Bool) {
    self.lock.withLock {
      self.follow = on
      if on, self.status == .recording { self.followNewest() }
      self.changed()
    }
  }

  /// Brings `tab` to the front of its dock group, and makes it the session's tab even when it
  /// already was in front (beside the one that was the session's).
  func setTab(_ tab: BottomTab) {
    ProfilerDock.show(tab)
    self.noteTab(tab)
  }

  /// The dock brought `tab` to the front: see `ProfilerDock.layoutChanged`.
  func noteTab(_ tab: BottomTab) {
    self.lock.withLock {
      guard tab != self.bottomTab else { return }
      self.bottomTab = tab
      self.changed()
    }
  }

  func setFlameSource(_ source: FlameSource) {
    self.lock.withLock {
      guard source != self.flameSource else { return }
      self.flameSource = source
      self.flameFocus = nil
      self.changed()
    }
  }

  /// Shows only the subtree at `path` in the flame graph (nil: all of it).
  func setFlameFocus(_ path: [String]?) {
    self.lock.withLock {
      let path = path?.isEmpty == true ? nil : path
      guard path != self.flameFocus else { return }
      self.flameFocus = path
      self.changed()
    }
  }

  func setRedrawMetric(_ metric: RedrawMetric) {
    self.lock.withLock {
      guard metric != self.redrawMetric else { return }
      self.redrawMetric = metric
      self.changed()
    }
  }

  func setStatsSort(_ column: String, ascending: Bool) {
    self.lock.withLock {
      guard column != self.statsSort || ascending != self.statsAscending else { return }
      self.statsSort = column
      self.statsAscending = ascending
      self.changed()
    }
  }

  func setStatsView(_ view: StatsView) {
    self.lock.withLock {
      guard view != self.statsView else { return }
      self.statsView = view
      self.changed()
    }
  }

  func setCompareBy(_ by: CompareBy) {
    self.lock.withLock {
      guard by != self.compareBy else { return }
      self.compareBy = by
      self.changed()
    }
  }

  func setCompareOnlyChanged(_ on: Bool) {
    self.lock.withLock {
      guard on != self.compareOnlyChanged else { return }
      self.compareOnlyChanged = on
      self.changed()
    }
  }

  func setCompareSwapped(_ on: Bool) {
    self.lock.withLock {
      guard on != self.compareSwapped else { return }
      self.compareSwapped = on
      self.changed()
    }
  }

  /// Keeps a copy of the capture on screen as the baseline to compare against.
  func useCaptureAsBaseline() throws {
    try self.lock.withLock {
      guard !self.capture.frames.isEmpty else { throw Failure(description: "The capture has no frames to compare against.") }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("profiler-baseline-\(UUID().uuidString).mgtrace")
      defer { try? FileManager.default.removeItem(at: url) }
      try self.capture.save(to: url)
      self.baseline = try Capture.load(url)
      self.baselineName = self.captureName
      self.compareSwapped = false
      self.changed()
    }
  }

  func selectElement(_ element: UInt64?) {
    self.lock.withLock {
      self.selectedElement = element
      self.changed()
    }
  }

  func setNotice(_ text: String?) {
    self.lock.withLock {
      guard self.notice != text else { return }
      self.notice = text
      self.changed()
    }
  }

  /// What the attach sheet's launch section has chosen.
  func setLaunch(app: String? = nil, configuration: String? = nil, sampler: Bool? = nil) {
    self.lock.withLock {
      if let app { self.launchApp = app }
      if let configuration { self.launchConfiguration = configuration }
      if let sampler { self.launchSampler = sampler }
      self.changed()
    }
  }

  func setAttachSheet(_ open: Bool) {
    self.lock.withLock {
      guard self.attachSheetOpen != open else { return }
      self.attachSheetOpen = open
      self.changed()
    }
  }

  func setStatusDetailsOpen(_ open: Bool) {
    self.lock.withLock {
      guard self.statusDetailsOpen != open else { return }
      self.statusDetailsOpen = open
      self.changed()
    }
  }

  /// The strip's scroll position. No notification: the strip that asks has the value already.
  func setFirstVisibleFrame(_ first: Int, notify: Bool = false) {
    self.lock.withLock {
      let first = min(max(first, 0), max(self.capture.frames.count - 1, 0))
      guard first != self.firstVisibleFrame else { return }
      self.firstVisibleFrame = first
      if notify { self.changed() }
    }
  }

  func clearRevealFrame() {
    self.lock.withLock { self.revealFrame = false }
  }

  // MARK: Timeline window

  /// Shows frame `i` with 10 % around it, and the GPU passes it started.
  private func fitTimeline(toFrame i: Int) {
    let f = self.capture.frames[i]
    let start = self.ms(f.start)
    let end = self.ms(f.end)
    var last = end
    for pass in self.capture.gpuPasses(frame: i) { last = max(last, self.ms(pass.end)) }
    let pad = max(end - start, 0.1) * 0.1
    self.visibleStart = max(start - pad, 0)
    self.visibleEnd = max(last + pad, self.visibleStart + 0.5)
  }

  func setTimeline(start: Double, end: Double) {
    self.lock.withLock {
      guard end > start else { return }
      self.visibleStart = start
      self.visibleEnd = end
      self.timelineMoved = true
      self.changed()
    }
  }

  func pan(byMilliseconds delta: Double) {
    self.lock.withLock {
      guard delta != 0 else { return }
      self.visibleStart += delta
      self.visibleEnd += delta
      self.timelineMoved = true
      self.changed()
    }
  }

  /// Zooms in by `factor` (above 1; below 1 zooms out) keeping the time `ms` where it is on screen.
  func zoom(by factor: Double, around ms: Double) {
    self.lock.withLock {
      guard factor > 0, factor != 1 else { return }
      let span = self.visibleEnd - self.visibleStart
      let limit = max(self.durationMs, 1) * 2
      let newSpan = min(max(span / factor, 0.05), limit)
      let fraction = span > 0 ? (ms - self.visibleStart) / span : 0.5
      self.visibleStart = ms - fraction * newSpan
      self.visibleEnd = self.visibleStart + newSpan
      self.timelineMoved = true
      self.changed()
    }
  }

  // MARK: Symbols

  /// Resolves the capture's sample addresses: through atos against its images, or the generated
  /// names for a synthetic capture.
  var symbols: SymbolResolving {
    self.lock.withLock {
      if self.syntheticSymbols || self.capture.images.isEmpty { return SyntheticCapture.symbols }
      if let cached = self.cachedSymbolicator, cached.images == self.capture.images.count { return cached.value }
      // The process that recorded it: asked directly while it still runs.
      let value = Symbolicator(images: self.capture.images, process: self.capture.sessions.last?.pid)
      self.cachedSymbolicator = (self.capture.images.count, value)
      // A new symbolicator starts with nothing resolved: every address is to fetch again.
      self.prefetchedAddresses = []
      return value
    }
  }

  /// What the flame graph and the commands name samples with: never runs `atos` (an address not
  /// resolved yet reads as its hex). `prefetchSymbols` resolves them in the background.
  var displaySymbols: SymbolResolving {
    let resolver = self.symbols
    return (resolver as? Symbolicator)?.cacheOnly ?? resolver
  }

  /// The baseline's resolver: its own symbolicator (or the generated names of a synthetic one),
  /// made once per baseline.
  private var baselineSymbolState: (baseline: ObjectIdentifier, resolver: SymbolResolving, symbolicator: Symbolicator?)?

  /// What the baseline's samples are named with, never running `atos`; the first ask resolves
  /// every address of its UI threads in the background, then draws again. Nil with no baseline.
  var baselineDisplaySymbols: SymbolResolving? {
    let made: (resolver: SymbolResolving, symbolicator: Symbolicator?, fresh: Capture?)? = self.lock.withLock {
      guard let baseline = self.baseline else { return nil }
      let id = ObjectIdentifier(baseline)
      if let state = self.baselineSymbolState, state.baseline == id { return (state.resolver, state.symbolicator, nil) }
      if baseline.images.isEmpty {
        self.baselineSymbolState = (id, SyntheticCapture.symbols, nil)
        return (SyntheticCapture.symbols, nil, nil)
      }
      let symbolicator = Symbolicator(images: baseline.images, process: baseline.sessions.last?.pid)
      self.baselineSymbolState = (id, symbolicator, symbolicator)
      return (symbolicator, symbolicator, baseline)
    }
    guard let made else { return nil }
    if let baseline = made.fresh, let symbolicator = made.symbolicator {
      // A loaded baseline never changes, so its addresses are read off the lock.
      DispatchQueue.global(qos: .utility).async { [self] in
        symbolicator.prefetch(baseline.frameThreadAddresses)
        self.lock.withLock { self.symbolsDone += 1 }
        self.withLock { self.changed() }
      }
    }
    return made.symbolicator?.cacheOnly ?? made.resolver
  }

  /// Whether a background symbolication is running.
  var symbolsPending: Bool { self.lock.withLock { self.symbolicating } }

  /// Advances when a background symbolication finishes, so what was drawn with hex names is made
  /// again with the resolved ones.
  var symbolRevision: Int { self.lock.withLock { self.symbolsDone } }

  /// Resolves the sample addresses that arrived since the last call and are not resolved yet, in
  /// batches (`atos` once per image and 400 addresses), off the main thread and the windows'
  /// threads. Does nothing for a synthetic capture, while one is running, or when no sample
  /// arrived since: a caller may ask on every frame or every poll.
  func prefetchSymbols() {
    guard let symbolicator = self.symbols as? Symbolicator else { return }
    // Copy the new part of each address column under the lock; dedupe and resolve off it.
    let columns: [ArraySlice<UInt64>] = self.lock.withLock {
      guard !self.symbolicating else { return [] }
      let threads = self.capture.threads
      if self.prefetchedAddresses.count < threads.count {
        self.prefetchedAddresses += Array(repeating: 0, count: threads.count - self.prefetchedAddresses.count)
      }
      var fresh: [ArraySlice<UInt64>] = []
      for (i, thread) in threads.enumerated() {
        let addresses = thread.samples.addresses
        let taken = min(self.prefetchedAddresses[i], addresses.count)
        if taken < addresses.count { fresh.append(addresses[taken...]) }
        self.prefetchedAddresses[i] = addresses.count
      }
      if !fresh.isEmpty { self.symbolicating = true }
      return fresh
    }
    guard !columns.isEmpty else { return }
    DispatchQueue.global(qos: .utility).async { [self] in
      var unique = Set<UInt64>()
      for column in columns { unique.formUnion(column) }
      let wanted = symbolicator.unresolved(unique)
      if !wanted.isEmpty { symbolicator.prefetch(wanted) }
      self.lock.withLock {
        self.symbolicating = false
        if !wanted.isEmpty { self.symbolsDone += 1 }
      }
      if !wanted.isEmpty { self.withLock { self.changed() } }
    }
  }

  /// Whether `symbols` answers without running anything (a window may call it per frame).
  var symbolsAreInstant: Bool {
    self.lock.withLock { self.syntheticSymbols || self.capture.images.isEmpty }
  }
}

/// First index whose element is at or after `value` in an ascending array.
func lowerBound(_ array: [UInt64], _ value: UInt64) -> Int {
  var lo = 0
  var hi = array.count
  while lo < hi {
    let mid = (lo + hi) >> 1
    if array[mid] < value { lo = mid + 1 } else { hi = mid }
  }
  return lo
}
