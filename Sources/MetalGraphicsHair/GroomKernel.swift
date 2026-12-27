import Foundation
import simd

/// Where a hair grows, and which guides it follows. As the shaders take it.
struct HairSeat {
  /// The root on the skin, and the length of the hair.
  var place: SIMD4<Float>
  /// Out of the skin. In w how far from its root the hair is tied, 0 for one that hangs loose. Below 0 all of it is beyond where that is.
  var normal: SIMD4<Float>
  /// Up to three. For hair that goes along with a braid when it moves, one more than the number of what does so in w.
  var guides: SIMD4<UInt32>
  /// How much of each: together 1. In w how far from its root a tied hair hangs loose again: at the ring of a tail, at the end of a braid.
  var weights: SIMD4<Float>
}

/// The numbers that a step works with. As the shaders take them.
struct GroomNumbers {
  var hairs, points, guidePoints, seed: UInt32
  var a = SIMD4<Float>.zero, b = SIMD4<Float>.zero
}

/// Something that is done to all hairs at once.
struct GroomStep {
  enum Kind: String, CaseIterable { case fill, clump, wave, frizz, strays, trim, thickness, finish }
  var kind: Kind
  var seed: UInt32 = 0
  var a = SIMD4<Float>.zero, b = SIMD4<Float>.zero
  /// How much of it each hair gets. Nil is all of it.
  var masks: [Float]?
  /// How much of it each point of a hair gets.
  var along = [Float]()
  /// For Clump the hair in the middle of the clump, for Wave the number of the lock.
  var groups: [UInt32]?
}

/// All that it takes to work out the hairs once the guides are styled.
struct GroomJob {
  var seats: [HairSeat]
  var guides: [SIMD4<Float>]
  var guidePoints: Int
  var points: Int
  var steps: [GroomStep]
  var body: HairBody?
}

/// What Groom.metal does, in Swift: slow, and easy to follow. The tests hold the two together.
enum GroomKernel {
  /// The most points of a hair, and of a guide.
  static let most = 128
  /// The places of all hairs, root first, and half their thickness.
  static func run(_ job: GroomJob) -> [SIMD4<Float>] {
    let n = job.points
    var hairs = [SIMD4<Float>](repeating: .zero, count: job.seats.count * n)
    for step in job.steps {
      let old = hairs
      hairs = filled(old.count, .zero, by: 64 * n) { range, out in
        for h in range.lowerBound / n..<range.upperBound / n {
          let p = Array(old[h * n..<(h + 1) * n]), seat = job.seats[h], much = step.masks?[h] ?? 1, group = step.groups?[h] ?? 0
          let along = step.along.isEmpty ? Array(repeating: 1, count: n) : step.along
          let new: [SIMD4<Float>] = switch step.kind {
          case .fill: fill(job, seat, step)
          case .clump: clump(p, Array(old[Int(group) * n..<(Int(group) + 1) * n]), step, seat, UInt32(h), much, along)
          case .wave: wave(p, step, seat, group, much, along)
          case .frizz: frizz(p, step, seat, UInt32(h), much, along)
          case .strays: strays(p, step, seat, UInt32(h), much, along)
          case .trim: trim(p, step, UInt32(h), much)
          case .thickness: thickness(p, step)
          case .finish: finish(p, job.body)
          }
          for k in 0..<n { out[h * n + k] = new[k] }
        }
      }
    }
    return hairs
  }

  @inline(__always) private static func at(_ p: SIMD4<Float>) -> SIMD3<Float> { SIMD3(p.x, p.y, p.z) }
  private static func pieces(_ p: [SIMD4<Float>]) -> [Float] { (1..<p.count).map { simd_distance(at(p[$0]), at(p[$0 - 1])) } }

