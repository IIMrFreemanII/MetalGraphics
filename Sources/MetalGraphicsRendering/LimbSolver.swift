import Foundation
import simd

/// What pulling a hand or a foot came to: the values that bring it nearest to the place asked for,
/// and how far off it stays.
public struct LimbReach: Equatable, Sendable {
  public var values: [String: Float]
  /// Where the pulled point is with those values, in the assembly's own space.
  public var point: SIMD3<Float>
  /// In metres: 0 within the solver's tolerance when the place can be reached.
  public var miss: Float
}

/// Inverse kinematics on an assembly's own controls: which values bring a joint or a socket to a
/// place. It starts from the values the limb has and moves them no more than it must, so a limb
/// pulled along a path follows it without jumping. Limits hold, those linked to another control too.
///
/// Damped least squares on the hinges and slides between the root and the point: a few rounds of a
/// 3 × 3 system, microseconds for an arm.
public struct LimbSolver {
  /// Where a place counts as reached.
  public static let tolerance: Float = 1e-4

  private let links: [Link]
  /// The links from the root to the point, in that order.
  private let chain: [Int]
  private let slots: [Int]
  private let controls: [RigControl]
  private let seconds: Float
  private let tick: Int
  private var values: [Float]
  /// The control that keeps the point's own turn, and its link.
  private let level: (slot: Int, link: Int)?

  /// The point is `tip`, a joint or a socket of `instance` in its pose at `tick`; `controls` are the
  /// ones that may change, in the order the limb has them. `level` names a control of the point's own
  /// joint that turns against the others, so that a foot keeps its sole as it was.
  public init(_ instance: AssemblyInstance, tip: String, controls ids: [String], level: String? = nil, at tick: Int) throws {
    let definition = instance.definition
    guard let end = definition.frameIndex[tip] else { throw StudioError.invalid("Unknown joint \(tip)") }
    func slot(_ id: String) throws -> Int {
      guard let i = definition.controls.firstIndex(where: { $0.id == id }) else { throw StudioError.invalid("Unknown control \(id)") }
      return i
    }
    let links = definition.links
    self.links = links
    controls = definition.controls
    var chain = [end]
    while links[chain[chain.count - 1]].parent >= 0 { chain.append(links[chain[chain.count - 1]].parent) }
    chain.reverse()
    self.chain = chain
    slots = try ids.map(slot)
    self.tick = tick
    seconds = Float(tick) / 120
    values = definition.controls.map { instance.value(of: $0, at: tick) }
    if let level {
      let i = try slot(level)
      guard let link = chain.last(where: { links[$0].drive != nil && links[$0].slot == i && !links[$0].slides }) else {
        throw StudioError.invalid("\(level) does not turn \(tip)")
      }
      self.level = (i, link)
    } else {
      self.level = nil
    }
  }

  private struct Hinge {
    var link: Int
    var frame: Frame
    /// Before its own turn.
    var axis: V3
  }

