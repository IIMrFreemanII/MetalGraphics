import Foundation
import simd

/// The gas that a closed cloth is blown up with: a balloon, a cushion, an air mattress (docs/Physics.md ▸ Balloons).
public struct ClothGas: Codable, Equatable, Hashable, Sendable {
  /// How much harder it pushes than the air outside once it is blown up, in Pa. This happens before the timeline begins, where the cloth was drawn, while nothing weighs anything. From then on the gas
  /// stays in there: pressed into half the room, all of its pressure is twice as high.
  public var pressure: Float
  /// What it weighs while it pushes no harder than the air outside, in kg/m³. One that weighs less than air rises.
  public var weight: Float

  /// How hard the air outside pushes, in Pa, and what it and helium weigh at 20 °C, in kg/m³.
  public static let outside: Float = 101_325, air: Float = 1.204, helium: Float = 0.166
  public init(pressure: Float = 2000, weight: Float = ClothGas.air) { (self.pressure, self.weight) = (pressure, weight) }
  /// Those that have a name, and the name of the one that it is. Nil for one that weighs something else.
  public static let ready: [(name: String, weight: Float)] = [("air", air), ("helium", helium)]
  public var kind: String? { Self.ready.first { $0.weight == weight }?.name }
  public var isValid: Bool { (-90_000...2e6).contains(pressure) && (0...20).contains(weight) }

  /// How many sides of these triangles have no other that goes the opposite way: 0 when they close around something.
  static func open(_ triangles: [SIMD3<UInt32>]) -> Int {
    var ways = [UInt64]()
    ways.reserveCapacity(3 * triangles.count)
    for t in triangles { for k in 0..<3 { ways.append(UInt64(t[k]) << 32 | UInt64(t[(k + 1) % 3])) } }
    let others = ways.map { $0 << 32 | $0 >> 32 }.sorted()
    ways.sort()
    // Both lists from the smallest on: what is in one of them only.
    var (i, j, open) = (0, 0, 0)
    while i < ways.count || j < others.count {
      if i < ways.count, j < others.count, ways[i] == others[j] { (i, j) = (i + 1, j + 1) } else if j == others.count || (i < ways.count && ways[i] < others[j]) { (i, open) = (i + 1, open + 1) } else { j += 1 }
    }
    return open
  }
  static func surface(_ triangles: some Sequence<SIMD3<Int>>, _ place: (Int) -> SIMD3<Float>) -> Float {
    triangles.reduce(Float(0)) { let a = place($1.x); return $0 + length(cross(place($1.y) - a, place($1.z) - a)) / 2 }
  }
  /// How much room there is in triangles that close around it, in m³: below 0 when they look inwards.
  static func room(_ triangles: some Sequence<SIMD3<Int>>, _ place: (Int) -> SIMD3<Float>) -> Double {
    var sum = 0.0, first: SIMD3<Double>?
    for t in triangles {
      let a = SIMD3<Double>(place(t.x)), b = SIMD3<Double>(place(t.y)), c = SIMD3<Double>(place(t.z)), from = first ?? a
      first = from
      sum += dot(a - from, cross(b - a, c - a))
    }
    return sum / 6
  }
}

extension BodyCloth {
  /// The most that gas in it may push harder than the air outside, in Pa: as large as it is and as easy to stretch, more would burst it. What is open holds nothing.
  public var mostPressure: Float { ClothGas.open(triangles) == 0 ? size.holds(settings) : 0 }
  /// How much is in it as it was drawn, in m³.
  public var room: Float { abs(size.room) }

  /// How large something closed is as it is drawn: its surface, in m², and its room, in m³, below 0 when it looks inwards.
  struct Size {
    let surface, room: Float
    /// The radius of a ball with the same surface, the most room that this could have, and which share of that it has.
    var radius: Float { (surface / (4 * .pi)).squareRoot() }
    var most: Float { surface * radius / 3 }
    var share: Float { min(1, abs(room) / max(most, 1e-20)) }
    /// How many times as long its threads are as they were made, where it was drawn as it is when gas pushes at it from inside: as those of a ball with as much room for its surface. Something flat has
    /// none, and is drawn as it was sewn.
    func stretched(_ settings: ClothSettings, _ gas: ClothGas) -> Float { 1 / (1 - max(0, gas.pressure) * radius * share / (2 * settings.stretch)) }
    /// How hard gas may push, in Pa. The larger a ball gets the more its threads pull, but the more it is pushed too: from twice its size on nothing would hold it any more.
    func holds(_ settings: ClothSettings) -> Float { 0.96 * settings.stretch / (radius * (1 + (1 - 0.96 * share).squareRoot())) }
  }
  var size: Size {
    let t = triangles.lazy.map { SIMD3(Int($0.x), Int($0.y), Int($0.z)) }
    return Size(surface: max(ClothGas.surface(t) { points[$0] }, 1e-12), room: Float(ClothGas.room(t) { points[$0] }))
  }
}

/// What is blown up among the cloths of a world, as the shaders take it (Shaders/Gas.metal).
struct GasInput {
  /// amount: its pressure times its room, all of it, in J: 0 while its valve is open. open: what it has more than the air outside as long as that is so, in Pa. least: in less room it gets no
  /// stiffer, in m³. slows: Pa for each m³/s that it grows. unit: what its room is counted in, in m³, and per: a sixth of 1 over that, below 0 when it looks inwards. lift: kg/m³. rise, begins: how
  /// fast it is blown up, in 1/s, and from which second on; soft: it begins with e to the minus this of `open`. drag: what slows each square metre down while it is, in kg/s. first: the point from
  /// which its room is counted.
  struct Gas {
    var amount: Float = 0, open: Float = 0, least: Float = 0, slows: Float = 0, unit: Float = 1, per: Float = 0, lift: Float = 0, rise: Float = 0, begins: Float = 0, soft: Float = 0, drag: Float = 0
    var first: UInt32
    /// Its room is counted in whole numbers: they reach as far as 16 times `room`, which is below 0 when it looks inwards.
    init(first: Int, room: Float = 1) { (self.first, unit, per) = (UInt32(first), abs(room) / Float(1 << 27), Float(1 << 27) / (6 * room)) }
  }
  /// The numbers of those that are blown up, in the order of `ClothInput.cloths`, and what is told of each.
  var cloths = [Int](), gases = [Gas]()
  /// 32 of the triangles of one, side by side: its number, the first of them, how many, and whether they are its first.
  var parts = [U4]()

