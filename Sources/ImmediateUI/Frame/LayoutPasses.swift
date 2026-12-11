import MetalGraphicsCore
import simd

/// What a scroll view keeps across frames.
@usableFromInline
struct ScrollState: BitwiseCopyable {
  @usableFromInline var offset = float2.zero
  /// Its content's size and its own, as of last frame: what clamps the offset and tells a lazy
  /// list which rows are in view.
  @usableFromInline var contentSize = float2.zero
  @usableFromInline var viewport = float2.zero
  /// Its top left in the window, last frame.
  @usableFromInline var origin = float2.zero
  /// When the wheel or `setScrollOffset` last moved it, on the frame clock; negative if never.
  /// Its scroll bar shows from then, and fades out shortly after (`scrollBarOpacity`).
  @usableFromInline var flash: Double = -1
  @inlinable init() {}
}

/// What `animated` keeps per id.
@usableFromInline
struct AnimationState: BitwiseCopyable {
  @usableFromInline var from: Float = 0
  @usableFromInline var to: Float = 0
  @usableFromInline var start: Double = 0
  @usableFromInline var started = false
  @inlinable init() {}
}

/// Whether layout leaves a node out of its parent's: an overlay, or a `firstThatFits` candidate
/// that did not win.
@inline(__always)
private func skipsLayout(_ f: NodeFlags) -> Bool {
  f.rawValue & (NodeFlags.overlay.rawValue | NodeFlags.hidden.rawValue) != 0
}

/// Layout: four linear scans over the node columns, no recursion. Nodes are in pre-order, so a
/// backward scan sees every child before its parent (measuring), and a forward scan every
/// parent before its children (handing out room and placing):
///
/// 1. widths, backward: each node's content width and the least it can shrink to;
/// 2. widths, forward: each container shares its width among its children (growing the ones
///    that fill, shrinking text that wraps);
/// 3. heights, backward: now that widths are final, text wraps and every node's content height;
/// 4. heights and positions, forward: each container shares its height and places its children,
///    and each node's clip is its parent's, cut to the parent when it clips.
///
/// The rules are the retained layout's for the cases the two share (stacks, spacing, padding,
/// fixed and flexible frames, spacers, alignment); `ImmediateLayoutParityTests` hold them equal.
extension ImmediateContext {
  func layout() {
    let n = self.nodes.count
    guard n > 0 else { return }
    self.measure(axis: 0, n)
    self.distribute(axis: 0, n)
    self.measure(axis: 1, n)
    self.distribute(axis: 1, n)
  }

  /// The main axis of a container kind: 0 across, 1 down, -1 for none (children overlap).
  @inline(__always)
  private func mainAxis(_ kind: NodeKind, _ flags: NodeFlags) -> Int {
    switch kind {
    case .hstack: return 0
    case .vstack, .list: return 1
    case .scroll: return flags.contains(.horizontal) ? 0 : 1
    default: return -1
    }
  }

