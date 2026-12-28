import Dispatch
import Foundation
import simd

/// The sky of a clear or a hazy day, by how high the sun is. It is worked out from the air itself: light that its molecules and its haze scatter once, light that goes about in it more often,
/// what ozone takes away, and the ground below. So the light of the sun, the colour of the sky and the haze at the horizon belong together at every hour.
///
/// The way: single scattering along each line of sight, and all later scattering as if it went to all sides alike (Hillaire, A Scalable and Production Ready Sky and Atmosphere Rendering
/// Technique, 2020), for sixteen wavelengths. The spectra of the sun and of ozone are those of Bruneton's Precomputed Atmospheric Scattering (2017), the colours that eyes see after Wyman, Sloan and
/// Shirley (2013).
public struct DaySky: Codable, Equatable, Sendable {
  /// How high the sun is and where, in degrees: up from the level, and around the scene as a camera's yaw is, 0 in front of it and 90 to the right.
  public var height: Float, heading: Float
  /// How hazy the air is: 1 is the clearest there can be, 2.5 a usual day, 10 so hazy that the sun is faint. It is as many times as much as clean air takes of the light from straight above.
  public var haze: Float

  public static let heights: ClosedRange<Float> = 0...90, hazes: ClosedRange<Float> = 1...10

  public init(height: Float = 40, heading: Float = 35, haze: Float = 2.5) { (self.height, self.heading, self.haze) = (height, heading, haze) }

  public var isValid: Bool { Self.heights.contains(height) && heading.isFinite && Self.hazes.contains(haze) }
  /// Towards the sun.
  public var direction: SIMD3<Float> {
    let up = height * .pi / 180, around = heading * .pi / 180
    return [sin(around) * cos(up), sin(up), cos(around) * cos(up)]
  }
  /// The sun's light on what faces it, linear. Above the air it is `noon`.
  public var sunlight: SIMD3<Float> {
    let air = Air(haze: haze)
    return air.color(air.sun * air.passes(air.thickness(0, sin(height * .pi / 180))))
  }
  /// How bright the sun is above the air: so that a scene at noon is well exposed as it is.
  public static let noon: Float = 6

  /// The light of the sky from each side, without the sun itself: four half floats a point, in rows from straight up to straight down, twice as many to a row as there are rows.
  public func points(rows: Int) -> [SIMD4<Float16>] {
    let table = Table(Air(haze: haze), sun: sin(height * .pi / 180)), sun = direction, width = 2 * rows
    let across = (0..<width).map { i in let a = 2 * Float.pi * ((Float(i) + 0.5) / Float(width) - 0.5); return SIMD2(cos(a), sin(a)) }
    return [SIMD4<Float16>](unsafeUninitializedCapacity: width * rows) { points, count in
      nonisolated(unsafe) let points = points.baseAddress!
      DispatchQueue.concurrentPerform(iterations: rows) { j in
        let down = Float.pi * (Float(j) + 0.5) / Float(rows), level = sin(down), up = cos(down)
        let row = table.row(up)
        for i in 0..<width {
          let light = row.light(towards: [level * across[i].x, up, level * across[i].y], sun: sun)
          (points + j * width + i).initialize(to: SIMD4<Float16>(SIMD4(simd_clamp(light, .zero, .init(repeating: 65504)), 1)))
        }
      }
      count = width * rows
    }
  }

  /// One number for each wavelength.
  typealias Waves = SIMD16<Float>

  /// What the air is made of. Heights and ways are in kilometres.
  struct Air: Sendable {
    static let ground: Float = 6360, top: Float = 6420
    /// How much a kilometre of it takes away at the ground: what molecules scatter, what haze scatters and swallows, and what ozone swallows where there is most of it.
    let molecules, haze, soaked, ozone: Waves
    /// The sun above it, and what each wavelength adds to a colour.
    let sun, red, green, blue: Waves

