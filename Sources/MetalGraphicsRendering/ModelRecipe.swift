import Foundation
import simd

public enum SurfaceDomain: String, Codable, Sendable, CaseIterable {
  case point, edge, corner, face
}
public protocol SurfaceElement { static var domain: SurfaceDomain { get } }
extension PointDomain: SurfaceElement { public static var domain: SurfaceDomain { .point } }
extension CornerDomain: SurfaceElement { public static var domain: SurfaceDomain { .corner } }
extension EdgeDomain: SurfaceElement { public static var domain: SurfaceDomain { .edge } }
extension PrimitiveDomain: SurfaceElement { public static var domain: SurfaceDomain { .face } }

extension AttributeKey where Domain == EdgeDomain, Value == Float {
  public static var crease: Self { Self("edge.crease", default: 0) }
  public static var strain: Self { Self("edge.strain") }
}
extension AttributeKey where Domain == PrimitiveDomain, Value == Float {
  public static var region: Self { Self("face.region") }
  public static var area: Self { Self("face.area") }
}
extension AttributeKey where Domain == PointDomain, Value == Float {
  public static var curvature: Self { Self("point.curvature") }
  public static var elbowWeight: Self { Self("point.elbowWeight") }
  public static var strain: Self { Self("point.strain") }
}
extension AttributeKey where Domain == CornerDomain, Value == Float {
  public static var seam: Self { Self("corner.seam") }
}
public struct SurfaceChannel: Codable, Equatable, Sendable {
  public let domain: SurfaceDomain
  public var values: [Float]
}
public struct ElementProgram<D: SurfaceElement>: Sendable {
  public let program: PointProgram
  public init(_ build: (inout PointFields, ControlFields) -> Void) { program = PointProgram(build) }
  public init(scalar: (Field<Float>, ControlFields) -> Field<Float>) {
    program = PointProgram { p, u in p.position = p.restNormal * scalar(p.activation, u) }
  }
}

/// Model recipes are inert data. Live Swift and compiled generators emit the same operations.
public enum ModelSource: String, Codable, Sendable { case arm, organic, biped, quadruped }
public enum ModelStep: Codable, Equatable, Sendable {
  case subdivide(Dimension)
  case displace(Dimension)
  case relax(Dimension)
}
@resultBuilder public enum ModelBuilder {
  public static func buildBlock(_ steps: ModelStep...) -> [ModelStep] { steps }
}
public struct ModelRecipe: Codable, Equatable, Sendable {
  public let source: ModelSource
  public let steps: [ModelStep]
  public var dimensions: [Dimension] {
    var list: [Dimension]
    switch source {
    case .arm:
      list = [
        Dimension("Upper", 1, in: 0.75...1.3), Dimension("Forearm", 1, in: 0.75...1.35),
        Dimension("Girth", 1, in: 0.78...1.18), Dimension("Bend", 54, in: 0...135),
        Dimension("Twist", 90, in: 0...180), Dimension("Grip", 0.12, in: 0...1),
        Dimension("Load", 0.35, in: 0...1),
      ]
    case .quadruped:
      list = [
        Dimension("Spine", 1, in: 0.85...1.2), Dimension("Legs", 1, in: 0.82...1.28),
        Dimension("Width", 1, in: 0.84...1.18), Dimension("Tail", 1, in: 0.6...1.4),
      ]
    case .biped:
      list = [
        Dimension("Arms", 1, in: 0.8...1.2), Dimension("Legs", 1, in: 0.8...1.25),
        Dimension("Width", 1, in: 0.85...1.2), Dimension("Torso", 1, in: 0.85...1.2),
        Dimension("Head", 1, in: 0.85...1.2), Dimension("Grip", 0.18, in: 0...1),
        Dimension("Stride", 0.26, in: 0...0.4), Dimension("Pace", 1, in: 0.5...2),
        Dimension("Phase", 0, in: 0...1),
      ]
    case .organic:
      list = [
        Dimension("Blend", 0.21, in: 0...0.55), Dimension("Carve", 0.26, in: 0.08...0.4),
        Dimension("Resolution", 32, in: 16...64),
      ]
    }
    for step in steps {
      switch step {
      case .subdivide(let d), .displace(let d), .relax(let d): list.append(d)
      }
    }
    return list
  }
}
extension Geometry {
  public init(model: ModelSource, @ModelBuilder build: () -> [ModelStep]) {
    self.init(surface: PolygonSurface(points: [], primitives: []))
    recipe = ModelRecipe(source: model, steps: build())
  }
  public static func arm() -> Self {
    Geometry(model: .arm) {
      ModelStep.subdivide(Dimension("Subdivision", 1, in: 0...2))
      ModelStep.displace(Dimension("Detail", 0.002, in: 0...0.009))
    }
  }
  public static func quadruped() -> Self {
    Geometry(model: .quadruped) {
      ModelStep.subdivide(Dimension("Subdivision", 1, in: 0...1))
    }
  }
  public static func biped() -> Self {
    Geometry(model: .biped) {
      ModelStep.subdivide(Dimension("Subdivision", 1, in: 0...1))
      ModelStep.displace(Dimension("Detail", 0, in: 0...0.001))
    }
  }
  public static func organic() -> Self {
    Geometry(model: .organic) {
      ModelStep.relax(Dimension("Smooth", 0.18, in: 0...0.65))
      ModelStep.displace(Dimension("Detail", 0.003, in: 0...0.04))
    }
  }
}

