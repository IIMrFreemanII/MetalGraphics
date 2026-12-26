import simd

// What is left to chance. Groom.metal has the same: the same numbers give the same hair on both.

/// Mixes up the bits of a number.
@inline(__always) func scramble(_ x: UInt32) -> UInt32 {
  var x = x
  x ^= x >> 16; x &*= 0x7feb_352d
  x ^= x >> 15; x &*= 0x846c_a68b
  return x ^ x >> 16
}
@inline(__always) func scramble(_ x: UInt32, _ seed: UInt32) -> UInt32 { scramble(x &* 0x9e37_79b9 &+ scramble(seed &+ 0x51ed)) }
/// 0..<1.
@inline(__always) func share(_ bits: UInt32) -> Float { Float(bits >> 8) * (1 / 16_777_216) }
/// Each −1...1.
@inline(__always) func three(_ bits: UInt32) -> SIMD3<Float> {
  let b = scramble(bits &+ 1), c = scramble(bits &+ 2)
  return 2 * SIMD3(share(bits), share(b), share(c)) - 1
}
/// Goes softly from one number left to chance to the next, one for each whole `x`.
@inline(__always) func wander(_ key: UInt32, _ x: Float) -> SIMD3<Float> {
  let whole = x.rounded(.down), f = x - whole, i = UInt32(bitPattern: Int32(whole))
  let a = three(scramble(i, key)), b = three(scramble(i &+ 1, key))
  return a + f * f * (3 - 2 * f) * (b - a)
}
/// 0...1, smooth in space, with a bump for about each whole step.
func cloud(_ p: SIMD3<Float>, _ seed: UInt32) -> Float {
  let low = p.rounded(.down), f = p - low, u = f * f * (3 - 2 * f)
  let i = SIMD3<UInt32>(truncatingIfNeeded: SIMD3<Int32>(low))
  func at(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> Float { share(scramble(i.x &+ x, scramble(i.y &+ y, scramble(i.z &+ z, seed)))) }
  func row(_ y: UInt32, _ z: UInt32) -> Float { simd_mix(at(0, y, z), at(1, y, z), u.x) }
  return simd_mix(simd_mix(row(0, 0), row(1, 0), u.y), simd_mix(row(0, 1), row(1, 1), u.y), u.z)
}
