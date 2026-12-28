import Foundation
import MetalGraphicsNodes
import simd

/// What the graph of an effect of water comes to: the plain settings of the water, where it comes from and its look. `EffectRecipe` is the same for air.
public struct WaterRecipe: Equatable, Sendable {
  public struct Tap: Equatable, Sendable {
    /// Cubic metres a second, and the radius of its mouth.
    public var flow, radius: Float
    /// Of length 1, before the effect is turned, or the object that it goes along with.
    public var way: SIMD3<Float>
    public var offset: SIMD3<Float>
    public var object: UUID?
    /// In seconds. `lasts` is 0 for a tap that stays open.
    public var starts, lasts: Float

    /// Metres a second.
    public var speed: Float { flow / (.pi * radius * radius) }
    /// The steps in which it is open, from step 1 on.
    public var steps: ClosedRange<Int> {
      let first = 1 + Int((starts / WaterSolver.tick).rounded())
      return first...(lasts > 0 ? first - 1 + max(1, Int((lasts / WaterSolver.tick).rounded())) : .max)
    }
  }
  /// Water that is there at the start.
  public struct Fill: Equatable, Sendable {
    public enum Form: Equatable, Sendable {
      /// The whole room, up to `level`.
      case tank
      /// A body of water of its own, up to `level` of its height.
      case shape(AirShape)
      /// What an object holds, up to `level` of what it could.
      case vessel(UUID)
    }
    public var form: Form
    public var level: Float
    public var offset: SIMD3<Float>
  }
  public var cell, fineCell: Float
  public var size: SIMD3<Float>
  public var walls, floor, floats: Bool
  /// How lively it stays, 0…1: `WaterSolver.splash`.
  public var splash: Float
  public var taps: [Tap]
  public var fills: [Fill]
  /// What the spray flies through, in m/s.
  public var wind: SIMD3<Float>
  public var meets: EffectRecipe.Meets
  /// Nil without Spray and Foam between Water and Output.
  public var spray: WaterSpray?
  public var look: WaterLook

  /// The sides of the room that no water goes through.
  public func closed(standing: Bool) -> AirSides {
    var sides: AirSides = walls ? .all : []
    sides.remove(.ceiling)
    if floor && standing { sides.insert(.floor) } else { sides.remove(.floor) }
    return sides
  }
}

extension EffectGraph {
  /// What an effect of water comes to. Only what is wired up counts, as in `recipe()`.
  public func water() throws -> WaterRecipe {
    try validate()
    guard let water = nodes.first(where: { $0.kind == .water }) else { throw EffectError("This effect has no water.") }
    let looks = looks, spray = looks.first { $0.kind == .spray }
    guard let look = looks.first(where: { $0.kind == .waterLook }) else { throw EffectError("Nothing leads to \"Output\".") }
    var wind = SIMD3<Float>.zero, meets = EffectRecipe.Meets.none
    for force in leading(to: water, "forces") {
      switch force.kind {
      case .wind: wind += force.vector("wind")
      case .turbulence: throw EffectError("Turbulence moves only air.")
      default: if force.word("meets") == "all" { meets = .all } else if meets == .none { meets = .marked }
      }
    }
    let sources = leading(to: water, "sources")
    return WaterRecipe(
      cell: water.number("cell"), fineCell: water.number("fine"), size: water.vector("size"), walls: water.value("walls") == .flag(true), floor: water.value("floor") == .flag(true),
      floats: water.value("floats") == .flag(true), splash: water.number("splash"), taps: try sources.filter { $0.kind == .tap }.map { try $0.tap() },
      fills: try sources.filter { $0.kind == .filled }.map { try $0.fill() }, wind: wind, meets: meets,
      spray: spray.map { WaterSpray(spray: $0.number("spray"), foam: $0.number("foam"), lasts: $0.number("lasts")) },
      look: WaterLook(color: look.vector("color"), depth: look.number("depth")))
  }
}

private extension EffectNode {
  func tap() throws -> WaterRecipe.Tap {
    let way = vector("way"), long = simd_length(way)
    guard long > 1e-3 else { throw EffectError("\"Way\" of \"\(id)\" has to lead somewhere.") }
    return .init(flow: number("flow") / 1000, radius: number("radius"), way: way / long, offset: vector("offset"), object: try named(), starts: number("starts"), lasts: number("lasts"))
  }
  func fill() throws -> WaterRecipe.Fill {
    let level = number("level"), size = vector("size")
    if let vessel = try named() { return .init(form: .vessel(vessel), level: level, offset: .zero) }
    let shape: AirShape
    switch word("shape") {
    case "box": shape = .box(half: size / 2)
    case "cylinder": shape = .cylinder(radius: size.x / 2, half: size.y / 2)
    case "sphere": shape = .sphere(radius: size.x / 2)
    default: return .init(form: .tank, level: level, offset: .zero)
    }
    return .init(form: .shape(shape), level: level, offset: vector("offset"))
  }
}
