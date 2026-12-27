import CryptoKit
import Foundation
import PictureFiles

/// Why `SceneImage.lettering` could not draw.
public enum LetteringError: String, LocalizedError {
  case size = "Lettering needs 16...2048 rows, a bevel of 0...0.15 and at most 16384 pixels of width."
  case empty = "There are no letters to draw."
  case drawing = "The letters could not be drawn."
  public var errorDescription: String? { rawValue }
}

extension SceneImage {
  /// Raised letters as a height picture, as `Lettering.swift` draws them with the system's fonts. Here there are none, so all are in the one font that comes with the
  /// library, made as narrow as a condensed one where `font` names one: a mark keeps the length it has on a Mac.
  public static func lettering(
    _ text: String, aspect: Float? = nil, bevel: Float = 0.05, rows: Int = 160, font: String = "HelveticaNeue-CondensedBold"
  ) throws -> SceneImage {
    guard (16...2048).contains(rows), (0...0.15).contains(bevel) else { throw LetteringError.size }
    guard !text.allSatisfy(\.isWhitespace) else { throw LetteringError.empty }
    let letters = try Letters.heights(text, font: Self.face.get(), narrow: font.contains("Condensed") ? 0.795 : 1, aspect: aspect, bevel: bevel, rows: rows)
    guard (1...16384).contains(letters.width) else { throw LetteringError.size }
    let average = Float(letters.values.reduce(0.0) { $0 + Double($1) } / Double(letters.values.count * 65535))
    let bytes = letters.values.withUnsafeBytes { [UInt8]($0) }
    // Known by what was asked for, so that a recipe built twice is the same recipe. A scene that goes to a Mac keeps the letters that were drawn here.
    let asked = Data("\(text)|\(aspect ?? 0)|\(bevel)|\(rows)|\(font)|JetBrainsMono-Bold".utf8)
    var id = UUID().uuid
    withUnsafeMutableBytes(of: &id) { $0.copyBytes(from: Array(SHA256.hash(data: asked)).prefix(16)) }
    return SceneImage(id: UUID(uuid: id), width: letters.width, height: rows, file: PictureFile.png(width: letters.width, height: rows, channels: 1, bytes: bytes, deep: true),
                      role: .height, average: SIMD3(repeating: average))
  }
  private static let face = Result { try Data(contentsOf: Bundle.module.url(forResource: "JetBrainsMono-Bold", withExtension: "ttf")!) }
}
