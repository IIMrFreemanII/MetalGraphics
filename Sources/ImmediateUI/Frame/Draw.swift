import MetalGraphicsCore
import simd

extension ImmediateContext {
  // MARK: Drawing

  /// Draws the frame: one forward scan in paint order, overlay subtrees after the rest. Each
  /// node's paint (glass, fill, outline), then its own content (text); a clipping node clips its
  /// subtree until the scan leaves it.
  package func render(_ graphics: Graphics2D) {
    let n = self.nodes.count
    guard n > 0 else { return }
    graphics.theme = self.scopedThemes[0]
    self.drawThemeIndex = 0
    defer {
      // Whatever scope the scan ended in, the next thing drawn with these graphics is the window's.
      graphics.theme = self.scopedThemes[0]
      self.drawThemeIndex = 0
    }
    var clips = self.scratchClips
    var clipEnds = self.scratchClipEnds
    var effects = self.scratchEffects
    clips.removeAll()
    clipEnds.removeAll()
    self.scratchClipGPU.removeAll()
    self.scratchClipRounded.removeAll()
    self.scratchClipBar.removeAll()
    self.scratchClipBarColor.removeAll()
    effects.removeAll()
    defer { self.scratchClips = clips; self.scratchClipEnds = clipEnds; self.scratchEffects = effects }
    // The clip around the content: the window for a window's content; for an embedded region,
    // its own rect within whatever clip the retained tree drew it under, restored afterwards.
    let outerClip = graphics.currentClipIndex
    var root = float4(self.origin.x, self.origin.y, self.origin.x + self.size.x, self.origin.y + self.size.y)
    if let outer = graphics.currentClipBounds {
      root = float4(max(root.x, outer.x), max(root.y, outer.y), min(root.z, outer.z), min(root.w, outer.w))
    }
    clips.append(root)
    clipEnds.append(Int32.max)
    graphics.setClip(min: float2(root.x, root.y), max: float2(max(root.z, root.x), max(root.w, root.y)))
    self.scratchClipGPU.append(graphics.currentClipIndex)
    self.scratchClipRounded.append(0)
    self.scratchClipBar.append(.zero)
    self.scratchClipBarColor.append(.zero)
    defer { graphics.setClip(outerClip) }

    let nodes = self.nodes
    let flags = nodes.flags.base
    let end = nodes.end.base
    var overlays = self.scratchOverlays
    overlays.removeAll()
    defer { self.scratchOverlays = overlays }

    self.disabledUntil = 0
    var i = 0
    while i < n {
      if i > 0, flags[i].contains(.overlay) {
        overlays.append(Int32(i))
        i = Int(end[i])
        continue
      }
      // A `firstThatFits` candidate that did not win: nothing of it is drawn.
      if flags[i].contains(.hidden) {
        i = Int(end[i])
        continue
      }
      self.drawNode(i, nodes, graphics, &clips, &clipEnds, &effects)
      i += 1
    }
    self.popEffects(to: Int.max, graphics, &effects)
    // Removed subtrees playing their removal, over the content, under the overlays.
    if self.ghosts.count > 0 {
      let ghostNodes = self.ghostNodes
      for g in 0..<self.ghosts.count {
        let ghost = self.ghosts[g]
        self.popClips(to: 0, graphics, &clips, &clipEnds, force: true)
        self.disabledUntil = 0
        for j in Int(ghost.first)..<Int(ghost.end) {
          self.drawNode(j, ghostNodes, graphics, &clips, &clipEnds, &effects)
        }
        self.popEffects(to: Int.max, graphics, &effects)
      }
    }
    for o in 0..<overlays.count {
      let start = Int(overlays[o])
      self.popClips(to: start, graphics, &clips, &clipEnds, force: true)
      // Overlays draw over the whole window, not just the content's clip.
      graphics.setClip(outerClip)
      self.disabledUntil = 0
      for j in start..<Int(end[start]) {
        self.drawNode(j, nodes, graphics, &clips, &clipEnds, &effects)
      }
      self.popEffects(to: Int.max, graphics, &effects)
    }
    // Scroll views still open at the end of the scan draw their bars.
    self.popClips(to: 0, graphics, &clips, &clipEnds, force: true)
    if self.debugOutline { self.drawOutline(graphics, outerClip: outerClip, range: 0..<n) }
    for r in 0..<self.outlineRequests.count {
      for k in 0..<self.captures.count where self.captures[k].id == self.outlineRequests[r] {
        self.drawOutline(graphics, outerClip: outerClip, range: Int(self.captures[k].start)..<Int(self.captures[k].end))
      }
    }
  }

