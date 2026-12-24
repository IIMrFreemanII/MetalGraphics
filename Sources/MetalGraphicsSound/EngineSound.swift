import Foundation
import MetalGraphicsMachines

/// How an engine breathes, sample by sample, and how that sounds at the mouths of its exhaust and its intake.
///
/// While its valves are shut a cylinder has what the machine says: there it burns and is pressed together. From the moment a valve opens its gas goes its
/// own way here, driven by the piston and by the waves in the pipes, which the machine knows only roughly. The machine never hears of it.
struct EngineSound {
  /// Where a cylinder's pressure in Pa, its heat in K, its volume in m³ and the openings of its valves in m² stand in a row, and the force in N with which its valves
  /// come to rest. `area` is its piston's, in m².
  struct Cylinder { var pressure, heat, volume, exhaust, intake: Int, knocks: [Int], area: Double }
  private let cylinders: [Cylinder], throttle: Int, silencer: Int?, burns: Int
  private let block: CaseSound, pushes, knocks: [CaseSound.Notes]
  private var exhaust: ExhaustPipes, intake: IntakePipes
  /// Kept for each cylinder: its mass and heat, its volume, and what flows out and in, in m³/s of the pipe's gas. And how much has gone through all
  /// exhaust valves and all intake valves, in kg.
  private let gases: Int, sums: Int
  private static let each = 3

  /// Other columns: the throttle's opening in m², the control that takes the silencer off below a half, and kg of mixture that burn in the exhaust in a second.
  init(_ memory: SoundMemory, _ cylinders: [Cylinder], throttle: Int, silencer: Int?, burns: Int, _ voice: MachineVoice.Engine) {
    self.cylinders = cylinders
    self.burns = burns
    let many = Double(cylinders.count)
    block = CaseSound(memory, size: 0.55 + 0.45 * min(1.5, many / 4), gain: Self.rings, seed: cylinders.count)
    pushes = cylinders.indices.map { CaseSound.reach((Double($0) + 0.5) / many) }
    knocks = cylinders.indices.map { CaseSound.reach((Double($0) + 0.5) / many, seed: 3) * Float(Self.taps) }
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

  /// Pa at 1 m from the block for a N on a piston, and how much better a valve's seat does that. By what is known of car engines at 1 m: some 60 dB(A) idling,
  /// 80 at half their speed and 95 at full.
  /// How warm a cylinder's walls are, in K, and the kg of gas for each m² of them that come to that in a sample: at 200 W for each m² and K.
  private static let wall = 430.0, walls = 200 / 820 / Air.rate
  private static let rings = 5e-3, taps = 1.5

  /// Adds the pressures at 1 m from both mouths and from the block, in Pa, for every sample of a span. `pushed` is what else shakes the block.
  mutating func play(
    _ m: UnsafeMutablePointer<Double>, _ span: SoundSpan, exhaust out: UnsafeMutablePointer<Double>, intake into: UnsafeMutablePointer<Double>,
    block around: UnsafeMutablePointer<Double>, pushed: UnsafePointer<CaseSound.Notes>
  ) {
    let count = span.count, n = cylinders.count
    guard count > 0 else { return }
    let own = m + gases, outs = own + n * Self.each, ins = outs + n, pipes = exhaust
    if let silencer { exhaust.set(silenced: span.last(silencer) > 0.5) }
    exhaust.warm(m, span.seconds, count, heat: { own[$0 * Self.each + 1] }, flow: { outs[$0] * pipes.gas($0).density })
    intake.fill(m, count)
    for i in 0..<count {
      var push = pushed[i]
      for c in 0..<n {
        push += pushes[c] * Float((span.value(cylinders[c].pressure, i) - PipeGas.around) * cylinders[c].area)
        var knock = 0.0
        for k in cylinders[c].knocks { knock += span.value(k, i) }
        push += knocks[c] * Float(knock)
      }
      around[i] += block.ring(m, push)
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
        // Its walls take heat, from thin gas most of it: else the same gas would get hotter with every turn that goes in and out.
        let takes = Self.walls * (2 * k.area + 3.5 * volume / k.area.squareRoot())
        energy += (Self.wall - energy / mass) * min(0.5 * mass, takes)
        (g[0], g[1], g[2]) = (mass, min(4000, max(150, energy / mass)), volume)
      }
      out[i] += exhaust.go(m, outs, grows: max(0, span.value(burns, i)) * ExhaustPipes.bang)
      into[i] += intake.go(m, ins, opening: max(1e-7, span.value(throttle, i)))
    }
  }
}
