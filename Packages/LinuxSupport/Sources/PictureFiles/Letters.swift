public import Foundation

/// Raised letters from a TrueType file as a height picture, laid out as the Mac's app does it with CoreText (no kerning).
public enum Letters {
  public struct Failure: LocalizedError, Equatable, Sendable {
    public let errorDescription: String?
    init(_ why: String) { errorDescription = why }
  }

  /// 65535 on the letters, walls that lean out by `bevel` (a part of the height) beside them, 0 further away; row by row from the top.
  /// Capitals are 0.7 of the height, the text stands in the middle, and the width is `aspect` times the height, or that of the text and a margin.
  /// `narrow` is how wide the letters are for the font's own width.
  public static func heights(_ text: String, font: Data, narrow: Double = 1, aspect: Float?, bevel: Float, rows: Int) throws -> (width: Int, height: Int, values: [UInt16]) {
    guard (16...2048).contains(rows), (0...0.15).contains(bevel) else { throw Failure("Lettering needs 16...2048 rows and a bevel of 0...0.15.") }
    let font = try TrueType(font), tall = Double(rows), scale = 0.7 * tall / max(font.capHeight, 1)
    var lines: [Line] = [], pen = 0.0, points = 0
    for letter in text.unicodeScalars {
      let glyph = try font.glyph(letter.value)
      for contour in try font.contours(glyph) { flatten(contour.map { Point(x: (pen + $0.x) * scale * narrow, y: $0.y * scale, on: $0.on) }, into: &lines) }
      pen += try font.advance(glyph)
      points = lines.count
      guard points <= 2_000_000 else { throw Failure("The text is too long.") }
    }
    guard !lines.isEmpty else { throw Failure("There are no letters to draw.") }
    var (low, high) = (SIMD2<Double>(.infinity, .infinity), SIMD2<Double>(-.infinity, -.infinity))
    for line in lines {
      low = low.replacing(with: line.a, where: line.a .< low)
      high = high.replacing(with: line.a, where: line.a .> high)
    }
    let box = high.x - low.x
    let wide = (aspect.map { Double($0) * tall } ?? box + 0.3 * tall).rounded()
    // Text too long for its picture shrinks, rather than losing its ends.
    let size = min(1, (wide - 0.2 * tall) / box)
    guard wide >= 1, wide <= 16384, size > 0 else { throw Failure("Lettering needs a width of at most 16384 pixels, and more than a fifth of its height.") }
    let width = Int(wide)
    // In pixels, y down.
    let middle = (low.x + high.x) / 2
    func place(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(wide / 2 + size * (p.x - middle), tall / 2 - size * (p.y - 0.35 * tall)) }
    let edges = lines.map { Line(a: place($0.a), b: place($0.b)) }
    let cover = coverage(edges, width, rows), near = distances(edges, width, rows, reach: Double(bevel) * tall * size)
    let values = cover.indices.map { i in
      let inside = Float(cover[i]) / 16
      return UInt16(((inside + (1 - inside) * near[i]) * 65535).rounded())
    }
    return (width, rows, values)
  }

  private struct Line { let a, b: SIMD2<Double> }

  /// A closed contour of quadratic curves as straight lines. Between two points off the curve stands one on it.
  private static func flatten(_ contour: [Point], into lines: inout [Line]) {
    guard contour.count > 1 else { return }
    func at(_ i: Int) -> SIMD2<Double> { SIMD2(contour[i % contour.count].x, contour[i % contour.count].y) }
    func on(_ i: Int) -> Bool { contour[i % contour.count].on }
    let first = contour.firstIndex { $0.on }
    var from = first.map { at($0) } ?? (at(0) + at(1)) / 2
    let start = first ?? 0
    var control: SIMD2<Double>?
    func to(_ end: SIMD2<Double>) {
      if let c = control {
        let bend = from - 2 * c + end
        let parts = max(1, min(64, Int((5 * (bend * bend).sum().squareRoot()).squareRoot().rounded(.up))))
        var last = from
        for k in 1...parts {
          let t = Double(k) / Double(parts), s = 1 - t
          let next = (s * s) * from + (2 * s * t) * c + (t * t) * end
          lines.append(Line(a: last, b: next))
          last = next
        }
      } else if end != from {
        lines.append(Line(a: from, b: end))
      }
      from = end
      control = nil
    }
    let begin = from
    for i in start + 1...start + contour.count {
      if on(i) {
        to(at(i))
      } else {
        if let c = control { to((c + at(i)) / 2) }
        control = at(i)
      }
    }
    to(begin)
  }