public struct FalloffRamp: Sendable {
  private let knots: [SIMD2<Float>]
  public init(_ knots: [SIMD2<Float>]) throws {
    guard knots.count >= 2, knots.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
      zip(knots, knots.dropFirst()).allSatisfy({ $0.x < $1.x })
    else { throw GeometryInputError.points }
    self.knots = knots
  }
  public func callAsFunction(_ x: Float) -> Float {
    if x <= knots[0].x { return knots[0].y }
    for i in 1..<knots.count where x <= knots[i].x {
      let a = knots[i - 1]
      let b = knots[i]
      let t = (x - a.x) / (b.x - a.x)
      return a.y + (b.y - a.y) * t * t * (3 - 2 * t)
    }
    return knots.last!.y
  }
}

extension SurfaceModel {
  public func edges() -> [ModelEdge] {
    var keys = Set<ModelEdge>()
    var result = [ModelEdge]()
    for face in surface.primitives {
      for i in face.indices {
        let e = ModelEdge(face[i], face[(i + 1) % face.count])
        if keys.insert(e).inserted { result.append(e) }
      }
    }
    return result
  }
  public func elementCount(_ domain: SurfaceDomain) -> Int {
    switch domain {
    case .point: return surface.points.count
    case .face: return surface.primitives.count
    case .corner: return surface.primitives.reduce(0) { $0 + $1.count }
    case .edge: return edges().count
    }
  }
  public func setOfIDs(_ domain: SurfaceDomain) -> [SIMD2<UInt64>] {
    switch domain {
    case .point: return data.pointIDs.map { [$0, 0] }
    case .face: return data.faceIDs.map { [$0, 0] }
    case .edge:
      return edges().map {
        let a = data.pointIDs[$0.a]
        let b = data.pointIDs[$0.b]
        return [min(a, b), max(a, b)]
      }
    case .corner:
      return surface.primitives.enumerated().flatMap { i, f in
        f.map { SIMD2(data.faceIDs[i], data.pointIDs[$0]) }
      }
    }
  }
  public mutating func set<D: SurfaceElement>(_ key: AttributeKey<D, Float>, _ values: [Float])
    throws
  {
    if D.domain == .point {
      try set(AttributeKey<PointDomain, Float>(key.name), values)
      return
    }
    guard !key.name.isEmpty, key.name.utf8.count <= 80, values.count == elementCount(D.domain),
      values.allSatisfy(\.isFinite),
      data.channels?[key.name]?.domain ?? D.domain == D.domain
    else { throw GeometryInputError.points }
    if data.channels == nil { data.channels = [:] }
    data.channels?[key.name] = SurfaceChannel(domain: D.domain, values: values)
  }
  public func values<D: SurfaceElement>(_ key: AttributeKey<D, Float>) throws -> [Float] {
    if D.domain == .point {
      return try values(AttributeKey<PointDomain, Float>(key.name, default: key.fallback))
    }
    if let channel = data.channels?[key.name] {
      guard channel.domain == D.domain else { throw GeometryInputError.points }
      return channel.values
    }
    guard let value = key.fallback else { throw GeometryInputError.points }
    return [Float](repeating: value, count: elementCount(D.domain))
  }
  public mutating func set(_ key: AttributeKey<CornerDomain, UV>, _ values: [UV]) throws {
    guard key.name == AttributeKey<CornerDomain, UV>.uv.name, values.count == elementCount(.corner),
      values.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
    else { throw GeometryInputError.points }
    var k = 0
    data.cornerUV = surface.primitives.map { face in
      defer { k += face.count }
      return Array(values[k..<(k + face.count)])
    }
  }
  public func values(_ key: AttributeKey<CornerDomain, UV>) throws -> [UV] {
    guard key.name == AttributeKey<CornerDomain, UV>.uv.name, let uv = data.cornerUV else {
      throw GeometryInputError.points
    }
    return uv.flatMap { $0 }
  }
  public mutating func set(_ key: AttributeKey<PointDomain, V>, _ values: [V]) throws {
    guard values.count == surface.points.count,
      values.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
    else { throw GeometryInputError.points }
    if key.name == AttributeKey<PointDomain, V>.position.name {
      surface.points = values
      return
    }
    guard !key.name.isEmpty, key.name.utf8.count <= 80 else { throw GeometryInputError.points }
    if data.vectors == nil { data.vectors = [:] }
    data.vectors?[key.name] = values
  }
  public func values(_ key: AttributeKey<PointDomain, V>) throws -> [V] {
    if key.name == AttributeKey<PointDomain, V>.position.name { return surface.points }
    if let v = data.vectors?[key.name] { return v }
    guard let fallback = key.fallback else { throw GeometryInputError.points }
    return Array(repeating: fallback, count: surface.points.count)
  }
}
public enum SurfaceStudy: String, Codable, Sendable, CaseIterable {
  case surface, weights, strain, regions, uv
}

