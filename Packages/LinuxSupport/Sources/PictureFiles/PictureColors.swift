extension PictureFile {
  /// Which red, green and blue the light of an OpenEXR file is told in.
  public enum Colors: String, Codable, Sendable, CaseIterable {
    /// Those of a display, with the white D65. What a file says nothing about.
    case rec709
    /// Those that film studios work in: the primaries AP1 with the ACES white.
    case acescg

    /// Where red, green, blue and white lie: x and y of each.
    var chromaticities: [Double] {
      switch self {
      case .rec709: [0.640, 0.330, 0.300, 0.600, 0.150, 0.060, 0.3127, 0.3290]
      case .acescg: [0.713, 0.293, 0.165, 0.830, 0.128, 0.044, 0.32168, 0.33767]
      }
    }
    /// What the Color Interop Forum calls them.
    static let acescgName = "lin_ap1_scene"
    private static let toACEScg = ColorTurn(from: Colors.rec709.chromaticities, to: Colors.acescg.chromaticities)

    /// Light of linear Rec. 709 told in these.  w stays as it is.
    public func turned(_ light: SIMD4<Float>) -> SIMD4<Float> {
      guard self == .acescg, let turn = Self.toACEScg else { return light }
      return turn(light)
    }
  }
}

/// What red, green and blue of one kind take of those of another, so that light looks the same, its white as white.
struct ColorTurn: Sendable {
  let red, green, blue: SIMD3<Float>

  /// Nil for chromaticities that make no sense. They are x and y of red, green, blue and white.
  init?(from: [Double], to: [Double]) {
    typealias Rows = [SIMD3<Double>]
    func times(_ a: Rows, _ b: Rows) -> Rows { a.map { $0.x * b[0] + $0.y * b[1] + $0.z * b[2] } }
    func applied(_ a: Rows, _ v: SIMD3<Double>) -> SIMD3<Double> { [(a[0] * v).sum(), (a[1] * v).sum(), (a[2] * v).sum()] }
    func undone(_ a: Rows) -> Rows? {
      func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { [a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x] }
      let x = cross(a[1], a[2]), y = cross(a[2], a[0]), z = cross(a[0], a[1]), size = (a[0] * x).sum()
      guard size.isFinite, abs(size) > 1e-9 else { return nil }
      return [SIMD3(x.x, y.x, z.x) / size, SIMD3(x.y, y.y, z.y) / size, SIMD3(x.z, y.z, z.z) / size]
    }
    /// What takes red, green and blue to X, Y and Z, and the white of these: together the three primaries make it, with a brightness of 1.
    func space(_ c: [Double]) -> (rows: Rows, white: SIMD3<Double>)? {
      guard c.count == 8, c.allSatisfy(\.isFinite), c[1] != 0, c[3] != 0, c[5] != 0, c[7] != 0 else { return nil }
      func point(_ i: Int) -> SIMD3<Double> { [c[i] / c[i + 1], 1, (1 - c[i] - c[i + 1]) / c[i + 1]] }
      let (r, g, b, white) = (point(0), point(2), point(4), point(6))
      let columns: Rows = [[r.x, g.x, b.x], [r.y, g.y, b.y], [r.z, g.z, b.z]]
      guard let back = undone(columns) else { return nil }
      let much = applied(back, white)
      return (columns.map { $0 * much }, white)
    }
    // Between two whites by Bradford's way, as the eye gets used to them.
    let cones: Rows = [[0.8951, 0.2664, -0.1614], [-0.7502, 1.7135, 0.0367], [0.0389, -0.0685, 1.0296]]
    guard let one = space(from), let other = space(to), let back = undone(cones), let out = undone(other.rows) else { return nil }
    let part = applied(cones, other.white) / applied(cones, one.white)
    let adapted = times(back, times([[part.x, 0, 0], [0, part.y, 0], [0, 0, part.z]], cones))
    let rows = times(out, times(adapted, one.rows))
    guard rows.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
    (red, green, blue) = (SIMD3<Float>(rows[0]), SIMD3<Float>(rows[1]), SIMD3<Float>(rows[2]))
  }

  func callAsFunction(_ light: SIMD4<Float>) -> SIMD4<Float> {
    let color = SIMD3(light.x, light.y, light.z)
    return SIMD4((red * color).sum(), (green * color).sum(), (blue * color).sum(), light.w)
  }
}
