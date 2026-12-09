import simd

extension TextLayout {
  /// The index into the shaped runs of the glyph under `point`, in this layout's coordinates
  /// (from its top left); nil when the point is not over a glyph. A gap between two glyphs of the
  /// same run (a space inside a link) counts as that run. One pass over one line's glyphs: for a
  /// pointer move, never per frame.
  package func runIndex(atLocal point: float2) -> Int? {
    let scale = self.fontScale
    guard scale > 0 else { return nil }
    let local = point / scale
    guard local.x >= 0, local.y >= 0, local.y < self.size.y, !self.lines.isEmpty else { return nil }
    var lineIndex = 0
    while lineIndex + 1 < self.lines.count, self.lines[lineIndex + 1].top <= local.y {
      lineIndex += 1
    }
    let line = self.lines[lineIndex]
    let x = local.x - line.x
    let glyphs = line.glyphs
    for index in glyphs.indices {
      let glyph = glyphs[index]
      let start = glyph.origin.x
      var end = start + glyph.metrics.boundsMax.x * glyph.emSize
      if index + 1 < glyphs.count, glyphs[index + 1].run == glyph.run, glyphs[index + 1].origin.x > start {
        end = glyphs[index + 1].origin.x
      }
      if x >= start, x < end { return Int(glyph.run) }
    }
    return nil
  }

  /// Calls `body` with the rectangle (x, y, width, height, from the layout's top left) that run
  /// `run` covers on each line it is on: the box a pointer over that part of the run is over.
  package func forEachSegment(ofRun run: Int, _ body: (float4) -> Void) {
    let scale = self.fontScale
    for lineIndex in self.lines.indices {
      let line = self.lines[lineIndex]
      var minX = Float.infinity
      var maxX = -Float.infinity
      let glyphs = line.glyphs
      for index in glyphs.indices where Int(glyphs[index].run) == run {
        let glyph = glyphs[index]
        var end = glyph.origin.x + glyph.metrics.boundsMax.x * glyph.emSize
        if index + 1 < glyphs.count, glyphs[index + 1].run == glyph.run, glyphs[index + 1].origin.x > glyph.origin.x {
          end = glyphs[index + 1].origin.x
        }
        minX = min(minX, glyph.origin.x)
        maxX = max(maxX, end)
      }
      guard maxX > minX else { continue }
      let bottom = lineIndex + 1 < self.lines.count ? self.lines[lineIndex + 1].top : self.size.y
      body(float4((line.x + minX) * scale, line.top * scale, (maxX - minX) * scale, (bottom - line.top) * scale))
    }
  }
}