  /// Walks along the line `q` with the steps `l`, so that a hair that was moved about is as long as before. It goes on straight where the line ends too soon.
  ///
  /// A point as far off as the step is long, up to rounding, is taken as reached: behind a sharp turn the line leaves the reach of the step once more further on, and
  /// rounding alone would decide which of the two places it is.
  static func settle(_ q: [SIMD4<Float>], _ l: [Float]) -> [SIMD4<Float>] {
    var out = q, from = at(q[0]), j = 0
    for k in 0..<q.count - 1 {
      let r = l[k]
      while j + 2 < q.count, simd_distance_squared(at(q[j + 1]), from) < 0.9998 * r * r { j += 1 }
      let a = at(q[j]), d = at(q[j + 1]) - a, m = a - from, A = simd_dot(d, d), B = simd_dot(m, d), C = simd_dot(m, m) - r * r
      from = A > 1e-14 ? a + (-B + max(0, B * B - A * C).squareRoot()) / A * d : from - [0, r, 0]
      out[k + 1] = SIMD4(from, q[k + 1].w)
    }
    return out
  }

  /// The same way in even steps, from its first point to its last.
  private static func even(_ q: [SIMD4<Float>]) -> [SIMD4<Float>] {
    let l = pieces(q), whole = l.reduce(0, +)
    var out = q, j = 0, passed: Float = 0
    for k in 1..<q.count - 1 {
      let x = whole * Float(k) / Float(q.count - 1)
      while j + 2 < q.count, passed + l[j] < x { passed += l[j]; j += 1 }
      let a = at(q[j])
      out[k] = SIMD4(a + min((x - passed) / max(l[j], 1e-9), 1) * (at(q[j + 1]) - a), q[k].w)
    }
    return out
  }
  /// The steps of a hair that is moved onto the line `q`, and ends where that does if it is the shorter one.
  private static func within(_ q: [SIMD4<Float>], _ l: [Float]) -> [Float] {
    let whole = l.reduce(0, +), scale = min(pieces(q).reduce(0, +) / max(whole, 1e-9), 1)
    return l.map { $0 * scale }
  }

  /// a: how much closer a hair gets to its guides, how far from the root it has done so, and whether it ends where they do. A tied hair is on its guides at the tie, and
  /// ends where they do.
  static func fill(_ job: GroomJob, _ seat: HairSeat, _ step: GroomStep) -> [SIMD4<Float>] {
    let n = job.points, g = job.guidePoints, tie = seat.normal.w
    var off = SIMD3<Float>.zero
    if step.a.x > 0 || tie > 0 {
      off = at(seat.place)
      for e in 0..<3 where seat.weights[e] > 0 { off -= seat.weights[e] * at(job.guides[Int(seat.guides[e]) * g]) }
    }
    var along: Float = 0, last = SIMD3<Float>.zero
    let q = (0..<n).map { k -> SIMD4<Float> in
      let x = Float(k) / Float(n - 1) * Float(g - 1), i = min(Int(x), g - 2), f = x - Float(i)
      var sum = SIMD3<Float>.zero
      for e in 0..<3 where seat.weights[e] > 0 {
        let first = Int(seat.guides[e]) * g
        let b = at(job.guides[first + i]), c = at(job.guides[first + i + 1])
        let a = i > 0 ? at(job.guides[first + i - 1]) : 2 * b - c, d = i + 2 < g ? at(job.guides[first + i + 2]) : 2 * c - b
        let u = 0.5 * (c - a), v = 0.5 * (d - b), w = 2 * (b - c) + u + v, z = 3 * (c - b) - 2 * u - v
        sum += seat.weights[e] * (b + f * (u + f * (z + f * w)) - at(job.guides[first]))
      }
      if step.a.x > 0 || tie > 0 {
        if tie > 0 { along += k > 0 ? simd_distance(sum, last) : 0; last = sum } else { along = seat.place.w * Float(k) / Float(n - 1) }
        let near = step.a.x > 0 ? step.a.x * smooth(along / step.a.y) : 0
        sum -= (tie > 0 ? max(near, smooth(along / (0.7 * tie))) : near) * off
      }
      return SIMD4(at(seat.place) + sum, 4e-5)
    }
    let l = Array(repeating: seat.place.w / Float(n - 1), count: n - 1)
    return tie > 0 ? even(q) : settle(q, step.a.z > 0 ? within(q, l) : l)
  }

