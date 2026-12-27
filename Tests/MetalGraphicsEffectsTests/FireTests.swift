#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// What measurements say a fire does, and what turns samples of the air into numbers to set against them.
enum FireFigures {
  // MARK: Where the figures come from

  /// B. J. McCaffrey, "Purely Buoyant Diffusion Flames: Some Experimental Results", NBSIR 79-1910, 1979. Read in the original (its scanned text):
  /// https://nvlpubs.nist.gov/nistpubs/Legacy/IR/nbsir79-1910.pdf
  /// A porous burner 0.30 m square, 0.75 m above the floor under a hood, burning natural gas (35 kJ/l) at 14.4, 21.7, 33, 44.9 and 57.5 kW.
  /// Speed was taken with a probe 16 mm across and temperature with a thermocouple 1 mm thick, both averaged over time, on the axis.
  /// The flame radiates 15 to 20% of the heat (the report's estimate, "20% appears reasonable").
  /// Table 1, with z the height above the burner in m, Q in kW, speed V in m/s and rise ΔT in °C:
  ///   z/Q^(2/5) < 0.08 (flame):          V = 6.84 z^(1/2),                ΔT = 797
  ///   0.08 to 0.2 (flame comes and goes): V = 1.93 Q^(1/5),                ΔT = 62.9 / (z/Q^(2/5))
  ///   above 0.2 (plume):                 V = 1.12 Q^(1/5) (z/Q^(2/5))^(-1/3), ΔT = 21.6 (z/Q^(2/5))^(-5/3)
  /// Points closer to the burner than 0.045 m, where the gas is still very rich, were left out of the report's figures.
  static let mccaffreyOutputs: [Double] = [14.4, 33, 57.5]
  static let mccaffreySide = 0.30

  enum Region: String { case flame, intermittent, plume }

  static func region(height z: Double, kilowatts q: Double) -> Region {
    let scaled = z / pow(q, 0.4)
    return scaled < 0.08 ? .flame : scaled <= 0.2 ? .intermittent : .plume
  }

  /// Speed in m/s and temperature rise in K on the axis, `z` metres above a burner that gives `q` kW.
  static func mccaffrey(height z: Double, kilowatts q: Double) -> (speed: Double, rise: Double) {
    let scaled = z / pow(q, 0.4), fifth = pow(q, 0.2)
    switch region(height: z, kilowatts: q) {
    case .flame: return (6.84 * z.squareRoot(), 797)
    case .intermittent: return (1.93 * fifth, 62.9 / scaled)
    case .plume: return (1.12 * fifth * pow(scaled, -1.0 / 3), 21.6 * pow(scaled, -5.0 / 3))
    }
  }

  /// A dozen heights, four in each region, for `q` kW. The lowest is well above the rich layer on the burner.
  static func mccaffreyHeights(kilowatts q: Double) -> [Double] {
    [0.03, 0.04, 0.055, 0.07, 0.095, 0.12, 0.15, 0.18, 0.23, 0.28, 0.35, 0.45].map { $0 * pow(q, 0.4) }
  }

  /// G. Heskestad's mean flame height, L = 0.235 Q^(2/5) − 1.02 D, with Q in kW, D and L in m. The height is above the fuel's surface.
  /// Secondary sources read: G. Heskestad, "Flame Heights of Fuel Arrays with Combustion in Depth", Fire Safety Science 5, 1997, 427–438,
  /// https://publications.iafss.org/publications/fss/5/427/view/fss_5-427.pdf, gives it as L/D = −1.02 + 15.6 N^(1/5), good for N from about 1e-5
  /// to 1e5 (above that the momentum of the gas matters), with the engineering form above for common fuels in normal air. The mean height is where
  /// the flame is seen above a level half of the time (intermittency 0.5). Its coefficients as written here are also given in
  /// https://arxiv.org/pdf/2008.12209 (search extract). K. McGrattan and T. Myers, https://files.thunderheadeng.com/femtc/2011_d1-03-mcgrattan-paper.pdf,
  /// give the same as L = D (3.7 Q*^(2/5) − 1.02), with Heskestad's data at Q* from 0.1 to 10⁴.
  static func heskestad(kilowatts q: Double, diameter d: Double) -> Double { 0.235 * pow(q, 0.4) - 1.02 * d }

  /// The diameter of the circle with the area of a square of `side`.
  static func diameter(ofSquare side: Double) -> Double { (4 * side * side / .pi).squareRoot() }