  @inline(__always)
  private func popClips(to i: Int, _ graphics: Graphics2D, _ clips: inout Column<float4>, _ clipEnds: inout Column<Int32>, force: Bool = false) {
    var popped = false
    // The content's own clip (the first) stays until the scan ends.
    while clipEnds.count > 1, force || Int(clipEnds[clipEnds.count - 1]) <= i {
      // A scroll view's bar, over its content, inside its own clip.
      let top = clipEnds.count - 1
      let barColor = self.scratchClipBarColor[top]
      if barColor.w > 0 {
        let bar = self.scratchClipBar[top]
        graphics.setClip(self.scratchClipGPU[top])
        graphics.draw(roundedRect: float2(bar.x, bar.y), size: float2(bar.z, bar.w), radii: .zero, color: barColor)
      }
      self.scratchClipBar.count -= 1
      self.scratchClipBarColor.count -= 1
      clipEnds.count -= 1
      clips.count -= 1
      self.scratchClipGPU.count -= 1
      self.scratchClipRounded.count -= 1
      popped = true
    }
    if popped { graphics.setClip(self.scratchClipGPU[self.scratchClipGPU.count - 1]) }
  }

  /// Leaves every effect that ends at or before `i`; a shadow left puts back the ones around it.
  @inline(__always)
  private func popEffects(to i: Int, _ graphics: Graphics2D, _ effects: inout Column<EffectFrame>) {
    var poppedShadow = false
    while effects.count > 0, Int(effects[effects.count - 1].end) <= i {
      if effects[effects.count - 1].shadowColor.w != 0 { poppedShadow = true }
      effects.count -= 1
    }
    guard poppedShadow else { return }
    graphics.resetShadows()
    for k in 0..<effects.count where effects[k].shadowColor.w != 0 {
      let e = effects[k]
      graphics.addShadow(ShadowState(color: e.shadowColor, sigma: e.shadowSigma, offset: e.shadowOffset, clip: e.shadowClip))
    }
  }

