import MetalGraphicsNodes
import simd

/// The copies of one object that steps have put on a mesh.
public struct PlacedCopies: Equatable, Sendable {
  /// The name of the object: what the step's setting says.
  public let of: String
  /// In metres, turned as the object that has them but not scaled with it.
  public let places: CopyPlaces
}

/// Where the object that has the steps stands, for those that measure in metres or know which way is up.
public struct GeometryFrame: Equatable, Sendable {
  public let scale: SIMD3<Float>
  public let turn: simd_quatf
  public init(scale: SIMD3<Float> = .one, turn: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) {
    self.scale = scale
    self.turn = turn
  }
  var key: String { "\(scale) \(turn.vector)" }
  /// How long each of the object's axes shows, the longest as 1; nil for an object that is as large along each of them, or flat.
  public var stretch: SIMD3<Float>? {
    let size = simd_abs(scale), most = size.max()
    guard size != SIMD3(repeating: most), size.min() > 1e-6 * most else { return nil }
    return size / most
  }
}

/// What a step that copies has to know of a thing: the box around it, about its own place, at its size and turned as it stands; and how many things one copy shows, with those
/// that stand on it.
public struct CopyExtent: Sendable {
  public let low, high: SIMD3<Float>
  public let things: Int
  public init(low: SIMD3<Float>, high: SIMD3<Float>, things: Int = 1) {
    (self.low, self.high, self.things) = (low, high, things)
  }
}

/// Another object as it is copied: upright as it stands in the scene, and as large.
public struct CopyModel {
  /// Another key for every other shape, size or turn. Where the object is does not matter.
  public let key: String
  /// How it is turned in the scene.
  public let turn: simd_quatf
  public let extent: () throws -> CopyExtent
  public init(key: String, turn: simd_quatf, extent: @escaping () throws -> CopyExtent) {
    self.key = key
    self.turn = turn
    self.extent = extent
  }
  /// From its shape at its size, turned like that, about its own place.
  public init(key: String, turn: simd_quatf, mesh: @escaping () throws -> PolyMesh) {
    self.init(key: key, turn: turn, extent: {
      let made = try mesh()
      guard !made.isEmpty else { throw GeometryFault("There is nothing to copy: the object has no faces.") }
      let box = made.bounds
      return CopyExtent(low: box.min, high: box.max)
    })
  }
}

/// What is copied, with its share, and what a copy needs to know about it.
private struct CopyKind {
  let name: String
  let share: Double
  let turn: simd_quatf
  /// The lowest point, and from there to the highest.
  let foot, height: Float
  /// How many things one copy shows, with those that stand on it.
  let things: Int
}

/// The same number between 0 and 1 for the same copy and use, whatever else changes.
private func random(_ seed: UInt64, _ copy: Int, _ use: UInt64) -> Double {
  Double(PolyID.spread(PolyID.spread(seed &+ use) ^ PolyID.spread(UInt64(copy))) >> 11) / Double(1 << 53)
}

