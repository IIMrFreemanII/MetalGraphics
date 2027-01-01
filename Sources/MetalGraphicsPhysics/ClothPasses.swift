import simd

extension ClothInput {
  /// A rope never touches the cloth that hangs on it where it begins in the middle of that: a curtain is held a little above a cord that sags, and the cord runs through it. It would be pushed to both sides at once, for ever.
  ///
  /// `tags` has the group and the mask of each body as cloth sees them, `links` says what hangs together. Such a link gets a group that nothing else has, and every cloth that it may still touch sees that one too. There are
  /// 32 groups; when more ropes than are left of them run through cloth, some share one, and a cloth goes through the rope of another as well.
  mutating func pass(_ all: [BodyCloth], _ bodies: [RigidBody], _ links: LinkInput, tags: inout [U4]) {
    var whole = [Int: UInt32](), passed = [Int: [Int]]()
    for m in links.members { whole[Int(m.x)] = links.wholes[Int(m.y)] & ~(1 << 31) }
    for (k, cloth) in all.enumerated() {
      let holders = Set(cloth.pins.compactMap { $0.body.flatMap { whole[$0] } })
      if holders.isEmpty { continue }
      for i in Self.through(cloth, whole.keys.filter { holders.contains(whole[$0]!) }.sorted(), bodies) { passed[i, default: []].append(k) }
    }
    let own = cloths.map(\.groups), taken = tags.reduce(0) { $0 | $1.z } | own.reduce(0) { $0 | $1.x }, free = (0..<32).map { UInt32(1) << $0 }.filter { taken & $0 == 0 }
    if passed.isEmpty || free.isEmpty { return }
    struct Kind: Hashable { let group: UInt32, cloths: [Int] }
    var kinds = [Kind: Int]()
    for i in passed.keys.sorted() {
      let kind = Kind(group: tags[i].z, cloths: passed[i]!), number = kinds[kind] ?? kinds.count
      kinds[kind] = number
      tags[i].z = free[number % free.count]
    }
    for k in cloths.indices {
      var sees = own[k].y & taken, not: UInt32 = 0
      for (kind, number) in kinds {
        let bit = free[number % free.count]
        if kind.cloths.contains(k) { not |= bit } else if kind.group & own[k].y != 0 { sees |= bit }
      }
      cloths[k].groups.y = sees & ~not
    }
  }

  /// Which of these capsules lie in the middle of the cloth as the timeline begins: with their axis nearer to it than half of how thick they are. What something holds of it does not count: that touches no joint's body anyway.
  private static func through(_ cloth: BodyCloth, _ links: [Int], _ bodies: [RigidBody]) -> [Int] {
    var all = links.compactMap { i -> (body: Int, core: ShapeCore, near: Float)? in
      guard case .capsule(let r, _) = bodies[i].shape, let core = ShapeCore(bodies[i], isCore: true) else { return nil }
      return (i, core, r / 2)
    }
    // Along the way that they lie farthest apart.
    let places = all.map(\.core.place), wide = places.reduce(places.first ?? .zero, simd_max) - places.reduce(places.first ?? .zero, simd_min)
    let axis = wide.x >= max(wide.y, wide.z) ? 0 : wide.y >= wide.z ? 1 : 2, reach = all.map { $0.core.reach + $0.near }.max() ?? 0
    all.sort { ($0.core.place[axis], $0.body) < ($1.core.place[axis], $1.body) }
    let held = cloth.filling == nil ? Set(cloth.pins.map { UInt32($0.point) }) : []
    var found = Set<Int>()
    for t in cloth.triangles where !held.contains(t.x) && !held.contains(t.y) && !held.contains(t.z) {
      let corners = [cloth.points[Int(t.x)], cloth.points[Int(t.y)], cloth.points[Int(t.z)]], along = corners.map { $0[axis] }
      var first = 0, end = all.count
      while first < end {
        let middle = (first + end) / 2
        if all[middle].core.place[axis] < along.min()! - reach { first = middle + 1 } else { end = middle }
      }
      for link in all[first...].prefix(while: { $0.core.place[axis] <= along.max()! + reach }) where !found.contains(link.body) && ShapeCore(corners, round: link.near).meets(link.core) { found.insert(link.body) }
    }
    return found.sorted()
  }
}
