import simd

/// In which order all that hangs together by joints is solved at once (docs/Physics.md ▸ Joints, all at once).
///
/// Bodies and joints are the nodes of one system of equations, with six numbers each, and every joint is linked to the bodies that it holds. In every round those go that have few links, and none among
/// each other; what one of them was linked to is linked to each other from then on. All that goes in a round is worked out side by side, so a chain of a hundred links takes some ten rounds, not two hundred.
struct LinkPlan {
  /// What goes in a round, and what takes something from that: first the nodes among these, `own` of them, then links. A node takes 36 numbers and its right side, a link 36.
  struct Round: Equatable {
    var nodes = 0..<0, targets = 0..<0, own = 0
    /// The most links that one of its nodes has.
    var most = 0
    /// How many threads what takes something needs: each takes a column of six numbers.
    var columns: Int { 7 * own + 6 * (targets.count - own) }
  }
  private(set) var rounds = [Round]()
  /// The nodes, in the order in which they go: the number of the body or the joint, 1 for a body, and where its links to later ones begin and how many these are.
  private(set) var nodes = [U4]()
  /// The later node of each link.
  private(set) var links = [UInt32]()
  /// The node or the link that takes something, the first of its `takes`, how many these are, and 1 when nothing was there before.
  private(set) var targets = [U4]()
  /// The node that goes, and its links to the row and to the column of what takes from it.
  private(set) var takes = [U4]()
  /// Of each joint its node, the links between it and the first and the second body, or `none`, and in the last number which of these lead from the body to the joint: 1 for the first, 2 for the second.
  private(set) var joints = [U4]()
  /// The node of each body.
  private(set) var bodies = [UInt32]()
  /// Which of all that hangs together each joint is part of, from 0 on.
  private(set) var wholes = [Int]()

  /// Rounds in which little goes on are all done by one group of threads, which waits for itself between them: that takes a fraction of what it takes to begin a kernel for each. From `first` on it takes
  /// away, and it goes back as far as `last`: on the way back even a round that takes much has little to do.
  var group: (first: Int, last: Int) {
    var first = rounds.count
    while first > 0, rounds[first - 1].columns <= 4 * Self.threads, rounds[first - 1].nodes.count <= Self.threads { first -= 1 }
    var last = first
    while last > 0, rounds[last - 1].nodes.count <= Self.threads / 4 { last -= 1 }
    return (first, last)
  }
  /// For the shaders: for each round its first node, how many nodes it has and the most links of one of them; then its first target, how many targets are nodes, and how many targets it has. At the end which rounds the
  /// group does.
  var rows: [U4] {
    rounds.flatMap { [U4(UInt32($0.nodes.lowerBound), UInt32($0.nodes.count), UInt32($0.most), 0), U4(UInt32($0.targets.lowerBound), UInt32($0.own), UInt32($0.targets.count), 0)] }
      + [U4(UInt32(group.first), UInt32(rounds.count), UInt32(group.last), 0)]
  }
  /// How many threads that group has.
  static let threads = 256

  static let none = UInt32.max
  /// How many links something may have when it goes. A net of ropes of 30 by 30 meshes has up to 60.
  static let most = 128

