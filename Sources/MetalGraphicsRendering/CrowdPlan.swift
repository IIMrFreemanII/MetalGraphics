import Foundation
import MetalGraphicsPhysics
import simd

public enum CrowdQuality: String, Codable, Sendable { case auto, reduced, crowd, detailed }

/// The array index within the crowd root is the permanent actor key.
/// Missing fields inherit the seeded formation. Only edits are serialized.
public struct WalkerEdit: Equatable, Codable, Sendable {
  public var x: Float?, z: Float?, heading: Float?, pace: Float?, phase: Float?
  public var quality: CrowdQuality?
  public var goal: SIMD2<Float>?
  public var impulse: Float = 0
  public var tick: Int = 240
  public init() {}
}

public struct CrowdSettings: Equatable, Codable, Sendable {
  public var count = 100, columns = 0, seed = 17, actor = 0
  public var spacing: Float = 1.28, heading: Float = 0, pace: Float = 1
  public var focusX: Float = 0, focusZ: Float = 0, radius: Float = 6
  public var quality = CrowdQuality.auto
  public var foreground = true
  // Optional for scenes saved before shared contact and ground tracks.
  public var collisions: Bool? = true
  public var terrain: CrowdTerrain?
  public var terrainID: UUID?
  public var navigation: Bool?
  public var obstacles: [UUID]?
  public var routesEnabled: Bool { navigation == true }
  public static let detailLimit = 32
  public var limbContacts: Bool?
  public var usesLimbs: Bool { physical && (limbContacts ?? false) }
  public var rise: Float?
  public var detailBudget: Int?
  public var ground: CrowdTerrain { terrainID == nil ? (terrain ?? .flat) : .flat }
  public var elevation: Float { rise ?? 0.38 }
  public var physical: Bool { collisions ?? false }
  public var budget: Int { detailBudget ?? 0 }
  public var edits = [Int: WalkerEdit]()
  public init() {}
  public func validate() throws {
    guard (0...Self.detailLimit).contains(budget),
      (obstacles?.count ?? 0) <= 128, Set(obstacles ?? []).count == (obstacles?.count ?? 0),
      !((obstacles ?? []).contains { $0 == terrainID }), (0...0.8).contains(elevation),
      quality != .detailed,
      edits.values.filter({ $0.quality == .detailed }).count <= Self.detailLimit,
      (1...5000).contains(count), (0...128).contains(columns), (0...65535).contains(seed),
      (0..<count).contains(actor), (0.9...4).contains(spacing), abs(heading) <= Float.pi,
      (0.5...1.5).contains(pace), abs(focusX) <= 500, abs(focusZ) <= 500,
      (0...200).contains(radius),
      edits.allSatisfy({ i, e in
        (0..<count).contains(i) && abs(e.x ?? 0) <= 500 && abs(e.z ?? 0) <= 500
          && simd_abs(e.goal ?? .zero).max() <= 500 && (e.goal?.x.isFinite ?? true)
          && (e.goal?.y.isFinite ?? true)
          && abs(e.heading ?? 0) <= Float.pi && (0.5...1.5).contains(e.pace ?? 1)
          && (0...1).contains(e.phase ?? 0) && abs(e.impulse) <= 8 && (0...720).contains(e.tick)
      })
    else { throw StudioError.invalid("Invalid crowd formation, actor or motion control.") }
  }
}
extension MotionRig {
  public var crowdInput: CrowdSettings? { kind == .crowd ? crowd ?? CrowdSettings() : nil }
}