  /// Buoyant flames puff at f = 1.5 / √D, D in m and f in Hz (the factor 1.5 is Cetegen and Ahmed's, Combustion and Flame 93, 1993; not read).
  /// Read: X. Xia and P. Zhang, "Flickering of buoyant diffusion flames: a vortex dynamics revisit", https://arxiv.org/pdf/1803.10400, which fits pool
  /// flames with f = 0.48 √(g/D), the same as 1.5 / √D.
  static func puffing(diameter d: Double) -> Double { 1.5 / d.squareRoot() }

  /// Q* = Q / (ρ cp T √(g D) D²), the fire's heat against what buoyancy moves over its width (McGrattan and Myers, above, their equation 1), with the
  /// cold air of the solver: 1.204 kg/m³, 1.005 kJ/(kg K), 293 K, 9.81 m/s². The heat in kW for a given Q*.
  static func kilowatts(qStar: Double, diameter d: Double) -> Double { qStar * 1.204 * 1.005 * 293 * 9.81.squareRoot() * pow(d, 2.5) }

  /// Grams of oxygen in a cubic metre of cold air: 0.232 of its mass.
  static let oxygen = 0.232 * 1204.0
  /// Kilojoules that a gram of oxygen gives, for nearly every fuel.
  static let heatOfOxygen = 13.1

  /// Grams of fuel that burn of `fuel` grams mixed into `volume` cubic metres of air, of a fuel that gives `heat` kJ for each gram.
  static func burnable(fuel: Double, volume: Double, heat: Double) -> Double { min(fuel, oxygen * volume * heatOfOxygen / heat) }

  // MARK: What turns samples into numbers

  static func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }

  static func median(_ values: [Double]) -> Double {
    let sorted = values.sorted(), middle = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
  }

  /// The average, over the heights, of how far each measured value is from its formula, as a part of the formula.
  static func deviation(_ measured: [Double], from formula: [Double]) -> Double {
    mean(zip(measured, formula).map { abs($0 / $1 - 1) })
  }

  /// Five places on the axis: its middle and four beside it, 1.5 cm out. The probe of McCaffrey's speeds is 16 mm across, so this is a little wider than it.
  static func patch(height y: Float) -> [SIMD3<Float>] {
    [[0, y, 0], [0.015, y, 0], [-0.015, y, 0], [0, y, 0.015], [0, y, -0.015]]
  }

  /// The strongest frequency between 0.5 and 10 Hz of a signal sampled `rate` times a second: its mean taken out, under a Hann window, and summed as a
  /// Fourier transform every 0.005 Hz, much finer than the length of the signal alone would tell apart.
  static func strongestFrequency(_ signal: [Double], rate: Double, piece: Double = 5) -> Double {
    // The mean of the spectra of pieces that overlap by half: the spectrum of a whole run is as noisy as it is long.
    let count = min(signal.count, Int(piece * rate))
    let pieces = stride(from: 0, through: signal.count - count, by: count / 2).map { start -> [Double] in
      let part = signal[start..<start + count], average = mean(Array(part))
      return part.enumerated().map { ($0.element - average) * (0.5 - 0.5 * cos(2 * .pi * Double($0.offset) / Double(count - 1))) }
    }
    var best = 0.0, strength = -1.0
    for i in 100...2000 {
      let frequency = Double(i) * 0.005
      var power = 0.0
      for shaped in pieces {
        var real = 0.0, imaginary = 0.0
        for (k, value) in shaped.enumerated() {
          let angle = 2 * .pi * frequency * Double(k) / rate
          real += value * cos(angle)
          imaginary += value * sin(angle)
        }
        power += real * real + imaginary * imaginary
      }
      if power > strength { (strength, best) = (power, frequency) }
    }
    return best
  }
}

/// The figures against made-up data, so that they hold without a solver.
final class FireFormulaTests: XCTestCase {
  func testMcCaffreysRegionsJoin() {
    for q in FireFigures.mccaffreyOutputs {
      for edge in [0.08, 0.2] {
        let z = edge * pow(q, 0.4)
        let below = FireFigures.mccaffrey(height: z * 0.999, kilowatts: q), above = FireFigures.mccaffrey(height: z * 1.001, kilowatts: q)
        XCTAssertEqual(above.speed / below.speed, 1, accuracy: 0.02, "speed at \(edge), \(q) kW")
        XCTAssertEqual(above.rise / below.rise, 1, accuracy: 0.02, "rise at \(edge), \(q) kW")
      }
    }
  }

