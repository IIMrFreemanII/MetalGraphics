import CoreGraphics
import Foundation
import ImageIO

extension SceneImage {
  /// A PNG file of a picture that a program drew, row by row from the top: one number for a point where it is grey, else four in display colours, of which the last says nothing.
  public static func png(width: Int, height: Int, grey: Bool, bytes: [UInt8]) throws -> Data {
    let data = NSMutableData()
    guard bytes.count == width * height * (grey ? 1 : 4), let space = grey ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: Data(bytes) as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: grey ? 8 : 32, bytesPerRow: grey ? width : 4 * width, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: (grey ? CGImageAlphaInfo.none : CGImageAlphaInfo.noneSkipLast).rawValue), provider: provider,
        decode: nil, shouldInterpolate: false, intent: .defaultIntent),
      let target = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { throw StudioError.invalid("The picture could not be made.") }
    CGImageDestinationAddImage(target, image, nil)
    guard CGImageDestinationFinalize(target) else { throw StudioError.invalid("The picture could not be made.") }
    return data as Data
  }
}