  /// Passes 1 and 3: content size along `axis`, children before parents.
  private func measure(axis: Int, _ n: Int) {
    let kind = self.nodes.kind.base, flags = self.nodes.flags.base, spec = self.nodes.spec.base
    let size = self.nodes.size.base, minSize = self.nodes.minSize.base
    let firstChild = self.nodes.firstChild.base, nextSibling = self.nodes.nextSibling.base
    let payload = self.nodes.payload.base
    // What the loop reads of the context, once: payload columns and the text keys.
    let texts = self.nodes.texts.base, images = self.nodes.images.base, canvases = self.nodes.canvases.base
    let fontKeys = self.fonts.keys, frame = self.frame

    var i = n - 1
    while i >= 0 {
      let s = spec[i]
      let lead = axis == 0 ? s.padding.y : s.padding.x
      let trail = axis == 0 ? s.padding.w : s.padding.z
      let pad = lead + trail
      var fit: Float = 0
      var least: Float = 0
      let k = kind[i]
      switch k {
      case .text:
        let (natural, shrinkable) = self.measureText(
          payload[i], texts: texts, fontKeys: fontKeys, frame: frame, axis: axis, width: size[i].x - (s.padding.y + s.padding.w))
        fit = natural
        least = shrinkable ? 0 : natural
      case .spacer, .shape, .divider, .icon, .chart:
        fit = 0
        least = 0
      case .image, .canvas:
        // `natural` is sized by a fixed spec; `fit` takes its height from its width.
        let (mode, natural) = k == .image
          ? (images[Int(payload[i])].mode, images[Int(payload[i])].natural)
          : (canvases[Int(payload[i])].mode, canvases[Int(payload[i])].units)
        if mode == .fit, axis == 1, natural.x > 0 {
          fit = max(0, size[i].x - (s.padding.y + s.padding.w)) * natural.y / natural.x
          least = fit
        } else {
          fit = 0
          least = 0
        }
      case .fits:
        // Along an axis it picks by, it is as big as its first candidate (the ideal) and can
        // shrink to its last; along the other, as big as the biggest still shown.
        let checked = payload[i] & (axis == 0 ? 1 : 2) != 0
        var c = firstChild[i]
        var first = true
        while c >= 0 {
          if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
          let cs = size[Int(c)][axis], cm = minSize[Int(c)][axis]
          if checked {
            if first { fit = cs }
            least = cm
          } else {
            fit = max(fit, cs)
            least = max(least, cm)
          }
          first = false
          c = nextSibling[Int(c)]
        }
      default:
        let main = self.mainAxis(k, flags[i])
        let baseline = axis == 1 && k == .hstack && !flags[i].isDisjoint(with: .baselines)
        var above: Float = 0, below: Float = 0
        var c = firstChild[i]
        var count = 0
        while c >= 0 {
          if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
          let cs = size[Int(c)][axis], cm = minSize[Int(c)][axis]
          if baseline {
            let b = self.baselineOffset(Int(c), last: flags[i].contains(.lastBaseline))
            above = max(above, b)
            below = max(below, cs - b)
            least = max(least, cm)
          } else if main == axis {
            fit += cs
            least += cm
          } else {
            fit = max(fit, cs)
            least = max(least, cm)
          }
          count += 1
          c = nextSibling[Int(c)]
        }
        if baseline { fit = above + below }
        if main == axis, count > 1 {
          fit += s.spacing * Float(count - 1)
          least += s.spacing * Float(count - 1)
        }
        // A scroll view can be smaller than its content along the axis it scrolls.
        if k == .scroll, main == axis { least = 0 }
        // Children it sizes itself: they hold nothing open.
        if flags[i].contains(.ignoresContent) { fit = 0; least = 0 }
      }
      let a = s[axis: axis]
      fit += pad
      least += pad
      switch a.mode {
      case .fixed:
        fit = a.value
        least = a.value
      case .fit, .grow:
        fit = min(max(fit, a.min), a.max)
        least = min(max(least, a.min), fit)
      }
      size[i][axis] = fit
      minSize[i][axis] = least
      i -= 1
    }
  }

