import simd

/// The size a container offers a child, one axis at a time, as SwiftUI's `ProposedViewSize`.
///
/// Along each axis, nil asks for the child's ideal length, `0` for its smallest and `.infinity`
/// for its largest; any other length is the space there is. A child answers with the size it
/// takes, which may be anything: the container decides what to do with a child that does not
/// fit.
public struct ProposedSize: Equatable, Sendable {
  public var width: Float?
  public var height: Float?

  public init(width: Float?, height: Float?) {
    self.width = width
    self.height = height
  }

  public init(_ size: float2) {
    self.width = size.x
    self.height = size.y
  }

  /// The ideal size along both axes.
  public static let unspecified = ProposedSize(width: nil, height: nil)
  public static let zero = ProposedSize(width: 0, height: 0)
  public static let infinity = ProposedSize(width: .infinity, height: .infinity)

  /// The length along `axis`: 0 for x, 1 for y.
  public subscript(axis: Int) -> Float? {
    get { axis == 0 ? self.width : self.height }
    set {
      if axis == 0 { self.width = newValue } else { self.height = newValue }
    }
  }

  /// Nil lengths replaced by `size`'s.
  public func replacingUnspecified(with size: float2) -> float2 {
    float2(self.width ?? size.x, self.height ?? size.y)
  }

  /// This proposal with `length` along `axis`.
  public func with(_ axis: Int, _ length: Float?) -> ProposedSize {
    var proposal = self
    proposal[axis] = length
    return proposal
  }
}

/// The proposals an element was measured at in the current layout pass, and what it answered.
///
/// Stacks measure each child at its smallest and largest before sharing space, and a stack in a
/// stack is measured the same way by its own parent, so without this nested stacks cost
/// exponential time. The first four are stored inline. A child of nested stacks is asked at more
/// than four in one pass (each proposal of its parent's brings its own smallest, largest and
/// share), and a cache that dropped any of them would measure the subtree again for every
/// proposal above it: a composer's row of buttons beside a chat was measured 1,700 times a pass
/// (`MeasureReuseTests`). So the rest go in `more`, kept with its capacity from pass to pass, up
/// to `limit`.
///
/// Cleared by moving to a new pass (every layout pass has a generation of its own), unless the
/// element says they still hold (`reuseEpoch`): the entries were stored in that layout epoch and
/// nothing has called `forgetLaterPasses` since. The element decides when (`UIElement.measure`).
package struct MeasureCache {
  private var generation: UInt32 = .max
  /// Whether the entries outlive their pass, and the layout epoch they were stored in.
  private var lasting = false
  private var epoch: UInt32 = .max
  private var count: UInt8 = 0
  private var proposals: (ProposedSize, ProposedSize, ProposedSize, ProposedSize) =
    (.unspecified, .unspecified, .unspecified, .unspecified)
  private var sizes: (float2, float2, float2, float2) = (.zero, .zero, .zero, .zero)
  /// The proposals past the first four in this pass, oldest first, and where the next one
  /// replaces once it holds `limit`.
  private var more: [(ProposedSize, float2)] = []
  private var moreCount: UInt8 = 0
  private var moreNext: UInt8 = 0

  /// The most proposals remembered past the inline four. A child of nested stacks meets a
  /// handful per pass; the bound keeps an element measured at ever new lengths (a slider's
  /// track while it is dragged inside a stack) from growing without end.
  package static let limit: UInt8 = 28

  package init() {}

  /// The size measured at `proposal` in pass `generation`, or in an earlier one when
  /// `reuseEpoch` is the epoch the entries were stored in and they still hold.
  package func lookup(_ proposal: ProposedSize, _ generation: UInt32, reuseEpoch: UInt32? = nil) -> float2? {
    if generation != self.generation {
      guard let reuseEpoch, self.lasting, self.epoch == reuseEpoch else { return nil }
    }
    if self.count > 0, self.proposals.0 == proposal { return self.sizes.0 }
    if self.count > 1, self.proposals.1 == proposal { return self.sizes.1 }
    if self.count > 2, self.proposals.2 == proposal { return self.sizes.2 }
    if self.count > 3, self.proposals.3 == proposal { return self.sizes.3 }
    var index = 0
    while index < Int(self.moreCount) {
      if self.more[index].0 == proposal { return self.more[index].1 }
      index += 1
    }
    return nil
  }

  /// Remembers `size` for `proposal` in pass `generation`. With `reuseEpoch`, the entries of an
  /// earlier pass are kept when they still hold (as in `lookup`), and entries started afresh
  /// outlive this pass; without it they hold for this pass only.
  mutating package func store(_ proposal: ProposedSize, _ size: float2, _ generation: UInt32, reuseEpoch: UInt32? = nil) {
    if generation != self.generation {
      self.generation = generation
      if !(self.lasting && reuseEpoch != nil && self.epoch == reuseEpoch) {
        self.count = 0
        self.moreCount = 0
        self.moreNext = 0
        self.lasting = reuseEpoch != nil
        self.epoch = reuseEpoch ?? .max
      }
    }
    switch self.count {
    case 0: (self.proposals.0, self.sizes.0) = (proposal, size)
    case 1: (self.proposals.1, self.sizes.1) = (proposal, size)
    case 2: (self.proposals.2, self.sizes.2) = (proposal, size)
    case 3: (self.proposals.3, self.sizes.3) = (proposal, size)
    default:
      // Past the inline four: appended while there is room (reusing last pass's slots), then
      // the oldest of these replaced.
      if self.moreCount < Self.limit {
        if Int(self.moreCount) < self.more.count {
          self.more[Int(self.moreCount)] = (proposal, size)
        } else {
          self.more.append((proposal, size))
        }
        self.moreCount += 1
      } else {
        self.more[Int(self.moreNext)] = (proposal, size)
        self.moreNext = (self.moreNext + 1) % Self.limit
      }
      return
    }
    self.count += 1
  }

  /// What is stored now holds for this pass only.
  @inline(__always)
  mutating package func forgetLaterPasses() {
    self.lasting = false
  }
}