  func testMcCaffreyGivesItsFiguresAndRegions() {
    let flame = FireFigures.mccaffrey(height: 0.16, kilowatts: 33), plume = FireFigures.mccaffrey(height: 2, kilowatts: 33)
    XCTAssertEqual(flame.speed, 6.84 * 0.4, accuracy: 1e-9)
    XCTAssertEqual(flame.rise, 797)
    XCTAssertEqual(plume.speed, 1.12 * pow(33.0, 1.0 / 3) * pow(2, -1.0 / 3), accuracy: 0.001)
    XCTAssertEqual(plume.rise, 21.6 * pow(33.0, 2.0 / 3) * pow(2, -5.0 / 3), accuracy: 0.01)
    let regions = FireFigures.mccaffreyHeights(kilowatts: 33).map { FireFigures.region(height: $0, kilowatts: 33) }
    XCTAssertEqual(regions, Array(repeating: .flame, count: 4) + Array(repeating: .intermittent, count: 4) + Array(repeating: .plume, count: 4))
    XCTAssertGreaterThan(FireFigures.mccaffreyHeights(kilowatts: 14.4)[0], 0.045)
  }

  func testHeskestadAndPuffing() {
    XCTAssertEqual(FireFigures.diameter(ofSquare: 0.3), 0.3385, accuracy: 0.0001)
    XCTAssertEqual(FireFigures.heskestad(kilowatts: 33, diameter: FireFigures.diameter(ofSquare: 0.3)), 0.606, accuracy: 0.002)
    XCTAssertEqual(FireFigures.heskestad(kilowatts: 100, diameter: 0.5), 0.973, accuracy: 0.002)
    XCTAssertEqual(FireFigures.heskestad(kilowatts: 20, diameter: 0.2), 0.575, accuracy: 0.002)
    XCTAssertEqual(FireFigures.puffing(diameter: 0.25), 3, accuracy: 1e-9)
    XCTAssertEqual(FireFigures.kilowatts(qStar: 1, diameter: 1), 1110, accuracy: 1)
    XCTAssertEqual(FireFigures.kilowatts(qStar: 0.5, diameter: 0.2), 9.93, accuracy: 0.02)
  }

  func testOxygenLimitsWhatBurns() {
    let volume = 0.5, allowed = FireFigures.oxygen * volume * 13.1 / 14
    XCTAssertEqual(FireFigures.burnable(fuel: 1000, volume: volume, heat: 14), allowed, accuracy: 1e-9)
    XCTAssertEqual(FireFigures.burnable(fuel: 1, volume: volume, heat: 14), 1)
  }

  func testMeanMedianAndDeviation() {
    XCTAssertEqual(FireFigures.median([3, 1, 2]), 2)
    XCTAssertEqual(FireFigures.median([4, 1, 3, 2]), 2.5)
    XCTAssertEqual(FireFigures.deviation([1.1, 1.8], from: [1, 2]), 0.1, accuracy: 1e-9)
    XCTAssertEqual(FireFigures.patch(height: 1).count, 5)
  }

  func testTheStrongestFrequencyIsFoundInANoisySignal() {
    var random = SeededRandom(seed: 7)
    for (truth, seconds) in [(1.5, 16.0), (2.12, 12.0), (3.35, 12.0)] {
      let signal = (0..<Int(seconds * 30)).map { k -> Double in
        let t = Double(k) / 30
        return 2 + sin(2 * .pi * truth * t + 0.4) + 0.4 * sin(2 * .pi * 6.3 * t) + Double.random(in: -0.5...0.5, using: &random)
      }
      XCTAssertEqual(FireFigures.strongestFrequency(signal, rate: 30), truth, accuracy: 0.03, "\(truth) Hz")
    }
  }
}

/// The same numbers every run.
private struct SeededRandom: RandomNumberGenerator {
  private var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

/// The fire of the air solver against results that physics and measurements give without it.
final class FireTests: XCTestCase {
  private var device: (any MTLDevice)!

  /// Natural gas as McCaffrey burnt it: 35 kJ for each litre, about 48 kJ for each gram, a fifth of it radiated. Little soot. The temperature at which
  /// it catches fire is a handbook value for methane, not one of the report's.
  private let gas = Fuel(heat: 48, radiated: 0.2, soot: 0.001, glow: 0.3, ignition: 810)

