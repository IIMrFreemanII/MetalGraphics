import Foundation

/// Gas in a pipe: exhaust, or air.
struct PipeGas {
  /// K, m/s and kg/m³.
  let heat, speed, density: Double
  static let kappa = 1.35, constant = 287.0
  static let around = 1.013e5
  /// At a pressure in Pa.
  init(_ kelvin: Double, pressure: Double = PipeGas.around, kappa: Double = PipeGas.kappa) {
    heat = kelvin
    speed = (kappa * Self.constant * kelvin).squareRoot()
    density = pressure / (Self.constant * kelvin)
  }
}

/// One wave on its way through a pipe, sample by sample.
///
/// Where the pressure is high it runs faster, so that a loud wave gets a steep front, and in the end a shock. Every sample is sent off
/// with the time at which it comes in. Where a later one would overtake, both meet in the shock: of all that comes in at a time, that
/// counts whose sum of pressure so far is the highest (Hayes, 1969). What is quiet comes in as it went off, between two samples as well.
struct WaveLine {
  private let at, mask: Int
  /// Kept: the samples so far, the pressure summed up, the last four samples, when the last one comes in with which sum and pressure, and the
  /// sum that has come in.
  private static let now = 0, sum = 1, one = 2, two = 3, three = 4, time = 5, meets = 6, slope = 7, read = 8, head = 9

  /// For delays up to so many samples.
  init(_ memory: SoundMemory, longest: Double) {
    var size = 16
    while Double(size) < 2 * longest + 12 { size *= 2 }
    mask = size - 1
    at = memory.take(Self.head + size)
    for i in 0..<size { memory.values[at + Self.head + i] = -.infinity }
  }

  /// What comes in now.
  @inline(__always) func arrives(_ m: UnsafeMutablePointer<Double>) -> Double {
    let s = m + at, slot = s + Self.head + ((Int(s[Self.now]) + 1) & mask), sum = slot.pointee
    slot.pointee = -.infinity
    guard sum > -.infinity else { return 0 }
    defer { s[Self.read] = sum }
    return sum - s[Self.read]
  }
  /// Sends off a sample that needs so many samples, and so many fewer for each Pa. Once for every `arrives`.
  @inline(__always) func send(_ m: UnsafeMutablePointer<Double>, _ p: Double, delay: Double, steep: Double) {
    let s = m + at, ring = s + Self.head, n = s[Self.now]
    // The pressure between the last sample but one and the last, and the sum up to there.
    let edge = (7 * (s[Self.two] + s[Self.one]) - (s[Self.three] + p)) / 12
    s[Self.sum] += s[Self.two]
    (s[Self.three], s[Self.two], s[Self.one]) = (s[Self.two], s[Self.one], p)
    // Three samples at least, and exactly: a rounding error less, and one that is due would be missing.
    let takes = max(3, delay - max(-delay, steep * edge)), sooner = delay - takes
    let t1 = n - 1 + takes, sum1 = s[Self.sum] - sooner * edge / 2
    let t0 = s[Self.time], sum0 = s[Self.meets], p0 = s[Self.slope], long = t1 - t0
    // What came in already is not touched: it would come in once more when the ring goes round.
    var k = max(n + 2, min(t0, t1).rounded(.up))
    let last = max(t0, t1)
    while k <= last {
      let u = abs(long) > 1e-9 ? (k - t0) / long : 1, v = 1 - u
      let sum = v * v * (1 + 2 * u) * sum0 + u * u * (1 + 2 * v) * sum1 + long * u * v * (v * p0 - u * edge), slot = ring + (Int(k) & mask)
      if sum > slot.pointee { slot.pointee = sum }
      k += 1
    }
    (s[Self.time], s[Self.meets], s[Self.slope], s[Self.now]) = (t1, sum1, edge, n + 1)
  }
}

/// A wave that keeps its shape on its way, as quiet ones do: what was sent off, read between its samples.
struct QuietLine {
  private let at, mask: Int
  init(_ memory: SoundMemory, longest: Double) {
    var size = 16
    while Double(size) < longest + 8 { size *= 2 }
    mask = size - 1
    at = memory.take(1 + size)
  }
  /// What comes in now, after so many samples, at least 3.
  @inline(__always) func arrives(_ m: UnsafeMutablePointer<Double>, delay: Double) -> Double {
    let s = m + at, ring = s + 1, n = Int(s[0]), whole = Int(delay), u = Double(whole + 1) - delay, i = n - whole - 1
    let a = ring[(i - 1) & mask], b = ring[i & mask], c = ring[(i + 1) & mask], d = ring[(i + 2) & mask]
    let v = 1 - u, w = 1 + u, x = 2 - u
    return w * x / 2 * (v * b + u * c) - u * v / 6 * (x * a + w * d)
  }
  @inline(__always) func send(_ m: UnsafeMutablePointer<Double>, _ p: Double) {
    let s = m + at, n = Int(s[0])
    s[1 + (n & mask)] = p
    s[0] = Double(n + 1)
  }
}

