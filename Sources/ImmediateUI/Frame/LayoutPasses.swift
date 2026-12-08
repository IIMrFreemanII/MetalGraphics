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
        let (natural, shrinkable) = self.measureText(payload[i], axis: axis, width: size[i].x - (s.padding.y + s.padding.w))
        fit = natural
        least = shrinkable ? 0 : natural
      case .spacer, .shape, .divider, .icon:
        fit = 0
        least = 0
      case .image, .canvas:
        // `natural` is sized by a fixed spec; `fit` takes its height from its width.
        let (mode, natural) = k == .image
          ? (self.nodes.images[payload[i]].mode, self.nodes.images[payload[i]].natural)
          : (self.nodes.canvases[payload[i]].mode, self.nodes.canvases[payload[i]].units)
        if mode == .fit, axis == 1, natural.x > 0 {
          fit = max(0, size[i].x - (s.padding.y + s.padding.w)) * natural.y / natural.x
          least = fit
        } else {
          fit = 0
          least = 0
        }
      default:
        let main = self.mainAxis(k, flags[i])
        var c = firstChild[i]
        var count = 0
        while c >= 0 {
          if flags[Int(c)].contains(.overlay) { c = nextSibling[Int(c)]; continue }
          let cs = size[Int(c)][axis], cm = minSize[Int(c)][axis]
          if main == axis {
            fit += cs
            least += cm
          } else {
            fit = max(fit, cs)
            least = max(least, cm)
          }
          count += 1
          c = nextSibling[Int(c)]
        }
        if main == axis, count > 1 {
          fit += s.spacing * Float(count - 1)
          least += s.spacing * Float(count - 1)
        }
        // A scroll view can be smaller than its content along the axis it scrolls.
        if k == .scroll, main == axis { least = 0 }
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

    for i in 0..<n {
      if i > 0, flags[i].contains(.overlay) { self.layoutOverlay(i, axis: axis, size: size, rect: rect, clip: clip) }
      var c = firstChild[i]
      guard c >= 0 else { continue }
      let s = spec[i]
      let k = kind[i]
      let lead = axis == 0 ? s.padding.y : s.padding.x
      let inner = size[i][axis] - lead - (axis == 0 ? s.padding.w : s.padding.z)
      let main = self.mainAxis(k, flags[i])
      let scrolls = k == .scroll && main == axis

      if main == axis && !scrolls {
        // Along the stack: everyone starts at their content size; spare room goes to the ones
        // that fill, a shortfall comes out of the ones that can shrink.
        var total: Float = 0
        var count = 0
        var growers = 0
        var shrinkable: Float = 0
        while c >= 0 {
          if flags[Int(c)].contains(.overlay) { c = nextSibling[Int(c)]; continue }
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
              if flags[Int(c)].contains(.overlay) { c = nextSibling[Int(c)]; continue }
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
            if flags[Int(c)].contains(.overlay) { c = nextSibling[Int(c)]; continue }
            let ci = Int(c)
            size[ci][axis] -= (size[ci][axis] - minSize[ci][axis]) * factor
            c = nextSibling[ci]
          }
        }
      } else {
        // Across a stack, in an overlay, or along a scroll view's axis.
        while c >= 0 {
          if flags[Int(c)].contains(.overlay) { c = nextSibling[Int(c)]; continue }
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
        if flags[Int(c)].contains(.overlay) { c = nextSibling[Int(c)]; continue }
        content += size[Int(c)][main]
        count += 1
        c = nextSibling[Int(c)]
      }
      content += s.spacing * Float(max(count - 1, 0))
      let cross = 1 - main
      var cursor = origin[main] + max(0, inner[main] - content) * s.align[main] - scroll[main]
      c = firstChild[i]
      while c >= 0 {
        if flags[Int(c)].contains(.overlay) { c = nextSibling[Int(c)]; continue }
        let ci = Int(c)
        let cs = size[ci]
        var p = float2.zero
        p[main] = cursor
        p[cross] = origin[cross] + (inner[cross] - cs[cross]) * s.align[cross] - scroll[cross]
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
        if flags[Int(c)].contains(.overlay) { c = nextSibling[Int(c)]; continue }
        let ci = Int(c)
        let cs = size[ci]
        let p = origin + (inner - cs) * s.align + spec[ci].offset
        rect[ci] = float4(p.x, p.y, cs.x, cs.y)
        clip[ci] = childClip
        c = nextSibling[ci]
      }
    }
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
  private func measureText(_ index: Int32, axis: Int, width: Float) -> (Float, Bool) {
    let t = self.nodes.texts[index]
    let fontKey = self.fonts.key(t.role)
    let naturalKey = TextCache.key(textHash: t.hash, fontKey: fontKey, width: .infinity, lineLimit: t.lineLimit)
    let natural = self.textCache.slot(naturalKey, frame: self.frame) { self.shape(t, width: .infinity) }
    let naturalSize = self.textCache.size(natural)
    if axis == 0 {
      self.nodes.texts[index].layout = natural
      return (naturalSize.x, t.lineLimit != 1)
    }
    // Wrapped only when the final width is short of the natural one.
    var slot = natural
    if width < naturalSize.x - 0.5 {
      let key = TextCache.key(textHash: t.hash, fontKey: fontKey, width: max(width, 1).rounded(.up), lineLimit: t.lineLimit)
      slot = self.textCache.slot(key, frame: self.frame) { self.shape(t, width: max(width, 1).rounded(.up)) }
    }
    self.nodes.texts[index].layout = slot
    return (self.textCache.size(slot).y, false)
  }

  /// Shapes `text` at `width`: a text cache miss. Makes a `String`, the one allocation of text.
  private func shape(_ text: TextPayload, width: Float) -> TextLayout {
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
