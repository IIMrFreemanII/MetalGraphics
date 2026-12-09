import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsCore

/// Every window's frames as they end, gathered for the Frame Stats page: a lock-guarded buffer
/// the windows' threads write (through `AutomationFrameStats.frameSink`) and the page drains ten
/// times a second. Also what `framestats.*` reads and the pause it sets.
final class FrameStatsModel: @unchecked Sendable {
  static let shared = FrameStatsModel()

  struct Sample: Sendable {
    var frames = 0
    var drawn = 0
    var wakes = 0
    var totalMilliseconds = 0.0
    var maxMilliseconds = 0.0
    /// The frames that were the first after the window was idle: each waits for the GPU to clock
    /// up (15–35 ms). Left out while other frames ran; alone (an idle app, where the page's own
    /// redraws are all wakes) they are what the window spent.
    var wakeTotalMilliseconds = 0.0
    var wakeMaxMilliseconds = 0.0
    var averageMilliseconds: Double {
      if self.frames > self.wakes { return self.totalMilliseconds / Double(self.frames - self.wakes) }
      return self.wakes > 0 ? self.wakeTotalMilliseconds / Double(self.wakes) : 0
    }
    var slowestMilliseconds: Double { self.frames > self.wakes ? self.maxMilliseconds : self.wakeMaxMilliseconds }
  }

  private let lock = NSLock()
  private var pending = Sample()
  private var lastSample = Sample()
  private var sampleCount = 0
  private var isPaused = false
  private var resume: (@Sendable () -> Void)?

  /// Counts every window's frames from now on: call before the first window opens.
  static func install() {
    AutomationFrameStats.isRecording = true
    AutomationFrameStats.frameSink = { ms, drawn, waking in FrameStatsModel.shared.add(ms, drawn: drawn, waking: waking) }
  }

  func add(_ milliseconds: Double, drawn: Bool, waking: Bool) {
    self.lock.withLock {
      self.pending.frames += 1
      if drawn { self.pending.drawn += 1 }
      if waking {
        self.pending.wakes += 1
        self.pending.wakeTotalMilliseconds += milliseconds
        self.pending.wakeMaxMilliseconds = max(self.pending.wakeMaxMilliseconds, milliseconds)
        return
      }
      self.pending.totalMilliseconds += milliseconds
      self.pending.maxMilliseconds = max(self.pending.maxMilliseconds, milliseconds)
    }
  }

  /// What arrived since the last call, starting over.
  func drain() -> Sample {
    self.lock.withLock {
      defer { self.pending = Sample() }
      self.lastSample = self.pending
      self.sampleCount += 1
      return self.pending
    }
  }

  var paused: Bool { self.lock.withLock { self.isPaused } }

  /// Pauses or resumes sampling; a resume wakes the page on its thread.
  func setPaused(_ paused: Bool) {
    let resume = self.lock.withLock { () -> (@Sendable () -> Void)? in
      let was = self.isPaused
      self.isPaused = paused
      return was && !paused ? self.resume : nil
    }
    resume?()
  }

  /// How the page is woken from another thread, while it is shown.
  func attach(_ resume: (@Sendable () -> Void)?) { self.lock.withLock { self.resume = resume } }

  var inspect: AutomationValue {
    self.lock.withLock {
      [
        "paused": .bool(self.isPaused), "samples": .number(Double(self.sampleCount)), "attached": .bool(self.resume != nil),
        "last": [
          "frames": .number(Double(self.lastSample.frames)), "drawn": .number(Double(self.lastSample.drawn)),
          "averageMilliseconds": .number(self.lastSample.averageMilliseconds), "maxMilliseconds": .number(self.lastSample.slowestMilliseconds), "wakes": .number(Double(self.lastSample.wakes)),
        ],
      ]
    }
  }
}

/// The Frame Stats page: the app's own frames plotted live with the chart library. Frame time
/// (average and slowest per tenth of a second) against the 60 Hz budget, frames drawn and not
/// drawn per sample, and frames per second on a gauge, over the last 30 seconds.
///
/// While shown and not paused it samples ten times a second, and each sample redraws the
/// charts: the page keeps the window drawing at 10 Hz, which the numbers include. Paused, or on
/// another page, it costs nothing and the window goes idle.
final class FrameStatsDemo: SingleChildElement, WakeTarget {
  static let interval = 0.1
  static let window = 30.0

