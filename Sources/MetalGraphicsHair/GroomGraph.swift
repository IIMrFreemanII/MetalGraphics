import Foundation
import MetalGraphicsNodes
import simd

/// What a wire of a groom carries.
public enum GroomCargo: String, Codable, Sendable { case guides, hairs, curves, mask }

public enum GroomNodeGroup: String, CaseIterable, Sendable {
  case source, guides, gather, fill, hairs, masks, output
  public var title: String {
    switch self {
    case .source: "Source"
    case .guides: "Guides"
    case .gather: "Gather"
    case .fill: "Fill In"
    case .hairs: "Hairs"
    case .masks: "Masks"
    case .output: "Output"
    }
  }
}

/// Every kind of node of a groom: how hair is planted, styled and filled in. The raw values are in files: never change one.
/// A setting's number is in the unit it names (cm, mm, µm, °), not in metres, except where it says m.
public enum GroomNodeKind: String, Codable, WiredKind {
  public typealias Cargo = GroomCargo
  public typealias Group = GroomNodeGroup
  case scalp, curves, guides, guideCurves
  case length, part, direction, lift, bend, smooth
  case tie, braid
  case simulate
  case hair
  case clump, wave, frizz, strays, trim, thickness
  case noise, random, along, picture
  case output

  public static let whole = "A groom"
  public static let mostNodes = 128
  public static let single: Set<Self> = [.output]
  public var definition: WiredDefinition<Self> { Self.table[self]! }
  private static let table = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.made()) })

  private func made() -> WiredDefinition<Self> {
    func number(_ name: String, _ label: String, _ range: ClosedRange<Double>, _ unit: String, _ standard: Double, main: Bool = false,
                _ help: String) -> WiredSetting {
      WiredSetting(name, label, .number(range, unit: unit), .number(standard), main: main, help)
    }
    func whole(_ name: String, _ label: String, _ range: ClosedRange<Int>, _ standard: Int, main: Bool = false, _ help: String) -> WiredSetting {
      WiredSetting(name, label, .whole(range), .number(Double(standard)), main: main, help)
    }
    func vector(_ name: String, _ label: String, _ range: ClosedRange<Double>, _ unit: String, _ help: String) -> WiredSetting {
      WiredSetting(name, label, .vector(range, unit: unit), .vector(.zero), help)
    }
    func flag(_ name: String, _ label: String, _ standard: Bool, _ help: String) -> WiredSetting {
      WiredSetting(name, label, .flag, .flag(standard), help)
    }
    let seed = whole("seed", "Seed", 0...9999, 1, "Another number shuffles what is left to chance.")

    let guides = WiredSocket<Cargo>("guides", "Guides", .guides)
    let hairs = WiredSocket<Cargo>("hairs", "Hairs", .hairs)
    let mask = WiredSocket<Cargo>("mask", "Mask", .mask)
    /// A node that takes guides and gives them changed.
    func styling(_ title: String, _ settings: [WiredSetting], _ second: WiredSocket<Cargo>? = nil) -> WiredDefinition<Self> {
      .init(title, .guides, inputs: [guides, second ?? mask], outputs: [guides], settings: settings)
    }
    /// A node that takes guides together where a curve begins.
    func gathering(_ title: String, _ settings: [WiredSetting], _ bend: String) -> WiredDefinition<Self> {
      .init(title, .gather, inputs: [guides, .init("line", "Curve", .curves), .init("shape", "Shape", .guides), mask], outputs: [guides], settings: settings + [
        number("coat", "Coat", 0...10, "cm", 0.5, "A larger coat makes the hair lie thicker on the head where it comes together."),
        number("lift", "Lift", 0...10, "cm", 1, main: true, "More lift lets the hair stand further off the head on its way there."),
        number("sweep", "Sweep", 0...50, "cm", 0, "A larger number lets the hair go on as it was styled for longer before it turns to where it is held."),
        number("bend", "Bend", 0.5...50, "cm", 5, bend),
        whole("loops", "Loops", 0...12, 3, "More loops make the band around the hair wider; 0 leaves it out."),
        number("band", "Band", 0.2...10, "mm", 3.2, "A larger number makes each loop of the band thicker."),
        .init("color", "Band Color", .color, .vector([0.05, 0.04, 0.04]), "The colour of the band around the hair."),
        flag("fixed", "Fixed", false, "Turning it on keeps the form of what is tied against the head when the rest moves, as a bun needs."),
        seed,
      ])
    }
    /// A node that takes hairs and gives them changed.
    func finishing(_ title: String, _ settings: [WiredSetting]) -> WiredDefinition<Self> {
      .init(title, .hairs, inputs: [hairs, mask], outputs: [hairs], settings: settings)
    }
    /// A node that gives a mask, times the one that comes in.
    func masking(_ title: String, _ settings: [WiredSetting]) -> WiredDefinition<Self> {
      .init(title, .masks, inputs: [mask], outputs: [mask], settings: settings)
    }

    switch self {
    case .scalp:
      return .init("Scalp", .source, inputs: [.init("line", "Hairline", .curves), mask], outputs: [.init("skin", "Skin", .mask)], settings: [
        number("soft", "Soft Edge", 0...10, "cm", 0.6, main: true, "More of it thins the hair over a wider band towards the hairline."),
        flag("other", "Other Side", false, "Turning it on grows the hair outside the hairline instead of inside it."),
      ])
    case .curves:
      return .init("Curves", .source, outputs: [.init("curves", "Curves", .curves)], settings: [
        .init("points", "Points", .places(2...500, -1000...1000, unit: "m"), .numbers([0, 0, 0, 0, 0.1, 0]),
              "More points let the line follow a finer shape."),
        flag("closed", "Closed", false, "Turning it on joins the last point back to the first."),
        flag("onSkin", "On the Skin", true, "Turning it on lays the line onto the nearest skin."),
      ])
    case .guides:
      return .init("Guides", .source, inputs: [.init("skin", "Skin", .mask)], outputs: [guides], settings: [
        whole("count", "Guides", 3...20000, 1500, main: true, "More guides hold finer detail of the style and take longer."),
        whole("points", "Points", 4...GroomKernel.most, 16, "More points let each guide bend more finely."),
        seed,
      ])
    case .guideCurves:
      return .init("Guide Curves", .source, inputs: [.init("skin", "Skin", .mask), .init("line", "Parting", .curves)], outputs: [guides], settings: [
        .init("set", "Set", .text, .text(""), "The set of ready curves, by name, that become the guides."),
        whole("points", "Points", 4...GroomKernel.most, 32, "More points let each guide follow its curve more finely."),
      ])
    case .length:
      return styling("Length", [
        number("length", "Length", 0.1...300, "cm", 38, main: true, "A larger number makes the hair longer."),
        number("spread", "Spread", 0...1, "", 0.15, main: true, "More spread makes the shortest hairs shorter than the rest."),
        seed,
      ])
    case .part:
      return styling("Part", [
        number("reach", "Reach", 0.5...50, "cm", 8, main: true, "A larger reach parts the hair further from the line."),
        number("lean", "Lean", 0...90, "°", 70, main: true, "More lean lays the hair flatter, from standing up at 0 to lying on the skin at 90."),
      ], .init("line", "Line", .curves))
    case .direction:
      return styling("Direction", [
        number("lean", "Lean", 0...90, "°", 60, main: true, "More lean lays the hair flatter, from standing up at 0 to lying on the skin at 90."),
        number("fall", "Fall", 0...1, "", 1, main: true, "More of it lets the weight of the hair pull it further down."),
        number("coat", "Coat", 0...15, "cm", 2.5, main: true, "A larger coat makes the hair lie thicker on the body."),
        number("bend", "Bend", 0.5...50, "cm", 6, "A larger bend lets the hair go further before it falls."),
        number("whirl", "Whirl", -180...180, "°", 20, "More of it turns the hair further around the crown."),
        vector("comb", "Comb", -1...1, "", "A longer arrow combs all of the hair harder the way it points."),
        vector("crown", "Crown", -1000...1000, "m", "Larger numbers move the place the hair spreads from, and all zeros find the middle of the hair."),
        number("split", "Split", 0...1, "", 0.5, "More of it sends hair that meets a shoulder to its front or back, by the side of the head it grows on."),
      ])
    case .lift:
      return styling("Lift", [
        number("lift", "Lift", 0...20, "cm", 1, main: true, "More lift raises the hair further off the skin."),
        number("at", "At", 0...50, "cm", 3, "A larger number moves the highest part further along the hair."),
      ])
    case .bend:
      return styling("Bend", [
        number("angle", "Angle", -720...720, "°", 40, main: true, "A larger angle turns the ends of the hair further about themselves."),
        number("start", "Start", 0...1, "", 0.6, main: true, "A later start leaves more of the hair unbent."),
      ])
    case .smooth:
      return styling("Smooth", [
        number("strength", "Strength", 0...1, "", 0.5, main: true, "More strength takes out more of the kinks."),
        whole("rounds", "Rounds", 1...50, 4, "More rounds make the hair smoother still."),
        number("around", "Around", 0...1, "", 0, "More of it makes each guide go along with those around it."),
      ])
    case .tie:
      return gathering("Tie", [
        number("width", "Width", 0.3...15, "cm", 2.4, main: true, "A larger number leaves the hair thicker where it is tied."),
        number("tail", "Tail", 0...300, "cm", 0, main: true, "A larger number makes the hair longer from the tie on; 0 keeps each hair as long as it was."),
        number("uneven", "Uneven", 0...1, "", 0, "More of it lets hair that comes from further away end higher; at 1 all hair is of one length."),
        number("full", "Fullness", 0.3...40, "cm", 7, main: true, "A larger number makes the tail wider at its middle."),
        number("flat", "Flatness", 0...0.9, "", 0, "More of it makes the tail less deep than it is wide, as it lies on a back; 0 leaves it round."),
        number("taper", "Taper", 0...1, "", 0.6, "More of it makes the tail thinner towards its end."),
      ], "A larger number makes the tail stand out further before it falls.")
    case .braid:
      return gathering("Braid", [
        number("length", "Length", 1...300, "cm", 30, main: true, "A larger number makes the braid longer."),
        number("width", "Width", 0.3...30, "cm", 6, main: true, "A larger number makes the braid wider."),
        number("tight", "Tightness", 0...1, "", 0.5, main: true, "More of it weaves the strands in shorter turns."),
        number("taper", "Taper", 0...1, "", 0.5, "More of it makes the braid thinner towards its end."),
        number("tuft", "Tuft", 0.5...100, "cm", 7, main: true, "A larger number leaves more loose hair under the end of the braid."),
      ], "A larger number makes the braid stand out further before it falls.")
    case .simulate:
      return .init("Simulate", .guides, inputs: [guides], outputs: [guides], settings: [
        number("stiffness", "Stiffness", 0...100, "×", 1, main: true, "A larger number bends the hair less easily; 1 is a human hair."),
        number("hold", "Hold", 0...1, "", 0.4, main: true, "More hold keeps the hair closer to its style, most at the root and hardly at the tip."),
        number("damping", "Damping", 0...1, "", 0.4, main: true, "More damping lets the hair stop shaking sooner."),
        number("air", "Air", 0...1, "", 0.12, main: true, "More air slows the hair down as it swings and lets the wind take it further; 1 is a single hair on its own."),
        number("volume", "Volume", 0...1, "", 0.2, main: true, "More of it keeps the hair as full as its style is."),
        number("rub", "Rub", 0...1, "", 0.4, "More of it makes hairs that touch move together, and slows them on the body."),
        number("gap", "Gap", 0...20, "mm", 1.5, "A larger gap keeps moving hair further off the body, where the style leaves that much room."),
        number("weight", "Weight", 0...5, "×", 1, "A larger number pulls the hair down harder; 0 lets it float."),
        vector("wind", "Wind", -50...50, "m/s", "A longer arrow is a stronger wind, blowing the way it points in the scene."),
        number("gusts", "Gusts", 0...1, "", 0.4, "More of it lets the wind come and go."),
      ])
    case .hair:
      return .init("Hair", .fill, inputs: [guides, mask], outputs: [hairs], settings: [
        whole("count", "Hairs", 100...1_000_000, 100_000, main: true, "More hairs make a fuller head and take longer."),
        whole("points", "Points", 4...GroomKernel.most, 32, "More points make each hair curve more smoothly."),
        whole("share", "Guides per Hair", 1...3, 3, "More guides per hair blend their shapes more softly."),
        number("gather", "Gather", 0...1, "", 0, "More of it brings each hair closer to its guides on its way from its root."),
        number("within", "Within", 0.1...100, "cm", 8, "A larger number takes the hair longer to get closer to its guides."),
        seed,
      ])
    case .clump:
      return finishing("Clump", [
        number("size", "Size", 0.1...20, "cm", 1.6, main: true, "A larger size gathers the hair into broader clumps."),
        number("tight", "Tightness", 0...1, "", 0.75, main: true, "More tightness draws the hairs closer to the middle of their clump, most at the tips."),
        number("start", "Start", 0...1, "", 0.1, "A later start keeps more of the hair from the root out of the clumps."),
        number("shape", "Shape", 0.1...5, "", 1, "A larger number holds the clumps together nearer to the tips."),
        whole("repeats", "Repeats", 1...4, 2, main: true, "More repeats split the clumps again into smaller clumps."),
        number("shrink", "Shrink", 0.1...0.9, "", 0.4, "A larger number keeps each smaller clump closer in size to the one before."),
        number("strays", "Strays", 0...1, "", 0.05, "More of it leaves more hairs out of the clumps."),
        number("head", "On the Head", 0...1, "", 0, "More of it draws tied hair together on its way over the head too, in strands as a comb leaves them."),
        flag("guides", "Follow Guides", false, "The hairs of each guide gather around it, or those of a lock of guides around its middle, whatever the size."),
        seed,
      ])
    case .wave:
      return finishing("Wave", [
        number("length", "Wave Length", 0.5...50, "cm", 7, main: true, "A longer wave length makes wider, lazier waves."),
        number("height", "Height", 0...10, "cm", 0.9, main: true, "More height makes deeper waves."),
        number("start", "Start", 0...100, "cm", 10, main: true, "A larger number starts the waves further from the root."),
        number("grow", "Grow", 0...50, "cm", 8, "A larger number lets the waves take longer to reach their full height."),
        number("curl", "Curl", 0...1, "", 0.25, "More curl turns flat waves into spirals."),
        number("vary", "Vary", 0...1, "", 0.3, "More of it puts the waves of neighboring locks out of step and makes them differ in size."),
        number("lock", "Lock", 0.1...30, "cm", 2.5, "A larger number makes wider locks of hairs wave together."),
        seed,
      ])
    case .frizz:
      return finishing("Frizz", [
        number("height", "Height", 0...20, "mm", 0.8, main: true, "More height makes the hair fuzzier."),
        number("length", "Length", 0.1...20, "cm", 1.5, main: true, "A longer length makes the small kinks broader."),
        number("start", "Start", 0...100, "cm", 1, "A larger number keeps the hair smooth further from the root."),
        seed,
      ])
    case .strays:
      return finishing("Strays", [
        number("share", "Share", 0...1, "", 0.03, main: true, "A larger share makes more single hairs leave the others."),
        number("height", "Height", 0...10, "cm", 1, main: true, "More height takes the stray hairs further from the others."),
        number("length", "Length", 0.5...50, "cm", 8, "A longer length makes the stray hairs wander in wider sweeps."),
        seed,
      ])
    case .trim:
      return finishing("Trim", [
        number("longest", "Longest", 0.1...300, "cm", 38, main: true, "A larger number cuts less off the long hair."),
        number("level", "Level", 0...300, "cm", 0, main: true, "A larger number lets hair hang lower under the top of the head before it is cut off; 0 cuts by length alone."),
        number("uneven", "Uneven", 0...1, "", 0.05, main: true, "More of it cuts some of the hair shorter for a ragged end."),
        seed,
      ])
    case .thickness:
      return .init("Thickness", .hairs, inputs: [hairs], outputs: [hairs], settings: [
        number("root", "Root", 5...1000, "µm", 80, main: true, "A larger number makes each hair thicker at the root."),
        number("tip", "Tip", 1...1000, "µm", 35, main: true, "A larger number makes each hair thicker at the tip."),
        number("taper", "Taper", 0...1, "", 0.5, "A larger number starts the thinning further towards the tip."),
      ])
    case .noise:
      return masking("Noise", [
        number("size", "Size", 0.1...100, "cm", 3, main: true, "A larger size makes broader patches."),
        number("low", "Low", 0...1, "", 0, main: true, "A higher number raises the least the mask gives."),
        number("high", "High", 0...1, "", 1, main: true, "A higher number raises the most the mask gives."),
        number("contrast", "Contrast", 0...1, "", 0.5, "More contrast makes the edges of the patches harder."),
        seed,
      ])
    case .random:
      return masking("Random", [
        number("low", "Low", 0...1, "", 0, main: true, "A higher number raises the least the mask gives."),
        number("high", "High", 0...1, "", 1, main: true, "A higher number raises the most the mask gives."),
        seed,
      ])
    case .along:
      return masking("Along Hair", [
        number("root", "Root", 0...1, "", 0, main: true, "A higher number makes the effect stronger at the root."),
        number("middle", "Middle", 0...1, "", 0.5, main: true, "A higher number makes the effect stronger in the middle."),
        number("tip", "Tip", 0...1, "", 1, main: true, "A higher number makes the effect stronger at the tip."),
        number("at", "Middle At", 0.01...0.99, "", 0.5, "A larger number moves the middle towards the tip."),
      ])
    case .picture:
      return masking("Picture", [
        .init("picture", "Picture", .text, .text(""), "The grey picture that says, by its shades, where on the skin the mask gives more."),
        number("low", "Low", 0...1, "", 0, "A higher number raises what the mask gives where the picture is black."),
        number("high", "High", 0...1, "", 1, "A higher number raises what the mask gives where the picture is white."),
      ])
    case .output:
      return .init("Output", .output, inputs: [hairs])
    }
  }
}