  /// The top of a burner that stands 4 cm above the floor. Heights of flames and of the measurements count from here.
  private let surface: Float = 0.04

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }

  // MARK: Helpers

  private func note(_ line: String) { print("MEASURED \(name): \(line)") }

  /// A plate that lets gas out all over its top, as the porous plates of the experiments do.
  private struct Burner {
    var plate: AirObstacle
    var gas: AirSource
  }
  private func square(_ side: Double, kilowatts: Double, fuel: Fuel) -> Burner {
    burner(kilowatts, fuel) { .box(half: [Float(side) / 2, $0, Float(side) / 2]) }
  }
  private func round(_ diameter: Double, kilowatts: Double, fuel: Fuel) -> Burner {
    burner(kilowatts, fuel) { .cylinder(radius: Float(diameter) / 2, half: $0) }
  }
  private func burner(_ kilowatts: Double, _ fuel: Fuel, _ shape: (Float) -> AirShape) -> Burner {
    Burner(plate: AirObstacle(shape: shape(0.05), position: [0, surface - 0.05, 0]),
           gas: AirSource(shape: shape(0.01), position: [0, surface + 0.01, 0], fuel: Float(kilowatts) / fuel.heat))
  }

  private func run(_ solver: AirSolver, seconds: Double, _ burner: Burner? = nil, fuel: Fuel) throws {
    for _ in 0..<Int((seconds / Double(AirSolver.tick)).rounded()) {
      try solver.step(sources: burner.map { [$0.gas] } ?? [], obstacles: burner.map { [$0.plate] } ?? [], fuel: fuel)
    }
  }

  // MARK: Heat and oxygen

  func testAllTheHeatAndSootOfTheFuelComeOut() throws {
    let box = try AirBox(size: [1.2, 1.2, 1.2], cell: 0.02, closed: .all)
    let solver = try AirSolver(box, on: device)
    let fuel = Fuel.wood, rate: Float = 5
    let lit = AirSource(shape: .sphere(radius: 0.1), position: [0, 0.2, 0], fuel: rate)
    var pilot = lit
    pilot.fuel = 0
    var given = 0.0, released = 0.0
    var state = AirSolver.State()
    for step in 1...3600 {
      let gives = step <= 240
      try solver.step(sources: [gives ? lit : pilot], fuel: fuel)
      if gives { given += Double(rate * AirSolver.tick) }
      state = try solver.state()
      released += state.burning * Double(AirSolver.tick)
      if !gives, state.fuel < 0.01 * given { break }
    }
    let heat = Double(fuel.heat) * given, air = (1 - Double(fuel.radiated)) * heat, soot = Double(fuel.soot) * given
    note("given \(given) g, left \(state.fuel) g, air holds \(state.heat) kJ (exact \(air)), soot \(state.smoke) g (exact \(soot)), "
      + "released \(released) kJ (exact \(heat)), after \(solver.seconds) s")
    XCTAssertLessThan(state.fuel, 0.01 * given, "fuel left")
    XCTAssertEqual(state.heat, air, accuracy: 0.02 * air, "heat in the air")
    XCTAssertEqual(state.smoke, soot, accuracy: 0.02 * soot, "soot")
    XCTAssertEqual(released, heat, accuracy: 0.02 * heat, "what the fire gave")
  }

  func testFuelWithoutAFlameNeverBurnsInColdAir() throws {
    let box = try AirBox(size: [1.2, 1.2, 1.2], cell: 0.02, closed: .all)
    let solver = try AirSolver(box, on: device)
    let source = AirSource(shape: .sphere(radius: 0.1), position: [0, 0.3, 0], fuel: 5, isLit: false)
    var most = 0.0
    for step in 1...480 {
      try solver.step(sources: step <= 240 ? [source] : [], fuel: .wood)
      if step.isMultiple(of: 4) { most = max(most, try solver.state().burning) }
    }
    let state = try solver.state(), given = 5 * 240 * Double(AirSolver.tick)
    note("most burning \(most) kW, fuel left \(state.fuel) g of \(given) g, heat \(state.heat) kJ")
    XCTAssertEqual(most, 0, "burning without a flame")
    XCTAssertEqual(state.fuel, given, accuracy: 0.01 * given, "fuel left")
    XCTAssertEqual(state.heat, 0, accuracy: 0.001, "heat")
  }

