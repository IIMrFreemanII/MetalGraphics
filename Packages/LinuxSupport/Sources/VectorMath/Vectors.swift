// The functions of Apple's `simd` on Swift's own SIMD types, under the same names and with the same results. On Linux `import simd` is this module.
// Each is compiled into the code that calls it, for the type it is called with, so nothing is left of the generics or of the call.

public typealias simd_float2 = SIMD2<Float>
public typealias simd_float3 = SIMD3<Float>
public typealias simd_float4 = SIMD4<Float>
public typealias simd_double2 = SIMD2<Double>
public typealias simd_double3 = SIMD3<Double>
public typealias simd_double4 = SIMD4<Double>
public typealias simd_int2 = SIMD2<Int32>
public typealias simd_int3 = SIMD3<Int32>
public typealias simd_int4 = SIMD4<Int32>
public typealias simd_uint2 = SIMD2<UInt32>
public typealias simd_uint3 = SIMD3<UInt32>
public typealias simd_uint4 = SIMD4<UInt32>

// MARK: Products and lengths

@inlinable @inline(__always) public func simd_dot<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { (a * b).sum() }
@inlinable @inline(__always) public func simd_cross<S: VectorScalar>(_ a: SIMD3<S>, _ b: SIMD3<S>) -> SIMD3<S> { S.cross(a, b) }
/// Of two vectors in a plane: what stands up from it.
@inlinable @inline(__always) public func simd_cross<S: VectorScalar>(_ a: SIMD2<S>, _ b: SIMD2<S>) -> SIMD3<S> { SIMD3(0, 0, a.x * b.y - a.y * b.x) }
@inlinable @inline(__always) public func simd_length_squared<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_dot(a, a) }
@inlinable @inline(__always) public func simd_length<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_dot(a, a).squareRoot() }
@inlinable @inline(__always) public func simd_distance<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_length(a - b) }
@inlinable @inline(__always) public func simd_distance_squared<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_length_squared(a - b) }
@inlinable @inline(__always) public func simd_normalize<V: SIMD>(_ a: V) -> V where V.Scalar: VectorScalar { V.Scalar.normalize(a) }
@inlinable @inline(__always) public func simd_project<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: FloatingPoint { b * (simd_dot(a, b) / simd_dot(b, b)) }
@inlinable @inline(__always) public func simd_reflect<V: SIMD>(_ a: V, _ n: V) -> V where V.Scalar: FloatingPoint { a - n * (2 * simd_dot(a, n)) }
@inlinable @inline(__always) public func simd_refract<V: SIMD>(_ a: V, _ n: V, _ eta: V.Scalar) -> V where V.Scalar: FloatingPoint {
  let d = simd_dot(a, n), k = 1 - eta * eta * (1 - d * d)
  return k >= 0 ? a * eta - n * (eta * d + k.squareRoot()) : .zero
}

@inlinable @inline(__always) public func dot<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_dot(a, b) }
@inlinable @inline(__always) public func cross<S: VectorScalar>(_ a: SIMD3<S>, _ b: SIMD3<S>) -> SIMD3<S> { simd_cross(a, b) }
@inlinable @inline(__always) public func cross<S: VectorScalar>(_ a: SIMD2<S>, _ b: SIMD2<S>) -> SIMD3<S> { simd_cross(a, b) }
@inlinable @inline(__always) public func length<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_length(a) }
@inlinable @inline(__always) public func length_squared<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_length_squared(a) }
@inlinable @inline(__always) public func distance<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_distance(a, b) }
@inlinable @inline(__always) public func distance_squared<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_distance_squared(a, b) }
@inlinable @inline(__always) public func normalize<V: SIMD>(_ a: V) -> V where V.Scalar: VectorScalar { simd_normalize(a) }
@inlinable @inline(__always) public func project<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: FloatingPoint { simd_project(a, b) }
@inlinable @inline(__always) public func reflect<V: SIMD>(_ a: V, n: V) -> V where V.Scalar: FloatingPoint { simd_reflect(a, n) }
@inlinable @inline(__always) public func refract<V: SIMD>(_ a: V, n: V, eta: V.Scalar) -> V where V.Scalar: FloatingPoint { simd_refract(a, n, eta) }

