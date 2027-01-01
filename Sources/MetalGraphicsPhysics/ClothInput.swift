import Foundation
import simd

/// All cloths of a world as the shaders take them (Shaders/Cloth.h), one after the other: first those that hang by their threads, and then those that are filled (`SoftInput`).
struct ClothInput {
  /// A point: where it is, from a coarse place in multiples of 1/64 m, and how fast.
  struct Point {
    private var x, y, z: Float, low: UInt32, u, v, w: Float, high: UInt32
    private static let cell: Float = 64, middle: Int32 = 0x80000
    init(_ place: R3, speed: R3) {
      let whole = (place * Self.cell).rounded(.toNearestOrAwayFromZero), rest = place - whole / Self.cell, c = SIMD3<UInt32>(truncatingIfNeeded: SIMD3<Int32>(whole) &+ Self.middle)
      (x, y, z, u, v, w) = (rest.x, rest.y, rest.z, speed.x, speed.y, speed.z)
      (low, high) = (c.x | c.y << 20, c.y >> 12 | c.z << 8)
    }
    var place: R3 {
      let c = SIMD3<Int32>(truncatingIfNeeded: SIMD3<UInt32>(low & 0xfffff, low >> 20 | (high & 0xff) << 12, high >> 8 & 0xfffff)) &- Self.middle
      return SIMD3<Float>(c) / Self.cell + R3(x, y, z)
    }
    var speed: R3 { R3(u, v, w) }
    /// Where it is, seen from another one.
    func seen(from other: Point) -> R3 {
      func coarse(_ p: Point) -> SIMD3<Int32> { SIMD3(truncatingIfNeeded: SIMD3<UInt32>(p.low & 0xfffff, p.low >> 20 | (p.high & 0xff) << 12, p.high >> 8 & 0xfffff)) }
      return SIMD3<Float>(coarse(self) &- coarse(other)) / Self.cell + (R3(x, y, z) - R3(other.x, other.y, other.z))
    }
    /// It elsewhere, with what it remembers of hard pushes.
    func moved(to place: R3, speed: R3) -> Point {
      var point = Point(place, speed: speed)
      point.high |= high & 0xf000_0000
      return point
    }
  }
  struct Thread { var who, mail: (UInt32, UInt32, UInt32), cut: (UInt32, UInt32), area: Float, cloth: UInt32 }
  struct Grain { var mass: Float, of, first, many: UInt32 }
  struct Bend {
    var next = UInt32.max, count: UInt32 = 0, who: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32), by: (Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0)
    init(_ i: UInt32) { who = (i, i, i, i, i, i) }
    static let most = 6
    mutating func add(_ point: UInt32, _ share: Float) {
      withUnsafeMutableBytes(of: &who) { $0.storeBytes(of: point, toByteOffset: 4 * Int(count), as: UInt32.self) }
      withUnsafeMutableBytes(of: &by) { $0.storeBytes(of: share, toByteOffset: 4 * Int(count), as: Float.self) }
      count += 1
    }
  }
  struct Pin { var x, y, z: Float, body: UInt32 }
  struct Crease { var who: U4, by: R4 }
  struct Fabric {
    var stretch, shear, press, gives, yields, ease, weight, air, calm, grip, thick, layer, unit, billow: Float, also: Float = 0, light: Float = 0, wind: R4, groups: U4
  }
  /// One cloth: which of the numbers here are its points, by the order in which they were given, where all its points and triangles lie, and what stays of how it is made. `soft` says which body it is in
  /// `SoftInput` when it is filled.
  struct One {
    let id: UUID, numbers: [Int], points, triangles: Range<Int>, settings: ClothSettings, swings: (threads: Float, bends: Float), unit: Float, before: BodyCloth.Before?
    /// Its group, its mask, and 1 when it is filled.
    var groups: U4
    /// Whether its triangles are so small for how stiff and how light it is that no step would be fine enough: it gives more than its settings say.
    let isSofter: Bool
    var soft: Int?
    /// What it is blown up with, and which it is in `GasInput`.
    var gas: ClothGas?, blown: Int?
    /// How fast it swings by that at most, in 1/s: `swings` has it too. And what its points weigh, and how much of that is for the gas in it: this is known only when it is blown up.
    var breathes: Float = 0, weighs: Float = 0, filled: Float = 0
    var isBlowing: Bool { if case .blows = before { true } else { false } }
  }

  var cloths = [One]()
  /// How many points all have, and how many of them those that are not filled.
  private(set) var points = 0, own = 0
  private(set) var threads = [Thread](), tris = [U4](), edges = [SIMD2<UInt32>](), patches = [ClothPatches.Patch](), corners = [UInt32]()
  private(set) var grains = [Grain](), bends = [Bend](), pins = [Pin]()
  /// What was not made flat, and for each point where in `creased` those of its creases begin, and there which it is and which of its four points, in the lowest two bits.
  private(set) var creases = [Crease](), creased = [UInt32]()
  /// Where each point was made, three numbers each.
  private(set) var made = [Float]()
  private(set) var state = [Point]()
  /// Whether something loose holds a point: such a point goes where that went, after it.
  private(set) var hangsOnLoose = false
  /// Whether anything can come between its points: something with edges and corners, or so small that its round side bends away over the length of a triangle.
  private(set) var meetsSharp = false
  /// What the points weigh that a body holds, and how hard they are to turn around each of its axes, in kg·m²: a light link with a wide patch of cloth turns as slowly as that does.
  struct Load {
    private(set) var mass: Float = 0, turns = R3.zero
    mutating func add(_ more: Float, at arm: R3) {
      mass += more
      turns += more * (R3(repeating: length_squared(arm)) - arm * arm)
    }
  }
  private(set) var carried = [Int: Load]()
  /// Nil when nothing is filled.
  private(set) var soft: SoftInput?
  /// Nil when nothing is blown up.
  private(set) var gas: GasInput?
  /// How many rows what pulls at the points takes: one for each corner of a triangle, and a second one behind that where gas pushes at it.
  private(set) var mails = 0

  // MARK: Steps

  /// How long a small step of the bodies is, in seconds.
  let step: Float
  /// Into how many fine steps that is cut, in how many groups they are, and at how many of them it is looked at how the cloth bends.
  private(set) var fine = 1, groups = 1, looks = 1
  /// How far a thread may swing in a fine step, and bending between two looks at it; how long a group is; and the least and the most fine steps.
  /// What is only soft does with less than cloth: nothing of it is as light.
  private static let swing: Float = 1.8, bow: Float = 0.5, group: Float = 0.25e-3, least = 24, enough = 8, most = 120

  // MARK: What it is made of

  /// Air: N for each square metre and (m/s)², half its density times what a flat thing takes of it.
  /// Something filled or blown up meets it with each of its sides by itself.
  private static let air: Float = 0.72
  /// Two sheets that lay on each other when they were sewn together are blown up from so many layers more apart, each of them to its side, and count as made so far apart: else they would be thrown
  /// apart as it begins, and be let through each other near the seam later, as neighbours are.
  private static let apart: (begins: Float, made: Float) = (0.6, 6)
  /// How stiff a thread is that is pushed together where gas pushes the cloth out: there it lies in folds much finer than its triangles, and next to nothing holds against that.
  private static let folds: Float = 0.05
  /// How fast each point begins at most, across the cloth, one way or the other by its number, in m/s. No cloth is quite flat: one that hangs in an upright plane by its side would stand there like
  /// a board for ever, for nothing would ever push it out of that.
  private static let uneven: Float = 0.001
  /// How much of its stiffness slows a thread down, as a share of how fast it swings, and what slows bending, in seconds.
  private static let ease: Float = 0.1, calm: Float = 0.005

  init(_ all: [BodyCloth], _ bodies: [RigidBody], steps: Int) throws {
    guard all.count <= BodyCloth.cloths, all.reduce(0, { $0 + $1.points.count }) <= BodyCloth.most, all.reduce(0, { $0 + $1.triangles.count }) <= BodyCloth.most else {
      throw ComputeError.failed("All cloths of a scene together can have \(BodyCloth.most) points at most.")
    }
    for cloth in all { try cloth.check(bodies: bodies.count) }
    step = BodySolver.tick / Float(steps)
    let most = (threads: Self.swing * Float(Self.most) / step, bends: Self.bow * Float(Self.most) / step)
    var behind = [Grain](), extra = [Bend](), round = Float.infinity
    var order = [Int]()
    for (k, cloth) in all.enumerated() where cloth.filling == nil {
      let filled = cloth.gas.map { Self.filled * GasInput.weight($0, abs(cloth.size.room)) } ?? 0, cloth = Self.blown(cloth, filled), mesh = ClothMesh(cloth, held: Set(cloth.pins.map(\.point)), most: most)
      add(cloth, mesh, number: UInt32(k), bodies, &behind, &extra, isSofter: mesh.swings.threads > 0.999 * most.threads || mesh.swings.bends > 0.97 * most.bends, filled: filled)
      round = min(round, Self.roundest(cloth, mesh.patches))
      order.append(k)
    }
    own = points
    if order.count < all.count {
      var soft = SoftInput(first: points)
      for (k, cloth) in all.enumerated() {
        guard let filling = cloth.filling else { continue }
        round = min(round, Self.roundest(cloth, add(cloth, filling, number: k, bodies, &behind, &soft)))
        order.append(k)
      }
      self.soft = soft
      cloths = zip(order, cloths).sorted { $0.0 < $1.0 }.map(\.1)
    }
    meetsSharp = bodies.contains { body in
      switch body.shape {
      case .plane: false
      case .sphere(let r), .capsule(let r, _): r < round
      default: true
      }
    }
    hangsOnLoose = carried.keys.contains { bodies[$0].settings.mass > 0 }
    // The numbers of the rows behind the first of each point are known only now.
    let first = UInt32(bends.count)
    for i in bends.indices where bends[i].next != .max { bends[i].next += first }
    for i in extra.indices where extra[i].next != .max { extra[i].next += first }
    bends += extra
    grains += behind
    crease()
    let threads = cloths.map(\.swings.threads).max() ?? 0, bent = cloths.map(\.swings.bends).max() ?? 0
    let wobbles = soft?.bodies.map(\.swing).max() ?? 0
    fine = min(Self.most, max(own > 0 ? Self.least : Self.enough, Int((step * threads / Self.swing).rounded(.up)), Int((step * bent / Self.bow).rounded(.up)), Int((step * wobbles / SoftInput.swing).rounded(.up))))
    looks = min(fine, max(1, Int((step * bent / Self.bow).rounded(.up))))
    groups = min(fine, max(1, Int((step / Self.group).rounded())))
    for (k, cloth) in all.enumerated() where cloth.gas != nil {
      var gases = gas ?? GasInput()
      let one = cloths[k].triangles, number = gases.cloths.count, first = cloths[k].points.lowerBound
      cloths[k].blown = number
      gases.parts += stride(from: one.lowerBound, to: one.upperBound, by: 32).map { U4(UInt32(number), UInt32($0), UInt32(min(32, one.upperBound - $0)), $0 == one.lowerBound ? 1 : 0) }
      gases.cloths.append(k)
      // Later worlds learn how much is in it when it is blown up (`BodySolver.begin`).
      if case .blows(let seconds) = cloth.before { gases.gases.append(GasInput.opens(cloth.gas!, cloth.size, seconds: seconds, weight: cloths[k].settings.weight, first: first)) } else { gases.gases.append(.init(first: first)) }
      gas = gases
    }
  }

  // MARK: Gas

  /// It is known to weigh at least so much of what it would with the room that it is drawn with.
  private static let filled: Float = 0.8
  /// As it was made: one that is drawn full had threads so much shorter that it is as large as it is drawn when they are stretched, but weighs as much. What is in it goes wherever that goes, and so does
  /// some of the air around it: this counts as weight of the cloth. What that air weighs the air lifts besides (`Breath.told`).
  private static func blown(_ cloth: BodyCloth, _ filled: Float) -> BodyCloth {
    guard let gas = cloth.gas else { return cloth }
    let size = cloth.size
    var cloth = cloth, surface = size.surface
    if let made = cloth.made { surface = max(ClothGas.surface(cloth.triangles.lazy.map { SIMD3(Int($0.x), Int($0.y), Int($0.z)) }) { made[$0] }, 1e-12) } else {
      let far = size.stretched(cloth.settings, gas), from = cloth.points[0]
      cloth.made = cloth.points.map { ($0 - from) / far }
      cloth.settings.weight *= far * far
      surface /= far * far
    }
    cloth.settings.weight += filled / surface
    return cloth
  }
  /// How a cloth breathes whose points are there, by their numbers here, when they weigh `heavier` times what is known.
  private func breath(_ points: Range<Int>, _ triangles: Range<Int>, heavier: Float = 1, _ point: (Int) -> Point) -> GasInput.Breath {
    let from = point(points.lowerBound)
    return GasInput.Breath(triangles.map { SIMD3(Int(tris[$0].x), Int(tris[$0].y), Int(tris[$0].z)) &- points.lowerBound }, points: points.count, { point(points.lowerBound + $0).seen(from: from) },
                           mass: { grains[points.lowerBound + $0].mass * heavier })
  }
  /// How much room a cloth has whose points are there, in m³.
  func room(of one: One, _ point: (Int) -> Point) -> Float {
    let from = point(one.points.lowerBound)
    return Float(abs(ClothGas.room(tris[one.triangles].lazy.map { SIMD3(Int($0.x), Int($0.y), Int($0.z)) }) { point($0).seen(from: from) }))
  }
  /// What the GPU is told of the gas in a cloth whose points are there and that had so much room when its valve was shut, and how many times as heavy its points are as was known before.
  func shut(_ one: One, room: Float, _ point: (Int) -> Point) -> (gas: GasInput.Gas, heavier: Float) {
    // What the threads leave of what the fine steps bear.
    let h = step / Float(fine), all = Self.swing / h, left = max(all * all - one.swings.threads * one.swings.threads + one.breathes * one.breathes, 0.05 * all * all).squareRoot()
    let heavier = (one.weighs - one.filled + GasInput.weight(one.gas!, room)) / one.weighs
    return (breath(one.points, one.triangles, heavier: heavier, point).told(one.gas!, shut: room, fine: h, most: left, first: one.points.lowerBound), heavier)
  }

  /// Which creases each point has to do with.
  private mutating func crease() {
    guard !creases.isEmpty else { return }
    var starts = Array(repeating: UInt32(0), count: points + 1)
    for c in creases { for k in 0..<4 { starts[Int(c.who[k]) + 1] += 1 } }
    for i in 0..<points { starts[i + 1] += starts[i] }
    var list = Array(repeating: UInt32(0), count: 4 * creases.count), next = starts
    for (n, c) in creases.enumerated() {
      for k in 0..<4 {
        list[Int(next[Int(c.who[k])])] = UInt32(4 * n + k)
        next[Int(c.who[k])] += 1
      }
    }
    creased = starts.map { $0 + UInt32(points) + 1 } + list
  }

  /// The radius from which on a ball stands out so little between the points of a cloth that these alone are held off it, with some room for how far it is stretched (`bodyClothSharp`).
  private static func roundest(_ cloth: BodyCloth, _ own: ClothPatches) -> Float {
    let made = cloth.made ?? cloth.points
    var longest: Float = 0
    for e in own.edges {
      let a = Int(own.points[Int(e.x)]), b = Int(own.points[Int(e.y)])
      longest = max(longest, distance_squared(cloth.points[a], cloth.points[b]), distance_squared(made[a], made[b]))
    }
    return 2 * longest / (4 * max(cloth.settings.thickness, ClothSettings.least) / 2)
  }

  private mutating func add(_ cloth: BodyCloth, _ mesh: ClothMesh, number: UInt32, _ bodies: [RigidBody], _ behind: inout [Grain], _ extra: inout [Bend], isSofter: Bool, filled: Float) {
    let own = mesh.patches, point = UInt32(points), tri = UInt32(threads.count), mail = UInt32(mails), rows = cloth.gas == nil ? 1 : 2
    // Its threads, by corners, in whole numbers of 16 bits.
    let most = mesh.threads.reduce(Float(0)) { max($0, simd_reduce_max(simd_abs($1.along)), simd_reduce_max(simd_abs($1.across))) }, unit = most / 32760
    func packed(_ v: R3) -> UInt32 { UInt32(UInt16(bitPattern: Int16((v.y / unit).rounded()))) | UInt32(UInt16(bitPattern: Int16((v.z / unit).rounded()))) << 16 }
    for (n, w) in mesh.threads.enumerated() {
      let c = own.corner[n] &+ point
      threads.append(Thread(who: (c.x, c.y, c.z), mail: (0, 0, 0), cut: (packed(w.along), packed(w.across)), area: w.area * w.share, cloth: number))
      tris.append(U4(c, number))
    }
    let of = add(own, mesh.around, first: Int(tri), rows: rows)
    let start = grains.count, across = Self.normals(cloth.points, cloth.triangles)
    var given = cloth.made ?? cloth.points, begins = cloth.points
    if cloth.gas != nil {
      let layer = max(cloth.settings.thickness, ClothSettings.least)
      given = zip(given, Self.normals(given, cloth.triangles)).map { $0 + $1 * (Self.apart.made * layer) }
      if case .blows = cloth.before { begins = zip(begins, across).map { $0 + $1 * (Self.apart.begins * layer) } }
    }
    for (i, from) in own.points.enumerated() {
      let me = point + UInt32(i), first = rows * mesh.starts[i], many = rows * mesh.starts[i + 1] - first
      grains.append(Grain(mass: mesh.mass[i], of: of[i] | number << 20, first: mail + UInt32(first), many: UInt32(many)))
      let speed = (cloth.speeds?[from] ?? .zero) + across[from] * (Self.uneven * (2 * BodySolver.chance(UInt64(from)) - 1))
      state.append(Point(begins[from], speed: mesh.mass[i] > 0 ? speed : .zero))
      made += [given[from].x, given[from].y, given[from].z]
      var row = Bend(me), rows = [Bend]()
      for o in mesh.bends.others[mesh.bends.folds[i]..<mesh.bends.folds[i + 1]] {
        if Int(row.count) == Bend.most {
          rows.append(row)
          row = Bend(me)
        }
        row.add(o.point + point, o.by)
      }
      rows.append(row)
      // The first of them lies at the number of the point, the others behind those of all points: each says where the next is.
      for k in rows.indices.dropLast() { rows[k].next = UInt32(extra.count + k) }
      bends.append(rows[0])
      extra += rows.dropFirst()
    }
    creases += mesh.bends.creases.map { Crease(who: $0.who &+ point, by: $0.by) }
    for pin in cloth.pins {
      let i = Int(own.number[pin.point]), mass = mesh.mass[i]
      grains[start + i].mass = -mass
      state[start + i] = Point(cloth.points[pin.point], speed: .zero)
      guard let body = pin.body else { continue }
      carried[body, default: Load()].add(mass, at: hold(start + i, cloth.points[pin.point], by: body, bodies, &behind))
    }
    let all = start..<start + own.points.count
    var swings = mesh.swings, breathes: Float = 0
    if let gas = cloth.gas, cloth.before == nil || cloth.before == .settles {
      breathes = breath(all, Int(tri)..<threads.count) { state[$0] }.swing(gas)
      swings.threads = (swings.threads * swings.threads + breathes * breathes).squareRoot()
    }
    cloths.append(One(id: cloth.id, numbers: own.number.map { Int($0) + Int(point) }, points: all, triangles: Int(tri)..<threads.count, settings: cloth.settings,
                      swings: swings, unit: unit, before: cloth.before, groups: U4(cloth.group, cloth.mask, 0, 0), isSofter: isSofter, gas: cloth.gas, breathes: breathes, weighs: mesh.mass.reduce(0, +), filled: filled))
    points += own.points.count
  }

  /// A body holds a point where that is as the timeline begins: so far from its middle.
  private mutating func hold(_ point: Int, _ place: R3, by body: Int, _ bodies: [RigidBody], _ behind: inout [Grain]) -> R3 {
    let b = bodies[body], arm = b.rotation.normalized.inverse.act(place - b.position)
    pins.append(Pin(x: arm.x, y: arm.y, z: arm.z, body: UInt32(body)))
    grains[point].many |= UInt32(pins.count) << 12
    behind.append(Grain(mass: 0, of: UInt32(point), first: 0, many: 0))
    return arm
  }
  /// Puts the patches of a cloth behind those of the others, whose triangles are there already from `first` on, and says which patch each of its points belongs to.
  private mutating func add(_ own: ClothPatches, _ around: [(tri: Int, corner: Int)], first: Int, rows: Int = 1) -> [UInt32] {
    let point = UInt32(points), tri = UInt32(first), edge = UInt32(edges.count), patch = UInt32(patches.count)
    for (at, a) in around.enumerated() { withUnsafeMutableBytes(of: &threads[first + a.tri].mail) { $0.storeBytes(of: UInt32(mails + rows * at), toByteOffset: 4 * a.corner, as: UInt32.self) } }
    mails += rows * around.count
    edges += own.edges.map { $0 &+ point }
    corners += own.corners.map { $0 == ClothPatches.none ? $0 : $0 + point }
    var of = Array(repeating: patch, count: own.points.count)
    for (k, p) in own.list.enumerated() {
      var p = p
      for i in p.point..<p.point + (p.counts >> 8 & 0xff) { of[Int(i)] = patch + UInt32(k) }
      p.tri += tri
      p.point += point
      p.edge += edge
      withUnsafeMutableBytes(of: &p.near) { bytes in for i in 0..<ClothPatches.near { let o = bytes.load(fromByteOffset: 4 * i, as: UInt32.self); if o != .max { bytes.storeBytes(of: o + patch, toByteOffset: 4 * i, as: UInt32.self) } } }
      patches.append(p)
    }
    return of
  }

  /// One that is filled: for whatever touches it, and for the air, its surface is a cloth whose threads never pull. Its points go where the nodes of the filling go.
  private mutating func add(_ cloth: BodyCloth, _ filling: BodyFilling, number: Int, _ bodies: [RigidBody], _ behind: inout [Grain], _ soft: inout SoftInput) -> ClothPatches {
    let made = cloth.made ?? cloth.points, own = ClothPatches(made, cloth.triangles), first = threads.count, start = points, mail = UInt32(mails)
    let (starts, around) = ClothMesh.around(own.corner.map { SIMD3(Int($0.x), Int($0.y), Int($0.z)) }, own.points.count)
    let hung = soft.add(cloth, filling, number: number, points: own.points, bodies: bodies, most: SoftInput.swing * Float(Self.most) / step, carried: &carried)
    var area: Float = 0
    for c in own.corner {
      let a = made[own.points[Int(c.x)]], size = length(cross(made[own.points[Int(c.y)]] - a, made[own.points[Int(c.z)]] - a)) / 2, who = c &+ UInt32(start)
      threads.append(Thread(who: (who.x, who.y, who.z), mail: (0, 0, 0), cut: (0, 0), area: size, cloth: UInt32(number)))
      tris.append(U4(who, UInt32(number)))
      area += size
    }
    let of = add(own, around, first: first), before = soft.skin.count - own.points.count, deep = SoftInput.depths(own.points.map { made[$0] }, own.corner, most: SoftInput.reach * simd_reduce_min(filling.size))
    for (i, from) in own.points.enumerated() {
      let hangs = soft.skin[before + i], nodes = (0..<4).map { soft.state[Int(hangs.who[$0])] }
      let place = (0..<4).reduce(R3.zero) { $0 + hangs.by[$1] * nodes[$1].place }, speed = (0..<4).reduce(R3.zero) { $0 + hangs.by[$1] * nodes[$1].speed }
      grains.append(Grain(mass: hung.mass[i], of: of[i] | UInt32(number) << 20, first: mail + UInt32(starts[i]), many: UInt32(starts[i + 1] - starts[i])))
      soft.lay(before + i, first: mail + UInt32(starts[i]), many: UInt32(starts[i + 1] - starts[i]), deep: deep[i])
      state.append(Point(place, speed: speed))
      self.made += [made[from].x, made[from].y, made[from].z]
      if let body = hung.holders[i] { hold(start + i, place, by: body, bodies, &behind) }
    }
    points += own.points.count
    let one = soft.bodies.last!
    cloths.append(One(id: cloth.id, numbers: own.number.map { Int($0) + start }, points: start..<points, triangles: first..<threads.count, settings: Self.skin(cloth.settings, one, area: area), swings: (0, 0), unit: 0,
                      before: cloth.before, groups: U4(cloth.group, cloth.mask, 1, 0), isSofter: hung.isSofter, soft: soft.bodies.count - 1))
    return own
  }
  /// What is told of the surface of something filled: its friction, and what it weighs, so that the air never turns it back.
  private static func skin(_ settings: ClothSettings, _ body: SoftInput.One, area: Float) -> ClothSettings {
    var s = settings
    (s.grip, s.weight) = (body.settings.grip, body.weight / max(area, 1e-9))
    return s
  }

  /// Which way each point of a cloth looks.
  private static func normals(_ x: [R3], _ triangles: [SIMD3<UInt32>]) -> [R3] {
    var all = Array(repeating: R3.zero, count: x.count)
    for t in triangles {
      let a = x[Int(t.x)], n = cross(x[Int(t.y)] - a, x[Int(t.z)] - a)
      for i in [t.x, t.y, t.z] { all[Int(i)] += n }
    }
    return all.map { n in
      let size = length(n)
      return size > 1e-20 ? n / size : .zero
    }
  }

  /// A body that holds points weighs as much more as they do, and never so little that they would shake it. It is twice as hard to turn as they are, and as it is by itself with that weight: then whatever it does, going and turning
  /// at once, no spring of the cloth can move it faster than it could move the points alone, and a fine step that is short enough for those is so for it.
  static func weighed(_ mass: Float, carries: Float) -> Float { mass > 0 && carries > 0 ? min(1e6, max(mass + carries, 3 * carries)) : mass }
  static func turning(_ carries: Load) -> R3 { 2 * carries.turns }

  /// What each cloth is made of, for ticks whose small steps are cut in `parts`.
  func fabrics(parts: Int) -> [Fabric] {
    let look = step / Float(parts) / Float(looks)
    return cloths.map { c in
      let s = c.settings, thick = max(s.thickness, ClothSettings.least)
      let calm = min(Self.calm, 0.25 / max(c.swings.bends * c.swings.bends * look, 1e-6)) * look, size = length(s.wind)
      if c.soft != nil {
        return Fabric(stretch: 0, shear: 0, press: ClothMesh.press, gives: 0, yields: ClothMesh.yields, ease: 0, weight: s.weight, air: Self.air / 2, calm: 0, grip: s.grip, thick: thick / 2, layer: thick, unit: 0,
                      billow: 1 / s.gustSize, also: SoftInput.reach * simd_reduce_min(soft!.bodies[c.soft!].size), light: 1 / soft!.bodies[c.soft!].weight, wind: R4(s.wind, size > 0 ? s.gusts : 0), groups: c.groups)
      }
      return Fabric(stretch: s.stretch, shear: s.shear, press: c.gas == nil ? ClothMesh.press : Self.folds, gives: c.isBlowing ? 0 : ClothMesh.gives, yields: ClothMesh.yields, ease: Self.ease / max(c.swings.threads, 1), weight: s.weight,
                    air: c.gas == nil ? Self.air : Self.air / 2,
                    calm: calm, grip: s.grip, thick: thick / 2, layer: thick, unit: c.unit, billow: 1 / s.gustSize, wind: R4(s.wind, size > 0 ? s.gusts : 0), groups: c.groups)
    }
  }
}
