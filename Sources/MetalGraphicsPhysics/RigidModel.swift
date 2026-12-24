import Foundation
import simd

/// SI units. A capsule's spine follows local Y. A plane's local +Y is its front.
public enum RigidShape: Equatable, Sendable {
  case sphere(Float)
  case box(half: SIMD3<Float>)
  case capsule(radius: Float, halfLength: Float)
  case plane
  case convex([SIMD3<Float>])
}

public enum RigidProxy: String, Codable, Sendable, CaseIterable {
  case automatic, box, sphere, capsule, convex, plane
}
public enum RigidJointKind: String, Codable, Sendable, CaseIterable {
  case ball, distance, hinge, fixed, slider
}

public struct RigidJoint: Codable, Equatable, Sendable {
  public var target: UUID
  public var kind: RigidJointKind
  public var anchor, otherAnchor: SIMD3<Float>
  /// Local to the owner. Limits and motor speed use radians or metres for a slider.
  public var axis: SIMD3<Float>
  public var lower, upper, speed, effort: Float
  public var collide: Bool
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

public struct RigidSettings: Codable, Equatable, Sendable {
  public var proxy: RigidProxy = .automatic
  public var mass: Float
  public var friction: Float = 0.6, restitution: Float = 0
  public var velocity = SIMD3<Float>.zero, angular = SIMD3<Float>.zero
  public var group: UInt32 = 1, mask: UInt32 = UInt32.max
  public var joints = [RigidJoint]()
  public var impulses = [RigidImpulse]()
  public init(mass: Float = 1) { self.mass = mass }

  public func validate() throws {
    guard mass == 0 || (0.001...1e6).contains(mass), (0...4).contains(friction),
      (0...1).contains(restitution),
      length(velocity) <= 10000, length(angular) <= 1000, proxy != .plane || mass == 0,
      joints.allSatisfy({
        length($0.axis) > 1e-6 && length($0.axis) < 1e5 && length($0.anchor) < 1e5
          && length($0.otherAnchor) < 1e5 && abs($0.lower) <= 1e5 && abs($0.upper) <= 1e5
          && $0.lower <= $0.upper && abs($0.speed) <= 1e4 && (0...1e7).contains($0.effort)
      }),
      impulses.allSatisfy({
        // The bodies here run six seconds; what a vehicle has around it runs as long as the shot.
        (0..<72_000).contains($0.tick) && length($0.impulse) < 1e6 && length($0.lever) < 1e5
      })
    else { throw ComputeError.invalidBatch }
  }
}
public struct RigidBody: Sendable {
  public let id: UUID
  public let shape: RigidShape
  public var position: SIMD3<Float>
  public var rotation: simd_quatf
  public var settings: RigidSettings
  public init(
    id: UUID = UUID(), shape: RigidShape, position: SIMD3<Float> = .zero,
    rotation: simd_quatf = simd_quatf(real: 1, imag: .zero),
    settings: RigidSettings = RigidSettings()
  ) {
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
  var vertices = [R3](), faces = [R4](), edges = [(Int, Int)]()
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
        if faces.count(where: {
          abs(dot($0, R4(points[i], -1))) < eps * 2 && abs(dot($0, R4(points[j], -1))) < eps * 2
        }) >= 2 {
          edges.append((i, j))
        }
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
  init(_ bodies: [RigidBody]) throws {
    guard (1...4096).contains(bodies.count), Set(bodies.map(\.id)).count == bodies.count else {
      throw ComputeError.invalidBatch
    }
    let ids = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($1.id, $0) })
    let n = bodies.count
    state = Array(repeating: .zero, count: 4 * n)
    shapes = Array(repeating: .zero, count: 2 * n)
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
      let offset = geometry.count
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
        let points = (0..<8).map { k in
          R3(
            k & 1 == 0 ? -half.x : half.x, k & 2 == 0 ? -half.y : half.y,
            k & 4 == 0 ? -half.z : half.z)
        }
        hull = try RigidHull(points)
      case .convex(let points):
        kind = 4
        hull = try RigidHull(points)
      }
      if let hull {
        let h = hull.vertices.reduce(R3.zero) { simd_max($0, simd_abs($1)) }
        let square = h * h
        inertia = (R3(repeating: square.sum()) - square) / 3
        d.z = hull.vertices.map { length($0) }.max()!
        geometry.append(
          R4(Float(hull.vertices.count), Float(hull.faces.count), Float(hull.edges.count), 0))
        geometry += hull.vertices.map { R4($0, 0) }
        geometry += hull.faces
        geometry += hull.edges.map { R4(Float($0.0), Float($0.1), 0, 0) }
      }
      diameter = max(diameter, 2 * d.z)
      shapes[i] = R4(d, 0)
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
  }
}
