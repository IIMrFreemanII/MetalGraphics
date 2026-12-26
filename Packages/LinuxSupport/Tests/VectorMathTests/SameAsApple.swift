#if canImport(Darwin)
import Testing
import VectorMath
import simd

/// Every function beside Apple's of the same name.
struct SameAsApple {
  typealias Mine = VectorMath.simd_float4x4
  var random = Numbers()

  @Test mutating func functionsOfVectors() {
    for _ in 0..<300 {
      let a: SIMD3<Float> = random.three(), b: SIMD3<Float> = random.three(), t: SIMD3<Float> = random.three(), n = simd.simd_normalize(b)
      #expect(near(VectorMath.simd_dot(a, b), simd.simd_dot(a, b), 1e-6) && near(VectorMath.simd_cross(a, b), simd.simd_cross(a, b), 1e-6))
      #expect(near(VectorMath.simd_length(a), simd.simd_length(a), 1e-6) && near(VectorMath.simd_length_squared(a), simd.simd_length_squared(a), 1e-6))
      #expect(near(VectorMath.simd_distance(a, b), simd.simd_distance(a, b), 1e-6) && near(VectorMath.simd_distance_squared(a, b), simd.simd_distance_squared(a, b), 1e-6))
      #expect(near(VectorMath.simd_normalize(a), simd.simd_normalize(a), 1e-6) && near(VectorMath.simd_project(a, b), simd.simd_project(a, b), 1e-5))
      #expect(near(VectorMath.simd_reflect(a, n), simd.simd_reflect(a, n), 1e-5))
      #expect(near(VectorMath.simd_refract(simd.simd_normalize(a), n, 0.7), simd.simd_refract(simd.simd_normalize(a), n, 0.7), 1e-5))
      #expect(VectorMath.simd_min(a, b) == simd.simd_min(a, b) && VectorMath.simd_max(a, b) == simd.simd_max(a, b) && VectorMath.simd_abs(a) == simd.simd_abs(a))
      #expect(VectorMath.simd_sign(a) == simd.simd_sign(a) && VectorMath.simd_fract(a) == simd.simd_fract(a) && VectorMath.simd_step(a, b) == simd.simd_step(a, b))
      #expect(near(VectorMath.simd_mix(a, b, t), simd.simd_mix(a, b, t), 1e-5) && near(VectorMath.simd_smoothstep(a, b, t), simd.simd_smoothstep(a, b, t), 1e-4))
      #expect(VectorMath.simd_clamp(t, -n, n) == simd.simd_clamp(t, -n, n) || n.min() < 0, "with low over high Apple says nothing")
      #expect(VectorMath.simd_reduce_max(a) == simd.simd_reduce_max(a) && VectorMath.simd_reduce_min(a) == simd.simd_reduce_min(a))
      #expect(near(VectorMath.smoothstep(a, edge0: b, edge1: t), simd.smoothstep(a, edge0: b, edge1: t), 1e-4) && near(VectorMath.mix(a, b, t: 0.3), simd.mix(a, b, t: 0.3), 1e-5))
      #expect(VectorMath.step(a, edge: b) == simd.step(a, edge: b) && near(VectorMath.reflect(a, n: n), simd.reflect(a, n: n), 1e-5))
      let flat = SIMD2(a.x, a.y), other = SIMD2(b.x, b.y)
      #expect(near(VectorMath.cross(flat, other), simd.cross(flat, other), 1e-6) && VectorMath.reduce_max(a) == simd.reduce_max(a) && VectorMath.reduce_min(a) == simd.reduce_min(a))
      let mask = SIMD3<Int32>(truncatingIfNeeded: SIMD3<Int>(random.next().hashValue, random.next().hashValue, random.next().hashValue))
      #expect(VectorMath.simd_select(a, b, mask) == simd.simd_select(a, b, mask))
    }
  }