    init(haze much: Float) {
      var molecules = Waves(), haze = Waves(), ozone = Waves(), sun = Waves(), x = Waves(), y = Waves(), z = Waves()
      for i in 0..<16 {
        let wave = 390 + 21 * Float(i), micro = wave / 1000
        molecules[i] = 1.24062e-3 / (micro * micro * micro * micro)
        // A look straight up through clean air loses 0.0973 of a green ray. Haze does it alike with all colours, a little more with blue.
        haze[i] = 0.0973 * (much - 1) / 1.2 * pow(micro / 0.55, -1.3)
        let place = (wave - 365) / 10, low = Int(place), part = place - Float(low)
        sun[i] = Self.sunSpectrum[low] * (1 - part) + Self.sunSpectrum[low + 1] * part
        // 300 Dobson units.
        ozone[i] = (Self.ozoneSpectrum[low] * (1 - part) + Self.ozoneSpectrum[low + 1] * part) * 1e-25 * 5.3737e21
        func lobe(_ height: Float, _ middle: Float, _ below: Float, _ above: Float) -> Float { let t = (wave - middle) / (wave < middle ? below : above); return height * exp(-0.5 * t * t) }
        x[i] = lobe(1.056, 599.8, 37.9, 31.0) + lobe(0.362, 442.0, 16.0, 26.7) + lobe(-0.065, 501.1, 20.4, 26.2)
        y[i] = lobe(0.821, 568.8, 46.9, 40.5) + lobe(0.286, 530.9, 16.3, 31.1)
        z[i] = lobe(1.217, 437.0, 11.8, 36.0) + lobe(0.681, 459.0, 26.0, 13.8)
      }
      let bright = DaySky.noon / (sun * y).sum()
      (self.molecules, self.ozone, self.sun) = (molecules, ozone, sun)
      // Seven of a hundred rays that meet haze are swallowed.
      (self.haze, soaked) = (haze * 0.93, haze)
      // White is daylight of 5500 K, as cameras have it outside.
      red = (x * 3.1741389 - y * 1.5828433 - z * 0.4930466) * bright
      green = (y * 1.8979028 - x * 0.9739259 + z * 0.0368860) * bright
      blue = (x * 0.0649492 - y * 0.2180927 + z * 1.2545263) * bright
    }
    func color(_ light: Waves) -> SIMD3<Float> { simd_max([(light * red).sum(), (light * green).sum(), (light * blue).sum()], .zero) }

    /// How much there is of the three at a height, as a part of the most.
    static func parts(_ height: Float) -> SIMD3<Float> { [exp(-height / 8), exp(-height / 1.2), max(1 - abs(height - 25) / 15, 0)] }
    /// How far a ray goes that starts at `radius` from the middle of the earth and rises by `rise` of its way: to the ground, or out of the air.
    static func reach(_ radius: Float, _ rise: Float) -> (far: Float, falls: Bool) {
      // Written so that the small difference of the two squares keeps its digits.
      let beside = radius * radius * (rise * rise - 1), low = beside + ground * ground
      if rise < 0, low >= 0 { return (max(-radius * rise - low.squareRoot(), 0), true) }
      return (-radius * rise + max(beside + top * top, 0).squareRoot(), false)
    }
    /// How much of the three a ray goes through until it is out of the air. One that meets the ground gets through nothing.
    func thickness(_ height: Float, _ rise: Float) -> SIMD3<Float> {
      let radius = Self.ground + height, (far, falls) = Self.reach(radius, rise)
      if falls { return .init(repeating: 1e9) }
      var sum = SIMD3<Float>.zero, from: Float = 0
      // Most of it is near the ground, so the steps grow.
      for i in 1...32 {
        let t = Float(i) / 32, to = far * t * t, middle = (from + to) / 2
        sum += Self.parts(Self.height(radius, rise, middle)) * (to - from)
        from = to
      }
      return sum
    }
    static func height(_ radius: Float, _ rise: Float, _ way: Float) -> Float { max((radius * radius + way * way + 2 * radius * rise * way).squareRoot() - ground, 0) }
    func passes(_ thickness: SIMD3<Float>) -> Waves {
      // exp(-x) is exp(x / 256) the other way up, and that eight times multiplied with itself: all sixteen at once, which builds without optimization need.
      let x = (molecules * thickness.x + soaked * thickness.y + ozone * thickness.z) * (1 / 256)
      let third = (x * (1 / 4) + 1) * x * (1 / 3) + 1
      var left = 1 / ((third * x * 0.5 + 1) * x + 1)
      left *= left; left *= left; left *= left; left *= left
      left *= left; left *= left; left *= left; left *= left
      return left
    }

