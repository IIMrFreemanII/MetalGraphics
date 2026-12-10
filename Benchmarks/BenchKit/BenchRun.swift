import AppKit
import Foundation
import os
import Synchronization

/// One benchmark run, the same in both apps: wait for the first frame, warm up, measure for
/// `duration`, stop the driver, check how quiet the app gets, write the result, exit.
///
/// The app starts it first thing in `main`, on the main thread (`start(app:options:)`), then:
/// - calls `contentWillBuild()` when it begins building its root content, and
///   `firstFrameDrawn()` once the first frame is done;
/// - attaches a `ThreadProbe` on every thread that runs UI, and on its host thread if that is
///   another one, passing the scenario's step to the thread that drives it;
/// - MetalGraphics also hands every frame's time to `recordFrame`.
///
/// Everything here may be called from any thread unless it says otherwise.
public final class BenchRun: @unchecked Sendable {
  /// The run under way. Set once by `start`, before any window opens.
  public nonisolated(unsafe) private(set) static var current: BenchRun?

  public let app: String
  public let options: BenchOptions
  public let signposter = OSSignposter(subsystem: "com.metalgraphics.bench", category: .pointsOfInterest)

  private let measuring = Atomic<Bool>(false)
  private let driving = Atomic<Bool>(true)
  private let lock = NSLock()
  private var probes: [ThreadProbe] = []
  private var frames: [Double] = []
  private var drawnFrames = 0
  private var wakes = 0
  private var contentStart: UInt64?
  private var firstFrame: UInt64?
  private let processStart: Date
  private var measureState: OSSignpostIntervalState?
  private var before = ProcessSnapshot.zero
  private var windowServerBefore: Double?
  private var worstThermal = ProcessInfo.ThermalState.nominal
  /// Held for the whole run: see `start`.
  private var activity: NSObjectProtocol?
  private var thermalTimer: Timer?
  /// Makes new windows unobtrusive in a quiet run, until measuring begins.
  private var quietTimer: Timer?
  private var notes: [String] = []
  /// Seconds while measuring that a window of the app was hidden: covered, minimised, or on a
  /// display that slept or locked. MetalGraphics stops drawing a hidden window, so such a run
  /// measures nothing.
  private var hiddenSamples = 0
  private var maxLoad = 0.0

  private init(app: String, options: BenchOptions) {
    self.app = app
    self.options = options
    self.processStart = ProcessSnapshot.processStartDate() ?? Date()
    self.frames.reserveCapacity(60 * 120 * max(options.windows, 1))
  }

