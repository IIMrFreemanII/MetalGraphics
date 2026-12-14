import simd

/// Two tendon attachments and an eight-point transverse ring. The tendon
/// axis is local Y. Each pair of neighboring ring points and the ends forms
/// one signed tetrahedron. The free vertices have inertia and a radial spring.
struct MuscleVolume: Sendable {
  static let ring: [V3] = (0..<8).map { i in
    let a = Float(i) * (.pi / 4)
    return V3(cos(a), 0, sin(a))
  }
  private var points = ring
  private var previous = ring
  private(set) var volumeError: Float = 0
  private(set) var expansion: Float = 0
  mutating func step(lengthRatio: Float, activation: Float, velocity: Float) {
    // Tendon excursion changes the belly length. Work in rest-radius units.
    let span = max(0.55, min(1.3, lengthRatio)) * (1 - 0.22 * activation)
    let start = V3(0, -span, 0)
    let axis = V3(0, 2 * span, 0)
    let target: Float = -sqrt(2)
    for i in points.indices {
      let old = points[i]
      let spring = (Self.ring[i] - old) * (0.035 + 0.04 * activation)
      let shear = V3(0, Self.ring[i].x * velocity * 0.0007, 0)
      points[i] += (old - previous[i]) * 0.83 + spring + shear
      previous[i] = old
    }
    for iteration in 0..<6 {
      for k in points.indices {
        let i = iteration % 2 == 0 ? k : 7 - k
        let j = (i + 1) % 8
        let a = points[i] - start
        let b = points[j] - start
        let da = cross(b, axis)
        let db = cross(axis, a)
        let residual = dot(axis, cross(a, b)) - target
        let move = -residual / (length_squared(da) + length_squared(db) + 0.0001)
        points[i] += da * move
        points[j] += db * move
      }
    }
    var volume: Float = 0
    var radius: Float = 0
    for i in points.indices {
      let v = points[i]
      volume += dot(axis, cross(v - start, points[(i + 1) % 8] - start))
      radius += length(SIMD2(v.x, v.z))
    }
    volumeError = abs(volume / (8 * target) - 1)
    expansion = radius / 8 - 1
  }
}
