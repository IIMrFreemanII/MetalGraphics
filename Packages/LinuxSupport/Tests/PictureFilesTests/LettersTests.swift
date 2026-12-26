import Foundation
import PictureFiles
import Testing

private let library = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized

@Suite struct Lettered {
  private let font: Data
  init() throws { font = try Data(contentsOf: library.appending(path: "Sources/MetalGraphicsCore/Resources/Fonts/JetBrainsMono-Bold.ttf")) }

  private func draw(_ text: String, aspect: Float? = nil, bevel: Float = 0, rows: Int = 100) throws -> (width: Int, height: Int, values: [UInt16]) {
    try Letters.heights(text, font: font, aspect: aspect, bevel: bevel, rows: rows)
  }

  /// The first and last row and column that have something.
  private func box(_ p: (width: Int, height: Int, values: [UInt16])) -> (rows: ClosedRange<Int>, columns: ClosedRange<Int>) {
    let at = p.values.indices.filter { p.values[$0] > 32767 }
    return (at.first! / p.width...at.last! / p.width, at.map { $0 % p.width }.min()!...at.map { $0 % p.width }.max()!)
  }

  @Test func layout() throws {
    // Capitals are 0.7 of the height, in the middle; the margin is 0.3 of the height.
    let h = try draw("H"), b = box(h)
    #expect(h.height == 100 && h.values.count == h.width * 100)
    #expect((14...16).contains(b.rows.lowerBound) && (83...85).contains(b.rows.upperBound))
    #expect(abs(h.width - b.columns.count - 30) <= 2)
    #expect(abs(b.columns.lowerBound - (h.width - 1 - b.columns.upperBound)) <= 1)
    // The left stem and the bar are inside, the gap between the stems above the bar is not.
    #expect(h.values[30 * h.width + b.columns.lowerBound + 3] == 65535 && h.values[50 * h.width + h.width / 2] == 65535)
    #expect(h.values[25 * h.width + h.width / 2] == 0 && h.values[0] == 0)
    #expect(try draw("HHHH").width > 3 * b.columns.count)
  }

  @Test func shrinksAndHoles() throws {
    let narrow = try draw("WWWWWWWW", aspect: 2), b = box(narrow)
    #expect(narrow.width == 200 && b.columns.lowerBound >= 9 && b.columns.upperBound <= 190 && b.rows.count < 30)
    // An O is hollow, an Å is made of parts, a space is no letter.
    let o = try draw("O")
    #expect(o.values[50 * o.width + o.width / 2] == 0)
    let ring = box(try draw("Å"))
    #expect(ring.rows.lowerBound < 10 && ring.rows.upperBound >= 83)
  }

  @Test func walls() throws {
    let flat = try draw("I"), leaning = try draw("I", bevel: 0.1)
    #expect(flat.width == leaning.width)
    let row = 50 * flat.width, first = (0..<flat.width).first { flat.values[row + $0] == 65535 }!
    // 10 pixels of wall, falling evenly.
    let wall = (1...12).map { Int(leaning.values[row + first - $0]) }
    #expect(zip(wall, wall.dropFirst()).allSatisfy { $0 >= $1 })
    #expect(wall[0] > 55_000 && (20_000...45_000).contains(wall[5]) && wall[11] == 0)
  }

  @Test func errors() {
    #expect(throws: Letters.Failure.self) { try draw("   ") }
    #expect(throws: Letters.Failure.self) { try draw("") }
    #expect(throws: Letters.Failure.self) { try draw("A", rows: 8) }
    #expect(throws: Letters.Failure.self) { try Letters.heights("A", font: Data("no font".utf8), aspect: nil, bevel: 0, rows: 100) }
    #expect(throws: Letters.Failure.self) { try Letters.heights("A", font: Data(), aspect: nil, bevel: 0, rows: 100) }
    // Damaged files must not reach outside themselves.
    for i in 0..<300 {
      var damaged = [UInt8](font)
      if i % 3 == 0 { damaged = Array(damaged.prefix(i * 700)) }
      for k in 0..<40 {
        let at = (i * 7919 + k * k * 104_729) % max(1, damaged.count)
        for j in at..<min(at + 2, damaged.count) { damaged[j] ^= UInt8(truncatingIfNeeded: i + k) | 1 }
      }
      _ = try? Letters.heights("AÅg8", font: Data(damaged), aspect: nil, bevel: 0.05, rows: 32)
    }
  }

