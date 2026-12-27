/// A turn, as Apple's `simd_quatf` and `simd_quatd`: x, y, z along the axis and w for the angle.
@frozen public struct Quaternion<S: VectorScalar>: Equatable, Sendable, CustomStringConvertible {
  public var vector: SIMD4<S>
  @inlinable @inline(__always) public init(vector: SIMD4<S>) { self.vector = vector }
  @inlinable @inline(__always) public init() { vector = .zero }
  @inlinable @inline(__always) public init(ix: S, iy: S, iz: S, r: S) { vector = SIMD4(ix, iy, iz, r) }
  @inlinable @inline(__always) public init(real: S, imag: SIMD3<S>) { vector = SIMD4(imag, real) }
  /// About an axis of length one.
  @inlinable public init(angle: S, axis: SIMD3<S>) { vector = SIMD4(axis * S.sine(angle / 2), S.cosine(angle / 2)) }
  /// The shortest turn that takes one direction of length one to another.
  @inlinable public init(from: SIMD3<S>, to: SIMD3<S>) {
    // Half way between them is as well known as they are, up to a right angle.
    func short(_ a: SIMD3<S>, _ b: SIMD3<S>) -> Self {
      let half = simd_normalize(a + b)
      return Self(real: simd_dot(a, half), imag: simd_cross(a, half))
    }
    if simd_dot(from, to) >= 0 { self = short(from, to); return }
    let half = simd_normalize(from) + simd_normalize(to)
    if simd_length_squared(half) <= S.ulpOfOne * S.ulpOfOne {
      // They are opposite, so any axis across them will do: that with the one of x, y and z that they lean to least.
      let a = simd_abs(from), side: SIMD3<S> = a.x <= a.y && a.x <= a.z ? SIMD3(1, 0, 0) : a.y <= a.z ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1)
      self.init(real: 0, imag: simd_normalize(simd_cross(from, side)))
      return
    }
    let middle = simd_normalize(half)
    self = short(from, middle) * short(middle, to)
  }
  /// The turn of a matrix whose columns stand square on each other and have length one.
  @inlinable public init(_ m: Matrix3x3<S>) {
    let (a, b, c) = m.columns, trace = a.x + b.y + c.z
    // Of the four ways the one that divides by the largest number.
    if trace >= 0 {
      let r = 2 * (1 + trace).squareRoot(), part = 1 / r
      self.init(ix: part * (b.z - c.y), iy: part * (c.x - a.z), iz: part * (a.y - b.x), r: r / 4)
    } else if a.x >= b.y && a.x >= c.z {
      let r = 2 * (1 - b.y - c.z + a.x).squareRoot(), part = 1 / r
      self.init(ix: r / 4, iy: part * (a.y + b.x), iz: part * (a.z + c.x), r: part * (b.z - c.y))
    } else if b.y >= c.z {
      let r = 2 * (1 - a.x - c.z + b.y).squareRoot(), part = 1 / r
      self.init(ix: part * (a.y + b.x), iy: r / 4, iz: part * (b.z + c.y), r: part * (c.x - a.z))
    } else {
      let r = 2 * (1 - a.x - b.y + c.z).squareRoot(), part = 1 / r
      self.init(ix: part * (a.z + c.x), iy: part * (b.z + c.y), iz: r / 4, r: part * (a.y - b.x))
    }
  }
  @inlinable public init(_ m: Matrix4x4<S>) { self.init(Matrix3x3(Matrix4x4.three(m.columns.0), Matrix4x4.three(m.columns.1), Matrix4x4.three(m.columns.2))) }

  @inlinable @inline(__always) public var real: S {
    get { vector.w }
    set { vector.w = newValue }
  }
  @inlinable @inline(__always) public var imag: SIMD3<S> {
    get { SIMD3(vector.x, vector.y, vector.z) }
    set { vector = SIMD4(newValue, vector.w) }
  }
  @inlinable public var angle: S { 2 * S.arc(simd_length(imag), real) }
  @inlinable public var axis: SIMD3<S> { simd_normalize(imag) }
  @inlinable @inline(__always) public var length: S { simd_length(vector) }
  @inlinable @inline(__always) public var normalized: Self { Self(vector: simd_normalize(vector)) }
  @inlinable @inline(__always) public var conjugate: Self { Self(vector: vector * SIMD4(-1, -1, -1, 1)) }
  @inlinable @inline(__always) public var inverse: Self { Self(vector: conjugate.vector * (1 / simd_length_squared(vector))) }
  /// `v` turned by a quaternion of length one.
  @inlinable @inline(__always) public func act(_ v: SIMD3<S>) -> SIMD3<S> { S.act(vector, v) }

  /// First `b`, then `a`.
  @inlinable @inline(__always) public static func * (a: Self, b: Self) -> Self { Self(vector: S.product(a.vector, b.vector)) }
  @inlinable @inline(__always) public static func * (a: Self, s: S) -> Self { Self(vector: a.vector * s) }
  @inlinable @inline(__always) public static func * (s: S, a: Self) -> Self { a * s }
  @inlinable @inline(__always) public static func / (a: Self, b: Self) -> Self { a * b.inverse }
  @inlinable @inline(__always) public static func / (a: Self, s: S) -> Self { Self(vector: a.vector / s) }
  @inlinable @inline(__always) public static func + (a: Self, b: Self) -> Self { Self(vector: a.vector + b.vector) }
  @inlinable @inline(__always) public static func - (a: Self, b: Self) -> Self { Self(vector: a.vector - b.vector) }
  @inlinable @inline(__always) public static prefix func - (a: Self) -> Self { Self(vector: -a.vector) }
  @inlinable @inline(__always) public static func *= (a: inout Self, b: Self) { a = a * b }
  @inlinable @inline(__always) public static func *= (a: inout Self, s: S) { a = a * s }
  @inlinable @inline(__always) public static func += (a: inout Self, b: Self) { a = a + b }
  @inlinable @inline(__always) public static func -= (a: inout Self, b: Self) { a = a - b }
  public var description: String { "quaternion(real: \(real), imag: \(imag))" }
}
public typealias simd_quatf = Quaternion<Float>
public typealias simd_quatd = Quaternion<Double>

