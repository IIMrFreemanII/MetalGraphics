import CoreFoundation
import Foundation
import ProfilerRuntime

/// `--capture PATH`: a profiler recording (`.mgtrace`) of the measured period, the same way in
/// all three apps: stack samples of the sampled threads at `--sample-hz`, allocations, and the
/// frames and zones the app reports. Needs a build made with `MG_PROFILER=1`; in any other
/// build it notes that and records nothing.
///
/// The MetalGraphics apps report their frames and zones from the library. SwiftUI reports none,
/// so `markRunLoopFrames` stands in: one frame per wake of the main thread, with a `commit`
/// zone around Core Animation's commit.
public enum BenchCapture {
  /// Samples per second when `--sample-hz` is not given. A 0.4 ms frame at 60 Hz gets about
  /// 100 samples a second at 4 kHz.
  public static let defaultHz = 4000

  /// Sets up the recording, if the options ask for one. Call before the measured period starts.
  public static func install(run: BenchRun, options: BenchOptions) {
    guard let path = options.capture else { return }
    guard Profiler.isCompiledIn else {
      FileHandle.standardError.write(Data("--capture needs a profiling build (MG_PROFILER=1); no capture written\n".utf8))
      run.note("--capture ignored: not a profiling build")
      return
    }
    let hz = options.sampleHz ?? defaultHz
    let allocations = options.captureAllocations
    if hz > 0 { ProfilerSampler.install() }
    if allocations { ProfilerAllocations.install() }
    run.onMeasuringStarted = {
      do {
        let sink = try ProfilerFileSink(url: URL(fileURLWithPath: path))
        ProfilerRecorder.shared.start(sink: sink, options: .init(
          sampler: hz > 0, samplerHz: max(hz, 1), allocations: allocations, trees: options.captureTrees))
      } catch {
        FileHandle.standardError.write(Data("--capture: cannot write \(path): \(error)\n".utf8))
      }
    }
    run.onMeasuringEnded = { ProfilerRecorder.shared.stop() }
    run.note(hz > 0 ? "capture at \(hz) Hz" + (allocations ? "" : ", no allocations") : "capture without samples" + (allocations ? "" : " or allocations"))
  }

  /// Order of Core Animation's commit observer on the main run loop (`kCFRunLoopBeforeWaiting`
  /// and `kCFRunLoopExit`, order 2 000 000): the `commit` zone opens just before it and closes
  /// just after.
  static let commitOrder: CFIndex = 2_000_000

  /// Gives the calling thread, which runs a run loop and has no frames of its own (SwiftUI's
  /// main thread), frames for the recording: each wake is one frame of window `title`, from the
  /// first observer on waking to the last before sleeping, and Core Animation's commit is a
  /// `commit` zone inside it. Registers the thread for the sampler. Returns the observers, so a
  /// test can remove them; an app keeps them for its life.
  @discardableResult
  public static func markRunLoopFrames(title: String, runLoop: CFRunLoop = CFRunLoopGetCurrent()) -> [CFRunLoopObserver] {
    guard Profiler.isCompiledIn else { return [] }
    Profiler.registerThread("Main thread", sampled: true)
    let window = Profiler.newWindow(title: title)
    let state = FrameState()
    func observer(_ activity: CFRunLoopActivity, _ order: CFIndex, _ body: @escaping () -> Void) -> CFRunLoopObserver? {
      CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order) { _, _ in body() }
    }
    // Inside `ThreadProbe`'s observers (CFIndex.min and .max), so its busy span holds the frame.
    let woke = observer(.afterWaiting, CFIndex.min + 1) {
      state.begin(window: window)
    }
    let commitBegins = observer(.beforeWaiting, commitOrder - 1) {
      if state.open { state.inCommit = true; Profiler.begin("commit") }
    }
    let commitEnds = observer(.beforeWaiting, commitOrder + 1) {
      if state.inCommit { state.inCommit = false; Profiler.end("commit") }
    }
    let sleeps = observer(.beforeWaiting, CFIndex.max - 1) {
      state.end(window: window)
    }
    let all = [woke, commitBegins, commitEnds, sleeps].compactMap { $0 }
    for o in all { CFRunLoopAddObserver(runLoop, o, .commonModes) }
    return all
  }

  /// Whether a frame is open on the marked thread. A frame opens only while recording, so a
  /// recording that starts in the middle of a wake does not end a frame it never began.
  final class FrameState: @unchecked Sendable {
    var open = false
    var inCommit = false

    func begin(window: UInt32) {
      guard ProfilerRecorder.shared.isRecording else { return }
      self.open = true
      Profiler.frameBegin(window: window)
    }

    func end(window: UInt32) {
      guard self.open else { return }
      self.open = false
      Profiler.frameEnd(window: window, drawn: true, waking: false)
    }
  }
}
