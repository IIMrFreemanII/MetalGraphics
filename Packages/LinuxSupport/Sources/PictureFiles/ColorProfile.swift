internal import CPictureFiles
public import Foundation

extension PictureFile {
  /// Four numbers of 8 bits for each point, as a display for sRGB shows the picture: red, green, blue, and 255. The files of many phones and cameras have wider colours and say so (their ICC
  /// profile): these become the sRGB colours next to them. Without a profile, with one that means sRGB, and with one that is made of tables, the numbers are those in the file.
  public static func shown(_ file: Data) throws(Failure) -> PictureFile {
    let picture = try colors(file)
    guard let profile = ColorProfile(of: file), !profile.isSRGB else { return picture }
    return PictureFile(width: picture.width, height: picture.height, bytes: profile.shown(picture.bytes))
  }
}

/// What the numbers of a picture mean, after its ICC profile (ICC.1:2022): how much light each number of red, green and blue is, and where these three lie. Or for a grey picture only the first.
struct ColorProfile: Sendable {
  /// The light of each of the 256 numbers of red, then of green, then of blue.
  private var light: [Float] = []
  /// How much of sRGB's red, green and blue there is in the picture's red, in its green and in its blue.
  private var red = SIMD3<Float>(1, 0, 0), green = SIMD3<Float>(0, 1, 0), blue = SIMD3<Float>(0, 0, 1)

  /// Nil when the file has none, or one that is not made this way.
  init?(of file: Data) {
    guard let profile = Self.profile(in: [UInt8](file)) else { return nil }
    self.init(profile)
  }

  init?(_ profile: [UInt8]) {
    let bytes = Reader(bytes: profile)
    guard bytes.name(36) == "acsp", let count = bytes.whole(128), count <= 1000 else { return nil }
    var tags: [String: Int] = [:]
    for i in 0..<count { if let name = bytes.name(132 + 12 * i), let at = bytes.whole(136 + 12 * i) { tags[name] = at } }
    if bytes.name(16) == "GRAY" {
      guard let curve = tags["kTRC"].flatMap({ bytes.curve($0) }) else { return nil }
      light = curve + curve + curve
      return
    }
    guard bytes.name(16) == "RGB ", bytes.name(20) == "XYZ " else { return nil }
    let curves = ["rTRC", "gTRC", "bTRC"].compactMap { tags[$0].flatMap { bytes.curve($0) } }, places = ["rXYZ", "gXYZ", "bXYZ"].compactMap { tags[$0].flatMap { bytes.place($0) } }
    guard curves.count == 3, places.count == 3 else { return nil }
    light = curves[0] + curves[1] + curves[2]
    (red, green, blue) = (Self.toSRGB(places[0]), Self.toSRGB(places[1]), Self.toSRGB(places[2]))
  }
  /// Light for an eye that is used to paper under 5000 K, as profiles say it, in the red, green and blue of sRGB.
  private static func toSRGB(_ xyz: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(3.1338561, -0.9787684, 0.0719453) * xyz.x + SIMD3(-1.6168667, 1.9161415, -0.2289914) * xyz.y + SIMD3(-0.4906146, 0.0334540, 1.4052427) * xyz.z
  }

  /// Whether it changes no colour by more than two steps of 255. Many files say sRGB with numbers that are a little off.
  var isSRGB: Bool {
    let steps = stride(from: 0, through: 256, by: 32).map { UInt8(min($0, 255)) }
    var all: [UInt8] = []
    for r in steps { for g in steps { for b in steps { all += [r, g, b, 255] } } }
    return zip(all, shown(all)).allSatisfy { abs(Int($0) - Int($1)) <= 2 }
  }

  /// Four numbers for each point that mean this, as sRGB. What sRGB cannot show gets as near as each of its three goes.
  func shown(_ bytes: [UInt8]) -> [UInt8] {
    let fine: Float = 65535, numbers = Self.numbers
    return unsafe [UInt8](unsafeUninitializedCapacity: bytes.count) { room, made in
      for i in stride(from: 0, to: bytes.count, by: 4) {
        let all = red * light[Int(bytes[i])] + green * light[256 + Int(bytes[i + 1])] + blue * light[512 + Int(bytes[i + 2])]
        let place = all.clamped(lowerBound: .zero, upperBound: .one) * fine + 0.5
        unsafe room[i] = numbers[Int(place.x)]
        unsafe room[i + 1] = numbers[Int(place.y)]
        unsafe room[i + 2] = numbers[Int(place.z)]
        unsafe room[i + 3] = bytes[i + 3]
      }
      made = bytes.count
    }
  }
  /// The number of sRGB for so much light, from none in 65535 steps to all.
  private static let numbers: [UInt8] = (0...65535).map { i in
    let light = Float(i) / 65535
    return UInt8((light <= 0.0031308 ? 12.92 * light : 1.055 * pow(light, 1 / 2.4) - 0.055) * 255 + 0.5)
  }

