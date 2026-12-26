import ProfilerRuntime

/// `Profiler.zone` in a build with the profiler, else just the body.
@inline(__always)
func timed<R>(_ name: StaticString, _ body: () throws -> R) rethrows -> R {
  #if MG_PROFILER
  return try Profiler.zone(name, body)
  #else
  return try body()
  #endif
}