  func testTooLittleAirBurnsOnlyWhatItsOxygenAllows() throws {
    let box = try AirBox(size: [0.64, 0.64, 0.64], cell: 0.02, closed: .all)
    XCTAssertEqual(box.cells, [32, 32, 32])
    let fuel = Fuel.wood
    let volume = Double(box.size.x * box.size.y * box.size.z), concentration: Float = 400, kelvins: Float = 450
    var cells = AirSolver.Cells(box.cells)
    cells.fuel = Array(repeating: concentration, count: cells.fuel.count)
    cells.warmth = Array(repeating: AirSolver.Cells.warmth(at: kelvins), count: cells.warmth.count)
    let solver = try AirSolver(box, on: device, all: true)
    try solver.fill(cells)
    try run(solver, seconds: 6, fuel: fuel)
    let state = try solver.state(), filled = Double(concentration) * volume, burnt = filled - state.fuel
    // Hot gas is thin, and what is fuel is not air. The hotter it gets the less of both a cubic metre holds, so the fire goes out before the last of it.
    let air = volume * Double(293 / kelvins) - filled / 1204, allowed = FireFigures.burnable(fuel: filled, volume: air, heat: Double(fuel.heat))
    note("filled \(filled) g, burnt \(burnt) g, allowed by oxygen \(allowed) g, burning now \(state.burning) kW")
    XCTAssertLessThan(allowed, filled, "the box holds less fuel than its oxygen could burn")
    XCTAssertLessThan(burnt, 1.01 * allowed, "more burnt than there is oxygen for")
    XCTAssertGreaterThan(burnt, 0.2 * allowed, "hardly anything burnt")
    XCTAssertLessThan(state.burning, 0.1, "still burning")
  }

  // MARK: McCaffrey

  func testMcCaffreyAtTheLowestOutput() throws { try mccaffrey(FireFigures.mccaffreyOutputs[0]) }
  func testMcCaffreyAtTheMiddleOutput() throws { try mccaffrey(FireFigures.mccaffreyOutputs[1]) }
  func testMcCaffreyAtTheHighestOutput() throws { try mccaffrey(FireFigures.mccaffreyOutputs[2]) }

  /// McCaffrey's square burner, run until steady and then averaged for 10 s on its axis.
  private func mccaffrey(_ q: Double) throws {
    let heights = FireFigures.mccaffreyHeights(kilowatts: q)
    let box = try AirBox(size: [1.9, Float(heights.last! + 0.8), 1.9], cell: 0.02)
    let solver = try AirSolver(box, on: device)
    let source = square(FireFigures.mccaffreySide, kilowatts: q, fuel: gas)
    let places = heights.flatMap { FireFigures.patch(height: surface + Float($0)) }
    try run(solver, seconds: 4, source, fuel: gas)
    var speed = Array(repeating: 0.0, count: heights.count), rise = speed
    let samples = 300
    for _ in 0..<samples {
      try run(solver, seconds: 4 * Double(AirSolver.tick), source, fuel: gas)
      let found = try solver.sample(places)
      for i in heights.indices {
        let five = found[(5 * i)..<(5 * i + 5)]
        speed[i] += FireFigures.mean(five.map { Double($0.speed.y) }) / Double(samples)
        rise[i] += (FireFigures.mean(five.map { Double($0.temperature) }) - 293) / Double(samples)
      }
    }
    var table = ["\(q) kW, height m, region, speed m/s measured/formula/ratio, rise K measured/formula/ratio"]
    var speeds: [Double] = [], rises: [Double] = []
    for (i, z) in heights.enumerated() {
      let formula = FireFigures.mccaffrey(height: z, kilowatts: q)
      speeds.append(formula.speed)
      rises.append(formula.rise)
      table.append(String(format: "%.3f %@: %.2f / %.2f / %.2f, %.0f / %.0f / %.2f", z, FireFigures.region(height: z, kilowatts: q).rawValue,
                          speed[i], formula.speed, speed[i] / formula.speed, rise[i], formula.rise, rise[i] / formula.rise))
    }
    note(table.joined(separator: "\n  "))
    let offSpeed = FireFigures.deviation(speed, from: speeds), offRise = FireFigures.deviation(rise, from: rises)
    note("average deviation: speed \(offSpeed), rise \(offRise)")
    XCTAssertLessThan(offSpeed, 0.15, "speed, average deviation")
    XCTAssertLessThan(offRise, 0.15, "temperature rise, average deviation")
  }