    /// From 360 nanometres on, every 10 the mean of the next 10. In W/m² for each nanometre.
    static let sunSpectrum: [Float] = [
      1.11776, 1.14259, 1.01249, 1.14716, 1.72765, 1.73054, 1.6887, 1.61253, 1.91198, 2.03474, 2.02042, 2.02212, 1.93377, 1.95809, 1.91686, 1.8298, 1.8685, 1.8931, 1.85149, 1.8504, 1.8341,
      1.8345, 1.8147, 1.78158, 1.7533, 1.6965, 1.68194, 1.64654, 1.6048, 1.52143, 1.55622, 1.5113, 1.474, 1.4482, 1.41018, 1.36775, 1.34188,
    ]
    /// The same steps, in 1e-25 m² a molecule.
    static let ozoneSpectrum: [Float] = [
      0.0118, 0.002182, 0.002818, 0.006636, 0.01527, 0.02763, 0.0552, 0.08451, 0.1582, 0.2316, 0.3669, 0.4924, 0.7752, 0.9016, 1.48, 1.602, 2.139, 2.755, 3.091, 3.5, 4.266, 4.672, 4.398, 4.701,
      5.019, 4.305, 3.74, 3.215, 2.662, 2.238, 1.852, 1.473, 1.209, 0.9423, 0.7455, 0.6566, 0.5105,
    ]
  }

  /// Numbers between which others lie evenly, in each of two directions.
  struct Grid<Value: Sendable>: Sendable {
    let across, down: Int, values: [Value]
    init(_ across: Int, _ down: Int, _ make: @Sendable (Float, Float) -> Value) {
      (self.across, self.down) = (across, down)
      values = [Value](unsafeUninitializedCapacity: across * down) { all, count in
        nonisolated(unsafe) let all = all.baseAddress!
        DispatchQueue.concurrentPerform(iterations: down) { j in
          for i in 0..<across { (all + j * across + i).initialize(to: make(Float(i) / Float(across - 1), Float(j) / Float(down - 1))) }
        }
        count = across * down
      }
    }
    func near(_ x: Float, _ y: Float, _ mix: (Value, Value, Float) -> Value) -> Value {
      let x = min(max(x, 0), 1) * Float(across - 1), y = min(max(y, 0), 1) * Float(down - 1), i = min(Int(x), across - 2), j = min(Int(y), down - 2), n = j * across + i
      return mix(mix(values[n], values[n + 1], x - Float(i)), mix(values[n + across], values[n + across + 1], x - Float(i)), y - Float(j))
    }
  }

  /// The light of the whole sky for one height of the sun. What makes it bright around the sun is left out, as that needs finer steps.
  struct Table: Sendable {
    /// Light that molecules scattered once, haze once, and both more often.
    struct Light: Sendable { var molecules, haze, often: SIMD3<Float> }
    let lights: Grid<Light>, ground: SIMD3<Float>
    /// How much of the light the ground gives back.
    static let gives: Float = 0.2

