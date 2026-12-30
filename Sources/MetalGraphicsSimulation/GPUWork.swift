import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import os

/// Work for the GPU in numbered pieces, one after the other, and how far it is done.
///
/// Now and then macOS stops the GPU (docs/GPUStops.md), and what it had not done by then is lost. The event goes on as if nothing had happened, so to wait for it is not enough:
/// only what Metal says about each piece tells whether it was done.
///
/// Give it work from one thread at a time. Any may ask and wait.
package final class GPUWork: @unchecked Sendable {
  package let queue: any MTL4CommandQueue
  /// The GPU gives it the number of each piece that is over, done or lost. For whoever waits on the GPU.
  package let event: any MTLSharedEvent
  /// The number of the last piece.
  package private(set) var count: UInt64 = 0

  private struct State {
    /// The last piece up to which all are done, and those after it that are.
    var done: UInt64 = 0, later = Set<UInt64>()
    var stopReason: String?
  }
  private let state = OSAllocatedUnfairLock(initialState: State())
  /// Has the number `done`, or after a stop the highest there is, so that nobody waits for what does not come.
  private let told: any MTLSharedEvent

  package init(on device: any MTLDevice) throws {
    // Without a `feedbackQueue` of its own: Metal releases that once too often when the command queue goes (macOS 27.3).
    guard device.supportsFamily(.metal4), let queue = device.makeMTL4CommandQueue(), let event = device.makeSharedEvent(), let told = device.makeSharedEvent() else {
      throw SimulationError("This needs Metal 4.")
    }
    (self.queue, self.event, self.told) = (queue, event, told)
  }

  /// Hands a piece to the GPU and gives its number. `ended` is told how it went, on Metal's thread.
  package func commit(_ command: any MTL4CommandBuffer, ended: @escaping @Sendable (any MTL4CommitFeedback) -> Void) -> UInt64 {
    count += 1
    let piece = count
    if !isLost, Self.loses() {
      isLost = true
      DispatchQueue.global().async { [self] in
        _ = told.wait(untilSignaledValue: piece - 1, timeoutMS: 20_000)
        end(piece, MTL4CommandQueueError(.timeout))
      }
    } else if !isLost, stopReason == nil {
      let options = MTL4CommitOptions()
      options.addFeedbackHandler { [self] feedback in
        ended(feedback)
        end(piece, feedback.error)
      }
      queue.commit([command], options: options)
    }
    queue.signalEvent(event, value: piece)
    return piece
  }
  private func end(_ piece: UInt64, _ error: (any Error)?) {
    state.withLock { s in
      guard s.stopReason == nil else { return }
      if let error {
        s.stopReason = whyStopped(error)
        told.signaledValue = .max
      } else {
        s.later.insert(piece)
        while s.later.remove(s.done + 1) != nil { s.done += 1 }
        told.signaledValue = s.done
      }
    }
  }

  /// The last piece up to which all are done, as far as is known by now.
  package var done: UInt64 { state.withLock { $0.done } }
  /// Why macOS stopped the GPU at one of the pieces. All after `done` are lost then, and what is handed over later never gets to the GPU: go on with a new one.
  package var stopReason: String? { state.withLock { $0.stopReason } }
  /// Whether `wait` would have to wait for a piece.
  package func isWaiting(for piece: UInt64) -> Bool { told.signaledValue < piece }
  /// Waits until a piece is done. Throws when it is lost.
  package func wait(for piece: UInt64) throws {
    if isWaiting(for: piece), !told.wait(untilSignaledValue: piece, timeoutMS: 20_000) { throw SimulationError("The GPU does not answer.") }
    let (done, reason) = state.withLock { ($0.done, $0.stopReason) }
    if let reason, piece > done { throw SimulationError(reason) }
  }
  /// Waits until the GPU is through with all pieces, done or lost: what they work with may go then.
  package func settle() { if count > 0 { event.wait(untilSignaledValue: count, timeoutMS: 20_000) } }

  /// For tests: the pieces, of whatever work, that still get to the GPU before one is lost as if macOS had stopped it there. One number for each such stop.
  package static let stops = OSAllocatedUnfairLock(initialState: [Int]())
  private var isLost = false
  private static func loses() -> Bool {
    stops.withLock { s in
      guard let left = s.first else { return false }
      if left > 0 { s[0] -= 1 } else { s.removeFirst() }
      return left == 0
    }
  }
}

/// What to say about work that the GPU did not finish: the system only gives a number.
package func whyStopped(_ error: any Error) -> String {
  (error as? MTL4CommandQueueError)?.code == .timeout ? "macOS stopped the GPU: its work took too long." : error.localizedDescription
}