  /// Starts the run for this process. On the main thread, before any window opens.
  @MainActor @discardableResult
  public static func start(app: String, options: BenchOptions) -> BenchRun {
    let run = BenchRun(app: app, options: options)
    Self.current = run
    // A quiet run's app is a background accessory, whose threads macOS often keeps on the
    // efficiency cores, several times slower than where the app in front runs. Saying the work
    // is latency-critical makes the performance cores likelier; runs that still land on the
    // efficiency cores are marked invalid in `write`, and `run.py` repeats them.
    run.activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .latencyCritical], reason: "benchmark run"
    )
    if options.quiet.isQuiet {
      run.quietTimer = BenchWindows.keepQuiet(options.quiet)
      run.note("quiet: \(options.quiet.rawValue) windows")
    }
    // Nothing should take a minute to draw its first frame.
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
      if run.lock.withLock({ run.firstFrame == nil }) {
        run.finish(error: "no first frame within 60 s")
      }
    }
    return run
  }

  /// Whether samples count now: from the end of the warm-up to the end of `duration`.
  public var isMeasuring: Bool { self.measuring.load(ordering: .relaxed) }

  /// Whether the driver's steps run: until the measured span ends.
  public var isDriving: Bool { self.driving.load(ordering: .relaxed) }

  // MARK: The app's calls

  /// The app begins building its root content. Only the first call counts.
  public func contentWillBuild() {
    self.lock.withLock {
      if self.contentStart == nil { self.contentStart = Clock.now() }
    }
  }

  /// The first frame is done. Only the first call counts; it starts the warm-up.
  public func firstFrameDrawn() {
    let isFirst = self.lock.withLock {
      guard self.firstFrame == nil else { return false }
      self.firstFrame = Clock.now()
      return true
    }
    guard isFirst else { return }
    self.signposter.emitEvent("first frame")
    DispatchQueue.main.asyncAfter(deadline: .now() + self.options.warmup) {
      MainActor.assumeIsolated { self.beginMeasuring() }
    }
  }

  /// Attaches a probe to the calling thread, which must run a run loop. `step`, if any, is called
  /// on every tick with the tick's number while the run drives. A static scenario's probes start
  /// no timer: their thread is meant to sleep.
  @discardableResult
  public func attachProbe(name: String, role: ThreadRole, step: ((Int) -> Void)? = nil) -> ThreadProbe {
    let probe = ThreadProbe(
      name: name, role: role, step: step, signposter: self.signposter,
      isMeasuring: { [weak self] in self?.isMeasuring ?? false },
      isDriving: { [weak self] in self?.isDriving ?? false }
    )
    probe.start(timer: self.options.scenario != .staticTree)
    self.lock.withLock { self.probes.append(probe) }
    return probe
  }

  /// One MetalGraphics frame ended, on its window's thread. A frame that woke an idle window
  /// counts like any other: a driver that changes something every tick wakes the window every
  /// tick when nothing animates in between, and those frames are the scenario's whole cost.
  public func recordFrame(milliseconds: Double, drawn: Bool, waking: Bool) {
    if drawn { self.firstFrameDrawn() }
    guard self.isMeasuring else { return }
    self.lock.withLock {
      if waking { self.wakes += 1 }
      self.frames.append(milliseconds)
      if drawn { self.drawnFrames += 1 }
    }
  }

  /// Adds a line to the result's notes: anything that makes this run unlike the others.
  public func note(_ text: String) {
    self.lock.withLock { self.notes.append(text) }
  }

  // MARK: The timeline, on the main thread

  /// Called on the main thread as the measured period begins, and as it ends (before the results
  /// are written): where an app starts and stops a profiler recording.
  public var onMeasuringStarted: (() -> Void)?
  public var onMeasuringEnded: (() -> Void)?

  @MainActor private func beginMeasuring() {
    self.onMeasuringStarted?()
    self.quietTimer?.invalidate()
    self.quietTimer = nil
    self.windowServerBefore = WindowServer.cpuMilliseconds()
    self.before = ProcessSnapshot.now()
    self.worstThermal = ProcessInfo.processInfo.thermalState
    self.thermalTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.sample() }
    }
    self.measureState = self.signposter.beginInterval("measure")
    self.measuring.store(true, ordering: .relaxed)
    DispatchQueue.main.asyncAfter(deadline: .now() + self.options.duration) {
      MainActor.assumeIsolated { self.endMeasuring() }
    }
  }

  /// Once a second while measuring: how warm the Mac is, whether every window shows, and how
  /// busy the rest of the system is.
  @MainActor private func sample() {
    let state = ProcessInfo.processInfo.thermalState
    if state.rawValue > self.worstThermal.rawValue { self.worstThermal = state }
    let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0.frame.width >= 300 }
    if windows.isEmpty || windows.contains(where: { !$0.occlusionState.contains(.visible) }) {
      self.hiddenSamples += 1
      if self.hiddenSamples == 1 {
        let all = NSApp.windows.map { w in
          "\(type(of: w)) vis=\(w.isVisible) occ=\(w.occlusionState.rawValue) frame=\(Int(w.frame.minX)),\(Int(w.frame.minY)),\(Int(w.frame.width))x\(Int(w.frame.height)) alpha=\(w.alphaValue) level=\(w.level.rawValue)"
        }
        self.note("hidden windows: " + all.joined(separator: " | "))
      }
    }
    var load = [0.0, 0.0, 0.0]
    if getloadavg(&load, 3) > 0 { self.maxLoad = max(self.maxLoad, load[0]) }
  }

  @MainActor private func endMeasuring() {
    self.onMeasuringEnded?()
    self.measuring.store(false, ordering: .relaxed)
    self.driving.store(false, ordering: .relaxed)
    let after = ProcessSnapshot.now()
    let windowServerAfter = WindowServer.cpuMilliseconds()
    if let state = self.measureState { self.signposter.endInterval("measure", state) }
    self.thermalTimer?.invalidate()
    let probes = self.lock.withLock { self.probes }
    let threads = probes.map { $0.report() }
    // Stop every probe's timer on its own thread, so the quiet span below hears only the app.
    for probe in probes { probe.stopOnItsThread() }
    let measured = (before: self.before, after: after)
    let windowServer: Double? =
      if let start = self.windowServerBefore, let end = windowServerAfter { end - start } else { nil }
    // A second for what the last step started to settle, such as a scroll indicator fading out.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
      let quietStart = ProcessSnapshot.now()
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        MainActor.assumeIsolated {
          let quietEnd = ProcessSnapshot.now()
          self.write(threads: threads, measured: measured, windowServerMs: windowServer, quiet: (quietStart, quietEnd))
          exit(0)
        }
      }
    }
  }

  @MainActor private func write(threads: [ThreadReport], measured: (before: ProcessSnapshot, after: ProcessSnapshot),
                                windowServerMs: Double?, quiet: (ProcessSnapshot, ProcessSnapshot)) {
    let (frames, drawn, wakes, contentStart, firstFrame, notes) = self.lock.withLock {
      (self.frames, self.drawnFrames, self.wakes, self.contentStart, self.firstFrame, self.notes)
    }
    let wall = measured.after.wallSeconds - measured.before.wallSeconds
    let quietWall = quiet.1.wallSeconds - quiet.0.wallSeconds
    var result = BenchResult(app: self.app, options: self.options)
    result.machine = .current()
    if let firstFrame {
      result.launchToFirstFrameMs = Date(timeIntervalSinceNow: -Clock.milliseconds(Clock.now() &- firstFrame) / 1000)
        .timeIntervalSince(self.processStart) * 1000
      if let contentStart, firstFrame >= contentStart {
        result.contentToFirstFrameMs = Clock.milliseconds(firstFrame - contentStart)
      }
    }
    result.process = ProcessReport(
      cpuMs: measured.after.cpuMs - measured.before.cpuMs,
      cpuPercent: wall > 0 ? (measured.after.cpuMs - measured.before.cpuMs) / (wall * 10) : 0,
      footprintMB: measured.after.footprintMB,
      peakFootprintMB: measured.after.peakFootprintMB,
      quietCpuPercent: quietWall > 0 ? (quiet.1.cpuMs - quiet.0.cpuMs) / (quietWall * 10) : 0,
      windowServerCpuMs: windowServerMs,
      windowServerCpuPercent: windowServerMs.map { wall > 0 ? $0 / (wall * 10) : 0 }
    )
    result.threads = threads
    if self.app == "metalgraphics" {
      result.frames = FrameReport(count: frames.count, drawn: drawn, wakes: wakes, ms: Summary(frames))
    }
    result.thermal = Self.name(self.worstThermal)
    result.valid = self.worstThermal == .nominal || self.worstThermal == .fair
    result.loadAverage = self.maxLoad
    var allNotes = notes
    if self.hiddenSamples > 0 {
      result.valid = false
      allNotes.append("a window was hidden for \(self.hiddenSamples) s while measuring (covered, minimised, or the display slept or locked)")
    }
    let cores = CoreUsage(measured.before.cores, measured.after.cores)
    result.process.performanceCoreShare = cores?.performanceShare
    result.process.performanceClockGHz = cores?.performanceClockGHz
    result.process.efficiencyClockGHz = cores?.efficiencyClockGHz
    // Only a run busy enough for it to matter: an idle one (s1) does almost nothing anywhere.
    if let share = cores?.performanceShare, result.process.cpuMs >= CoreUsage.minimumCpuMs,
       share < CoreUsage.minimumPerformanceShare {
      result.valid = false
      allNotes.append(String(
        format: "ran mostly on the efficiency cores: %.0f%% of its CPU time on performance cores (%@)",
        share * 100, CoreUsage.efficiencyCoreNote
      ))
    }
    result.notes = allNotes
    self.emit(result)
  }

  /// Writes a result that says what went wrong, and exits.
  public func finish(error: String) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        var result = BenchResult(app: self.app, options: self.options)
        result.machine = .current()
        result.valid = false
        result.error = error
        self.emit(result)
        exit(3)
      }
    }
  }

  @MainActor private func emit(_ result: BenchResult) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(result) else { return }
    if let out = self.options.out {
      let url = URL(fileURLWithPath: out)
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? data.write(to: url)
    } else {
      FileHandle.standardOutput.write(data)
      FileHandle.standardOutput.write(Data("\n".utf8))
    }
  }

  private static func name(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: "nominal"
    case .fair: "fair"
    case .serious: "serious"
    case .critical: "critical"
    @unknown default: "unknown"
    }
  }
}