private func turning(_ a: SIMD3<Float>, to b: SIMD3<Float>) -> simd_quatf {
  if dot(a, b) > 0.999_999 { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
  if dot(a, b) < -0.999_999 { return simd_quatf(angle: .pi, axis: normalize(cross(a, abs(a.x) < 0.9 ? [1, 0, 0] : [0, 0, 1]))) }
  return simd_quatf(from: a, to: b)
}

/// How copies stand on the surface: what the settings say, read once for all of them.
private struct CopyStand {
  static let up = SIMD3<Float>(0, 1, 0)
  let seed: UInt64
  /// Another for every step, so that two that copy the same thing give other names.
  let salt: UInt32
  let home: simd_quatf, up: SIMD3<Float>
  let align, sink, tilt, turn, angle, smallest, largest: Float

  init(_ x: OperationInput) {
    seed = PolyID.spread(UInt64(max(0, x.int("seed"))))
    salt = UInt32(truncatingIfNeeded: x.operation)
    home = x.frame.turn.inverse
    up = home.act(Self.up)
    (align, sink, tilt, turn) = (x.float("align"), x.float("sink"), x.radians("tilt"), x.radians("turn"))
    angle = x.node.kind == .copy ? x.radians("angle") : 0
    (smallest, largest) = (x.float("smallest"), x.float("largest"))
  }

  /// Sets copy number `k` with its foot at `point`, where the surface looks along `normal`; `along` is where its x goes, if anywhere.
  func set(_ k: Int, _ kind: CopyKind, _ point: SIMD3<Float>, _ normal: SIMD3<Float>, along: SIMD3<Float>? = nil, in places: inout CopyPlaces) {
    let lean = up * (1 - align) + normal * align
    let axis = length_squared(lean) > 1e-10 ? normalize(lean) : up
    var stand = turning(up, to: axis) * home
    if let along {
      let x = stand.act([1, 0, 0]), flat = along - axis * dot(along, axis)
      if length_squared(flat) > 1e-12 {
        let way = normalize(flat)
        stand = simd_quatf(angle: atan2(dot(cross(x, way), axis), dot(x, way)), axis: axis) * stand
      }
    }
    let leans = Float(random(seed, k, 5)) * tilt, toward = Float(random(seed, k, 6)) * 2 * .pi
    let turns = Float(random(seed, k, 4)) * turn + angle
    stand = stand * simd_quatf(angle: leans, axis: [cos(toward), 0, sin(toward)]) * simd_quatf(angle: turns, axis: CopyStand.up)
    let size = smallest + (largest - smallest) * Float(random(seed, k, 7))
    let rise = (-kind.foot - sink * kind.height) * size
    places.add(point + stand.act(CopyStand.up) * rise, simd_normalize(stand * kind.turn), size: size, name: UInt32(truncatingIfNeeded: k) ^ salt)
  }
}

extension OperationInput {
  static let mostCopies = 1_000_000

  private func kinds() throws -> [CopyKind] {
    let shares = ["with": "share", "second": "secondShare", "third": "thirdShare"]
    var kinds = [CopyKind]()
    for setting in node.kind.others {
      guard let model = models[setting] else { continue }
      let extent = try model.extent()
      let share = node.kind == .scatter ? double(shares[setting]!) : 1
      if share > 0 {
        kinds.append(CopyKind(name: text(setting), share: share, turn: model.turn, foot: extent.low.y, height: extent.high.y - extent.low.y, things: extent.things))
      }
    }
    guard !kinds.isEmpty else { throw GeometryFault(models.isEmpty ? "Choose the object to copy." : "Every share is 0.") }
    return kinds
  }

  private func finished(_ kinds: [CopyKind], _ places: [CopyPlaces]) throws -> [PlacedCopies] {
    let things = zip(kinds, places).reduce(0) { $0 + $1.0.things * $1.1.count }
    guard things <= Self.mostCopies else {
      throw GeometryFault("That would be \(things.grouped) things with those that stand on the copies; the most is \(Self.mostCopies.grouped).")
    }
    return zip(kinds, places).filter { !$0.1.isEmpty }.map { PlacedCopies(of: $0.name, places: $1) }
  }

  // MARK: Scatter

  /// Copies all over the surface, by its area. A larger number only adds some; a least distance takes the first that have room.
  func scattered() throws -> [PlacedCopies] {
    let kinds = try kinds(), stand = CopyStand(self), seed = stand.seed
    let ground = try Ground(mesh, picks["only"], frame.scale, mask(on: .point))
    guard ground.area > 0 else { throw GeometryFault(masks.isEmpty ? "There is no surface to scatter over." : "The mask is 0 everywhere.") }
    let wanted = text("by") == "density" ? double("density") * ground.area : double("number")
    guard wanted <= Double(Self.mostCopies) else { throw GeometryFault("That would be \(Int(min(wanted, 1e15).rounded()).grouped) copies; the most is \(Self.mostCopies.grouped).") }
    let count = Int(wanted.rounded()), apart = float("distance")
    let all = kinds.reduce(0) { $0 + $1.share }
    var places = kinds.map { _ in CopyPlaces() }
    var room = apart > 0 ? Room(apart) : nil
    // On flat ground no more than this fit, however they lie; what is thrown at random fills about half of it.
    let fits = apart > 0 ? ground.area / (Double(apart) * Double(apart) * 0.866) + Double(ground.triangles) : .infinity
    let most = apart > 0 ? 10_000 + 40 * Int(min(Double(count), fits)) : ground.isMasked ? 10_000 + 40 * count : count
    var set = 0, k = 0
    while set < count, k < most {
      if k & 4095 == 0 { try goOn() }
      defer { k += 1 }
      let (point, normal, chance) = ground.place(random(seed, k, 1), random(seed, k, 2), random(seed, k, 3))
      if chance < 1, random(seed, k, 9) >= Double(chance) { continue }
      if room?.take(point) == false { continue }
      var share = random(seed, k, 8) * all, which = 0
      while which < kinds.count - 1, share >= kinds[which].share {
        share -= kinds[which].share
        which += 1
      }
      stand.set(k, kinds[which], point, normal, in: &places[which])
      set += 1
    }
    if set < count { note("Room for \(set.grouped) of \(count.grouped) at this distance.") }
    return try finished(kinds, places)
  }

  // MARK: Copy

  /// One copy at every point, edge or face of the pick.
  func copied() throws -> [PlacedCopies] {
    let kinds = try kinds(), stand = CopyStand(self)
    let scale = frame.scale, out: Float = scale.x * scale.y * scale.z < 0 ? -1 : 1
    let domain: PolyDomain = ["points": .point, "edges": .edge, "faces": .face][text("at")]!
    let topology = PolyTopology(mesh), at = mesh.positions.map { $0 * scale }
    let count = domain == .point ? mesh.pointCount : domain == .edge ? topology.edges.count : mesh.faceCount
    var chosen = picks["only"]?.to(domain, in: mesh, topology).members
    // The mask is the chance of each.
    if let mask = mask(on: domain, topology) { chosen = mask.indices.map { chosen?[$0] ?? true && random(stand.seed, $0, 9) < Double(mask[$0]) } }
    let amount = chosen?.reduce(0) { $0 + ($1 ? 1 : 0) } ?? count
    guard amount > 0 else { throw GeometryFault(masks.isEmpty ? "The pick has no \(text("at"))." : "The mask leaves none of the \(text("at")).") }
    guard amount <= Self.mostCopies else { throw GeometryFault("That would be \(amount.grouped) copies; the most is \(Self.mostCopies.grouped).") }
    // Which way the surface looks there: all the faces around count by their area.
    var normals = Array(repeating: SIMD3<Float>.zero, count: count)
    for f in 0..<mesh.faceCount {
      let range = mesh.face(f), first = at[Int(mesh.corners[range.lowerBound])]
      var n = SIMD3<Float>.zero
      for c in range.lowerBound + 1..<range.upperBound - 1 { n += cross(at[Int(mesh.corners[c])] - first, at[Int(mesh.corners[c + 1])] - first) }
      n *= out
      switch domain {
      case .face: normals[f] = n
      case .edge: for c in range { normals[Int(topology.edgeOf[c])] += n }
      default: for c in range { normals[Int(mesh.corners[c])] += n }
      }
    }
    var places = CopyPlaces()
    for i in 0..<count where chosen?[i] ?? true {
      if i & 4095 == 0 { try goOn() }
      let normal = length_squared(normals[i]) > 0 ? normalize(normals[i]) : stand.up
      var point = SIMD3<Float>.zero, along: SIMD3<Float>?
      switch domain {
      case .edge:
        let e = topology.edges[i], a = at[Int(e.x)], b = at[Int(e.y)]
        (point, along) = ((a + b) / 2, b - a)
      case .face:
        let range = mesh.face(i)
        for c in range { point += at[Int(mesh.corners[c])] }
        point /= Float(range.count)
      default: point = at[i]
      }
      stand.set(i, kinds[0], point, normal, along: along, in: &places)
    }
    return try finished(kinds, [places])
  }
}

/// The triangles of the faces that get copies, to throw at them by their area.
private struct Ground {
  private var corners: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
  private var normals: [SIMD3<Float>] = []
  /// How likely a place is at each corner of a triangle, beside the likeliest there.
  private var chances: [SIMD3<Float>] = []
  /// The area up to the end of each triangle.
  private var ends: [Double] = []
  /// Where to begin the search for each part of the area.
  private var first: [Int32] = []

  /// With a mask, as much of it as the mask leaves.
  let area: Double
  var triangles: Int { corners.count }
  var isMasked: Bool { !chances.isEmpty }

  init(_ mesh: PolyMesh, _ pick: PolyPick?, _ scale: SIMD3<Float>, _ mask: [Float]?) throws {
    let chosen = pick?.to(.face, in: mesh, PolyTopology(mesh)).members
    if let chosen, !chosen.contains(true) { throw GeometryFault("The pick has no faces.") }
    let at = mesh.positions.map { $0 * scale }, out: Float = scale.x * scale.y * scale.z < 0 ? -1 : 1
    var sum = 0.0, left = 0.0
    for f in 0..<mesh.faceCount where chosen?[f] ?? true {
      for t in mesh.triangles(of: f) {
        let a = at[Int(mesh.corners[t.x])], b = at[Int(mesh.corners[t.y])], c = at[Int(mesh.corners[t.z])]
        let n = cross(b - a, c - a), size = length(n)
        guard size > 0 else { continue }
        if let mask {
          let chance = SIMD3<Float>(mask[Int(mesh.corners[t.x])], mask[Int(mesh.corners[t.y])], mask[Int(mesh.corners[t.z])]), most = chance.max()
          guard most > 0 else { continue }
          sum += Double(size * most) / 2
          left += Double(size * chance.sum()) / 6
          chances.append(chance / most)
        } else {
          sum += Double(size) / 2
          left = sum
        }
        corners.append((a, b, c))
        normals.append(n / size * out)
        ends.append(sum)
      }
    }
    area = left
    guard !ends.isEmpty else { return }
    first.reserveCapacity(ends.count + 1)
    var t = 0
    for i in 0...ends.count {
      while t < ends.count - 1, ends[t] <= sum * Double(i) / Double(ends.count) { t += 1 }
      first.append(Int32(t))
    }
  }

  /// A place for three numbers between 0 and 1, the way out of the surface there, and how likely it stays.
  func place(_ u: Double, _ v: Double, _ w: Double) -> (SIMD3<Float>, SIMD3<Float>, Float) {
    let wanted = u * ends.last!
    var t = Int(first[min(Int(u * Double(ends.count)), ends.count - 1)])
    while t < ends.count - 1, ends[t] <= wanted { t += 1 }
    let root = v.squareRoot(), (a, b, c) = corners[t]
    let chance = chances.isEmpty ? 1 : dot(chances[t], [Float(1 - root), Float(root * (1 - w)), Float(root * w)])
    return (a * Float(1 - root) + b * Float(root * (1 - w)) + c * Float(root * w), normals[t], chance)
  }
}

/// Remembers places and says whether another one is far enough from all of them.
private struct Room {
  private let apart: Float
  private var points: [SIMD3<Float>] = [], next: [Int32] = []
  private var heads = Array(repeating: Int32(-1), count: 1024)

  init(_ apart: Float) { self.apart = apart }

  private func cell(_ p: SIMD3<Float>) -> SIMD3<Int64> {
    let c = SIMD3<Double>(p) / Double(apart)
    return SIMD3(Int64(c.x.rounded(.down)), Int64(c.y.rounded(.down)), Int64(c.z.rounded(.down)))
  }
  private func slot(_ c: SIMD3<Int64>) -> Int {
    let h = PolyID.spread(UInt64(bitPattern: c.x) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(bitPattern: c.y) &* 0xC2B2_AE3D_27D4_EB4F ^ UInt64(bitPattern: c.z) &* 0x1656_67B1_9E37_79F9)
    return Int(h & UInt64(heads.count - 1))
  }

  mutating func take(_ p: SIMD3<Float>) -> Bool {
    let home = cell(p)
    for x in -1...1 {
      for y in -1...1 {
        for z in -1...1 {
          var i = heads[slot(home &+ [Int64(x), Int64(y), Int64(z)])]
          while i >= 0 {
            if distance_squared(points[Int(i)], p) < apart * apart { return false }
            i = next[Int(i)]
          }
        }
      }
    }
    if points.count >= heads.count {
      heads = Array(repeating: -1, count: heads.count * 4)
      for (i, q) in points.enumerated() {
        let s = slot(cell(q))
        next[i] = heads[s]
        heads[s] = Int32(i)
      }
    }
    let s = slot(home)
    next.append(heads[s])
    heads[s] = Int32(points.count)
    points.append(p)
    return true
  }
}

extension Int {
  /// 1,234,567
  var grouped: String {
    var digits = String(magnitude), out = ""
    while digits.count > 3 {
      out = "," + digits.suffix(3) + out
      digits.removeLast(3)
    }
    return (self < 0 ? "-" : "") + digits + out
  }
}
