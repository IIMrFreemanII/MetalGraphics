internal import Dispatch

/// Masks of what each pixel shows, as Cryptomatte keeps them in an OpenEXR file: programs that put pictures together pick an object by its name, with soft edges.
public enum Cryptomatte {
  /// The number that stands for a name: MurmurHash3 (x86, 32 bits, seed 0) of its UTF-8 bytes. As a float it is always an ordinary one: where all bits of the exponent are the same, its lowest is turned over.
  public static func number(_ name: String) -> UInt32 {
    let bytes = Array(name.utf8)
    func rotated(_ value: UInt32, _ by: UInt32) -> UInt32 { value << by | value >> (32 - by) }
    func mixed(_ block: UInt32) -> UInt32 { rotated(block &* 0xcc9e_2d51, 15) &* 0x1b87_3593 }
    var hash: UInt32 = 0
    let whole = bytes.count & ~3
    for start in stride(from: 0, to: whole, by: 4) {
      let block = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[start + $1]) << (8 * $1) }
      hash = rotated(hash ^ mixed(block), 13) &* 5 &+ 0xe654_6b64
    }
    if whole < bytes.count {
      hash ^= mixed((whole..<bytes.count).reduce(UInt32(0)) { $0 | UInt32(bytes[$1]) << (8 * ($1 - whole)) })
    }
    hash ^= UInt32(truncatingIfNeeded: bytes.count)
    hash = (hash ^ hash >> 16) &* 0x85eb_ca6b
    hash = (hash ^ hash >> 13) &* 0xc2b2_ae35
    hash ^= hash >> 16
    let exponent = hash >> 23 & 255
    if exponent == 0 || exponent == 255 { hash ^= 1 << 23 }
    return hash
  }

  /// The layers of one kind of mask, and what the file's header has to say of them.
  /// - Parameters:
  ///   - kind: What the mask is called, such as "CryptoObject".
  ///   - seen: For each pixel `slots` pairs: which thing it shows, counted from 1 (0 is an empty slot), and in how many samples. In any order, and a thing may stand in two slots.
  ///   - samples: How many samples each pixel has.
  ///   - names: What each thing is called: `names[0]` is thing 1. Things with the same name are one. One that is nil is left out.
  public static func layers(_ kind: String, seen: [SIMD2<UInt32>], slots: Int, samples: [UInt32], names: [String?]) -> (layers: [PictureFile.Layer], about: [String: String]) {
    let points = samples.count
    precondition(slots > 0 && seen.count == points * slots, "These are not the slots of such a picture.")
    // Each name once, with its number, and for each thing which of these it is.
    var known = [String: Int]()
    var numbers = [UInt32](), manifest = [String]()
    let things: [Int?] = names.map { name in
      guard let name else { return nil }
      if let index = known[name] { return index }
      known[name] = numbers.count
      let number = number(name)
      numbers.append(number)
      manifest.append("\(quoted(name)):\"\(hex(number))\"")
      return numbers.count - 1
    }

    var first = [SIMD4<Float>](repeating: .zero, count: points), second = first, third = first
    let block = 4096, finalNumbers = numbers
    first.withUnsafeMutableBufferPointer { first in
      second.withUnsafeMutableBufferPointer { second in
        third.withUnsafeMutableBufferPointer { third in
          nonisolated(unsafe) let out = unsafe (first, second, third)
          DispatchQueue.concurrentPerform(iterations: (points + block - 1) / block) { part in
            // The things of one pixel: the number of each name, and in how many samples.
            var shown = [(number: UInt32, name: Int, count: UInt64)](repeating: (0, 0, 0), count: slots)
            for point in part * block..<min(points, (part + 1) * block) where samples[point] > 0 {
              var used = 0
              for slot in point * slots..<(point + 1) * slots {
                let thing = Int(seen[slot].x), count = UInt64(seen[slot].y)
                guard thing > 0, thing <= things.count, count > 0, let name = things[thing - 1] else { continue }
                var at = 0
                while at < used, shown[at].name != name { at += 1 }
                if at < used { shown[at].count += count }
                else {
                  shown[used] = (finalNumbers[name], name, count)
                  used += 1
                }
              }
              // The six that cover the most, one after the other to the front.
              var values = SIMD8<Float>.zero, covered = SIMD8<Float>.zero
              for rank in 0..<min(used, 6) {
                var best = rank
                for other in rank + 1..<used where shown[other].count > shown[best].count || shown[other].count == shown[best].count && shown[other].number < shown[best].number { best = other }
                shown.swapAt(rank, best)
                values[rank] = Float(bitPattern: shown[rank].number)
                covered[rank] = min(1, Float(shown[rank].count) / Float(samples[point]))
              }
              unsafe out.0[point] = SIMD4(values[0], covered[0], values[1], covered[1])
              unsafe out.1[point] = SIMD4(values[2], covered[2], values[3], covered[3])
              unsafe out.2[point] = SIMD4(values[4], covered[4], values[5], covered[5])
            }
          }
        }
      }
    }

    let key = "cryptomatte/\(hex(number(kind)).prefix(7))/"
    let about = [key + "name": kind, key + "hash": "MurmurHash3_32", key + "conversion": "uint32_to_float32", key + "manifest": "{\(manifest.joined(separator: ","))}"]
    let layers = [first, second, third].enumerated().map { index, pixels in PictureFile.Layer("\(kind)0\(index)", channels: "RGBA", isFine: true, pixels, isColor: false) }
    return (layers, about)
  }

  /// Eight hex digits, in small letters.
  private static func hex(_ number: UInt32) -> String {
    let digits = String(number, radix: 16)
    return String(repeating: "0", count: 8 - digits.count) + digits
  }

  /// A string as JSON writes it.
  private static func quoted(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      case "\u{8}": out += "\\b"
      case "\u{c}": out += "\\f"
      default:
        if scalar.value < 0x20 { out += "\\u" + hex(scalar.value).suffix(4) } else { out.unicodeScalars.append(scalar) }
      }
    }
    return out + "\""
  }
}
