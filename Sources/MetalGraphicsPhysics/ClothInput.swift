import Foundation
import simd

/// All cloths of a world as the shaders take them (Shaders/Cloth.h), one after the other.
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
    var stretch, shear, press, gives, yields, ease, weight, air, calm, grip, thick, layer, unit, billow: Float, spare = (Float(0), Float(0)), wind: R4, groups: U4
  }
  /// One cloth: which of the numbers here are its points, by the order in which they were given, where all its points and triangles lie, and what stays of how it is made.
  struct One {
    let id: UUID, numbers: [Int], points, triangles: Range<Int>, settings: ClothSettings, swings: (threads: Float, bends: Float), unit: Float, groups: U4, settles: Bool
    /// Whether its triangles are so small for how stiff and how light it is that no step would be fine enough: it gives more than its settings say.
    let isSofter: Bool
  }

  private(set) var cloths = [One]()
  private(set) var points = 0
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
  /// What the points weigh that each body holds.
  private(set) var carried = [Int: Float]()

  // MARK: Steps

  /// How long a small step of the bodies is, in seconds.
  let step: Float
  /// Into how many fine steps that is cut, in how many groups they are, and at how many of them it is looked at how the cloth bends.
  private(set) var fine = 1, groups = 1, looks = 1
  /// How far a thread may swing in a fine step, and bending between two looks at it; how long a group is; and the least and the most fine steps.
  private static let swing: Float = 1.8, bow: Float = 0.5, group: Float = 0.25e-3, least = 24, most = 120

  // MARK: What it is made of

  /// Air: N for each square metre and (m/s)², half its density times what a flat thing takes of it.
  private static let air: Float = 0.72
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
    for cloth in all {
      let mesh = ClothMesh(cloth, held: Set(cloth.pins.map(\.point)), most: most)
      add(cloth, mesh, bodies, &behind, &extra, isSofter: mesh.swings.threads > 0.999 * most.threads || mesh.swings.bends > 0.97 * most.bends)
      round = min(round, Self.roundest(cloth, mesh.patches))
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
    fine = min(Self.most, max(Self.least, Int((step * threads / Self.swing).rounded(.up)), Int((step * bent / Self.bow).rounded(.up))))
    looks = min(fine, max(1, Int((step * bent / Self.bow).rounded(.up))))
    groups = min(fine, max(1, Int((step / Self.group).rounded())))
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

  private mutating func add(_ cloth: BodyCloth, _ mesh: ClothMesh, _ bodies: [RigidBody], _ behind: inout [Grain], _ extra: inout [Bend], isSofter: Bool) {
    let own = mesh.patches, point = UInt32(points), tri = UInt32(threads.count), edge = UInt32(edges.count), patch = UInt32(patches.count), mail = tri * 3, number = UInt32(cloths.count)
    // Its threads, by corners, in whole numbers of 16 bits.
    let most = mesh.threads.reduce(Float(0)) { max($0, simd_reduce_max(simd_abs($1.along)), simd_reduce_max(simd_abs($1.across))) }, unit = most / 32760
    func packed(_ v: R3) -> UInt32 { UInt32(UInt16(bitPattern: Int16((v.y / unit).rounded()))) | UInt32(UInt16(bitPattern: Int16((v.z / unit).rounded()))) << 16 }
    for (n, w) in mesh.threads.enumerated() {
      let c = own.corner[n] &+ point
      threads.append(Thread(who: (c.x, c.y, c.z), mail: (0, 0, 0), cut: (packed(w.along), packed(w.across)), area: w.area * w.share, cloth: number))
      tris.append(U4(c, number))
    }
    for (at, a) in mesh.around.enumerated() { withUnsafeMutableBytes(of: &threads[Int(tri) + a.tri].mail) { $0.storeBytes(of: mail + UInt32(at), toByteOffset: 4 * a.corner, as: UInt32.self) } }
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
    let given = cloth.made ?? cloth.points, start = grains.count, across = Self.normals(cloth)
    for (i, from) in own.points.enumerated() {
      let me = point + UInt32(i), first = mesh.starts[i], many = mesh.starts[i + 1] - first
      grains.append(Grain(mass: mesh.mass[i], of: of[i] | number << 20, first: mail + UInt32(first), many: UInt32(many)))
      let speed = (cloth.speeds?[from] ?? .zero) + across[from] * (Self.uneven * (2 * BodySolver.chance(UInt64(from)) - 1))
      state.append(Point(cloth.points[from], speed: mesh.mass[i] > 0 ? speed : .zero))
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
      let b = bodies[body], arm = b.rotation.normalized.inverse.act(cloth.points[pin.point] - b.position)
      pins.append(Pin(x: arm.x, y: arm.y, z: arm.z, body: UInt32(body)))
      grains[start + i].many |= UInt32(pins.count) << 12
      behind.append(Grain(mass: 0, of: point + UInt32(i), first: 0, many: 0))
      carried[body, default: 0] += mass
    }
    cloths.append(One(id: cloth.id, numbers: own.number.map { Int($0) + Int(point) }, points: start..<start + own.points.count, triangles: Int(tri)..<threads.count, settings: cloth.settings,
                      swings: mesh.swings, unit: unit, groups: U4(cloth.group, cloth.mask, 0, 0), settles: cloth.settles > 0, isSofter: isSofter))
    points += own.points.count
  }

  /// Which way each point of a cloth looks as it begins.
  private static func normals(_ cloth: BodyCloth) -> [R3] {
    var all = Array(repeating: R3.zero, count: cloth.points.count)
    for t in cloth.triangles {
      let a = cloth.points[Int(t.x)], n = cross(cloth.points[Int(t.y)] - a, cloth.points[Int(t.z)] - a)
      for i in [t.x, t.y, t.z] { all[Int(i)] += n }
    }
    return all.map { n in
      let size = length(n)
      return size > 1e-20 ? n / size : .zero
    }
  }

  /// A body that holds points weighs as much more as they do, and never so little that they would shake it.
  static func weighed(_ mass: Float, carries: Float) -> Float { mass > 0 && carries > 0 ? min(1e6, max(mass + carries, 3 * carries)) : mass }

  /// What each cloth is made of, for ticks whose small steps are cut in `parts`.
  func fabrics(parts: Int) -> [Fabric] {
    let look = step / Float(parts) / Float(looks)
    return cloths.map { c in
      let s = c.settings, thick = max(s.thickness, ClothSettings.least)
      let calm = min(Self.calm, 0.25 / max(c.swings.bends * c.swings.bends * look, 1e-6)) * look, size = length(s.wind)
      return Fabric(stretch: s.stretch, shear: s.shear, press: ClothMesh.press, gives: ClothMesh.gives, yields: ClothMesh.yields, ease: Self.ease / max(c.swings.threads, 1), weight: s.weight, air: Self.air,
                    calm: calm, grip: s.grip, thick: thick / 2, layer: thick, unit: c.unit, billow: 1 / s.gustSize, wind: R4(s.wind, size > 0 ? s.gusts : 0), groups: c.groups)
    }
  }
}
