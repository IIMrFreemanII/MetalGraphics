import Foundation
import simd

public enum EffectNodeKind: String, Codable, CaseIterable, Sendable { case point, shape, burner, burning, wind, turbulence, objects, air, smokeLook, fireLook, embers, output }
public enum EffectSocketType: String, Codable, Sendable { case source, force, gas, look }
public enum EffectNodeGroup: String, CaseIterable, Sendable { case sources, forces, solvers, particles, look }

/// A place on a node where a wire starts or ends.
public struct EffectSocket: Equatable, Sendable {
  public let name, label: String
  public let type: EffectSocketType
  /// Takes several wires.
  public let many: Bool
}

/// Something of a node that a person can turn.
public struct EffectSetting: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// The unit is "" when it has none.
    case number(ClosedRange<Double>, unit: String)
    /// The range of each of the three numbers.
    case vector(ClosedRange<Double>, unit: String)
    /// Three numbers 0...1.
    case color
    /// Raw words, first letter small.
    case choice([String])
    /// The id of an object of the scene, "" for none.
    case object
    case flag
  }
  public let name, label: String
  public let kind: Kind
  public let standard: EffectValue
  /// One sentence for the person who turns it.
  public let help: String
  /// Whether it stands among an effect's few main sliders in the Inspector.
  public let isMain: Bool

  /// Throws unless the value is of this setting's kind and in its range.
  public func check(_ value: EffectValue) throws {
    let fits: Bool
    let takes: String
    switch (kind, value) {
    case (.number(let range, let unit), _):
      if case .number(let number) = value { fits = range.contains(number) } else { fits = false }
      takes = Self.words(range, unit)
    case (.vector(let range, let unit), _):
      if case .vector(let vector) = value { fits = (0..<3).allSatisfy { range.contains(vector[$0]) } } else { fits = false }
      takes = Self.words(range, unit)
    case (.color, _):
      if case .vector(let vector) = value { fits = (0..<3).allSatisfy { (0.0...1.0).contains(vector[$0]) } } else { fits = false }
      takes = "three numbers, 0 to 1"
    case (.choice(let words), _):
      if case .text(let word) = value { fits = words.contains(word) } else { fits = false }
      let quoted = words.map { "\"\($0)\"" }
      takes = quoted.dropLast().joined(separator: ", ") + " or " + (quoted.last ?? "")
    case (.object, .text), (.flag, .flag): return
    case (.object, _): (fits, takes) = (false, "the id of an object, or \"\"")
    case (.flag, _): (fits, takes) = (false, "true or false")
    }
    guard fits else { throw EffectError("\"\(label)\" takes \(takes).") }
  }

  private static func words(_ range: ClosedRange<Double>, _ unit: String) -> String {
    let text = String(format: "%g to %g", range.lowerBound, range.upperBound).replacingOccurrences(of: "-", with: "−")
    return unit.isEmpty ? text : "\(text) \(unit)"
  }
}

/// What a kind of node is: its name, its sockets and its settings.
public struct EffectNodeDefinition: Sendable {
  public let kind: EffectNodeKind
  public let title: String
  public let group: EffectNodeGroup
  public let inputs, outputs: [EffectSocket]
  public let settings: [EffectSetting]

  func setting(_ name: String) throws -> EffectSetting {
    guard let setting = settings.first(where: { $0.name == name }) else { throw EffectError("\"\(title)\" has no setting \"\(name)\".") }
    return setting
  }
}

extension EffectNodeKind {
  public var definition: EffectNodeDefinition { Self.table[self]! }

