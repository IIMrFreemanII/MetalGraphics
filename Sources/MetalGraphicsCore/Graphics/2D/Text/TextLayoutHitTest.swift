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

// MARK: - Selection

extension TextLayout {
  /// The line `y` (from the layout's top, in points) is on: the first above it, the last below.
  private func lineIndex(atY y: Float) -> Int {
    var index = 0
    while index + 1 < self.lines.count, self.lines[index + 1].top <= y { index += 1 }
    return index
  }

  /// Where character offset `index` (UTF-16) sits along `line`, from the line's leading edge, in
  /// layout units. Characters with no glyph of their own (spaces) share the gap between the
  /// glyphs around them; those inside a ligature share its advance; those past the last glyph
  /// (trailing spaces) take the line's average advance each.
  private func caretX(_ index: Int32, in line: TextLine) -> Float {
    let glyphs = line.glyphs
    guard let first = glyphs.first else { return 0 }
    if index <= first.cluster {
      let before = first.cluster - line.start
      guard before > 0 else { return first.origin.x }
      return first.origin.x * Float(max(index - line.start, 0)) / Float(before)
    }
    for g in glyphs.indices {
      let glyph = glyphs[g]
      let end = glyph.origin.x + glyph.advance
      let nextCluster = g + 1 < glyphs.count ? glyphs[g + 1].cluster : line.end
      guard index < nextCluster || g + 1 == glyphs.count else { continue }
      if index <= glyph.cluster { return glyph.origin.x }
      let between = nextCluster - glyph.cluster - 1
      if g + 1 < glyphs.count {
        let next = glyphs[g + 1].origin.x
        if next - end > 0.5, between > 0 {
          // Spaces between the two glyphs: the gap, shared.
          return end + (next - end) * Float(index - glyph.cluster - 1) / Float(between)
        }
        // A ligature over several characters: its advance, shared.
        return glyph.origin.x + (end - glyph.origin.x) * Float(index - glyph.cluster) / Float(between + 1)
      }
      // Past the last glyph.
      let average = glyphs.count > 0 ? max(end - first.origin.x, 0) / Float(max(glyph.cluster - first.cluster + 1, 1)) : 0
      return end + average * Float(index - glyph.cluster - 1)
    }
    return glyphs.last.map { $0.origin.x + $0.advance } ?? 0
  }

  /// The character offset (UTF-16) nearest `point`, in this layout's coordinates from its top
  /// left: where a click puts the caret. Above the text is its start, below it its end; on a
  /// line, the caret position nearest the point, before the line's break. A walk over one line:
  /// for a pointer event, never per frame.
  package func characterIndex(atLocal point: float2) -> Int {
    guard let last = self.lines.last else { return 0 }
    let scale = self.fontScale > 0 ? self.fontScale : 1
    let local = point / scale
    if local.y < 0 { return Int(self.lines[0].start) }
    if local.y >= self.size.y { return Int(last.end) }
    let l = self.lineIndex(atY: local.y)
    let line = self.lines[l]
    let x = local.x - line.x
    // The caret stops before the character the line ends on when another line follows (its
    // break, or the space a wrap broke at).
    let end = l + 1 < self.lines.count && line.end > line.start ? line.end - 1 : line.end
    var best = line.start
    var distance = Float.infinity
    var index = line.start
    while index <= end {
      let at = self.caretX(index, in: line)
      let d = abs(at - x)
      if d < distance {
        best = index
        distance = d
      } else if at > x {
        break
      }
      index += 1
    }
    return Int(best)
  }

  /// Calls `body` with the rectangle (x, y, width, height, from the layout's top left) that the
  /// characters `range` (UTF-16) cover on each line they are on; a line the range runs past the
  /// end of reaches its width.
  package func forEachSelectionRect(_ range: Range<Int>, _ body: (float4) -> Void) {
    guard !range.isEmpty else { return }
    let scale = self.fontScale > 0 ? self.fontScale : 1
    let lower = Int32(range.lowerBound), upper = Int32(range.upperBound)
    for l in self.lines.indices {
      let line = self.lines[l]
      guard upper > line.start, lower < max(line.end, line.start + 1) else { continue }
      let from = self.caretX(max(lower, line.start), in: line)
      let runsOn = upper >= line.end && l + 1 < self.lines.count
      var to = runsOn ? max(line.width, from) : self.caretX(min(upper, line.end), in: line)
      if runsOn { to += 4 }
      guard to > from else { continue }
      let bottom = l + 1 < self.lines.count ? self.lines[l + 1].top : self.size.y
      body(float4((line.x + from) * scale, line.top * scale, (to - from) * scale, (bottom - line.top) * scale))
    }
  }
}
