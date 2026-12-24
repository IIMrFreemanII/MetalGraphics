import Foundation
import simd

/// Somebody at the wheel, who holds a speed, shifts, and follows the world's path where there is one. Without one they go straight on
/// until somebody else steers. They have the pedals, the wheel and the stick for it, as anybody who takes over from them. They look at
/// how fast the vehicle goes, where it is and how fast the engine turns.
public struct MachineDriver: Equatable, Sendable {
  public struct Gear: Equatable, Sendable {
    /// What the gear's control is set to for it.
    public var number: Int
    /// How far the engine turns, in radians, for each metre.
    public var ratio: Double
    public init(_ number: Int, ratio: Double) {
      self.number = number
      self.ratio = ratio
    }
  }
  /// Controls: whether they drive, and how fast at most, in `unit` metres a second.
  public var on, speed: Int
  public var unit: Double
  /// What they work. Without a path they take the wheel only while its control is at 0; the starter they use when the engine stands.
  public var throttle, clutch, gear: Int
  public var brake, steering, starter: Int?
  /// The engine's shaft.
  public var engine: Int
  /// From the lowest, all forwards.
  public var gears: [Gear]
  /// The engine speeds between which they pull away, rad/s.
  public var low, high: Double
  /// The engine speeds at which they shift up, at little throttle and at all of it.
  public var easy, hard: Double
  /// The part of the tyres' grip that they use in bends.
  public var bends: Double
  public init(
    on: Int, speed: Int, unit: Double = 1 / 3.6, throttle: Int, brake: Int? = nil, clutch: Int, gear: Int, steering: Int? = nil, starter: Int? = nil, engine: Int,
    gears: [Gear], low: Double, high: Double, easy: Double, hard: Double, bends: Double = 0.6
  ) {
    self.on = on
    self.speed = speed
    self.unit = unit
    self.throttle = throttle
    self.brake = brake
    self.clutch = clutch
    self.gear = gear
    self.steering = steering
    self.starter = starter
    self.engine = engine
    self.gears = gears
    self.low = low
    self.high = high
    self.easy = easy
    self.hard = hard
    self.bends = bends
  }
}

/// How a driver gets on.
public struct MachineDrive: Equatable, Sendable {
  /// Metres along the path, and how far the middle between the axles is to the left of it. Nil without a path.
  public var along, aside: Double?
  /// How fast they mean to go here, m/s.
  public var wanted: Double
}

extension MachinePath {
  /// The way as a line of many short pieces, each about `step` long. It goes through every point, and its bend changes without a jump.
  public func line(_ step: Double = 0.25) -> [SIMD3<Double>] {
    var knots = [SIMD3<Double>]()
    for p in points where knots.last.map({ simd_distance($0, p) > 1e-4 }) ?? true { knots.append(p) }
    let loops = closed && knots.count > 2
    if loops, simd_distance(knots[0], knots[knots.count - 1]) < 1e-4 { knots.removeLast() }
    let count = knots.count
    guard count > 1 else { return knots }
    let pieces = loops ? count : count - 1
    func at(_ i: Int) -> Int { (i + count) % count }
    let long = (0..<pieces).map { simd_distance(knots[$0], knots[at($0 + 1)]) }
    // How it bends at each point. An open way ends without a bend.
    var bend = [SIMD3<Double>](repeating: .zero, count: count)
    for _ in 0..<80 {
      var change = 0.0
      for i in 0..<count where loops || (i > 0 && i < count - 1) {
        let before = long[loops ? at(i - 1) : i - 1], after = long[i]
        let want = 6 * ((knots[at(i + 1)] - knots[i]) / after - (knots[i] - knots[at(i - 1)]) / before)
        let new = (want - before * bend[at(i - 1)] - after * bend[at(i + 1)]) / (2 * (before + after))
        change = max(change, simd_distance(new, bend[i]))
        bend[i] = new
      }
      if change < 1e-10 { break }
    }
    var out = [SIMD3<Double>]()
    for i in 0..<pieces {
      let h = long[i], parts = max(1, Int((h / step).rounded(.up)))
      for k in 0..<parts {
        let t = Double(k) / Double(parts), s = 1 - t, p = knots[i], q = knots[at(i + 1)]
        let more = (bend[i] * (s * s * s - s) + bend[at(i + 1)] * (t * t * t - t)) * (h * h / 6)
        out.append(p * s + q * t + more)
      }
    }
    if !loops { out.append(knots[count - 1]) }
    return out
  }
}

