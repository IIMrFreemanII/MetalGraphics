import Foundation
import MetalGraphicsNodes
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
    /// Grams of fuel gas a second, and whether it is kept alight. Only burners have them.
    public var fuel: Float = 0
    public var isLit = true
    /// Seconds after which it goes out, 0 for never.
    public var lasts: Float = 0
    /// The second at which it begins. Only a burst waits.
    public var starts: Float = 0
    /// How fast its gas is thrown apart, in m/s, as in `AirSource`. 0 for all but a burst.
    public var thrown: Float = 0
  }
  /// What a burst does to loose things around it. The air knows nothing of it: who moves the things of a scene throws them.
  public struct Push: Equatable, Sendable {
    /// The second at which it goes off.
    public var time: Float
    /// Around the effect's own place, before it is moved or turned: where its fuel lies, on the ground under the middle of the fireball.
    public var offset: SIMD3<Float>
    /// What a light thing right beside it gets, in m/s, and how far off there is nothing left of it, in metres.
    public var speed, reach: Float
  }
  /// The sparks that each source throws.
  public struct Sparks: Equatable, Sendable {
    /// How many: all at once from a burst, in a second from others.
    public var amount: Float
    public var speed, size, spread: Float
    /// Around the effect's own place, before it is turned. Zero for all sides.
    public var way: SIMD3<Float>
  }
  /// What gives off smoke, dust or flames wherever something of the scene moves. Who knows how that goes works out from it what each step is told, and the room goes along.
  public struct Mover: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case wheels, exhaust, dust }
    public var kind: Kind
    /// The car or engine. Nil for the first one there is, and for dust.
    public var object: UUID?
    /// 1 is as in truth, for each.
    public var amount: Float, heat: Float = 1, uneven: Float = 0, mist: Float = 0
  }
  /// Objects that catch fire.
  public struct Burning: Equatable, Sendable {
    /// Nil for all that are marked to burn.
    public var object: UUID?
    /// As in `AirBurning`.
    public var strength: Float = 1, pace: Float = 10, moisture: Float = 0.12, crackle: Float = 1
  }
  /// Which objects the air flows around.
  public enum Meets: Equatable, Sendable { case none, marked, all }
  public var cell, fineCell: Float
  public var size: SIMD3<Float>
  public var floor: Bool
  public var sources: [Source]
  public var burning: [Burning] = []
  public var movers: [Mover] = []
  /// One for each burst with a Push above 0.
  public var pushes: [Push] = []
  /// How many embers fly from what burns, 1 as usual. None without an Embers node between Air and Output.
  public var embers: Float = 0
  /// Nil without a Sparks node between Air and Output.
  public var sparks: Sparks?
  public var weather: AirWeather
  public var meets: Meets
  /// What all the burners burn, or wood where only objects do. Nil without any. Objects burn as wood does: a burner beside them has to burn it too.
  public var fuel: Fuel?
  public var look: SmokeLook
  /// Nil without a Fire Look between Air and Output.
  public var fire: FireLook?

  /// How many ticks after the last smoke of a mover none of it is left, so that the air may rest. Nil where something else gives smoke, or where it never fades.
  public var rests: Int? {
    guard sources.isEmpty, burning.isEmpty, !movers.isEmpty else { return nil }
    if fuel != nil { return 120 }
    return weather.fading > 0.05 ? Int((5 / weather.fading / AirSolver.tick).rounded()) : nil
  }
}

