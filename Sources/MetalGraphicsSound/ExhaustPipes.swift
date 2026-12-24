import Foundation
import MetalGraphicsMachines

/// An engine's exhaust: every cylinder blows into a pipe of its own, all meet in one, and that goes through a silencer or straight out into
/// the open. What is heard is the change of what flows out at the end.
struct ExhaustPipes {
  private var headers: [WavePipe], chain: [WavePipe]
  private var mouth: OpenEnd, sound: MouthSound
  /// Kept: the heat of each header and each piece of the chain, the flow at each header's end and its mean and the mean at the end of each
  /// piece, how much mass went out in all, and the hiss at the mouth. Then, for one sample, the waves at all ends.
  private let heats, flows, last, hiss, waves: Int
  private let noise: SoundNoise
  private let headerBore: Double, bores: [Double]
  /// How many pieces there are with the silencer, and before it. And how many there are now.
  private let all, short: Int
  private var pieces: Int

  /// Parts of the speed's pressure that are lost: where pipes meet, where one widens into a can, where it narrows again, and along the wall
  /// for each length as long as the pipe is wide.
  private static let meets = 0.4, widens = 0.3, narrows = 0.3, wall = 0.025
  /// K that the pipes' walls have, and what is in them at first.
  private static let cold = 380.0, start = 700.0

  init(_ memory: SoundMemory, count: Int, header: MachineVoice.Tube, chain tubes: [MachineVoice.Tube]) {
    headers = (0..<count).map { _ in WavePipe(memory, length: header.length, bore: header.bore) }
    chain = tubes.map { t in
      // Wool takes more the thicker it is against the pipe, and the longer.
      WavePipe(
        memory, length: t.length, bore: t.can ?? t.bore,
        packing: t.can.map { can in .init(from: 180, leaves: pow(10, -min(34, 26 * (t.length / 0.5) * (can / t.bore - 1) / 1.5) / 20)) }, steepens: t.can == nil)
    }
    mouth = OpenEnd(memory)
    sound = MouthSound(memory)
    heats = memory.take(count + tubes.count)
    for i in 0..<(count + tubes.count) { memory.values[heats + i] = Self.start }
    flows = memory.take(2 * count + tubes.count)
    last = memory.take(1)
    hiss = memory.take(2)
    waves = memory.take(3 * count + 2 * tubes.count)
    noise = SoundNoise(memory, seed: 1)
    headerBore = header.bore
    bores = tubes.map(\.bore)
    all = tubes.count
    short = max(1, tubes.firstIndex { $0.can != nil } ?? all)
    pieces = all
  }
  /// With its silencer, or cut off before it.
  mutating func set(silenced: Bool) { pieces = silenced ? all : short }
  /// kg that have gone out.
  func gone(_ m: UnsafeMutablePointer<Double>) -> Double { m[last] }
  /// The gas at a cylinder's valve.
  @inline(__always) func gas(_ h: Int) -> PipeGas { headers[h].gas }
  @inline(__always) func impedance(_ h: Int) -> Double { headers[h].impedance }

  /// The gas is as hot as it comes, less what the pipes take on its way. `heat` and `flow` say how hot it leaves a cylinder and how much, in kg/s.
  mutating func warm(_ m: UnsafeMutablePointer<Double>, _ seconds: Double, _ count: Int, heat: (Int) -> Double, flow: (Int) -> Double) {
    let share = 1 - exp(-seconds / 0.2)
    var mean = 0.0, all = 1e-9, runs = 0.0
    for h in headers.indices {
      let at = m + heats + h, was = at.pointee, weight = min(1, max(0, flow(h)) / 0.03), much = 1e-6 + abs(m[flows + 2 * h + 1])
      at.pointee += min(1, share * weight * 3) * (Self.cooled(heat(h), headers[h].length / headerBore, max(0, m[flows + 2 * h + 1]) * headers[h].gas.density) - was)
      headers[h].ramp(from: PipeGas(was), to: PipeGas(at.pointee), over: count)
      mean += at.pointee * much
      all += much
      runs += max(0, m[flows + 2 * h + 1]) * headers[h].gas.density
    }
    var now = mean / all
    for c in 0..<pieces {
      let at = m + heats + headers.count + c, was = at.pointee
      now = Self.cooled(now, chain[c].length / bores[c], runs)
      at.pointee += share * (now - was)
      chain[c].ramp(from: PipeGas(was), to: PipeGas(at.pointee), over: count)
    }
    mouth.fit(chain[pieces - 1])
    sound.fit(bore: bores[pieces - 1])
  }
  /// So warm after so many times a pipe's width. The less gas goes through, in kg/s, the more its walls take from each part of it.
  private static func cooled(_ kelvin: Double, _ lengths: Double, _ runs: Double) -> Double { cold + (kelvin - cold) * exp(-0.006 * lengths * (1 + 0.007 / max(1e-5, runs))) }