  // MARK: Flame height

  func testMeanHeightOfASquareBurnerAt33Kilowatts() throws {
    try meanHeight(square(0.3, kilowatts: 33, fuel: gas), diameter: FireFigures.diameter(ofSquare: 0.3), kilowatts: 33, box: [1.6, 1.6, 1.6], cell: 0.02)
  }

  func testMeanHeightOfARoundBurnerOfHalfAMetreAt100Kilowatts() throws {
    try meanHeight(round(0.5, kilowatts: 100, fuel: gas), diameter: 0.5, kilowatts: 100, box: [2.4, 2.4, 2.4], cell: 0.025)
  }

  func testMeanHeightOfARoundBurnerOfAFifthOfAMetreAt20Kilowatts() throws {
    try meanHeight(round(0.2, kilowatts: 20, fuel: gas), diameter: 0.2, kilowatts: 20, box: [1.2, 1.5, 1.2], cell: 0.015)
  }

  /// The effect that the menu adds, with its wind, its turbulence, its box and its cells. Nobody else gives its burner a plate.
  func testTheReadyFireIsAsTallAsMeasured() throws {
    let recipe = try EffectGraph.fire.recipe(), wood = try XCTUnwrap(recipe.fuel), given = try XCTUnwrap(recipe.sources.first), cell = recipe.cell
    guard case .cylinder(let radius, let half) = given.shape else { return XCTFail("The burner is not a disc.") }
    let solver = try AirSolver(AirBox(size: recipe.size, cell: cell, closed: .floor), on: device), place: Float = 0.03
    let source = AirSource(shape: given.shape, position: [0, place, 0], uneven: given.uneven, fuel: given.fuel)
    func run(_ ticks: Int) throws {
      for _ in 0..<ticks { try solver.step(weather: recipe.weather, sources: [source], obstacles: [source.plate(cell: cell)], fuel: wood) }
    }
    try run(360)
    XCTAssertEqual(Double(solver.takeBurnt().count), 360, accuracy: 4)
    var heights = [Double]()
    for _ in 0..<240 {
      try run(4)
      heights.append(Double(try solver.state().flame - place - half))
    }
    let kilowatts = Double(given.fuel * wood.heat), median = FireFigures.median(heights), formula = FireFigures.heskestad(kilowatts: kilowatts, diameter: 2 * Double(radius))
    let burnt = solver.takeBurnt().map(Double.init), mean = FireFigures.mean(burnt), swing = FireFigures.mean(burnt.map { ($0 - mean) * ($0 - mean) }).squareRoot()
    note("the ready fire, \(kilowatts) kW: median height \(median) m, Heskestad \(formula) m, gives \(mean) ± \(swing) kW")
    XCTAssertEqual(median, formula, accuracy: 0.2 * formula, "median flame height")
    XCTAssertEqual(mean, kilowatts, accuracy: 0.05 * kilowatts, "the heat of all steps")
    XCTAssertGreaterThan(swing, 0.05 * kilowatts, "It flickers.")
  }

  /// The median over time of the highest place that burns is the height the flame is above half of the time.
  private func meanHeight(_ source: Burner, diameter: Double, kilowatts: Double, box size: SIMD3<Float>, cell: Float) throws {
    let box = try AirBox(size: size, cell: cell)
    let solver = try AirSolver(box, on: device)
    try run(solver, seconds: 3, source, fuel: gas)
    var heights: [Double] = []
    for _ in 0..<300 {
      try run(solver, seconds: 4 * Double(AirSolver.tick), source, fuel: gas)
      heights.append(Double(try solver.state().flame - surface))
    }
    let measured = FireFigures.median(heights), formula = FireFigures.heskestad(kilowatts: kilowatts, diameter: diameter)
    note("\(kilowatts) kW, D \(diameter) m: median height \(measured) m, Heskestad \(formula) m, from \(heights.min()!) to \(heights.max()!)")
    XCTAssertEqual(measured, formula, accuracy: 0.15 * formula, "median flame height")
  }

  // MARK: Puffing

  func testARoundBurnerOfAFifthOfAMetrePuffs() throws { try puffs(diameter: 0.2, box: [1.4, 1.4, 1.4], cell: 0.015, seconds: 14) }
  func testARoundBurnerOfHalfAMetrePuffs() throws { try puffs(diameter: 0.5, box: [2.4, 2.2, 2.4], cell: 0.02, seconds: 14) }
  func testARoundBurnerOfAMetrePuffs() throws { try puffs(diameter: 1, box: [4, 3.2, 4], cell: 0.04, seconds: 20) }

