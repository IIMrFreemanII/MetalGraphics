import Foundation
import simd

struct SkinWeight: Codable, Sendable, Equatable {
  var joints: SIMD4<UInt32>
  var factors: SIMD4<Float>
  var bulge: Float
  init(_ first: Int, _ second: Int, _ t: Float, _ amount: Float = 0) {
    joints = [UInt32(first), UInt32(second), 0, 0]
    factors = [1 - t, t, 0, 0]
    bulge = amount
  }
  init(_ joints: SIMD4<UInt32>, _ factors: SIMD4<Float>, _ amount: Float) { (self.joints, self.factors, bulge) = (joints, factors, amount) }
  /// Of something that its joints do not only turn, but stretch, squeeze and push askew: light falls on it by how its surface lies then. It takes nothing of an inflation.
  init(squashed joints: SIMD4<UInt32>, _ factors: SIMD4<Float>) { (self.joints, self.factors, bulge) = (joints, factors, Self.squashed) }
  /// What stands in place of `bulge` for one like that, or less: `SQUASHED` in Studio.metal, and in `Places.cu` of the renderer for other GPUs.
  static let squashed: Float = -1e9
}
struct SkinMatrix: Sendable, Equatable {
  var x, y, z, t: SIMD4<Float>
  init(_ matrix: simd_float4x4, _ inflation: Float = 0, _ shift: V3 = .zero) {
    (x, y, z, t) = matrix.columns
    t.w = inflation
    x.w = shift.x
    y.w = shift.y
    z.w = shift.z
  }
  func rotate(_ p: V3) -> V3 {
    let r = x * p.x + y * p.y + z * p.z
    return [r.x, r.y, r.z]
  }
}

/// Transient palettes never enter a scene file. The rest mesh retains its immutable ID.
public struct VertexMotion: Equatable, Sendable {
  let weights: [SkinWeight]
  let matrices: [SkinMatrix]
  var paintID: UUID? = nil
  var walkerCount: Int? = nil
  var walkers: Int { walkerCount ?? 1 }
  public var count: Int { weights.count * walkers }
  /// For a renderer elsewhere, which moves the points itself: with what each point of the mesh goes, four joints and their shares, and how much of a joint's
  /// inflation it takes along its normal; at or below -1e9 it takes none, and its normal goes by the cofactor of the four matrices together.
  public var skin: (joints: [SIMD4<UInt32>], shares: [SIMD4<Float>], bulges: [Float]) { (weights.map(\.joints), weights.map(\.factors), weights.map(\.bulge)) }
  /// The joints' matrices, column by column. The w of the first three is a shift for a point that takes all of the inflation, and that of the last the inflation.
  public var joints: [simd_float4x4] { matrices.map { simd_float4x4($0.x, $0.y, $0.z, $0.t) } }