  @Test func picture() throws {
    let p = try draw("Ag8 é@ÅQ", bevel: 0.06, rows: 160)
    let file = PictureFile.png(width: p.width, height: p.height, channels: 1, bytes: p.values.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }, deep: true)
    if let path = ProcessInfo.processInfo.environment["LETTERS_PNG"] { try file.write(to: URL(filePath: path)) }
    #expect(try PictureFile.numbers(file).width == p.width)
  }
}

#if canImport(Darwin)
import CoreText

/// The same drawn by CoreText, laid out as `Lettering.swift` does: its width and which pixels are inside.
private func apples(_ text: String, font: Data, aspect: Float?, rows: Int) throws -> (width: Int, inside: [Bool]) {
  let descriptor = try #require(CTFontManagerCreateFontDescriptorFromData(font as CFData))
  let tall = CGFloat(rows), probe = CTFontCreateWithFontDescriptor(descriptor, 100, nil)
  let face = CTFontCreateCopyWithAttributes(probe, 100 * 0.7 * tall / CTFontGetCapHeight(probe), nil, nil)
  let letters = CGMutablePath()
  var pen: CGFloat = 0
  for character in text.utf16 {
    var character = character, glyph = CGGlyph(), advance = CGSize.zero
    _ = CTFontGetGlyphsForCharacters(face, &character, &glyph, 1)
    if let shape = CTFontCreatePathForGlyph(face, glyph, nil) { letters.addPath(shape, transform: .init(translationX: pen, y: 0)) }
    CTFontGetAdvancesForGlyphs(face, .horizontal, &glyph, &advance, 1)
    pen += advance.width
  }
  let box = letters.boundingBoxOfPath
  let wide = (aspect.map { CGFloat($0) * tall } ?? box.width + 0.3 * tall).rounded()
  let size = min(1, (wide - 0.2 * tall) / box.width)
  let context = try #require(CGContext(data: nil, width: Int(wide), height: rows, bitsPerComponent: 8, bytesPerRow: Int(wide),
                                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
  context.translateBy(x: wide / 2, y: tall / 2)
  context.scaleBy(x: size, y: size)
  context.translateBy(x: -box.midX, y: -0.35 * tall)
  context.setFillColor(gray: 1, alpha: 1)
  context.addPath(letters)
  context.fillPath()
  let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
  return (Int(wide), (0..<Int(wide) * rows).map { pixels[$0] > 127 })
}

@Suite struct LettersAsCoreText {
  @Test(arguments: [("RENDERER 2026", nil), ("Ag8 é@ÅQ", nil), ("WWWWWWWW", Float(2)), ("O", Float(3))]) func layout(_ text: String, _ aspect: Float?) throws {
    let font = try Data(contentsOf: library.appending(path: "Sources/MetalGraphicsCore/Resources/Fonts/JetBrainsMono-Bold.ttf"))
    let ours = try Letters.heights(text, font: font, aspect: aspect, bevel: 0, rows: 160), theirs = try apples(text, font: font, aspect: aspect, rows: 160)
    #expect(ours.width == theirs.width)
    guard ours.width == theirs.width else { return }
    // The two smooth edges differently, so they may differ only where CoreText's picture has an edge at most a pixel away.
    let width = ours.width
    let apart = ours.values.indices.filter { i in
      let mine = ours.values[i] > 32767
      return !(-1...1).contains { dy in
        (-1...1).contains { dx in
          let at = i + dy * width + dx
          return at >= 0 && at < theirs.inside.count && theirs.inside[at] == mine
        }
      }
    }
    #expect(apart.isEmpty, "\(apart.count), the first at \(apart.prefix(5).map { ($0 % width, $0 / width) })")
  }
}
#endif
