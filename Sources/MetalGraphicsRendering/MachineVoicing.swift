import MetalGraphicsMachines
import simd

extension MachineBuild {
  /// How a machine sounds, by its recipe. What that does not say is taken as it usually is, so that every engine is heard.
  /// `at` is where every joint is with all at rest, as the voice has it.
  static func voice(
    _ machine: Machine, _ model: MachineModel, at: [Frame], bodies: [Int], index: [String: Int], slot: (String?) throws -> Int?
  ) throws -> MachineVoice {
    var out = MachineVoice(), exhaust: Exhaust?, inlet: Inlet?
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
      out.engine = .init(
        header: header, pipes: pipes, mouth: exhaust.map { place($0.joint, $0.mouth) } ?? block + [0, -0.2, 0.8],
        silencer: try slot(exhaust?.silencer), end: exhaust.flatMap { e in e.end.map { place(e.joint, $0) } },
        runner: first.runner.map(tube) ?? .init(length: 0.1, bore: first.throat), volume: model.manifold?.volume ?? max(first.plenum, 2e-4),
        throat: inlet.map { .init(length: Double($0.length), bore: Double($0.bore)) } ?? .init(length: 0.1, bore: throat),
        inlet: inlet.map { place($0.joint, $0.mouth) } ?? block + [0, 0.1, -0.4], block: block)
    }
    return out
  }
}