/// The path as a driver sees it before they set off: how it bends and how fast it can be driven, every quarter of a metre.
final class DriveCourse {
  static let step = 0.25
  let closed: Bool
  let length: Double
  let count: Int
  /// The accelerations they allow in bends and before them.
  let side: Double
  private let gap: Double
  private let place, way: [V3], bend, fast: [Double]

  init(_ path: MachinePath, up: V3, side: Double, stop: Double) throws {
    let line = path.line(0.1).map { $0 - up * simd_dot($0, up) }
    let loops = path.closed && line.count > 2
    guard line.count > 1 else { throw MachineError("A path needs two points or more.") }
    guard line.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw MachineError("A point of the path is not finite.") }
    // The same line in equal pieces.
    var sums = [0.0]
    for i in 1..<(line.count + (loops ? 1 : 0)) { sums.append(sums[i - 1] + simd_distance(line[i - 1], line[i % line.count])) }
    let all = sums.last!
    guard all > 0.5 else { throw MachineError("The path is too short to drive.") }
    let pieces = max(2, Int((all / Self.step).rounded())), gap = all / Double(pieces), count = loops ? pieces : pieces + 1
    var place = [V3](), k = 0
    for i in 0..<count {
      let s = min(all, Double(i) * gap)
      while k + 2 < sums.count, sums[k + 1] < s { k += 1 }
      let t = (s - sums[k]) / max(1e-12, sums[k + 1] - sums[k])
      place.append(line[k] + (line[(k + 1) % line.count] - line[k]) * t)
    }
    func at(_ i: Int) -> Int { loops ? (i + count) % count : min(count - 1, max(0, i)) }
    let way = (0..<count).map { simd_normalize(place[at($0 + 1)] - place[at($0 - 1)]) }
    let turn = (0..<count).map { i -> Double in
      let a = way[at(i - 1)], b = way[at(i + 1)], span = Double(loops ? 2 : at(i + 1) - at(i - 1)) * gap
      return atan2(simd_dot(up, simd_cross(a, b)), simd_dot(a, b)) / span
    }
    // As a mean over a metre: nobody steers at every point.
    let bend = (0..<count).map { i in (-2...2).reduce(0) { $0 + turn[at(i + $1)] } / 5 }
    var fast = bend.map { ($0 == 0 ? 1e4 : min(1e4, side / abs($0))) }
    if !loops { fast[count - 1] = 0 }
    // What a tyre holds in a bend it does not brake with.
    for i in stride(from: loops ? 2 * count - 1 : count - 2, through: 0, by: -1) {
      let k = i % count, next = fast[at(k + 1)], used = min(1, abs(bend[k]) * next / side)
      fast[k] = min(fast[k], next + 2 * stop * gap * max(0.1, (1 - used * used).squareRoot()))
    }
    (self.closed, self.length, self.count, self.gap, self.side) = (loops, all, count, gap, side)
    (self.place, self.way, self.bend, self.fast) = (place, way, bend, fast.map { $0.squareRoot() })
  }

  private func at(_ i: Int) -> Int { closed ? ((i % count) + count) % count : min(count - 1, max(0, i)) }
  /// The nearest place of all.
  func nearest(_ x: V3) -> Double { Double(place.indices.min { simd_distance_squared(place[$0], x) < simd_distance_squared(place[$1], x) }!) * gap }
  /// The nearest place to `x` near one that was, and how far left of the way it lies.
  func follow(_ s: Double, _ x: V3, up: V3) -> (s: Double, aside: Double) {
    var i = at(Int((s / gap).rounded()))
    for _ in 0..<count {
      let here = simd_distance_squared(place[i], x), next = at(i + 1), last = at(i - 1)
      if simd_distance_squared(place[next], x) < here { i = next } else if simd_distance_squared(place[last], x) < here { i = last } else { break }
    }
    let d = x - place[i], along = simd_dot(d, way[i]), side = simd_cross(up, way[i])
    var now = Double(i) * gap + min(gap, max(-gap, along))
    if closed { now = now < 0 ? now + length : now >= length ? now - length : now } else { now = min(length, max(0, now)) }
    return (now, simd_dot(d, side) - bend[i] * along * along / 2)
  }
  @inline(__always) private func mix(_ s: Double, _ of: [Double]) -> Double {
    let x = s / gap, i = Int(x.rounded(.down)), t = x - Double(i)
    return of[at(i)] * (1 - t) + of[at(i + 1)] * t
  }
  func bend(_ s: Double) -> Double { mix(s, bend) }
  func fast(_ s: Double) -> Double { mix(s, fast) }
  func way(_ s: Double) -> V3 {
    let x = s / gap, i = Int(x.rounded(.down)), t = x - Double(i)
    return simd_normalize(way[at(i)] * (1 - t) + way[at(i + 1)] * t)
  }
}

