import MetalGraphicsCore

extension ImmediateContext {
  /// Works out the empty parts of the title bar's strip, `top` points high and `width` wide, from
  /// this frame's layout: the strip less every interactive node and overlay that crosses it, as
  /// x spans. A modal overlay leaves none. Into `titleBarDragRegions`; true when they changed.
  ///
  /// Runs after layout. One linear scan of the nodes, no allocation unless the regions change.
  package func updateTitleBarDragRegions(top: Float, width: Float) -> Bool {
    var spans = self.scratchTitleSpans
    spans.removeAll()
    defer { self.scratchTitleSpans = spans }
    var modal = false
    let n = self.nodes.count
    if top > 0, n > 0 {
      let flags = self.nodes.flags.base, end = self.nodes.end.base
      let rect = self.nodes.rect.base, clip = self.nodes.clip.base
      var i = 0
      while i < n {
        let f = flags[i]
        if f.contains(.hidden) {
          i = Int(end[i])
          continue
        }
        let overlay = f.contains(.overlay)
        if overlay, f.contains(.modal) {
          modal = true
          break
        }
        if overlay || (f.contains(.interactive) && !f.contains(.noHit)) {
          let r = rect[i], c = clip[i]
          let x0 = max(r.x, c.x), x1 = min(r.x + r.z, c.z)
          let y0 = max(r.y, c.y), y1 = min(r.y + r.w, c.w)
          if x1 > x0, y1 > y0, y0 < top, y1 > 0 { spans.append(float2(x0, x1)) }
        }
        i += 1
      }
    }
    // By their start: a handful at most, so an insertion sort, in place.
    let s = spans.base
    if spans.count > 1 {
      for a in 1..<spans.count {
        let v = s[a]
        var b = a - 1
        while b >= 0, s[b].x > v.x {
          s[b + 1] = s[b]
          b -= 1
        }
        s[b + 1] = v
      }
    }
    // Compare the gaps with the regions last reported as they are found; build anew only on a change.
    var changed = false
    var count = 0
    let old = self.titleBarDragRegions
    @inline(__always) func gap(_ from: Float, _ to: Float) {
      guard to > from else { return }
      let region = float4(from, 0, to - from, top)
      if count >= old.count || old[count] != region { changed = true }
      count += 1
    }
    if top > 0, !modal {
      var x: Float = 0
      for k in 0..<spans.count {
        gap(x, s[k].x)
        x = max(x, s[k].y)
      }
      gap(x, width)
    }
    if count != old.count { changed = true }
    guard changed else { return false }
    var regions: [float4] = []
    regions.reserveCapacity(count)
    if top > 0, !modal {
      var x: Float = 0
      for k in 0..<spans.count {
        if s[k].x > x { regions.append(float4(x, 0, s[k].x - x, top)) }
        x = max(x, s[k].y)
      }
      if width > x { regions.append(float4(x, 0, width - x, top)) }
    }
    self.titleBarDragRegions = regions
    return true
  }
}
