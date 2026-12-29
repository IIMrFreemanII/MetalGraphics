internal import CPictureFiles
internal import Dispatch
public import Foundation

extension PictureFile {
  /// A layer of an OpenEXR file: four numbers for each pixel, row by row from the top, of which the first few are its channels.
  public struct Layer: Sendable, Equatable {
    /// Nothing for the picture itself.
    public var name: String
    /// A letter for each number that is written, such as "RGB", "RGBA", "XYZ" or "Z".
    public var channels: String
    public var pixels: [SIMD4<Float>]
    /// Written with 32 bits for each number, and not with 16.
    public var isFine: Bool
    /// Whether its numbers are red, green and blue, which `Colors` turns.
    public var isColor: Bool

    public init(_ name: String = "", channels: String = "RGB", isFine: Bool = false, _ pixels: [SIMD4<Float>], isColor: Bool? = nil) {
      self.isColor = isColor ?? channels.hasPrefix("RGB")
      self.name = name
      self.channels = channels
      self.isFine = isFine
      self.pixels = pixels
    }
  }

  /// Where a part of a picture lies: so many pixels from the left and the top of a whole one, and the size of that.
  public struct Frame: Sendable, Hashable, Codable {
    public var left, top, width, height: Int
    public init(left: Int, top: Int, width: Int, height: Int) { (self.left, self.top, self.width, self.height) = (left, top, width, height) }
  }

  /// An OpenEXR file of light, row by row from the top: red, green and blue as half floats, rounded towards zero, so that what is too bright for them stays as bright
  /// as they can be. The fourth number of a point is not written.
  public static func exr(width: Int, height: Int, light: [SIMD4<Float>], colors: Colors = .rec709, in frame: Frame? = nil) -> Data {
    exr(width: width, height: height, layers: [Layer("", channels: "RGB", light)], colors: colors, in: frame)
  }