/// What a driver keeps in mind from one moment to the next. It is part of the state, so that they do the same again.
enum Drive {
  static let phase = 0, since = 1, clutch = 2, throttle = 3, brake = 4, gear = 5, steering = 6, along = 7, foot = 8, trim = 9, aside = 10, wanted = 11, starter = 12, pedal = 13
  /// Without a path: 1 once they go along a straight line, and the seconds they look for one before; which way that goes and a place on it, seen from above.
  static let straight = 14, way = 15, first = 16, second = 17, size = 18
  /// Off; on the road; pulling the clutch; moving the stick; letting the clutch out.
  static let off = 0.0, on = 1.0, pull = 2.0, stick = 3.0, release = 4.0

  /// How much of what the engine turns too fast by in the lowest gear a vehicle gains when the clutch bites: an engine weighs in
  /// it like a third of the vehicle, and it still burns a little after the pedal is up.
  static let gives = 0.4

  /// What they see: the engine's speed and the gear that is in; how the vehicle goes forwards; its middle between the axles, which way
  /// that moves and how fast it turns, seen from above.
  struct Seen {
    var engine: Double, gear: Int, speed: Double
    var place, way: V3, turning: Double
  }
  /// What they know of the vehicle: metres between its axles, how far a wheel turns for all of the steering, and how much it
  /// brakes with all of the brake; and the acceleration they allow in bends.
  struct Knows {
    var base = 1.0, steers = 0.0, stops = 0.0, side = 5.9
    /// What the tyres hold now on a dry road, as a part of their load and of what the path was planned with.
    var grip = 1.0
    var holds = 1.0
    /// What water leaves of that while they stand, and how much of it is lost for each (m/s)². Nil on a dry road.
    var wet: (share: Double, lifts: Double)?
    /// How fast they can go here where that would be `dry` with the tyres as they were.
    func fast(_ dry: Double) -> Double {
      let v = dry * holds.squareRoot()
      return wet.map { WetRoad.drives(v, $0.share, $0.lifts) } ?? v
    }
    /// The part of the grip that is left at a speed.
    func left(_ v: Double) -> Double { wet.map { $0.share * max(WetRoad.least, 1 - $0.lifts * v * v) } ?? 1 }
  }
  /// What they steer along: which way it goes here, how it bends here and where they look, and how far they are to its left.
  private struct Guide {
    var way: V3, bend = 0.0, soon = 0.0, aside: Double
  }

