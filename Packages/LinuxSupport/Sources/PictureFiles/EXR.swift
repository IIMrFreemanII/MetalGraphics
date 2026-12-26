public import Foundation

extension PictureFile {
  /// An OpenEXR file of light, row by row from the top: red, green and blue as half floats, rounded towards zero, so that what is too bright for them stays as bright
  /// as they can be. The fourth number of a point is not written.
  public static func exr(width: Int, height: Int, light: [SIMD4<Float>]) -> Data {
    precondition(width > 0 && height > 0 && light.count == width * height, "These are not the numbers of such a picture.")
    var file = Data()
    func number(_ value: UInt32) { for i in 0..<4 { file.append(UInt8(truncatingIfNeeded: value >> (8 * i))) } }
    func text(_ value: String) { file.append(contentsOf: value.utf8); file.append(0) }
    func field(_ name: String, _ type: String, _ bytes: [UInt8]) { text(name); text(type); number(UInt32(bytes.count)); file.append(contentsOf: bytes) }
    func numbers(_ values: [UInt32]) -> [UInt8] { values.flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } } }
    number(0x0131_2f76)
    number(2)
    // In the order of their names, as the format wants them. 1 is a half float.
    let names = ["B", "G", "R"], places = [2, 1, 0]
    field("channels", "chlist", names.flatMap { Array($0.utf8) + [0] + numbers([1, 0, 1, 1]) } + [0])
    field("compression", "compression", [3])
    let window = numbers([0, 0, UInt32(width - 1), UInt32(height - 1)])
    field("dataWindow", "box2i", window)
    field("displayWindow", "box2i", window)
    field("lineOrder", "lineOrder", [0])
    field("pixelAspectRatio", "float", numbers([Float(1).bitPattern]))
    field("screenWindowCenter", "v2f", numbers([0, 0]))
    field("screenWindowWidth", "float", numbers([Float(1).bitPattern]))
    file.append(0)

    // Pieces of 16 rows. In each row all of one channel, then the next.
    var chunks = [Data]()
    for first in stride(from: 0, to: height, by: 16) {
      let rows = min(16, height - first), size = rows * width * 6
      var raw = [UInt8](repeating: 0, count: size), at = 0
      for y in first..<first + rows {
        for channel in places {
          for x in 0..<width {
            let half = Self.half(light[y * width + x][channel])
            raw[at] = UInt8(truncatingIfNeeded: half); raw[at + 1] = UInt8(half >> 8)
            at += 2
          }
        }
      }
      // All low bytes, then all high ones, each as what it differs from the one before.
      var mixed = [UInt8](repeating: 0, count: size)
      for i in 0..<size / 2 { mixed[i] = raw[2 * i]; mixed[size / 2 + i] = raw[2 * i + 1] }
      var before = Int(mixed[0])
      for i in 1..<size { let now = Int(mixed[i]); mixed[i] = UInt8(truncatingIfNeeded: now - before + 128); before = now }
      let small = packed(mixed)
      chunks.append(Data(small.count < size ? small : raw))
    }
    // Where each piece begins, then the pieces, each with its first row and its length.
    var place = UInt64(file.count + 8 * chunks.count)
    for chunk in chunks {
      for i in 0..<8 { file.append(UInt8(truncatingIfNeeded: place >> (8 * i))) }
      place += UInt64(8 + chunk.count)
    }
    for (i, chunk) in chunks.enumerated() {
      number(UInt32(16 * i))
      number(UInt32(chunk.count))
      file.append(chunk)
    }
    return file
  }

  /// The half float next to a number on the side of zero.
  static func half(_ value: Float) -> UInt16 {
    guard value.isFinite else { return value > 0 ? 0x7bff : value < 0 ? 0xfbff : 0 }
    let near = Float16(min(max(value, -65504), 65504))
    return (Float(near).magnitude > value.magnitude ? near.magnitude.nextDown * (value < 0 ? -1 : 1) : near).bitPattern
  }
}
