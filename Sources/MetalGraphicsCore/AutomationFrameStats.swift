import Foundation

/// A window's frames since automation last asked (`perf`): how many ran and were drawn, and
/// their time on the window's thread, from input to the drawable (GPU wait included).
/// Written by the window's frames and read by automation, both on the window's thread.
package final class AutomationFrameStats {
  /// Whether windows made from now on count their frames: in an app launched for automation,
  /// or a test that turns it on.
  package nonisolated(unsafe) static var isRecording = ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_MODE"] != nil

  /// Hears every counted frame as it ends: its milliseconds, whether it was drawn, and whether
  /// it was the first after the window was idle. Called on the window's thread, so windows call
  /// it at once from their threads. For the benchmarks (`Benchmarks/`), which set it, with
  /// `isRecording`, before any window opens; nil, it costs a frame one check.
  package nonisolated(unsafe) static var frameSink: (@Sendable (_ milliseconds: Double, _ drawn: Bool, _ waking: Bool) -> Void)?

  package struct Report: Sendable {
    package var frames = 0
    package var drawn = 0
    package var totalMilliseconds = 0.0
    package var maxMilliseconds = 0.0
    /// Frames over a 60 Hz display's 16.7 ms, not counting the first after the window was idle.
    package var slow = 0
    /// Frames that were the first drawn after the window was idle, and the longest of them. Each
    /// waits for the GPU to clock up again, and takes some 15–35 ms whatever it draws.
    package var wakes = 0
    package var wakeMaxMilliseconds = 0.0
  }

  private var report = Report()
  private let millisecondsPerTick: Double

  package init() {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    self.millisecondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1_000_000
  }

  package func add(since start: UInt64, drawn: Bool, waking: Bool = false) {
    let milliseconds = Double(mach_absolute_time() - start) * self.millisecondsPerTick
    Self.frameSink?(milliseconds, drawn, waking)
    self.report.frames += 1
    if drawn { self.report.drawn += 1 }
    if waking {
      self.report.wakes += 1
      self.report.wakeMaxMilliseconds = max(self.report.wakeMaxMilliseconds, milliseconds)
      return
    }
    self.report.totalMilliseconds += milliseconds
    self.report.maxMilliseconds = max(self.report.maxMilliseconds, milliseconds)
    if milliseconds > 1000.0 / 60 { self.report.slow += 1 }
  }

  /// What was counted since the last call, starting over.
  package func take() -> Report {
    defer { self.report = Report() }
    return self.report
  }
}
