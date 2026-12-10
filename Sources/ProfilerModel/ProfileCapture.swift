import Foundation
import ProfilerRuntime

public enum ProfileCapture {
  /// Records `body` in process with `ProfilerRecorder.shared` into memory and returns the
  /// recording read back. Zones exist only in builds made with `MG_PROFILER=1`
  /// (`Profiler.isCompiledIn`); in other builds the capture has no zones.
  public static func record(options: ProfilerRecorder.Options = .init(), _ body: () throws -> Void) rethrows -> Capture {
    let recorder = ProfilerRecorder.shared
    let sink = ProfilerMemorySink()
    recorder.start(sink: sink, options: options)
    defer { recorder.stop() }
    do {
      try body()
    } catch {
      recorder.stop()
      throw error
    }
    recorder.stop()
    return Capture.decode(sink.bytes)
  }
}
