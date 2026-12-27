import simd

/// The numbers of a picture as its texture takes them, row by row from the top.
public struct PicturePixels: Sendable {
  /// How they are kept on the GPU.
  public enum Layout: Sendable {
    /// Display colours, and four plain numbers.
    case color, plain
    /// One number, 8 bits.
    case single
    /// One number, 16 bits.
    case fine
    /// Four half floats.
    case light
    public var bytes: Int {
      switch self {
      case .single: 1
      case .fine: 2
      case .color, .plain: 4
      case .light: 8
      }
    }
  }
  public let width, height: Int
  public let layout: Layout
  public internal(set) var bytes: [UInt8]
}

extension PicturePixels {
  /// The average as a node gives it: display colours, plain numbers or, for a tilt, none.
  var average: SIMD3<Float> {
    var sum = SIMD3<Float>.zero, taken: Float = 0
    // A few thousand places are enough for a colour that stands for the whole.
    let step = max(1, Int((Double(width * height) / 4096).squareRoot()))
    bytes.withUnsafeBytes { b in
      for y in stride(from: step / 2, to: height, by: step) {
        for x in stride(from: step / 2, to: width, by: step) {
          let at = (y * width + x) * layout.bytes
          switch layout {
          case .single: sum += SIMD3(repeating: Float(b[at]) / 255)
          case .fine: sum += SIMD3(repeating: Float(b.loadUnaligned(fromByteOffset: at, as: UInt16.self)) / 65535)
          case .color, .plain: sum += SIMD3(Float(b[at]), Float(b[at + 1]), Float(b[at + 2])) / 255
          case .light: sum += simd_clamp(SIMD3((0..<3).map { Float(Float16(bitPattern: b.loadUnaligned(fromByteOffset: at + $0 * 2, as: UInt16.self))) }), .zero, .one)
          }
          taken += 1
        }
      }
    }
    return taken > 0 ? sum / taken : [0.5, 0.5, 0.5]
  }
}