  private static let table = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.made()) })

  private func made() -> EffectNodeDefinition {
    func node(_ title: String, _ group: EffectNodeGroup, inputs: [EffectSocket] = [], outputs: [EffectSocket] = [],
              settings: [EffectSetting] = []) -> EffectNodeDefinition {
      EffectNodeDefinition(kind: self, title: title, group: group, inputs: inputs, outputs: outputs, settings: settings)
    }
    func socket(_ name: String, _ label: String, _ type: EffectSocketType, many: Bool = false) -> EffectSocket {
      EffectSocket(name: name, label: label, type: type, many: many)
    }
    func setting(_ name: String, _ label: String, _ kind: EffectSetting.Kind, _ standard: EffectValue, main: Bool = false,
                 _ help: String) -> EffectSetting {
      EffectSetting(name: name, label: label, kind: kind, standard: standard, help: help, isMain: main)
    }
    func number(_ name: String, _ label: String, _ range: ClosedRange<Double>, _ unit: String, _ standard: Double, main: Bool = false,
                _ help: String) -> EffectSetting {
      setting(name, label, .number(range, unit: unit), .number(standard), main: main, help)
    }
    func vector(_ name: String, _ label: String, _ range: ClosedRange<Double>, _ unit: String, _ standard: SIMD3<Double>, main: Bool = false,
                _ help: String) -> EffectSetting {
      setting(name, label, .vector(range, unit: unit), .vector(standard), main: main, help)
    }
    let out = socket("out", "Out", [.point, .shape, .burner, .burning].contains(self) ? .source : .force)
    let emission = [
      number("smoke", "Smoke", 0...1000, "g/s", 0.15, main: true, "More of it makes thicker smoke."),
      number("heat", "Heat", 0...10000, "kW", 2, main: true, "More heat makes the smoke rise faster."),
      vector("speed", "Speed", -50...50, "m/s", [0, 0.3, 0], "The way and the pace at which the smoke comes out."),
      number("uneven", "Uneven", 0...1, "", 0.5, "Turns a steady stream into puffs."),
      vector("offset", "Offset", -100...100, "m", .zero, "Moves the place where the smoke comes out."),
    ]
    switch self {
    case .point:
      return node("Point", .sources, outputs: [out], settings: [
        number("radius", "Radius", 0.01...10, "m", 0.15, main: true, "A larger radius makes a wider column of smoke."),
      ] + emission)
    case .shape:
      return node("Shape", .sources, outputs: [out], settings: [
        setting("object", "Object", .object, .text(""), "The smoke comes from this object and follows it."),
        setting("shape", "Shape", .choice(["sphere", "box", "cylinder"]), .text("box"), "The form of the place the smoke comes from."),
        vector("size", "Size", 0.01...100, "m", [0.5, 0.1, 0.5], "A larger size spreads the smoke over more room."),
      ] + emission)
    case .burner:
      return node("Burner", .sources, outputs: [out], settings: [
        setting("fuel", "Fuel", .choice(["wood", "petrol", "propane"]), .text("wood"), main: true, "Petrol makes darker smoke than wood or propane."),
        number("power", "Power", 0...10000, "kW", 50, main: true, "More power makes the flames taller."),
        number("radius", "Radius", 0.01...10, "m", 0.25, main: true, "A larger radius makes a wider and lower fire."),
        setting("isLit", "Lit", .flag, .flag(true), "A lit burner burns, and an unlit one only lets out gas."),
        number("uneven", "Uneven", 0...1, "", 0.3, "More of it makes the flames come in puffs."),
        vector("speed", "Speed", -50...50, "m/s", .zero, "The way and the pace at which the gas comes out."),
        vector("offset", "Offset", -100...100, "m", .zero, "Moves the place where the fire stands."),
        number("lasts", "Lasts", 0...3600, "s", 0, "The burner goes out after so long. 0 keeps it going."),
      ])
    case .burning:
      return node("Burning", .sources, outputs: [out], settings: [
        setting("object", "Object", .object, .text(""), "This object catches fire where flames heat it. With none, all that are marked to burn do."),
        number("strength", "Flames", 0...20, "", 1, main: true, "More of it gives more gas to burn, and larger flames. 1 is smooth wood, and split logs have 2."),
        number("pace", "Pace", 0.1...500, "", 10, main: true, "How many times faster than in truth it burns down."),
        number("moisture", "Moisture", 0...2, "", 0.12, "Wetter wood catches fire later and burns weaker."),
        number("crackle", "Crackle", 0...20, "", 1, "More of it makes more pops, which throw embers."),
      ])
    case .wind:
      return node("Wind", .forces, outputs: [out], settings: [
        vector("wind", "Wind", -50...50, "m/s", [0.6, 0, 0], main: true, "The smoke drifts this way, faster with larger numbers."),
        number("gusts", "Gusts", 0...1, "", 0.3, "More gusts make the drift come and go."),
      ])
    case .turbulence:
      return node("Turbulence", .forces, outputs: [out], settings: [
        number("strength", "Turbulence", 0...50, "m/s²", 1.5, main: true, "More of it tosses the smoke about harder."),
        number("size", "Size", 0.01...20, "m", 0.6, "A larger size makes broader bends in the smoke."),
        number("swirl", "Swirl", 0...20, "1/s", 3, main: true, "More swirl keeps the small curls lively."),
      ])
    case .objects:
      return node("Objects", .forces, outputs: [out], settings: [
        setting("meets", "Meets", .choice(["all", "marked"]), .text("all"), "Which objects the smoke flows around."),
      ])
    case .air:
      return node("Air", .solvers, inputs: [socket("sources", "Sources", .source, many: true), socket("forces", "Forces", .force, many: true)],
                  outputs: [socket("gas", "Gas", .gas)], settings: [
        number("cell", "Cell", 0.002...1, "m", 0.04, main: true, "Smaller cells show finer movement and take longer."),
        number("fine", "Fine Cell", 0.001...1, "m", 0.015, "Smaller fine cells show sharper detail in the smoke."),
        vector("size", "Box", 0.1...200, "m", [4, 6, 4], "A larger box lets the smoke travel further before it vanishes."),
        setting("floor", "Floor", .flag, .flag(true), "With a floor, the smoke cannot go below the ground."),
        number("cooling", "Cooling", 0...10, "1/s", 0.25, "Faster cooling stops the smoke rising sooner."),
        number("fading", "Fading", 0...10, "1/s", 0, "Faster fading makes the smoke disappear sooner."),
      ])
    case .smokeLook:
      return node("Smoke Look", .look, inputs: [socket("gas", "Gas", .gas)], outputs: [socket("look", "Look", .look)], settings: [
        setting("color", "Colour", .color, .vector([0.8, 0.8, 0.8]), main: true, "The colour of the smoke in the light."),
        number("density", "Density", 0...20, "", 1, main: true, "Higher density makes the smoke harder to see through."),
      ])
    case .fireLook:
      return node("Fire Look", .look, inputs: [socket("gas", "Gas", .gas)], outputs: [socket("look", "Look", .look)], settings: [
        number("brightness", "Brightness", 0...20, "", 1, main: true, "Higher brightness makes the flames glow more."),
        number("blue", "Blue", 0...10, "", 1, "More of it makes the blue at the foot of the flames stronger."),
        number("shimmer", "Shimmer", 0...10, "", 1, "How much the hot air bends what is seen through it. 1 is as in truth."),
        number("sheets", "Sheets", 0...1, "", 0.8, "How much the glow gathers in thin sheets. 0 spreads it evenly."),
      ])
    case .embers:
      return node("Embers", .particles, inputs: [socket("gas", "Gas", .gas)], outputs: [socket("look", "Look", .look)], settings: [
        number("amount", "Embers", 0...20, "", 1, main: true, "More of it lets more embers fly from what glows."),
      ])
    case .output:
      return node("Output", .look, inputs: [socket("looks", "Looks", .look, many: true)])
    }
  }
}
