import Foundation
import simd

/// The ground that a vehicle drives on: level without end, and meshes that stand on it and may move.
final class GroundPlan {
  struct Piece {
    let tree: MeshTree
    let grip: Double
    let control: Int
    var place: V3
    let axis: V3
    let slides: Bool
    let gain, quick: Double
    /// Where it is now: a place of the mesh is at `turn * x + move`. How fast it turns or slides.
    var turn = M3(1), move = V3.zero, spin = V3.zero, flow = V3.zero
    /// Lies in the ground, where there is none.
    var gone = false
  }
  let up: V3
  private(set) var level: Double
  var pieces: [Piece]
  /// So many of them stand where a control has them. The others are things that lie about, which `LooseSolver` moves.
  let fixed: Int
  /// So many of them, the chassis's own, are gone while their controls are at 0: there is no level ground for them to lie in.
  private var own = 0
  /// So many stay as long as this does. What is after them is only there for a tick (`lay`).
  private var stays: Int
  /// For each piece and each eye that looks at the ground the triangles near it, in a box somewhat larger than it needs.
  private var near: [(lower: V3, upper: V3, list: [Int32])]
  private let eyes: Int
  private var found: UnsafeMutableBufferPointer<Int32>
  /// What of the last overlap was with things that lie about: each with the part of `pull` and of `length` that it has, and where.
  private(set) var touched = [(piece: Int, pull: V3, length: Double, at: V3)]()

  init(_ c: MachineChassis, up: V3, controls: Int) throws {
    self.up = up
    level = c.level
    eyes = c.corners.count
    fixed = c.ground.count
    pieces = try c.ground.map { g in
      guard simd_length_squared(g.axis) > 1e-12, g.quick > 0, g.grip >= 0 else { throw MachineError("The ground \(g.name) needs an axis, a speed and a grip.") }
      guard g.control.map({ (0..<controls).contains($0) }) ?? true else { throw MachineError("The ground \(g.name) names a control that does not exist.") }
      let tree: MeshTree
      do { tree = try MeshTree(corners: g.corners, indices: g.indices) } catch { throw MachineError("The ground \(g.name): \(error.localizedDescription)") }
      return Piece(
        tree: tree, grip: g.grip, control: g.control ?? -1, place: g.place, axis: simd_normalize(g.axis), slides: g.slides, gain: g.gain, quick: g.quick)
    }
    stays = c.ground.count
    near = .init(repeating: (V3(repeating: 1), V3(repeating: -1), []), count: eyes * c.ground.count)
    found = .allocate(capacity: max(1, pieces.map(\.tree.triangleCount).max() ?? 1))
  }
  deinit { found.deallocate() }

  /// Takes the level ground away when all these places are over the pieces from `own` on, but for a floor far below.
  func end(own: Int, under places: [V3]) {
    let was = level
    level -= 20
    if places.allSatisfy({ under($0, from: own) != nil }) { self.own = own } else { level = was }
  }
  /// Adds what lies about, as solid meshes about their own centres of mass.
  func hold(_ loose: [(mesh: (corners: [V3], indices: [UInt32]), grip: Double)]) throws {
    for l in loose {
      let tree = try MeshTree(corners: l.mesh.corners, indices: l.mesh.indices)
      pieces.append(Piece(tree: tree, grip: l.grip, control: -1, place: .zero, axis: up, slides: false, gain: 0, quick: 1))
    }
    stays = pieces.count
    near = .init(repeating: (V3(repeating: 1), V3(repeating: -1), []), count: eyes * pieces.count)
    found.deallocate()
    found = .allocate(capacity: max(1, pieces.map(\.tree.triangleCount).max() ?? 1))
  }
  /// Takes these in place of those that were laid before. `put` says where they are.
  func lay(_ things: [(tree: MeshTree, grip: Double)]) {
    pieces.removeLast(pieces.count - stays)
    near.removeLast(near.count - eyes * stays)
    for t in things {
      pieces.append(Piece(tree: t.tree, grip: t.grip, control: -1, place: .zero, axis: up, slides: false, gain: 0, quick: 1))
      for _ in 0..<eyes { near.append((V3(repeating: 1), V3(repeating: -1), [])) }
    }
    let most = things.reduce(0) { max($0, $1.tree.triangleCount) }
    guard most > found.count else { return }
    found.deallocate()
    found = .allocate(capacity: most)
  }
  /// Moves one of those that lie about.
  @inline(__always) func put(_ i: Int, _ f: LooseSolver.Frame) {
    let k = fixed + i
    (pieces[k].turn, pieces[k].move, pieces[k].flow, pieces[k].spin, pieces[k].place) = (f.turn, f.origin, f.flow, f.spin, f.pivot)
  }
  @inline(__always) func frame(_ i: Int) -> LooseSolver.Frame {
    let p = pieces[i]
    return .init(origin: p.move, turn: p.turn, flow: p.flow, spin: p.spin, pivot: p.place)
  }

