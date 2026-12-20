import simd

/// Children laid left to right, wrapping onto the next line when the width runs out: chips,
/// tags, follow-up suggestions. Not in SwiftUI (which leaves it to a custom `Layout`).
///
///     WrapStack(spacing: 6, lineSpacing: 6) {
///       ReferenceChip(letter: "O", hue: .orange, label: "Cube")
///       ReferenceChip(letter: "L", hue: .yellow, label: "Key Light")
///     }
///
/// Each child takes its ideal size, and no more than the width offered (a wider one is offered
/// the width and wraps or truncates inside). A line ends before the child that would cross the
/// offered width; `spacing` goes between neighbours on a line, `lineSpacing` between lines. The
/// stack is as wide as its widest line and as tall as its lines. `alignment.horizontal` places
/// each line within that width, `alignment.vertical` each child within its line's height.
/// Offered no width, it lays everything on one line.
///
/// Layout is O(children): every child is measured once per proposal (twice when it is wider
/// than a line), and a clean child is skipped by the incremental pass like any other.
public final class WrapStack : MultiChildElement {
  @exclusivity(unchecked) public var alignment: Alignment
  @exclusivity(unchecked) public var spacing: Float
  @exclusivity(unchecked) public var lineSpacing: Float

  public private(set) var size: float2 = .zero
  /// How many lines the last layout came to.
  public private(set) var lineCount = 0

  // Scratch for one layout, reused so a pass allocates nothing once warmed up; and where each
  // child goes from the last committed one.
  @exclusivity(unchecked) private var sizes: [float2] = []
  @exclusivity(unchecked) private var offsets: [float2] = []
  @exclusivity(unchecked) private var placed: [float2] = []
  /// Where each line ends (one past its last child) and how wide it is, from the last `layout`.
  @exclusivity(unchecked) private var lineEnds: [Int] = []
  @exclusivity(unchecked) private var lineWidths: [Float] = []

  public init(alignment: Alignment = .topLeading, spacing: Float = 8, lineSpacing: Float = 8,
              @UIElementBuilder content: () -> [UIElement] = { [] }) {
    self.alignment = alignment
    self.spacing = spacing
    self.lineSpacing = lineSpacing
    super.init()
    self.applyContent(content())
  }

  public override func getSize() -> float2 { self.size }

  public override func debugHierarchy(_ offset: String) {
    print(offset + "WrapStack(size: \(self.size), spacing: \(self.spacing), lineSpacing: \(self.lineSpacing), lines: \(self.lineCount))")
    for child in self.children {
      child.debugHierarchy(offset + "  ")
    }
  }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    self.layout(proposal, commit: false)
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.size = self.layout(proposal, commit: true)
    self.lineCount = self.lineEnds.count
    self.placed.removeAll(keepingCapacity: true)
    self.placed.append(contentsOf: self.offsets)
    return self.size
  }

  /// Sizes the children (for good with `commit`) and breaks them into lines; `offsets` gets
  /// where each goes, relative to the stack.
  private func layout(_ proposal: ProposedSize, commit: Bool) -> float2 {
    self.sizes.removeAll(keepingCapacity: true)
    self.offsets.removeAll(keepingCapacity: true)
    self.lineEnds.removeAll(keepingCapacity: true)
    self.lineWidths.removeAll(keepingCapacity: true)
    let limit = proposal.width.map { $0.isFinite ? max($0, 0) : Float.infinity } ?? .infinity
    let ideal = ProposedSize(width: nil, height: nil)
    for child in self.children where !child.isLeaving {
      var size = child.measure(ideal)
      if size.x > limit {
        // Wider than a line: offered the line, it wraps or truncates inside.
        let narrowed = ProposedSize(width: limit, height: nil)
        size = commit ? child.layoutSize(narrowed) : child.measure(narrowed)
      } else if commit {
        size = child.layoutSize(ideal)
      }
      self.sizes.append(size)
    }
    let count = self.sizes.count
    guard count > 0 else { return .zero }

    // Break into lines: each child's x and its place in its line's height.
    var widest: Float = 0
    var top: Float = 0
    var start = 0
    while start < count {
      var end = start
      var width: Float = 0
      var height: Float = 0
      while end < count {
        let w = self.sizes[end].x
        let next = end == start ? w : width + self.spacing + w
        if end > start, next > limit + 0.001 { break }
        width = next
        height = max(height, self.sizes[end].y)
        end += 1
      }
      var x: Float = 0
      for index in start..<end {
        self.offsets.append(float2(x, top + (height - self.sizes[index].y) * self.alignment.yOffset))
        x += self.sizes[index].x + self.spacing
      }
      self.lineEnds.append(end)
      self.lineWidths.append(width)
      widest = max(widest, width)
      top += height + self.lineSpacing
      start = end
    }

    // Each line along the stack's width.
    let xAlign = self.alignment.xOffset
    if xAlign != 0 {
      var lineStart = 0
      for line in self.lineEnds.indices {
        let shift = (widest - self.lineWidths[line]) * xAlign
        for index in lineStart..<self.lineEnds[line] { self.offsets[index].x += shift }
        lineStart = self.lineEnds[line]
      }
    }
    return float2(widest, top - self.lineSpacing)
  }

  public override func calcPosition(_ position: float2) {
    var index = 0
    for child in self.children where !child.isLeaving {
      let offset = index < self.placed.count ? self.placed[index] : .zero
      self.place(child, at: position + offset, in: position)
      index += 1
    }
    self.placeLeaving(in: position)
  }
}

extension WrapStack {
  public func setAlignment(_ value: Alignment, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard value != self.alignment else { return }
    self.alignment = value
    context.invalidateLayout(of: self, animation: animation)
  }

  public func setSpacing(_ value: Float, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    context.animator.set(self, .spacing, from: self.spacing, to: value, animation, context) { element, value, context in
      unsafeDowncast(element, to: WrapStack.self).spacing = value.x
      context.invalidateLayout(of: element)
    }
  }

  public func setLineSpacing(_ value: Float, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    context.animator.set(self, .lineSpacing, from: self.lineSpacing, to: value, animation, context) { element, value, context in
      unsafeDowncast(element, to: WrapStack.self).lineSpacing = value.x
      context.invalidateLayout(of: element)
    }
  }
}
