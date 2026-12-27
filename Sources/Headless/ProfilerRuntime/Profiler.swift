/// Without a profiler a zone is only its body.
public enum Profiler {
  @inline(__always) public static func zone<R>(_ name: StaticString, _ body: () throws -> R) rethrows -> R { try body() }
}
