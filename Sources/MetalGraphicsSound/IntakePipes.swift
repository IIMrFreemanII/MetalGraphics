import Foundation
import MetalGraphicsMachines

/// What an engine breathes in through: a mouth, a throttle, a chamber behind it, and from there a pipe to each cylinder. All of it is air as
/// cold as outside, but behind a shut throttle there is little of it.
struct IntakePipes {
  private var runners: [WavePipe], throat: WavePipe
  private var mouth: OpenEnd
  /// Kept: the chamber's pressure and that by which the pipes were filled, what went out at the mouth last, how much mass came in in all, and what
  /// runs through the throttle. Then, for one sample, the waves at all ends.
  private let chamber, last, waves: Int
  private let volume: Double
  static let heat = 293.0
  private static func air(_ pressure: Double) -> PipeGas { PipeGas(heat, pressure: max(4e3, pressure), kappa: 1.4) }

  init(_ memory: SoundMemory, count: Int, runner: MachineVoice.Tube, volume: Double, throat tube: MachineVoice.Tube) {
    runners = (0..<count).map { _ in WavePipe(memory, length: runner.length, bore: runner.bore, steepens: false) }
    throat = WavePipe(memory, length: tube.length, bore: tube.bore, steepens: false)
    mouth = OpenEnd(memory)
    chamber = memory.take(2)
    for i in 0..<2 { memory.values[chamber + i] = PipeGas.around }
    last = memory.take(3)
    waves = memory.take(2 * count + 2)
    self.volume = volume
    throat.fill(Self.air(PipeGas.around))
    mouth.fit(throat)
  }
  /// kg that have come in.
  func come(_ m: UnsafeMutablePointer<Double>) -> Double { m[last + 1] }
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
  @inline(__always) mutating func go(_ m: UnsafeMutablePointer<Double>, _ enters: UnsafePointer<Double>, opening: Double) -> Double {
    let n = runners.count, ends = m + waves, starts = ends + n, over = m[chamber] - PipeGas.around
    var gains = 0.0
    for h in 0..<n {
      let pipe = runners[h], flow = through(2 * ends[h] - over, pipe.impedance, pipe.gas.density / (4 * pipe.area * pipe.area))
      gains += flow * pipe.gas.density
      runners[h].send(m, start: starts[h] + pipe.impedance * enters[h], end: ends[h] - pipe.impedance * flow)
      runners[h].slide()
    }
    let s = m + last, outside = throat.gas
    let back = GasFlow.enter(m[chamber], Self.heat, opening, wave: starts[n + 1], impedance: throat.impedance, density: outside.density, heat: Self.heat, held: s[2])
    s[2] = back
    gains -= back * outside.density
    s[1] -= back * outside.density / Air.rate
    m[chamber] = max(3e3, m[chamber] + 1.4 * PipeGas.constant * Self.heat / volume * gains / Air.rate)
    let end = mouth.meet(m, starts[n])
    throat.send(m, start: starts[n + 1] + throat.impedance * back, end: end.back)
    let change = end.flow - s[0]
    s[0] = end.flow
    return Air.density * Air.rate / (4 * .pi) * change
  }
}
