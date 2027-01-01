import Foundation
import os
import simd

/// SI units. A capsule's spine follows local Y. A plane's local +Y is its front.
public enum RigidShape: Equatable, Sendable {
  case sphere(Float)
  case box(half: SIMD3<Float>)
  case capsule(radius: Float, halfLength: Float)
  case plane
  case convex([SIMD3<Float>])
  /// As it is, with holes and hollows. Only a `BodyWorld` knows it.
  case exact(ExactShape)

  /// Whether points can be a body: 4 to 32 of them, and not all in a plane. Other shapes always can.
  public var isSolid: Bool {
    guard case .convex(let points) = self else { return true }
    return (try? RigidHull(points)) != nil
  }
}

public enum RigidProxy: String, Codable, Sendable, CaseIterable {
  case automatic, box, sphere, capsule, convex, plane, exact
}
/// How two bodies are joined. A ball turns every way, a hinge about its axis, a slider goes along it, a cone is a ball that leans only so far, as a shoulder does, and turns about its axis only so far.
/// A distance keeps its length, and a spring pulls towards its own. The shaders know them by their order here.
public enum RigidJointKind: String, Codable, Sendable, CaseIterable {
  case ball, distance, hinge, fixed, slider, cone, spring
}

public struct RigidJoint: Codable, Equatable, Sendable {
  public var target: UUID
  public var kind: RigidJointKind
  public var anchor, otherAnchor: SIMD3<Float>
  /// Local to the owner. Limits and motor speed use radians or metres for a slider. For a distance they are metres too, and only count when it has a motor: how much shorter and longer it may get.
  public var axis: SIMD3<Float>
  /// `effort` is the most that its motor can do, in N·m or N: 0 has no motor.
  public var lower, upper, speed, effort: Float
  public var collide: Bool
  // The following only count where joints are solved at once (`BodySettings.linked`), and none is as before.
  /// How far a cone leans to any side, in radians. None: as far as it goes.
  public var swing: Float?
  /// The pull at which it gives way, in N, when that lasts for a tick. None: it holds whatever pulls.
  public var snapsAt: Float?
  /// How hard it goes back to how it was joined: N/m for a slider and a spring, N·m a radian for a ball, a cone and a hinge without a motor. And how much that slows it: N·s/m, or N·m·s.
  public var stiffness, damping: Float?
  /// How much longer it gets by a pull, in m/N, as a real rope does. None: as little as it can.
  public var stretch: Float?
  /// Whether a distance only holds when it is taut, as a line does. Only there when it is so.
  public var isSlack: Bool?
  /// How long a distance or a spring is by itself, in metres. None: as long as at the beginning.
  public var length: Float?
  public init(
    target: UUID, kind: RigidJointKind, anchor: SIMD3<Float> = .zero,
    otherAnchor: SIMD3<Float> = .zero,
    axis: SIMD3<Float> = [0, 0, 1], lower: Float = -.pi, upper: Float = .pi, speed: Float = 0,
    effort: Float = 0, collide: Bool = false
  ) {
    self.target = target
    self.kind = kind
    self.anchor = anchor
    self.otherAnchor = otherAnchor
    self.axis = axis
    self.lower = lower
    self.upper = upper
    self.speed = speed
    self.effort = effort
    self.collide = collide
  }

