import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Why `SceneImage.lettering` could not draw. This file stands alone with `MaterialRecipe.swift`, because the
/// live compiler builds it beside a model's source.
public enum LetteringError: String, LocalizedError {
  case size = "Lettering needs 16...2048 rows, a bevel of 0...0.15 and at most 16384 pixels of width."
  case empty = "There are no letters to draw."
  case drawing = "The letters could not be drawn."
  public var errorDescription: String? { rawValue }
}

extension SceneImage {
  /// Raised letters as a height picture: a mark in a casting, the side of a tyre. 1 on the letters, 0
  /// beside them, with walls that lean. The same call always gives the same picture.
  ///
  /// The text stands in the middle, its capitals 0.7 of the picture's height tall. `aspect` is how many
  /// times wider than tall the picture is (as wide as the text when nil): around an axis or on a disc
  /// give it the stretch that one picture covers over its height, so that the letters keep their shape.
  /// `bevel` is how far the walls lean out, as a part of the height, and `rows` how many pixels tall it is.
  public static func lettering(
    _ text: String, aspect: Float? = nil, bevel: Float = 0.05, rows: Int = 160, font: String = "HelveticaNeue-CondensedBold"
  ) throws -> SceneImage {
    guard (16...2048).contains(rows), (0...0.15).contains(bevel) else { throw LetteringError.size }
    let tall = CGFloat(rows), probe = CTFontCreateWithName(font as CFString, 100, nil)
    let face = CTFontCreateCopyWithAttributes(probe, 100 * 0.7 * tall / max(CTFontGetCapHeight(probe), 1), nil, nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): face]))
    let letters = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
      let count = CTRunGetGlyphCount(run), all = CFRange(location: 0, length: count)
      var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
      CTRunGetGlyphs(run, all, &glyphs)
      CTRunGetPositions(run, all, &places)
      // A letter the font lacks comes from another one.
      let own = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as! CTFont
      for (glyph, place) in zip(glyphs, places) {
        if let shape = CTFontCreatePathForGlyph(own, glyph, nil) { letters.addPath(shape, transform: .init(translationX: place.x, y: place.y)) }
      }
    }
    guard !letters.isEmpty else { throw LetteringError.empty }
    let box = letters.boundingBoxOfPath
    let wide = (aspect.map { CGFloat($0) * tall } ?? box.width + 0.3 * tall).rounded()
    guard wide >= 1, wide <= 16384 else { throw LetteringError.size }
    // Text too long for its picture shrinks, rather than losing its ends.
    let size = min(1, (wide - 0.2 * tall) / box.width)
    guard size > 0, let context = CGContext(
      data: nil, width: Int(wide), height: rows, bitsPerComponent: 16, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
    else { throw LetteringError.drawing }
    context.setFillColor(gray: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: wide, height: tall))
    context.translateBy(x: wide / 2, y: tall / 2)
    context.scaleBy(x: size, y: size)
    context.translateBy(x: -box.midX, y: -0.35 * tall)
    context.setLineJoin(.round)
    // The walls, from their foot to the letter itself.
    let steps = bevel > 0 ? 24 : 1
    for i in 1...steps {
      let t = CGFloat(i) / CGFloat(steps), out = CGFloat(bevel) * tall * (1 - t)
      context.setFillColor(gray: t, alpha: 1)
      context.setStrokeColor(gray: t, alpha: 1)
      context.setLineWidth(2 * out)
      context.addPath(letters)
      context.drawPath(using: out > 0 ? .fillStroke : .fill)
    }
    guard let drawn = context.data else { throw LetteringError.drawing }
    var sum = 0
    for y in 0..<rows {
      let row = (drawn + y * context.bytesPerRow).assumingMemoryBound(to: UInt16.self)
      for x in 0..<Int(wide) { sum += Int(row[x]) }
    }
    let average = Float(Double(sum) / Double(Int(wide) * rows * 65535))
    let bytes = NSMutableData()
    guard let image = context.makeImage(), let file = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
    else { throw LetteringError.drawing }
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { throw LetteringError.drawing }
    // Known by what was asked for, so that a recipe built twice is the same recipe.
    let asked = Data("\(text)|\(aspect ?? 0)|\(bevel)|\(rows)|\(font)".utf8)
    let id = SHA256.hash(data: asked).withUnsafeBytes { NSUUID(uuidBytes: $0.bindMemory(to: UInt8.self).baseAddress!) as UUID }
    return SceneImage(id: id, width: Int(wide), height: rows, file: bytes as Data, role: .height, average: SIMD3(repeating: average))
  }
}
