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
    graphics.theme = self.theme
    var clips = self.scratchClips
    var clipEnds = self.scratchClipEnds
    clips.removeAll()
    clipEnds.removeAll()
    defer { self.scratchClips = clips; self.scratchClipEnds = clipEnds }
    // The clip around the content: the window for a window's content; for an embedded region,
    // its own rect within whatever clip the retained tree drew it under, restored afterwards.
    let outerClip = graphics.currentClipIndex
    var root = float4(self.origin.x, self.origin.y, self.origin.x + self.size.x, self.origin.y + self.size.y)
    if let outer = graphics.currentClipBounds {
      root = float4(max(root.x, outer.x), max(root.y, outer.y), min(root.z, outer.z), min(root.w, outer.w))
    }
    clips.append(root)
    clipEnds.append(Int32(n) + 1)
    graphics.setClip(min: float2(root.x, root.y), max: float2(max(root.z, root.x), max(root.w, root.y)))
    defer { graphics.setClip(outerClip) }

    let flags = self.nodes.flags.base
    let end = self.nodes.end.base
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
      self.drawNode(i, graphics, &clips, &clipEnds)
      i += 1
    }
    for o in 0..<overlays.count {
      let start = Int(overlays[o])
      self.popClips(to: start, graphics, &clips, &clipEnds, force: true)
      // Overlays draw over the whole window, not just the content's clip.
      graphics.setClip(outerClip)
      self.disabledUntil = 0
      for j in start..<Int(end[start]) {
        self.drawNode(j, graphics, &clips, &clipEnds)
      }
    }
  }

  @inline(__always)
  private func popClips(to i: Int, _ graphics: Graphics2D, _ clips: inout Column<float4>, _ clipEnds: inout Column<Int32>, force: Bool = false) {
    var popped = false
    // The content's own clip (the first) stays until the scan ends.
    while clipEnds.count > 1, force || Int(clipEnds[clipEnds.count - 1]) <= i {
      clipEnds.count -= 1
      clips.count -= 1
      popped = true
    }
    if popped {
      let c = clips[clips.count - 1]
      graphics.setClip(min: float2(c.x, c.y), max: float2(max(c.z, c.x), max(c.w, c.y)))
    }
  }

  @inline(__always)
  private func drawNode(_ i: Int, _ graphics: Graphics2D, _ clips: inout Column<float4>, _ clipEnds: inout Column<Int32>) {
    self.popClips(to: i, graphics, &clips, &clipEnds)
    let r = self.nodes.rect[i]
    let f = self.nodes.flags[i]
    // Graphics2D draws centred on its window; the content sits at `origin` in it.
    let half = graphics.size * 0.5 - self.origin
    let position = float2(r.x, r.y) - half
    let size = float2(r.z, r.w)
    // A disabled node greys out its whole subtree.
    if f.contains(.disabled) { self.disabledUntil = max(self.disabledUntil, Int(self.nodes.end[i])) }
    let dim: Float = i < self.disabledUntil ? 0.4 : 1

    let p = self.nodes.paint[i]
    if p >= 0 {
      let paint = self.nodes.paints[p]
      var radii = paint.radii
      if f.contains(.capsule) { radii = float4(repeating: min(size.x, size.y) * 0.5) }
      if paint.glass >= 0, let role = ThemeMaterial(rawValue: Int(paint.glass)) {
        let material = self.theme[role]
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
        graphics.draw(roundedRect: position, size: size, radii: radii, color: stroke, strokeWidth: paint.strokeWidth)
      }
    }

    if self.nodes.kind[i] == .text {
      let t = self.nodes.texts[self.nodes.payload[i]]
      if t.layout >= 0 {
        let s = self.nodes.spec[i]
        let layoutSize = self.textCache.size(t.layout)
        let innerWidth = r.z - s.padding.y - s.padding.w
        let innerHeight = r.w - s.padding.x - s.padding.z
        let origin = float2(
          r.x + s.padding.y + max(0, innerWidth - layoutSize.x) * s.align.x,
          r.y + s.padding.x + (innerHeight - layoutSize.y) * s.align.y
        )
        var color = t.color
        color.w *= dim
        graphics.draw(textLayout: self.textCache.layouts[Int(t.layout)], at: origin - half, color: color)
      }
    }

    if self.nodes.kind[i] == .image {
      self.drawImage(i, graphics, position: position, size: size, dim: dim)
    }

    if f.contains(.clips), i > 0 {
      var c = float4(r.x + self.origin.x, r.y + self.origin.y, r.x + r.z + self.origin.x, r.y + r.w + self.origin.y)
      if clips.count > 0 {
        let outer = clips[clips.count - 1]
        c = float4(max(c.x, outer.x), max(c.y, outer.y), min(c.z, outer.z), min(c.w, outer.w))
      }
      clips.append(c)
      clipEnds.append(self.nodes.end[i])
      graphics.setClip(min: float2(c.x, c.y), max: float2(max(c.z, c.x), max(c.w, c.y)))
    }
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
      guard f.contains(.interactive), !f.contains(.disabled) else { return false }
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
    let paint = self.nodes.paint.base, payload = self.nodes.payload.base
    for i in 0..<n {
      add(UInt64(kind[i].rawValue) | UInt64(flags[i].rawValue) << 8)
      add(rect[i])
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
      } else if kind[i] == .image {
        let p = self.nodes.images[payload[i]]
        add(UInt64(UInt32(bitPattern: p.source)) | UInt64(p.mode.rawValue) << 32 | (p.template ? 1 << 40 : 0))
        add(p.tint)
      }
    }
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
    return m.tooltip ? self.string(m.label) : nil
  }
}
