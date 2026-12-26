import Foundation

extension SceneImage {
  /// The bytes of a PNG, JPEG, EXR, HDR or any other image file, kept as they are.
  public init(file: Data, as role: Role) throws {
    guard file.count <= 512 << 20 else { throw StudioError.invalid("An image file can have at most 512 MB.") }
    let pixels = try Self.decode(file, role)
    self.init(width: pixels.width, height: pixels.height, file: file, role: role, average: pixels.average)
    guard valid else { throw StudioError.invalid("Unreadable image, or one above 16384 pixels.") }
    // It is about to be shown, and reading it once is enough.
    Self.read.setObject(Read(pixels), forKey: id.key, cost: pixels.bytes.count)
  }

  private final class Read {
    let pixels: PicturePixels
    init(_ pixels: PicturePixels) { self.pixels = pixels }
  }
  private nonisolated(unsafe) static let read: NSCache<NSUUID, Read> = {
    let cache = NSCache<NSUUID, Read>()
    cache.totalCostLimit = 256 << 20
    return cache
  }()
  /// Its numbers, read from the file unless that was just done. Throws for a picture without one, whose numbers are its `pixels`.
  public func pixelsOfFile() throws -> PicturePixels {
    guard let file, let role else { throw StudioError.invalid("This picture has no file.") }
    if let known = Self.read.object(forKey: id.key) {
      Self.read.removeObject(forKey: id.key)
      return known.pixels
    }
    return try Self.decode(file, role)
  }
}