  /// An OpenEXR file of layers. `about` are texts that its header holds under their names. The light is that of linear Rec. 709, and the file holds its layers of colours in `colors`. Of a part of a
  /// picture the file says where that lies in its `frame`, and programs that put pictures together lay it there.
  public static func exr(width: Int, height: Int, layers: [Layer], about: [String: String] = [:], colors: Colors = .rec709, in frame: Frame? = nil) -> Data {
    precondition(width > 0 && height > 0 && !layers.isEmpty && layers.allSatisfy { $0.pixels.count == width * height }, "These are not the numbers of such a picture.")
    let frame = frame ?? Frame(left: 0, top: 0, width: width, height: height)
    precondition(frame.left >= 0 && frame.top >= 0 && frame.left + width <= frame.width && frame.top + height <= frame.height, "The part does not lie in its frame.")
    /// A channel of the file: its name, and where its numbers are.
    struct Channel: Sendable {
      let name: [UInt8]
      let layer: Int, number: Int
      let isFine: Bool
    }
    var channels = [Channel]()
    for (index, layer) in layers.enumerated() {
      precondition((1...4).contains(layer.channels.count), "A layer has from 1 to 4 letters.")
      for (number, letter) in layer.channels.enumerated() {
        let name = layer.name.isEmpty ? String(letter) : "\(layer.name).\(letter)"
        channels.append(Channel(name: Array(name.utf8), layer: index, number: number, isFine: layer.isFine))
      }
    }
    // In the order of the bytes of their names, as the format wants them.
    channels.sort { $0.name.lexicographicallyPrecedes($1.name) }
    precondition(!zip(channels, channels.dropFirst()).contains { $0.name == $1.name }, "Two channels have the same name.")

    var fields = [(name: [UInt8], type: [UInt8], bytes: [UInt8])]()
    func field(_ name: String, _ type: String, _ bytes: [UInt8]) { fields.append((Array(name.utf8), Array(type.utf8), bytes)) }
    func numbers(_ values: [UInt32]) -> [UInt8] { values.flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } } }
    // 1 is a half float, 2 a float.
    field("channels", "chlist", channels.flatMap { $0.name + [0] + numbers([$0.isFine ? 2 : 1, 0, 1, 1]) } + [0])
    field("compression", "compression", [3])
    field("dataWindow", "box2i", numbers([UInt32(frame.left), UInt32(frame.top), UInt32(frame.left + width - 1), UInt32(frame.top + height - 1)]))
    field("displayWindow", "box2i", numbers([0, 0, UInt32(frame.width - 1), UInt32(frame.height - 1)]))
    field("lineOrder", "lineOrder", [0])
    field("pixelAspectRatio", "float", numbers([Float(1).bitPattern]))
    field("screenWindowCenter", "v2f", numbers([0, 0]))
    field("screenWindowWidth", "float", numbers([Float(1).bitPattern]))
    if colors == .acescg {
      // Both say which colours these are: programs from before OpenEXR 3.4 know only the first.
      field("chromaticities", "chromaticities", numbers(colors.chromaticities.map { Float($0).bitPattern }))
      field("colorInteropID", "string", Array(Colors.acescgName.utf8))
    }
    let taken = Set(fields.map(\.name))
    for (name, text) in about.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }) {
      precondition(!name.isEmpty && !name.utf8.contains(0) && !taken.contains(Array(name.utf8)), "A text of the header cannot have this name.")
      field(name, "string", Array(text.utf8))
    }

    let longest = max(fields.map { max($0.name.count, $0.type.count) }.max() ?? 0, channels.map(\.name.count).max() ?? 0)
    precondition(longest <= 255, "A name of more than 255 bytes does not fit in the file.")
    var header = [UInt8]()
    header += numbers([0x0131_2f76, longest > 31 ? 0x402 : 2])
    for field in fields {
      header += field.name
      header.append(0)
      header += field.type
      header.append(0)
      header += numbers([UInt32(field.bytes.count)])
      header += field.bytes
    }
    header.append(0)

    // Pieces of 16 rows. In each row all of one channel, then the next.
    let inOrder = channels
    let pixelBytes = inOrder.reduce(0) { $0 + ($1.isFine ? 4 : 2) }
    let chunks = atOnce((height + 15) / 16) { piece -> [UInt8] in
      let first = piece * 16, rows = min(16, height - first), size = rows * width * pixelBytes
      var raw = [UInt8](repeating: 0, count: size)
      // Of the layers whose colours change, this piece's pixels in the file's own.
      var turned = [Int: [SIMD4<Float>]]()
      if colors != .rec709 {
        for (index, layer) in layers.enumerated() where layer.isColor { turned[index] = layer.pixels[first * width..<(first + rows) * width].map(colors.turned) }
      }
      raw.withUnsafeMutableBufferPointer { raw in
        // Where the channel begins in a row, in bytes for each pixel of the width.
        var before = 0
        for channel in inOrder {
          let number = channel.number, each = channel.isFine ? 4 : 2
          let own = turned[channel.layer], top = own == nil ? first : 0
          (own ?? layers[channel.layer].pixels).withUnsafeBufferPointer { pixels in
            for row in 0..<rows {
              var at = (row * pixelBytes + before) * width
              let line = (top + row) * width
              if channel.isFine {
                for x in 0..<width {
                  let bits = unsafe pixels[line + x][number].bitPattern
                  unsafe raw[at] = UInt8(truncatingIfNeeded: bits)
                  unsafe raw[at + 1] = UInt8(truncatingIfNeeded: bits >> 8)
                  unsafe raw[at + 2] = UInt8(truncatingIfNeeded: bits >> 16)
                  unsafe raw[at + 3] = UInt8(truncatingIfNeeded: bits >> 24)
                  at += 4
                }
              } else {
                for x in 0..<width {
                  let half = unsafe Self.half(pixels[line + x][number])
                  unsafe raw[at] = UInt8(truncatingIfNeeded: half)
                  unsafe raw[at + 1] = UInt8(half >> 8)
                  at += 2
                }
              }
            }
          }
          before += each
        }
      }
      // All low bytes, then all high ones, each as what it differs from the one before.
      var mixed = [UInt8](repeating: 0, count: size)
      mixed.withUnsafeMutableBufferPointer { mixed in
        raw.withUnsafeBufferPointer { raw in
          for i in 0..<size / 2 { unsafe (mixed[i], mixed[size / 2 + i]) = (raw[2 * i], raw[2 * i + 1]) }
        }
        var before = unsafe Int(mixed[0])
        for i in 1..<size {
          let now = unsafe Int(mixed[i])
          unsafe mixed[i] = UInt8(truncatingIfNeeded: now - before + 128)
          before = now
        }
      }
      let small = packed(mixed)
      return small.count < size ? small : raw
    }

    // Where each piece begins, then the pieces, each with its first row and its length.
    var file = Data()
    file.reserveCapacity(header.count + chunks.reduce(0) { $0 + 16 + $1.count })
    file.append(contentsOf: header)
    var place = UInt64(header.count + 8 * chunks.count)
    for chunk in chunks {
      file.append(contentsOf: numbers([UInt32(truncatingIfNeeded: place), UInt32(truncatingIfNeeded: place >> 32)]))
      place += UInt64(8 + chunk.count)
    }
    for (i, chunk) in chunks.enumerated() {
      file.append(contentsOf: numbers([UInt32(frame.top + 16 * i), UInt32(chunk.count)]))
      file.append(contentsOf: chunk)
    }
    return file
  }

  /// The layers of an OpenEXR file and the texts in its header, their colours in linear Rec. 709 whatever the file's are. Of files with one part in rows, not packed or packed as ZIP or ZIPS.
  public static func layers(_ file: Data) throws(Failure) -> (width: Int, height: Int, layers: [Layer], about: [String: String]) {
    let bytes = [UInt8](file)
    var cursor = EXRCursor(bytes: bytes, at: 0, end: bytes.count)
    guard bytes.count >= 4, try cursor.number() == 0x0131_2f76 else { throw Failure(whole: "This is not an OpenEXR file.") }
    let version = try cursor.number()
    guard version & 0xff == 2 else { throw Failure(whole: "This OpenEXR file is of a version that is not read.") }
    if version & 0x200 != 0 { throw Failure(whole: "This OpenEXR file is in tiles, which are not read.") }
    if version & 0x800 != 0 { throw Failure(whole: "This OpenEXR file holds deep data, which is not read.") }
    if version & 0x1000 != 0 { throw Failure(whole: "This OpenEXR file has several parts, which are not read.") }
    guard version & ~0x4ff == 0 else { throw Failure(whole: "This OpenEXR file has a kind of content that is not read.") }

    var about = [String: String]()
    var list: Range<Int>?, packing: Range<Int>?, window: Range<Int>?, chromaticities: Range<Int>?
    while true {
      let name = try cursor.name()
      if name.isEmpty { break }
      let type = try cursor.name()
      let value = try cursor.take(Int(try cursor.number()))
      switch String(decoding: name, as: UTF8.self) {
      case "channels": list = value
      case "compression": packing = value
      case "dataWindow": window = value
      case "chromaticities": chromaticities = value
      default: break
      }
      if type.elementsEqual("string".utf8) { about[String(decoding: name, as: UTF8.self)] = String(decoding: bytes[value], as: UTF8.self) }
    }
    guard let list, let packing, let window, packing.count == 1, window.count == 16 else { throw Failure(whole: "This OpenEXR file does not say what its picture is like.") }

    let compression = bytes[packing.lowerBound]
    let rowsEach: Int
    switch compression {
    case 0, 2: rowsEach = 1
    case 3: rowsEach = 16
    default:
      let names: [UInt8: String] = [1: "RLE", 4: "PIZ", 5: "PXR24", 6: "B44", 7: "B44A", 8: "DWAA", 9: "DWAB"]
      throw Failure(whole: "This OpenEXR file is packed in a way that is not read (\(names[compression] ?? "number \(compression)")).")
    }

    var corners = EXRCursor(bytes: bytes, at: window.lowerBound, end: window.upperBound)
    var corner = [Int]()
    for _ in 0..<4 { corner.append(Int(Int32(bitPattern: try corners.number()))) }
    let top = corner[1], width = corner[2] - corner[0] + 1, height = corner[3] - top + 1
    guard (1...32768).contains(width), (1...32768).contains(height), width * height <= 1 << 27 else { throw Failure(whole: "This OpenEXR file has a picture of a size that is not read.") }

    // How its colours are turned back to those of a display. Nil when they are these already.
    var turn: ColorTurn?
    let usual = Colors.rec709.chromaticities
    var told: [Double]?
    if let chromaticities {
      guard chromaticities.count == 32 else { throw Failure(whole: "This OpenEXR file says what its colours are in a way that makes no sense.") }
      var values = EXRCursor(bytes: bytes, at: chromaticities.lowerBound, end: chromaticities.upperBound)
      told = try (0..<8).map { _ throws(Failure) in Double(Float(bitPattern: try values.number())) }
    } else if about["colorInteropID"] == Colors.acescgName {
      told = Colors.acescg.chromaticities
    }
    if let told, !zip(told, usual).allSatisfy({ abs($0 - $1) <= 0.001 }) {
      guard let back = ColorTurn(from: told, to: usual) else { throw Failure(whole: "This OpenEXR file says what its colours are in a way that makes no sense.") }
      turn = back
    }
    // It says how the file holds them, and not how they are given out.
    if about["colorInteropID"] == Colors.acescgName { about["colorInteropID"] = nil }
    // What the masks are called, whose numbers are no colours.
    let masks = about.filter { $0.key.hasPrefix("cryptomatte/") && $0.key.hasSuffix("/name") }.map(\.value)

    var found = [EXRChannel]()
    var seen = Set<String>()
    var inList = EXRCursor(bytes: bytes, at: list.lowerBound, end: list.upperBound)
    var taken = 0
    while true {
      let letters = try inList.name()
      if letters.isEmpty { break }
      let type = try inList.number()
      _ = try inList.number()
      let across = try inList.number(), down = try inList.number()
      guard type <= 2 else { throw Failure(whole: "This OpenEXR file has numbers of a kind that is not read.") }
      guard across == 1, down == 1 else { throw Failure(whole: "This OpenEXR file has channels with fewer numbers than pixels, which are not read.") }
      guard found.count < 1024 else { throw Failure(whole: "This OpenEXR file has too many channels.") }
      guard let name = String(validating: letters, as: UTF8.self), seen.insert(name).inserted else { throw Failure(whole: "This OpenEXR file has a channel with a name that cannot be used.") }
      found.append(EXRChannel(name: name, type: type, before: taken))
      taken += type == 1 ? 2 : 4
    }
    let channels = found, pixelBytes = taken
    guard !channels.isEmpty else { throw Failure(whole: "This OpenEXR file has no channels.") }

    // The table of the places of the pieces, then each piece is looked at, before memory for the picture is taken.
    let count = (height + rowsEach - 1) / rowsEach
    var table = EXRCursor(bytes: bytes, at: try cursor.take(8 * count).lowerBound, end: cursor.at)
    var pieces = [Range<Int>?](repeating: nil, count: count)
    var room = bytes.count - cursor.at
    for _ in 0..<count {
      let low = try table.number(), high = try table.number()
      let place = UInt64(low) | UInt64(high) << 32
      guard place >= UInt64(cursor.at), place <= UInt64(bytes.count) else { throw Failure(whole: "This OpenEXR file ends too early.") }
      var piece = EXRCursor(bytes: bytes, at: Int(place), end: bytes.count)
      let row = Int(Int32(bitPattern: try piece.number())) - top
      let data = try piece.take(Int(try piece.number()))
      guard row >= 0, row < height, row % rowsEach == 0, pieces[row / rowsEach] == nil else { throw Failure(whole: "This OpenEXR file has a piece in a wrong place.") }
      let size = min(rowsEach, height - row) * width * pixelBytes
      // Pieces do not share bytes, and zlib makes at most 1032 bytes of one.
      room -= 8 + data.count
      guard room >= 0, data.count == size || compression != 0 && data.count < size && size / 1032 <= data.count else { throw Failure(whole: "This OpenEXR file has a piece of a wrong size.") }
      pieces[row / rowsEach] = data
    }

    let places = pieces.compactMap { $0 }
    let unpacked = atOnce(count) { piece -> [UInt8]? in
      let size = min(rowsEach, height - piece * rowsEach) * width * pixelBytes
      return unpack(bytes, places[piece], into: size)
    }
    let rows = unpacked.compactMap { $0 }
    guard rows.count == count else { throw Failure(whole: "This OpenEXR file has a piece that cannot be unpacked.") }

    let layers = grouped(channels).map { group in
      let isColor = group.letters.hasPrefix("RGB") && !masks.contains { group.name.hasPrefix($0) }, back = isColor ? turn : nil
      let pixels = unsafe [SIMD4<Float>](unsafeUninitializedCapacity: width * height) { buffer, filled in
        nonisolated(unsafe) let out = unsafe buffer
        DispatchQueue.concurrentPerform(iterations: count) { piece in
          let first = piece * rowsEach
          rows[piece].withUnsafeBufferPointer { raw in
            for row in 0..<min(rowsEach, height - first) {
              let line = (first + row) * width
              for x in 0..<width { unsafe out.initializeElement(at: line + x, to: .zero) }
              for (slot, index) in group.channels.enumerated() {
                let channel = channels[index]
                var at = (row * pixelBytes + channel.before) * width
                for x in 0..<width {
                  var bits = unsafe UInt32(raw[at]) | UInt32(raw[at + 1]) << 8
                  if channel.type == 1 {
                    unsafe out[line + x][slot] = Float(Float16(bitPattern: UInt16(bits)))
                    at += 2
                  } else {
                    bits |= unsafe UInt32(raw[at + 2]) << 16 | UInt32(raw[at + 3]) << 24
                    unsafe out[line + x][slot] = channel.type == 2 ? Float(bitPattern: bits) : Float(bits)
                    at += 4
                  }
                }
              }
              if let back { for x in 0..<width { unsafe out[line + x] = back(out[line + x]) } }
            }
          }
        }
        filled = width * height
      }
      return Layer(group.name, channels: group.letters, isFine: group.channels.contains { channels[$0].type != 1 }, pixels, isColor: isColor)
    }
    return (width, height, layers, about)
  }

  /// The half float next to a number on the side of zero.
  static func half(_ value: Float) -> UInt16 {
    guard value.isFinite else { return value > 0 ? 0x7bff : value < 0 ? 0xfbff : 0 }
    let near = Float16(min(max(value, -65504), 65504))
    return (Float(near).magnitude > value.magnitude ? near.magnitude.nextDown * (value < 0 ? -1 : 1) : near).bitPattern
  }
}

