import Foundation

/// The marks that a vehicle's tyres have left on the road, in the order in which they came. As many as were handed out stay as
/// they are: when a drive changes further back, another trail takes over.
public final class SkidTrail: @unchecked Sendable {
  private let lock = NSLock()
  private var marks: SkidMarks
  private var handed = 0

  convenience init(corners: Int) { self.init(SkidMarks(corners: corners)) }
  private init(_ marks: SkidMarks) { self.marks = marks }

  func add(_ scuffs: [Scuff]) { lock.withLock { marks.add(scuffs) } }
  /// The trail without what came after a tick: this one, or another when some of that was handed out.
  func cut(after tick: Int) -> SkidTrail {
    lock.withLock {
      guard tick < marks.tick else { return self }
      if marks.count(at: tick) >= handed {
        marks.cut(after: tick)
        return self
      }
      var rest = marks
      rest.cut(after: tick)
      return SkidTrail(rest)
    }
  }
  /// How many marks there were at a tick.
  func hand(at tick: Int) -> Int {
    lock.withLock {
      let count = marks.count(at: min(tick, marks.tick))
      handed = max(handed, count)
      return count
    }
  }
  /// The marks in a range that was handed out.
  public func read(_ range: Range<Int>, _ body: (UnsafeBufferPointer<SkidMark>) -> Void) {
    lock.withLock { marks.marks.withUnsafeBufferPointer { body(UnsafeBufferPointer(rebasing: $0[range])) } }
  }
}
