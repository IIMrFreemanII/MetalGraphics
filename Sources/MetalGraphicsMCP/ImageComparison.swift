import Foundation
import CoreGraphics
import ImageIO
import MetalGraphicsAutomationProtocol

/// Compare decoded pixels, so PNG metadata and compression do not affect the result.
func compareImage(_ base64: String, reference path: String, tolerance: Double) throws -> AutomationValue {
  guard tolerance.isFinite, (0...255).contains(tolerance), let bytes = Data(base64Encoded: base64) else {
    throw AutomationError("comparison", "Invalid image or tolerance (expected 0...255)")
  }
  func pixels(_ data: Data) throws -> (Int, Int, [UInt8]) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width * image.height <= 64_000_000 else {
      throw AutomationError("comparison", "Cannot decode image or image exceeds the pixel limit")
    }
    var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let success = rgba.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    guard success else { throw AutomationError("comparison", "Could not decode pixel buffer") }
    return (image.width, image.height, rgba)
  }
  let actual = try pixels(bytes), reference = try pixels(Data(contentsOf: URL(fileURLWithPath: path)))
  guard actual.0 == reference.0, actual.1 == reference.1 else {
    throw AutomationError("image_mismatch", "Image dimensions differ", details: ["actual": [.number(Double(actual.0)), .number(Double(actual.1))], "reference": [.number(Double(reference.0)), .number(Double(reference.1))]])
  }
  var changed = 0, maximum = 0, sum = 0
  for i in stride(from: 0, to: actual.2.count, by: 4) {
    var pixelMax = 0
    for channel in 0..<4 {
      let difference = abs(Int(actual.2[i + channel]) - Int(reference.2[i + channel]))
      sum += difference
      pixelMax = max(pixelMax, difference)
    }
    maximum = max(maximum, pixelMax)
    if Double(pixelMax) > tolerance { changed += 1 }
  }
  return ["passed": .bool(changed == 0), "differentPixels": .number(Double(changed)),
          "maxChannelDifference": .number(Double(maximum)), "meanChannelDifference": .number(Double(sum) / Double(actual.2.count))]
}
