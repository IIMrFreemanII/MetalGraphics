import Foundation

/// Instances share an immutable definition by ID. Edits replace every reference in one transaction.
public struct GeneratorDefinition: Codable, Equatable, Sendable {
  public let id: UUID
  public let source: String
  public let geometry: Geometry

  public init(id: UUID = UUID(), source: String, geometry: Geometry) {
    self.id = id
    self.source = source
    self.geometry = geometry
  }
}

public struct GeneratorInstance: Codable, Equatable, Sendable {
  public let definition: GeneratorDefinition
  public var overrides: [String: Double]
  public var study: SurfaceStudy?
  public var driven: Bool?
  public var body: BodyControls?
  public var secondary: SecondaryControls?
  public var dynamics: BodyDynamics?
  public var props: [String: SocketMesh]?
  public var isBiped: Bool { definition.geometry.recipe?.source == .biped }
  public var animated: Bool { driven == true || isBiped || isQuadruped || dynamics != nil }

  public init(_ definition: GeneratorDefinition, overrides: [String: Double] = [:]) {
    self.definition = definition
    self.overrides = overrides
  }

  public func validate() throws {
    guard definition.source.utf8.count <= 65536 else {
      throw StudioError.invalid("Generator source exceeds 64 KiB.")
    }
    _ = try definition.geometry.parameters(overrides)
    try validateBody()
    if let body {
      guard isBiped else { throw GeometryInputError.topology }
      try body.validate()
    }
    if driven == true && definition.geometry.recipe?.source != .arm {
      throw GeometryInputError.topology
    }
  }
}

extension Geometry {
  /// The same standalone Swift declarations are used by the app build and live compiler.
  public static var declarationsURL: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
      "GeometryRecipe.swift")
  }

  public func parameters(_ overrides: [String: Double] = [:]) throws -> [Dimension] {
    guard quads == nil else { throw GeometryInputError.unlaid }
    try copies?.validate()
    if let modelData {
      guard let surface else { throw GeometryInputError.topology }
      try modelData.validate(surface)
    }
    if let recipe {
      guard steps.isEmpty, surface?.points.isEmpty == true, surface?.primitives.isEmpty == true,
        copies == nil, modelData == nil, deformation == nil, recipe.steps.count <= 12
      else { throw GeometryInputError.topology }
    }
    if operated != nil {
      guard steps.isEmpty, surface?.points.isEmpty == true, surface?.primitives.isEmpty == true, recipe == nil, modelData == nil
      else { throw GeometryInputError.topology }
    } else if surface != nil {
      guard steps.isEmpty else { throw GeometryInputError.topology }
    } else if !(1...32).contains(steps.count) || steps.first?.operation != .union {
      throw StudioError.invalid("Start with a union and use 1–32 extrusions.")
    }
    var result = [Dimension]()
    func check(_ d: Dimension) throws {
      // What a step moves or turns may go either way; a size may not.
      guard d.minimum.isFinite, d.maximum.isFinite, d.minimum >= (operated == nil ? 0 : -10000), d.maximum <= 10000,
        d.value >= d.minimum, d.value <= d.maximum
      else {
        throw StudioError.invalid("Expected a dimension in 0...10000 within its declared range.")
      }
      guard let name = d.name else { return }
      guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 40,
        d.maximum > d.minimum
      else {
        throw StudioError.invalid("Give parameters a name and an increasing range.")
      }
      if let other = result.first(where: { $0.name == name }) {
        guard other == d else { throw StudioError.invalid("Conflicting definitions for \(name).") }
      } else {
        result.append(d)
      }
      if let v = overrides[name], !(d.minimum...d.maximum).contains(v) {
        throw StudioError.invalid("\(name) must be in \(d.minimum)...\(d.maximum).")
      }
    }
    if let operated { for d in try operated.dimensions() where d.name != nil { try check(d) } }
    if let recipe {
      var levels = 0
      for d in recipe.dimensions { try check(d) }
      for step in recipe.steps {
        switch step {
        case .subdivide(let d): levels += Int(d.maximum.rounded())
        case .relax(let d): guard d.maximum <= 1 else { throw GeometryInputError.points }
        case .displace(let d): guard d.maximum <= 0.1 else { throw GeometryInputError.points }
        }
      }
      guard levels <= (recipe.source == .arm ? 2 : 1) else { throw GeometryInputError.topology }
    }
    if let deformation {
      try check(deformation.amount)
      _ = try deformation.program.metalSource()
      for key in deformation.program.customInputs where modelData?.scalars[key] == nil {
        throw StudioError.invalid("Missing point column \(key)")
      }
      if let mask = deformation.mask, mask.count > 4_000_000 || !mask.allSatisfy(\.isFinite) {
        throw StudioError.invalid("Invalid point activation.")
      }
    }
    for (i, step) in steps.enumerated() {
      guard (0..<3).allSatisfy({ abs(step.center[$0]) <= 10000 }) else {
        throw StudioError.invalid("Invalid extrusion position.")
      }
      guard step.rounded.map((3...32).contains) ?? true else {
        throw StudioError.invalid("Rounded must be 3 to 32 segments a quarter turn.")
      }
      switch step.profile {
      case .circle(let radius): try check(radius)
      case .rectangle(let width, let depth, let corner):
        try check(width)
        try check(depth)
        try check(corner)
      }
      try check(step.height)
      try check(step.bevel)
      if let fillet = step.fillet {
        try check(fillet)
        guard i > 0, step.operation != .intersect, steps[...i].allSatisfy({ $0.rounded != nil })
        else {
          throw StudioError.invalid(
            "A fillet joins a union or a subtraction to the solids before it. Give them all `rounded`.")
        }
      }
    }
    guard Set(overrides.keys).isSubset(of: Set(result.compactMap(\.name))) else {
      throw StudioError.invalid("Unknown generator parameter.")
    }
    return result
  }
}
