import XCTest
import simd
@testable import MetalGraphicsEffects

/// The sky of a day against what is measured and laid down about clear skies. Nothing of these figures went into the calculation.
final class DaySkyTests: XCTestCase {
  /// How bright a color is to the eye.
  private func bright(_ color: SIMD3<Float>) -> Float { color.x * 0.2126 + color.y * 0.7152 + color.z * 0.0722 }
  /// Thousands of lux in a light of 1: the sun above the air gives 133 with the spectrum used here.
  private let lux = Float(133.2) / DaySky.noon

  private struct Points {
    let rows: Int, points: [SIMD4<Float16>]
    init(_ sky: DaySky, rows: Int = 128) { (self.rows, points) = (rows, sky.points(rows: rows)) }
    func light(_ d: SIMD3<Float>) -> SIMD3<Float> {
      let j = min(Int(acos(min(max(d.y, -1), 1)) / .pi * Float(rows)), rows - 1), i = Int((0.5 + atan2(d.z, d.x) / (2 * .pi)) * Float(2 * rows)) % (2 * rows)
      return color(j * 2 * rows + i)
    }
    func color(_ n: Int) -> SIMD3<Float> { [Float(points[n].x), Float(points[n].y), Float(points[n].z)] }
    /// What the upper half gives to level ground.
    var flat: SIMD3<Float> {
      var sum = SIMD3<Float>.zero
      for j in 0..<rows / 2 {
        let t = Float.pi * (Float(j) + 0.5) / Float(rows), share = sin(t) * cos(t) * (.pi / Float(rows)) * (.pi / Float(rows))
        for i in 0..<2 * rows { sum += color(j * 2 * rows + i) * share }
      }
      return sum
    }
  }

  /// The Illuminating Engineering Society's clear day (Recommended Practice for the Calculation of Daylight Availability, 1984): the sun gives 127.5 exp(-0.21 / sin h) thousand lux to what
  /// faces it, the sky 0.8 + 15.5 sin(h)^0.5 to level ground. Its air is as clear as this one with a haze of 1.7 to 1.9.
  func testAClearDayGivesAsMuchLightAsIsMeasured() {
    for height in [20, 40, 60, 80] as [Float] {
      let sky = DaySky(height: height, heading: 70, haze: 1.8), up = sin(height * .pi / 180)
      let direct = bright(sky.sunlight) * lux, above = bright(Points(sky).flat) * lux
      XCTAssertEqual(direct / (127.5 * exp(-0.21 / up)), 1, accuracy: 0.08, "the sun at \(height)° gives \(direct) thousand lux")
      XCTAssertEqual(above / (0.8 + 15.5 * up.squareRoot()), 1, accuracy: 0.12, "the sky gives \(above) thousand lux with the sun at \(height)°")
    }
  }

  /// The International Commission on Illumination's clear sky with little haze (ISO 15469, type 12) says how bright the sides of the sky are beside each other. Close to the sun it is a wide,
  /// low hill, which no sky has, so that part is left out.
  func testItIsAsBrightToEachSideAsAClearSky() {
    for height in [20, 40, 60] as [Float] {
      let sky = DaySky(height: height, heading: -50, haze: 1.8), points = Points(sky, rows: 256), sun = sky.direction
      func theirs(_ d: SIMD3<Float>) -> Float {
        func rises(_ up: Float) -> Float { 1 - exp(-0.32 / up) }
        func around(_ cosine: Float) -> Float { let x = acos(min(max(cosine, -1), 1)); return 1 + 10 * (exp(-3 * x) - exp(-1.5 * .pi)) + 0.45 * cosine * cosine }
        return around(simd_dot(d, sun)) * rises(d.y)
      }
      var faults: [Float] = []
      for pitch in [5, 15, 30, 45, 60, 75] as [Float] {
        for turn in stride(from: Float(0), to: 360, by: 30) {
          let yaw = turn * .pi / 180, up = pitch * .pi / 180, d = SIMD3(sin(yaw) * cos(up), sin(up), cos(yaw) * cos(up))
          if simd_dot(d, sun) < cos(50 * .pi / 180) { faults.append(log2(bright(points.light(d)) / theirs(d))) }
        }
      }
      let middle = faults.reduce(0, +) / Float(faults.count), off = (faults.reduce(0) { $0 + ($1 - middle) * ($1 - middle) } / Float(faults.count)).squareRoot()
      XCTAssertLessThan(off, 0.35, "off by \(off) f-stops with the sun at \(height)°")
      XCTAssertLessThan(faults.map { abs($0 - middle) }.max()!, 0.9, "with the sun at \(height)°")
    }
  }