  let average = ChartSeriesStore(name: "Average", capacity: 600)
  let slowest = ChartSeriesStore(name: "Slowest", capacity: 600)
  let drawn = ChartSeriesStore(name: "Drawn", capacity: 600)
  let idle = ChartSeriesStore(name: "Not drawn", capacity: 600)
  private let gauge = Gauge(value: 0, in: 0...120, style: .radial, thresholds: [], label: "fps")
  private let pausedToggle: Toggle
  private weak var context: UIContext?
  private var elapsed = 0.0

  override init() {
    let model = FrameStatsModel.shared
    let toggle = Toggle("Pause sampling", isOn: model.paused) { paused in model.setPaused(paused) }
    self.pausedToggle = toggle
    super.init()
    var timeConfig = ChartConfig()
    timeConfig.xDomain = .follow(Self.window)
    let time = Chart {
      AreaMark(self.slowest).opacity(0.18)
      LineMark(self.average)
      LineMark(self.slowest).lineWidth(1)
      RuleMark(y: 1000.0 / 60, label: "60 Hz")
    }
    .chartXScale(.linear, domain: .follow(Self.window))
    .chartLegend(.top)
    .chartInteractions(.hover)
    .chartAnimation(0)
    .chartValueSuffix(" ms")
    .chartTitle("Frame time")
    let frames = Chart {
      BarMark(self.drawn, stacking: .stacked, width: Self.interval).cornerRadius(0)
      BarMark(self.idle, stacking: .stacked, width: Self.interval).cornerRadius(0)
    }
    .chartXScale(.linear, domain: .follow(Self.window))
    .chartLegend(.top)
    .chartInteractions(.hover)
    .chartAnimation(0)
    .chartTitle("Frames")
    self.child = VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 16) {
        Text("Frame Stats").font(ThemeTypography.standard.title2)
        Spacer()
        toggle.fixedSize()
      }
      Text("Every window's frames, sampled ten times a second; the page's own redraws are in them.")
        .font(ThemeTypography.standard.footnote).foregroundColor(.secondaryLabel)
      HStack(alignment: .top, spacing: 12) {
        time.frame(height: 220)
        self.gauge.frame(width: 160)
      }
      frames.frame(height: 160)
    }
  }

  override func mount(_ context: UIContext) {
    self.context = context
    let executor = ThreadState.current.executor
    nonisolated(unsafe) let page = self
    FrameStatsModel.shared.attach { executor.post { page.resume() } }
    context.requestWake(at: context.clock() + Self.interval, for: self)
  }

  override func unmount(_ context: UIContext) {
    FrameStatsModel.shared.attach(nil)
    context.cancelWake(for: self)
    self.context = nil
  }

  private func resume() {
    guard let context = self.context else { return }
    context.requestWake(at: context.clock() + Self.interval, for: self)
  }

  func wake(_ context: UIContext, now: Double) {
    guard !FrameStatsModel.shared.paused else { return }
    let sample = FrameStatsModel.shared.drain()
    self.elapsed += Self.interval
    self.average.append(x: self.elapsed, y: sample.averageMilliseconds)
    self.slowest.append(x: self.elapsed, y: sample.slowestMilliseconds)
    self.drawn.append(x: self.elapsed, y: Double(sample.drawn))
    self.idle.append(x: self.elapsed, y: Double(sample.frames - sample.drawn))
    self.gauge.setValue((Double(sample.drawn) / Self.interval).rounded(), context)
    context.requestWake(at: now + Self.interval, for: self)
  }
}

/// `framestats.inspect` and `framestats.pause`: the page's model, on the main actor.
enum FrameStatsAutomation {
  @MainActor static var commands: [String: AutomationHost.Command] {
    [
      "framestats.inspect": { _ in FrameStatsModel.shared.inspect },
      "framestats.pause": { a in
        guard let paused = a["paused"].bool else { throw AutomationError("invalid_argument", "framestats.pause needs paused: true or false.") }
        FrameStatsModel.shared.setPaused(paused)
        await AutomationHost.settle()
        return FrameStatsModel.shared.inspect
      },
    ]
  }
}