  /// Whether only a world that solves joints at once knows all that this one has.
  public var needsLinks: Bool {
    kind == .cone || kind == .spring || swing != nil || snapsAt != nil || stiffness != nil || damping != nil || stretch != nil || isSlack != nil || length != nil
  }
  var isValid: Bool {
    let ways = [axis, anchor, otherAnchor].map { length_squared($0).squareRoot() }
    guard ways[0] > 1e-6, ways.allSatisfy({ $0 < 1e5 }), abs(lower) <= 1e5, abs(upper) <= 1e5, lower <= upper, abs(speed) <= 1e4, (0...1e7).contains(effort) else { return false }
    guard (0.01...Float.pi).contains(swing ?? 1), (1e-3...1e9).contains(snapsAt ?? 1), (0...1e9).contains(stiffness ?? 0), (0...1e9).contains(damping ?? 0), (0...1).contains(stretch ?? 0),
          (0...1e5).contains(length ?? 0) else { return false }
    // A spring without any strength is none, and a line that is reeled in is a distance with a motor.
    return (kind != .spring || (stiffness ?? 0) > 0) && !(isSlack == true && effort > 0)
  }
}
public struct RigidImpulse: Codable, Equatable, Sendable {
  public var tick: Int
  public var impulse, lever: SIMD3<Float>
  public init(tick: Int, impulse: SIMD3<Float>, lever: SIMD3<Float> = .zero) {
    self.tick = tick
    self.impulse = impulse
    self.lever = lever
  }
}

/// Holds bodies together as one until something hits them. All with the same `group` move as one body with the mass of all of them,
/// and each keeps its own shape for contacts.
public struct RigidBond: Codable, Hashable, Sendable {
  public var group: UUID
  /// How hard a hit has to be to break it: the change of speed in m/s that it would give the whole. Lying still is 0.08. It does not count with a `tension`.
  public var strength: Float
  /// How much the material between two of them bears, in MPa. With it each holds to each by itself, by the face that they share, and gives way by itself: whoever makes the bodies finds these
  /// faces, for a `BodyWorld` is told of them as `BodyTie`s. Without it the group holds as one, and comes apart as one.
  public var tension: Float?
  /// Whether they do not hold to what stands beside them, as a wall does to its foundation. Only there when it is so, and only counts with a `tension`.
  public var isFree: Bool?
  /// How far apart two faces may be, in metres, and still hold each other: mortar has a width. None: whoever finds them decides. It only counts with a `tension`.
  public var gap: Float?
  public init(group: UUID, strength: Float = 1, tension: Float? = nil) {
    self.group = group
    self.strength = strength
    self.tension = tension
  }

  /// The least and the most that a material may bear, in MPa.
  public static let tensions: ClosedRange<Float> = 0.001...100_000
  var isValid: Bool {
    (0...10_000).contains(strength) && Self.tensions.contains(tension ?? 1) && (0...1).contains(gap ?? 0)
  }
}

/// What makes a thing a rope, a cable or a line: many short links along its curve, each joined to the next (`BodyRope`). It lies on things, winds around them and pulls at what it is tied to.
public struct RigidRope: Codable, Equatable, Sendable {
  /// How an end is held.
  public struct End: Codable, Equatable, Sendable {
    /// What it is tied to. None: it is held in its place, as by a nail.
    public var target: UUID?
    /// Where on that, in its own space.
    public var at: SIMD3<Float>?
    public init(target: UUID? = nil, at: SIMD3<Float>? = nil) {
      self.target = target
      self.at = at
    }
  }
  /// Where its curve begins, and where it ends. None: that end is loose. A closed one has no ends.
  public var first, last: End?
  /// How long it is, in metres, when it hangs from end to end in the line that its weight gives it. None: it lies along a curve that somebody drew, and is as long as that.
  public var length: Float?
  /// What a metre of it weighs, in kg. None: as much as rope of its thickness does (`BodyRope.weight`).
  public var weight: Float?
  /// What it takes to bend it, in N·m²: so many N·m bend it to a radius of a metre. None: as little as a soft one of its thickness (`BodyRope.stiffness`). It goes back to how it lay at the
  /// beginning.
  public var stiffness: Float?
  /// The pull at which it tears, in N, and that at which its ends come off. None: it bears whatever pulls.
  public var snapsAt: Float?
  /// How many links it has. None: as many as its thickness asks for (`BodyRope.count`).
  public var links: Int?
  public init(first: End? = End(), last: End? = End(), length: Float? = nil) {
    self.first = first
    self.last = last
    self.length = length
  }
  var isValid: Bool {
    (0.001...1e5).contains(length ?? 1) && (1e-6...1e5).contains(weight ?? 1) && (0...1e7).contains(stiffness ?? 0) && (1e-3...1e9).contains(snapsAt ?? 1) && (4...4096).contains(links ?? 4)
      && [first, last].allSatisfy { ($0?.at).map { length_squared($0) < 1e10 } ?? true }
  }
}