  /// How many of 4x4 places in each pixel are inside, by the nonzero winding rule.
  private static func coverage(_ edges: [Line], _ width: Int, _ height: Int) -> [UInt8] {
    var rows = [[(x: Double, turn: Int)]](repeating: [], count: 4 * height)
    for edge in edges where edge.a.y != edge.b.y {
      let (top, bottom, turn) = edge.a.y < edge.b.y ? (edge.a, edge.b, 1) : (edge.b, edge.a, -1)
      // Row r lies at (r + 0.5) / 4.
      let first = max(0, Int((4 * top.y - 0.5).rounded(.up))), end = min(4 * height, Int((4 * bottom.y - 0.5).rounded(.up)))
      for r in stride(from: first, to: end, by: 1) {
        let y = (Double(r) + 0.5) / 4
        rows[r].append((top.x + (y - top.y) / (bottom.y - top.y) * (bottom.x - top.x), turn))
      }
    }
    var cover = [UInt8](repeating: 0, count: width * height)
    for (r, crossings) in rows.enumerated() where !crossings.isEmpty {
      var winding = 0, from = 0.0
      for crossing in crossings.sorted(by: { $0.x < $1.x }) {
        if winding == 0 { from = crossing.x }
        winding += crossing.turn
        guard winding == 0 else { continue }
        let first = max(0, Int((4 * from - 0.5).rounded(.up))), end = min(4 * width, Int((4 * crossing.x - 0.5).rounded(.up)))
        for s in stride(from: first, to: end, by: 1) { cover[r / 4 * width + s / 4] += 1 }
      }
    }
    return cover
  }