  @inline(__always)
  private func drawNode(
    _ i: Int, _ nodes: Nodes, _ graphics: Graphics2D, _ clips: inout Column<float4>, _ clipEnds: inout Column<Int32>,
    _ effects: inout Column<EffectFrame>
  ) {
    self.popClips(to: i, graphics, &clips, &clipEnds)
    self.popEffects(to: i, graphics, &effects)
    self.useTheme(nodes.themeIndex[i], graphics)
    let r = nodes.rect[i]
    let f = nodes.flags[i]
    // Graphics2D draws centred on its window; the content sits at `origin` in it.
    let half = graphics.size * 0.5 - self.origin
    let layoutPosition = float2(r.x, r.y) - half
    let layoutSize = float2(r.z, r.w)

    // Its effect on top of the ones it is inside: scale about its anchor, then move.
    var e = effects.count > 0 ? effects[effects.count - 1] : EffectFrame.identity
    let fx = nodes.effect[i]
    if fx >= 0 {
      let p = nodes.effects[fx]
      let pivot = layoutPosition + layoutSize * p.anchor
      let local = pivot * (1 - p.scale) + p.offset + p.offsetFraction * layoutSize
      var next = e
      next.opacity = e.opacity * p.opacity
      next.scale = e.scale * p.scale
      next.translate = local * e.scale + e.translate
      next.end = nodes.end[i]
      next.shadowColor = .zero
      if p.hasShadow {
        next.shadowColor = p.shadowColor
        next.shadowSigma = max(p.shadowRadius, 0) * ShadowState.sigmaPerRadius * next.scale
        next.shadowOffset = p.shadowOffset * next.scale
        next.shadowClip = graphics.currentClipIndex
        graphics.addShadow(ShadowState(color: next.shadowColor, sigma: next.shadowSigma, offset: next.shadowOffset, clip: next.shadowClip))
      }
      effects.append(next)
      e = next
    }
    let k = e.scale
    let position = e.apply(layoutPosition)
    let size = layoutSize * k
    // A disabled node greys out its whole subtree.
    if f.contains(.disabled) { self.disabledUntil = max(self.disabledUntil, Int(nodes.end[i])) }
    let dim: Float = (i < self.disabledUntil ? 0.4 : 1) * e.opacity

    let p = nodes.paint[i]
    if p >= 0, dim > 0 {
      let paint = nodes.paints[p]
      var radii = paint.radii * k
      if f.contains(.capsule) { radii = float4(repeating: min(size.x, size.y) * 0.5) }
      if paint.glass >= 0, let role = ThemeMaterial(rawValue: Int(paint.glass)) {
        let material = graphics.theme[role]
        graphics.draw(
          glass: position, size: size, radii: radii, material: material,
          sigma: max(material.blurRadius, 0) * ShadowState.sigmaPerRadius, opacity: paint.opacity * dim
        )
      }
      if paint.fill.w != 0 {
        var fill = paint.fill
        fill.w *= dim
        graphics.draw(roundedRect: position, size: size, radii: radii, color: fill)
      }
      if paint.strokeWidth > 0, paint.stroke.w != 0 {
        var stroke = paint.stroke
        stroke.w *= dim
        graphics.draw(roundedRect: position, size: size, radii: radii, color: stroke, strokeWidth: paint.strokeWidth * k)
      }
    }

    let kind = nodes.kind[i]
    if kind == .text, dim > 0 {
      let t = nodes.texts[nodes.payload[i]]
      if t.layout >= 0 {
        let s = nodes.spec[i]
        let textSize = self.textCache.size(t.layout)
        let innerWidth = r.z - s.padding.y - s.padding.w
        let innerHeight = r.w - s.padding.x - s.padding.z
        let origin = float2(
          r.x + s.padding.y + max(0, innerWidth - textSize.x) * s.align.x,
          r.y + s.padding.x + (innerHeight - textSize.y) * s.align.y
        )
        var color = t.color
        color.w *= dim
        if t.rich >= 0 {
          let rich = nodes.richs[t.rich]
          self.richPaintScratch.removeAll(keepingCapacity: true)
          for r in 0..<Int(rich.count) {
            let p = nodes.richPaints[rich.paintStart + Int32(r)]
            var text = p.text, underline = p.underline, strike = p.strikethrough
            text.w *= dim; underline.w *= dim; strike.w *= dim
            self.richPaintScratch.append(TextRunPaint(text: text, underline: underline, strikethrough: strike))
          }
          graphics.draw(
            textLayout: self.textCache.layouts[Int(t.layout)], at: e.apply(origin - half), color: color,
            paints: self.richPaintScratch, scale: k)
        } else {
          graphics.draw(textLayout: self.textCache.layouts[Int(t.layout)], at: e.apply(origin - half), color: color, scale: k)
        }
      }
    } else if kind == .image, dim > 0 {
      self.drawImage(i, nodes, graphics, position: position, size: size, scale: k, dim: dim)
    } else if kind == .icon, dim > 0 {
      self.drawGlyph(i, nodes, graphics, position: position, size: size, scale: k, dim: dim)
    } else if kind == .canvas, dim > 0 {
      self.drawCanvas(i, nodes, graphics, position: position, size: size, scale: k, dim: dim)
    } else if kind == .chart, dim > 0 {
      self.drawChart(i, nodes, graphics, position: position, size: size, scale: k, dim: dim)
    }

    if f.contains(.clips), i > 0 {
      let topLeft = position + graphics.size * 0.5
      var c = float4(topLeft.x, topLeft.y, topLeft.x + size.x, topLeft.y + size.y)
      if clips.count > 0 {
        let outer = clips[clips.count - 1]
        c = float4(max(c.x, outer.x), max(c.y, outer.y), min(c.z, outer.z), min(c.w, outer.w))
      }
      // A rounded node clips to its rounded shape, as `ClipElement(shape:)`: the renderer's own
      // clip entry, chained to the rounded one around it. A plain one under a rounded clip
      // chains too, so the rounding above still cuts what it holds.
      var radii = float4.zero
      if p >= 0 {
        radii = nodes.paints[p].radii * k
        if f.contains(.capsule) { radii = float4(repeating: min(size.x, size.y) * 0.5) }
        radii = simd_clamp(radii, .zero, float4(repeating: max(min(size.x, size.y) * 0.5, 0)))
      }
      let rounded = self.scratchClipRounded[self.scratchClipRounded.count - 1]
      let bounds = float2(max(c.z, c.x), max(c.w, c.y))
      let gpu: Int32
      var chain = rounded
      if radii == .zero, rounded == 0 {
        graphics.setClip(min: float2(c.x, c.y), max: bounds)
        gpu = graphics.currentClipIndex
      } else {
        gpu = graphics.addClip(
          bounds: ClipRect(min: float2(c.x, c.y), max: bounds),
          rect: ClipRect(min: float2(topLeft.x, topLeft.y), max: float2(topLeft.x + size.x, topLeft.y + size.y)),
          radii: radii, rounded: rounded
        )
        graphics.setClip(gpu)
        if radii != .zero { chain = gpu }
      }
      clips.append(c)
      clipEnds.append(nodes.end[i])
      self.scratchClipGPU.append(gpu)
      self.scratchClipRounded.append(chain)
      // A scroll view of this frame's (not a removed one's ghost) draws its bar as the scan
      // leaves it: the retained `ScrollViewIndicator`, along the edge of the axis it scrolls.
      var bar = float4.zero, barColor = float4.zero
      let slot = nodes.payload[i]
      if kind == .scroll, dim > 0, nodes.kind.base == self.nodes.kind.base, slot >= 0, slot < self.scrolls.values.count {
        let state = self.scrolls.values[slot]
        let opacity = self.scrollBarOpacity(state)
        let main = f.contains(.horizontal) ? 0 : 1, cross = 1 - main
        let inset = Self.scrollBarInset, thickness = Self.scrollBarThickness
        let limit = state.contentSize[main] - state.viewport[main]
        let track = layoutSize[main] - inset * 2
        if opacity > 0, limit > 0, track > 0, state.contentSize[main] > 0 {
          let length = min(max(track * state.viewport[main] / state.contentSize[main], Self.scrollBarMinLength), track)
          let progress = min(max(state.offset[main] / limit, 0), 1)
          var origin = float2.zero, extent = float2.zero
          origin[main] = layoutPosition[main] + inset + (track - length) * progress
          origin[cross] = layoutPosition[cross] + layoutSize[cross] - inset - thickness
          extent[main] = length
          extent[cross] = thickness
          let drawn = e.apply(origin)
          bar = float4(drawn.x, drawn.y, extent.x * k, extent.y * k)
          // The theme's role, in this node's scoped theme.
          barColor = graphics.resolve(.scrollIndicator)
          barColor.w *= opacity * dim
        }
      }
      self.scratchClipBar.append(bar)
      self.scratchClipBarColor.append(barColor)
    }
  }