  @Test mutating func matrices() {
    for _ in 0..<300 {
      let a: [SIMD4<Float>] = [random.four(), random.four(), random.four(), random.four()], b: [SIMD4<Float>] = [random.four(), random.four(), random.four(), random.four()]
      let (m, k) = (Mine(a), Mine(b)), (am, ak) = (simd.simd_float4x4(a), simd.simd_float4x4(b)), v: SIMD4<Float> = random.four()
      func same(_ x: Mine, _ y: simd.simd_float4x4, _ away: Float = 1e-5) -> Bool { (0..<4).allSatisfy { near(x[$0], y[$0], away) } }
      #expect(same(m * k, am * ak) && same(m + k, am + ak) && same(m - k, am - ak) && same(m * 1.5, 1.5 * am) && same(m.transpose, am.transpose))
      #expect(near(m * v, am * v, 1e-5) && near(v * m, v * am, 1e-5) && near(m.determinant, am.determinant, 1e-4))
      if am.determinant.magnitude > 0.5 { #expect(same(m.inverse, am.inverse, 1e-3)) }
      let c: [SIMD3<Double>] = [random.three(), random.three(), random.three()], w: SIMD3<Double> = random.three()
      let (n, an) = (VectorMath.simd_double3x3(c), simd.simd_double3x3(c))
      #expect(near(n * w, an * w, 1e-12) && near(w * n, w * an, 1e-12) && near(n.determinant, an.determinant, 1e-12))
      #expect((0..<3).allSatisfy { near((n * n)[$0], (an * an)[$0], 1e-12) && (an.determinant.magnitude < 0.1 || near(n.inverse[$0], an.inverse[$0], 1e-10)) })
      let d: [SIMD2<Float>] = [random.two(), random.two()], (o, ao) = (VectorMath.simd_float2x2(d), simd.simd_float2x2(d))
      #expect((0..<2).allSatisfy { near((o * o)[$0], (ao * ao)[$0], 1e-5) && (ao.determinant.magnitude < 0.1 || near(o.inverse[$0], ao.inverse[$0], 1e-4)) })
    }
  }

  @Test mutating func quaternions() {
    for _ in 0..<300 {
      let angle: Float = random.one(), axis = simd.simd_normalize(random.three() as SIMD3<Float>), v: SIMD3<Float> = random.three(), to = simd.simd_normalize(random.three() as SIMD3<Float>)
      let (q, aq) = (VectorMath.simd_quatf(angle: angle, axis: axis), simd.simd_quatf(angle: angle, axis: axis))
      let (p, ap) = (VectorMath.simd_quatf(from: axis, to: to), simd.simd_quatf(from: axis, to: to))
      #expect(near(q.vector, aq.vector, 1e-6) && near(p.vector, ap.vector, 1e-4) && near((q * p).vector, (aq * ap).vector, 1e-4) && near((q / p).vector, (aq / ap).vector, 1e-4))
      #expect(near(q.act(v), aq.act(v), 1e-5) && near(q.angle, aq.angle, 1e-5) && near(q.inverse.vector, aq.inverse.vector, 1e-6) && near(q.conjugate.vector, aq.conjugate.vector, 0))
      #expect((0..<3).allSatisfy { near(VectorMath.simd_float3x3(q)[$0], simd.simd_float3x3(aq)[$0], 1e-5) } && (0..<4).allSatisfy { near(Mine(q)[$0], simd.simd_float4x4(aq)[$0], 1e-5) })
      #expect(near(VectorMath.simd_quatf(VectorMath.simd_float3x3(q)).vector, simd.simd_quatf(simd.simd_float3x3(aq)).vector, 1e-4))
      for t in [0, 0.2, 0.9, 1] as [Float] {
        #expect(near(VectorMath.simd_slerp(q, p, t).vector, simd.simd_slerp(aq, ap, t).vector, 1e-4))
        #expect(near(VectorMath.simd_slerp_longest(q, p, t).vector, simd.simd_slerp_longest(aq, ap, t).vector, 1e-2))
      }
    }
    for a in [[1, 0, 0], [0, 1, 0], [0, 0, 1], [0.6, 0, 0.8]] as [SIMD3<Float>] {
      #expect(near(VectorMath.simd_quatf(from: a, to: -a).act(a), -a, 1e-6) && near(simd.simd_quatf(from: a, to: -a).act(a), -a, 1e-6))
    }
  }
}
#endif