  /// Where vertex `dst` of the moved mesh is, and its normal, not yet of unit length: what the
  /// `poseSkin` kernel works out. Vertices of a second walker follow those of the first.
  func vertex(_ dst: Int, of mesh: SceneMesh) -> (position: V3, normal: V3) {
    let i = dst % mesh.positions.count
    let base = dst / mesh.positions.count * 12
    let w = weights[i]
    if w.bulge <= SkinWeight.squashed { return squashed(mesh.positions[i], mesh.normals[i], w, base) }
    var position = V3.zero, normal = V3.zero
    for j in 0..<4 where w.factors[j] > 0 {
      let mat = matrices[base + Int(w.joints[j])]
      let p = mesh.positions[i] + mesh.normals[i] * (w.bulge * mat.t.w)
      position +=
        (mat.rotate(p) + V3(mat.t.x, mat.t.y, mat.t.z) + V3(mat.x.w, mat.y.w, mat.z.w) * w.bulge) * w.factors[j]
      normal += mat.rotate(mesh.normals[i]) * w.factors[j]
    }
    return (position, normal)
  }
  private func squashed(_ p: V3, _ n: V3, _ w: SkinWeight, _ base: Int) -> (position: V3, normal: V3) {
    var x = SIMD4<Float>.zero, y = x, z = x, t = x
    for j in 0..<4 where w.factors[j] > 0 {
      let m = matrices[base + Int(w.joints[j])], share = w.factors[j]
      x += m.x * share
      y += m.y * share
      z += m.z * share
      t += m.t * share
    }
    let to = x * p.x + y * p.y + z * p.z + t, a = V3(x.x, x.y, x.z), b = V3(y.x, y.y, y.z), c = V3(z.x, z.y, z.z)
    return ([to.x, to.y, to.z], cross(b, c) * n.x + cross(c, a) * n.y + cross(a, b) * n.z)
  }
}
extension SceneObject {
  public mutating func freezeDeformation() throws {
    guard let d = deformation, let m = mesh else { return }
    guard d.weights.count == m.positions.count else {
      throw StudioError.invalid("Invalid skin size")
    }
    var positions = [V3](repeating: .zero, count: d.count)
    var normals = positions
    var uv = m.uv
    var indices = m.indices
    if d.walkers > 1 {
      uv.reserveCapacity(d.count)
      indices.reserveCapacity(m.indices.count * d.walkers)
      for k in 1..<d.walkers {
        let offset = UInt32(k * m.positions.count)
        for coord in m.uv { uv.append([coord.x, (Float(k % 8) + 0.5) / 8]) }
        for index in m.indices { indices.append(index + offset) }
      }
    }
    for dst in positions.indices {
      let (position, n) = d.vertex(dst, of: m)
      positions[dst] = position
      normals[dst] = length_squared(n) > 1e-10 ? normalize(n) : m.normals[dst % m.positions.count]
    }
    let inner = Array(repeatElement(m.inner, count: d.walkers).joined())
    mesh = try SceneMesh(positions: positions, normals: normals, uv: uv, indices: indices, inner: inner, uv2: d.walkers > 1 ? [] : m.uv2, colors: d.walkers > 1 ? [] : m.colors)
    deformation = nil
  }
}

