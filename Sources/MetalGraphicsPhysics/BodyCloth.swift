import Foundation
import simd

/// What a cloth is made of, and the air around it (docs/Physics.md ▸ Cloth).
public struct ClothSettings: Codable, Equatable, Hashable, Sendable {
  /// In kg for each square metre.
  public var weight: Float
  /// How hard it is to stretch along its threads and across them, and to pull askew to them: what would pull a strip 1 m wide to twice its length, in N/m.
  public var stretch: Float, shear: Float
  /// How hard it is to bend: what holds a strip 1 m wide in a bow with a radius of 1 m, in N·m.
  public var bend: Float
  /// In metres. It lies on others and on itself as if it were at least `least` thick.
  public var thickness: Float
  /// Its friction. With something else the square root of both, one times the other, counts, as among bodies.
  public var grip: Float
  /// How fast the air goes, in m/s, what share of that comes in gusts, from 0 to 1, and how large these are, in metres.
  public var wind: SIMD3<Float>, gusts: Float, gustSize: Float

  public static let least: Float = 0.001
  public init(weight: Float = 0.15, stretch: Float = 2000, shear: Float? = nil, bend: Float = 2e-5, thickness: Float = 0.0004, grip: Float = 0.4, wind: SIMD3<Float> = .zero, gusts: Float = 0.4, gustSize: Float = 2) {
    (self.weight, self.stretch, self.shear, self.bend, self.thickness, self.grip) = (weight, stretch, shear ?? stretch / 50, bend, thickness, grip)
    (self.wind, self.gusts, self.gustSize) = (wind, gusts, gustSize)
  }
  public var isValid: Bool {
    (0.005...50).contains(weight) && (1...1e6).contains(stretch) && (0...1e6).contains(shear) && (0...10).contains(bend) && (1e-6...0.05).contains(thickness) && (0...4).contains(grip)
      && length(wind) < 200 && (0...1).contains(gusts) && (0.01...1e4).contains(gustSize)
  }

  /// Fabrics as one has them at hand.
  public static let silk = ClothSettings(weight: 0.07, stretch: 1000, bend: 6e-6, thickness: 0.00015, grip: 0.25)
  public static let cotton = ClothSettings()
  public static let denim = ClothSettings(weight: 0.4, stretch: 8000, bend: 3e-4, thickness: 0.0009, grip: 0.5)
  public static let wool = ClothSettings(weight: 0.27, stretch: 2000, bend: 3e-5, thickness: 0.0012, grip: 0.55)
  public static let leather = ClothSettings(weight: 0.9, stretch: 20000, shear: 4000, bend: 3e-3, thickness: 0.0016, grip: 0.6)
  public static let rubber = ClothSettings(weight: 1.1, stretch: 1500, shear: 500, bend: 1.2e-4, thickness: 0.001, grip: 1)
  /// What is blown up: a rubber balloon as thin as it is when it is full, the skin of an air mattress, and the film of a balloon that shines.
  public static let latex = ClothSettings(weight: 0.012, stretch: 500, shear: 170, bend: 1e-7, thickness: 0.00002, grip: 1)
  public static let vinyl = ClothSettings(weight: 0.32, stretch: 4000, shear: 1400, bend: 2e-5, thickness: 0.00025, grip: 0.6)
  public static let foil = ClothSettings(weight: 0.04, stretch: 15_000, shear: 5500, bend: 5e-6, thickness: 0.00003, grip: 0.3)
  /// All of them by their names.
  public static let ready: [(name: String, fabric: ClothSettings)] = [
    ("silk", silk), ("cotton", cotton), ("denim", denim), ("wool", wool), ("leather", leather), ("rubber", rubber), ("latex", latex), ("vinyl", vinyl), ("foil", foil),
  ]
  /// The name of the one that it is, whatever its wind. Nil for one with numbers of its own.
  public var name: String? {
    var still = self
    (still.wind, still.gusts, still.gustSize) = (.zero, Self.cotton.gusts, Self.cotton.gustSize)
    return Self.ready.first { $0.fabric == still }?.name
  }
}

/// A point of a cloth that something holds: a body, wherever that goes, or nothing but its place.
public struct ClothPin: Codable, Equatable, Hashable, Sendable {
  public var point: Int, body: Int?
  public init(_ point: Int, to body: Int? = nil) { (self.point, self.body) = (point, body) }
}