  /// A scroll bar: as thick and as far from the edge as the retained one, and never shorter
  /// than `scrollBarMinLength`.
  @usableFromInline static var scrollBarThickness: Float { 5 }
  @usableFromInline static var scrollBarInset: Float { 2 }
  @usableFromInline static var scrollBarMinLength: Float { 20 }
  /// How long a scroll bar stays after the scroll view last moved, then how long it takes to
  /// fade out, in seconds: the retained one's.
  @usableFromInline static var scrollBarHold: Double { 0.8 }
  @usableFromInline static var scrollBarFade: Double { 0.3 }

  /// How opaque a scroll view's bar is this frame: 1 while it moves and for `scrollBarHold`
  /// after, then easing out to 0 over `scrollBarFade`.
  @inlinable
  func scrollBarOpacity(_ state: ScrollState) -> Float {
    guard state.flash >= 0 else { return 0 }
    let t = self.time - state.flash
    if t < Self.scrollBarHold { return 1 }
    let u = Float((t - Self.scrollBarHold) / Self.scrollBarFade)
    return u >= 1 ? 0 : 1 - Curve.easeOut(u)
  }

  // MARK: Interaction

  /// Finds the interactive node under the pointer in last frame's layout (what is on screen,
  /// with this frame's pointer): overlays first, then the rest, topmost first. Runs at the start
  /// of a frame, before the columns are reset.
  func resolveHover() {
    let n = self.nodes.count
    self.hoverID = 0
    self.hoverOverlayID = 0
    self.hoverIndex = -1
    self.pointerStyle = .default
    guard n > 0, self.pointerInside else { return }
    let point = self.pointer
    let flags = self.nodes.flags.base, end = self.nodes.end.base
    let rect = self.nodes.rect.base, clip = self.nodes.clip.base, id = self.nodes.id.base

    @inline(__always) func hit(_ j: Int) -> Bool {
      let f = flags[j]
      guard f.contains(.interactive), !f.contains(.disabled), !f.contains(.noHit) else { return false }
      let r = rect[j], c = clip[j]
      return point.x >= max(r.x, c.x) && point.x < min(r.x + r.z, c.z) && point.y >= max(r.y, c.y) && point.y < min(r.y + r.w, c.w)
    }

    // Overlays, the last recorded on top.
    var overlayStarts = self.scratchOverlays
    overlayStarts.removeAll()
    defer { self.scratchOverlays = overlayStarts }
    var j = 1
    while j < n {
      if flags[j].contains(.overlay) {
        overlayStarts.append(Int32(j))
        j = Int(end[j])
      } else {
        j += 1
      }
    }
    var o = overlayStarts.count - 1
    while o >= 0 {
      let start = Int(overlayStarts[o])
      var k = Int(end[start]) - 1
      while k >= start {
        if hit(k) {
          self.hoverID = id[k]
          self.hoverIndex = k
          self.hoverOverlayID = id[start]
          return
        }
        k -= 1
      }
      // A modal overlay takes every press, inside or not: nothing under it is hit.
      if flags[start].contains(.modal) {
        self.hoverID = id[start]
        self.hoverIndex = start
        self.hoverOverlayID = id[start]
        return
      }
      o -= 1
    }
    var k = n - 1
    while k >= 0 {
      if flags[k].contains(.overlay) {
        k -= 1
        continue
      }
      if hit(k) {
        // Not inside an overlay subtree.
        var inside = false
        for q in 0..<overlayStarts.count where k >= Int(overlayStarts[q]) && k < Int(end[Int(overlayStarts[q])]) { inside = true }
        if !inside { self.hoverID = id[k]; self.hoverIndex = k; return }
      }
      k -= 1
    }
  }