  /// a: tightness, start, shape, the share that stays out; b: whether a hair ends where the way to its middle does, or goes on straight to its length, and how close
  /// tied hair gets on its way over the head. By the rest it starts where it hangs loose.
  static func clump(_ p: [SIMD4<Float>], _ middle: [SIMD4<Float>], _ step: GroomStep, _ seat: HairSeat, _ h: UInt32, _ much: Float, _ along: [Float]) -> [SIMD4<Float>] {
    guard share(scramble(h, step.seed)) >= step.a.w else { return p }
    let held = seat.weights.w > 0 ? min(seat.weights.w / max(seat.place.w, 1e-6), 1) : 0, start = held + (1 - held) * step.a.y, tied = min(seat.normal.w / max(seat.place.w, 1e-6), 1)
    var q = p
    for k in 1..<p.count {
      let s = Float(k) / Float(p.count - 1), combed = s < tied ? step.b.y * smooth(s / (0.2 * tied)) * smooth((tied - s) / (0.25 * tied)) : 0
      let pull = max(step.a.x * pow(min(max((s - start) / max(1 - start, 0.001), 0), 1), step.a.z), combed) * much * along[k]
      q[k] = SIMD4(at(p[k]) + pull * (at(middle[k]) - at(p[k])), p[k].w)
    }
    return settle(q, step.b.x > 0 ? within(q, pieces(p)) : pieces(p))
  }

  /// a: length, height, start, grow; b: curl, vary. What is tied waves from where it hangs loose.
  static func wave(_ p: [SIMD4<Float>], _ step: GroomStep, _ seat: HairSeat, _ lock: UInt32, _ much: Float, _ along: [Float]) -> [SIMD4<Float>] {
    let n = p.count, l = pieces(p), key = scramble(lock, step.seed), r = three(key)
    // Locks side by side swing together, and Vary puts them out of step.
    let phase = step.b.y * share(scramble(key, 7))
    let turns = 1 / (step.a.x * (1 + 0.5 * step.b.y * r.x)), height = step.a.y * (1 - 0.5 * step.b.y * (1 + r.y)) * much
    // Half of the locks turn the other way, or spirals would all lean to one side.
    let hand: Float = r.z < 0 ? -1 : 1
    var q = p, x: Float = -seat.weights.w, out = at(seat.normal)
    for k in 1..<n {
      x += l[k - 1]
      let t = unit(at(p[min(k + 1, n - 1)]) - at(p[k - 1]), or: [0, -1, 0]), flat = out - simd_dot(out, t) * t
      if simd_length(flat) > 1e-4 { out = simd_normalize(flat) }
      let angle = 2 * Float.pi * (x * turns + phase), much = height * smooth((x - step.a.z) / max(step.a.w, 1e-4)) * along[k]
      q[k] = SIMD4(at(p[k]) + much * (sin(angle) * simd_cross(t, out) + hand * step.b.x * cos(angle) * out), p[k].w)
    }
    return settle(q, l)
  }

  /// Nothing sticks out from under the band around tied hair.
  private static func loose(_ seat: HairSeat, _ x: Float) -> Float { seat.weights.w > 0 ? smooth(abs(x - seat.weights.w) / 0.025) : 1 }

  /// a: height, length, start.
  static func frizz(_ p: [SIMD4<Float>], _ step: GroomStep, _ seat: HairSeat, _ h: UInt32, _ much: Float, _ along: [Float]) -> [SIMD4<Float>] {
    let l = pieces(p), key = scramble(h, step.seed)
    var q = p, x: Float = 0
    for k in 1..<p.count {
      x += l[k - 1]
      // Shorter kinks than the points can follow would only be noise.
      let to = step.a.x * smooth((x - step.a.z) / 0.02) * much * along[k] * loose(seat, x) * wander(key, x / max(step.a.y, 2 * l[k - 1]))
      q[k] = SIMD4(at(p[k]) + to, p[k].w)
    }
    return settle(q, l)
  }

  /// a: share, height, length.
  static func strays(_ p: [SIMD4<Float>], _ step: GroomStep, _ seat: HairSeat, _ h: UInt32, _ much: Float, _ along: [Float]) -> [SIMD4<Float>] {
    let key = scramble(h, step.seed)
    guard share(key) < step.a.x * much else { return p }
    let l = pieces(p), whole = l.reduce(0, +), other = scramble(key, 3)
    var q = p, x: Float = 0
    for k in 1..<p.count {
      x += l[k - 1]
      let to = step.a.y * (x / max(whole, 1e-6)).squareRoot() * along[k] * loose(seat, x) * (wander(other, x / step.a.z) + 0.5 * at(seat.normal))
      q[k] = SIMD4(at(p[k]) + to, p[k].w)
    }
    return settle(q, l)
  }