// MARK: Lane by lane. Where a number is NaN, the first of two is the result.

@inlinable @inline(__always) public func simd_min<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: Comparable { a.replacing(with: b, where: b .< a) }
@inlinable @inline(__always) public func simd_max<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: Comparable { a.replacing(with: b, where: b .> a) }
@inlinable @inline(__always) public func simd_clamp<V: SIMD>(_ a: V, _ low: V, _ high: V) -> V where V.Scalar: Comparable { simd_min(simd_max(a, low), high) }
@inlinable @inline(__always) public func simd_abs<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint {
  var result = a
  for i in a.indices { result[i] = a[i].magnitude }
  return result
}
@inlinable @inline(__always) public func simd_abs<V: SIMD>(_ a: V) -> V where V.Scalar: SignedInteger & FixedWidthInteger { a.replacing(with: .zero &- a, where: a .< .zero) }
@inlinable @inline(__always) public func simd_sign<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint {
  V.zero.replacing(with: V(repeating: 1), where: a .> .zero).replacing(with: V(repeating: -1), where: a .< .zero)
}
@inlinable @inline(__always) public func simd_fract<V: SIMD>(_ a: V) -> V where V.Scalar: BinaryFloatingPoint {
  // Just below a whole number the difference rounds up to 1, which is not a part of one.
  simd_min(a - a.rounded(.down), V(repeating: V.Scalar(1).nextDown))
}
@inlinable @inline(__always) public func simd_mix<V: SIMD>(_ a: V, _ b: V, _ t: V) -> V where V.Scalar: FloatingPoint { a + t * (b - a) }
@inlinable @inline(__always) public func simd_step<V: SIMD>(_ edge: V, _ a: V) -> V where V.Scalar: FloatingPoint { V(repeating: 1).replacing(with: .zero, where: a .< edge) }
@inlinable @inline(__always) public func simd_smoothstep<V: SIMD>(_ low: V, _ high: V, _ a: V) -> V where V.Scalar: FloatingPoint {
  let t = simd_clamp((a - low) / (high - low), .zero, V(repeating: 1))
  return t * t * (V(repeating: 3) - 2 * t)
}
/// `b` where the lane of `mask` has its highest bit, else `a`.
@inlinable @inline(__always) public func simd_select<V: SIMD>(_ a: V, _ b: V, _ mask: V.MaskStorage) -> V where V.MaskStorage.MaskStorage == V.MaskStorage {
  a.replacing(with: b, where: mask .< .zero)
}
@inlinable @inline(__always) public func simd_reduce_min<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: Comparable { a.min() }
@inlinable @inline(__always) public func simd_reduce_max<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: Comparable { a.max() }
@inlinable @inline(__always) public func simd_reduce_add<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { a.sum() }
@inlinable @inline(__always) public func simd_reduce_add<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FixedWidthInteger { a.wrappedSum() }
@inlinable @inline(__always) public func reduce_min<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: Comparable { a.min() }
@inlinable @inline(__always) public func reduce_max<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: Comparable { a.max() }
@inlinable @inline(__always) public func reduce_add<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { a.sum() }
@inlinable @inline(__always) public func reduce_add<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FixedWidthInteger { a.wrappedSum() }