  /// Hands this frame's wheel or trackpad delta, in points, to the innermost scroll view under the
  /// pointer in last frame's layout, and what it cannot use (past its end, or along the axis it
  /// does not scroll) to the scroll views around it, as the retained `UIContext` does. The
  /// topmost overlay under the pointer takes the wheel from what is under it, and a modal one
  /// takes it wherever the pointer is. Runs at the start of a frame, after `resolveHover`; costs
  /// nothing on a frame with no wheel.
  func routeWheel() {
    var remaining = self.input.scrollDelta
    let n = self.nodes.count
    guard remaining != .zero, n > 0, self.pointerInside else { return }
    let point = self.pointer
    let kind = self.nodes.kind.base, flags = self.nodes.flags.base, end = self.nodes.end.base
    let rect = self.nodes.rect.base, clip = self.nodes.clip.base, payload = self.nodes.payload.base

    @inline(__always) func under(_ j: Int) -> Bool {
      let r = rect[j], c = clip[j]
      return point.x >= max(r.x, c.x) && point.x < min(r.x + r.z, c.z) && point.y >= max(r.y, c.y) && point.y < min(r.y + r.w, c.w)
    }

    // The part of the tree the pointer is in: the topmost overlay under it (or a modal one),
    // else everything outside the overlays.
    var lo = 0, hi = n, base = true
    var j = 1, top = -1
    while j < n {
      if flags[j].contains(.overlay) {
        if under(j) || flags[j].contains(.modal) { top = j }
        j = Int(end[j])
      } else {
        j += 1
      }
    }
    if top >= 0 { lo = top; hi = Int(end[top]); base = false }

    // The innermost scroll view under the pointer: in pre-order, the last one that contains it.
    var inner = -1
    var k = hi - 1
    while k >= lo {
      if flags[k].contains(.overlay), base {
        // Skip back over an overlay subtree: its nodes are not in this part of the tree.
        k -= 1
        continue
      }
      if kind[k] == .scroll, !flags[k].contains(.hidden), under(k) {
        var inOverlay = false
        if base {
          var q = k - 1
          while q >= 0 { if flags[q].contains(.overlay), Int(end[q]) > k { inOverlay = true; break }; q -= 1 }
        }
        if !inOverlay { inner = k; break }
      }
      k -= 1
    }
    // A zoomable chart under the pointer, inside that scroll view (or with none round it), takes
    // the wheel itself, as it is recorded.
    k = hi - 1
    while k > max(inner, lo - 1) {
      if flags[k].contains(.takesWheel), !flags[k].contains(.hidden), under(k) { return }
      k -= 1
    }
    guard inner >= 0 else { return }

    // It and the scroll views around it, innermost first, each taking what it can.
    k = inner
    while k >= lo {
      if kind[k] == .scroll, k == inner || Int(end[k]) > inner {
        let slot = payload[k]
        if slot >= 0, slot < self.scrolls.values.count {
          let main = flags[k].contains(.horizontal) ? 0 : 1
          var state = self.scrolls.values[slot]
          let limit = max(0, state.contentSize[main] - state.viewport[main])
          let old = state.offset[main]
          let target = min(max(old - remaining[main], 0), limit)
          state.offset[main] = target
          if target != old { state.flash = self.time }
          self.scrolls.values[slot] = state
          remaining[main] -= old - target
          // Less than a point left over is rounding, not a push past the end.
          if abs(remaining[main]) < 0.5 { remaining[main] = 0 }
          if remaining == .zero { return }
        }
      }
      k -= 1
    }
  }

