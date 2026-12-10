import Foundation

/// The profiler socket a profiling build serves, so the Profiler can find and attach to it.
/// docs/Profiler.md ▸ Transport. (Implemented in milestone 1; this is its interface.)
public enum ProfilerServer {
  /// Where running profiling builds publish `<pid>.json` (their socket and name):
  /// `/tmp/metalgraphics-profiler-<uid>`.
  public static var directory: URL {
    URL(fileURLWithPath: "/tmp/metalgraphics-profiler-\(getuid())", isDirectory: true)
  }

  /// Serves the socket when profiling is compiled in, unless `METALGRAPHICS_PROFILER=0`. Called
  /// once at launch by the window host; later calls do nothing.
  public static func startIfEnabled(app: String) {}

  /// The socket being served, if any.
  public static var socketPath: String? { nil }
}
