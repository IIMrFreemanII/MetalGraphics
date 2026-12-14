import Foundation
import simd

/// Pelvis proxies travel along authored paths. Position and velocity errors
/// are integrated relative to those paths so unconstrained lanes cost no steps.
public struct Pedestrian: Sendable {
  public typealias P = SIMD2<Float>
  public let start, velocity, push: P
  public let time, level, radius, mass: Float
  public let path: [P]
  public init(
    start: P, velocity: P, push: P = .zero, time: Float = 0, level: Float = 0, radius: Float,
    mass: Float, path: [P] = []
  ) {
    self.start = start
    self.velocity = velocity
    self.push = push
    self.time = time
    self.level = level
    self.radius = radius
    self.mass = mass
    self.path = path
  }
  func position(_ tick: Int) -> P {
    if !path.isEmpty { return path[tick] }
    let t = Float(tick) / 120
    let u = max(0, t - time)
    return start + velocity * t + push * (0.41 * u * exp(-5 * u))
  }
}

public struct PedestrianContact: Sendable {
  public var delta = SIMD2<Float>.zero, velocity = SIMD2<Float>.zero
  public var impulse = SIMD2<Float>.zero
  public var contacts: Int32 = 0
  public var stress: Float = 0
  public init() {}
}

/// One immutable six second solve. A deterministic swept-grid pass finds
/// candidates. Only participants in real or propagated contacts acquire
/// history. Coincident starts use an ordered fallback normal.
public struct PedestrianWorld: Sendable {
  typealias P = SIMD2<Float>
  struct Pair { let i, j: Int }
  public private(set) var tracks = [Int: [PedestrianContact]]()
  public private(set) var pairs = [Int](repeating: 0, count: 721)
  public private(set) var penetration = [Float](repeating: 0, count: 721)
  public private(set) var encounters = [SIMD4<Int32>]()
  /// Sample actual support height only for candidate pairs overlapping in XZ.
  public init(_ bodies: [Pedestrian], support: ((Int, SIMD2<Float>) -> Float)? = nil) throws {
    guard bodies.count <= 50000,
      bodies.allSatisfy({ b in
        (0.001...20).contains(b.radius) && (0.01...100000).contains(b.mass)
          && b.level.isFinite && b.time.isFinite && length(b.start) < 100000
          && length(b.velocity) < 100 && length(b.push) < 1000
          && (b.path.isEmpty || (b.path.count == 721 && b.path.allSatisfy { length($0) < 100000 }))
      })
    else { throw ComputeError.invalidBatch }
    guard bodies.count > 1 else { return }
    var grid = [SIMD2<Int32>: [Int]]()
    var candidates = [Pair]()
    var neighbors = [[Int]](repeating: [], count: bodies.count)
    var primary = [Int]()
    let cell = max(2, bodies.map { $0.radius }.max()! * 3)
    var seen = [Int](repeating: -1, count: bodies.count)
    for i in bodies.indices {
      let a = bodies[i]
      let pad = P(repeating: a.radius + 0.031 * length(a.push) + 0.85)
      let low = a.path.reduce(simd_min(a.start, a.position(720)), simd_min) - pad
      let high = a.path.reduce(simd_max(a.start, a.position(720)), simd_max) + pad
      let lo = SIMD2<Int32>(floor(low / cell))
      let hi = SIMD2<Int32>(floor(high / cell))
      guard Int(hi.x - lo.x + 1) * Int(hi.y - lo.y + 1) <= 8192 else {
        throw ComputeError.invalidBatch
      }
      for x in lo.x...hi.x {
        for y in lo.y...hi.y {
          let key = SIMD2<Int32>(x, y)
          for j in grid[key] ?? [] where seen[j] != i {
            seen[j] = i
            let b = bodies[j]
            if support == nil && abs(a.level - b.level) > 2.8 * (a.radius + b.radius) { continue }
            let radius = a.radius + b.radius
            let margin = radius + 0.031 * (length(a.push) + length(b.push))
            var dist: Float
            if a.path.isEmpty && b.path.isEmpty {
              let d = a.start - b.start
              let v = a.velocity - b.velocity
              let t = max(0, min(6, -dot(d, v) / max(1e-12, length_squared(v))))
              dist = length(d + v * t)
            } else {
              dist = Float.infinity
              for k in stride(from: 0, through: 720, by: 4) {
                dist = min(dist, distance(a.position(k), b.position(k)))
              }
              dist -= 0.08
            }
            if dist > margin + 1.7 { continue }
            let index = candidates.count
            guard index < 600000 else { throw ComputeError.invalidBatch }
            if dist <= margin + 0.0001 { primary.append(index) }
            neighbors[i].append(index)
            neighbors[j].append(index)
            candidates.append(Pair(i: i, j: j))
          }
          grid[key, default: []].append(i)
        }
      }
    }
    guard !primary.isEmpty else { return }
    // Activate neighboring constraints when an impact displaces either
    // endpoint. New links join the same step's Gauss-Seidel iterations.
    var enabled = [Bool](repeating: false, count: candidates.count)
    var active = [Int]()
    var rows = [Int]()
    var row = [Int](repeating: -1, count: bodies.count)
    var pos = [P]()
    var speed = [P]()
    var target = [P]()
    var nominal = [P]()
    var state = [PedestrianContact]()
    var sidestep = [P]()
    var last = [Int](repeating: -1, count: candidates.count)
    var first = last
    var tick = 0
    func insert(_ i: Int) {
      guard row[i] < 0 else { return }
      row[i] = rows.count
      rows.append(i)
      let p = bodies[i].position(tick)
      let v = (bodies[i].position(max(1, tick)) - bodies[i].position(max(0, tick - 1))) * 120
      pos.append(p)
      speed.append(v)
      target.append(p)
      nominal.append(v)
      state.append(PedestrianContact())
      sidestep.append(.zero)
    }
    func activate(_ k: Int) {
      if enabled[k] { return }
      enabled[k] = true
      active.append(k)
      insert(candidates[k].i)
      insert(candidates[k].j)
    }
    for k in primary { activate(k) }
    let dt: Float = 1 / 120
    for t in 0...720 {
      tick = t
      for r in rows.indices {
        let b = bodies[rows[r]]
        let desired = b.position(t)
        var s = state[r]
        if t > 0 {
          nominal[r] = (desired - target[r]) * 120
          s.velocity += ((sidestep[r] - s.delta) * 24 - s.velocity * 7) * dt
          sidestep[r] *= 0.988
          pos[r] = desired + s.delta + s.velocity * dt
          speed[r] = nominal[r] + s.velocity
          target[r] = desired
        }
        s.impulse = .zero
        s.contacts = 0
        s.stress *= 0.965
        state[r] = s
      }
      for pass in 0..<8 {
        var k = 0
        var worst: Float = 0
        while k < active.count {
          let link = active[k]
          k += 1
          let pair = candidates[link]
          let a = bodies[pair.i]
          let b = bodies[pair.j]
          let i = row[pair.i]
          let j = row[pair.j]
          let d = pos[i] - pos[j]
          let radius = a.radius + b.radius
          let d2 = length_squared(d)
          if d2 > radius * radius { continue }
          if let support, abs(support(pair.i, pos[i]) - support(pair.j, pos[j])) > 2.8 * radius {
            continue
          }
          let gap = sqrt(d2)
          let depth = radius - gap
          let relative = speed[i] - speed[j]
          let n =
            gap > 1e-6
            ? d / gap : (length_squared(relative) > 1e-8 ? -normalize(relative) : P(1, 0))
          let tangent = P(-n.y, n.x)
          let invA = 1 / a.mass
          let invB = 1 / b.mass
          let inv = 1 / (invA + invB)
          if last[link] != t {
            if first[link] < 0 {
              first[link] = t
              for actor in [pair.i, pair.j] {
                for q in neighbors[actor] { activate(q) }
              }
            }
            // Step sideways after impact when two opposed lanes would jam.
            if first[link] == t || last[link] < t - 24 {
              let incoming = nominal[i] - nominal[j]
              if dot(incoming, n) < -0.4 && abs(dot(incoming, tangent)) < 0.65 {
                let step = tangent * (dot(incoming, tangent) < 0 ? -0.62 : 0.62) * radius
                sidestep[i] += step
                sidestep[j] -= step
              }
            }
            last[link] = t
            pairs[t] += 1
            state[i].contacts += 1
            state[j].contacts += 1
          }
          worst = max(worst, depth)
          let push = n * (depth * inv)
          pos[i] += push * invA
          pos[j] -= push * invB
          let closing = dot(relative, n)
          if closing < 0 {
            let normal = -closing * inv * (closing < -0.35 ? 1.1 : 1)
            let limit = normal * 0.32
            let shear = max(-limit, min(limit, -dot(relative, tangent) * inv))
            let impulse = n * normal + tangent * shear
            speed[i] += impulse * invA
            speed[j] -= impulse * invB
            state[i].impulse += impulse
            state[j].impulse -= impulse
          }
        }
        if pass > 0 && worst < 0.00001 { break }
      }
      for k in active where last[k] == t {
        let p = candidates[k]
        let gap = bodies[p.i].radius + bodies[p.j].radius - distance(pos[row[p.i]], pos[row[p.j]])
        penetration[t] = max(penetration[t], gap)
      }
      for r in rows.indices {
        let i = rows[r]
        state[r].delta = pos[r] - target[r]
        state[r].velocity = speed[r] - nominal[r]
        state[r].stress = min(1, state[r].stress + length(state[r].impulse) / bodies[i].mass)
        if state[r].contacts > 0 && tracks[i] == nil {
          tracks[i] = Array(repeating: PedestrianContact(), count: 721)
        }
        tracks[i]?[t] = state[r]
      }
    }
    for k in active where first[k] >= 0 {
      let p = candidates[k]
      encounters.append([Int32(p.i), Int32(p.j), Int32(first[k]), Int32(last[k])])
    }
  }
}