  /// Moves the pieces to where their controls have them, `state` being by piece, at `speed`.
  func place(_ i: Int, _ value: Double, _ speed: Double) {
    let p = pieces[i], a = value * p.gain, v = speed * p.gain
    pieces[i].gone = i < own && p.control >= 0 && value == 0
    if p.slides {
      pieces[i].move = p.axis * a
      pieces[i].flow = p.axis * v
    } else {
      let turn = M3(simd_quatd(angle: a, axis: p.axis))
      pieces[i].turn = turn
      pieces[i].move = p.place - turn * p.place
      pieces[i].spin = p.axis * v
    }
  }
  @inline(__always) func speed(_ i: Int, at x: V3) -> V3 { pieces[i].flow + simd_cross(pieces[i].spin, x - pieces[i].place) }

  /// The highest ground under a place, or up to three metres above it, against the pull of the weight. Nil is the level ground.
  func under(_ x: V3, from first: Int = 0) -> (height: Double, normal: V3)? {
    var best: (height: Double, normal: V3)?
    let from = x + up * 3, to = x + up * (level - simd_dot(x, up))
    for p in pieces[first...] where !p.gone {
      let back = p.turn.transpose, a = back * (from - p.move), b = back * (to - p.move)
      guard all(simd_min(a, b) .<= p.tree.upper), all(simd_max(a, b) .>= p.tree.lower), let hit = p.tree.hit(from: a, to: b) else { continue }
      let normal = p.turn * p.tree.triangle(hit.triangle).normal, height = simd_dot(from + (to - from) * hit.t, up)
      if simd_dot(normal, up) > 0.2, height > best?.height ?? level { best = (height, normal) }
    }
    return best
  }

  /// What a round disc has of the ground in it.
  struct Overlap {
    var area = 0.0
    /// How the area grows as the disc moves: the sum of its edges in the ground, each as long as it is and along its normal.
    var pull = V3.zero
    /// The same length, and with it the grip and the speed of what it touches.
    var length = 0.0, grip = 0.0, flow = V3.zero
    /// Nothing but level ground is in it, and its middle is that high above.
    var plain = true, height = 0.0
  }