/// One row in each column per actor. Bake the switching intervals in
/// simulation time so seeking and camera changes cannot change the shot.
struct CrowdPlan {
  typealias V = SIMD4<Float>
  typealias P = SIMD2<Float>
  var paths = [V](), gait = [V](), windows = [V](), pushes = [V]()
  let columns: Int
  var routeDistance = [Int: Float]()
  var pairs = 0
  private(set) var distant = 0, slot = [Int]()
  init(_ c: CrowdSettings, phase: Float) {
    columns = c.columns > 0 ? c.columns : max(1, Int(ceil(sqrt(Double(c.count) * 1.32))))
    func random(_ i: Int, _ channel: Int) -> Float {
      var x = UInt32(c.seed) &+ UInt32(i * 7 + channel) &* 0x9e37_79b9
      x ^= x >> 16
      x &*= 0x7feb_352d
      x ^= x >> 15
      x &*= 0x846c_a68b
      x ^= x >> 16
      return Float(x & 65535) / 65536
    }
    for i in 0..<c.count {
      let edit = c.edits[i] ?? WalkerEdit()
      let col = i % columns
      let side: Float = col % 2 == 0 ? -1 : 1
      let offset = Float(col / 2) + 0.94
      let x = edit.x ?? (side * offset + (random(i, 0) - 0.5) * 0.16) * c.spacing
      let z = edit.z ?? (-3.4 - (Float(i / columns) + (random(i, 1) - 0.5) * 0.21) * c.spacing)
      let theta = edit.heading ?? c.heading
      let scale = 0.87 + random(i, 2) * 0.22
      let rate = edit.pace ?? c.pace * (0.85 + 0.29 * random(i, 3))
      let speed = edit.pace != nil ? rate * 0.79 : c.pace * (0.74 + 0.058 * random(i, 4))
      let f = edit.phase ?? (random(i, 5) + phase).truncatingRemainder(dividingBy: 1)
      let origin = P(x, z)
      let v = P(sin(theta), cos(theta)) * speed
      paths.append([x, z, v.x, v.y])
      gait.append([scale, rate, f, speed])
      // Exact ray/circle intersection with an expanded exit radius.
      // Retain the current tier across the hysteresis band.
      let d = origin - P(c.focusX, c.focusZ)
      let mid = -dot(d, v) / length_squared(v)
      let radial = length_squared(d + v * mid)
      var w = V(20, -20, 20, -20)
      if radial < c.radius * c.radius {
        let enter = mid - sqrt(c.radius * c.radius - radial) / speed
        let out = mid + sqrt(c.radius * c.radius - radial) / speed
        if out >= 0 {
          w.x = enter
          w.y = mid + sqrt(pow(c.radius + 0.75, 2) - radial) / speed
        }
      }
      let q = edit.quality ?? c.quality
      let pin: Float = q == .auto ? 0 : q == .crowd ? -1 : q == .detailed ? 2 : 1
      let time = Float(edit.tick) / 120
      if edit.impulse != 0 {
        w.z = time - 0.23
        w.w = time + 1.65
      }
      pushes.append([edit.impulse, time, pin, random(i, 6)])
      windows.append(w)
    }
    // Parallel lanes have a conservative separation bound. For custom
    // trajectories use swept XZ discs and promote both participants before
    // contact. A single enclosing time window covers repeated encounters.
    if !c.edits.isEmpty || abs(c.heading) > 0.001 || 0.79 * c.spacing - 0.058 * c.pace * 6 < 0.64 {
      var bins = [SIMD2<Int32>: [Int]]()
      for i in paths.indices {
        let a = paths[i]
        let p = P(a.x, a.y)
        let v = P(a.z, a.w)
        let end = p + 6 * v
        let low = SIMD2<Int32>(floor((simd_min(p, end) - 0.9) / 3))
        let high = SIMD2<Int32>(floor((simd_max(p, end) + 0.9) / 3))
        var seen = Set<Int>()
        for x in low.x...high.x {
          for z in low.y...high.y {
            let cell = SIMD2(x, z)
            for j in bins[cell] ?? [] where seen.insert(j).inserted {
              let b = paths[j]
              let d = p - P(b.x, b.y)
              let dv = v - P(b.z, b.w)
              let r: Float =
                0.29 * (gait[i].x + gait[j].x) + 0.031 * (abs(pushes[i].x) + abs(pushes[j].x))
              let speed2 = max(1e-9, length_squared(dv))
              let t = -dot(d, dv) / speed2
              let gap = r * r - length_squared(d + dv * t)
              if gap < 0 { continue }
              let span = sqrt(gap / speed2)
              if t + span < 0 || t - span > 6 { continue }
              pairs += 1
              for k in [i, j] {
                windows[k].z = min(windows[k].z, t - span - 0.25)
                windows[k].w = max(windows[k].w, t + span + 0.4)
              }
            }
            bins[cell, default: []].append(i)
          }
        }
      }
    }
    // Pack eight-row outfit cohorts in shot order, once. Never switch
    // topology mid-shot or key simulation identity by the packed position.
    var near = [Int]()
    var far = [Int]()
    for first in stride(from: 0, to: c.count, by: 8) {
      let group = first..<min(c.count, first + 8)
      if group.count < 8 || (c.routesEnabled && group.contains { c.edits[$0]?.goal != nil })
        || group.contains(where: { i in
          let w = windows[i]
          return pushes[i].z > 0 || (pushes[i].z == 0 && (w.x <= 6.12 || w.z <= 6.12))
        })
      {
        near.append(contentsOf: group)
      } else {
        far.append(contentsOf: group)
      }
    }
    distant = far.count
    let order = far + near
    slot = Array(repeating: 0, count: c.count)
    for (k, id) in order.enumerated() { slot[id] = k }
    if distant > 0 {
      paths = order.map { paths[$0] }
      gait = order.map { gait[$0] }
      windows = order.map { windows[$0] }
      pushes = order.map { pushes[$0] }
    }
  }
}
