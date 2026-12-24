import Foundation
import MetalGraphicsMachines

/// How an engine breathes, sample by sample, and how that sounds at the mouths of its exhaust and its intake.
///
/// While its valves are shut a cylinder has what the machine says: there it burns and is pressed together. From the moment a valve opens its gas goes its
/// own way here, driven by the piston and by the waves in the pipes, which the machine knows only roughly. The machine never hears of it.
struct EngineSound {
  /// Where a cylinder's pressure in Pa, its heat in K, its volume in m³ and the openings of its valves in m² stand in a row.
  struct Cylinder { var pressure, heat, volume, exhaust, intake: Int }
  private let cylinders: [Cylinder], throttle: Int, silencer: Int?
  private var exhaust: ExhaustPipes, intake: IntakePipes
  /// Kept for each cylinder: its mass and heat, its volume, and what flows out and in, in m³/s of the pipe's gas. And how much has gone through all
  /// exhaust valves and all intake valves, in kg.
  private let gases: Int, sums: Int
  private static let each = 3

  /// `throttle` and `silencer` are columns too, of its opening in m² and of the control that takes the silencer off below a half.
  init(_ memory: SoundMemory, _ cylinders: [Cylinder], throttle: Int, silencer: Int?, _ voice: MachineVoice.Engine) {
    self.cylinders = cylinders
    self.throttle = throttle
    self.silencer = silencer
    exhaust = ExhaustPipes(memory, count: cylinders.count, header: voice.header, chain: voice.pipes)
    intake = IntakePipes(memory, count: cylinders.count, runner: voice.runner, volume: voice.volume, throat: voice.throat)
    gases = memory.take(cylinders.count * (Self.each + 2))
    sums = memory.take(2)
  }
  /// kg that have gone out at the end and come in at the mouth, and that went through the valves meanwhile.
  func breathed(_ m: UnsafeMutablePointer<Double>) -> (out: Double, into: Double, left: Double, entered: Double) {
    (exhaust.gone(m), intake.come(m), m[sums], m[sums + 1])
  }

  /// Adds the pressures at 1 m from both mouths, in Pa, for every sample of a span.
  mutating func play(_ m: UnsafeMutablePointer<Double>, _ span: SoundSpan, exhaust out: UnsafeMutablePointer<Double>, intake into: UnsafeMutablePointer<Double>) {
    let count = span.count, n = cylinders.count
    guard count > 0 else { return }
    let own = m + gases, outs = own + n * Self.each, ins = outs + n, pipes = exhaust
    if let silencer { exhaust.set(silenced: span.last(silencer) > 0.5) }
    exhaust.warm(m, span.seconds, count, heat: { own[$0 * Self.each + 1] }, flow: { outs[$0] * pipes.gas($0).density })
    intake.fill(m, count)
    for i in 0..<count {
      exhaust.arrive(m)
      intake.arrive(m)
      for c in 0..<n {
        let k = cylinders[c], g = own + c * Self.each, volume = max(1e-7, span.value(k.volume, i))
        let opens = max(0, span.value(k.exhaust, i)), lets = max(0, span.value(k.intake, i))
        guard opens > 1e-8 || lets > 1e-8 else {
          let heat = max(150, span.value(k.heat, i))
          (g[0], g[1], g[2]) = (max(1e3, span.value(k.pressure, i)) * volume / (PipeGas.constant * heat), heat, volume)
          (outs[c], ins[c]) = (0, 0)
          continue
        }
        // The piston first, then what comes and goes.
        let kappa = PipeGas.kappa
        var mass = max(1e-8, g[0]), energy = mass * g[1] * (1 - (kappa - 1) * (volume - g[2]) / (volume + g[2]) * 2)
        let heat = energy / mass, pressure = mass * PipeGas.constant * heat / volume
        outs[c] = GasFlow.enter(
          pressure, heat, opens, wave: exhaust.wave(m, c), impedance: exhaust.impedance(c), density: exhaust.gas(c).density, heat: exhaust.gas(c).heat, held: outs[c])
        ins[c] = GasFlow.enter(
          pressure, heat, lets, wave: intake.wave(m, c), impedance: intake.impedance(c), density: intake.gas(c).density, heat: IntakePipes.heat, held: ins[c])
        let goes = outs[c] * exhaust.gas(c).density / Air.rate, returns = ins[c] * intake.gas(c).density / Air.rate
        m[sums] += goes
        m[sums + 1] -= returns
        mass -= goes + returns
        energy -= kappa * (goes * (goes > 0 ? heat : exhaust.gas(c).heat) + returns * (returns > 0 ? heat : IntakePipes.heat))
        mass = max(1e-8, mass)
        (g[0], g[1], g[2]) = (mass, min(4000, max(150, energy / mass)), volume)
      }
      out[i] += exhaust.go(m, outs)
      into[i] += intake.go(m, ins, opening: max(1e-7, span.value(throttle, i)))
    }
  }
}