/// What makes a thing cloth: each point of its mesh goes its own way, held by the threads between them (`BodyCloth`). It falls over things, folds, and hangs from what holds it.
public struct RigidCloth: Codable, Equatable, Hashable, Sendable {
  /// Points of it that something holds.
  public struct Pin: Codable, Equatable, Hashable, Sendable {
    /// Which they are: a side as it lies in the scene (`sides`), its `corners`, those at a side (`top corners`), its `rim`, those `near` what holds them, or a group of its points by its name, as an
    /// operation picks them. Found where the timeline begins, whatever the mesh is like then.
    public var points: String
    /// What holds them. None: they stay in their place, as if they were nailed there.
    public var target: UUID?
    /// How far from the surface of that they are at most, in metres, when they are those `near` it. None: `Pin.near`.
    public var within: Float?
    public init(_ points: String, to target: UUID? = nil, within: Float? = nil) { (self.points, self.target, self.within) = (points, target, within) }

    public var name: String { points.trimmingCharacters(in: .whitespaces) }
    /// Whether what holds them says which they are.
    public var isNear: Bool { name == "near" }
    public static let near: Float = 0.02
    /// The sides of the scene and the ways to them.
    public static let sides: [(name: String, way: SIMD3<Float>)] = [("top", [0, 1, 0]), ("bottom", [0, -1, 0]), ("left", [-1, 0, 0]), ("right", [1, 0, 0]), ("front", [0, 0, 1]), ("back", [0, 0, -1])]
  }
  public var fabric: ClothSettings
  /// Of two that name the same point the first one holds it.
  public var pins: [Pin]
  /// How many seconds are worked out before the first picture, while all else stands still, so that it hangs or lies there already.
  public var settles: Float
  /// What is in it, when it is closed all around: then it is a balloon, a cushion or an air mattress. Nil: air goes through it.
  public var gas: ClothGas?
  public init(fabric: ClothSettings = .cotton, pins: [Pin] = [], settles: Float = 0, gas: ClothGas? = nil) { (self.fabric, self.pins, self.settles, self.gas) = (fabric, pins, settles, gas) }

  /// The most seconds that it can take to settle.
  public static let longest: Float = 60
  static func isValid(_ pins: [Pin], _ settles: Float) -> Bool {
    (0...longest).contains(settles) && pins.count <= 64 && pins.allSatisfy { (1...200).contains($0.points.count) && (0...100).contains($0.within ?? 0) }
  }
  var isValid: Bool { fabric.isValid && gas?.isValid != false && Self.isValid(pins, settles) }
}

/// What makes a thing soft all through, as jelly, foam and rubber are: it is filled with boxes, which are stretched, squeezed and pushed askew, and its mesh goes along with them (`BodyFilling`).
public struct RigidSoft: Codable, Equatable, Hashable, Sendable {
  public var material: SoftSettings
  /// How long the sides of its boxes are, in metres. None: so long that it has about `usual` of them.
  public var cell: Float?
  /// Where something holds it. Of two that name the same place the first one does.
  public var pins: [RigidCloth.Pin]
  /// How many seconds are worked out before the first picture, while all else stands still, so that it lies or hangs there already.
  public var settles: Float
  public init(material: SoftSettings = .foam, cell: Float? = nil, pins: [RigidCloth.Pin] = [], settles: Float = 0) {
    (self.material, self.cell, self.pins, self.settles) = (material, cell, pins, settles)
  }

  public static let usual: Float = 1500
  var isValid: Bool { material.isValid && (0.0001...100).contains(cell ?? 1) && RigidCloth.isValid(pins, settles) }
}