/// A cloth among solid bodies: a surface of triangles that hangs by its threads, bends, and touches itself and all else (docs/Physics.md ▸ Cloth).
public struct BodyCloth: Sendable {
  public let id: UUID
  /// Where its points are in the world as the timeline begins. Triangles hang together where they have the same point, and not where they only have points in the same place.
  public var points: [SIMD3<Float>]
  public var triangles: [SIMD3<UInt32>]
  /// The same points as the cloth was made, where nothing pulls at its threads. Nil when that is how it begins.
  public var made: [SIMD3<Float>]?
  /// The way along one half of its threads, as it was made. The others go across.
  public var threads: SIMD3<Float>
  /// How fast its points are as it begins, in m/s. Nil when it rests.
  public var speeds: [SIMD3<Float>]?
  public var settings: ClothSettings
  public var pins: [ClothPin]
  /// How many ticks it gets before the first one, while all bodies stand still, so that it already hangs there or lies as it begins. Of all that get any each gets as many as the one that gets most.
  public var settles: Int
  /// What it touches, as `RigidSettings` has it.
  public var group: UInt32, mask: UInt32
  /// What it is filled with: then it is soft all through, a surface that closes around that. It has no threads: of `settings` only the air and the thickness count, and what is held of it are nodes of the
  /// filling, whose numbers `pins` has then.
  public var filling: BodyFilling?
  /// What it is blown up with, when it closes around that. Nil for one that air goes through.
  public var gas: ClothGas?
  /// What it does in a world that comes before the one it was given for (`BodyWorld.before`): there it is blown up where it was drawn, for so many seconds, or moves as it will later, or is held.
  enum Before: Equatable { case blows(seconds: Float), settles, stands }
  var before: Before?

  public init(id: UUID = UUID(), points: [SIMD3<Float>], triangles: [SIMD3<UInt32>], made: [SIMD3<Float>]? = nil, threads: SIMD3<Float> = [1, 0, 0], speeds: [SIMD3<Float>]? = nil,
              settings: ClothSettings = ClothSettings(), pins: [ClothPin] = [], settles: Int = 0, group: UInt32 = 1, mask: UInt32 = .max, filling: BodyFilling? = nil, gas: ClothGas? = nil) {
    (self.id, self.points, self.triangles, self.made, self.threads, self.speeds) = (id, points, triangles, made, threads, speeds)
    (self.settings, self.pins, self.settles, self.group, self.mask, self.filling, self.gas) = (settings, pins, settles, group, mask, filling, gas)
  }

  /// The most triangles that may meet at a point, the most cloths of a world, and the most points and triangles of all of them.
  static let around = 4095, cloths = 4095, most = 4 << 20

  /// Says what is wrong with it, among so many bodies.
  func check(bodies: Int) throws {
    guard settings.isValid, length(threads) > 1e-6, length(threads) < 1e6, (0...BodyWorld.longest).contains(settles) else { throw ComputeError.invalidBatch }
    guard !triangles.isEmpty, points.count <= Self.most, triangles.count <= Self.most else { throw ComputeError.failed(triangles.isEmpty ? "A cloth needs a surface." : "A cloth can have \(Self.most) points at most.") }
    guard made.map({ $0.count == points.count }) ?? true, speeds.map({ $0.count == points.count }) ?? true else { throw ComputeError.invalidBatch }
    for list in [points, made ?? [], speeds ?? []] { guard list.allSatisfy({ simd_reduce_max(simd_abs($0)) < 8000 }) else { throw ComputeError.failed("A cloth has to stay within 8 km of the middle of the scene.") } }
    var many = [Int](repeating: 0, count: points.count)
    for t in triangles {
      guard t.x != t.y, t.y != t.z, t.z != t.x, Int(simd_reduce_max(t)) < points.count else { throw ComputeError.invalidBatch }
      for k in 0..<3 { many[Int(t[k])] += 1 }
    }
    // Each of them takes two rows of a point where gas pushes too.
    let around = gas == nil ? Self.around : Self.around / 2
    guard many.max()! <= around else { throw ComputeError.failed("More than \(around) triangles of a cloth meet at a point.") }
    try filling?.check(points: points.count)
    if let gas {
      guard gas.isValid else { throw ComputeError.invalidBatch }
      guard filling == nil else { throw ComputeError.failed("What is soft all through cannot be blown up too.") }
      let open = ClothGas.open(triangles)
      guard open == 0 else { throw ComputeError.failed("Only what is closed can be blown up: \(open) sides of its triangles are open.") }
      let holds = size.holds(settings)
      guard gas.pressure <= holds else { throw ComputeError.failed("So much pressure would burst it: as large as it is, and as easy to stretch, it holds \(Int(holds)) Pa.") }
    }
    var held = Set<Int>()
    let holds = filling?.nodes.indices ?? points.indices
    guard pins.allSatisfy({ holds.contains($0.point) && held.insert($0.point).inserted && $0.body.map { (0..<bodies).contains($0) } ?? true }) else { throw ComputeError.invalidBatch }
  }
}