extension PictureFile.Failure {
  /// With the whole of what is said.
  fileprivate init(whole: String) { errorDescription = whole }
}

/// A place in the bytes of a file, which is never read past its end.
private struct EXRCursor {
  let bytes: [UInt8]
  var at: Int
  let end: Int

  /// The places of the next `count` bytes.
  mutating func take(_ count: Int) throws(PictureFile.Failure) -> Range<Int> {
    guard count >= 0, count <= end - at else { throw PictureFile.Failure(whole: "This OpenEXR file ends too early.") }
    defer { at += count }
    return at..<at + count
  }

  mutating func number() throws(PictureFile.Failure) -> UInt32 {
    try take(4).reversed().reduce(0) { $0 << 8 | UInt32(bytes[$1]) }
  }

  /// The bytes up to the next 0, at most 255.
  mutating func name() throws(PictureFile.Failure) -> ArraySlice<UInt8> {
    let start = at
    while at < end, bytes[at] != 0 {
      at += 1
      if at - start > 255 { throw PictureFile.Failure(whole: "This OpenEXR file has a name that is too long.") }
    }
    guard at < end else { throw PictureFile.Failure(whole: "This OpenEXR file ends too early.") }
    defer { at += 1 }
    return bytes[start..<at]
  }
}

private struct EXRChannel: Sendable {
  let name: String
  /// 0 a whole number, 1 a half float, 2 a float.
  let type: UInt32
  /// How many bytes for each pixel of a row come before it.
  let before: Int
}