  /// A disc's circle around `center`, across `axle`. `forth` and `rise` are its own directions, ahead and up.
  func overlap(_ eye: Int, center: V3, axle: V3, forth: V3, rise: V3, lean: Double, radius: Double) -> Overlap {
    var out = Overlap()
    touched.removeAll(keepingCapacity: true)
    let height = max(0, (simd_dot(center, up) - level) / lean), r2 = radius * radius
    out.height = height
    let half = height < radius ? (r2 - height * height).squareRoot() : 0
    /// The part of the circle between a line from `p` to `q` in it and its edge.
    @inline(__always) func slice(_ p: SIMD2<Double>, _ q: SIMD2<Double>) -> Double {
      let cross = p.x * q.y - p.y * q.x
      return (r2 * atan2(cross, simd_dot(p, q)) - cross) / 2
    }
    /// How much of the level line the pieces hide: its area and its length.
    var hidden = 0.0, covered = 0.0
    @inline(__always) func hide(_ from: Double, _ to: Double, _ sign: Double) {
      guard to > from else { return }
      hidden += sign * slice([from, -height], [to, -height])
      covered += sign * (to - from)
    }
    for i in pieces.indices where !pieces[i].gone {
      let piece = pieces[i], back = piece.turn.transpose, c = back * (center - piece.move)
      let low = c - radius, high = c + radius
      guard all(low .<= piece.tree.upper), all(high .>= piece.tree.lower) else { continue }
      let a = back * axle, e1 = back * forth, e2 = back * rise, slot = i * eyes + eye
      if !(all(low .>= near[slot].lower) && all(high .<= near[slot].upper)) {
        let more = V3(repeating: 0.15), count = piece.tree.near(low - more, high + more, into: found)
        near[slot] = (low - more, high + more, Array(found[0..<min(count, found.count)]))
      }
      var pull = V3.zero, length = 0.0, inside = 0.0, middle = SIMD2<Double>.zero
      near[slot].list.withUnsafeBufferPointer { list in
        for number in list {
          let t = piece.tree.triangle(Int(number))
          let sa = simd_dot(t.a - c, a), sb = simd_dot(t.b - c, a), sc = simd_dot(t.c - c, a)
          let pa = sa >= 0, pb = sb >= 0, pc = sc >= 0
          if pa == pb, pb == pc { continue }
          @inline(__always) func cut(_ x: V3, _ sx: Double, _ y: V3, _ sy: Double) -> SIMD2<Double> {
            let v = x + (y - x) * (sx / (sx - sy)) - c
            return [simd_dot(v, e1), simd_dot(v, e2)]
          }
          var p: SIMD2<Double>, q: SIMD2<Double>
          if pa == pb { (p, q) = (cut(t.a, sa, t.c, sc), cut(t.b, sb, t.c, sc)) } else if pb == pc { (p, q) = (cut(t.b, sb, t.a, sa), cut(t.c, sc, t.a, sa)) } else {
            (p, q) = (cut(t.a, sa, t.b, sb), cut(t.c, sc, t.b, sb))
          }
          // Along it with the ground on the right.
          let nx = simd_dot(t.normal, e1), ny = simd_dot(t.normal, e2), flat = (nx * nx + ny * ny).squareRoot()
          guard flat > 1e-6 else { continue }
          if (q.x - p.x) * ny - (q.y - p.y) * nx < 0 { swap(&p, &q) }
          // Only what is above the level ground is in the way.
          let up = p.y > -height, uq = q.y > -height
          guard up || uq else { continue }
          if up != uq {
            let x = p.x + (q.x - p.x) * (-height - p.y) / (q.y - p.y)
            if up { q = [x, -height] } else { p = [x, -height] }
            // Where it comes out of the level ground, that is hidden to the right of it, and to the left of where it goes in.
            let rises: Double = up ? -1 : 1
            if abs(x) < half { if x >= 0 { hide(x, half, rises) } else { hide(-half, x, -rises) } }
          }
          if (p.x < 0) != (q.x < 0) {
            let y = p.y + (q.y - p.y) * (-p.x) / (q.x - p.x)
            if y < 0, y > -height { inside += p.x < 0 ? 1 : -1 }
          }
          let d = q - p, along = simd_length_squared(d)
          guard along > 1e-24 else { continue }
          let b = simd_dot(p, d), rest = b * b - along * (simd_length_squared(p) - r2)
          guard rest > 0 else { continue }
          let root = rest.squareRoot(), from = max(0, (-b - root) / along), to = min(1, (-b + root) / along)
          guard to > from else { continue }
          let s = p + d * from, e = p + d * to, size = (to - from) * along.squareRoot()
          out.area += slice(s, e)
          pull += t.normal * (size / flat)
          length += size
          middle += (s + e) * (size / 2)
        }
      }
      if inside != 0 {
        out.plain = false
        hide(-half, half, inside)
      }
      if length > 0 {
        out.plain = false
        out.pull += piece.turn * pull
        out.length += length
        out.grip += length * piece.grip
        out.flow += speed(i, at: center - rise * radius) * length
        if i >= fixed { touched.append((i, piece.turn * pull, length, center + forth * (middle.x / length) + rise * (middle.y / length))) }
      }
    }
    if half > 0 {
      let seen = 2 * half - covered
      out.area += slice([-half, -height], [half, -height]) - hidden
      out.pull += up * (seen / lean)
      out.length += abs(seen)
      out.grip += abs(seen)
    }
    // The middle of the wheel itself is in it.
    if out.area < -1e-6 * r2 { out.area += .pi * r2 }
    return out
  }