  /// Takes what has come to all ends. Then `wave` is what stands before a cylinder's valve.
  @inline(__always) func arrive(_ m: UnsafeMutablePointer<Double>) {
    let ends = m + waves, starts = ends + headers.count, far = starts + 2 * headers.count, near = far + all
    for h in headers.indices {
      ends[h] = headers[h].atEnd(m)
      starts[h] = headers[h].atStart(m)
    }
    for c in 0..<pieces {
      far[c] = chain[c].atEnd(m)
      near[c] = chain[c].atStart(m)
    }
  }
  @inline(__always) func wave(_ m: UnsafeMutablePointer<Double>, _ h: Int) -> Double { m[waves + headers.count + h] }

  /// m³ that a kg of mixture grows by as it burns where the headers meet: 44 MJ for a kg of petrol, of which there is one in 15.7, less what the walls get.
  static let bang = 44e6 / 15.7 * 0.75 * (PipeGas.kappa - 1) / PipeGas.kappa / PipeGas.around

  /// Lets so much in at every valve, in m³/s, and as much more as `grows` where the headers meet. Gives the pressure at 1 m from the mouth, in Pa.
  @inline(__always) mutating func go(_ m: UnsafeMutablePointer<Double>, _ enters: UnsafePointer<Double>, grows: Double = 0) -> Double {
    let n = headers.count, ends = m + waves, starts = ends + n, resists = starts + n, far = resists + n, near = far + all
    // Where the headers meet. Along with the flow in each goes its loss.
    let first = chain[0], z = first.impedance
    var sum = 2 * near[0] / z, ease = 1 / z, shrinks = 0.0
    for h in 0..<n {
      let pipe = headers[h], r = pipe.impedance + pipe.gas.density / (2 * pipe.area * pipe.area) * abs(m[flows + 2 * h]) * (Self.meets + Self.wall * pipe.length / headerBore)
      resists[h] = r
      sum += 2 * ends[h] / r
      ease += 1 / r
      shrinks += m[flows + 2 * h + 1]
    }
    // As it cools it needs less room.
    var hot = 0.0
    for h in 0..<n { hot += headers[h].gas.heat }
    shrinks *= 1 - first.gas.heat * Double(n) / hot
    let p = (sum - shrinks + grows) / ease
    for h in 0..<n {
      let pipe = headers[h], flow = (2 * ends[h] - p) / resists[h]
      m[flows + 2 * h] = flow
      m[flows + 2 * h + 1] += 1e-4 * (flow - m[flows + 2 * h + 1])
      headers[h].send(m, start: starts[h] + pipe.impedance * enters[h], end: ends[h] - pipe.impedance * flow)
      headers[h].slide()
    }
    var into = p - near[0]
    // From one piece to the next.
    for c in 0..<(pieces - 1) {
      let a = chain[c], b = chain[c + 1], small = min(a.area, b.area)
      let k = a.gas.density / (2 * small * small) * (b.area > a.area ? Self.widens : Self.narrows) + Self.friction(a)
      // Here too it needs less room as it cools.
      let mean = m + flows + 2 * n + c, less = mean.pointee * (1 - b.gas.heat / a.gas.heat)
      let flow = through(2 * far[c] - 2 * near[c + 1] + b.impedance * less, a.impedance + b.impedance, k)
      mean.pointee += 1e-4 * (flow - mean.pointee)
      chain[c].send(m, start: into, end: far[c] - a.impedance * flow)
      into = near[c + 1] + b.impedance * (flow - less)
    }
    let end = mouth.meet(m, far[pieces - 1])
    chain[pieces - 1].send(m, start: into, end: end.back)
    let tail = chain[pieces - 1]
    m[last] += end.flow * tail.gas.density / Air.rate
    for c in 0..<pieces { chain[c].slide() }
    return sound.hear(m, end.flow) + blow(m, end.flow / tail.area, bores[pieces - 1])
  }
  private static func friction(_ p: WavePipe) -> Double { wall * p.length / (4 * p.area / .pi).squareRoot() * p.gas.density / (2 * p.area * p.area) }

  /// The jet at the mouth hisses: with the third power of its speed, highest at a fifth of its speed over its width.
  @inline(__always) private func blow(_ m: UnsafeMutablePointer<Double>, _ speed: Double, _ bore: Double) -> Double {
    let fast = abs(speed), s = m + hiss, k = min(0.9, 2 * .pi * 0.2 * fast / bore / Air.rate)
    s[0] += k * (noise.next(m) - s[0])
    s[1] += k * (s[0] - s[1])
    let x = fast / 100
    return (s[0] - s[1]) * 0.25 * x * x * x
  }
}
