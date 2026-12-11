import Foundation
import os
import ProfilerRuntime

/// What a probed thread does in the app: runs the UI (SwiftUI's main thread, a MetalGraphics
/// window's thread), or hosts it (MetalGraphics' main thread, which handles AppKit).
public enum ThreadRole: String, Codable, Sendable {
  case ui
  case host
}

/// Drives and measures one thread with a run loop, the same way in both apps.
///
/// - A run-loop timer fires `BenchSpec.ticksPerSecond` times a second and calls the scenario's
///   step: the driver. A thread busy past a tick fires it late, so the gaps between ticks show
///   the frames the thread missed.
/// - Two run-loop observers time when the thread sleeps and wakes, so each tick also records how
///   long the thread was busy since the last one: its work per frame, waits included.
/// - Each tick reads the thread's own CPU time (`thread_info`): its work per frame, waits not
///   included.
///
/// Made, started and stopped on the thread it probes. Samples count only while the run is
/// measuring (`BenchRun`), and are read under a lock from the main thread.
public final class ThreadProbe: @unchecked Sendable {
  public let name: String
  public let role: ThreadRole
  private let thread: thread_t
  let runLoop: CFRunLoop
  private var timer: CFRunLoopTimer?
  private var observers: [CFRunLoopObserver] = []
  private let step: ((Int) -> Void)?
  private let isMeasuring: @Sendable () -> Bool
  private let isDriving: @Sendable () -> Bool
  private let signposter: OSSignposter

  /// When the thread last woke, or 0 while it sleeps.
  private var wokeAt: UInt64
  private var busyTotal: UInt64 = 0
  private var lastTick: UInt64 = 0
  private var lastBusy: UInt64 = 0
  private var lastCPU: Double = 0
  private var tick = 0

  private let lock = NSLock()
  private var intervals: [Double] = []
  private var busy: [Double] = []
  private var cpu: [Double] = []

  init(name: String, role: ThreadRole, step: ((Int) -> Void)?, signposter: OSSignposter,
       isMeasuring: @escaping @Sendable () -> Bool, isDriving: @escaping @Sendable () -> Bool) {
    self.name = name
    self.role = role
    self.step = step
    self.signposter = signposter
    self.isMeasuring = isMeasuring
    self.isDriving = isDriving
    self.thread = pthread_mach_thread_np(pthread_self())
    self.runLoop = CFRunLoopGetCurrent()
    self.wokeAt = Clock.now()
    let capacity = 60 * 120
    self.intervals.reserveCapacity(capacity)
    self.busy.reserveCapacity(capacity)
    self.cpu.reserveCapacity(capacity)
  }

  /// Starts observing, and with `timer` the ticks too. On the probed thread.
  func start(timer withTimer: Bool) {
    let probe = self
    // First of all observers on waking, last of all before sleeping: the busy span covers every
    // other observer's work, Core Animation's commit included.
    let woke = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { _, _ in
      probe.wokeAt = Clock.now()
    }
    let sleeps = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
      if probe.wokeAt != 0 {
        probe.busyTotal &+= Clock.now() &- probe.wokeAt
        probe.wokeAt = 0
      }
    }
    for observer in [woke, sleeps].compactMap({ $0 }) {
      CFRunLoopAddObserver(self.runLoop, observer, .commonModes)
      self.observers.append(observer)
    }
    self.lastTick = Clock.now()
    self.lastCPU = self.threadCPUMilliseconds()
    guard withTimer else { return }
    let period = 1 / BenchSpec.ticksPerSecond
    let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + period, period, 0, 0) { _ in
      probe.fire()
    }
    self.timer = timer
    CFRunLoopAddTimer(self.runLoop, timer, .commonModes)
  }

  /// Stops the timer and observers. On the probed thread.
  func stop() {
    if let timer = self.timer { CFRunLoopTimerInvalidate(timer) }
    self.timer = nil
    for observer in self.observers { CFRunLoopObserverInvalidate(observer) }
    self.observers.removeAll()
  }

  private func fire() {
    let now = Clock.now()
    let busyNow = self.busyTotal &+ (self.wokeAt == 0 ? 0 : now &- self.wokeAt)
    let cpuNow = self.threadCPUMilliseconds()
    if self.isMeasuring() {
      let interval = Clock.milliseconds(now &- self.lastTick)
      let busy = Clock.milliseconds(busyNow &- self.lastBusy)
      let cpu = cpuNow - self.lastCPU
      self.lock.lock()
      self.intervals.append(interval)
      self.busy.append(busy)
      self.cpu.append(cpu)
      self.lock.unlock()
    }
    self.lastTick = now
    self.lastBusy = busyNow
    self.lastCPU = cpuNow
    if let step = self.step, self.isDriving() {
      let state = self.signposter.beginInterval("step")
      // A zone in a profiling build (`BenchCapture`), nothing otherwise: the same in every app.
      Profiler.zone("driver") { step(self.tick) }
      self.signposter.endInterval("step", state)
      self.tick += 1
    }
  }

  private func threadCPUMilliseconds() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_info(self.thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return 0 }
    let user = Double(info.user_time.seconds) * 1000 + Double(info.user_time.microseconds) / 1000
    let system = Double(info.system_time.seconds) * 1000 + Double(info.system_time.microseconds) / 1000
    return user + system
  }

  /// What the probe measured. From any thread.
  func report() -> ThreadReport {
    self.lock.lock()
    let intervals = self.intervals
    let busy = self.busy
    let cpu = self.cpu
    self.lock.unlock()
    let period = 1000 / BenchSpec.ticksPerSecond
    var missed = 0
    var hitches = 0
    for interval in intervals {
      let frames = Int((interval / period).rounded())
      missed += Swift.max(frames - 1, 0)
      if interval > 1.5 * period { hitches += 1 }
    }
    return ThreadReport(
      name: self.name, role: self.role, ticks: intervals.count, missedTicks: missed, lateTicks: hitches,
      tickIntervalMs: Summary(intervals), busyPerTickMs: Summary(busy), cpuPerTickMs: Summary(cpu),
      busyTotalMs: busy.reduce(0, +), cpuTotalMs: cpu.reduce(0, +)
    )
  }
}

/// One probed thread's results.
public struct ThreadReport: Codable, Equatable, Sendable {
  public var name: String
  public var role: ThreadRole
  /// Ticks counted while measuring: about duration × 60 for a thread that kept up.
  public var ticks: Int
  /// Ticks that never fired because the thread was busy: the sum, over each gap, of the whole
  /// periods it spans past the first.
  public var missedTicks: Int
  /// Gaps over 1.5 periods (25 ms): each a hitch the thread caused.
  public var lateTicks: Int
  public var tickIntervalMs: Summary
  /// How long the thread was awake between ticks: its frame's work, waits included.
  public var busyPerTickMs: Summary
  /// The thread's CPU time between ticks.
  public var cpuPerTickMs: Summary
  public var busyTotalMs: Double
  public var cpuTotalMs: Double
}