@inlinable @inline(__always) public func min<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: Comparable { simd_min(a, b) }
@inlinable @inline(__always) public func max<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: Comparable { simd_max(a, b) }
@inlinable @inline(__always) public func abs<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint { simd_abs(a) }
@inlinable @inline(__always) public func abs<V: SIMD>(_ a: V) -> V where V.Scalar: SignedInteger & FixedWidthInteger { simd_abs(a) }
@inlinable @inline(__always) public func sign<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint { simd_sign(a) }
@inlinable @inline(__always) public func fract<V: SIMD>(_ a: V) -> V where V.Scalar: BinaryFloatingPoint { simd_fract(a) }
@inlinable @inline(__always) public func floor<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint { a.rounded(.down) }
@inlinable @inline(__always) public func ceil<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint { a.rounded(.up) }
@inlinable @inline(__always) public func trunc<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint { a.rounded(.towardZero) }
@inlinable @inline(__always) public func clamp<V: SIMD>(_ a: V, min: V, max: V) -> V where V.Scalar: Comparable { simd_clamp(a, min, max) }
@inlinable @inline(__always) public func clamp<V: SIMD>(_ a: V, min: V.Scalar, max: V.Scalar) -> V where V.Scalar: Comparable { simd_clamp(a, V(repeating: min), V(repeating: max)) }
@inlinable @inline(__always) public func mix<V: SIMD>(_ a: V, _ b: V, t: V) -> V where V.Scalar: FloatingPoint { simd_mix(a, b, t) }
@inlinable @inline(__always) public func mix<V: SIMD>(_ a: V, _ b: V, t: V.Scalar) -> V where V.Scalar: FloatingPoint { a + t * (b - a) }
@inlinable @inline(__always) public func step<V: SIMD>(_ a: V, edge: V) -> V where V.Scalar: FloatingPoint { simd_step(edge, a) }
@inlinable @inline(__always) public func smoothstep<V: SIMD>(_ a: V, edge0: V, edge1: V) -> V where V.Scalar: FloatingPoint { simd_smoothstep(edge0, edge1, a) }

// MARK: Of one number

@inlinable @inline(__always) public func simd_min<S: VectorScalar>(_ a: S, _ b: S) -> S { b < a ? b : a }
@inlinable @inline(__always) public func simd_max<S: VectorScalar>(_ a: S, _ b: S) -> S { b > a ? b : a }
@inlinable @inline(__always) public func simd_clamp<S: VectorScalar>(_ a: S, _ low: S, _ high: S) -> S { simd_min(simd_max(a, low), high) }
@inlinable @inline(__always) public func simd_mix<S: VectorScalar>(_ a: S, _ b: S, _ t: S) -> S { a + t * (b - a) }
@inlinable @inline(__always) public func simd_sign<S: VectorScalar>(_ a: S) -> S { a > 0 ? 1 : a < 0 ? -1 : 0 }
@inlinable @inline(__always) public func simd_fract<S: VectorScalar>(_ a: S) -> S { simd_min(a - a.rounded(.down), S(1).nextDown) }
@inlinable @inline(__always) public func simd_step<S: VectorScalar>(_ edge: S, _ a: S) -> S { a < edge ? 0 : 1 }
@inlinable @inline(__always) public func simd_smoothstep<S: VectorScalar>(_ low: S, _ high: S, _ a: S) -> S {
  let t = simd_clamp((a - low) / (high - low), 0, 1)
  return t * t * (3 - 2 * t)
}
@inlinable @inline(__always) public func sign<S: VectorScalar>(_ a: S) -> S { simd_sign(a) }
@inlinable @inline(__always) public func fract<S: VectorScalar>(_ a: S) -> S { simd_fract(a) }
@inlinable @inline(__always) public func clamp<S: VectorScalar>(_ a: S, min: S, max: S) -> S { simd_clamp(a, min, max) }
@inlinable @inline(__always) public func mix<S: VectorScalar>(_ a: S, _ b: S, t: S) -> S { simd_mix(a, b, t) }
@inlinable @inline(__always) public func step<S: VectorScalar>(_ a: S, edge: S) -> S { simd_step(edge, a) }
@inlinable @inline(__always) public func smoothstep<S: VectorScalar>(_ a: S, edge0: S, edge1: S) -> S { simd_smoothstep(edge0, edge1, a) }
