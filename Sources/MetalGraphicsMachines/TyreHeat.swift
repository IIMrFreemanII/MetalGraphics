import Foundation

/// How a tyre warms up: the skin of its tread, which decides how well it holds, all the rest with the air in it, and for a
/// moment the rubber that is on the road.
public struct MachineTyreHeat: Equatable, Sendable {
  /// °C at which it starts, and of the air and the road.
  public var start, around: Double
  /// A control that has it start as cold as the air while it is on.
  public var cold: Int?
  /// J/K of the tread's skin and of all the rest with the air in it.
  public var tread, inside: Double
  /// The tread's width in metres.
  public var width: Double
  /// W/(m²·K) from the inside to the skin, and from the skin to the road at 1 m/s. That grows with the root of the speed.
  public var through, road: Double
  /// The part of what slipping takes that warms the tyre. The road gets the rest.
  public var keeps: Double
  /// °C at which it holds best, and how far from there it holds half of that.
  public var best, range: Double
  /// °C from which the rubber on the road crumbles. The crumbs carry the heat off.
  public var crumbles: Double
  /// °C inside at which the tyre has its `pressure`.
  public var filled: Double
  public init(
    start: Double = 50, around: Double = 20, tread: Double = 490, inside: Double = 11_500, width: Double = 0.165, through: Double = 195, road: Double = 900,
    keeps: Double = 0.5, best: Double = 80, range: Double = 137.5, crumbles: Double = 200, filled: Double = 50, cold: Int? = nil
  ) {
    self.start = start
    self.around = around
    self.tread = tread
    self.inside = inside
    self.width = width
    self.through = through
    self.road = road
    self.keeps = keeps
    self.best = best
    self.range = range
    self.crumbles = crumbles
    self.filled = filled
    self.cold = cold
  }
}

/// What the temperatures of a tyre do, and what does them.
enum TyreHeat {
  /// What a tyre remembers: the square of how much hotter the rubber on the road is than the skin, the skin's and the inside's
  /// °C, the J it was given and gave away, and the W that crumbs carry off.
  static let flash = 0, tread = 1, inside = 2, made = 3, given = 4, burns = 5, size = 6
  /// J/(m²·K·√s) that rubber takes in at its surface, and how many degrees leave a third of the heat in it once it crumbles.
  private static let takes = 788.0, soft = 40.0
  /// Air at 30 °C: W/(m·K) and m²/s.
  private static let carries = 0.0263, thick = 1.6e-5
  /// W/m² that boiling water takes from what is hotter, at most: Zuber's 0.131 · 2.257e6 · √0.598 · (0.0589 · 9.81 · 958)^¼. It does so from
  /// about 30 K over its 100 °C on.
  private static let boils = 1.1e6, ramp = 30.0

  /// The part of its best grip that a tyre has at a temperature.
  static func hold(_ t: MachineTyreHeat, _ tread: Double) -> Double {
    let off = (tread - t.best) / t.range
    return 1 / (1 + off * off)
  }
  /// In bar over the air outside.
  static func pressure(_ t: MachineTyre, inside: Double) -> Double {
    guard let heat = t.heat else { return t.pressure }
    return max(0.1, (t.pressure + 1.01325) * (inside + 273.15) / (heat.filled + 273.15) - 1.01325)
  }
  /// Its walls carry a fifth, the air in it the rest.
  static func stiffness(_ t: MachineTyre, _ pressure: Double) -> Double { t.stiffness * (0.2 + 0.8 * (pressure / 2)) }
  static func rolling(_ t: MachineTyre, _ pressure: Double) -> Double { t.rolling * pow(pressure / 2, -0.4) }

  /// A step of `h`. Slipping and bending take so many W, `area` m² with half the length `patch` are on the road, `holds` of them
  /// without sliding, and the tread rolls and goes through the air so fast. `wet` is how much of the road is under water.
  static func step(
    _ t: MachineTyreHeat, _ m: UnsafeMutablePointer<Double>, radius: Double, slips: Double, bends: Double, area: Double, patch: Double, holds: Double, rolls: Double,
    air: Double, wet: Double = 0, _ h: Double
  ) {
    let skin = m[tread], deep = m[inside], hot = m[flash].squareRoot(), rubs = t.keeps * max(0, slips)
    // Water between rubber and road boils before the rubber crumbles.
    let kept = wet > 0 ? max(0, rubs - boils * wet * area * min(1, max(0, (skin + hot - 100) / ramp))) : rubs
    // Heat goes into thick rubber with the root of the time, which a wheel that rolls gives it only as long as it is on the road.
    let source = area > 0 ? 4 / .pi * pow(kept / area / takes, 2) : 0, leaves = 1 + (area > 0 ? rolls / (2 * patch) : 0)
    let over = max(0, skin + hot - t.crumbles) / soft, stays = over > 0 ? exp(-over) : 1, gain = source * stays * stays
    let slope = leaves + (over > 0 ? gain / (soft * max(1, hot)) : 0)
    m[flash] = max(0, m[flash] + h * (gain - m[flash] * leaves) / (1 + h * slope))
    let round = 2 * .pi * radius, all = round * t.width, long = 2 * radius * t.width / (2 * radius + t.width)
    // A film of water goes round with the tread and dries off, which takes four times what air does. In between, water takes heat in
    // better than stone.
    let blown = (5 + 0.0239 * carries / long * pow(air * long / thick, 0.805)) * (1 + 3 * wet), road = t.road * (1 + 0.8 * wet)
    let up = t.through * all * (deep - skin), out = (blown * max(0, all - area) + road * max(0, rolls).squareRoot() * area * holds) * (skin - t.around)
    m[tread] = skin + h * (kept * stays + up - out) / t.tread
    m[inside] = deep + h * (bends - up) / t.inside
    m[made] += h * (kept * stays + bends)
    m[given] += h * out
    m[burns] = kept * (1 - stays)
  }
}