  /// A clear sky is blue above, whiter at its edge, and the low sun is red.
  func testItsColorsAreThoseOfADay() {
    let noon = DaySky(height: 60, heading: 0, haze: 2), evening = DaySky(height: 3, heading: 0, haze: 2)
    func blue(_ c: SIMD3<Float>) -> Float { c.z / c.x }
    let above = Points(noon), low = Points(evening)
    XCTAssertGreaterThan(blue(above.light(simd_normalize([0, 1, -0.5]))), 2.2)
    XCTAssertGreaterThan(blue(above.light(simd_normalize([0, 1, -0.5]))), 1.4 * blue(above.light(simd_normalize([0, 0.04, -1]))))
    // Sun and sky together make a white sheet on the ground about white at noon.
    let sheet = noon.sunlight * noon.direction.y + above.flat
    XCTAssertLessThan(sheet.max() / sheet.min(), 1.15, "\(sheet)")
    XCTAssertGreaterThan(evening.sunlight.x, 2.5 * evening.sunlight.y)
    XCTAssertGreaterThan(evening.sunlight.y, 4 * evening.sunlight.z)
    XCTAssertLessThan(blue(low.light(simd_normalize([0, 0.05, 1]))), 0.5)
  }

  func testHazeTakesFromTheSunAndGivesToTheSky() {
    var last: (sun: Float, sky: Float)?
    for haze in [1, 2, 4, 7, 10] as [Float] {
      let sky = DaySky(height: 45, heading: 10, haze: haze), now = (sun: bright(sky.sunlight), sky: bright(Points(sky, rows: 64).flat))
      if let last {
        XCTAssertLessThan(now.sun, last.sun)
        XCTAssertGreaterThan(now.sky, last.sky)
      }
      last = now
    }
  }

  /// Every hour there can be is a picture without holes, with the ground below the horizon. Haze makes it brighter towards the sun.
  func testEveryHourIsAPicture() {
    for height in [0, 0.4, 5, 33, 89.9, 90] as [Float] {
      for haze in [1, 3.3, 10] as [Float] {
        let sky = DaySky(height: height, heading: 135, haze: haze), points = Points(sky, rows: 64)
        XCTAssertTrue(sky.isValid)
        XCTAssertEqual(points.points.count, 64 * 128)
        XCTAssertTrue(points.points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.min() >= 0 && $0.w == 1 }, "\(height)° \(haze)")
        XCTAssertGreaterThan(bright(points.light([0, -1, 0])), 0)
        let sun = sky.direction, higher = simd_normalize(sun + [0, 0.1, 0])
        if haze > 1, (3...80).contains(height) { XCTAssertGreaterThan(bright(points.light(higher)), 2 * bright(points.light([-higher.x, higher.y, -higher.z])), "\(height)° \(haze)") }
      }
    }
    XCTAssertEqual(DaySky(height: 0, heading: 90, haze: 1).direction.x, 1, accuracy: 1e-6)
    XCTAssertFalse(DaySky(height: 91, heading: 0, haze: 2).isValid)
    XCTAssertFalse(DaySky(height: 50, heading: .nan, haze: 2).isValid)
    XCTAssertFalse(DaySky(height: 50, heading: 0, haze: 0.5).isValid)
  }

  /// Turning the sun turns the sky with it and changes nothing else.
  func testTheSkyTurnsWithTheSun() {
    let here = Points(DaySky(height: 25, heading: 0, haze: 2.5), rows: 64), there = Points(DaySky(height: 25, heading: 90, haze: 2.5), rows: 64)
    for pitch in [3, 20, 50] as [Float] {
      for yaw in stride(from: Float(5), to: 360, by: 45) {
        func side(_ yaw: Float) -> SIMD3<Float> { let a = yaw * .pi / 180, b = pitch * .pi / 180; return [sin(a) * cos(b), sin(b), cos(a) * cos(b)] }
        XCTAssertEqual(bright(here.light(side(yaw))) / bright(there.light(side(yaw + 90))), 1, accuracy: 0.02)
      }
    }
  }
}