/// Which channels make which layer, in the order of the layers.
private func grouped(_ channels: [EXRChannel]) -> [(name: String, letters: String, channels: [Int])] {
  var byName = [[UInt8]: [String: Int]]()
  var alone = [(name: String, letters: String, channels: [Int])]()
  for (index, channel) in channels.enumerated() {
    let dot = channel.name.utf8.lastIndex(of: UInt8(ascii: "."))
    let name = dot.map { String(decoding: channel.name.utf8[..<$0], as: UTF8.self) } ?? ""
    let letter = dot.map { String(decoding: channel.name.utf8[channel.name.utf8.index(after: $0)...], as: UTF8.self) } ?? channel.name
    if letter.count == 1, dot == nil || !name.isEmpty { byName[Array(name.utf8), default: [:]][letter] = index }
    else { alone.append((channel.name, "V", [index])) }
  }
  var groups = [(name: String, letters: String, channels: [Int])]()
  for (bytes, letters) in byName {
    let name = String(decoding: bytes, as: UTF8.self)
    var left = letters
    func group(_ wanted: [String]) {
      let there = wanted.filter { left[$0] != nil }
      guard !there.isEmpty else { return }
      groups.append((name, there.joined(), there.compactMap { left.removeValue(forKey: $0) }))
    }
    group(["R", "G", "B", "A"])
    if left["X"] != nil || left["Y"] != nil { group(["X", "Y", "Z"]) }
    for (letter, index) in left { groups.append((name, letter, [index])) }
  }
  groups += alone
  // By name, and of one name the colors first, then the places, then the rest by their letters.
  func rank(_ letters: String) -> Int { "RGBA".contains(letters.prefix(1)) ? 0 : letters.hasPrefix("X") || letters.count > 1 && letters.hasPrefix("Y") ? 1 : 2 }
  return groups.sorted { one, other in
    if !one.name.utf8.elementsEqual(other.name.utf8) { return one.name.utf8.lexicographicallyPrecedes(other.name.utf8) }
    return (rank(one.letters), one.letters) < (rank(other.letters), other.letters)
  }
}

