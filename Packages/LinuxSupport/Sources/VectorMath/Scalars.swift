public import CVectorMath
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `Float` and `Double`, with what differs between them: the functions of the C library, and how the products of vectors are worked out.
public protocol VectorScalar: BinaryFloatingPoint, SIMDScalar, Codable, Sendable where SIMD2Storage: Sendable, SIMD4Storage: Sendable {
  static func sine(_ angle: Self) -> Self
  static func cosine(_ angle: Self) -> Self
  static func arc(_ y: Self, _ x: Self) -> Self
  static func normalize<V: SIMD>(_ a: V) -> V where V.Scalar == Self
  static func cross(_ a: SIMD3<Self>, _ b: SIMD3<Self>) -> SIMD3<Self>
  static func act(_ q: SIMD4<Self>, _ v: SIMD3<Self>) -> SIMD3<Self>
  static func product(_ p: SIMD4<Self>, _ q: SIMD4<Self>) -> SIMD4<Self>
  static func transform(_ m: Matrix3x3<Self>, _ v: SIMD3<Self>) -> SIMD3<Self>
  static func transform(_ m: Matrix4x4<Self>, _ v: SIMD4<Self>) -> SIMD4<Self>
  static func transpose(_ m: Matrix4x4<Self>) -> Matrix4x4<Self>
  static func inverse(_ m: Matrix4x4<Self>) -> Matrix4x4<Self>
}

/// `Float` has kernels in C (CVectorMath), which say where every lane goes.
extension Float: VectorScalar {
  public static func sine(_ angle: Float) -> Float { sinf(angle) }
  public static func cosine(_ angle: Float) -> Float { cosf(angle) }
  public static func arc(_ y: Float, _ x: Float) -> Float { atan2f(y, x) }
  @inlinable @inline(__always) public static func normalize<V: SIMD>(_ a: V) -> V where V.Scalar == Float {
    // Which of them it is, is known when this is compiled into its caller.
    if let a = a as? SIMD3<Float>, let b = vm_normalize3(a) as? V { return b }
    if let a = a as? SIMD4<Float>, let b = vm_normalize4(a) as? V { return b }
    return a * (1 / (a * a).sum().squareRoot())
  }
  @inlinable @inline(__always) public static func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { vm_cross(a, b) }
  @inlinable @inline(__always) public static func act(_ q: SIMD4<Float>, _ v: SIMD3<Float>) -> SIMD3<Float> { vm_act(q, v) }
  @inlinable @inline(__always) public static func product(_ p: SIMD4<Float>, _ q: SIMD4<Float>) -> SIMD4<Float> { vm_product(p, q) }
  @inlinable @inline(__always) public static func transform(_ m: Matrix3x3<Float>, _ v: SIMD3<Float>) -> SIMD3<Float> {
    vm_transform3(m.columns.0, m.columns.1, m.columns.2, v)
  }
  @inlinable @inline(__always) public static func transform(_ m: Matrix4x4<Float>, _ v: SIMD4<Float>) -> SIMD4<Float> {
    vm_transform4(m.columns.0, m.columns.1, m.columns.2, m.columns.3, v)
  }
  @inlinable @inline(__always) public static func transpose(_ m: Matrix4x4<Float>) -> Matrix4x4<Float> {
    let r = vm_transpose(m.columns.0, m.columns.1, m.columns.2, m.columns.3)
    return Matrix4x4(r.a, r.b, r.c, r.d)
  }
  @inlinable @inline(__always) public static func inverse(_ m: Matrix4x4<Float>) -> Matrix4x4<Float> {
    let r = vm_inverse(m.columns.0, m.columns.1, m.columns.2, m.columns.3)
    return Matrix4x4(r.a, r.b, r.c, r.d)
  }
}

/// `Double` has none: Swift on Linux does not take C's `double4`, and without AVX a register holds two of its numbers, so there is little to put in order.
extension Double: VectorScalar {
  public static func sine(_ angle: Double) -> Double { sin(angle) }
  public static func cosine(_ angle: Double) -> Double { cos(angle) }
  public static func arc(_ y: Double, _ x: Double) -> Double { atan2(y, x) }
}
extension VectorScalar {
  @inlinable @inline(__always) public static func normalize<V: SIMD>(_ a: V) -> V where V.Scalar == Self { a * (1 / (a * a).sum().squareRoot()) }
  @inlinable @inline(__always) public static func cross(_ a: SIMD3<Self>, _ b: SIMD3<Self>) -> SIMD3<Self> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
  }
  @inlinable @inline(__always) public static func act(_ q: SIMD4<Self>, _ v: SIMD3<Self>) -> SIMD3<Self> {
    let axis = SIMD3(q.x, q.y, q.z), half = cross(axis, v), t = half + half
    return v + t * q.w + cross(axis, t)
  }
  @inlinable @inline(__always) public static func product(_ p: SIMD4<Self>, _ q: SIMD4<Self>) -> SIMD4<Self> {
    (q * p.w + SIMD4(q.w, -q.z, q.y, -q.x) * p.x) + (SIMD4(q.z, q.w, -q.x, -q.y) * p.y + SIMD4(-q.y, q.x, q.w, -q.z) * p.z)
  }
  @inlinable @inline(__always) public static func transform(_ m: Matrix3x3<Self>, _ v: SIMD3<Self>) -> SIMD3<Self> {
    m.columns.0 * v.x + m.columns.1 * v.y + m.columns.2 * v.z
  }
  @inlinable @inline(__always) public static func transform(_ m: Matrix4x4<Self>, _ v: SIMD4<Self>) -> SIMD4<Self> {
    (m.columns.0 * v.x + m.columns.1 * v.y) + (m.columns.2 * v.z + m.columns.3 * v.w)
  }
  @inlinable @inline(__always) public static func transpose(_ m: Matrix4x4<Self>) -> Matrix4x4<Self> {
    let (a, b, c, d) = m.columns
    return Matrix4x4(SIMD4(a.x, b.x, c.x, d.x), SIMD4(a.y, b.y, c.y, d.y), SIMD4(a.z, b.z, c.z, d.z), SIMD4(a.w, b.w, c.w, d.w))
  }
  /// Of two cross products and two differences of the columns (E. Lengyel, Foundations of Game Engine Development 1, 1.7.5), not sixteen determinants.
  @inlinable @inline(__always) public static func inverse(_ m: Matrix4x4<Self>) -> Matrix4x4<Self> {
    func three(_ v: SIMD4<Self>) -> SIMD3<Self> { SIMD3(v.x, v.y, v.z) }
    let (a, b, c, d) = (three(m.columns.0), three(m.columns.1), three(m.columns.2), three(m.columns.3))
    let (x, y, z, w) = (m.columns.0.w, m.columns.1.w, m.columns.2.w, m.columns.3.w)
    let s = cross(a, b), t = cross(c, d), u = a * y - b * x, v = c * w - d * z, part = 1 / ((s * v).sum() + (t * u).sum())
    // These are its rows.
    return transpose(Matrix4x4(
      SIMD4(cross(b, v) + t * y, -(b * t).sum()) * part, SIMD4(cross(v, a) - t * x, (a * t).sum()) * part,
      SIMD4(cross(d, u) + s * w, -(d * s).sum()) * part, SIMD4(cross(u, c) - s * z, (c * s).sum()) * part))
  }
}
