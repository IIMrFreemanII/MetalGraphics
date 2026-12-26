import Testing
#if canImport(Darwin)
import VectorMath
#else
import simd
#endif

/// What has to hold on every machine. Where Apple's own `simd` is, SameAsApple.swift compares with it.
struct VectorMathTests {
  var random = Numbers()

  @Test mutating func aMatrixTimesItsInverseIsOne() {
    for _ in 0..<200 {
      let a = simd_float2x2(random.two(), random.two()), b = simd_double3x3(random.three(), random.three(), random.three())
      let c = simd_float4x4(random.four(), random.four(), random.four(), random.four())
      if abs(a.determinant) > 0.1 { #expect(near(a * a.inverse, matrix_identity_float2x2, 1e-4)) }
      if abs(b.determinant) > 0.1 { #expect(near(b * b.inverse, matrix_identity_double3x3, 1e-11)) }
      if abs(c.determinant) > 0.1 { #expect(near(c.inverse * c, matrix_identity_float4x4, 1e-3)) }
      #expect(c.transpose.transpose == c && near(c.transpose * random.kept, random.kept * c, 1e-5))
    }
  }

  @Test mutating func aTurnIsTheSameByQuaternionAndByMatrix() {
    for _ in 0..<200 {
      let axis = simd_normalize(random.three() as SIMD3<Float>), angle = random.one() as Float, q = simd_quatf(angle: angle, axis: axis), v = random.three() as SIMD3<Float>
      #expect(near(q.act(v), simd_float3x3(q) * v, 1e-5))
      #expect(near(simd_float4x4(q) * SIMD4(v, 1), SIMD4(q.act(v), 1), 1e-5))
      #expect(near((q * q.inverse).vector, [0, 0, 0, 1], 1e-6))
      let other = simd_quatf(angle: random.one(), axis: simd_normalize(random.three()))
      #expect(near((q * other).act(v), q.act(other.act(v)), 1e-5))
      let back = simd_quatf(simd_float3x3(q))
      #expect(near(simd_dot(back, q).magnitude, 1, 1e-5), "the same turn, with either sign")
    }
  }

  @Test mutating func aTurnFromOneDirectionToAnotherGetsThere() {
    for _ in 0..<200 {
      let a = simd_normalize(random.three() as SIMD3<Double>), b = simd_normalize(random.three() as SIMD3<Double>)
      #expect(near(simd_quatd(from: a, to: b).act(a), b, 1e-12))
      #expect(near(simd_quatd(from: a, to: -a).act(a), -a, 1e-12), "opposite")
      #expect(near(simd_quatd(from: a, to: a).vector, [0, 0, 0, 1], 1e-12))
    }
    let half = simd_slerp(simd_quatf(angle: 0, axis: [0, 1, 0]), simd_quatf(angle: 1, axis: [0, 1, 0]), 0.25)
    #expect(near(half.angle, 0.25, 1e-6) && near(half.axis, [0, 1, 0], 1e-6))
  }

  @Test mutating func slerpIsExact() {
    var most: Float = 0
    for _ in 0..<2000 {
      let a = simd_quatf(vector: simd_normalize(random.four())), b = simd_quatf(vector: simd_normalize(random.four())), t: Float = random.one()
      func double(_ q: simd_quatf) -> simd_quatd { simd_quatd(vector: simd_normalize(SIMD4<Double>(q.vector))) }
      let exact = SIMD4<Float>(simd_slerp(double(a), double(b), Double(t)).vector)
      most = max(most, simd_reduce_max(simd_abs(simd_slerp(a, b, t).vector - exact)))
    }
    #expect(most < 1e-6, "away by \(most)")
    let q = simd_quatf(angle: 1, axis: [0, 1, 0])
    #expect(simd_slerp(q, q, 0.3) == q && near(simd_slerp(q, -q, 0.3).vector, q.vector, 1e-6))
  }

  @Test func edgesOfTheRange() {
    #expect(simd_abs(SIMD3<Float>(-0.0, -2, 3)).x.sign == .plus && simd_abs(SIMD3<Float>(-0.0, -2, 3)) == [0, 2, 3])
    #expect(simd_abs(SIMD3<Int32>(-1, 2, -3)) == [1, 2, 3])
    #expect(simd_fract(SIMD2<Float>(-1e-9, 1.25)) == [Float(1).nextDown, 0.25])
    #expect(simd_clamp(SIMD4<Float>(-1, 0.5, 2, 1), .zero, .one) == [0, 0.5, 1, 1] && clamp(3 as Float, min: 0, max: 2) == 2)
    #expect(simd_sign(SIMD3<Double>(-4, 0, 9)) == [-1, 0, 1] && simd_step(SIMD2<Float>(1, 1), SIMD2<Float>(1, 0.9)) == [1, 0])
    #expect(simd_select(SIMD4<Float>(1, 2, 3, 4), SIMD4<Float>(5, 6, 7, 8), SIMD4<Int32>(-1, 0, 1, .min)) == [5, 2, 3, 8])
    #expect(simd_reduce_max(SIMD3<Float>(1, 9, 3)) == 9 && simd_reduce_min(SIMD3<Float>(1, 9, 3)) == 1 && simd_reduce_add(SIMD3<Int32>(1, 9, 3)) == 13)
    #expect(simd_refract(SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), 1.5) == .zero, "all is mirrored")
    var m = simd_float3x3(rows: [[1, 2, 3], [4, 5, 6], [7, 8, 9]])
    #expect(m[0] == [1, 4, 7] && m[2, 0] == 3 && m == simd_float3x3([[1, 4, 7], [2, 5, 8], [3, 6, 9]]))
    m[1, 1] = 0
    #expect(m.columns.1 == [2, 0, 8] && simd_float3x3(2) == simd_float3x3(diagonal: [2, 2, 2]) && simd_float3x3() * m == simd_float3x3())
    // As a kernel or a shader takes them.
    #expect([MemoryLayout<simd_float2x2>.stride, MemoryLayout<simd_float3x3>.stride, MemoryLayout<simd_float4x4>.stride, MemoryLayout<simd_quatf>.stride] == [16, 48, 64, 16])
  }
}

/// The same numbers every time, from -2 to 2.
struct Numbers: RandomNumberGenerator {
  var state: UInt64 = 42
  let kept: SIMD4<Float> = [0.3, -1.2, 0.9, 1.7]
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func one<S: VectorScalar>() -> S where S.RawSignificand: FixedWidthInteger { S.random(in: -2...2, using: &self) }
  mutating func two<S: VectorScalar>() -> SIMD2<S> where S.RawSignificand: FixedWidthInteger { [one(), one()] }
  mutating func three<S: VectorScalar>() -> SIMD3<S> where S.RawSignificand: FixedWidthInteger { [one(), one(), one()] }
  mutating func four<S: VectorScalar>() -> SIMD4<S> where S.RawSignificand: FixedWidthInteger { [one(), one(), one(), one()] }
}
func near<S: VectorScalar>(_ a: S, _ b: S, _ away: S) -> Bool { (a - b).magnitude <= away * Swift.max(1, a.magnitude) }
func near<V: SIMD>(_ a: V, _ b: V, _ away: V.Scalar) -> Bool where V.Scalar: VectorScalar { a.indices.allSatisfy { near(a[$0], b[$0], away) } }
func near<M: SquareMatrix>(_ a: M, _ b: M, _ away: M.S) -> Bool { (0..<M.size).allSatisfy { near(a[$0], b[$0], away) } }