/// The `size` bytes of the rows of a piece, or nil when it does not hold them.
private func unpack(_ file: [UInt8], _ piece: Range<Int>, into size: Int) -> [UInt8]? {
  if piece.count == size { return Array(file[piece]) }
  var mixed = [UInt8](repeating: 0, count: size)
  let length = mixed.withUnsafeMutableBufferPointer { out in
    file.withUnsafeBufferPointer { file in
      guard let to = out.baseAddress, let from = file.baseAddress else { return -1 }
      return unsafe Int(pictureUnpack(to, Int32(size), from + piece.lowerBound, Int32(piece.count)))
    }
  }
  guard length == size else { return nil }
  // Each byte was kept as what it differs from the one before, all low bytes before all high ones.
  mixed.withUnsafeMutableBufferPointer { mixed in
    for i in 1..<max(size, 1) { unsafe mixed[i] = mixed[i - 1] &+ mixed[i] &- 128 }
  }
  return unsafe [UInt8](unsafeUninitializedCapacity: size) { raw, filled in
    mixed.withUnsafeBufferPointer { mixed in
      let second = (size + 1) / 2
      for i in 0..<size { unsafe raw.initializeElement(at: i, to: mixed[i & 1 == 0 ? i / 2 : second + i / 2]) }
    }
    filled = size
  }
}

/// What `make` gives for each number up to `count`, worked out at the same time.
private func atOnce<Value: Sendable>(_ count: Int, _ make: @Sendable (Int) -> Value) -> [Value] {
  unsafe [Value](unsafeUninitializedCapacity: count) { buffer, filled in
    nonisolated(unsafe) let out = unsafe buffer
    DispatchQueue.concurrentPerform(iterations: count) { i in unsafe out.initializeElement(at: i, to: make(i)) }
    filled = count
  }
}