  static func go(_ d: MachineDriver, _ seen: Seen, _ knows: Knows, _ course: DriveCourse?, up: V3, waiting: Bool, mind: UnsafeMutablePointer<Double>, given: UnsafePointer<Double>, _ h: Double) {
    if mind[phase] == off {
      for i in 0..<size { mind[i] = 0 }
      mind[phase] = on
      mind[clutch] = min(1, max(0, given[d.clutch]))
      mind[gear] = Double(seen.gear)
      if let c = d.steering { mind[steering] = min(1, max(-1, given[c])) }
      if let c = course { mind[along] = c.nearest(seen.place) }
    }
    mind[since] += h
    let v = seen.speed, sees = 0.25
    var limit = max(0, given[d.speed] * d.unit), slowing = 0.0, there = false
    // Never so fast that the tyres nearly float.
    if let w = knows.wet { limit = min(limit, 0.7 / w.lifts.squareRoot()) }
    if let c = course {
      let now = c.follow(mind[along], seen.place, up: up)
      (mind[along], mind[aside]) = (now.s, now.aside)
      // A little ahead, as their feet need time.
      let ahead = now.s + max(0, v) * 0.15, plan = knows.fast(c.fast(ahead))
      if plan < limit {
        limit = plan
        slowing = min(0, (plan * plan - pow(knows.fast(c.fast(ahead - 1)), 2)) / 2)
      }
      there = !c.closed && c.length - now.s < 0.5 && v < 0.5
      if !there {
        let guide = Guide(way: c.way(now.s), bend: c.bend(now.s), soon: c.bend(now.s + max(0, v) * sees), aside: now.aside)
        limit = min(limit, steer(d, seen, knows, guide, up: up, mind, h))
      }
    } else if let c = d.steering {
      let hand = min(1, max(-1, given[c]))
      if hand == 0, knows.steers != 0, let guide = ahead(seen, up: up, mind, h) { limit = min(limit, steer(d, seen, knows, guide, up: up, mind, h)) } else {
        mind[steering] = hand
        mind[trim] = 0
        if hand != 0 { mind[straight] = 0 }
      }
    }
    mind[wanted] = there ? 0 : limit
    guard !waiting else {
      // Until the time line begins they stand on the brake.
      (mind[clutch], mind[throttle], mind[brake], mind[gear], mind[starter]) = (1, 0, 0.5, 0, 0)
      return
    }
    // The feet: what they want to speed up by.
    let faster = slowing + 1.5 * (limit - v), stands = there || limit < 0.3 && v < 0.5
    // Slower than the engine turns in the lowest gear: the clutch holds the speed, and the brake is near.
    let creeps = limit * d.gears[0].ratio < d.low
    // Away from standing: what the engine turns too fast by still goes into the vehicle once the clutch holds.
    let place = d.gears.firstIndex { $0.number == seen.gear }, engine = seen.engine
    let soon = v + (place == 0 && !creeps ? gives * max(0, engine / d.gears[0].ratio - v) : 0)
    if faster < (creeps ? -0.25 : -0.8) || stands {
      mind[foot] = max(0, mind[foot] - h * 4)
      mind[brake] = stands ? 0.4 : min(1, max(0, -faster - (creeps ? 0 : 0.3)) / max(0.1, knows.stops))
      // The front wheels lock first, at three quarters of what all four could do. In the wet that is soon.
      if !stands, knows.wet != nil { mind[brake] = min(mind[brake], 0.65 * knows.grip * 9.81 * knows.left(v) / max(0.1, knows.stops)) }
    } else {
      mind[brake] = 0
      if creeps { mind[foot] = max(0, mind[foot] - h) } else if abs(limit - v) < 0.6 { mind[foot] = min(1, max(0, mind[foot] + h * 0.4 * (limit - soon))) }
    }
    var gas = mind[brake] > 0 ? 0 : min(1, max(0, mind[foot] + 0.5 * (limit - soon)))
    mind[pedal] += (gas - mind[pedal]) * min(1, 2 * h)
    // No more than the tyres take: what the driven wheels are faster by. In a bend they have less to spare.
    let used = course.map { min(1, abs($0.bend(mind[along])) * v * v / ($0.side * knows.left(v))) } ?? 0
    if let p = place, mind[clutch] < 0.5 {
      let slip = (engine / d.gears[p].ratio - v) / max(4, v)
      gas = min(gas, max(0, 1 - (slip - 0.08 + 0.05 * used) / (0.12 - 0.06 * used)))
    }
    gears(d, engine, place, gas, stands: stands, limit: limit, v: v, mind, h)
  }
  /// The straight line they began to go along once nobody else steered and the vehicle went straight.
  private static func ahead(_ seen: Seen, up: V3, _ mind: UnsafeMutablePointer<Double>, _ h: Double) -> Guide? {
    let one = simd_normalize(simd_cross(up, abs(up.x) < 0.9 ? V3(1, 0, 0) : V3(0, 0, 1))), two = simd_cross(up, one)
    if mind[straight] < 1 {
      // After a bend the vehicle takes a moment to go straight.
      mind[straight] += h
      guard abs(seen.turning) < 0.02 || mind[straight] > 0.5 else { return nil }
      mind[straight] = 1
      mind[way] = atan2(simd_dot(seen.way, two), simd_dot(seen.way, one))
      (mind[first], mind[second]) = (simd_dot(seen.place, one), simd_dot(seen.place, two))
    }
    let along = one * cos(mind[way]) + two * sin(mind[way])
    return Guide(way: along, aside: simd_dot(seen.place - one * mind[first] - two * mind[second], simd_cross(up, along)))
  }