  /// How far a line from inside the frame goes on in the ground, not counting what lies about: the depth, the ground's normal, its speed and its grip.
  func pierced(from inner: V3, to outer: V3) -> (depth: Double, normal: V3, flow: V3, grip: Double)? {
    var best: (depth: Double, normal: V3, flow: V3, grip: Double)?
    let low = level - simd_dot(outer, up)
    if low > 0 { best = (low, up, .zero, 1) }
    for i in 0..<fixed where !pieces[i].gone {
      let p = pieces[i], back = p.turn.transpose, a = back * (inner - p.move), b = back * (outer - p.move)
      guard all(simd_min(a, b) .<= p.tree.upper), all(simd_max(a, b) .>= p.tree.lower), let hit = p.tree.hit(from: a, to: b) else { continue }
      let n = p.tree.triangle(hit.triangle).normal, depth = -simd_dot(b - a, n) * (1 - hit.t)
      if depth > best?.depth ?? 0 { best = (depth, p.turn * n, speed(i, at: outer), p.grip) }
    }
    return best
  }
}

/// The force of a tyre on the ground, worked out anew in every step from what its springs remember.
enum Tyre {
  /// How deep a circle of this radius is in flat ground when so much of its area is.
  static func depth(_ area: Double, _ radius: Double) -> Double {
    guard area > 0 else { return 0 }
    var x = min(radius, pow(3 * area / (4 * (2 * radius).squareRoot()), 2.0 / 3))
    for _ in 0..<4 {
      let half = max(1e-12, 2 * radius * x - x * x).squareRoot()
      let error = radius * radius * atan2(half, radius - x) - (radius - x) * half - area
      x = min(radius, max(x / 4, x - error / (2 * half)))
    }
    return x
  }

  struct Pull {
    /// Along and across, on the tyre, and its moment about the ground's normal.
    var force = SIMD2<Double>.zero, moment = 0.0
    /// What part of its grip it uses.
    var use = 0.0
  }
  /// The tread's springs after a time `h` in which the tyre slips by `slip`, in m/s, and rolls by `rolls`; and their force.
  /// `patch` is half the length of what touches.
  @inline(__always)
  static func pull(_ t: MachineTyre, bristle: inout SIMD2<Double>, slip: SIMD2<Double>, rolls: Double, load: Double, grip: Double, patch: Double, _ h: Double) -> Pull {
    let settle = SIMD2(t.settleAlong, t.settleAcross), was = bristle
    var x = (was + h * slip) / (1 + h * rolls / settle)
    let stiff = SIMD2(t.along, t.across) * load / settle, fast = simd_length_squared(slip)
    let holds = (t.sliding + (t.grip - t.sliding) * exp(-fast / (t.fade * t.fade))) * max(0.4, 1 - t.less * (load / t.load - 1)) * grip * load
    var f = stiff * x, size = simd_length(f)
    // Three times what it holds would pull every spring off.
    let all = 3 * holds + 1e-9
    if size > all {
      x *= all / size
      f *= all / size
      size = all
    }
    let y = size / all
    if size > 1e-9 { f *= holds * (3 * y - 3 * y * y + y * y * y) / size }
    bristle = x
    // The tread damps a little, which only counts near standstill.
    let calm = max(0, 1 - rolls / 2) * max(0, 1 - y), give = (x - was) / h * calm * 0.45 * (stiff * load / 1000).squareRoot()
    // Those at its end are pulled furthest, so that the force lies behind the middle.
    return Pull(force: -(f + give), moment: -t.trail * holds * (f.y == 0 ? 0 : f.y / simd_length(f)) * patch * y * (1 - y) * (1 - y) * (1 - y), use: size >= all ? 1 : min(1, 3 * y - 3 * y * y + y * y * y))
  }
}
