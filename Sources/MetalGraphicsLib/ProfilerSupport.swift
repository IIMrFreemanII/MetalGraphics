import ProfilerRuntime

/// Runs `body` with `name` as the profiler's redraw cause on this thread: what the ReactiveUI
/// macros wrap each generated `__update_<name>` in, so a state write shows up as the reason for the
/// invalidations it makes. A free function so generated code never has to spell `Profiler`, which
/// may collide with a module's name. Compiles to a plain call of `body` unless built with
/// `MG_PROFILER=1`.
@inlinable @inline(__always)
public func __profilerCause<R>(_ name: StaticString, _ body: () throws -> R) rethrows -> R {
  try Profiler.withCause(name, flags: .state, body)
}