  /// Air that goes along with it weighs half as much as what it takes the place of, as for a ball.
  private static let along: Float = 0.5
  /// The fine steps bear it when it is pressed into so much of its room. In still less it gets no stiffer.
  private static let least: Float = 0.6
  /// Something flat that is blown up has at least so much of the room that a ball with its surface has. And something that has more than the second is as good as full.
  private static let blown: Float = 0.3, full: Float = 0.7
  /// How much of how fast it grows is taken from it in a fine step at most.
  private static let most: Float = 0.3
  /// What sound takes away: air in kg/m²s, and how fast sound goes, in m/s.
  private static let sound: (air: Float, speed: Float) = (413, 343)
  /// While it is blown up it is as if it were in oil: that takes so much of its speed in a second. For how many ticks, when it was drawn flat and when it was drawn full.
  private static let thick: Float = 30, ticks: (flat: Int, full: Int) = (120, 40)

  /// What so much room of a gas weighs, and of the air around that goes along.
  static func weight(_ gas: ClothGas, _ room: Float) -> Float { (gas.weight * (1 + gas.pressure / ClothGas.outside) + along * ClothGas.air) * room }
  /// How many ticks one gets to be blown up in.
  static func ticks(_ size: BodyCloth.Size) -> Int { ticks.flat + Int(Float(ticks.full - ticks.flat) * min(1, size.share / full)) }
  /// What the GPU is told while the valve of one is open, so many seconds before the timeline begins until then. It begins with so little that what is flat opens in half of that time: with all of it
  /// that would burst open in a hundredth of a second, and its folds go through each other. What is drawn full gets all of the pressure at once, for its threads are taut already.
  static func opens(_ gas: ClothGas, _ size: BodyCloth.Size, seconds: Float, weight: Float, first: Int) -> Gas {
    var told = Gas(first: first, room: (size.room < 0 ? -1 : 1) * max(abs(size.room), blown * size.most))
    (told.open, told.rise, told.drag) = (gas.pressure, 2 / seconds, thick * weight)
    told.begins = -seconds - min(1, size.share / full) / told.rise
    told.soft = log(max(1, abs(gas.pressure) / (told.drag * size.radius * told.rise)))
    return told
  }

  /// A closed cloth that gas pushes at from inside: its room, in m³, below 0 when it looks inwards, its surface, and how fast its points make room when each square metre of it is pushed by 1 Pa for a
  /// second, in m³/s: each is pushed by a third of the triangles around it.
  struct Breath {
    let room: Double, surface, light: Float
    init(_ triangles: [SIMD3<Int>], points: Int, _ place: (Int) -> R3, mass: (Int) -> Float) {
      var ways = Array(repeating: R3.zero, count: points)
      for t in triangles {
        let a = place(t.x), n = cross(place(t.y) - a, place(t.z) - a)
        for k in 0..<3 { ways[t[k]] += n / 6 }
      }
      (room, surface) = (ClothGas.room(triangles, place), ClothGas.surface(triangles, place))
      light = ways.indices.reduce(Float(0)) { let m = mass($1); return m > 0 ? $0 + length_squared(ways[$1]) / m : $0 }
    }
    /// How fast it swings, in 1/s, when it is pressed into as little as the fine steps should bear.
    func swing(_ gas: ClothGas) -> Float {
      let room = max(Float(abs(room)), GasInput.blown * surface * surface.squareRoot() / (6 * Float.pi.squareRoot()), 1e-12)
      return ((ClothGas.outside + gas.pressure) / room * light).squareRoot() / GasInput.least
    }
    /// What the GPU is told once its valve is shut, when it had so much room, for fine steps that are so long and bear that it swings no faster than `most`.
    func told(_ gas: ClothGas, shut: Float, fine h: Float, most: Float, first: Int) -> Gas {
      let large = max(shut, 1e-12), pushes = ClothGas.outside + gas.pressure, bears = most * most / max(light, 1e-20), stiff = min(pushes / large, bears)
      let ka = (stiff * light).squareRoot() * pow(large * 3 / (4 * .pi), 1 / 3) / GasInput.sound.speed
      var told = Gas(first: first, room: room < 0 ? -large : large)
      told.slows = min(GasInput.sound.air * ka * ka / (1 + ka * ka) / max(surface, 1e-12), GasInput.most / (max(light, 1e-20) * h))
      told.lift = ClothGas.air * (1 + GasInput.along)
      if pushes / large <= bears {
        told.amount = pushes * large
        told.least = max((told.amount / bears).squareRoot(), 0.1 * large)
      } else {
        // It would be too stiff as it is: it pushes as hard as it should, and gives more.
        told.least = (pushes / bears + large) / 2
        told.amount = bears * told.least * told.least
      }
      return told
    }
  }
}
extension GasInput.Gas {
  /// How much harder it pushes than the air outside while it has so much room, once its valve is shut.
  func pressure(_ room: Float) -> Float { let l = max(room, least); return amount / l * (2 - room / l) - ClothGas.outside }
}