extension EffectGraph {
  /// The nodes whose wires lead to a socket.
  func leading(to node: EffectNode, _ socket: String) -> [EffectNode] {
    let ids = Set(wires.filter { $0.to == WiredPort(node.id, socket) }.map(\.from.node))
    return nodes.filter { ids.contains($0.id) }
  }
  /// What lies between Air or Water and Output. Of each kind the first one counts.
  var looks: [EffectNode] {
    guard let output = nodes.first(where: { $0.kind == .output }) else { return [] }
    return leading(to: output, "looks").filter { look in look.kind.definition.inputs.contains { !leading(to: look, $0.name).isEmpty } }
  }
  /// Whether it is water. What it comes to then is `water()`, and else `recipe()`.
  public var isWater: Bool { nodes.contains { $0.kind == .water } }
  /// Whether it is rain. What it comes to then is `rainfall()`.
  public var isRain: Bool { nodes.contains { $0.kind == .rain } }
  /// Whether Rain leads to Output. It needs nothing to lead into it, so it is not among `looks` for sure.
  var rainShows: Bool {
    guard let output = nodes.first(where: { $0.kind == .output }) else { return false }
    return leading(to: output, "looks").contains { $0.kind == .rain }
  }
  /// Whether there is no smoke, fire, spark, water or rain to be seen of it yet, as while it is being made: it has no recipe then.
  public var showsNothing: Bool { !rainShows && !looks.contains { [.smokeLook, .fireLook, .sparks, .waterLook].contains($0.kind) } }

  /// What its bursts do to loose things around: those that lead into an Air node with something to be seen of it. None of a graph that is no recipe yet.
  public var pushes: [EffectRecipe.Push] {
    guard nodes.contains(where: { $0.kind == .burst }), !showsNothing, let air = nodes.first(where: { $0.kind == .air }) else { return [] }
    return leading(to: air, "sources").filter { $0.kind == .burst }.compactMap { $0.push() }
  }

  /// Only what is wired up counts: what leads into the Air node, and the looks between Air and Output.
  public func recipe() throws -> EffectRecipe {
    try validate()
    guard !isWater else { throw EffectError("This effect is water, and has no air.") }
    guard !isRain else { throw EffectError("This effect is rain, and has no air.") }
    guard !isCloud else { throw EffectError("This effect is a cloud, and has no air of its own.") }
    let looks = looks
    let smoke = looks.first { $0.kind == .smokeLook }, fire = looks.first { $0.kind == .fireLook }, embers = looks.first { $0.kind == .embers }
    let sparks = looks.first { $0.kind == .sparks }
    guard smoke != nil || fire != nil || sparks != nil, let air = nodes.first(where: { $0.kind == .air }) else { throw EffectError("Nothing leads to \"Output\".") }

    var weather = AirWeather()
    weather.cooling = air.number("cooling")
    weather.fading = air.number("fading")
    weather.settling = air.number("settling")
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

    let all = leading(to: air, "sources"), burning = all.filter { $0.kind == .burning }, movers = all.filter { [.wheels, .exhaust, .dust].contains($0.kind) }
    let sources = all.filter { $0.kind != .burning && ![.wheels, .exhaust, .dust].contains($0.kind) }
    guard movers.isEmpty || sources.isEmpty && burning.isEmpty else { throw EffectError("Wheels, Exhaust and Dust need an effect of their own: their air goes along with what moves.") }
    let fuels = Set(sources.filter { $0.kind == .burner || $0.kind == .burst }.map { $0.word("fuel") })
    guard fuels.count <= 1 else { throw EffectError("All burners and bursts of an effect burn the same fuel.") }
    let fuel = fuels.first.map(Fuel.named) ?? (movers.contains { $0.kind == .exhaust } ? .petrol : burning.isEmpty ? nil : .wood)

    // The room is at least twice as wide as the largest fireball gets, and its cells grow with it, so that it has no more of them.
    let size = air.vector("size"), wide = 11.6 * cbrt(sources.filter { $0.kind == .burst }.map { $0.number("amount") }.max() ?? 0)
    let grown = max(1, wide / max(simd_reduce_min(size), 0.01))
    return EffectRecipe(
      cell: min(1, grown * air.number("cell")), fineCell: min(1, grown * air.number("fine")), size: grown * size, floor: air.value("floor") == .flag(true),
      sources: try sources.map { try $0.source() }, burning: try burning.map { try $0.burning() }, movers: try movers.map { try $0.mover() }, pushes: pushes,
      embers: embers?.number("amount") ?? 0,
      sparks: sparks.map { .init(amount: $0.number("amount"), speed: $0.number("speed"), size: $0.number("size"), spread: $0.number("spread"), way: $0.vector("way")) },
      weather: weather, meets: meets, fuel: fuel,
      look: smoke.map { SmokeLook(color: $0.vector("color"), density: $0.number("density"), onwards: $0.number("onwards")) } ?? SmokeLook(density: 0),
      fire: fire.map { FireLook(brightness: $0.number("brightness"), blue: $0.number("blue"), shimmer: $0.number("shimmer"), sheets: $0.number("sheets")) })
  }
}