public struct RigidSettings: Codable, Equatable, Sendable {
  public var proxy: RigidProxy = .automatic
  public var mass: Float
  public var friction: Float = 0.6, restitution: Float = 0
  /// How hard it is to keep a round thing rolling, as a share of what presses it down: 0.001 for a ball of steel, 0.01 for one of wood, 0.05 for a floor with a carpet. Of two that touch the
  /// larger counts, so a floor begins with 0. None in scenes saved before there was such a number: they stay as they were.
  public var rolling: Float?
  public var velocity = SIMD3<Float>.zero, angular = SIMD3<Float>.zero
  public var group: UInt32 = 1, mask: UInt32 = UInt32.max
  public var joints = [RigidJoint]()
  public var impulses = [RigidImpulse]()
  public var bond: RigidBond?
  /// Whether each piece of its mesh is a body by itself, as every brick of an array is, and `mass` that of all of them together. Only there when it is so: whoever makes the bodies does it.
  public var pieces: Bool?
  /// Makes it a rope along its curve. Then `mass` says only that it is loose: what it weighs goes by its length. Whoever makes the bodies does it, by `BodyRope`.
  public var rope: RigidRope?
  /// Makes it cloth. Then `mass` says only that it is loose, and `friction` nothing: its fabric has a weight and a grip. Whoever makes the bodies does it, by `BodyCloth`.
  public var cloth: RigidCloth?
  /// Makes it soft all through. Then too `mass` says only that it is loose, and `friction` nothing: its material has a weight and a grip.
  public var soft: RigidSoft?
  public init(mass: Float = 1) { (self.mass, rolling) = (mass, mass > 0 ? 0.01 : 0) }

  public func validate() throws {
    guard mass == 0 || (0.00001...1e6).contains(mass), (0...4).contains(friction),
      (0...1).contains(restitution), (0...1).contains(rolling ?? 0),
      bond.map({ mass > 0 && $0.isValid }) ?? true,
      rope.map({ mass > 0 && $0.isValid && bond == nil && pieces == nil && joints.isEmpty }) ?? true,
      cloth.map({ mass > 0 && $0.isValid && bond == nil && pieces == nil && rope == nil && joints.isEmpty }) ?? true,
      soft.map({ mass > 0 && $0.isValid && bond == nil && pieces == nil && rope == nil && cloth == nil && joints.isEmpty }) ?? true,
      length(velocity) <= 10000, length(angular) <= 1000, proxy != .plane || mass == 0,
      joints.allSatisfy(\.isValid),
      impulses.allSatisfy({
        // The bodies here run six seconds; what a vehicle has around it runs as long as the shot.
        (0..<72_000).contains($0.tick) && length($0.impulse) < 1e6 && length($0.lever) < 1e5
      })
    else { throw ComputeError.invalidBatch }
  }
}
extension RigidSettings {
  /// Whether each point of it goes its own way, as those of cloth and of what is soft do: then it is no solid body.
  public var bends: Bool { cloth != nil || soft != nil }
  /// What holds such a thing, and how many seconds it settles.
  public var pins: [RigidCloth.Pin] {
    get { cloth?.pins ?? soft?.pins ?? [] }
    set { if cloth != nil { cloth!.pins = newValue } else { soft?.pins = newValue } }
  }
  public var settles: Float { cloth?.settles ?? soft?.settles ?? 0 }
}
public struct RigidBody: Sendable {
  public let id: UUID
  public let shape: RigidShape
  public var position: SIMD3<Float>
  public var rotation: simd_quatf
  public var settings: RigidSettings
  /// What cloth meets in place of a convex shape.
  public var cover: BodyCover?
  public init(
    id: UUID = UUID(), shape: RigidShape, position: SIMD3<Float> = .zero,
    rotation: simd_quatf = simd_quatf(real: 1, imag: .zero),
    settings: RigidSettings = RigidSettings(), cover: BodyCover? = nil
  ) {
    self.cover = cover
    self.id = id
    self.shape = shape
    self.position = position
    self.rotation = rotation
    self.settings = settings
  }
}

typealias R3 = SIMD3<Float>
typealias R4 = SIMD4<Float>
typealias U4 = SIMD4<UInt32>