    init(_ air: Air, sun: Float) {
      // The way out of the air towards the sun, for rays that still get there.
      let ways = Grid<SIMD3<Float>>(96, 24) { x, y in
        let height = 60 * y * y, level = -((height * (2 * Air.ground + height)).squareRoot() / (Air.ground + height))
        return air.thickness(height, min(level + 1e-4 + (1 - level) * x * x * x, 1))
      }
      @Sendable func shines(_ height: Float, _ rise: Float) -> SIMD3<Float>? {
        let level = -((height * (2 * Air.ground + height)).squareRoot() / (Air.ground + height))
        guard rise > level else { return nil }
        return ways.near(cbrt((rise - level) / (1 - level)), (height / 60).squareRoot()) { $0 + ($1 - $0) * $2 }
      }
      /// Light that has been scattered twice or more, for sunlight of 1: about the same from all sides.
      let often = Grid<Waves>(20, 10) { x, y in
        let height = 40 * y * y, radius = Air.ground + height, rise = -0.2 + 1.2 * x * x, sun = SIMD2((1 - rise * rise).squareRoot(), rise)
        var second = Waves(), again = Waves()
        let sides = 8, rows = 8, share = 1 / Float(sides * rows)
        for j in 0..<rows {
          let up = 1 - 2 * (Float(j) + 0.5) / Float(rows), level = (1 - up * up).squareRoot(), (far, falls) = Air.reach(radius, up)
          for i in 0..<sides {
            let along = level * cos(.pi * (Float(i) + 0.5) / Float(sides))
            var gone = SIMD3<Float>.zero, from: Float = 0
            for k in 1...16 {
              let t = Float(k) / 16, to = far * t * t, middle = (from + to) / 2, high = Air.height(radius, up, middle), parts = Air.parts(high)
              let left = air.passes(gone + parts * ((to - from) / 2)), thrown = left * (air.molecules * parts.x + air.haze * parts.y) * ((to - from) * share)
              again += thrown
              // How high the sun stands there.
              let its = (radius * sun.y + middle * (along * sun.x + up * sun.y)) / (Air.ground + high)
              if let way = shines(high, its) { second += thrown * air.passes(way) * (1 / (4 * .pi)) }
              gone += parts * (to - from)
              from = to
            }
            if falls {
              let its = (radius * sun.y + far * (along * sun.x + up * sun.y)) / Air.ground
              if its > 0, let way = shines(0, its) { second += air.passes(gone + way) * (Self.gives * its / .pi * share) }
            }
          }
        }
        return second / (1 - again)
      }
      @Sendable func many(_ height: Float, _ rise: Float) -> Waves { often.near(max((rise + 0.2) / 1.2, 0).squareRoot(), (height / 40).squareRoot()) { $0 + ($1 - $0) * $2 } }

      let sun = SIMD2((1 - sun * sun).squareRoot(), sun)
      lights = Grid(33, 48) { x, y in
        // Finer near the horizon, where the most happens. Around the sun by the half of a round.
        let up = sin(.pi / 2 * y * y), level = (1 - up * up).squareRoot(), along = level * cos(.pi * x), far = Air.reach(Air.ground, max(up, 1e-4)).far
        var molecules = Waves(), haze = Waves(), often = Waves(), gone = SIMD3<Float>.zero, from: Float = 0
        for k in 1...40 {
          let t = Float(k) / 40, to = far * t * t, middle = (from + to) / 2, high = Air.height(Air.ground, up, middle), parts = Air.parts(high), step = to - from
          let half = gone + parts * (step / 2), its = (Air.ground * sun.y + middle * (along * sun.x + up * sun.y)) / (Air.ground + high)
          if let way = shines(high, its) {
            let left = air.passes(half + way) * step
            molecules += left * parts.x
            haze += left * parts.y
          }
          often += air.passes(half) * many(high, its) * (air.molecules * parts.x + air.haze * parts.y) * step
          gone += parts * step
          from = to
        }
        return Light(molecules: air.color(air.sun * air.molecules * molecules), haze: air.color(air.sun * air.haze * haze), often: air.color(air.sun * often))
      }
      // The ground gets the sun's light and the sky's.
      var sky = SIMD3<Float>.zero
      for j in 0..<24 {
        for i in 0..<24 {
          let rise = ((Float(j) + 0.5) / 24).squareRoot(), side = Float.pi * (Float(i) + 0.5) / 24, level = (1 - rise * rise).squareRoot()
          sky += Row(self.lights, rise).light(rise, along: cos(side), cosine: level * cos(side) * sun.x + rise * sun.y) * (.pi / 576)
        }
      }
      ground = (sky + (sun.y > 0 ? air.color(air.sun * air.passes(air.thickness(0, sun.y))) * sun.y : .zero)) * (Self.gives / .pi)
    }

    /// The part of the table for one height above the horizon.
    struct Row {
      let lights: Grid<Light>, y: Float
      init(_ lights: Grid<Light>, _ up: Float) { (self.lights, y) = (lights, (asin(min(max(up, 0), 1)) * 2 / .pi).squareRoot()) }
      /// along: the cosine of the way around from the sun. cosine: of the angle to it.
      func light(_ up: Float, along: Float, cosine: Float) -> SIMD3<Float> {
        let found = lights.near(acos(min(max(along, -1), 1)) / .pi, y) { a, b, t in
          Light(molecules: a.molecules + (b.molecules - a.molecules) * t, haze: a.haze + (b.haze - a.haze) * t, often: a.often + (b.often - a.often) * t)
        }
        let g: Float = 0.78, square = 1 + cosine * cosine, wide = 1 + g * g - 2 * g * cosine
        return found.molecules * (3 / (16 * .pi) * square) + found.haze * (3 / (8 * .pi) * (1 - g * g) / (2 + g * g) * square / (wide * wide.squareRoot())) + found.often
      }
    }
    struct Side {
      let row: Row, up: Float, ground: SIMD3<Float>
      func light(towards d: SIMD3<Float>, sun: SIMD3<Float>) -> SIMD3<Float> {
        if up < 0 { return ground }
        let lengths = ((d.x * d.x + d.z * d.z) * (sun.x * sun.x + sun.z * sun.z)).squareRoot()
        return row.light(up, along: lengths > 1e-6 ? (d.x * sun.x + d.z * sun.z) / lengths : 1, cosine: simd_dot(d, sun))
      }
    }
    func row(_ up: Float) -> Side { Side(row: Row(lights, up), up: up, ground: ground) }
  }
}
