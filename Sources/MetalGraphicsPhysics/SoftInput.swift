import Foundation
import simd

/// The cloths of a world that are filled, as the shaders take them (Shaders/Soft.h): their boxes and nodes, and how the points of their surfaces hang on these. `ClothInput` has the surfaces.
struct SoftInput {
  struct Cell { var who, mail: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32), fill: Float, body: UInt32 }
  struct Node { var mass: Float, first, many, pin: UInt32, from, till: UInt32 }
  struct Carry { var point: UInt32, by: Float }
  struct Hung { var who: U4, by: R4, mass: Float, first, many: UInt32, deep: Float = 0 }
  struct Flesh { var cut, edge, law, inner: R4 }
  /// One body: which of the numbers here are its nodes and its boxes, and which cloth its surface is.
  struct One {
    let cloth: Int, nodes, cells: Range<Int>, settings: SoftSettings, size: R3
    /// What it weighs, in kg; how fast it swings at most, in 1/s; and how long it takes to forget what it was like, in seconds.
    let weight: Float, swing: Float, fades: Float
  }

  private(set) var bodies = [One]()
  private(set) var cells = [Cell](), nodes = [Node](), carries = [Carry](), skin = [Hung](), pins = [ClothInput.Pin](), held = [UInt32]()
  private(set) var state = [ClothInput.Point]()
  /// Which point of all cloths is the first of these surfaces.
  let first: Int

  /// How far it may swing in a fine step. It could be nearly 2, but a long bar whose steps are 1.8 long blew up.
  static let swing: Float = 1.5

  /// How far into it, as a share of a box, others are still looked for.
  static let reach: Float = 0.3

  init(first: Int) { self.first = first }

  /// How fast a lattice of such boxes swings at most: no lattice swings faster than the fastest of its boxes with the weight that it has itself, and none of these than this, whatever shape it has got into.
  /// What makes it stiffer at first counts too.
  private static func swing(_ s: SoftSettings, _ size: R3) -> Float { 2 * ((3 * s.squeezed + 1.5 * s.damping * s.askew) / s.weight).squareRoot() / simd_reduce_min(size) }

  /// What one more weighs for what touches it, point by point in the order of `points`, which are the numbers of the points of its cloth, and whether something holds all nodes of a point: that body. Negative is the
  /// weight of a point whose nodes are all held. No lattice may swing faster than `most`: one that would is made softer, and it is said whether it was.
  mutating func add(_ cloth: BodyCloth, _ filling: BodyFilling, number: Int, points: [Int], bodies all: [RigidBody], most: Float, carried: inout [Int: ClothInput.Load]) -> (mass: [Float], holders: [Int?], isSofter: Bool) {
    let node = UInt32(nodes.count), cell = cells.count, size = filling.size, box = size.x * size.y * size.z
    var s = filling.settings, own = Self.swing(s, size), isSofter = false
    if own > most { (s.stiffness, own, isSofter) = (s.stiffness * (most / own) * (most / own), most, true) }

    // Boxes, and where what they do to their nodes goes: all that is for one lies side by side.
    var starts = Array(repeating: UInt32(0), count: filling.nodes.count + 1), mass = Array(repeating: Float(0), count: filling.nodes.count), volume: Float = 0
    for (c, fill) in zip(filling.cells, filling.fill) {
      volume += fill * box
      for k in 0..<8 {
        starts[Int(c[k]) + 1] += 1
        mass[Int(c[k])] += fill * box * s.weight / 8
      }
    }
    for i in mass.indices { starts[i + 1] += starts[i] }
    var next = starts
    let mail = UInt32(8 * cell)
    for (c, fill) in zip(filling.cells, filling.fill) {
      var to = SIMD8<UInt32>()
      for k in 0..<8 {
        to[k] = mail + next[Int(c[k])]
        next[Int(c[k])] += 1
      }
      let who = c &+ node
      cells.append(Cell(who: (who[0], who[1], who[2], who[3], who[4], who[5], who[6], who[7]), mail: (to[0], to[1], to[2], to[3], to[4], to[5], to[6], to[7]), fill: fill, body: UInt32(bodies.count)))
    }

    // What holds them. A node of no box, for there may be such, stays where it is.
    var holder = [Int: Int?]()
    for pin in cloth.pins { holder[pin.point] = .some(pin.body) }
    for i in mass.indices {
      var row = Node(mass: mass[i], first: mail + starts[i], many: starts[i + 1] - starts[i], pin: 0, from: 0, till: 0)
      if let held = holder[i] {
        row.mass = -max(mass[i], 1e-9)
        if let body = held {
          let b = all[body], arm = b.rotation.normalized.inverse.act(filling.nodes[i] - b.position)
          pins.append(ClothInput.Pin(x: arm.x, y: arm.y, z: arm.z, body: UInt32(body)))
          self.held.append(node + UInt32(i))
          row.pin = UInt32(pins.count)
          carried[body, default: ClothInput.Load()].add(mass[i], at: arm)
        }
      } else if mass[i] <= 0 { row.mass = -1e-9 }
      nodes.append(row)
      state.append(ClothInput.Point(filling.nodes[i], speed: row.mass > 0 ? filling.speeds?[i] ?? .zero : .zero))
    }

    // How much each node has to do with the surface, and with that what a point of this weighs: so that all of its points together push no node farther than any of them wants to go.
    let mine = points.map { point in Self.joined(filling.joints[point], filling.shares[point]) }
    var sums = Array(repeating: Float(0), count: mass.count), many = Array(repeating: UInt32(0), count: mass.count)
    for (who, by) in mine { for k in 0..<4 where by[k] > 0 { sums[Int(who[k])] += by[k]; many[Int(who[k])] += 1 } }
    var from = UInt32(carries.count)
    for i in mass.indices {
      nodes[Int(node) + i].from = from
      nodes[Int(node) + i].till = from + many[i]
      from += many[i]
    }
    carries += Array(repeating: Carry(point: 0, by: 0), count: Int(from) - carries.count)
    var at = mass.indices.map { nodes[Int(node) + $0].from }, weighs = [Float](), holders = [Int?]()
    for (who, by) in mine {
      let number = UInt32(skin.count)
      var light: Float = 0, body: Int??
      for k in 0..<4 where by[k] > 0 {
        let i = Int(who[k])
        carries[Int(at[i])] = Carry(point: number, by: by[k])
        at[i] += 1
        if let held = holder[i] { body = body == nil || body! == held ? .some(held) : .some(nil) } else if mass[i] > 0 { light += by[k] * sums[i] / mass[i] }
      }
      weighs.append(light > 0 ? 1 / light : -1)
      holders.append(light > 0 ? nil : body ?? nil)
      skin.append(Hung(who: who &+ node, by: by, mass: light > 0 ? 1 / light : 0, first: 0, many: 0))
    }

    let slow = Self.slowest(s, cloth, filling, volume: volume, holder.keys.sorted())
    bodies.append(One(cloth: number, nodes: Int(node)..<nodes.count, cells: cell..<cells.count, settings: s, size: size, weight: volume * s.weight, swing: own, fades: 1 / slow))
    return (weighs, holders, isSofter)
  }
  /// About how fast it swings the slowest, in 1/s: as a lump that is held below, or as a bar or a plate that bends, out from what holds it or from its middle. It loses the most of that.
  private static func slowest(_ s: SoftSettings, _ cloth: BodyCloth, _ filling: BodyFilling, volume: Float, _ held: [Int]) -> Float {
    var area: Float = 0
    for t in cloth.triangles { area += length(cross(cloth.points[Int(t.y)] - cloth.points[Int(t.x)], cloth.points[Int(t.z)] - cloth.points[Int(t.x)])) / 2 }
    let nodes = filling.nodes, count = Float(nodes.count), middle = nodes.reduce(R3.zero) { $0 + $1 / count }, size = cbrt(max(volume, 1e-12))
    // Of what holds it a few are enough to know how far it reaches out.
    let posts = stride(from: 0, to: held.count, by: max(1, held.count / 32)).map { nodes[held[$0]] }, thick = 3 * volume / max(area, 1e-12)
    var far: Float = 0
    for p in nodes { far = max(far, posts.isEmpty ? distance_squared(p, middle) : posts.reduce(Float.infinity) { min($0, distance_squared(p, $1)) }) }
    far = far.squareRoot()
    let lump = 1.6 * (s.askew / s.weight).squareRoot() / size, bends = (posts.isEmpty ? 1.6 : 1) * (s.stiffness / s.weight).squareRoot() * thick / max(far * far, 1e-12)
    return max(min(lump, bends), 0.5)
  }
  /// Where the air's pushes on a point lie, counted from the first point of these surfaces, and how far the body goes on behind it.
  mutating func lay(_ point: Int, first: UInt32, many: UInt32, deep: Float) { (skin[point].first, skin[point].many, skin[point].deep) = (first, many, deep) }

  /// How far behind each point of a closed surface, straight in from it, there is still the body for certain: half as far as its other side is, and no farther than `most`.
  static func depths(_ x: [R3], _ triangles: [SIMD3<UInt32>], most: Float) -> [Float] {
    guard let first = x.first, most > 0 else { return x.map { _ in 0 } }
    let low = x.reduce(first) { simd_min($0, $1) }, high = x.reduce(first) { simd_max($0, $1) }
    var ways = Array(repeating: R3.zero, count: x.count), wide: Float = 0
    for t in triangles {
      let a = x[Int(t.x)], b = x[Int(t.y)], c = x[Int(t.z)], N = cross(b - a, c - a)
      for i in [t.x, t.y, t.z] { ways[Int(i)] += N }
      wide += simd_reduce_max(simd_max(a, simd_max(b, c)) - simd_min(a, simd_min(b, c))) / Float(triangles.count)
    }
    // Cells as large as a triangle, and no smaller than what is looked along, with the triangles that reach into each.
    let cell = max(2 * most, wide, simd_reduce_max(high - low) / 200), many = SIMD3<Int>(((high - low) / cell).rounded(.down)) &+ 1
    @Sendable func cells(_ from: R3, _ to: R3) -> (SIMD3<Int>, SIMD3<Int>) {
      func at(_ p: R3) -> SIMD3<Int> { SIMD3<Int>(((p - low) / cell).rounded(.down)).clamped(lowerBound: .zero, upperBound: many &- 1) }
      return (at(from), at(to))
    }
    func each(_ t: SIMD3<UInt32>, _ work: (Int) -> Void) {
      let a = x[Int(t.x)], b = x[Int(t.y)], c = x[Int(t.z)], (from, to) = cells(simd_min(a, simd_min(b, c)), simd_max(a, simd_max(b, c)))
      for k in from.z...to.z { for j in from.y...to.y { for i in from.x...to.x { work(i + many.x * (j + many.y * k)) } } }
    }
    var starts = Array(repeating: 0, count: many.x * many.y * many.z + 1)
    for t in triangles { each(t) { starts[$0 + 1] += 1 } }
    for i in 1..<starts.count { starts[i] += starts[i - 1] }
    var list = Array(repeating: UInt32(0), count: starts.last!), next = starts
    for (n, t) in triangles.enumerated() {
      each(t) {
        list[next[$0]] = UInt32(n)
        next[$0] += 1
      }
    }
    return ClothMesh.each(x.count) { [starts, list, ways] i in
      let p = x[i], size = length(ways[i])
      guard size > 1e-20 else { return 0 }
      let way = ways[i] / -size, end = p + 2 * most * way, (from, to) = cells(simd_min(p, end), simd_max(p, end))
      var far = 2 * most
      for k in from.z...to.z {
        for j in from.y...to.y {
          for h in from.x...to.x {
            let c = h + many.x * (j + many.y * k)
            for n in list[starts[c]..<starts[c + 1]] {
              let t = triangles[Int(n)]
              if t.x == i || t.y == i || t.z == i { continue }
              let a = x[Int(t.x)], u = x[Int(t.y)] - a, v = x[Int(t.z)] - a, h = cross(way, v), by = dot(u, h)
              guard abs(by) > 1e-20 else { continue }
              let s = p - a, y = dot(s, h) / by, q = cross(s, u), z = dot(way, q) / by, r = dot(v, q) / by
              if y > -1e-4, z > -1e-4, y + z < 1.0001, r > 0 { far = min(far, r) }
            }
          }
        }
      }
      return far / 2
    }
  }

  /// Each node once, and those with no share as one that has some.
  private static func joined(_ who: U4, _ by: R4) -> (U4, R4) {
    var to = U4.zero, share = R4.zero, count = 0
    for k in 0..<4 where by[k] > 0 {
      if let known = (0..<count).first(where: { to[$0] == who[k] }) { share[known] += by[k] } else {
        (to[count], share[count]) = (who[k], by[k])
        count += 1
      }
    }
    for k in count..<4 { to[k] = to[0] }
    return (to, share / simd_reduce_add(share))
  }

  /// What each body is made of, for fine steps that are `h` seconds long.
  func flesh(step h: Float) -> [Flesh] {
    bodies.map { b in
      let s = b.settings, a = b.size, E = s.stiffness, inner = E / (1 - s.thins * s.thins) * 4 / 3, light = (1 / (a.x * a.x) + 1 / (a.y * a.y) + 1 / (a.z * a.z)) / 3
      return Flesh(cut: R4(1 / (4 * a), a.x * a.y * a.z), edge: R4(1 / a, 0), law: R4(s.askew, s.squeezed, s.damping * s.askew, 1 - exp(-h / b.fades)),
                   inner: R4(inner, s.thins * inner, s.askew * 4 / 3 * light, (E + 2 * s.askew) * light / 18))
    }
  }
}