  // MARK: Finding and reading it

  private static func profile(in file: [UInt8]) -> [UInt8]? {
    let bytes = Reader(bytes: file)
    if file.starts(with: [0xFF, 0xD8]) {
      // A JPEG has it in pieces of at most 64 KB, each with its number.
      var pieces: [(number: UInt8, bytes: ArraySlice<UInt8>)] = [], at = 2
      while at + 4 <= file.count, file[at] == 0xFF, file[at + 1] != 0xDA {
        // Between two pieces of the file there may be any number of these.
        if file[at + 1] == 0xFF { at += 1; continue }
        let end = at + 2 + (Int(file[at + 2]) << 8 | Int(file[at + 3]))
        guard end <= file.count, end >= at + 4 else { return nil }
        if file[at + 1] == 0xE2, end >= at + 18, file[at + 4..<at + 16].elementsEqual("ICC_PROFILE\0".utf8) { pieces.append((file[at + 16], file[at + 18..<end])) }
        at = end
      }
      return pieces.isEmpty ? nil : pieces.sorted { $0.number < $1.number }.flatMap(\.bytes)
    }
    guard file.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return nil }
    var at = 8
    while let count = bytes.whole(at), let name = bytes.name(at + 4), name != "IDAT", at + 12 + count <= file.count {
      if name == "iCCP" {
        let piece = file[at + 8..<at + 8 + count]
        // Its name, a 0, and how it is packed, for which there is only one way.
        guard let end = piece.firstIndex(of: 0), end + 2 < piece.endIndex else { return nil }
        return unpacked(Array(piece[(end + 2)...]))
      }
      at += 12 + count
    }
    return nil
  }
  private static func unpacked(_ packed: [UInt8]) -> [UInt8]? {
    for size in [1 << 16, 1 << 20, 1 << 23] {
      var count: Int32 = -1
      let bytes = unsafe [UInt8](unsafeUninitializedCapacity: size) { room, made in
        count = packed.withUnsafeBufferPointer { from in unsafe pictureUnpack(room.baseAddress!, Int32(size), from.baseAddress!, Int32(from.count)) }
        made = max(Int(count), 0)
      }
      if count >= 0 { return bytes }
    }
    return nil
  }

  /// Numbers of a profile, the highest byte first. Nil past its end.
  private struct Reader {
    let bytes: [UInt8]
    func has(_ at: Int, _ count: Int) -> Bool { at >= 0 && at <= bytes.count - count }
    func half(_ at: Int) -> Int? { has(at, 2) ? Int(bytes[at]) << 8 | Int(bytes[at + 1]) : nil }
    func whole(_ at: Int) -> Int? { half(at).flatMap { high in half(at + 2).map { high << 16 | $0 } } }
    func name(_ at: Int) -> String? { has(at, 4) ? String(decoding: bytes[at..<at + 4], as: UTF8.self) : nil }
    /// 16 bits before the point, with a sign, and 16 after it.
    func fixed(_ at: Int) -> Float? { whole(at).map { Float(Int32(truncatingIfNeeded: $0)) / 65536 } }

    func place(_ at: Int) -> SIMD3<Float>? {
      guard name(at) == "XYZ ", let x = fixed(at + 8), let y = fixed(at + 12), let z = fixed(at + 16) else { return nil }
      return SIMD3(x, y, z)
    }
    /// The light of each of 256 numbers.
    func curve(_ at: Int) -> [Float]? {
      let steps = (0..<256).map { Float($0) / 255 }
      if name(at) == "curv", let count = whole(at + 8), has(at + 12, 2 * count) {
        if count == 0 { return steps }
        if count == 1 { return half(at + 12).map { power in steps.map { pow($0, Float(power) / 256) } } }
        return steps.map { step in
          let place = step * Float(count - 1), first = min(Int(place), count - 2), part = place - Float(first)
          return (Float(half(at + 12 + 2 * first)!) * (1 - part) + Float(half(at + 14 + 2 * first)!) * part) / 65535
        }
      }
      guard name(at) == "para", let kind = half(at + 8), kind < 5 else { return nil }
      let p = (0..<[1, 3, 4, 5, 7][kind]).compactMap { fixed(at + 12 + 4 * $0) }
      guard p.count == [1, 3, 4, 5, 7][kind] else { return nil }
      func power(_ x: Float) -> Float { pow(max(p[1] * x + p[2], 0), p[0]) }
      return steps.map { x in
        switch kind {
        case 0: pow(x, p[0])
        case 1: power(x)
        case 2: power(x) + p[3]
        case 3: x >= p[4] ? power(x) : p[3] * x
        default: x >= p[4] ? power(x) + p[5] : p[3] * x + p[6]
        }
      }
    }
  }
}
