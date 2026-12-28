import Foundation
import PictureFiles

extension SceneImage {
  /// The numbers of a picture file, as `Pictures.swift` reads them with the system's own reader. Here it can be a PNG, a JPEG, an OpenEXR or, for light, a Radiance HDR.
  static func decode(_ file: Data, _ role: Role) throws -> PicturePixels {
    let unreadable = StudioError.invalid("Unreadable image, or one above 16384 pixels.")
    let exr = file.starts(with: [0x76, 0x2f, 0x31, 0x01]) ? try OpenEXR(file) : nil
    guard let size = exr.map({ (width: $0.width, height: $0.height, channels: 0) }) ?? PictureFile.size(file), (1...16384).contains(size.width), (1...16384).contains(size.height)
    else { throw unreadable }
    let (picture, layout): (PictureFile, PicturePixels.Layout)
    switch role {
    case .color, .data, .normal:
      guard exr == nil else { throw unreadable }
      // Grey with or without something that says how clear it is.
      let isSingle = role == .data && size.channels <= 2
      (picture, layout) = isSingle ? (try PictureFile.numbers(file), .single) : role == .color ? (try PictureFile.shown(file), .color) : (try PictureFile.colors(file), .plain)
    case .opacity:
      guard exr == nil else { throw unreadable }
      (picture, layout) = (try PictureFile.cover(file), .single)
    case .height:
      if let exr {
        guard let grey = exr.grey else { throw unreadable }
        return try heights(try exr.channel(grey), size.width, size.height)
      }
      (picture, layout) = (try PictureFile.heights(file), .fine)
    case .light:
      if let exr {
        let all = try ["R", "G", "B"].map { try exr.channel($0) }
        var light = [Float](repeating: 1, count: size.width * size.height * 4)
        for (k, channel) in all.enumerated() { for i in channel.indices { light[i * 4 + k] = channel[i] } }
        return PicturePixels(width: size.width, height: size.height, layout: .light, bytes: light.withUnsafeBufferPointer(PictureFile.halves))
      }
      (picture, layout) = (try PictureFile.light(file), .light)
    }
    return PicturePixels(width: picture.width, height: picture.height, layout: layout, bytes: picture.bytes)
  }

  /// Whether some of a JPEG or PNG file is not solid.
  public static func isClear(_ file: Data) -> Bool { (try? PictureFile.isClear(file)) == true }

  /// Stretches heights from their lowest to their highest over 16 bits.
  private static func heights(_ values: [Float], _ w: Int, _ h: Int) throws -> PicturePixels {
    let low = values.min() ?? 0, high = values.max() ?? 0
    guard low.isFinite, high.isFinite, values.allSatisfy(\.isFinite) else { throw StudioError.invalid("This height picture has numbers that are not finite.") }
    let scale = high > low ? 65535 / (high - low) : 0, shift = -low * scale
    let numbers = values.map { UInt16(min(max($0 * scale + shift, 0), 65535).rounded(.toNearestOrEven)).littleEndian }
    return PicturePixels(width: w, height: h, layout: .fine, bytes: numbers.withUnsafeBytes { [UInt8]($0) })
  }
}