@inlinable @inline(__always) public func simd_mul<S>(_ a: Quaternion<S>, _ b: Quaternion<S>) -> Quaternion<S> { a * b }
@inlinable @inline(__always) public func simd_act<S>(_ q: Quaternion<S>, _ v: SIMD3<S>) -> SIMD3<S> { q.act(v) }
@inlinable @inline(__always) public func simd_dot<S>(_ a: Quaternion<S>, _ b: Quaternion<S>) -> S { simd_dot(a.vector, b.vector) }
@inlinable @inline(__always) public func dot<S>(_ a: Quaternion<S>, _ b: Quaternion<S>) -> S { simd_dot(a, b) }
@inlinable @inline(__always) public func simd_length<S>(_ q: Quaternion<S>) -> S { q.length }
@inlinable @inline(__always) public func simd_normalize<S>(_ q: Quaternion<S>) -> Quaternion<S> { q.normalized }
@inlinable @inline(__always) public func simd_conjugate<S>(_ q: Quaternion<S>) -> Quaternion<S> { q.conjugate }
@inlinable @inline(__always) public func simd_inverse<S>(_ q: Quaternion<S>) -> Quaternion<S> { q.inverse }

/// From `a` to `b` at an even pace, the short way round.
@inlinable public func simd_slerp<S>(_ a: Quaternion<S>, _ b: Quaternion<S>, _ t: S) -> Quaternion<S> { along(a, simd_dot(a, b) >= 0 ? b : -b, t) }
/// The long way round.
@inlinable public func simd_slerp_longest<S>(_ a: Quaternion<S>, _ b: Quaternion<S>, _ t: S) -> Quaternion<S> { along(a, simd_dot(a, b) >= 0 ? -b : b, t) }
@inlinable func along<S>(_ a: Quaternion<S>, _ b: Quaternion<S>, _ t: S) -> Quaternion<S> {
  let angle = 2 * S.arc(simd_length(a.vector - b.vector), simd_length(a.vector + b.vector))
  // Both parts would have to be divided by the sine of the angle, but that goes out again when the length becomes one.
  return angle > 0 ? Quaternion(vector: a.vector * S.sine((1 - t) * angle) + b.vector * S.sine(t * angle)).normalized : a
}
