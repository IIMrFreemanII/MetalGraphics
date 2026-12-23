import simd

/// A keyframe's diamond on a `TimelineRuler`.
public struct TimelineMark: Hashable, Sendable {
  public var position: Double
  public var color: float4

  public init(_ position: Double, color: float4 = .secondaryLabel) {
    self.position = position
    self.color = color
  }
}

/// A timeline's ruler: ticks, a diamond on every key and a playhead that a click or a drag moves.
/// Positions are whatever the caller counts in, frames mostly, from 0 to `last`:
/// `TimelineRuler(position: frame, last: 180, major: 30, marks: keys) { seek($0) }`.
///
/// Like every control it reports where the user put the playhead and waits for `setPosition`.
public final class TimelineRuler : FormControl {
  public private(set) var position: Double
  public private(set) var last: Double
  /// The playhead stops on whole multiples of it.
  public let step: Double
  public var marks: [TimelineMark] { self.face.marks }
  public var onSeek: ((Double) -> Void)?
  /// `true` as a press begins, `false` as it ends.
  public var onEditingChanged: ((Bool) -> Void)?
  private var editing = false
  private let face = TimelineRulerFace()

  /// `major` is the distance between tall ticks: a second, say. Four short ones stand between two.
  public init(
    position: Double = 0, last: Double, step: Double = 1, major: Double = 30, marks: [TimelineMark] = [],
    tint: float4 = .accent, onSeek: ((Double) -> Void)? = nil
  ) {
    self.last = max(last, 0)
    self.step = step
    self.position = position.clamped(to: 0 ... max(last, 0))
    self.onSeek = onSeek
    let face = self.face
    face.last = self.last
    face.major = major
    face.marks = marks
    face.tint = tint
    let hit = HittableView(onTap: { _ in }) { face }
    super.init(content: hit)
    face.progress = self.fraction
    hit.onPress = { [unowned self] down, input in
      if down {
        guard !self.isDisabled else { return }
        self.editing = true
        self.onEditingChanged?(true)
        self.follow(input.mousePosition.x)
      } else if self.editing {
        self.editing = false
        self.onEditingChanged?(false)
      }
    }
    hit.onDrag = { [unowned self] input in self.follow(input.mousePosition.x) }
  }

  private var fraction: Float { self.last > 0 ? Float(self.position / self.last) : 0 }

  private func follow(_ x: Float) {
    guard !self.isDisabled, let report = self.onSeek else { return }
    var value = Double(self.face.fraction(atX: x)) * self.last
    if self.step > 0 { value = (value / self.step).rounded() * self.step }
    value = value.clamped(to: 0 ... self.last)
    guard value != self.position else { return }
    report(value)
  }

  public func setPosition(_ position: Double, _ context: UIContext) -> Void {
    let position = position.clamped(to: 0 ... self.last)
    guard position != self.position else { return }
    self.position = position
    self.face.progress = self.fraction
    context.invalidate(.render)
  }

  public func setLast(_ last: Double, _ context: UIContext) -> Void {
    guard last != self.last, last >= 0 else { return }
    self.last = last
    self.position = min(self.position, last)
    self.face.last = last
    self.face.progress = self.fraction
    context.invalidate(.render)
  }

  /// How far apart the tall ticks stand.
  public func setMajor(_ major: Double, _ context: UIContext) -> Void {
    guard major != self.face.major else { return }
    self.face.major = major
    context.invalidate(.render)
  }

  /// Later marks are drawn over earlier ones.
  public func setMarks(_ marks: [TimelineMark], _ context: UIContext) -> Void {
    guard marks != self.face.marks else { return }
    self.face.marks = marks
    context.invalidate(.render)
  }

  /// Where a position is drawn, in the window: for tests and automation.
  package func x(of position: Double) -> Float { self.face.x(of: position) }
}

public enum TimelineRulerMetrics {
  public static let height: Float = 34
  /// Kept free at both ends, for a mark or the playhead there.
  public static let inset: Float = 7
  static let baseline: Float = 24
  static let majorTick: Float = 9
  static let minorTick: Float = 5
  static let line: Float = 1
  static let mark: Float = 4.5
  static let playhead = float2(11, 9)
  /// Ticks closer than this are left out.
  static let minimumGap: Float = 4
}

