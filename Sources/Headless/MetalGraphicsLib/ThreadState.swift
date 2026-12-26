import Foundation

/// Where work waits its turn. There are no windows with threads of their own here, so all of it goes to the main thread. The one with windows is
/// `Sources/MetalGraphicsCore/CoreThreadState.swift`.
public final class ThreadExecutor: Sendable {
  static let main = ThreadExecutor()
  /// Runs `work` on the main thread, after what it is running now; never before returning.
  public func post(_ work: @escaping @Sendable () -> Void) { DispatchQueue.main.async(execute: work) }
}

/// What belongs to a thread: here only where its work waits.
public final class ThreadState: Sendable {
  public static let current = ThreadState()
  public var executor: ThreadExecutor { .main }
}