  /// After layout: every interactive node's rect and clip go to its slot, for next frame's input.
  func resolveInteraction() {
    let n = self.nodes.count
    let interact = self.nodes.interact.base, rect = self.nodes.rect.base, clip = self.nodes.clip.base
    for i in 0..<n where interact[i] >= 0 {
      self.interactions.values[interact[i]].rect = rect[i]
      self.interactions.values[interact[i]].clip = clip[i]
    }
    if self.input.leftMouseUp { self.activeID = 0 }
  }

  /// A hash of what this frame draws: kinds, rects, paints and texts. Equal to last frame's, the
  /// window has nothing new to show.
  func hashFrame() -> UInt64 {
    let n = self.nodes.count
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    @inline(__always) func add(_ v: UInt64) { h = IDHash.mix(h ^ v, IDHash.p1) }
    @inline(__always) func add(_ v: float4) {
      add(UInt64(v.x.bitPattern) | UInt64(v.y.bitPattern) << 32)
      add(UInt64(v.z.bitPattern) | UInt64(v.w.bitPattern) << 32)
    }
    let kind = self.nodes.kind.base, flags = self.nodes.flags.base, rect = self.nodes.rect.base
    let themeIndex = self.nodes.themeIndex.base
    let paint = self.nodes.paint.base, payload = self.nodes.payload.base, effect = self.nodes.effect.base
    @inline(__always) func addEffect(_ e: EffectPayload) {
      add(float4(e.opacity, e.scale, e.offset.x, e.offset.y))
      add(float4(e.offsetFraction.x, e.offsetFraction.y, e.anchor.x, e.anchor.y))
      add(e.shadowColor)
      add(float4(e.shadowRadius, e.shadowOffset.x, e.shadowOffset.y, 0))
    }
    for g in 0..<self.ghosts.count {
      add(self.ghosts[g].id)
      addEffect(self.ghostNodes.effects[self.ghosts[g].effect])
    }
    let end = self.nodes.end.base
    var i = 0
    while i < n {
      defer { i += 1 }
      add(UInt64(kind[i].rawValue) | UInt64(flags[i].rawValue) << 8 | UInt64(UInt8(bitPattern: themeIndex[i])) << 32)
      if flags[i].contains(.hidden) {
        // Only that it is hidden counts; nothing under it is drawn.
        i = Int(end[i]) - 1
        continue
      }
      add(rect[i])
      if kind[i] == .scroll, payload[i] >= 0, payload[i] < self.scrolls.values.count {
        // Its bar, fading.
        add(UInt64(self.scrollBarOpacity(self.scrolls.values[payload[i]]).bitPattern))
      }
      if paint[i] >= 0 {
        let p = self.nodes.paints[paint[i]]
        add(p.fill)
        add(p.stroke)
        add(p.radii)
        add(UInt64(p.strokeWidth.bitPattern) | UInt64(UInt8(bitPattern: p.glass)) << 32)
      }
      if kind[i] == .text {
        let t = self.nodes.texts[payload[i]]
        add(t.hash)
        add(t.color)
        add(UInt64(t.layout))
        if t.rich >= 0 { add(self.nodes.richs[t.rich].paintHash) }
      } else if kind[i] == .image {
        let p = self.nodes.images[payload[i]]
        add(UInt64(UInt32(bitPattern: p.source)) | UInt64(p.mode.rawValue) << 32 | (p.template ? 1 << 40 : 0))
        add(p.tint)
      }
      if kind[i] == .icon {
        let g = self.nodes.glyphs[payload[i]]
        add(UInt64(UInt32(bitPattern: g.slot)))
        add(g.color)
        // A moving icon draws something new every frame; a settled one only when it changes.
        let player = self.glyphPlayers[Int(g.slot)]
        add(player.isMoving ? self.time.bitPattern : UInt64(player.active == true ? 1 : player.active == false ? 2 : 3))
      }
      if kind[i] == .chart, payload[i] >= 0 {
        let (a, b) = self.hashChart(self.nodes.charts[payload[i]])
        add(a)
        add(b)
      }
      if kind[i] == .canvas {
        let c = self.nodes.canvases[payload[i]]
        add(UInt64(UInt32(bitPattern: c.count)) | UInt64(c.mode.rawValue) << 32)
        for r in Int(c.first)..<Int(c.first + c.count) {
          let row = self.nodes.canvasRows[r]
          add(UInt64(row.kind.rawValue) | (row.isStroke ? 1 << 8 : 0) | UInt64(UInt32(bitPattern: row.path)) << 16)
          add(row.a)
          add(row.color)
          add(float4(row.b, row.lineWidth, row.trim.x, row.trim.y))
          add(float4(row.rotation, row.scale, row.offset.x, row.offset.y))
          add(float4(row.rotationAnchor.x, row.rotationAnchor.y, row.scaleAnchor.x, row.opacity))
        }
      }
      if effect[i] >= 0 { addEffect(self.nodes.effects[effect[i]]) }
    }
    // The scopes' themes by identity (a new theme from the store redraws), and the outlines asked for.
    for k in 1..<max(self.scopedThemes.count, 1) { add(UInt64(UInt(bitPattern: ObjectIdentifier(self.scopedThemes[k]).hashValue))) }
    for r in 0..<self.outlineRequests.count { add(self.outlineRequests[r]) }
    add(UInt64(self.size.x.bitPattern) | UInt64(self.size.y.bitPattern) << 32)
    return h
  }
}