  /// Passes 2 and 4: shares each container's room along `axis` among its children; on the
  /// vertical pass also places them, and works out every node's clip.
  private func distribute(axis: Int, _ n: Int) {
    let kind = self.nodes.kind.base, flags = self.nodes.flags.base, spec = self.nodes.spec.base
    let size = self.nodes.size.base, minSize = self.nodes.minSize.base
    let firstChild = self.nodes.firstChild.base, nextSibling = self.nodes.nextSibling.base
    let rect = self.nodes.rect.base, clip = self.nodes.clip.base, payload = self.nodes.payload.base
    let placing = axis == 1

    if placing {
      rect[0] = float4(0, 0, size[0].x, size[0].y)
      clip[0] = float4(0, 0, self.size.x, self.size.y)
    }

    var skipUntil = 0
    for i in 0..<n {
      // A candidate of `firstThatFits` that did not win: it and what is in it stay unplaced.
      if i < skipUntil { continue }
      if flags[i].contains(.hidden) {
        skipUntil = Int(self.nodes.end[i])
        continue
      }
      if i > 0, flags[i].contains(.overlay) { self.layoutOverlay(i, axis: axis, size: size, rect: rect, clip: clip) }
      var c = firstChild[i]
      guard c >= 0 else { continue }
      let s = spec[i]
      let k = kind[i]
      let lead = axis == 0 ? s.padding.y : s.padding.x
      let inner = size[i][axis] - lead - (axis == 0 ? s.padding.w : s.padding.z)
      let main = self.mainAxis(k, flags[i])
      let scrolls = k == .scroll && main == axis
      if k == .fits { self.chooseFit(i, axis: axis, inner: inner) }

      if main == axis && !scrolls {
        // Along the stack: everyone starts at their content size; spare room goes to the ones
        // that fill, a shortfall comes out of the ones that can shrink.
        var total: Float = 0
        var count = 0
        var growers = 0
        var shrinkable: Float = 0
        while c >= 0 {
          if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
          let ci = Int(c)
          total += size[ci][axis]
          if spec[ci][axis: axis].mode == .grow || kind[ci] == .spacer { growers += 1 }
          shrinkable += size[ci][axis] - minSize[ci][axis]
          count += 1
          c = nextSibling[ci]
        }
        total += s.spacing * Float(max(count - 1, 0))
        var remaining = inner - total
        if remaining > 0.001, growers > 0 {
          // Water-filling: equal shares, re-shared when one reaches its max.
          var open = growers
          var round = 0
          while remaining > 0.001, open > 0, round < 4 {
            let share = remaining / Float(open)
            open = 0
            c = firstChild[i]
            while c >= 0 {
              if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
              let ci = Int(c)
              let a = spec[ci][axis: axis]
              if a.mode == .grow || kind[ci] == .spacer {
                let room = a.max - size[ci][axis]
                if room > 0.001 {
                  let add = min(share, room)
                  size[ci][axis] += add
                  remaining -= add
                  if room - add > 0.001 { open += 1 }
                }
              }
              c = nextSibling[ci]
            }
            round += 1
          }
        } else if remaining < -0.001, shrinkable > 0.001 {
          let factor = min(1, -remaining / shrinkable)
          c = firstChild[i]
          while c >= 0 {
            if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
            let ci = Int(c)
            size[ci][axis] -= (size[ci][axis] - minSize[ci][axis]) * factor
            c = nextSibling[ci]
          }
        }
      } else {
        // Across a stack, in an overlay, or along a scroll view's axis.
        while c >= 0 {
          if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
          let ci = Int(c)
          let a = spec[ci][axis: axis]
          switch a.mode {
          case .fixed: break
          case .grow: size[ci][axis] = scrolls ? max(size[ci][axis], min(max(inner, a.min), a.max)) : min(max(inner, a.min), a.max)
          case .fit: if !scrolls { size[ci][axis] = max(min(size[ci][axis], inner), minSize[ci][axis]) }
          }
          c = nextSibling[ci]
        }
      }

      guard placing else { continue }
      self.place(i, s, k, main, payload: payload[i], kind: kind, flags: flags, spec: spec, size: size, rect: rect, clip: clip,
                 firstChild: firstChild, nextSibling: nextSibling)
    }
  }

  /// A `firstThatFits` node whose room along `axis` is final: leaves the candidate that fits it
  /// (the first, else the last) and hides the others. A group that picks by width and height
  /// keeps every candidate that fits the width on the width pass, and picks among them on the
  /// height pass.
  private func chooseFit(_ i: Int, axis: Int, inner: Float) {
    let axes = self.nodes.payload[i]
    guard axes & (axis == 0 ? 1 : 2) != 0 else { return }
    let keepFitting = axis == 0 && axes & 2 != 0
    let flags = self.nodes.flags.base, size = self.nodes.size.base, nextSibling = self.nodes.nextSibling.base
    var winner: Int32 = -1, last: Int32 = -1
    var c = self.nodes.firstChild[i]
    while c >= 0 {
      if !skipsLayout(flags[Int(c)]) {
        last = c
        if winner < 0, size[Int(c)][axis] <= inner + 0.001 { winner = c }
      }
      c = nextSibling[Int(c)]
    }
    let anyFits = winner >= 0
    if winner < 0 { winner = last }
    c = self.nodes.firstChild[i]
    while c >= 0 {
      let ci = Int(c)
      c = nextSibling[ci]
      guard !skipsLayout(flags[ci]) else { continue }
      let keep = keepFitting && anyFits ? size[ci][axis] <= inner + 0.001 : Int32(ci) == winner
      if !keep { self.hide(ci) }
    }
  }

  /// Takes a candidate out of the frame: zero size, no automation, no hit, not laid out.
  private func hide(_ c: Int) {
    let end = Int(self.nodes.end[c])
    self.nodes.flags[c].insert(.hidden)
    self.nodes.size[c] = .zero
    self.nodes.minSize[c] = .zero
    // Not hit, not an overlay; drawing, hashing and automation skip the subtree by its flag.
    for j in c..<end { self.nodes.flags[j].subtract([.interactive, .overlay, .modal]) }
  }