struct RigPlan: Sendable {
  struct Reach: Sendable {
    let chain: [Int], tip: Int, target: V3, controls: [Int], mix: Int
  }
  struct Motor: Sendable {
    let joint, flex, extend, load: Int
    let origin, insertion: V3
    let force: Float
  }
  struct Body: Sendable {
    let hips: Int, feet: [Int], push: Int, mass: Float
  }
  struct Skin: Sendable {
    let chain: [Int], radius: Float
    var paintID: UUID?
    var signature: UInt64 = 0
    var weights = [SkinWeight]()
  }
  var profiles = [AnatomyProfile]()
  var authoredAnatomy = false
  var radii = [Float]()
  var reaches = [Reach](), motors = [Motor](), body: Body?
  var skins = [Int: Skin](), sheets = [ClothPattern]()
  /// Applied to the finished pose, so they need no simulation.
  var aims = [Aim](), stretches = [Int: Stretch]()
  /// What controls do to the points of some parts. It needs no simulation either.
  var shapes = [Int: [ShapeDrive]]()
  /// What controls set of the materials of some parts, by the names of the nodes.
  var looks = [Int: [String: DriveSum]]()
  var empty: Bool {
    !authoredAnatomy && reaches.isEmpty && motors.isEmpty && body == nil && skins.isEmpty
      && sheets.isEmpty
  }
  init(
    _ ops: [RigOperator], _ names: [String: Int], _ links: [Link], _ controls: [String: Int],
    _ parts: [Part], _ rest: [Frame]
  ) throws {
    guard ops.count <= 128 else { throw StudioError.invalid("Too many motion operators") }
    func lookup(_ s: String, _ map: [String: Int]) throws -> Int {
      guard let i = map[s] else { throw StudioError.invalid("Unknown motion binding \(s)") }
      return i
    }
    func joint(_ s: String) throws -> Int { try lookup(s, names) }
    func control(_ s: String) throws -> Int { try lookup(s, controls) }
    /// The drives of a shape or a look, checked.
    func sum(_ by: [Drive], _ times: [Drive], _ within: ClosedRange<Float>?, _ what: String) throws -> DriveSum {
      guard !by.isEmpty, by.count <= 8, times.count <= 8, abs(within?.lowerBound ?? 0) <= 10000, abs(within?.upperBound ?? 0) <= 10000,
        (by + times).allSatisfy({ d in
          [d.gain, d.offset, d.amplitude, d.cycles, d.phase, d.rate ?? 0].allSatisfy { abs($0) <= 10000 }
        })
      else { throw StudioError.invalid("Invalid drive or limits of \(what)") }
      return DriveSum(by: try by.map { (try control($0.control), $0) }, times: try times.map { (try control($0.control), $0) }, within: within)
    }
    func needsHinge(_ what: String, _ i: Int) -> StudioError {
      .invalid("\(what) needs hinges; \(names.first { $0.value == i }?.key ?? "a joint") slides")
    }
    let partMap = Dictionary(
      uniqueKeysWithValues: parts.enumerated().map { ($0.element.id, $0.offset) })
    radii = links.map { link in min(0.095, max(0.036, length(link.local.p) * 0.28)) }
    var layers = [Int: AnatomyProfile]()
    var bound = Set<Int>()
    var simulated = 0
    var pointing = [(String, String, V3, [String])]()
    for op in ops {
      switch op {
      case .reach(let start, let tip, let t, let x, let y, let z, let blend):
        let first = try joint(start)
        let last = try joint(tip)
        var n = links[last].parent
        var chain = [Int]()
        while n >= 0 && chain.count < 24 {
          chain.append(n)
          if n == first { break }
          n = links[n].parent
        }
        guard chain.last == first, t.isFiniteVector, simd_abs(t).max() < 10000, reaches.count < 16
        else { throw StudioError.invalid("Invalid IK chain") }
        if let i = chain.first(where: { links[$0].slides }) { throw needsHinge("Reach", i) }
        reaches.append(
          try Reach(
            chain: chain, tip: last, target: t,
            controls: [x, y, z].map { try $0.map(control) ?? -1 }, mix: control(blend)))
      case .muscle(let j, let f, let e, let l, let a, let b, let force):
        let i = try joint(j)
        if links[i].slides { throw needsHinge("A muscle", i) }
        guard !motors.contains(where: { $0.joint == i }), a.isFiniteVector, b.isFiniteVector,
          length(a) < 10, length(b) < 10, length(b) > 0.001, force > 0, force <= 10000
        else { throw StudioError.invalid("Invalid muscle attachments") }
        motors.append(
          try Motor(
            joint: i, flex: control(f), extend: control(e), load: control(l), origin: a,
            insertion: b, force: force))
      case .anatomy(let name, let b, let m, let f, let a, let s, let sliding):
        let i = try joint(name)
        if links[i].slides { throw needsHinge("Anatomy", i) }
        guard links[i].parent >= 0, layers[i] == nil,
          [b, m, f, a, s].allSatisfy({ (0.00001...2).contains($0) }), (0...1).contains(sliding)
        else { throw StudioError.invalid("Invalid anatomical dimensions or frame") }
        layers[i] = AnatomyProfile(b, m, f, a, s, sliding)
        authoredAnatomy = true
      case .collider(let name, let radius):
        let i = try joint(name)
        guard (0.001...10).contains(radius), bound.insert(i).inserted else {
          throw StudioError.invalid("Duplicate or invalid collider")
        }
        radii[i] = radius
      case .balance(let hips, let feet, let push, let mass):
        let h = try joint(hips)
        if let i = links.firstIndex(where: \.slides) { throw needsHinge("Balance", i) }
        let f = try feet.map(joint)
        guard body == nil, mass >= 1, mass <= 1000, links[h].parent < 0,
          links.filter({ $0.parent < 0 }).count == 1, (2...8).contains(f.count),
          Set(f).count == f.count, !f.contains(h)
        else { throw StudioError.invalid("Balance needs a single hip root and distinct feet") }
        body = try Body(hips: h, feet: f, push: control(push), mass: mass)
      case .skin(let part, let nodes, let radius):
        let i = try lookup(part, partMap)
        let chain = try nodes.map(joint)
        guard case .mesh(let key) = parts[i].shape, !key.hasPrefix("@surface/"), skins[i] == nil,
          (2...32).contains(chain.count), radius > 0, radius <= 10, parts[i].size == .one,
          parts[i].position == .zero, parts[i].rotation == .zero,
          zip(chain, chain.dropFirst()).allSatisfy({
            links[$1].parent == $0 && distance(rest[$1].p, rest[$0].p) > 1e-5
          })
        else { throw StudioError.invalid("Skin needs a connected chain and a rest-space mesh") }
        skins[i] = Skin(chain: chain, radius: radius)
      case .aim(let name, let target, let axis, let stretch):
        // A skin it stretches may be written after it.
        pointing.append((name, target, axis, stretch))
      case .shape(let shape, let part, let by, let times, let within, let about, let side):
        let i = try lookup(part, partMap)
        guard case .mesh(let key) = parts[i].shape, !key.hasPrefix("@surface/") else {
          throw StudioError.invalid("\(part) needs a mesh to take the shape \(shape).")
        }
        let amount = try sum(by, times, within, "the shape \(shape) of \(part)")
        guard about.map({ $0.center.isFiniteVector && $0.axis.isFiniteVector && length_squared($0.axis) > 1e-12 }) ?? true,
          side.map({ $0.way.isFiniteVector && length_squared($0.way) > 1e-12 && (0...1000).contains($0.blend) }) ?? true
        else { throw StudioError.invalid("Invalid line or side of the shape \(shape) of \(part)") }
        shapes[i, default: []].append(ShapeDrive(name: shape, sum: amount, about: about, side: side))
      case .look(let name, let part, let by, let times, let within):
        let i = try lookup(part, partMap)
        guard !name.isEmpty, name.utf8.count <= 48 else { throw StudioError.invalid("Invalid name of a look of \(part)") }
        guard looks[i]?[name] == nil else { throw StudioError.invalid("The look \(name) of \(part) is set twice.") }
        looks[i, default: [:]][name] = try sum(by, times, within, "the look \(name) of \(part)")
      case .drape(
        let id, let key, let offset, let width, let height, let cols, let rows, let wind, _,
        let groom):
        guard (2...64).contains(cols), (2...64).contains(rows), width >= 0.001, width < 10,
          height >= 0.001, height < 10, offset.isFiniteVector, length(offset) < 10
        else { throw StudioError.invalid("Invalid cloth or groom dimensions") }
        simulated += cols * rows
        guard simulated <= 8192 else {
          throw StudioError.invalid("Simulation particle budget exceeded")
        }
        sheets.append(
          try ClothPattern(
            id, lookup(id, partMap), joint(key), offset, width, height, cols, rows, control(wind),
            groom))
      }
    }
    if let i = shapes.keys.first(where: { skins[$0] != nil }) {
      throw StudioError.invalid("\(parts[i].id) is a skin over joints, which cannot take shapes as well.")
    }
    for (name, target, axis, stretch) in pointing {
      try addAim(
        name, target, axis, stretch, names: names, links: links, parts: parts, partMap: partMap,
        rest: rest)
    }
    profiles = links.indices.map { layers[$0] ?? AnatomyProfile(radius: radii[$0]) }
    for (i, p) in layers where !bound.contains(i) { radii[i] = p.radius }
  }
  func binding(_ meshes: [SceneMesh?], _ rest: [Frame]) throws -> Self {
    var result = self
    var total = 0
    for (i, var skin) in skins {
      guard let mesh = meshes[i], mesh.copies == nil else {
        throw StudioError.invalid("Skin requires a single mesh")
      }
      total += mesh.positions.count
      guard total <= 1_000_000 else { throw StudioError.invalid("Too many skinned vertices") }
      let path = skin.chain.map { rest[$0].p }
      skin.signature = mesh.indices.reduce(UInt64(mesh.positions.count)) {
        ($0 ^ UInt64($1)) &* 1_099_511_628_211
      }
      skin.weights = mesh.positions.map { p in
        var nearest = Float.infinity
        var weight = SkinWeight(0, 0, 0)
        for j in 0..<(path.count - 1) {
          let v = path[j + 1] - path[j]
          let span = length(v)
          let dir = v / span
          let t = min(span, max(0, dot(p - path[j], dir)))
          let d = distance_squared(p, path[j] + dir * t)
          if d >= nearest { continue }
          nearest = d
          let r = min(skin.radius, span / 2)
          var a = j
          var b = j
          var u: Float = 0
          if t < r && j > 0 {
            a = j - 1
            u = 0.5 + 0.5 * t / r
          } else if t > span - r && j + 2 < path.count {
            b = j + 1
            u = 0.5 - 0.5 * (span - t) / r
          }
          weight = SkinWeight(a, b, u * u * (3 - 2 * u), sin(.pi * t / span) * span * 0.09)
        }
        return weight
      }
      result.skins[i] = skin
    }
    return result
  }
}
