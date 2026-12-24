import Foundation

/// A piece of pipe: lengths in m. With wool around it, `can` is the bore of the can that holds that.
struct SoundTube: Equatable {
  var length, bore: Double
  var can: Double?
}

/// An engine's exhaust: every cylinder blows into a pipe of its own, all meet in one, and that goes through a silencer or straight out into
/// the open. What is heard is the change of what flows out at the end.
struct ExhaustPipes {
  private var headers: [WavePipe], chain: [WavePipe]
  private var mouth: OpenEnd
  /// Kept: the heat of each header and each piece of the chain, the flow at each header's end and its mean, what went out last and how much
  /// mass in all, and the hiss at the mouth. Then, for one sample, the waves at all ends.
  private let heats, flows, last, hiss, waves: Int
  private let noise: SoundNoise
  private let headerBore: Double, bores: [Double]

  /// Parts of the speed's pressure that are lost: where pipes meet, where one widens into a can, where it narrows again, and along the wall
  /// for each length as long as the pipe is wide.
  private static let meets = 0.4, widens = 0.3, narrows = 0.3, wall = 0.025
  private static let cold = 288.0, start = 700.0

  init(_ memory: SoundMemory, count: Int, header: SoundTube, chain tubes: [SoundTube]) {
    headers = (0..<count).map { _ in WavePipe(memory, length: header.length, bore: header.bore) }
    chain = tubes.map { t in
      // Wool takes more the thicker it is against the pipe, and the longer.
      WavePipe(
        memory, length: t.length, bore: t.can ?? t.bore,
        packing: t.can.map { can in .init(from: 180, leaves: pow(10, -min(34, 26 * (t.length / 0.5) * (can / t.bore - 1) / 1.5) / 20), low: 0.93) }, steepens: t.can == nil)
    }
    mouth = OpenEnd(memory)
    heats = memory.take(count + tubes.count)
    for i in 0..<(count + tubes.count) { memory.values[heats + i] = Self.start }
    flows = memory.take(2 * count)
    last = memory.take(2)
    hiss = memory.take(2)
    waves = memory.take(3 * count + 2 * tubes.count)
    noise = SoundNoise(memory, seed: 1)
    headerBore = header.bore
    bores = tubes.map(\.bore)
  }
  /// kg that have gone out.
  func gone(_ m: UnsafeMutablePointer<Double>) -> Double { m[last + 1] }
  /// The gas at a cylinder's valve.
  @inline(__always) func gas(_ h: Int) -> PipeGas { headers[h].gas }
  @inline(__always) func impedance(_ h: Int) -> Double { headers[h].impedance }

  /// The gas is as hot as it comes, less what the pipes take on its way. `heat` and `flow` say how hot it leaves a cylinder and how much, in kg/s.
  mutating func warm(_ m: UnsafeMutablePointer<Double>, _ seconds: Double, _ count: Int, heat: (Int) -> Double, flow: (Int) -> Double) {
    let share = 1 - exp(-seconds / 0.2)
    var mean = 0.0, all = 1e-9
    for h in headers.indices {
      let at = m + heats + h, was = at.pointee, weight = min(1, max(0, flow(h)) / 0.03), much = 1e-6 + abs(m[flows + 2 * h + 1])
      at.pointee += min(1, share * weight * 3) * (Self.cooled(heat(h), headers[h].length / headerBore) - was)
      headers[h].ramp(from: PipeGas(was), to: PipeGas(at.pointee), over: count)
      mean += at.pointee * much
      all += much
    }
    var now = mean / all
    for c in chain.indices {
      let at = m + heats + headers.count + c, was = at.pointee
      now = Self.cooled(now, chain[c].length / bores[c])
      at.pointee += share * (now - was)
      chain[c].ramp(from: PipeGas(was), to: PipeGas(at.pointee), over: count)
    }
    mouth.fit(chain[chain.count - 1])
  }
  private static func cooled(_ kelvin: Double, _ lengths: Double) -> Double { cold + (kelvin - cold) * exp(-0.008 * lengths) }

  /// Takes what has come to all ends. Then `wave` is what stands before a cylinder's valve.
  @inline(__always) func arrive(_ m: UnsafeMutablePointer<Double>) {
    let ends = m + waves, starts = ends + headers.count, far = starts + 2 * headers.count, near = far + chain.count
    for h in headers.indices {
      ends[h] = headers[h].atEnd(m)
      starts[h] = headers[h].atStart(m)
    }
    for c in chain.indices {
      far[c] = chain[c].atEnd(m)
      near[c] = chain[c].atStart(m)
    }
  }
  @inline(__always) func wave(_ m: UnsafeMutablePointer<Double>, _ h: Int) -> Double { m[waves + headers.count + h] }

  /// Lets so much in at every valve, in m³/s, and gives the pressure at 1 m from the mouth, in Pa.
  @inline(__always) mutating func go(_ m: UnsafeMutablePointer<Double>, _ enters: UnsafePointer<Double>) -> Double {
    let n = headers.count, pieces = chain.count, ends = m + waves, starts = ends + n, resists = starts + n, far = resists + n, near = far + pieces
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
    shrinks *= 1 - min(1, first.gas.heat / headers[0].gas.heat)
    let p = (sum - shrinks) / ease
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
      let flow = through(2 * far[c] - 2 * near[c + 1], a.impedance + b.impedance, k)
      chain[c].send(m, start: into, end: far[c] - a.impedance * flow)
      into = near[c + 1] + b.impedance * flow
    }
    let end = mouth.meet(m, far[pieces - 1])
    chain[pieces - 1].send(m, start: into, end: end.back)
    let tail = chain[pieces - 1], s = m + last, change = end.flow - s[0]
    s[0] = end.flow
    s[1] += end.flow * tail.gas.density / Air.rate
    for c in 0..<pieces { chain[c].slide() }
    return Air.density * Air.rate / (4 * .pi) * change + blow(m, end.flow / tail.area)
  }
  private static func friction(_ p: WavePipe) -> Double { wall * p.length / (4 * p.area / .pi).squareRoot() * p.gas.density / (2 * p.area * p.area) }

  /// The jet at the mouth hisses: with the third power of its speed, highest at a fifth of its speed over its width.
  @inline(__always) private func blow(_ m: UnsafeMutablePointer<Double>, _ speed: Double) -> Double {
    let fast = abs(speed), s = m + hiss, k = min(0.9, 2 * .pi * 0.2 * fast / bores[bores.count - 1] / Air.rate)
    s[0] += k * (noise.next(m) - s[0])
    s[1] += k * (s[0] - s[1])
    let x = fast / 100
    return (s[0] - s[1]) * 0.25 * x * x * x
  }
}
