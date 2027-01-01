import simd

/// Loose bodies and cloths that hang together by joints and pins, on things that move by themselves and on nothing else. When those are elsewhere at once, as a figure is that begins its walk again,
/// they go along: otherwise what holds them would tear them there in a single tick.
struct BodyTrain {
  /// The numbers of the bodies and the cloths, and which of those that move by themselves hold them.
  private(set) var bodies = [Int](), cloths = [Int](), holders = [Int]()

  /// Those of a world. What ties or groups hold together stays, for that stands on something as well.
  static func all(_ bodies: [RigidBody], ties: [BodyTie], cloths: [BodyCloth], driven: [Int]) -> [BodyTrain] {
    guard !driven.isEmpty, !cloths.isEmpty || bodies.contains(where: { !$0.settings.joints.isEmpty }) else { return [] }
    let numbers = Dictionary(bodies.indices.map { (bodies[$0].id, $0) }) { first, _ in first }, leads = Dictionary(uniqueKeysWithValues: driven.enumerated().map { ($1, $0) }), n = bodies.count
    var of = Array(0..<n + cloths.count), stands = Set<Int>(), held = [(one: Int, lead: Int)]()
    func first(_ i: Int) -> Int {
      var i = i
      while of[i] != i {
        of[i] = of[of[i]]
        i = of[i]
      }
      return i
    }
    /// `b` is nil for a place in the world.
    func hang(_ a: Int, on b: Int?) {
      guard let b else { stands.insert(a); return }
      if b >= n || bodies[b].settings.mass > 0 { of[max(first(a), first(b))] = min(first(a), first(b)) } else if let lead = leads[b] { held.append((a, lead)) } else { stands.insert(a) }
    }
    for (i, body) in bodies.enumerated() {
      if body.settings.bond != nil { stands.insert(i) }
      for joint in body.settings.joints {
        guard let other = numbers[joint.target] else { continue }
        if body.settings.mass > 0 { hang(i, on: other) } else if bodies[other].settings.mass > 0 { hang(other, on: i) }
      }
    }
    for tie in ties { for i in [tie.one, tie.two] { stands.insert(i) } }
    for (k, cloth) in cloths.enumerated() {
      var known = Set<Int>()
      for pin in cloth.pins {
        guard let body = pin.body else { stands.insert(n + k); continue }
        if known.insert(body).inserted { hang(n + k, on: body) }
      }
    }
    let still = Set(stands.map(first))
    var trains = [Int: BodyTrain](), order = [Int]()
    for (one, lead) in held {
      let root = first(one)
      guard !still.contains(root) else { continue }
      if trains[root] == nil { order.append(root) }
      var train = trains[root] ?? BodyTrain()
      if !train.holders.contains(lead) { train.holders.append(lead) }
      trains[root] = train
    }
    for i in of.indices {
      let root = first(i)
      guard trains[root] != nil else { continue }
      if i >= n { trains[root]!.cloths.append(i - n) } else if bodies[i].settings.mass > 0 { trains[root]!.bodies.append(i) }
    }
    return order.map { trains[$0]! }
  }

  /// Puts them where their holders are at the end of a tick, as they hang on them at its beginning, and these too. `state` is what the tick begins with, and `count` how many bodies that has.
  func go(_ from: [BodyPlace], _ to: [BodyPlace], _ driven: [Int], in state: UnsafeMutableRawPointer, of count: Int, _ cloth: ClothInput?) {
    let rows = state.assumingMemoryBound(to: R4.self), one = holders[0], turn = (to[one].rotation.normalized * from[one].rotation.normalized.inverse).normalized
    // Several of them seldom go quite the same way, as two arms do: the middle of them all does.
    let share = 1 / Float(holders.count), was = holders.reduce(R3.zero) { $0 + share * from[$1].position }, now = holders.reduce(R3.zero) { $0 + share * to[$1].position }
    func there(_ p: R3) -> R3 { now + turn.act(p - was) }
    func xyz(_ v: R4) -> R3 { R3(v.x, v.y, v.z) }
    for i in bodies {
      rows[i] = R4(there(xyz(rows[i])), rows[i].w)
      rows[count + i] = (turn * simd_quatf(vector: rows[count + i])).normalized.vector
      for k in 2...3 { rows[k * count + i] = R4(turn.act(xyz(rows[k * count + i])), rows[k * count + i].w) }
    }
    for h in holders {
      rows[driven[h]] = R4(to[h].position, rows[driven[h]].w)
      rows[count + driven[h]] = to[h].rotation.normalized.vector
    }
    guard let cloth else { return }
    let points = (state + 64 * count).assumingMemoryBound(to: ClothInput.Point.self), nodes = (state + 64 * count + ClothRoom.bytes(cloth).nodes).assumingMemoryBound(to: ClothInput.Point.self)
    for k in cloths {
      let one = cloth.cloths[k]
      for i in one.points { points[i] = points[i].moved(to: there(points[i].place), speed: turn.act(points[i].speed)) }
      guard let body = one.soft else { continue }
      for i in cloth.soft!.bodies[body].nodes { nodes[i] = nodes[i].moved(to: there(nodes[i].place), speed: turn.act(nodes[i].speed)) }
    }
  }
}