  /// What the whole flame gives, at 30 samples a second, as experiments film a flame or measure its radiation: a point in it also feels it sway. Every
  /// burner gives Q* = 0.5. With more than about 25 cells across, a flame a metre wide puffs up to a fifth too fast or half as often: docs/Effects.md.
  private func puffs(diameter: Double, box size: SIMD3<Float>, cell: Float, seconds: Double) throws {
    let box = try AirBox(size: size, cell: cell)
    let solver = try AirSolver(box, on: device)
    let kilowatts = FireFigures.kilowatts(qStar: 0.5, diameter: diameter)
    let source = round(diameter, kilowatts: kilowatts, fuel: gas)
    try run(solver, seconds: 3, source, fuel: gas)
    var signal: [Double] = []
    for _ in 0..<Int(seconds * 30) {
      try run(solver, seconds: 4 * Double(AirSolver.tick), source, fuel: gas)
      signal.append(try solver.state().burning)
    }
    let found = FireFigures.strongestFrequency(signal, rate: 30), formula = FireFigures.puffing(diameter: diameter)
    note("D \(diameter) m, \(kilowatts) kW: puffs at \(found) Hz, formula \(formula) Hz; \(signal.min()!) to \(signal.max()!) kW")
    XCTAssertEqual(found, formula, accuracy: 0.2 * formula, "puffing frequency")
  }

  // MARK: The length of the steps

  /// In shorter steps a flame burns a little less. If they went by how fast it is just now, its heat would jump each time that it flickers past a limit, and all of that would be heard.
  func testAFlickeringFlameKeepsTheLengthOfItsSteps() throws {
    let box = try AirBox(size: [0.32, 0.64, 0.32], cell: 0.0025), solver = try AirSolver(box, on: device), source = round(0.1, kilowatts: 3, fuel: gas)
    try run(solver, seconds: 1.5, source, fuel: gas)
    try solver.wait()
    _ = solver.takeStates()
    let moment = try solver.save(), limit = 12 * box.cell / AirSolver.tick
    var parts = [Int]()
    for _ in 0..<360 {
      try run(solver, seconds: Double(AirSolver.tick), source, fuel: gas)
      parts.append(solver.parts)
    }
    _ = try solver.state()
    let states = solver.takeStates(), heat = states.map(\.burning)
    func changes(_ x: [Int]) -> Int { zip(x, x.dropFirst()).filter { $0 != $1 }.count }
    let flickers = changes(states.map { Int($0.fastest / limit) }), jumps = zip(heat, heat.dropFirst()).map { abs($1 - $0) / $0 }
    note("\(limit) m/s are the limit: past it \(flickers) times, \(states.map(\.fastest).min()!) to \(states.map(\.fastest).max()!) m/s; steps a tick \(Set(parts).sorted()), changed \(changes(parts)) times; heat changes by at most \(jumps.max()!) a tick")
    XCTAssertGreaterThan(flickers, 10, "The flame does not flicker past the limit, so nothing was tested.")
    XCTAssertLessThanOrEqual(changes(parts), 1)
    // Whoever goes on from a moment knows how long they were.
    let other = try AirSolver(box, on: device)
    try other.restore(moment)
    try run(other, seconds: 0.25, source, fuel: gas)
    _ = try other.state()
    XCTAssertEqual(other.takeStates().map(\.burning), Array(heat[..<30]))
  }

  // MARK: The same bits

  private func assertSameBits(_ a: AirSolver.Cells, _ b: AirSolver.Cells, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    func differing(_ p: [Float], _ q: [Float]) -> Int { zip(p, q).filter { $0.bitPattern != $1.bitPattern }.count }
    XCTAssertEqual(a.smoke.count, b.smoke.count, what, file: file, line: line)
    let speed = zip(a.speed, b.speed).filter { p, q in
      p.x.bitPattern != q.x.bitPattern || p.y.bitPattern != q.y.bitPattern || p.z.bitPattern != q.z.bitPattern
    }.count
    XCTAssertEqual([differing(a.smoke, b.smoke), differing(a.warmth, b.warmth), differing(a.fuel, b.fuel), differing(a.burnt, b.burnt), speed],
                   [0, 0, 0, 0, 0], "\(what): cells that differ in smoke, warmth, fuel, burnt, speed", file: file, line: line)
  }

