import simd

/// The palette hue of a symbol kind's badge, shared by the retained `KindBadge` and the immediate
/// `kindBadge`.
public enum KindBadgeColor {
  /// The hue for a kind's letter: M method, P property, V variable, C class, S struct, E (or c, a
  /// case) enum, Pr protocol; grey for anything else.
  public static func color(forLetter letter: String) -> float4 {
    switch letter {
    case "M": .hue(.badgeMethod)
    case "P": .hue(.badgeProperty)
    case "V": .hue(.badgeVariable)
    case "C": .hue(.badgeClass)
    case "S": .hue(.badgeStruct)
    case "E", "c": .hue(.badgeEnum)
    case "Pr": .hue(.indigo)
    default: .hue(.gray)
    }
  }

  /// The same from a letter's UTF-8 bytes, for a caller that holds no `String`.
  public static func color(forUTF8 bytes: UnsafeBufferPointer<UInt8>) -> float4 {
    switch bytes.count {
    case 1:
      switch bytes[0] {
      case UInt8(ascii: "M"): return .hue(.badgeMethod)
      case UInt8(ascii: "P"): return .hue(.badgeProperty)
      case UInt8(ascii: "V"): return .hue(.badgeVariable)
      case UInt8(ascii: "C"): return .hue(.badgeClass)
      case UInt8(ascii: "S"): return .hue(.badgeStruct)
      case UInt8(ascii: "E"), UInt8(ascii: "c"): return .hue(.badgeEnum)
      default: return .hue(.gray)
      }
    case 2 where bytes[0] == UInt8(ascii: "P") && bytes[1] == UInt8(ascii: "r"):
      return .hue(.indigo)
    default:
      return .hue(.gray)
    }
  }
}
