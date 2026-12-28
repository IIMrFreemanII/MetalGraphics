import Foundation
import simd

/// A control's keys, ready to sample: a cubic through every key that never leaves the range of the
/// two keys it runs between. When the keys end where they began the curve also joins itself.
struct ControlCurve: Equatable, Sendable {
  static let seconds: Float = 6
  private let keys: [RigKey]
  private let slopes: [Float]

  /// `joins`: the last key runs on into the first, when it lies at the end of the six seconds and has its value.
  /// `soft`: the curve is level at the first and the last key, so that what it moves starts and stops softly.
  init(_ keys: [RigKey], joins: Bool = true, soft: Bool = false) {
    self.keys = keys
    let runs = zip(keys, keys.dropFirst()).map { a, b in
      (width: b.time - a.time, slope: (b.value - a.value) / (b.time - a.time))
    }
    func joined(_ a: (width: Float, slope: Float), _ b: (width: Float, slope: Float)) -> Float {
      guard a.slope * b.slope > 0 else { return 0 }
      let x = 2 * b.width + a.width
      let y = b.width + 2 * a.width
      return (x + y) / (x / a.slope + y / b.slope)
    }
    guard let first = runs.first, let last = runs.last else {
      slopes = keys.map { _ in 0 }
      return
    }
    var all = [first.slope] + zip(runs, runs.dropFirst()).map(joined) + [last.slope]
    if joins, keys.count > 2, keys[0].value == keys[keys.count - 1].value, keys[0].time == 0,
      keys[keys.count - 1].time == Self.seconds
    {
      all[0] = joined(last, first)
      all[all.count - 1] = all[0]
    }
    if soft {
      all[0] = 0
      all[all.count - 1] = 0
    }
    slopes = all
  }

  func value(_ seconds: Float) -> Float {
    guard let last = keys.last else { return 0 }
    if seconds <= keys[0].time { return keys[0].value }
    if seconds >= last.time { return last.value }
    var low = 0
    var high = keys.count - 1
    while high - low > 1 {
      let mid = (low + high) / 2
      if keys[mid].time <= seconds { low = mid } else { high = mid }
    }
    let a = keys[low]
    let b = keys[high]
    // Exactly level, so that what was held by hand comes back as it was.
    if a.value == b.value, slopes[low] == 0, slopes[high] == 0 { return a.value }
    let width = b.time - a.time
    let t = (seconds - a.time) / width
    let u = 1 - t
    return u * u * ((1 + 2 * t) * a.value + t * width * slopes[low])
      + t * t * ((1 + 2 * u) * b.value - u * width * slopes[high])
  }
}

extension RigControl {
  /// How far a machine's keys may reach, in seconds. It does not repeat after six, as a rig does.
  public static let longest: Float = 600
  /// Keys lie in time order within the six-second timeline, or a machine's, and the control's range.
  public func check(_ keys: [RigKey], machine: Bool = false) throws {
    let end = machine ? Self.longest : ControlCurve.seconds
    guard keys.count <= Int(end * 120) + 1, zip(keys, keys.dropFirst()).allSatisfy({ $0.time < $1.time }),
      keys.allSatisfy({
        (0...end).contains($0.time) && $0.value >= min && $0.value <= max
      })
    else {
      throw StudioError.invalid(
        "Keys of \(id) must be in time order, within 0...\(Int(end)) seconds and \(min)...\(max).")
    }
  }
}

extension AssemblyInstance {
  /// The keys that move a control: none while it is held by hand.
  public func keys(for control: RigControl) -> [RigKey] {
    overrides[control.id] == nil ? keys?[control.id] ?? control.keys ?? [] : []
  }
  /// A control's value at a tick: held by hand, on its keys, or its default, and no less than
  /// another control lets it be.
  public func value(of control: RigControl, at tick: Int) -> Float {
    let value = max(given(control, at: tick), least(of: control, at: tick))
    return control.whole == true ? value.rounded() : value
  }
  /// The value it was given, before what another control allows.
  func given(_ control: RigControl, at tick: Int) -> Float {
    if let held = overrides[control.id] { return held }
    let keys = keys(for: control)
    return keys.isEmpty ? control.value : ControlCurve(keys, joins: definition.machine == nil).value(Float(tick) / 120)
  }
  /// The lowest value a control can have at a tick: its own, or what another control allows there.
  public func least(of control: RigControl, at tick: Int) -> Float {
    guard let limit = control.lowest,
      let other = definition.controls.first(where: { $0.id == limit.control })
    else { return control.min }
    return max(control.min, limit.value(given(other, at: tick)))
  }
  var curves: [(slot: Int, curve: ControlCurve)] {
    definition.controls.enumerated().compactMap { slot, control in
      let keys = keys(for: control)
      return keys.isEmpty ? nil : (slot, ControlCurve(keys, joins: definition.machine == nil))
    }
  }
}

extension AssemblyInstance {
  /// The box around every part shown at the start of the timeline, before the object's own transform.
  public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>)? {
    let root = SceneObject(shape: .cube)
    guard let pose = try? AssemblyPose(self, root: root, still: true) else { return nil }
    pose.evaluate(root.transform, tick: 0)
    var meshes = [UUID: (min: SIMD3<Float>, max: SIMD3<Float>)]()
    var low = SIMD3<Float>(repeating: .infinity)
    var high = -low
    for part in pose.displayedObjects {
      var box = (min: SIMD3<Float>(repeating: -0.5), max: SIMD3<Float>(repeating: 0.5))
      if let mesh = part.mesh {
        box = meshes[mesh.id] ?? mesh.bounds
        meshes[mesh.id] = box
      }
      let matrix = part.transform.matrix
      let center = matrix * SIMD4((box.min + box.max) / 2, 1)
      let half = (box.max - box.min) / 2
      let extent =
        simd_abs(matrix.columns.0) * half.x + simd_abs(matrix.columns.1) * half.y
        + simd_abs(matrix.columns.2) * half.z
      let c = SIMD3(center.x, center.y, center.z)
      let e = SIMD3(extent.x, extent.y, extent.z)
      low = simd_min(low, c - e)
      high = simd_max(high, c + e)
    }
    return low.x <= high.x ? (low, high) : nil
  }
}

