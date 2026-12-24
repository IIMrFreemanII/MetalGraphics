import Foundation
import MetalGraphicsMachines

/// What an engine breathes in through: a mouth, a throttle, a chamber behind it, and from there a pipe to each cylinder. All of it is air as
/// cold as outside, but behind a shut throttle there is little of it.
struct IntakePipes {
  private var runners: [WavePipe], throat: WavePipe
  private var mouth: OpenEnd, sound: MouthSound
  /// Kept: the chamber's pressure and that by which the pipes were filled, what went out at the mouth last, how much mass came in in all, and what
  /// runs through the throttle. Then, for one sample, the waves at all ends. And how far the throttle's plate has got.
  private let chamber, last, waves, hiss, plate: Int
  /// The plate has weight: it follows whoever moves it in about a hundredth of a second, and does not stop the air at once.
  private static let follows = 1 - exp(-1 / (0.006 * Air.rate))
  private let noise: SoundNoise
  private let volume: Double, slit: Double
  static let heat = 293.0
  private static func air(_ pressure: Double) -> PipeGas { PipeGas(heat, pressure: max(4e3, pressure), kappa: 1.4) }

  init(_ memory: SoundMemory, count: Int, runner: MachineVoice.Tube, volume: Double, throat tube: MachineVoice.Tube) {
    runners = (0..<count).map { _ in WavePipe(memory, length: runner.length, bore: runner.bore, steepens: false) }
    throat = WavePipe(memory, length: tube.length, bore: tube.bore, steepens: false)
    mouth = OpenEnd(memory)
    sound = MouthSound(memory)
    sound.fit(bore: tube.bore)
    chamber = memory.take(2)
    for i in 0..<2 { memory.values[chamber + i] = PipeGas.around }
    last = memory.take(2)
    waves = memory.take(2 * count + 2)
    hiss = memory.take(2)
    plate = memory.take(2)
    noise = SoundNoise(memory, seed: 2)
    self.volume = volume
    slit = .pi * tube.bore
    throat.fill(Self.air(PipeGas.around))
    mouth.fit(throat)
  }
  /// kg that have come in.
  func come(_ m: UnsafeMutablePointer<Double>) -> Double { m[last] }
  @inline(__always) func gas(_ h: Int) -> PipeGas { runners[h].gas }
  @inline(__always) func impedance(_ h: Int) -> Double { runners[h].impedance }

  mutating func fill(_ m: UnsafeMutablePointer<Double>, _ count: Int) {
    let from = m[chamber + 1]
    m[chamber + 1] += 0.1 * (m[chamber] - from)
    for h in runners.indices { runners[h].ramp(from: Self.air(from), to: Self.air(m[chamber + 1]), over: count) }
  }
  @inline(__always) func arrive(_ m: UnsafeMutablePointer<Double>) {
    let ends = m + waves, starts = ends + runners.count
    for h in runners.indices {
      ends[h] = runners[h].atEnd(m)
      starts[h] = runners[h].atStart(m)
    }
    starts[runners.count] = throat.atEnd(m)
    starts[runners.count + 1] = throat.atStart(m)
  }
  /// What stands before a cylinder's valve.
  @inline(__always) func wave(_ m: UnsafeMutablePointer<Double>, _ h: Int) -> Double { m[waves + runners.count + h] }

  /// So much comes back out of every valve, in m³/s of the pipe's air, with the throttle so far open, in m². Gives the pressure at 1 m from the mouth.
  @inline(__always) mutating func go(_ m: UnsafeMutablePointer<Double>, _ enters: UnsafePointer<Double>, opening wanted: Double) -> Double {
    let p = m + plate
    if p[1] == 0 { (p[0], p[1]) = (wanted, wanted) }
    p[0] += Self.follows * (wanted - p[0])
    p[1] += Self.follows * (p[0] - p[1])
    let opening = p[1], n = runners.count, ends = m + waves, starts = ends + n, over = m[chamber] - PipeGas.around
    var gains = 0.0
    for h in 0..<n {
      let pipe = runners[h], flow = through(2 * ends[h] - over, pipe.impedance, pipe.gas.density / (4 * pipe.area * pipe.area))
      gains += flow * pipe.gas.density
      runners[h].send(m, start: starts[h] + pipe.impedance * enters[h], end: ends[h] - pipe.impedance * flow)
      runners[h].slide()
    }
    let s = m + last, outside = throat.gas
    let back = GasFlow.enter(m[chamber], Self.heat, opening, wave: starts[n + 1], impedance: throat.impedance, density: outside.density, heat: Self.heat, held: s[1])
    s[1] = back
    gains -= back * outside.density
    s[0] -= back * outside.density / Air.rate
    m[chamber] = max(3e3, m[chamber] + 1.4 * PipeGas.constant * Self.heat / volume * gains / Air.rate)
    let end = mouth.meet(m, starts[n])
    throat.send(m, start: starts[n + 1] + throat.impedance * back, end: end.back)
    return sound.hear(m, end.flow) + blow(m, abs(back) * outside.density, opening)
  }
  /// Air that is pressed through a narrow throttle hisses: a part of what its jet carries becomes sound. Its pitch is a fifth of its speed over the width of the slit.
  /// How much of it is chosen.
  @inline(__always) private func blow(_ m: UnsafeMutablePointer<Double>, _ flow: Double, _ opening: Double) -> Double {
    let drop = min(1, max(0, 1 - m[chamber] / PipeGas.around) / 0.47), speed = 313 * drop.squareRoot(), s = m + hiss
    let k = min(0.5, max(0.15, 2 * .pi * 0.2 * speed * slit / opening / Air.rate))
    s[0] += k * (noise.next(m) - s[0])
    s[1] += k * (s[0] - s[1])
    return (s[0] - s[1]) * Self.hisses * flow.squareRoot() * speed * drop
  }
  private static let hisses = 0.008
}