  /// Places the children of `i`, whose rect is final, and gives them their clip.
  @inline(__always)
  private func place(
    _ i: Int, _ s: LayoutSpec, _ k: NodeKind, _ main: Int, payload: Int32,
    kind: UnsafeMutablePointer<NodeKind>, flags: UnsafeMutablePointer<NodeFlags>, spec: UnsafeMutablePointer<LayoutSpec>,
    size: UnsafeMutablePointer<float2>, rect: UnsafeMutablePointer<float4>, clip: UnsafeMutablePointer<float4>,
    firstChild: UnsafeMutablePointer<Int32>, nextSibling: UnsafeMutablePointer<Int32>
  ) {
    let r = rect[i]
    let origin = float2(r.x + s.padding.y, r.y + s.padding.x)
    let inner = float2(r.z - s.padding.y - s.padding.w, r.w - s.padding.x - s.padding.z)
    var childClip = clip[i]
    if flags[i].contains(.clips) {
      childClip = float4(max(childClip.x, r.x), max(childClip.y, r.y), min(childClip.z, r.x + r.z), min(childClip.w, r.y + r.w))
    }

    var scroll = float2.zero
    if k == .scroll {
      scroll = self.scrolls.values[payload].offset
    }

    if main >= 0 {
      var content: Float = 0
      var count = 0
      var c = firstChild[i]
      while c >= 0 {
        if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
        content += size[Int(c)][main]
        count += 1
        c = nextSibling[Int(c)]
      }
      content += s.spacing * Float(max(count - 1, 0))
      let cross = 1 - main
      var cursor = origin[main] + max(0, inner[main] - content) * s.align[main] - scroll[main]
      // On a text baseline: the room above the baseline and below it, over every child.
      let baseline = main == 0 && k == .hstack && !flags[i].isDisjoint(with: .baselines)
      var above: Float = 0, below: Float = 0
      if baseline {
        let last = flags[i].contains(.lastBaseline)
        c = firstChild[i]
        while c >= 0 {
          if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
          let b = self.baselineOffset(Int(c), last: last)
          above = max(above, b)
          below = max(below, size[Int(c)].y - b)
          c = nextSibling[Int(c)]
        }
      }
      c = firstChild[i]
      while c >= 0 {
        if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
        let ci = Int(c)
        let cs = size[ci]
        var p = float2.zero
        p[main] = cursor
        if baseline {
          let b = self.baselineOffset(ci, last: flags[i].contains(.lastBaseline))
          p[cross] = origin[cross] + (inner[cross] - (above + below)) * s.align[cross] + (above - b) - scroll[cross]
        } else {
          p[cross] = origin[cross] + (inner[cross] - cs[cross]) * s.align[cross] - scroll[cross]
        }
        p += spec[ci].offset
        rect[ci] = float4(p.x, p.y, cs.x, cs.y)
        clip[ci] = childClip
        cursor += cs[main] + s.spacing
        c = nextSibling[ci]
      }
      if k == .scroll {
        self.scrolls.values[payload].contentSize[main] = content
        self.scrolls.values[payload].contentSize[cross] = count > 0 ? size[Int(firstChild[i])][cross] : 0
        self.scrolls.values[payload].viewport = inner
        self.scrolls.values[payload].origin = origin
      }
    } else {
      var c = firstChild[i]
      while c >= 0 {
        if skipsLayout(flags[Int(c)]) { c = nextSibling[Int(c)]; continue }
        let ci = Int(c)
        let cs = size[ci]
        let p = origin + (inner - cs) * s.align + spec[ci].offset
        rect[ci] = float4(p.x, p.y, cs.x, cs.y)
        clip[ci] = childClip
        c = nextSibling[ci]
      }
    }
  }

  /// Where the baseline of node `c` lies, down from its top: the first line's (the last's with
  /// `last`) of a text, where the text is drawn in its rect; its bottom for anything else, as
  /// SwiftUI has it for a view without text.
  @inline(__always)
  private func baselineOffset(_ c: Int, last: Bool) -> Float {
    let height = self.nodes.size[c].y
    guard self.nodes.kind[c] == .text else { return height }
    let t = self.nodes.texts[self.nodes.payload[c]]
    guard t.layout >= 0 else { return height }
    let s = self.nodes.spec[c]
    let textHeight = self.textCache.size(t.layout).y
    let lines = self.textCache.baselines(t.layout)
    let inner = height - s.padding.x - s.padding.z
    return s.padding.x + (inner - textHeight) * s.align.y + (last ? lines.y : lines.x)
  }