  /// `joints` has the two bodies that each holds, by their number among the `count` that move and have joints, or below 0 for what does not move.
  init(_ joints: [SIMD2<Int32>], bodies count: Int, most: Int = LinkPlan.most) throws {
    // What hangs together.
    var root = Array(0..<count)
    func top(_ i: Int) -> Int {
      var i = i
      while root[i] != i { root[i] = root[root[i]]; i = root[i] }
      return i
    }
    for j in joints where j.x >= 0 && j.y >= 0 { root[top(Int(j.x))] = top(Int(j.y)) }
    var number = [Int32](repeating: -1, count: count), members = [[Int]]()
    for (k, j) in joints.enumerated() {
      let r = top(Int(max(j.x, j.y)))
      if number[r] < 0 { number[r] = Int32(members.count); members.append([]) }
      wholes.append(Int(number[r]))
      members[Int(number[r])].append(k)
    }
    // Those that are joined alike go alike, as a crowd of the same figures does.
    var known = [[SIMD2<Int32>]: Int](), plans = [Whole](), own = [Int32](repeating: -1, count: count)
    let parts = try members.map { list -> (plan: Int, bodies: [Int]) in
      var bodies = [Int]()
      func local(_ i: Int32) -> Int32 {
        guard i >= 0 else { return -1 }
        if own[Int(i)] < 0 { own[Int(i)] = Int32(bodies.count); bodies.append(Int(i)) }
        return own[Int(i)]
      }
      let pairs = list.map { SIMD2(local(joints[$0].x), local(joints[$0].y)) }
      if let k = known[pairs] { return (k, bodies) }
      plans.append(try Whole(bodies: bodies.count, joints: pairs, most: most))
      known[pairs] = plans.count - 1
      return (plans.count - 1, bodies)
    }

    self.joints = Array(repeating: U4(0, Self.none, Self.none, 0), count: joints.count)
    self.bodies = Array(repeating: 0, count: count)
    rounds = Array(repeating: Round(), count: plans.map(\.rounds.count).max() ?? 0)
    // Which number each node gets, and where its links begin.
    var place = parts.map { Array(repeating: 0, count: plans[$0.plan].order.count) }, first = place
    for r in rounds.indices {
      let begin = nodes.count
      for (w, part) in parts.enumerated() where r < plans[part.plan].rounds.count {
        let plan = plans[part.plan]
        for p in plan.rounds[r] {
          let i = Int(plan.order[p]), isBody = i < part.bodies.count, which = isBody ? part.bodies[i] : members[w][i - part.bodies.count]
          if isBody { bodies[which] = UInt32(nodes.count) } else { self.joints[which].x = UInt32(nodes.count) }
          (place[w][p], first[w][p]) = (nodes.count, links.count)
          nodes.append(U4(UInt32(which), isBody ? 1 : 0, UInt32(links.count), UInt32(plan.links[p].count)))
          links += plan.links[p].map { UInt32(plan.later[$0]) }
          rounds[r].most = max(rounds[r].most, plan.links[p].count)
        }
      }
      rounds[r].nodes = begin..<nodes.count
    }
    for (w, part) in parts.enumerated() {
      let plan = plans[part.plan]
      for p in plan.order.indices {
        for (at, x) in plan.links[p].enumerated() {
          links[first[w][p] + at] = UInt32(place[w][Int(plan.later[x])])
          guard plan.given[x] >= 0 else { continue }
          let k = members[w][Int(plan.given[x] / 2)], isBody = Int(plan.order[p]) < part.bodies.count
          if plan.given[x] % 2 == 0 { self.joints[k].y = UInt32(first[w][p] + at) } else { self.joints[k].z = UInt32(first[w][p] + at) }
          if isBody { self.joints[k].w |= plan.given[x] % 2 == 0 ? 1 : 2 }
        }
      }
    }
    for r in rounds.indices {
      let begin = targets.count
      for isLink in [false, true] {
        for (w, part) in parts.enumerated() where r < plans[part.plan].rounds.count {
          let plan = plans[part.plan]
          for t in plan.targets[r] where (t.link >= 0) == isLink {
            targets.append(U4(UInt32(isLink ? first[w][t.node] + t.link : place[w][t.node]), UInt32(takes.count), UInt32(t.takes.count), t.isNew ? 1 : 0))
            for x in t.takes { takes.append(U4(UInt32(place[w][x.node]), UInt32(first[w][x.node] + x.row), UInt32(first[w][x.node] + x.column), 0)) }
          }
        }
        if !isLink { rounds[r].own = targets.count - begin }
      }
      rounds[r].targets = begin..<targets.count
    }
  }

  /// All that hangs together, in numbers of its own: its bodies come first, then its joints. Links are counted from the first one of their node on.
  private struct Whole {
    struct Take { let node, row, column: Int }
    struct Target { let node, link: Int, takes: [Take], isNew: Bool }
    var order = [Int32](), rounds = [Range<Int>]()
    /// Of each that goes where its links are, which later one each leads to, and twice the joint with 1 more for its second body, or below 0 for a link that comes about on the way.
    var links = [Range<Int>](), later = [Int32](), given = [Int32]()
    var targets = [[Target]]()