  /// a: longest, uneven; b: the height that it is cut off at, and whether it is.
  static func trim(_ p: [SIMD4<Float>], _ step: GroomStep, _ h: UInt32, _ much: Float) -> [SIMD4<Float>] {
    let l = pieces(p), whole = l.reduce(0, +)
    var most = min(whole, step.a.x)
    if step.b.y > 0 {
      for k in p.indices where p[k].y < step.b.x {
        // What grows lower than the cut stays as stubble.
        most = min(most, k == 0 ? 0.01 : max(0.01, l[..<k].reduce(0, +) - l[k - 1] * (step.b.x - p[k].y) / max(p[k - 1].y - p[k].y, 1e-6)))
        break
      }
    }
    let left = most * (1 - step.a.y * share(scramble(h, step.seed)))
    let scale = whole > 0 ? 1 + much * (left / whole - 1) : 1
    return settle(p, l.map { $0 * scale })
  }

  /// a: half the thickness at the root and at the tip, and from which share on it gets thinner.
  static func thickness(_ p: [SIMD4<Float>], _ step: GroomStep) -> [SIMD4<Float>] {
    p.indices.map { k in
      let t = min(max((Float(k) / Float(p.count - 1) - step.a.z) / max(1 - step.a.z, 0.001), 0), 1)
      return SIMD4(at(p[k]), step.a.x + t * (step.a.y - step.a.x))
    }
  }

  /// Keeps hair out of the body.
  static func finish(_ p: [SIMD4<Float>], _ body: HairBody?) -> [SIMD4<Float>] {
    guard let body else { return p }
    let l = pieces(p)
    var q = p
    for round in 0..<3 {
      var x: Float = 0
      for k in 1..<q.count {
        x += l[k - 1]
        let near = body.sample(at(q[k])), want = min(0.0005, 0.1 * x)
        if near.distance < want { q[k] = SIMD4(at(q[k]) + (want - near.distance) * unit(near.way, or: [0, 1, 0]), q[k].w) }
      }
      if round < 2 { q = settle(q, l) }
    }
    return q
  }

  /// Takes hair along with its skin, as the guides around each hair went: `turns` has how the root of each guide turned and moved, `skin` the points of the skin
  /// that the holds name. Hair that is tied goes over from there to how the skin went that the tie sits on.
  static func follow(_ hair: HairStrands, _ follow: Groomed.Follow, _ turns: [simd_float4x4], _ skin: [SIMD3<Float>]) -> [SIMD4<Float>] {
    let n = hair.points, stride = hair.stride
    return hair.read { all in
      let from = Shared(UnsafeMutableBufferPointer(mutating: all))
      return filled(hair.count * n, .zero, by: 256 * n) { range, out in
        for h in range.lowerBound / n..<range.upperBound / n {
          let seat = follow.seats[h], hold = follow.holds[h]
          var turn = simd_float4x4()
          for e in 0..<3 where seat.weights[e] > 0 { turn += seat.weights[e] * turns[follow.first + Int(seat.guides[e])] }
          let a = skin[Int(hold.a)], root = a + hold.u * (skin[Int(hold.b)] - a) + hold.v * (skin[Int(hold.c)] - a), first = h * stride + 1
          let off = root - at(turn * SIMD4(at(from.all[first]), 1))
          let tie = seat.normal.w, held = tie == 0 ? turn : turns[follow.chain(seat)]
          var x: Float = 0
          for k in 0..<n {
            let p = from.all[first + k]
            var q = at(turn * SIMD4(at(p), 1)) + off
            if k > 0 { x += simd_distance(at(p), at(from.all[first + k - 1])) }
            if tie != 0 { q += (tie < 0 ? 1 : smooth(x / tie)) * (at(held * SIMD4(at(p), 1)) - q) }
            out[h * n + k] = SIMD4(q, p.w)
          }
        }
      }
    }
  }
}
