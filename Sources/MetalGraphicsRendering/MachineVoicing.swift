import MetalGraphicsMachines
import simd

extension MachineBuild {
  /// How a machine sounds, by its recipe. What that does not say is taken as it usually is, so that every engine is heard.
  /// `at` is where every joint is with all at rest, as the voice has it.
  static func voice(
    _ machine: Machine, _ model: MachineModel, at: [Frame], bodies: [Int], index: [String: Int], slot: (String?) throws -> Int?
  ) throws -> MachineVoice {
    var out = MachineVoice(), exhaust: Exhaust?, inlet: Inlet?, cases = [GearCase]()
    for part in machine.parts {
      switch part {
      case .exhaust(let e):
        guard exhaust == nil else { throw StudioError.invalid("A machine has one Exhaust.") }
        guard !e.pieces.isEmpty, e.pieces.allSatisfy({ $0.length > 0 && $0.bore > 0 && $0.can.map { c in c > 0 } ?? true }) else {
          throw StudioError.invalid("The Exhaust of \(e.joint) needs pieces with a length and a bore.")
        }
        exhaust = e
      case .inlet(let i):
        guard i.length > 0, i.bore > 0 else { throw StudioError.invalid("The Inlet of \(i.joint) needs a length and a bore.") }
        inlet = i
      case .gearCase(let c):
        guard c.size > 0.05, c.size < 20, !cases.contains(where: { $0.name == c.name }) else { throw StudioError.invalid("The GearCase \(c.name) needs a name of its own and a size.") }
        cases.append(c)
      case .frameTubes(let t):
        guard model.chassis != nil else { throw StudioError.invalid("FrameTubes hum in the wind, so they need a Chassis.") }
        guard out.tubes == nil else { throw StudioError.invalid("A machine names its FrameTubes once.") }
        guard t.width > 0.002, t.length > 0 else { throw StudioError.invalid("FrameTubes need a width and a length.") }
        out.tubes = .init(width: Double(t.width), length: Double(t.length))
      default: break
      }
    }
    func place(_ joint: String, _ p: SIMD3<Float>) -> SIMD3<Double> {
      let f = at[index[joint]!]
      return (f.p + f.q.act(p)).double
    }
    let cylinders = model.couplings.compactMap { if case .cylinder(let c) = $0 { c } else { nil } }
    if let first = cylinders.first {
      let block = cylinders.reduce(SIMD3<Double>.zero) { $0 + at[bodies[$1.piston]].p.double } / Double(cylinders.count)
      func tube(_ p: MachinePipe) -> MachineVoice.Tube { .init(length: p.length, bore: 2 * (p.area / .pi).squareRoot()) }
      let header = first.header.map(tube) ?? .init(length: 0.12, bore: first.exhaustSeat)
      let pieces = exhaust?.pieces.map { MachineVoice.Tube(length: Double($0.length), bore: Double($0.bore), can: $0.can.map(Double.init)) }
      let pipes = pieces ?? [.init(length: 0.7, bore: header.bore * 1.15), .init(length: 0.5, bore: header.bore * 1.15, can: header.bore * 2.9)]
      let throat = model.manifold?.throat ?? first.throat
      var mouth: SIMD3<Double> = block + SIMD3<Double>(0, -0.2, 0.8), end: SIMD3<Double>?, way: SIMD3<Double>?
      if let e = exhaust {
        mouth = place(e.joint, e.mouth)
        end = e.end.map { place(e.joint, $0) }
        way = e.way.map { simd_normalize(at[index[e.joint]!].q.act($0)).double }
      }
      let inlets: SIMD3<Double> = inlet.map { place($0.joint, $0.mouth) } ?? block + SIMD3<Double>(0, 0.1, -0.4)
      let front: MachineVoice.Tube = inlet.map { .init(length: Double($0.length), bore: Double($0.bore)) } ?? .init(length: 0.1, bore: throat)
      let runner: MachineVoice.Tube = first.runner.map(tube) ?? .init(length: 0.1, bore: first.throat)
      let volume: Double = model.manifold?.volume ?? max(first.plenum, 2e-4)
      out.engine = .init(
        header: header, pipes: pipes, mouth: mouth, silencer: try slot(exhaust?.silencer), end: end, way: way, runner: runner, volume: volume, throat: front, inlet: inlets,
        block: block)
    }
    out.cases = cases.map { .init($0.name, place: place($0.joint, $0.at), size: Double($0.size), works: []) }
    // What works with teeth, dogs, cones or plates rings in the housing next to it.
    let works = model.couplings.indices.compactMap { i in Self.works(model.couplings[i]).map { (i, $0.reduce(SIMD3<Double>.zero) { $0 + at[bodies[$1]].p.double } / Double($0.count)) } }
    if out.engine == nil, out.cases.isEmpty, !works.isEmpty {
      out.cases = [.init("Gears", place: works.reduce(.zero) { $0 + $1.1 } / Double(works.count), works: [])]
    }
    for (i, p) in works {
      let near = out.cases.indices.min { simd_distance(out.cases[$0].place, p) < simd_distance(out.cases[$1].place, p) }
      if let e = out.engine, near.map({ simd_distance(e.block, p) < simd_distance(out.cases[$0].place, p) }) ?? true { out.engine!.works.append(i) } else { out.cases[near!].works.append(i) }
    }
    out.cases.removeAll { $0.works.isEmpty }
    return out
  }
  /// The bodies between which something of a coupling is heard.
  private static func works(_ c: MachineCoupling) -> [Int]? {
    switch c {
    case .gears(let g): [g.first, g.second]
    case .dogs(let d): [d.gear, d.shaft]
    case .synchro(let s): [s.gear, s.shaft]
    case .clutch(let a, let b, _, _), .pulledClutch(let a, let b, _, _, _): [a, b]
    case .notches(let a, _, _): [a]
    default: nil
    }
  }
}