extension ThreadProbe {
  /// Stops the probe on the thread it probes, from any thread.
  func stopOnItsThread() {
    let probe = self
    CFRunLoopPerformBlock(self.runLoop, CFRunLoopMode.commonModes.rawValue) { probe.stop() }
    CFRunLoopWakeUp(self.runLoop)
  }
}

// MARK: The result

/// One run's result, as `run.py` reads it.
public struct BenchResult: Codable, Sendable {
  public var schema = 1
  public var app: String
  public var scenario: String
  public var n: Int
  public var windows: Int
  public var variant: String
  public var duration: Double
  public var warmup: Double
  public var machine = Machine(model: "", cpu: "", os: "", displayHz: 0)
  /// From the process's start to its first frame done.
  public var launchToFirstFrameMs: Double?
  /// From the app beginning to build its root content to its first frame done.
  public var contentToFirstFrameMs: Double?
  public var process = ProcessReport(cpuMs: 0, cpuPercent: 0, footprintMB: 0, peakFootprintMB: 0, quietCpuPercent: 0)
  public var threads: [ThreadReport] = []
  /// MetalGraphics only: every frame's time on its window's thread, from the library itself.
  public var frames: FrameReport?
  /// The warmest the Mac got while measuring.
  public var thermal = "nominal"
  /// False when the Mac warmed past `fair`, a window was hidden while measuring, or the run
  /// failed; `notes` says which.
  public var valid = true
  /// The highest one-minute load average seen while measuring: other work on the Mac.
  public var loadAverage: Double?
  public var notes: [String] = []
  public var error: String?