  /// The chain in the pose the values give: every driven link where it stands, and the point.
  private func pose(_ values: [Float], _ hinges: inout [Hinge]) -> Frame {
    hinges.removeAll(keepingCapacity: true)
    var frame = Frame(p: .zero, q: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))
    for i in chain {
      let link = links[i]
      if link.drive != nil {
        let base = frame.child(link.local)
        hinges.append(Hinge(link: i, frame: base, axis: base.q.act(link.axis)))
      }
      frame = frame.child(link.posed(link.amount(values, tick)))
    }
    return frame
  }

  private func least(_ slot: Int, _ values: [Float]) -> Float {
    guard let limit = controls[slot].lowest, let other = controls.firstIndex(where: { $0.id == limit.control }) else { return controls[slot].min }
    return max(controls[slot].min, limit.value(values[other]))
  }

  /// Rounds of least squares from the values given, each no farther from the target than the last, and
  /// none that takes the point off its leash.
  private func approach(
    _ target: V3, from start: [Float], unit: Float, rounds: Int, leash: (at: V3, length: Float)?
  ) -> (values: [Float], tip: V3, miss: Float) {
    var values = start
    var hinges = [Hinge]()
    var tip = pose(values, &hinges).p
    var miss = simd_distance(tip, target)
    var damping: Float = 1e-3
    var columns = [V3](repeating: .zero, count: slots.count)
    var scratch = hinges
    for _ in 0..<rounds where miss > Self.tolerance {
      let tipNow = pose(values, &hinges).p
      func column(_ slot: Int) -> V3 {
        var sum = V3.zero
        for h in hinges where links[h.link].slot == slot {
          let link = links[h.link], gain = link.drive!.gain
          sum += link.slides ? h.axis * gain : cross(h.axis, tipNow - h.frame.p) * (gain * .pi / 180)
        }
        return sum
      }
      for (k, slot) in slots.enumerated() { columns[k] = column(slot) }
      // A control at its linked limit goes with the one that sets the limit.
      var held = [Bool](repeating: false, count: slots.count)
      var best = values
      var bestMiss = miss
      var bestTip = tip
      for _ in 0...slots.count {
        var system = simd_float3x3(diagonal: V3(repeating: damping * unit * unit))
        var pull = columns
        var follows = [Bool](repeating: false, count: slots.count)
        for (k, slot) in slots.enumerated() where held[k] {
          pull[k] = .zero
          guard let limit = controls[slot].lowest, let other = slots.firstIndex(where: { controls[$0].id == limit.control }), !held[other] else { continue }
          let line = limit.line(values[slots[other]])
          if abs(values[slot] - line.value) < 1e-3 {
            pull[other] += columns[k] * line.slope
            follows[k] = true
          }
        }
        for c in pull { system += simd_float3x3(c * c.x, c * c.y, c * c.z) }
        let force = system.inverse * (target - tipNow)
        var next = values
        for (k, slot) in slots.enumerated() where !held[k] {
          let room = (controls[slot].max - controls[slot].min) * 0.25
          next[slot] += min(room, max(-room, dot(pull[k], force)))
        }
        for (k, slot) in slots.enumerated() where follows[k] { next[slot] = least(slot, next) }
        var stopped = false
        for (k, slot) in slots.enumerated() {
          let kept = min(controls[slot].max, max(least(slot, next), next[slot]))
          if kept != next[slot] {
            if !held[k], abs(kept - next[slot]) > 1e-4 { held[k] = true; stopped = true }
            next[slot] = kept
          }
        }
        let there = pose(next, &scratch).p
        let off = simd_distance(there, target)
        if off < bestMiss, leash.map({ simd_distance(there, $0.at) <= $0.length }) ?? true { (best, bestMiss, bestTip) = (next, off, there) }
        if !stopped { break }
      }
      if bestMiss < miss - 1e-6 {
        (values, miss, tip) = (best, bestMiss, bestTip)
        damping = max(1e-5, damping * 0.4)
      } else {
        damping *= 6
        if damping > 50 { break }
      }
    }
    return (values, tip, miss)
  }

  /// The values that bring the point nearest to `target`, a place in the assembly's own space. Asked
  /// for once, it looks through the whole range of the controls when the way there from the pose the
  /// limb has ends short of it.
  ///
  /// `moved` is for a drag, which asks again and again: how far the place is from the one asked for
  /// before. The limb then follows in proportion. One that was left behind, out of reach, catches up
  /// over the next steps instead of leaping to a pose that is suddenly possible.
  public func reach(_ target: SIMD3<Float>, moved: Float? = nil, rounds: Int = 40) -> LimbReach {
    let start = values
    var hinges = [Hinge]()
    let rest = pose(values, &hinges)
    let size = max(hinges.first.map { simd_distance($0.frame.p, rest.p) } ?? 1, 1e-3)
    // A degree's worth of travel at the limb's length: what the damping is measured in.
    let unit = size * .pi / 180
    let leash = moved.map { (at: rest.p, length: 2 * $0 + size * 0.03) }
    var (values, tip, miss) = approach(target, from: values, unit: unit, rounds: rounds, leash: leash)
    if miss > Self.tolerance, rounds > 0 {
      // A limb held straight has no way to come nearer along itself: every joint only turns it aside.
      // So each in turn is bent a little first, and the best of what follows is kept. A drag goes only a
      // small step that way at a time, or an arm would flip over to a far pose that comes nearer.
      let from = values, step = size * 0.04
      let near = moved != nil && miss > step ? tip + normalize(target - tip) * step : target
      for slot in slots {
        for side: Float in [1, -1] {
          var bent = values
          bent[slot] += (controls[slot].max - controls[slot].min) * 0.06 * side
          bent[slot] = min(controls[slot].max, max(least(slot, bent), bent[slot]))
          guard abs(bent[slot] - values[slot]) > 0.01 else { continue }
          var next = approach(near, from: bent, unit: unit, rounds: rounds, leash: leash.map { ($0.at, max($0.length, step * 1.5)) })
          next.miss = simd_distance(next.tip, target)
          guard next.miss < miss - max(2e-4, miss * 0.005) else { continue }
          // The bend itself may be more than the point is allowed to move.
          if let leash, simd_distance(next.tip, leash.at) > max(leash.length, step * 1.5) { continue }
          if moved != nil, slots.contains(where: { abs(next.values[$0] - from[$0]) > 45 }) { continue }
          (values, tip, miss) = next
        }
        if miss <= Self.tolerance { break }
      }
    }
    if moved == nil, miss > Self.tolerance, rounds > 0 {
      // Out of reach from here, or caught at a limit on the way. Asked for once, the limb may take any
      // pose, so it is also tried from others spread over what its controls allow.
      var seed = [Int](repeating: 0, count: slots.count)
      search: while true {
        var other = values
        for (k, slot) in slots.enumerated() { other[slot] = controls[slot].min + (controls[slot].max - controls[slot].min) * (0.1 + 0.8 / 3 * Float(seed[k])) }
        for slot in slots { other[slot] = max(least(slot, other), other[slot]) }
        let next = approach(target, from: other, unit: unit, rounds: rounds, leash: nil)
        if next.miss < miss - max(2e-4, miss * 0.005) { (values, tip, miss) = next }
        var k = 0
        while true {
          if k == seed.count || miss <= Self.tolerance { break search }
          seed[k] += 1
          if seed[k] < 4 { break }
          seed[k] = 0
          k += 1
        }
      }
    }
    if moved != nil, miss > 1e-3 {
      // An arm held straight out would turn about itself to come next to no nearer.
      let most = slots.map { abs(values[$0] - start[$0]) }.max() ?? 0
      // Four degrees, and four more for each that the point itself goes round.
      let room = 4 + 4 * simd_distance(tip, rest.p) / unit
      if most > room {
        let all = values
        var part = room / most
        // On the way from one pose to the other the point may swing out farther than either is.
        for _ in 0..<6 {
          for slot in slots { values[slot] = start[slot] + (all[slot] - start[slot]) * part }
          for slot in slots { values[slot] = max(least(slot, values), values[slot]) }
          tip = pose(values, &hinges).p
          if simd_distance(tip, rest.p) <= leash!.length { break }
          part /= 2
        }
        miss = simd_distance(tip, target)
      }
    }
    var changed = slots
    if let level {
      changed.append(level.slot)
      values[level.slot] = levelled(level, values, as: rest.q)
      tip = pose(values, &hinges).p
      miss = simd_distance(tip, target)
    }
    return LimbReach(
      values: Dictionary(changed.map { (controls[$0].id, values[$0]) }, uniquingKeysWith: { a, _ in a }), point: tip, miss: miss)
  }

  /// The value that turns the point nearest to `turn`, the turn it had.
  private func levelled(_ level: (slot: Int, link: Int), _ values: [Float], as turn: simd_quatf) -> Float {
    var hinges = [Hinge]()
    let end = pose(values, &hinges)
    let link = links[level.link], drive = link.drive!
    guard let base = hinges.first(where: { $0.link == level.link })?.frame, drive.gain != 0 else { return values[level.slot] }
    let own = simd_quatf(angle: link.amount(values, tick) * .pi / 180, axis: link.axis)
    // What the hinge carries as it is, from its own turn on to the point.
    let after = own.inverse * base.q.inverse * end.q
    let wanted = base.q.inverse * turn * after.inverse
    let angle = 2 * atan2(dot(wanted.imag, link.axis), wanted.real) * 180 / .pi
    let near = angle > 180 ? angle - 360 : angle < -180 ? angle + 360 : angle
    let value = (link.limited(near) - drive.value(0, at: seconds)) / drive.gain
    return min(controls[level.slot].max, max(least(level.slot, values), value))
  }
}