/// A pipe with a wave each way. Its walls take a little of both, more of the high notes.
struct WavePipe {
  let length, area: Double
  private let forth, back: WaveLine?
  /// For what does not steepen.
  private let quiet: (forth: QuietLine, back: QuietLine)?
  /// What the walls have let through last, by wave.
  private let walls: Int
  private let packing: Packing?
  private(set) var gas = PipeGas(300)
  private var now = SIMD4<Double>.zero, each = SIMD4<Double>.zero
  /// By the gas in it: samples from end to end, samples sooner for a Pa, and Pa for a m³/s.
  var delay: Double { now.x }
  var steep: Double { now.y }
  var impedance: Double { now.z }
  private static let corner = 1 - exp(-2 * Double.pi * 1500 / Air.rate)

  /// Lengths in m.
  init(_ memory: SoundMemory, length: Double, bore: Double, packing: Packing.Spec? = nil, steepens: Bool = true) {
    self.length = max(length, 0.04)
    area = .pi * bore * bore / 4
    let longest = self.length / PipeGas(230).speed * Air.rate
    forth = steepens ? WaveLine(memory, longest: longest) : nil
    back = steepens ? WaveLine(memory, longest: longest) : nil
    quiet = steepens ? nil : (QuietLine(memory, longest: longest), QuietLine(memory, longest: longest))
    walls = memory.take(2)
    self.packing = packing.map { Packing(memory, $0) }
    self.steepens = steepens
    fill(PipeGas(600))
  }
  private let steepens: Bool

  mutating func fill(_ gas: PipeGas) {
    self.gas = gas
    now = at(gas)
    each = .zero
  }
  /// From one gas to another over so many samples.
  mutating func ramp(from: PipeGas, to: PipeGas, over count: Int) {
    gas = to
    now = at(from)
    each = (at(to) - now) / Double(max(1, count))
  }
  /// To the next sample.
  @inline(__always) mutating func slide() { now += each }
  /// Delay, steepness, impedance and what the walls leave.
  private func at(_ gas: PipeGas) -> SIMD4<Double> {
    let c = gas.speed, radius = (area / .pi).squareRoot()
    // Kirchhoff's losses at 5 kHz with the toughness that gas has when so hot, and as much again for what is rough and bent.
    let tough = 1.5e-5 * pow(gas.heat / 288, 1.7)
    let kept = exp(-2.9 * (Double.pi * 5000 * tough).squareRoot() / (radius * c) * length)
    // What takes the high notes also holds the low ones up for a moment. Most of that is part of the way, some a real wall does too.
    let held = 0.75 * (1 - kept) * (1 - Self.corner) / Self.corner
    return SIMD4(
      length / c * Air.rate - held, steepens ? length * (PipeGas.kappa + 1) / 2 * Air.rate / (gas.density * c * c * c) : 0, gas.density * c / area, kept)
  }
  @inline(__always) private func wall(_ m: UnsafeMutablePointer<Double>, _ i: Int, _ p: Double) -> Double {
    let low = m + walls + i
    low.pointee += Self.corner * (p - low.pointee)
    let kept = low.pointee + now.w * (p - low.pointee)
    return packing.map { $0.pass(m, i, kept) } ?? kept
  }
  /// What has come to the far end, and back to the near one.
  @inline(__always) func atEnd(_ m: UnsafeMutablePointer<Double>) -> Double { wall(m, 0, quiet?.forth.arrives(m, delay: delay) ?? forth!.arrives(m)) }
  @inline(__always) func atStart(_ m: UnsafeMutablePointer<Double>) -> Double { wall(m, 1, quiet?.back.arrives(m, delay: delay) ?? back!.arrives(m)) }
  /// What leaves both ends into the pipe. Once for every pair of `atEnd` and `atStart`.
  @inline(__always) func send(_ m: UnsafeMutablePointer<Double>, start: Double, end: Double) {
    if let quiet {
      quiet.forth.send(m, start)
      quiet.back.send(m, end)
    } else {
      forth!.send(m, start, delay: delay, steep: steep)
      back!.send(m, end, delay: delay, steep: steep)
    }
  }
}

