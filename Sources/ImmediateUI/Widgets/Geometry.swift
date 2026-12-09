import MetalGraphicsCore
import simd

/// What a `geometry` container keeps across frames.
@usableFromInline
struct GeometryState: BitwiseCopyable {
  /// Where it was laid out last frame: x, y, width, height, window points. Zero before the first.
  @usableFromInline var rect = float4.zero
  /// The size its content was handed this frame.
  @usableFromInline var handed = float2.zero
  @inlinable init() {}
}

/// Reading where things were laid out, and choosing between layouts by the room there is.
extension ImmediateContext {
  /// Where the widget labelled `label` (in the current id scope) was laid out last frame: x, y,
  /// width, height, in the content's points, y down. Works for interactive widgets (buttons,
  /// fields, `pressable`) and `geometry` containers; nil for any other, and before the first
  /// frame lays it out (also for one with no size at all). The retained `GeometryProxy.frame`.
  public func lastRect(_ label: ImText) -> float4? {
    let id = self.id(label)
    var slot = self.geometries.existing(id)
    if slot >= 0 {
      let r = self.geometries.values[slot].rect
      return r.z != 0 || r.w != 0 ? r : nil
    }
    slot = self.interactions.existing(id)
    if slot >= 0 {
      let r = self.interactions.values[slot].rect
      return r.z != 0 || r.w != 0 ? r : nil
    }
    return nil
  }

  /// A container that takes all the space it is offered (as the retained `GeometryReader`) and
  /// hands `content` its size as of last frame: zero on the first. When its laid-out size
  /// differs from what was handed out it asks for one more frame, so a resize settles one frame
  /// later (the frame hash stops it there). Its content sits at the top left.
  ///
  ///     ui.geometry("chart", .frame(height: 120)) { size in drawBars(width: size.x) }
  public func geometry(_ label: ImText, _ style: Style = .none, content: (float2) -> Void) {
    let id = self.id(label)
    let slot = self.geometries.slot(for: id, frame: self.frame)
    let size = float2(self.geometries.values[slot].rect.z, self.geometries.values[slot].rect.w)
    self.geometries.values[slot].handed = size
    var s = style
    if s.spec.x.mode == .fit, s.spec.x.max == .infinity, s.spec.x.min == 0 { s.spec.x.mode = .grow }
    if s.spec.y.mode == .fit, s.spec.y.max == .infinity, s.spec.y.min == 0 { s.spec.y.mode = .grow }
    let index = self.open(.zstack, s, id: id, align: float2(0, 0), payload: slot)
    self.geometryNodes.append(index)
    content(size)
    self.close()
  }

  /// A `vstack` that remembers where it was laid out, for `lastRect(label)`: it sizes as a plain
  /// stack (no growing, no extra frame when its size changes, unlike `geometry`). How a long page
  /// leaves out what is out of view: record a measured block's content only while its last rect
  /// meets the scroll view's (`scrollViewport`), and a spacer of its last height otherwise.
  ///
  ///     if let r = ui.lastRect("row"), !visible(r) { ui.spacer(.frame(height: r.w)) }
  ///     else { ui.measured("row") { expensiveRow() } }
  ///
  /// The two branches must use one label, so the spacer stands in for the block it replaces.
  public func measured(_ label: ImText, _ style: Style = .none, content: () -> Void) {
    let id = self.id(label)
    let slot = self.geometries.slot(for: id, frame: self.frame)
    // A negative handed size marks it measured: `resolveGeometry` asks for no frame.
    self.geometries.values[slot].handed = float2(-1, -1)
    let index = self.open(.vstack, style, id: id, align: float2(0.5, 0.5), payload: slot)
    self.geometryNodes.append(index)
    content()
    self.close()
  }

  /// A fixed-size stand-in for a `measured` block left out this frame: it keeps the block's slot
  /// and last rect (now the stand-in's, which has the same height), so `lastRect` goes on
  /// answering where the block would be.
  public func measuredPlaceholder(_ label: ImText, height: Float, _ style: Style = .none) {
    self.measured(label, style.frame(height: height)) {}
  }

  /// Where the scroll view `id` showed its content last frame: x, y, width, height in window
  /// points (the same space as `lastRect`); nil before it was laid out.
  public func scrollViewport(_ id: ImText) -> float4? {
    let slot = self.scrolls.existing(self.id(id))
    guard slot >= 0 else { return nil }
    let s = self.scrolls.values[slot]
    return s.viewport.x > 0 || s.viewport.y > 0 ? float4(s.origin.x, s.origin.y, s.viewport.x, s.viewport.y) : nil
  }

  /// After layout: every `geometry` node's rect goes to its slot, and one whose size is not what
  /// its content was handed asks for another frame (a `measured` one never does).
  func resolveGeometry() {
    for g in 0..<self.geometryNodes.count {
      let node = self.geometryNodes[g]
      let slot = self.nodes.payload[node]
      let rect = self.nodes.rect[node]
      self.geometries.values[slot].rect = rect
      let handed = self.geometries.values[slot].handed
      if handed.x < 0 { continue }
      if abs(rect.z - handed.x) > 0.01 || abs(rect.w - handed.y) > 0.01 { self.wantsFrame = true }
    }
  }

  /// Records `count` candidates, `option(0)` ... `option(count - 1)`, and shows the first whose
  /// own ideal size along `axes` fits the room the group is given (the last when none does), as
  /// the retained `ViewThatFits`. Put them largest first. The others are not drawn, hit or
  /// listed for automation and take no room, but are recorded every frame, so each keeps its
  /// state; the cost is that every candidate is built each frame.
  ///
  ///     ui.firstThatFits(.horizontal, count: 2) { i in
  ///       if i == 0 { ui.hstack { ui.text("Wide layout"); ui.button("Go") } } else { ui.button("Go") }
  ///     }
  public func firstThatFits(_ axes: Style.Axes = .both, count: Int, _ style: Style = .none, option: (Int) -> Void) {
    self.open(.fits, style, align: float2(0, 0), payload: Int32(axes.rawValue))
    for i in 0..<count {
      // One node per candidate, whatever it records, so layout can hide it as a whole.
      self.id(index: i) {
        self.open(.zstack, Style(), align: float2(0, 0))
        option(i)
        self.close()
      }
    }
    self.close()
  }
}