  public init(app: String, options: BenchOptions) {
    self.app = app
    self.scenario = options.scenario.rawValue
    self.n = options.n
    self.windows = options.windows
    self.variant = options.variant
    self.duration = options.duration
    self.warmup = options.warmup
  }
}

public struct Machine: Codable, Sendable {
  public var model: String
  public var cpu: String
  public var os: String
  public var displayHz: Int

  @MainActor static func current() -> Machine {
    Machine(
      model: sysctlString("hw.model"), cpu: sysctlString("machdep.cpu.brand_string"),
      os: ProcessInfo.processInfo.operatingSystemVersionString,
      displayHz: NSScreen.main?.maximumFramesPerSecond ?? 0
    )
  }
}

public struct ProcessReport: Codable, Sendable {
  /// The process's CPU time while measuring, all threads.
  public var cpuMs: Double
  /// That over the measured span: 100 is one core busy throughout.
  public var cpuPercent: Double
  public var footprintMB: Double
  public var peakFootprintMB: Double
  /// CPU percent over the 1 s that starts 1 s after the driver stopped: about 0 for an app that
  /// goes idle (animations that run forever keep it up).
  public var quietCpuPercent: Double
  /// WindowServer's CPU time and percent over the same span: what Core Animation's render server
  /// did for every app on screen, this one mostly. Nil when `ps` could not tell (10 ms steps).
  public var windowServerCpuMs: Double? = nil
  public var windowServerCpuPercent: Double? = nil
  /// The part of `cpuMs` spent on performance cores, 0...1. Nil where the kernel does not say.
  public var performanceCoreShare: Double? = nil
  /// Average clock while on performance cores, and on efficiency cores, in GHz.
  public var performanceClockGHz: Double? = nil
  public var efficiencyClockGHz: Double? = nil
}