/// Wool around a pierced pipe: it lets low notes pass and takes most of the high ones.
struct Packing {
  struct Spec: Equatable {
    /// The frequency from which it takes, in Hz, and how much of the highest is left after one way through.
    var from: Double, leaves: Double
  }
  private static let stages = 3
  private let at: Int, b0, b1, a1: Double
  init(_ memory: SoundMemory, _ s: Spec) {
    at = memory.take(4 * Self.stages)
    // Each stage falls from 1 to its share between two corners.
    let share = pow(s.leaves, 1 / Double(Self.stages)), k = 2 * Air.rate / (2 * .pi * s.from)
    let d = 1 + k
    (b0, b1, a1) = ((1 + share * k) / d, (1 - share * k) / d, (1 - k) / d)
  }
  @inline(__always) func pass(_ m: UnsafeMutablePointer<Double>, _ way: Int, _ p: Double) -> Double {
    var x = p
    for i in 0..<Self.stages {
      let s = m + at + 2 * (way * Self.stages + i), y = b0 * x + b1 * s[0] - a1 * s[1]
      (s[0], s[1]) = (x, y)
      x = y
    }
    return x
  }
}

/// Where a pipe ends in the open: what goes out as sound, and what comes back (Silva and others, 2009, for a pipe without a flange).
/// The gas leaves as a jet, whose pressure is lost: so a pipe with much flow rings less.
struct OpenEnd {
  private let at: Int
  private static let x1 = 0, x2 = 1, y1 = 2, y2 = 3, last = 4
  private var e0 = 0.0, e1 = 0.0, e2 = 0.0, g1 = 0.0, g2 = 0.0, jet = 0.0, impedance = 1.0
  init(_ memory: SoundMemory) { at = memory.take(5) }
  mutating func fit(_ pipe: WavePipe, jets: Bool = true) {
    // Of the notes that matter, those at 3 kHz come out exactly.
    let radius = (pipe.area / .pi).squareRoot(), true3 = 2 * Double.pi * 3000, k = true3 / tan(true3 / (2 * Air.rate)) * radius / pipe.gas.speed, n1 = 0.167, d1 = 1.393, d2 = 0.457, d0 = 1 + d1 * k + d2 * k * k
    (e0, e1, e2) = ((1 + n1 * k) / d0, 2 / d0, (1 - n1 * k) / d0)
    (g1, g2) = ((2 - 2 * d2 * k * k) / d0, (1 - d1 * k + d2 * k * k) / d0)
    impedance = pipe.impedance
    jet = jets ? pipe.gas.density / (2 * pipe.area * pipe.area) : 0
  }
  /// Takes the wave that comes to the end. Gives the one that goes back, and the flow outwards in m³/s.
  @inline(__always) func meet(_ m: UnsafeMutablePointer<Double>, _ wave: Double) -> (back: Double, flow: Double) {
    let s = m + at, had = -(e1 * s[Self.x1] + e2 * s[Self.x2]) - g1 * s[Self.y1] - g2 * s[Self.y2]
    // Without the jet: back = had - e0 · in. What flows out loses its speed's pressure, what flows in only a little at the rim.
    let k = (1 - e0) / (1 + e0), push = 2 * wave - (1 + k) * had
    let flow = through(push, impedance * (1 + k), push > 0 ? jet : jet * 0.2)
    let inward = (impedance * flow + had) / (1 + e0), out = had - e0 * inward
    (s[Self.x2], s[Self.x1], s[Self.y2], s[Self.y1]) = (s[Self.x1], inward, s[Self.y1], out)
    return (wave - impedance * flow, flow)
  }
}

/// What a mouth sends to all sides, at 1 m. Low notes are as loud as its flow changes. Those shorter than it is around no longer grow with their pitch, and go
/// straight on: that is so from where the way around half of it is a wave long.
struct MouthSound {
  private let at: Int
  private var k = 1.0
  init(_ memory: SoundMemory) { at = memory.take(3) }
  mutating func fit(bore: Double) { k = 1 - exp(-4 * Air.speed / bore / Air.rate) }
  /// `flow` in m³/s outwards.
  @inline(__always) func hear(_ m: UnsafeMutablePointer<Double>, _ flow: Double) -> Double {
    let s = m + at, p = Air.density * Air.rate / (4 * .pi) * (flow - s[0])
    s[0] = flow
    s[1] += k * (p - s[1])
    s[2] += k * (s[1] - s[2])
    return s[2]
  }
}

/// The flow that a pressure drives through a resistance that grows with the flow: `p = r · q + k · q · |q|`.
@inline(__always) func through(_ p: Double, _ r: Double, _ k: Double) -> Double {
  let size = abs(p), root = (r * r + 4 * k * size).squareRoot(), q = 2 * size / (r + root)
  return p < 0 ? -q : q
}