  /// What the wall is at each pixel's middle: 1 on an outline, 0 from `reach` pixels away.
  private static func distances(_ edges: [Line], _ width: Int, _ height: Int, reach: Double) -> [Float] {
    var wall = [Float](repeating: 0, count: width * height)
    guard reach > 0 else { return wall }
    for edge in edges {
      let low = edge.a.replacing(with: edge.b, where: edge.b .< edge.a) - reach, high = edge.a.replacing(with: edge.b, where: edge.b .> edge.a) + reach
      let along = edge.b - edge.a, length = (along * along).sum()
      for y in stride(from: max(0, Int(low.y)), to: min(height, Int(high.y) + 1), by: 1) {
        for x in stride(from: max(0, Int(low.x)), to: min(width, Int(high.x) + 1), by: 1) {
          let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5) - edge.a
          let t = length > 0 ? min(1, max(0, (p * along).sum() / length)) : 0, off = p - t * along
          let value = Float(1 - (off * off).sum().squareRoot() / reach)
          if value > wall[y * width + x] { wall[y * width + x] = value }
        }
      }
    }
    return wall
  }

  private struct Point { var x, y: Double, on: Bool }

  /// The tables of a TrueType file that letters need. Every read is checked, for the file may be anything.
  private struct TrueType {
    private let bytes: [UInt8]
    private var tables: [String: Int] = [:]
    private var glyphs = 0, metrics = 0, long = false
    private(set) var capHeight = 0.0

    private static var unreadable: Failure { Failure("This is not a TrueType font that can be read.") }

    init(_ data: Data) throws {
      bytes = [UInt8](data)
      let version = try word(0)
      guard version == 0x0001_0000 || version == 0x7472_7565 else { throw Self.unreadable }
      for i in 0..<(try half(4)) {
        let at = 12 + 16 * i
        let name = try (0..<4).map { try byte(at + $0) }
        tables[String(decoding: name, as: UTF8.self)] = try word(at + 8)
      }
      glyphs = try half(try table("maxp") + 4)
      metrics = try half(try table("hhea") + 34)
      long = try half(try table("head") + 50) != 0
      _ = try (table("loca"), table("glyf"), table("cmap"), table("hmtx"))
      guard glyphs > 0, metrics > 0 else { throw Self.unreadable }
      // The capitals' height, or how high an H reaches.
      if let os = tables["OS/2"], try half(os) >= 2 { capHeight = Double(try signed(os + 88)) }
      if capHeight <= 0 { capHeight = try contours(glyph(72)).joined().reduce(0) { max($0, $1.y) } }
      if capHeight <= 0 { capHeight = 0.7 * Double(try half(try table("head") + 18)) }
    }

    private func table(_ name: String) throws -> Int {
      guard let at = tables[name] else { throw Self.unreadable }
      return at
    }
    private func byte(_ at: Int) throws -> UInt8 {
      guard at >= 0, at < bytes.count else { throw Self.unreadable }
      return bytes[at]
    }
    private func half(_ at: Int) throws -> Int { Int(try byte(at)) << 8 | Int(try byte(at + 1)) }
    private func signed(_ at: Int) throws -> Int { Int(Int16(bitPattern: UInt16(try half(at)))) }
    private func word(_ at: Int) throws -> Int { try half(at) << 16 | half(at + 2) }

    /// The glyph of a character, 0 (the sign for a missing one) when the font lacks it.
    func glyph(_ character: UInt32) throws -> Int {
      let cmap = try table("cmap"), c = Int(character)
      var found: [Int: Int] = [:]  // Format to table.
      for i in 0..<(try half(cmap + 2)) {
        let (platform, encoding) = (try half(cmap + 4 + 8 * i), try half(cmap + 6 + 8 * i))
        guard platform == 0 || platform == 3 && (encoding == 1 || encoding == 10) else { continue }
        let at = cmap + (try word(cmap + 8 + 8 * i))
        found[try half(at)] = at
      }
      if let at = found[12] {
        for i in 0..<(try word(at + 12)) {
          let group = at + 16 + 12 * i, first = try word(group)
          if c < first { break }
          if c <= (try word(group + 4)) { return try word(group + 8) + c - first }
        }
        return 0
      }
      guard let at = found[4] else { throw Self.unreadable }
      guard c <= 0xffff else { return 0 }
      let segments = try half(at + 6) / 2
      for i in 0..<segments where c <= (try half(at + 14 + 2 * i)) {
        let first = try half(at + 16 + 2 * segments + 2 * i), delta = try half(at + 16 + 4 * segments + 2 * i)
        let range = at + 16 + 6 * segments + 2 * i, offset = try half(range)
        if c < first { return 0 }
        if offset == 0 { return (c + delta) & 0xffff }
        let glyph = try half(range + offset + 2 * (c - first))
        return glyph == 0 ? 0 : (glyph + delta) & 0xffff
      }
      return 0
    }

    func advance(_ glyph: Int) throws -> Double { Double(try half(try table("hmtx") + 4 * min(glyph, metrics - 1))) }

    /// A glyph's contours in the font's units, y up.
    func contours(_ glyph: Int) throws -> [[Point]] {
      var all: [[Point]] = [], room = 100_000
      try add(glyph, Transform(), depth: 0, to: &all, room: &room)
      return all
    }

    private struct Transform {
      var x = SIMD2<Double>(1, 0), y = SIMD2<Double>(0, 1), move = SIMD2<Double>()
      func callAsFunction(_ p: SIMD2<Double>) -> SIMD2<Double> { x * p.x + y * p.y + move }
    }

    /// `room` limits the points and parts of a glyph made of glyphs, which in a damaged file may go on for ever.
    private func add(_ glyph: Int, _ transform: Transform, depth: Int, to all: inout [[Point]], room: inout Int) throws {
      guard glyph >= 0, glyph < glyphs, depth < 8 else { throw Self.unreadable }
      let loca = try table("loca")
      let start = long ? try word(loca + 4 * glyph) : 2 * (try half(loca + 2 * glyph))
      let end = long ? try word(loca + 4 * glyph + 4) : 2 * (try half(loca + 2 * glyph + 2))
      // Nothing to draw, as for a space.
      guard end > start else { return }
      let at = try table("glyf") + start, count = try signed(at)
      if count < 0 { return try compound(at + 10, transform, depth: depth, to: &all, room: &room) }
      var ends: [Int] = []
      for i in 0..<count { ends.append(try half(at + 10 + 2 * i)) }
      guard let last = ends.last else { return }
      let points = last + 1
      room -= points
      guard room >= 0 else { throw Self.unreadable }
      var next = at + 10 + 2 * count
      next += 2 + (try half(next))  // Instructions for hinting.
      var flags: [UInt8] = []
      while flags.count < points {
        let flag = try byte(next)
        next += 1
        flags.append(flag)
        if flag & 8 != 0 {
          for _ in 0..<(try byte(next)) where flags.count < points { flags.append(flag) }
          next += 1
        }
      }
      // All x, then all y, each as what it differs from the one before.
      func coordinates(short: UInt8, same: UInt8) throws -> [Double] {
        var value = 0
        return try flags.map { flag in
          if flag & short != 0 {
            value += (flag & same != 0 ? 1 : -1) * Int(try byte(next))
            next += 1
          } else if flag & same == 0 {
            value += try signed(next)
            next += 2
          }
          return Double(value)
        }
      }
      let x = try coordinates(short: 2, same: 16), y = try coordinates(short: 4, same: 32)
      var first = 0
      for end in ends {
        guard end >= first, end < points else { throw Self.unreadable }
        all.append((first...end).map { i in
          let p = transform(SIMD2(x[i], y[i]))
          return Point(x: p.x, y: p.y, on: flags[i] & 1 != 0)
        })
        first = end + 1
      }
    }

    private func compound(_ start: Int, _ transform: Transform, depth: Int, to all: inout [[Point]], room: inout Int) throws {
      var at = start, flags = 0
      func fraction() throws -> Double {
        defer { at += 2 }
        return Double(try signed(at)) / 16384
      }
      repeat {
        flags = try half(at)
        let part = try half(at + 2)
        at += 4
        var own = Transform()
        // Offsets, or the numbers of points to bring together, which fonts hardly do and which stay where they are here.
        let words = flags & 1 != 0
        if flags & 2 != 0 {
          func offset(_ at: Int) throws -> Double { words ? Double(try signed(at)) : Double(Int8(bitPattern: try byte(at))) }
          own.move = SIMD2(try offset(at), try offset(at + (words ? 2 : 1)))
        }
        at += words ? 4 : 2
        if flags & 8 != 0 {
          let s = try fraction()
          (own.x, own.y) = (SIMD2(s, 0), SIMD2(0, s))
        } else if flags & 0x40 != 0 {
          (own.x.x, own.y.y) = (try fraction(), try fraction())
        } else if flags & 0x80 != 0 {
          (own.x.x, own.x.y, own.y.x, own.y.y) = (try fraction(), try fraction(), try fraction(), try fraction())
        }
        room -= 1
        guard room >= 0 else { throw Self.unreadable }
        let both = Transform(x: transform(own.x) - transform.move, y: transform(own.y) - transform.move, move: transform(own.move))
        try add(part, both, depth: depth + 1, to: &all, room: &room)
      } while flags & 0x20 != 0
    }
  }
}