public struct FrameReport: Codable, Sendable {
  public var count: Int
  public var drawn: Int
  /// How many of `count` were the first after an idle window (a driven scenario with nothing
  /// animating wakes it every tick).
  public var wakes: Int
  public var ms: Summary
}

/// WindowServer's CPU time, which only `ps` (set-uid) may read for another user's process.
enum WindowServer {
  /// Its total CPU milliseconds so far, or nil.
  static func cpuMilliseconds() -> Double? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-axo", "time=,comm="]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let line = String(decoding: data, as: UTF8.self).split(separator: "\n").first { $0.hasSuffix("/WindowServer") }
    guard let field = line?.split(separator: " ", omittingEmptySubsequences: true).first else { return nil }
    return parse(String(field))
  }

  /// `[[hh:]mm:]ss.cc` as milliseconds.
  static func parse(_ text: String) -> Double? {
    var total = 0.0
    for part in text.split(separator: ":") {
      guard let value = Double(part) else { return nil }
      total = total * 60 + value
    }
    return total * 1000
  }
}

struct ProcessSnapshot {
  var wallSeconds: Double
  var cpuMs: Double
  var footprintMB: Double
  var peakFootprintMB: Double
  var cores: CoreCounters? = nil

  static let zero = ProcessSnapshot(wallSeconds: 0, cpuMs: 0, footprintMB: 0, peakFootprintMB: 0)

  static func now() -> ProcessSnapshot {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000
      + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    let megabyte = 1024.0 * 1024.0
    return ProcessSnapshot(
      wallSeconds: Clock.milliseconds(Clock.now()) / 1000, cpuMs: cpu,
      footprintMB: result == KERN_SUCCESS ? Double(info.phys_footprint) / megabyte : 0,
      peakFootprintMB: result == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / megabyte : 0,
      cores: CoreCounters.now()
    )
  }

  /// When the kernel started this process.
  static func processStartDate() -> Date? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.size
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
    let start = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
  }
}

func sysctlString(_ name: String) -> String {
  var size = 0
  guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
  var buffer = [CChar](repeating: 0, count: size)
  guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
  return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// The process's CPU time and cycles, all of it and the part on performance cores, from the
/// kernel (`proc_pid_rusage`, `RUSAGE_INFO_V6`).
struct CoreCounters {
  var cpuNs: Double
  var performanceCpuNs: Double
  var cycles: Double
  var performanceCycles: Double

  static func now() -> CoreCounters? {
    var info = rusage_info_v6()
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
    }
    guard status == 0 else { return nil }
    var base = mach_timebase_info_data_t()
    mach_timebase_info(&base)
    let ns = Double(base.numer) / Double(base.denom)
    return CoreCounters(
      cpuNs: Double(info.ri_user_time + info.ri_system_time) * ns,
      performanceCpuNs: Double(info.ri_user_ptime + info.ri_system_ptime) * ns,
      cycles: Double(info.ri_cycles), performanceCycles: Double(info.ri_pcycles)
    )
  }
}

/// Where the measured span ran: the share on performance cores, and the clocks on each kind.
struct CoreUsage {
  /// Below this share on performance cores a run is invalid: it measured the efficiency cores.
  static let minimumPerformanceShare = 0.5
  /// Runs with less CPU time than this are not judged.
  static let minimumCpuMs = 50.0
  static let efficiencyCoreNote =
    "macOS often keeps a background app there, several times slower; run.py repeats such runs"

  var performanceShare: Double
  var performanceClockGHz: Double?
  var efficiencyClockGHz: Double?

  init?(_ before: CoreCounters?, _ after: CoreCounters?) {
    guard let before, let after else { return nil }
    let cpu = after.cpuNs - before.cpuNs
    guard cpu > 0 else { return nil }
    let pCpu = after.performanceCpuNs - before.performanceCpuNs
    let pCycles = after.performanceCycles - before.performanceCycles
    let eCpu = cpu - pCpu
    let eCycles = (after.cycles - before.cycles) - pCycles
    self.performanceShare = min(max(pCpu / cpu, 0), 1)
    self.performanceClockGHz = pCpu > 1e6 ? pCycles / pCpu : nil
    self.efficiencyClockGHz = eCpu > 1e6 ? eCycles / eCpu : nil
  }
}