  /// The wheel, so that the vehicle bends its way as the path does, and a little more towards it. Gives how fast that can be driven.
  private static func steer(_ d: MachineDriver, _ seen: Seen, _ knows: Knows, _ guide: Guide, up: V3, _ mind: UnsafeMutablePointer<Double>, _ h: Double) -> Double {
    guard d.steering != nil, knows.steers != 0 else { return .infinity }
    let v = max(0, seen.speed), way = guide.way, side = knows.side * knows.left(v)
    let off = atan2(simd_dot(up, simd_cross(way, seen.way)), simd_dot(way, seen.way))
    // It goes back to the path at half a right angle at most, and no bend is narrower than the tyres or the wheels allow.
    // The faster it goes the later it answers to the wheel, and a hand as quick as at 80 km/h would make it swerve.
    let calm = min(1, 22 / max(1, v)), quick = min(0.45, 3.4 * calm / max(1, v)), back = -1.8 * quick * (off + min(0.7, max(-0.7, quick * guide.aside / 1.8)))
    let narrow = min(tan(abs(knows.steers)) / knows.base, 1.2 * side / max(1, v * v))
    let want = min(narrow, max(-narrow, guide.soon + back))
    if v > 2, abs(back) < 0.05 {
      // What the tyres slip by, they learn.
      let does = seen.turning / v
      mind[trim] = min(0.15, max(-0.15, mind[trim] + h * 1.5 * calm * (guide.bend + back - does) * knows.base * min(1, v / 8)))
    } else { mind[trim] *= 1 - min(1, h) }
    let angle = atan(knows.base * want) + mind[trim]
    let hand = min(1, max(-1, angle / knows.steers)), most = 3 * h
    mind[steering] += min(most, max(-most, hand - mind[steering]))
    return max(3, (side / max(1e-6, abs(back))).squareRoot())
  }

  /// The clutch, the stick and the throttle between them.
  private static func gears(_ d: MachineDriver, _ engine: Double, _ place: Int?, _ gas: Double, stands: Bool, limit: Double, v: Double, _ mind: UnsafeMutablePointer<Double>, _ h: Double) {
    func enter(_ next: Double) {
      mind[phase] = next
      mind[Drive.since] = 0
    }
    let since = mind[Drive.since], wants = d.gears.firstIndex { Double($0.number) == mind[gear] } ?? 0
    var clutch = 0.0, throttle = gas, quick = 1 / 0.12
    mind[starter] = d.starter != nil && engine < 0.6 * d.low ? 1 : 0
    func turns(_ p: Int) -> Double { max(0, v) * d.gears[p].ratio }
    switch mind[phase] {
    case pull:
      clutch = 1
      throttle = 0
      if mind[Drive.clutch] > 0.95 { enter(stick) }
    case stick:
      clutch = 1
      // On the way down the engine has to come up.
      let meet = turns(wants)
      throttle = meet > engine + 10 ? min(0.6, (meet - engine) / 150) : 0
      if place == wants, since > 0.05 { enter(release) }
    default:
      // The gear for this speed: a higher one once the engine is fast for what is asked of it, a lower one when it is slow.
      let press = mind[pedal], fast = d.easy + (d.hard - d.easy) * min(1, max(0, (press - 0.35) / 0.5))
      var next = wants
      if place != wants { next = max(0, wants) } else if mind[phase] == on, since > 0.4 {
        if wants + 1 < d.gears.count, turns(wants) > d.hard || turns(wants) > fast && since > 1 && press > 0.02 { next = wants + 1 }
        if wants > 0, turns(wants) < 0.85 * d.high || turns(wants - 1) < 0.65 * fast && since > 1 { next = wants - 1 }
      }
      if next != wants || place != wants {
        mind[gear] = Double(d.gears[next].number)
        enter(pull)
        clutch = 1
        throttle = 0
        break
      }
      let bound = turns(wants)
      if bound < 0.9 * d.low, gas < 0.01 {
        // Coming to a stop, or standing in gear.
        clutch = 1
      } else if engine < d.low { clutch = 1 } else if bound < d.high, engine - bound > 0.05 * d.high, v < 0.9 * limit {
        // Away from standing: the clutch slips as far as the engine keeps its speed.
        clutch = min(1, max(0, (d.high - engine) / (d.high - d.low)))
      }
      if wants == 0, limit * d.gears[0].ratio < d.low { clutch = max(clutch, min(1, 1 - (limit + 0.15 - v) / 0.5)) }
      if mind[phase] == release {
        quick = 1 / 0.25
        throttle = gas * (1 - 0.7 * mind[Drive.clutch])
        if mind[Drive.clutch] < 0.02 || since > 1 { enter(on) }
      } else if clutch < mind[Drive.clutch] { quick = 1 / 0.6 }
    }
    mind[Drive.clutch] += min(quick * h, max(-quick * h, clutch - mind[Drive.clutch]))
    mind[Drive.throttle] = throttle
  }
}