    init(bodies: Int, joints: [SIMD2<Int32>], most: Int) throws {
      let count = bodies + joints.count
      // A joint has nothing of its own that gives way before one of its bodies is gone.
      var near = [[Int32]](repeating: [], count: count), isReady = (0..<count).map { $0 < bodies }
      for (k, j) in joints.enumerated() {
        for i in [min(j.x, j.y), max(j.x, j.y)] where i >= 0 {
          near[Int(i)].append(Int32(bodies + k))
          near[bodies + k].append(i)
        }
      }
      // Ropes, nets and what is welded all over each want another order, so the one that will take the least time is taken.
      let ways = Self.limits.compactMap { limit in Self.go(near, isReady, most, limit) }
      guard let best = ways.min(by: { $0.cost < $1.cost }) else { throw ComputeError.failed("So many joints hold each other that they cannot be solved at once.") }
      (order, rounds) = (best.order, best.rounds)
      var place = [Int32](repeating: -1, count: count)
      for (p, i) in order.enumerated() { place[Int(i)] = Int32(p) }
      for (p, panel) in best.panels.enumerated() {
        let begin = later.count
        later += panel.map { place[Int($0)] }.sorted()
        links.append(begin..<later.count)
        for q in later[begin...] {
          let i = Int(order[p]), o = Int(order[Int(q)]), body = min(i, o), k = max(i, o) - bodies
          let isGiven = body < bodies && k >= 0 && (Int(joints[k].x) == body || Int(joints[k].y) == body)
          given.append(isGiven ? Int32(2 * k + (Int(joints[k].x) == body ? 0 : 1)) : -1)
        }
      }
      var isThere = given.map { $0 >= 0 }
      for round in rounds {
        var all = [(key: Int, take: Take)]()
        for p in round {
          for x in links[p] { for y in x..<links[p].upperBound {
            let i = Int(later[x]), j = Int(later[y])
            all.append((i == j ? i : (i + 1) * count + j, Take(node: p, row: x - links[p].lowerBound, column: y - links[p].lowerBound)))
          } }
        }
        all.sort { ($0.key, $0.take.node) < ($1.key, $1.take.node) }
        var out = [Target](), at = 0
        while at < all.count {
          let key = all[at].key, end = all[at...].firstIndex { $0.key != key } ?? all.count, takes = all[at..<end].map(\.take)
          at = end
          guard key >= count else { out.append(Target(node: key, link: -1, takes: takes, isNew: false)); continue }
          let node = key / count - 1, own = links[node], x = own.lowerBound + Self.find(Int32(key % count), later[own])
          out.append(Target(node: node, link: x - own.lowerBound, takes: takes, isNew: !isThere[x]))
          isThere[x] = true
        }
        targets.append(out)
      }
    }
    /// Up to how many links what goes in a round may have when the least of all is so many: few of them keep small what is left, more of them make fewer rounds.
    private static let limits: [@Sendable (Int) -> Int] = [{ $0 }, { $0 * 5 / 4 }, { $0 * 3 / 2 }, { $0 + 2 }]
    private struct Way { var order = [Int32](), rounds = [Range<Int>](), panels = [[Int32]](), cost: Float = 0 }
    /// What goes when, round by round, and what each was linked to by then. Nil when something would have too many links.
    private static func go(_ near: [[Int32]], _ isReady: [Bool], _ most: Int, _ limit: (Int) -> Int) -> Way? {
      var near = near, isReady = isReady, there = near.indices.map { Int32($0) }, gone = [Int32](repeating: -1, count: near.count), way = Way()
      while !there.isEmpty {
        let ready = there.filter { isReady[Int($0)] }, least = ready.reduce(Int.max) { min($0, near[Int($1)].count) }, limit = max(2, limit(least)), round = Int32(way.rounds.count)
        guard least <= most else { return nil }
        var taken = [Int32](), takes = 0
        for i in ready.filter({ near[Int($0)].count <= limit }).sorted(by: { (near[Int($0)].count, $0) < (near[Int($1)].count, $1) }) where !near[Int(i)].contains(where: { gone[Int($0)] == round }) {
          gone[Int(i)] = round
          taken.append(i)
        }
        taken.sort()
        way.rounds.append(way.order.count..<way.order.count + taken.count)
        for i in taken {
          let links = near[Int(i)].count
          way.order.append(i)
          way.panels.append(near[Int(i)])
          takes += links * (links + 1) / 2
        }
        // In microseconds on an M4 Max: a round takes so long however little there is to do, and then as long as a group of threads has to go over it.
        way.cost += 2 + min(1.2 * Float(6 * takes) / Float(threads), 4)
        for i in taken {
          let all = near[Int(i)]
          for a in all {
            near[Int(a)] = together(near[Int(a)], all, but: a, i)
            isReady[Int(a)] = true
          }
        }
        there.removeAll { gone[Int($0)] == round }
      }
      return way
    }
    /// Two lists in order as one, without two of their members.
    private static func together(_ a: [Int32], _ b: [Int32], but x: Int32, _ y: Int32) -> [Int32] {
      var all = [Int32](), i = 0, j = 0
      all.reserveCapacity(a.count + b.count)
      while i < a.count || j < b.count {
        let next: Int32
        if j == b.count || (i < a.count && a[i] < b[j]) { next = a[i]; i += 1 } else if i == a.count || b[j] < a[i] { next = b[j]; j += 1 } else { next = a[i]; i += 1; j += 1 }
        if next != x && next != y { all.append(next) }
      }
      return all
    }
    /// Where something is in a list that is in order.
    private static func find(_ x: Int32, _ list: ArraySlice<Int32>) -> Int {
      var low = list.startIndex, high = list.endIndex
      while low < high { let middle = (low + high) / 2; if list[middle] < x { low = middle + 1 } else { high = middle } }
      return low - list.startIndex
    }
  }
}