extension ImmediateContext {
  /// The `.help` of the node `resolveHover` found, from last frame's columns (before they are
  /// reset): allocates its string once, when the hovered widget changes.
  func hoverTooltip() -> String? {
    guard self.hoverIndex >= 0, self.hoverIndex < self.nodes.count else { return nil }
    let meta = self.nodes.meta[self.hoverIndex]
    guard meta >= 0 else { return nil }
    let m = self.nodes.metas[meta]
    if !m.help.isEmpty { return self.string(m.help) }
    return m.tooltip ? self.string(m.label) : nil
  }
}

extension ImmediateContext {
  /// The layout outline: every node's rect stroked 1 point wide, 2 for an interactive one,
  /// tinted by kind in the theme's hues. Over everything, unclipped.
  fileprivate func drawOutline(_ graphics: Graphics2D, outerClip: Int32, range: Range<Int>) {
    graphics.setClip(outerClip)
    let nodes = self.nodes
    let kind = nodes.kind.base, flags = nodes.flags.base, rect = nodes.rect.base
    let half = graphics.size * 0.5 - self.origin
    var i = range.lowerBound
    while i < min(range.upperBound, nodes.count) {
      defer { i += 1 }
      // A hidden `firstThatFits` candidate has no rect worth showing.
      if flags[i].contains(.hidden) { i = Int(nodes.end[i]) - 1; continue }
      let r = rect[i]
      guard r.z > 0, r.w > 0 else { continue }
      let hue: ThemeHue
      switch kind[i] {
      case .root: hue = .gray
      case .vstack: hue = .blue
      case .hstack: hue = .teal
      case .zstack: hue = .indigo
      case .spacer: hue = .brown
      case .text: hue = .green
      case .shape: hue = .pink
      case .scroll: hue = .orange
      case .list: hue = .purple
      case .divider: hue = .yellow
      case .icon: hue = .mint
      case .custom: hue = .red
      case .image: hue = .badgeMethod
      case .canvas: hue = .badgeClass
      case .chart: hue = .teal
      case .fits: hue = .badgeEnum
      }
      self.useTheme(nodes.themeIndex[i], graphics)
      let width: Float = flags[i].contains(.interactive) ? 2 : 1
      graphics.draw(
        roundedRect: float2(r.x, r.y) - half, size: float2(r.z, r.w), radii: .zero, color: .hue(hue, alpha: 0.85), strokeWidth: width)
    }
  }
}