/// Convex topology is cooked once. Store support vertices, outward planes
/// and real boundary edges together without triangulation diagonals.
struct RigidHull {
  var vertices = [R3](), faces = [R4]()
  /// The two ends, and two faces that meet there.
  var edges = [SIMD4<Int32>]()
  init(_ points: [R3]) throws {
    guard (4...32).contains(points.count), points.allSatisfy({ length($0) < 10000 }) else {
      throw ComputeError.invalidBatch
    }
    vertices = points
    let eps: Float = 0.00001
    for i in points.indices {
      for j in (i + 1)..<points.count {
        for k in (j + 1)..<points.count {
          var n = cross(points[j] - points[i], points[k] - points[i])
          if length_squared(n) < 1e-16 { continue }
          n = normalize(n)
          var d = dot(n, points[i])
          if points.contains(where: { dot(n, $0) > d + eps }) {
            n = -n
            d = -d
          }
          guard points.allSatisfy({ dot(n, $0) <= d + eps }),
            !faces.contains(where: { distance($0, R4(n, d)) < eps * 4 })
          else { continue }
          faces.append(R4(n, d))
        }
      }
    }
    guard faces.count >= 4,
      faces.contains(where: { f in points.contains { dot(f, R4($0, -1)) < -eps } })
    else { throw ComputeError.invalidBatch }
    for i in points.indices {
      for j in (i + 1)..<points.count where points[i] != points[j] {
        let sides = faces.indices.filter {
          abs(dot(faces[$0], R4(points[i], -1))) < eps * 2 && abs(dot(faces[$0], R4(points[j], -1))) < eps * 2
        }
        if sides.count >= 2 { edges.append(SIMD4<Int32>(truncatingIfNeeded: SIMD4(i, j, sides[0], sides[1]))) }
      }
    }
    guard !edges.isEmpty else { throw ComputeError.invalidBatch }
  }
}