private extension Fuel {
  /// The fuel of a validated "fuel" setting.
  static func named(_ word: String) -> Fuel {
    switch word {
    case "petrol": .petrol
    case "propane": .propane
    default: .wood
    }
  }
}

/// Reading a node that has been validated, so that every setting is of its kind.
extension EffectNode {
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
    if kind == .burner { return burner() }
    if kind == .burst { return burst() }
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
      object = try named()
    }
    return EffectRecipe.Source(shape: shape, offset: vector("offset"), object: object, smoke: number("smoke"), heat: number("heat"),
                               speed: vector("speed"), uneven: number("uneven"))
  }

  /// The object of its "object" setting.
  func named() throws -> UUID? {
    let id = word("object")
    guard !id.isEmpty else { return nil }
    guard let uuid = UUID(uuidString: id) else { throw EffectError("\"Object\" of \"\(self.id)\" is not the id of an object.") }
    return uuid
  }

  func mover() throws -> EffectRecipe.Mover {
    switch kind {
    case .wheels: .init(kind: .wheels, object: try named(), amount: number("smoke"), heat: number("heat"), uneven: number("uneven"), mist: number("mist"))
    case .exhaust: .init(kind: .exhaust, object: try named(), amount: number("flames"))
    default: .init(kind: .dust, amount: number("amount"), uneven: number("uneven"))
    }
  }

  func burning() throws -> EffectRecipe.Burning {
    .init(object: try named(), strength: number("strength"), pace: number("pace"), moisture: number("moisture"), crackle: number("crackle"))
  }

  /// Fuel that has mixed with some of the air around, all of which comes within some hundredths of a second. Its size and that time grow with the cube root of how much it is, as
  /// those of measured fireballs do.
  private func burst() -> EffectRecipe.Source {
    let amount = number("amount"), root = cbrt(amount), lasts = max(2, (2 * root).rounded()) * AirSolver.tick
    return EffectRecipe.Source(shape: .sphere(radius: 1.2 * root), offset: vector("offset") + [0, 1.3 * root, 0], object: nil, smoke: 0, heat: 0, speed: .zero, uneven: number("uneven"),
                               fuel: 1000 * amount / lasts, isLit: true, lasts: lasts, starts: number("time"), thrown: number("speed"))
  }

  /// It reaches about as far as its fireball is wide, and somewhat more.
  func push() -> EffectRecipe.Push? {
    let speed = number("push")
    return speed > 0 ? .init(time: number("time"), offset: vector("offset"), speed: speed, reach: 8 * cbrt(number("amount"))) : nil
  }

  /// A flat disc that gives the fuel of so many kW and no heat or smoke of its own.
  private func burner() -> EffectRecipe.Source {
    EffectRecipe.Source(shape: .cylinder(radius: number("radius"), half: 0.02), offset: vector("offset"), object: nil, smoke: 0, heat: 0,
                        speed: vector("speed"), uneven: number("uneven"), fuel: number("power") / Fuel.named(word("fuel")).heat,
                        isLit: value("isLit") == .flag(true), lasts: number("lasts"))
  }
}
