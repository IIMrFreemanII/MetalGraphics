import Foundation
import simd

/// A grey picture that a mask reads: how much, by the place on the skin's texture.
public struct GroomPicture: Codable, Equatable, Sendable {
  public static let mostSide = 1024
  public let width, height: Int
  /// Rows from the top, one byte for each place.
  public let bytes: Data

  public init(width: Int, height: Int, bytes: Data) throws {
    let sides = 1...Self.mostSide
    guard sides.contains(width), sides.contains(height) else { throw HairError("A picture has 1 to \(Self.mostSide) places a side.") }
    guard bytes.count == width * height else { throw HairError("A picture has one byte for each of its places.") }
    self.width = width
    self.height = height
    self.bytes = bytes
  }

  private enum Key: String, CodingKey { case width, height, bytes }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    try self.init(width: values.decode(Int.self, forKey: .width), height: values.decode(Int.self, forKey: .height),
                  bytes: values.decode(Data.self, forKey: .bytes))
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(width, forKey: .width)
    try values.encode(height, forKey: .height)
    try values.encode(bytes, forKey: .bytes)
  }

  /// 0...1 between the four nearest places. Outside 0...1 it repeats. u goes right, v goes down from the top row.
  public func value(_ uv: SIMD2<Float>) -> Float {
    // The two places on either side along one direction, and how far it is from the first to the second.
    func places(_ at: Float, _ count: Int) -> (Int, Int, Float) {
      // A place that is no number reads as 0.
      let within = at.isFinite ? at - at.rounded(.down) : 0
      let place = within * Float(count) - 0.5
      let first = place.rounded(.down)
      let index = (Int(first) + count) % count
      return (index, (index + 1) % count, place - first)
    }
    let (left, right, across) = places(uv.x, width)
    let (top, bottom, down) = places(uv.y, height)
    func byte(_ x: Int, _ y: Int) -> Float { Float(bytes[bytes.startIndex + y * width + x]) }
    let upper = simd_mix(byte(left, top), byte(right, top), across)
    let lower = simd_mix(byte(left, bottom), byte(right, bottom), across)
    return simd_mix(upper, lower, down) / 255
  }
}
