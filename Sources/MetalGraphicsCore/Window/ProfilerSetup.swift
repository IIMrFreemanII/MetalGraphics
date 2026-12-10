import Foundation

/// Starts the profiler's side of an app at launch: the socket the Profiler attaches to, the main
/// thread's name in recordings, and the answer to "send me every window's element tree". All of
/// it compiles to nothing unless the package is built with `MG_PROFILER=1`.
public enum ProfilerSetup {
  #if MG_PROFILER
  nonisolated(unsafe) private static var installed = false
  #endif

  /// Call once at launch, on the main thread (later calls do nothing).
  public static func install(app: String = ProcessInfo.processInfo.processName) {
    #if MG_PROFILER
    guard !Self.installed else { return }
    Self.installed = true
    Profiler.registerThread("Main thread", sampled: true)
    ProfilerRecorder.shared.treeRequest = {
      // The registry belongs to the main thread; each tree is built on its window's thread.
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          for handle in WindowRegistry.live {
            handle.post { renderer in renderer.emitProfilerTree() }
          }
        }
      }
    }
    ProfilerServer.startIfEnabled(app: app)
    #endif
  }
}