/// Piecewise cubic guides with editable knots. Resample the centerline
/// by arc length and carry section dimensions and roll along with it.
public struct ProfileGuide: Sendable {
  public var knots: [GuideSection]
  public init(_ knots: [GuideSection]) { self.knots = knots }
  public func resample(_ count: Int) throws -> [GuideSection] {
    guard (2...4096).contains(knots.count), (2...4096).contains(count) else {
      throw GeometryInputError.curve
    }
    var samples = [GuideSection]()
    var distanceAlong: [Float] = [0]
    for i in 0..<(knots.count - 1) {
      let a = knots[max(i - 1, 0)]
      let b = knots[i]
      let c = knots[i + 1]
      let d = knots[min(knots.count - 1, i + 2)]
      for k in 0..<16 {
        let t = Float(k) / 16
        let mid = b.center + (c.center - b.center) * (t * t * (3 - 2 * t))
        let l = (c.center - a.center) * (0.5 * t * (1 - t) * (1 - t))
        let r = (d.center - b.center) * (0.5 * t * t * (1 - t))
        let p = mid + l - r
        samples.append(
          GuideSection(
            p, b.radius + (c.radius - b.radius) * t, twist: b.twist + (c.twist - b.twist) * t))
      }
    }
    samples.append(knots.last!)
    for i in 1..<samples.count {
      let step = distance(samples[i - 1].center, samples[i].center)
      guard step > 0 && step.isFinite else { throw GeometryInputError.curve }
      distanceAlong.append(distanceAlong.last! + step)
    }
    var result = [GuideSection]()
    var index = 1
    for i in 0..<count {
      let h = Float(i) / Float(count - 1) * distanceAlong.last!
      while index < samples.count - 1 && distanceAlong[index] < h { index += 1 }
      let l = distanceAlong[index - 1]
      let f = (h - l) / (distanceAlong[index] - l)
      let a = samples[index - 1]
      let b = samples[index]
      result.append(
        GuideSection(
          a.center + (b.center - a.center) * f, a.radius + (b.radius - a.radius) * f,
          twist: a.twist + (b.twist - a.twist) * f))
    }
    return result
  }
  public func loft(samples: Int, sides: Int = 16) throws -> SurfaceModel {
    try SurfaceModel.sweep(resample(samples), sides: sides, steps: 1)
  }
}