  /// An overlay root (a popover, a menu, a sheet): left out of its parent's layout, it takes the
  /// size of its content within the window (all of the window for a cover), and on the vertical
  /// pass is placed against its anchor's rect, kept inside the window.
  private func layoutOverlay(
    _ i: Int, axis: Int, size: UnsafeMutablePointer<float2>, rect: UnsafeMutablePointer<float4>, clip: UnsafeMutablePointer<float4>
  ) {
    let o = self.nodes.overlays[self.nodes.payload[i]]
    let window = self.size
    if o.placement == OverlayPlacement.cover.rawValue {
      size[i][axis] = window[axis]
    } else {
      size[i][axis] = min(size[i][axis], window[axis] - 2 * o.gap)
    }
    guard axis == 1 else { return }
    let s = size[i]
    var p = float2.zero
    let anchor = o.anchor >= 0 ? rect[Int(o.anchor)] : float4(o.point.x, o.point.y, 0, 0)
    switch OverlayPlacement(rawValue: o.placement) ?? .below {
    case .below:
      p = float2(anchor.x, anchor.y + anchor.w + o.gap)
      // Flips above when it would leave the window's bottom and there is room above.
      if p.y + s.y > window.y, anchor.y - o.gap - s.y >= 0 { p.y = anchor.y - o.gap - s.y }
    case .above:
      p = float2(anchor.x, anchor.y - o.gap - s.y)
      if p.y < 0 { p.y = anchor.y + anchor.w + o.gap }
    case .pointer:
      p = float2(anchor.x + o.gap, anchor.y + o.gap)
    case .center:
      p = (window - s) * 0.5
    case .top:
      p = float2((window.x - s.x) * 0.5, o.gap)
    case .cover:
      p = .zero
    }
    p.x = min(max(p.x, o.gap), max(o.gap, window.x - s.x - o.gap))
    p.y = min(max(p.y, o.gap), max(o.gap, window.y - s.y - o.gap))
    if OverlayPlacement(rawValue: o.placement) == .cover { p = .zero }
    rect[i] = float4(p.x, p.y, s.x, s.y)
    clip[i] = float4(0, 0, window.x, window.y)
  }

  /// A text node's size along `axis`, and whether it can shrink (wrap) across: on the width pass
  /// its natural one-line width, on the height pass its height wrapped at `width`.
  @inline(__always)
  private func measureText(
    _ index: Int32, texts: UnsafeMutablePointer<TextPayload>, fontKeys: [UInt64], frame: UInt32, axis: Int, width: Float
  ) -> (Float, Bool) {
    let t = texts[Int(index)]
    let fontKey = t.rich >= 0 ? self.richFontKey(t.rich) : fontKeys[Int(t.role.raw)]
    let naturalKey = TextCache.key(textHash: t.hash, fontKey: fontKey, width: .infinity, lineLimit: t.lineLimit)
    let cache = self.textCache
    let natural = cache.slot(naturalKey, frame: frame) { self.shape(t, width: .infinity) }
    let naturalSize = cache.size(natural)
    if axis == 0 {
      texts[Int(index)].layout = natural
      return (naturalSize.x, t.lineLimit != 1)
    }
    // Wrapped only when the final width is short of the natural one.
    var slot = natural
    if width < naturalSize.x - 0.5 {
      let key = TextCache.key(textHash: t.hash, fontKey: fontKey, width: max(width, 1).rounded(.up), lineLimit: t.lineLimit)
      slot = cache.slot(key, frame: frame) { self.shape(t, width: max(width, 1).rounded(.up)) }
    }
    texts[Int(index)].layout = slot
    if t.rich >= 0 { self.noteRichLayout(index, slot) }
    return (cache.size(slot).y, false)
  }

  /// Shapes `text` at `width`: a text cache miss. Makes a `String`, the one allocation of text.
  private func shape(_ text: TextPayload, width: Float) -> TextLayout {
    if text.rich >= 0 { return self.shapeRich(text, width: width) }
    let string = self.string(text.text)
    let font = self.fonts.font(text.role)
    return layoutText(
      runs: [TextRunInput(string: string, style: TextRunStyle(font: font))],
      paragraph: TextParagraph(lineLimit: text.lineLimit > 0 ? Int(text.lineLimit) : nil),
      maxSize: width.isFinite ? float2(width, .greatestFiniteMagnitude) : nil,
      keepsFirstLine: true
    )
  }
}
