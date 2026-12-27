import Foundation
import simd

/// The body that hair is kept out of, worked out only around the hair, when a groom first needs it there.
public final class HairSolid: Sendable {
  private let make: @Sendable (_ low: SIMD3<Float>, _ high: SIMD3<Float>) -> HairBody?
  private let made = Locked([(low: SIMD3<Float>, high: SIMD3<Float>, body: HairBody?)]())
  /// Boxes begin and end on steps this long, in metres. The same hair so gets the same body, whatever was asked for before.
  static let step: Float = 0.08

  /// `make` gets two corners of a box. It gives nothing when the thing has no inside.
  public init(_ make: @escaping @Sendable (_ low: SIMD3<Float>, _ high: SIMD3<Float>) -> HairBody?) { self.make = make }

  /// The body between two corners. Nil when the thing has no inside there.
  public func body(around low: SIMD3<Float>, _ high: SIMD3<Float>) -> HairBody? { body(low, high) }

  func body(_ low: SIMD3<Float>, _ high: SIMD3<Float>) -> HairBody? {
    let low = Self.step * (low / Self.step).rounded(.down), high = Self.step * (high / Self.step).rounded(.up)
    return made.with { made in
      if let old = made.first(where: { $0.low == low && $0.high == high }) { return old.body }
      let body = make(low, high)
      if made.count >= 3 { made.removeFirst() }
      made.append((low, high, body))
      return body
    }
  }
}

private final class Locked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value
  init(_ value: Value) { self.value = value }
  func with<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&value) } }
}