struct RigidInput {
  var state = [R4](), shapes = [R4](), attributes = [U4](), geometry = [R4](), joints = [R4](),
    events = [R4]()
  var diameter: Float = 0.01
  var jointCount: Int { joints.count / 6 }
  /// The groups that are held together, in the order of the bodies that stand for them after all others.
  var bonds = [UUID]()
  /// `free` are the bodies that something else moves, and that no bond holds. `most` is how many there may be, those that stand for a group included. With `shares`, hulls that are alike are
  /// one in `geometry`, and boxes are not in it: their sizes say all. `guests` are made of some of the bodies too, and what stands for each comes after the groups. `room` is for so many more
  /// behind all these, without a mass. `turning` is by how much some are harder to turn around each of their axes than their shape says, in kg·m².
  init(_ bodies: [RigidBody], free: Set<Int> = [], most: Int = 4096, shares: Bool = false, guests: [BodyGuest] = [], room: Int = 0, turning: [Int: R3] = [:]) throws {
    guard (1...most).contains(bodies.count), Set(bodies.map(\.id)).count == bodies.count else {
      throw ComputeError.invalidBatch
    }
    let hulls = shares ? try Self.hulls(bodies) : [:]
    var places = [[R3]: Int](), exact = [ExactShape: Int]()
    let ids = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($1.id, $0) })
    let held = Self.held(bodies, ids, free)
    bonds = held.map(\.group)
    let n = bodies.count + held.count + guests.count + room
    guard n <= most else { throw ComputeError.invalidBatch }
    state = Array(repeating: .zero, count: 4 * n)
    // Below the sizes and inertias: where each lies in the body that stands for its group, with that body's number, and how it is turned in it.
    shapes = Array(repeating: .zero, count: 4 * n)
    for i in 0..<n {
      shapes[i + 2 * n].w = Float(i)
      shapes[i + 3 * n] = R4(0, 0, 0, 1)
    }
    for (i, b) in bodies.enumerated() {
      let c = b.settings
      try c.validate()
      guard length(b.position) < 1e6, abs(length(b.rotation.vector) - 1) < 0.001 else {
        throw ComputeError.invalidBatch
      }
      let inv: Float = c.mass == 0 ? 0 : 1 / c.mass
      state[i] = R4(b.position, inv)
      state[i + n] = b.rotation.normalized.vector
      state[i + 2 * n] = R4(inv > 0 ? c.velocity : .zero, c.friction)
      state[i + 3 * n] = R4(inv > 0 ? c.angular : .zero, c.restitution)
      var kind: UInt32 = 0
      var d = R3.zero
      var inertia = R3(repeating: 1)
      var offset = geometry.count
      var hull: RigidHull?
      switch b.shape {
      case .plane:
        guard inv == 0 else { throw ComputeError.invalidBatch }
      case .sphere(let r):
        guard (0.0001...10000).contains(r) else { throw ComputeError.invalidBatch }
        kind = 1
        d = R3(r, 0, r)
        inertia = R3(repeating: 0.4 * r * r)
      case .capsule(let r, let h):
        guard (0.0001...10000).contains(r), (0...10000).contains(h) else {
          throw ComputeError.invalidBatch
        }
        kind = 2
        d = R3(r, h, r + h)
        let cyl = h / (h + 2 * r / 3)
        let axial = (0.4 + 0.1 * cyl) * r * r
        let radial =
          cyl * (r * r / 4 + h * h / 3) + (1 - cyl) * (0.4 * r * r + h * h + 0.75 * r * h)
        inertia = R3(radial, axial, radial)
      case .box(let half):
        guard half.min() >= 0.0001, length(half) < 10000 else { throw ComputeError.invalidBatch }
        kind = 3
        if shares {
          let square = half * half
          inertia = (R3(repeating: square.sum()) - square) / 3
          d.z = length(half)
        } else {
          let points = (0..<8).map { k in
            R3(
              k & 1 == 0 ? -half.x : half.x, k & 2 == 0 ? -half.y : half.y,
              k & 4 == 0 ? -half.z : half.z)
          }
          hull = try RigidHull(points)
        }
      case .convex(let points):
        kind = 4
        hull = try hulls[points] ?? RigidHull(points)
        if shares {
          offset = places[points] ?? offset
          places[points] = offset
        }
      case .exact(let shape):
        // What stands is no more than its surface: there is no telling how heavy that is.
        guard shares, shape.isLoose || inv == 0 else { throw ComputeError.invalidBatch }
        kind = shape.isLoose ? 6 : 7
        inertia = shape.inertia
        d.z = shape.reach
        offset = exact[shape] ?? offset
        exact[shape] = offset
        if offset == geometry.count { geometry += shape.rows }
      }
      if let hull {
        let h = hull.vertices.reduce(R3.zero) { simd_max($0, simd_abs($1)) }
        let square = h * h
        inertia = (R3(repeating: square.sum()) - square) / 3
        d.z = hull.vertices.map { length($0) }.max()!
        if offset == geometry.count {
          geometry.append(
            R4(Float(hull.vertices.count), Float(hull.faces.count), Float(hull.edges.count), 0))
          geometry += hull.vertices.map { R4($0, 0) }
          geometry += hull.faces
          geometry += hull.edges.map { R4($0) }
        }
      }
      diameter = max(diameter, 2 * d.z)
      shapes[i] = R4(d, inv)
      if let more = turning[i] { inertia += more * inv }
      shapes[i + n] = R4(R3(repeating: inv) / simd_max(inertia, R3(repeating: 1e-10)), 0)
      attributes.append(U4(kind, UInt32(offset), c.group, c.mask))
      for j in c.joints {
        guard let k = ids[j.target], k != i, c.mass > 0 || bodies[k].settings.mass > 0 else {
          throw ComputeError.invalidBatch
        }
        let axis = normalize(j.axis)
        let relative = bodies[k].rotation.inverse * b.rotation
        let rest = distance(
          b.position + b.rotation.act(j.anchor),
          bodies[k].position + bodies[k].rotation.act(j.otherAnchor))
        let kind = RigidJointKind.allCases.firstIndex(of: j.kind)!
        joints += [
          R4(Float(i), Float(k), Float(kind), j.collide ? 1 : 0), R4(j.anchor, rest),
          R4(j.otherAnchor, j.effort), R4(axis, j.speed), relative.vector,
          R4(j.lower, j.upper, 0, 0),
        ]
      }
      for e in c.impulses { events += [R4(e.impulse, Float(i)), R4(e.lever, Float(e.tick))] }
    }
    for (k, group) in held.enumerated() { hold(group.members, group.strength, as: bodies.count + k, bodies, n) }
    for (k, guest) in guests.enumerated() {
      func single(_ v: SIMD3<Double>) -> R3 { R3(v) }
      let turn = simd_quatf(vector: R4(guest.turn.normalized.vector))
      hold(guest.bodies, 1e12, as: bodies.count + held.count + k, bodies, n, mass: Float(guest.mass), light: Float(1 / guest.mass), turns: single(1 / guest.inertia), at: single(guest.center), turn, .zero, .zero)
    }
    attributes += Array(repeating: U4(5, 0, 0, 0), count: room)
  }

  /// Each hull once, worked out side by side.
  private static func hulls(_ bodies: [RigidBody]) throws -> [[R3]: RigidHull] {
    let all = Array(Set(bodies.compactMap { if case .convex(let points) = $0.shape { points } else { nil } }))
    let made = OSAllocatedUnfairLock(initialState: [[R3]: RigidHull]())
    DispatchQueue.concurrentPerform(iterations: all.count) { i in
      guard let hull = try? RigidHull(all[i]) else { return }
      made.withLock { $0[all[i]] = hull }
    }
    let known = made.withLock { $0 }
    guard known.count == all.count else { throw ComputeError.invalidBatch }
    return known
  }

  /// The bodies that joints take. Nothing else holds them.
  static func jointed(_ bodies: [RigidBody], _ ids: [UUID: Int]) -> Set<Int> {
    var all = Set<Int>()
    for (i, b) in bodies.enumerated() where !b.settings.joints.isEmpty {
      all.insert(i)
      for j in b.settings.joints { if let k = ids[j.target] { all.insert(k) } }
    }
    return all
  }
  private static func held(_ bodies: [RigidBody], _ ids: [UUID: Int], _ free: Set<Int>) -> [(group: UUID, strength: Float, members: [Int])] {
    guard bodies.contains(where: { $0.settings.bond != nil }) else { return [] }
    let free = free.union(jointed(bodies, ids))
    var number = [UUID: Int](), all = [(group: UUID, strength: Float, members: [Int])]()
    for (i, b) in bodies.enumerated() {
      // With a tension they hold by ties, each by itself.
      guard let bond = b.settings.bond, bond.tension == nil, b.settings.mass > 0, !free.contains(i) else { continue }
      if let k = number[bond.group] {
        all[k].members.append(i)
        // The weakest place breaks.
        all[k].strength = min(all[k].strength, bond.strength)
      } else {
        number[bond.group] = all.count
        all.append((bond.group, bond.strength, [i]))
      }
    }
    return all.filter { $0.members.count > 1 }
  }

  /// One body without a shape, at the centre of mass of its members and turned as their inertia lies. A held one has its mass below 0.
  private mutating func hold(_ members: [Int], _ strength: Float, as c: Int, _ bodies: [RigidBody], _ n: Int) {
    var speed = SIMD3<Double>.zero, spin = SIMD3<Double>.zero
    for i in members {
      let m = Double(bodies[i].settings.mass)
      speed += SIMD3<Double>(bodies[i].settings.velocity) * m
      spin += SIMD3<Double>(bodies[i].settings.angular) * m
    }
    let (mass, center, sizes, q) = Self.whole(members.map { i in
      let b = bodies[i], q = b.rotation.normalized
      return (Double(b.settings.mass), SIMD3<Double>(b.position), simd_quatd(ix: Double(q.imag.x), iy: Double(q.imag.y), iz: Double(q.imag.z), r: Double(q.real)), 1 / SIMD3<Double>(R3(shapes[i + n].x, shapes[i + n].y, shapes[i + n].z)))
    })
    let turn = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
    hold(members, strength, as: c, bodies, n, mass: Float(mass), light: Float(1 / mass), turns: R3(1 / simd_max(sizes, SIMD3(repeating: 1e-12))), at: R3(center), turn, R3(speed / mass), R3(spin / mass))
  }
  /// One body that stands for some, with these numbers: what it weighs, 1 over that and over how hard it is to turn around its own axes, where it is and how it goes.
  private mutating func hold(_ members: [Int], _ strength: Float, as c: Int, _ bodies: [RigidBody], _ n: Int, mass: Float, light: Float, turns: R3, at place: R3, _ turn: simd_quatf, _ v: R3, _ w: R3) {
    state[c] = R4(place, light)
    state[c + n] = turn.vector
    state[c + 2 * n] = R4(v, 0)
    state[c + 3 * n] = R4(w, 0)
    shapes[c] = R4(0, 0, 0, light)
    shapes[c + n] = R4(turns, 0)
    shapes[c + 2 * n] = R4(strength, mass, 0, Float(c))
    attributes.append(U4(5, 0, 0, 0))
    for i in members {
      let p = turn.inverse.act(bodies[i].position - place), own = (turn.inverse * bodies[i].rotation.normalized).normalized
      shapes[i + 2 * n] = R4(p, Float(c))
      shapes[i + 3 * n] = own.vector
      state[i].w = -state[i].w
      state[i + 2 * n] = R4(v + cross(w, bodies[i].position - place), state[i + 2 * n].w)
      state[i + 3 * n] = R4(w, state[i + 3 * n].w)
    }
  }

  /// Bodies as one, each with what it weighs, where it is, how it is turned and how hard it is to turn around its own axes: what they weigh together, their centre of mass, and how hard they are to
  /// turn around the axes that they turn evenly about.
  static func whole(_ bodies: [(mass: Double, place: SIMD3<Double>, turn: simd_quatd, inertia: SIMD3<Double>)]) -> (mass: Double, center: SIMD3<Double>, inertia: SIMD3<Double>, turn: simd_quatd) {
    var mass = 0.0, center = SIMD3<Double>.zero
    for b in bodies {
      mass += b.mass
      center += b.place * b.mass
    }
    center /= mass
    var tensor = simd_double3x3(0)
    for b in bodies {
      let m = b.mass, r = b.place - center, turn = simd_double3x3(b.turn)
      tensor += turn * simd_double3x3(diagonal: b.inertia) * turn.transpose
      tensor += simd_double3x3(diagonal: SIMD3(repeating: length_squared(r) * m))
        - simd_double3x3(r * r.x * m, r * r.y * m, r * r.z * m)
    }
    let (sizes, axes) = principal(tensor)
    return (mass, center, sizes, simd_quatd(axes).normalized)
  }
  /// The axes about which it turns without pulling to a side (Jacobi's rotations).
  static func principal(_ tensor: simd_double3x3) -> (SIMD3<Double>, simd_double3x3) {
    var a = tensor, axes = matrix_identity_double3x3
    for _ in 0..<24 {
      let off = [(0, 1), (0, 2), (1, 2)].max { abs(a[$0.0][$0.1]) < abs(a[$1.0][$1.1]) }!
      let (p, q) = off
      if abs(a[p][q]) <= 1e-14 * (abs(a[p][p]) + abs(a[q][q])) { break }
      let angle = 0.5 * atan2(2 * a[p][q], a[q][q] - a[p][p]), c = cos(angle), s = sin(angle)
      var turn = matrix_identity_double3x3
      turn[p][p] = c; turn[q][q] = c; turn[p][q] = -s; turn[q][p] = s
      a = turn.transpose * a * turn
      axes = axes * turn
    }
    if axes.determinant < 0 { axes[0] = -axes[0] }
    return (SIMD3(a[0][0], a[1][1], a[2][2]), axes)
  }
}