  /// Air that falls into the box through its open top was still outside, so nothing drives it: it only gets slower. Were it as fast outside as it is in the last
  /// cells, it would drive itself, faster and faster until no number holds it.
  func testAirThatFallsInFromOutsideOnlyGetsSlower() throws {
    let box = try AirBox(size: [0.64, 0.64, 0.64], cell: 0.01)
    var cells = AirSolver.Cells(box.cells)
    let n = box.cells, h = box.cell
    for z in 0..<n.z { for y in n.y / 2..<n.y { for x in 0..<n.x {
      let p = SIMD2(Float(x) + 0.5, Float(z) + 0.5) * h - 0.32
      // Down in the middle and up around it, as much one way as the other.
      let r = simd_length_squared(p) / (0.1 * 0.1)
      cells.speed[cells.index(x, y, z)].y = -4 * (1 - r) * exp(-r)
    } } }
    for fuel in [nil, Fuel.wood] {
      let solver = try AirSolver(box, on: device, all: true)
      try solver.fill(cells)
      var motion = [Double](), fastest = [Float]()
      for _ in 0..<8 {
        for _ in 0..<15 { try solver.step(fuel: fuel) }
        let state = try solver.state()
        motion.append(state.motion)
        fastest.append(state.fastest)
      }
      note("\(fuel == nil ? "smoke" : "fire"): joules each eighth of a second \(motion.map { String(format: "%.4f", $0) }), fastest \(fastest)")
      for (i, joules) in motion.enumerated().dropFirst() { XCTAssertLessThan(joules, motion[i - 1], "eighth \(i) of a second") }
      XCTAssertLessThan(motion.last!, 0.25 * motion[0], "the motion after a second")
    }
  }

  /// A large box gives memory only to the blocks that are used and takes it back later. What is read where it was taken from is nothing, from the first step
  /// on, or a fire comes out differently each time that the program runs.
  func testMemoryThatIsTakenBackReadsAsNothing() throws {
    try XCTSkipUnless(CellStore.hasTiles(device), "This GPU has no textures in tiles.")
    let box = try AirBox(size: [2, 2.6, 2], cell: 0.02)
    let source = AirSource(shape: .cylinder(radius: 0.25, half: 0.015), position: [0, 0.05, 0], uneven: 0.5, fuel: 50 / 14)
    let plate = AirObstacle(shape: .cylinder(radius: 0.27, half: 0.05), position: [0, -0.01, 0])
    let solvers = try [true, false].map { try AirSolver(box, on: device, sparse: $0) }
    var most = 0, least = Int.max
    for step in 1...100 {
      for s in solvers { try s.step(sources: [source], obstacles: [plate], fuel: .wood) }
      guard step % 30 == 10, step > 10 else { continue }
      let used = try solvers[0].state().used
      if used >= most { (most, least) = (used, used) } else { least = min(least, used) }
      assertSameBits(try solvers[0].read(), try solvers[1].read(), "memory in parts against all of it, step \(step)")
    }
    XCTAssertLessThan(least, most, "no block was let go of, so nothing was tested")
  }

  private func stirred(_ box: AirBox, all: Bool) throws -> AirSolver.Cells {
    let solver = try AirSolver(box, on: device, all: all)
    let weather = AirWeather(wind: [0.4, 0, 0.1], gusts: 0.7, turbulence: 2, swirl: 4, cooling: 0.1, fading: 0.1)
    let source = AirSource(shape: .sphere(radius: 0.15), position: [-0.4, 0.3, 0], smoke: 0.2, heat: 1, uneven: 0.8, fuel: 1)
    let ball = AirObstacle(shape: .sphere(radius: 0.2), position: [0, 0.6, 0], spin: [0, 3, 0])
    for _ in 0..<60 { try solver.step(weather: weather, sources: [source], obstacles: [ball], fuel: .wood) }
    let cells = try solver.read()
    XCTAssertGreaterThan(cells.burnt.max() ?? 0, 0, "nothing burnt")
    return cells
  }

  func testTheSameStepsWithAFireGiveTheSameBits() throws {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64)
    for all in [false, true] { assertSameBits(try stirred(box, all: all), try stirred(box, all: all), "all \(all), twice") }
  }
}