public typealias GroomGraph = WiredGraph<GroomNodeKind>
public typealias GroomNode = WiredNode<GroomNodeKind>

extension GroomGraph {
  /// The node whose output reaches this input, past those that are switched off: they let through what comes into their first input of the same cargo. Nil when nothing does.
  public func giver(of node: String, _ input: String) -> GroomNode? {
    var port = source(of: node, input)
    var passed: Set<String> = []
    while let from = port, passed.insert(from.node).inserted, let given = self.node(from.node) {
      guard given.isOff else { return given }
      let definition = given.kind.definition
      let cargo = definition.outputs.first { $0.name == from.socket }?.cargo
      port = definition.inputs.first { $0.cargo == cargo }.flatMap { source(of: given.id, $0.name) }
    }
    return nil
  }

  /// The nodes that Output needs, itself among them, each after those it takes from. None that are switched off or lead nowhere.
  public var working: [GroomNode] {
    var waiting = nodes.filter { $0.kind == .output && !$0.isOff }
    var needed = Set(waiting.map(\.id))
    while let next = waiting.popLast() {
      for input in next.kind.definition.inputs {
        if let from = giver(of: next.id, input.name), needed.insert(from.id).inserted { waiting.append(from) }
      }
    }
    // Wires in a circle, which a checked graph does not have, leave nothing to work.
    return ((try? order()) ?? []).filter { needed.contains($0.id) }
  }

  /// Everything wired in a row, for a skin that hair grows on everywhere.
  public static var standard: GroomGraph {
    let row: [GroomNodeKind] = [.scalp, .guides, .length, .direction, .hair, .clump, .wave, .frizz, .thickness, .output]
    let nodes = row.enumerated().map { GroomNode(id: $1.rawValue, kind: $1, position: [Float($0) * 220, 0]) }
    let wires = zip(row, row.dropFirst()).map { from, to in
      // The scalp's skin is a mask; all others give what the next one takes under the same name.
      let socket = from.definition.outputs[0].name
      return WiredLink(.init(from.rawValue, socket), .init(to.rawValue, socket))
    }
    return GroomGraph(nodes: nodes, wires: wires)
  }
}