extension Link {
  /// Degrees on a hinge, metres on a slide.
  func amount(_ values: [Float], _ tick: Int) -> Float {
    guard let drive else { return limited(0) }
    var value = values[slot]
    if let floor { value = max(value, floor.limit.value(values[floor.slot])) }
    return limited(drive.value(value, at: Float(tick) / 120))
  }
  func limited(_ value: Float) -> Float {
    free ? value : min(limits.y, max(limits.x, value))
  }
  func posed(_ amount: Float) -> Frame {
    guard amount != 0 else { return local }
    if slides { return Frame(p: local.p + local.q.act(axis * amount), q: local.q) }
    return Frame(p: local.p, q: local.q * simd_quatf(angle: amount * (.pi / 180), axis: axis))
  }
}

extension RigPlan {
  struct Aim: Sendable {
    let joint, target: Int
    let axis: V3
    /// The distance to the target in the rest pose.
    let rest: Float
    /// Everything that hangs on the joint and turns with it.
    let descendants: [Int]
    /// The last joint of a stretched skin's chain, which is carried to the target.
    let end: Int?
  }
  struct Stretch: Sendable {
    let aim: Int
    /// The part's own axis that lies along the aim.
    let axis: Int
  }

  mutating func addAim(
    _ joint: String, _ target: String, _ axis: V3, _ stretch: [String], names: [String: Int],
    links: [Link], parts: [Part], partMap: [String: Int], rest: [Frame]
  ) throws {
    guard let i = names[joint], let j = names[target] else {
      throw StudioError.invalid("Unknown aim \(joint) at \(target)")
    }
    guard axis.isFiniteVector, length_squared(axis) > 1e-12, !aims.contains(where: { $0.joint == i })
    else { throw StudioError.invalid("Give \(joint) one aim with a direction") }
    // Links are ordered parents first.
    var moves = Set([i])
    let descendants = links.indices.filter { k in
      guard moves.contains(links[k].parent) else { return false }
      moves.insert(k)
      return true
    }
    guard !moves.contains(j) else {
      throw StudioError.invalid("\(joint) cannot aim at \(target), which moves with it")
    }
    let along = normalize(axis)
    let distance = simd_distance(rest[i].p, rest[j].p)
    var end: Int?
    for id in stretch {
      if let k = partMap[id], let chain = skins[k]?.chain {
        guard end == nil, chain[0] == i else {
          throw StudioError.invalid("The skin \(id) must start at \(joint) to stretch along its aim")
        }
        end = chain.last
        continue
      }
      guard let k = partMap[id], parts[k].parent == joint, stretches[k] == nil, distance > 1e-5 else {
        throw StudioError.invalid("\(id) must be a part of \(joint) to stretch along its aim")
      }
      let own = simd_abs(Frame(parts[k].position, degrees: parts[k].rotation).q.inverse.act(along))
      guard let main = (0..<3).first(where: { own[$0] > 0.9999 }) else {
        throw StudioError.invalid("\(id) must lie along the aim of \(joint) to stretch")
      }
      stretches[k] = Stretch(aim: aims.count, axis: main)
    }
    aims.append(Aim(joint: i, target: j, axis: along, rest: distance, descendants: descendants, end: end))
  }

  /// Turn the aimed joints, in the order they were written, with everything that hangs on them.
  func aim(_ pose: inout [Frame]) {
    for a in aims {
      let origin = pose[a.joint].p
      let span = pose[a.target].p - origin
      guard length_squared(span) > 1e-12 else { continue }
      var from = pose[a.joint].q.act(a.axis)
      let to = normalize(span)
      var ratio: Float = 1
      if let end = a.end {
        let reach = pose[end].p - origin
        guard length_squared(reach) > 1e-12 else { continue }
        from = normalize(reach)
        ratio = length(span) / length(reach)
      }
      let turn: simd_quatf
      if dot(from, to) < -0.99999 {
        let side = abs(from.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)
        turn = simd_quatf(angle: .pi, axis: normalize(cross(from, side)))
      } else {
        turn = simd_quatf(from: from, to: to)
      }
      pose[a.joint].q = simd_normalize(turn * pose[a.joint].q)
      for k in a.descendants {
        var arm = turn.act(pose[k].p - origin)
        if a.end != nil { arm += to * (dot(arm, to) * (ratio - 1)) }
        pose[k] = Frame(p: origin + arm, q: simd_normalize(turn * pose[k].q))
      }
    }
  }

  /// A stretched part's place on its joint, or nil for every other part.
  func stretched(_ part: Int, _ local: Frame, _ size: V3, _ pose: [Frame]) -> (Frame, V3)? {
    guard let s = stretches[part] else { return nil }
    let a = aims[s.aim]
    let ratio = max(1e-4, distance(pose[a.target].p, pose[a.joint].p) / a.rest)
    var size = size
    size[s.axis] *= ratio
    return (Frame(p: local.p + a.axis * (dot(local.p, a.axis) * (ratio - 1)), q: local.q), size)
  }
}
