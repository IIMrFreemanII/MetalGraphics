import Foundation
import simd

/// What a graph comes to: the plain settings of the air, its sources and its look.
public struct EffectRecipe: Equatable, Sendable {
  public struct Source: Equatable, Sendable {
    /// Around the effect's own place, before it is moved or turned.
    public var shape: AirShape
    public var offset: SIMD3<Float>
    /// The object that gives the shape and the place instead.
    public var object: UUID?
    public var smoke, heat: Float
    public var speed: SIMD3<Float>
    public var uneven: Float
  }
  /// Which objects the air flows around.
  public enum Meets: Equatable, Sendable { case none, marked, all }
  public var cell, fineCell: Float
  public var size: SIMD3<Float>
  public var floor: Bool
  public var sources: [Source]
  public var weather: AirWeather
  public var meets: Meets
  public var look: SmokeLook
}

extension EffectGraph {
  /// Only what is wired up counts: what leads into the Air node, and the look between Air and Output.
  public func recipe() throws -> EffectRecipe {
    try validate()
    func leading(to node: EffectNode, _ socket: String) -> [EffectNode] {
      let ids = Set(wires.filter { $0.to == EffectPort(node.id, socket) }.map(\.from.node))
      return nodes.filter { ids.contains($0.id) }
    }
    guard let output = nodes.first(where: { $0.kind == .output }), let air = nodes.first(where: { $0.kind == .air }),
          let look = leading(to: output, "looks").first(where: { !leading(to: $0, "gas").isEmpty }) else {
      throw EffectError("Nothing leads to \"Output\".")
    }

    var weather = AirWeather()
    weather.cooling = air.number("cooling")
    weather.fading = air.number("fading")
    var meets = EffectRecipe.Meets.none
    var strongest: Float = -1
    for force in leading(to: air, "forces") {
      switch force.kind {
      case .wind:
        weather.wind += force.vector("wind")
        weather.gusts = max(weather.gusts, force.number("gusts"))
      case .turbulence:
        let strength = force.number("strength")
        weather.turbulence += strength
        weather.swirl += force.number("swirl")
        if strength > strongest {
          strongest = strength
          weather.turbulenceSize = force.number("size")
        }
      case .objects:
        if force.word("meets") == "all" { meets = .all } else if meets == .none { meets = .marked }
      default: break
      }
    }

    return EffectRecipe(
      cell: air.number("cell"), fineCell: air.number("fine"), size: air.vector("size"), floor: air.value("floor") == .flag(true),
      sources: try leading(to: air, "sources").map { try $0.source() }, weather: weather, meets: meets,
      look: SmokeLook(color: look.vector("color"), density: look.number("density")))
  }
}

/// Reading a node that has been validated, so that every setting is of its kind.
private extension EffectNode {
  func value(_ name: String) -> EffectValue { settings[name] ?? kind.definition.settings.first { $0.name == name }!.standard }
  func number(_ name: String) -> Float {
    if case .number(let number) = value(name) { Float(number) } else { 0 }
  }
  func vector(_ name: String) -> SIMD3<Float> {
    if case .vector(let vector) = value(name) { SIMD3<Float>(vector) } else { .zero }
  }
  func word(_ name: String) -> String {
    if case .text(let word) = value(name) { word } else { "" }
  }

  func source() throws -> EffectRecipe.Source {
    var shape = AirShape.sphere(radius: 0)
    var object: UUID?
    if kind == .point {
      shape = .sphere(radius: number("radius"))
    } else {
      let size = vector("size")
      switch word("shape") {
      case "sphere": shape = .sphere(radius: size.x / 2)
      case "cylinder": shape = .cylinder(radius: size.x / 2, half: size.y / 2)
      default: shape = .box(half: size / 2)
      }
      let id = word("object")
      if !id.isEmpty {
        guard let uuid = UUID(uuidString: id) else {
          throw EffectError("\"Object\" of \"\(self.id)\" is not the id of an object.")
        }
        object = uuid
      }
    }
    return EffectRecipe.Source(shape: shape, offset: vector("offset"), object: object, smoke: number("smoke"), heat: number("heat"),
                               speed: vector("speed"), uneven: number("uneven"))
  }
}
