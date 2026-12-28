internal import CPictureFiles
public import Foundation

/// The picture in a JPEG or PNG file as numbers, row by row from the top.
public struct PictureFile: Sendable, Equatable {
  public let width: Int, height: Int
  /// As many for each point as was asked for.
  public let bytes: [UInt8]

  /// Four numbers of 8 bits for each point, as they are in the file: red, green, blue, and 255. A grey one has the same three. What is see-through in the file does not count.
  public static func colors(_ file: Data) throws(Failure) -> PictureFile {
    try unsafe read(file, channels: 4) { numbers, points in unsafe copy(numbers, count: points * 4) }
  }

  /// One number of 8 bits: how solid each point is. Where all of the picture is, it is its first number, as in a mask.
  public static func cover(_ file: Data) throws(Failure) -> PictureFile {
    let solid = try solid(file)
    return solid.bytes.contains { $0 < 255 } ? solid : try numbers(file)
  }
  /// Whether some of it is not solid.
  public static func isClear(_ file: Data) throws(Failure) -> Bool { try solid(file).bytes.contains { $0 < 255 } }
  private static func solid(_ file: Data) throws(Failure) -> PictureFile {
    try unsafe read(file, channels: 0) { numbers, points in unsafe copy(numbers, count: points) }
  }

  /// One number of 8 bits: the first of each point.
  public static func numbers(_ file: Data) throws(Failure) -> PictureFile {
    try unsafe read(file, channels: 1) { numbers, points in unsafe copy(numbers, count: points) }
  }

  /// The first number of each point, stretched from the lowest to the highest over 16 bits, little-endian. An even picture is all 0.
  public static func heights(_ file: Data) throws(Failure) -> PictureFile {
    try unsafe read(file, channels: 1, fine: true) { numbers, points in
      let values = unsafe UnsafeBufferPointer(start: numbers.assumingMemoryBound(to: UInt16.self), count: points)
      var (least, most) = (UInt16.max, UInt16.min)
      for i in 0..<points { (least, most) = unsafe (min(least, values[i]), max(most, values[i])) }
      let low = Float(least), high = Float(most)
      // The Mac's app rounds these the same way, in 32-bit floats: change both or neither.
      let scale: Float = high > low ? 65535 / (high - low) : 0
      return unsafe [UInt8](unsafeUninitializedCapacity: points * 2) { bytes, count in
        let raw = UnsafeMutableRawBufferPointer(bytes)
        for i in 0..<points {
          let stretched = unsafe Float(values[i]) * scale - low * scale
          let value = UInt16(min(max(stretched, 0), 65535).rounded(.toNearestOrEven))
          unsafe raw.storeBytes(of: value.littleEndian, toByteOffset: i * 2, as: UInt16.self)
        }
        count = points * 2
      }
    }
  }

  /// How far other numbers for the same picture are from these, on average, of the whole range. With `wide` two bytes are one number, as `heights` gives them.
  /// Some ten thousand places tell.
  public func difference(from other: [UInt8], wide: Bool = false) -> Double {
    guard bytes.count == other.count, !bytes.isEmpty else { return 1 }
    let each = wide ? 2 : 1, all = bytes.count / each
    // No multiple of the four numbers of a point, so that all of them are looked at.
    let step = max(1, all / 60_000) | 1
    func number(_ from: [UInt8], _ i: Int) -> Double { wide ? Double(Int(from[2 * i]) | Int(from[2 * i + 1]) << 8) / 65535 : Double(from[i]) / 255 }
    var sum = 0.0, count = 0.0
    for i in stride(from: 0, to: all, by: step) { sum += abs(number(bytes, i) - number(other, i)); count += 1 }
    return sum / count
  }

  /// The light in a Radiance HDR file: four half floats for each point, the last 1. What is brighter than they hold is as bright as they hold.
  public static func light(_ file: Data) throws(Failure) -> PictureFile {
    let result: Result<PictureFile, Failure> = unsafe file.withUnsafeBytes { raw in
      guard let start = raw.baseAddress else { return .failure(Failure("The file is empty")) }
      var width: Int32 = 0, height: Int32 = 0
      var why: UnsafePointer<CChar>? = nil
      let read = unsafe pictureLight(start.assumingMemoryBound(to: UInt8.self), raw.count, &width, &height, &why)
      guard let light = unsafe read else { return .failure(Failure(unsafe why.map { unsafe String(cString: $0) } ?? "no reason is known")) }
      defer { unsafe pictureFree(light) }
      let count = Int(width) * Int(height) * 4
      return .success(PictureFile(width: Int(width), height: Int(height), bytes: unsafe halves(UnsafeBufferPointer(start: light, count: count))))
    }
    return try result.get()
  }
  /// Floats as half floats, from 0 up to the most that these hold.
  public static func halves(_ values: UnsafeBufferPointer<Float>) -> [UInt8] {
    unsafe [UInt8](unsafeUninitializedCapacity: values.count * 2) { bytes, filled in
      let raw = UnsafeMutableRawBufferPointer(bytes)
      for i in values.indices { unsafe raw.storeBytes(of: Float16(min(max(values[i], 0), 65504)).bitPattern, toByteOffset: i * 2, as: UInt16.self) }
      filled = values.count * 2
    }
  }

  /// Its size and how many numbers each point has in the file. Nil when it is no JPEG, PNG or HDR.
  public static func size(_ file: Data) -> (width: Int, height: Int, channels: Int)? {
    var width: Int32 = 0, height: Int32 = 0, channels: Int32 = 0
    let known = unsafe file.withUnsafeBytes { raw -> Bool in
      guard let start = raw.baseAddress else { return false }
      return unsafe pictureSize(start.assumingMemoryBound(to: UInt8.self), raw.count, &width, &height, &channels) != 0
    }
    return known ? (Int(width), Int(height), Int(channels)) : nil
  }

  public struct Failure: LocalizedError, Equatable, Sendable {
    public let errorDescription: String?

    init(_ why: String) { errorDescription = "This is not a JPEG or PNG file that can be read: \(why)." }
  }

  /// `bytes` gets what C read and how many points that is, and has to copy it: it is freed right after.
  private static func read(_ file: Data, channels: Int32, fine: Bool = false, bytes: (UnsafeMutableRawPointer, Int) -> [UInt8]) throws(Failure) -> PictureFile {
    let result: Result<PictureFile, Failure> = unsafe file.withUnsafeBytes { raw in
      guard let start = raw.baseAddress else { return .failure(Failure("The file is empty")) }
      var width: Int32 = 0, height: Int32 = 0
      var why: UnsafePointer<CChar>? = nil
      let read = unsafe pictureRead(start.assumingMemoryBound(to: UInt8.self), raw.count, channels, fine ? 1 : 0, &width, &height, &why)
      guard let numbers = unsafe read else { return .failure(Failure(unsafe why.map { unsafe String(cString: $0) } ?? "no reason is known")) }
      defer { unsafe pictureFree(numbers) }
      return .success(PictureFile(width: Int(width), height: Int(height), bytes: unsafe bytes(numbers, Int(width) * Int(height))))
    }
    return try result.get()
  }

  private static func copy(_ numbers: UnsafeMutableRawPointer, count: Int) -> [UInt8] {
    unsafe [UInt8](unsafeUninitializedCapacity: count) { bytes, filled in
      unsafe UnsafeMutableRawBufferPointer(bytes).copyMemory(from: UnsafeRawBufferPointer(start: numbers, count: count))
      filled = count
    }
  }
}