final class TimelineRulerFace : FormGraphic {
  var last: Double = 0
  var major: Double = 0
  var marks: [TimelineMark] = []
  var tint: float4 = .accent

  override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    float2(max(proposal.width ?? SliderTrack.idealWidth, SliderTrack.minWidth), TimelineRulerMetrics.height)
  }

  private var travel: Float { self.size.x - TimelineRulerMetrics.inset * 2 }

  func fraction(atX x: Float) -> Float {
    guard self.travel > 0 else { return 0 }
    return ((x - self.position.x - TimelineRulerMetrics.inset) / self.travel).clamped(to: 0 ... 1)
  }

  func x(of position: Double) -> Float {
    self.position.x + TimelineRulerMetrics.inset + (self.last > 0 ? Float(position / self.last) : 0) * self.travel
  }

  /// Between two ticks, and how many of them make a tall one: as many short ticks as there is room
  /// for.
  private var ticks: (gap: Double, major: Int) {
    guard self.last > 0, self.major > 0, self.travel > 0 else { return (0, 1) }
    let points = Double(self.travel) / self.last
    let least = Double(TimelineRulerMetrics.minimumGap)
    if self.major / 5 * points >= least { return (self.major / 5, 5) }
    var gap = self.major
    while gap * points < least { gap *= 2 }
    return (gap, 1)
  }

  override func draw(_ renderer: Graphics2D, origin: float2, size: float2, scale k: Float, opacity: Float) {
    typealias M = TimelineRulerMetrics
    let left = origin.x + M.inset * k
    let travel = size.x - M.inset * 2 * k
    let base = origin.y + M.baseline * k
    let line = M.line * k
    guard travel > 0 else { return }
    // Scaled in place: a role's alpha is negative until it is resolved.
    func faded(_ color: float4) -> float4 {
      var color = color
      color.w *= opacity
      return color
    }
    func box(_ x: Float, _ y: Float, _ width: Float, _ height: Float, _ color: float4) {
      renderer.draw(roundedRect: float2(x, y), size: float2(width, height), radii: .zero, color: faded(color))
    }
    box(left, base - line * 0.5, travel, line, .tertiaryLabel)
    let ticks = self.ticks
    if ticks.gap > 0 {
      for i in 0 ... Int((self.last / ticks.gap + 1e-6).rounded(.down)) {
        let tall = i % ticks.major == 0
        let x = left + Float(Double(i) * ticks.gap / self.last) * travel
        let height = (tall ? M.majorTick : M.minorTick) * k
        box(x - line * 0.5, base - height, line, height, tall ? .secondaryLabel : .tertiaryLabel)
      }
    }
    for mark in self.marks where self.last > 0 {
      let center = float2(left + Float(mark.position / self.last) * travel, base)
      self.diamond(renderer, center, M.mark * k, faded(mark.color))
    }
    let x = left + self.progress * travel
    let head = M.playhead * k
    let tint = faded(self.tint)
    let top = base - M.majorTick * k - head.y
    let shoulder = top + head.y * 0.62
    renderer.draw(roundedRect: float2(x - head.x * 0.5, top), size: float2(head.x, shoulder - top), radii: float4(repeating: 1.5 * k), color: tint)
    renderer.draw(areaSlice: x - head.x * 0.5, x, top: float2(shoulder - k, shoulder - k), bottom: float2(shoulder, top + head.y + k), color: tint)
    renderer.draw(areaSlice: x, x + head.x * 0.5, top: float2(shoulder - k, shoulder - k), bottom: float2(top + head.y + k, shoulder), color: tint)
    renderer.draw(stroke: float2(x, shoulder), to: float2(x, base + M.mark * k), width: 1.6 * k, color: tint)
  }

  private func diamond(_ renderer: Graphics2D, _ center: float2, _ radius: Float, _ color: float4) {
    let (x, y) = (center.x, center.y)
    renderer.draw(areaSlice: x - radius, x, top: float2(y, y - radius), bottom: float2(y, y + radius), color: color)
    renderer.draw(areaSlice: x, x + radius, top: float2(y - radius, y), bottom: float2(y + radius, y), color: color)
  }
}
