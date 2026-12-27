import Foundation
import PictureFiles

extension SceneImage {
  /// A PNG file of a picture that a program drew, as `DrawnPicture.swift` makes it with the system's own writer.
  public static func png(width: Int, height: Int, grey: Bool, bytes: [UInt8]) throws -> Data {
    guard width > 0, height > 0, bytes.count == width * height * (grey ? 1 : 4) else { throw StudioError.invalid("The picture could not be made.") }
    guard !grey else { return PictureFile.png(width: width, height: height, channels: 1, bytes: bytes) }
    var colors = [UInt8]()
    colors.reserveCapacity(3 * width * height)
    for i in stride(from: 0, to: bytes.count, by: 4) { colors += bytes[i..<(i + 3)] }
    return PictureFile.png(width: width, height: height, channels: 3, bytes: colors)
  }
}
