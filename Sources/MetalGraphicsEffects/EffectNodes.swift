import Foundation
import MetalGraphicsNodes
import simd

/// What a wire of an effect carries.
public enum EffectSocketType: String, Codable, Sendable { case source, force, gas, look, stream, water }
public enum EffectNodeGroup: String, CaseIterable, Sendable { case sources, forces, solvers, particles, look }

/// Every kind of node of an effect. The raw values are in files: never change one.
public enum EffectNodeKind: String, Codable, WiredKind {
  public typealias Cargo = EffectSocketType
  public typealias Group = EffectNodeGroup
  case point, shape, burner, burning, wind, turbulence, objects, air, smokeLook, fireLook, embers, output, burst, sparks, wheels, exhaust, dust, tap, filled, water, spray, waterLook, rain
  case cloud, cloudFile

  public static let whole = "An effect"
  public static let mostNodes = 64
  public static let single: Set<Self> = [.output]
  public static let oneOf: Set<Self> = [.air, .water, .rain, .cloud, .cloudFile]
  /// Those that an effect always keeps: it is made with them.
  public static let kept = single.union(oneOf)
  /// Whether it does something in an effect of air, of water, of rain, or in one that is a cloud.
  public func fits(_ solver: Self) -> Bool {
    let clouds: Set<Self> = [.cloud, .cloudFile]
    if clouds.contains(self) || clouds.contains(solver) {
      return self == solver || clouds.contains(solver) && ([.smokeLook, .output].contains(self) || self == .wind && solver == .cloud)
    }
    if self == .rain || solver == .rain { return solver == .rain && [.wind, .output, .rain].contains(self) }
    let d = definition, cargo = Set((d.inputs + d.outputs).map(\.cargo))
    if self == .turbulence || self == .output { return self == .output || solver == .air }
    return solver == .water ? cargo.isDisjoint(with: [.source, .gas]) : cargo.isDisjoint(with: [.stream, .water])
  }
  static func isForce(_ kind: Self) -> Bool { kind.definition.group == .forces }
  /// A node takes part when wires lead from it to Output: that is its switch.
  public static let canSwitchOff = false
  public var definition: WiredDefinition<Self> { Self.table[self]! }
  private static let table = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.made()) })

  private func made() -> WiredDefinition<Self> {
    func number(_ name: String, _ label: String, _ range: ClosedRange<Double>, _ unit: String, _ standard: Double, main: Bool = false,
                _ help: String) -> WiredSetting {
      WiredSetting(name, label, .number(range, unit: unit), .number(standard), main: main, help)
    }
    func vector(_ name: String, _ label: String, _ range: ClosedRange<Double>, _ unit: String, _ standard: SIMD3<Double>, main: Bool = false,
                _ help: String) -> WiredSetting {
      WiredSetting(name, label, .vector(range, unit: unit), .vector(standard), main: main, help)
    }
    let out = WiredSocket<Cargo>("out", "Out", [.point, .shape, .burner, .burning, .burst, .wheels, .exhaust, .dust].contains(self) ? .source : .force)
    let stream = WiredSocket<Cargo>("out", "Out", .stream)
    let emission = [
      number("smoke", "Smoke", 0...1000, "g/s", 0.15, main: true, "More of it makes thicker smoke."),
      number("heat", "Heat", 0...10000, "kW", 2, main: true, "More heat makes the smoke rise faster."),
      vector("speed", "Speed", -50...50, "m/s", [0, 0.3, 0], "The way and the pace at which the smoke comes out."),
      number("uneven", "Uneven", 0...1, "", 0.5, "Turns a steady stream into puffs."),
      vector("offset", "Offset", -100...100, "m", .zero, "Moves the place where the smoke comes out."),
    ]
    switch self {
    case .point:
      return .init("Point", .sources, outputs: [out], settings: [
        number("radius", "Radius", 0.01...10, "m", 0.15, main: true, "A larger radius makes a wider column of smoke."),
      ] + emission)
    case .shape:
      return .init("Shape", .sources, outputs: [out], settings: [
        .init("object", "Object", .object, .text(""), "The smoke comes from this object and follows it."),
        .init("shape", "Shape", .choice(["sphere", "box", "cylinder"]), .text("box"), "The form of the place the smoke comes from."),
        vector("size", "Size", 0.01...100, "m", [0.5, 0.1, 0.5], "A larger size spreads the smoke over more room."),
      ] + emission)
    case .burner:
      return .init("Burner", .sources, outputs: [out], settings: [
        .init("fuel", "Fuel", .choice(["wood", "petrol", "propane"]), .text("wood"), main: true, "Petrol makes darker smoke than wood or propane."),
        number("power", "Power", 0...10000, "kW", 50, main: true, "More power makes the flames taller."),
        number("radius", "Radius", 0.01...10, "m", 0.25, main: true, "A larger radius makes a wider and lower fire."),
        .init("isLit", "Lit", .flag, .flag(true), "A lit burner burns, and an unlit one only lets out gas."),
        number("uneven", "Uneven", 0...1, "", 0.3, "More of it makes the flames come in puffs."),
        vector("speed", "Speed", -50...50, "m/s", .zero, "The way and the pace at which the gas comes out."),
        vector("offset", "Offset", -100...100, "m", .zero, "Moves the place where the fire stands."),
        number("lasts", "Lasts", 0...3600, "s", 0, "The burner goes out after so long. 0 keeps it going."),
      ])
    case .burst:
      return .init("Burst", .sources, outputs: [out], settings: [
        .init("fuel", "Fuel", .choice(["wood", "petrol", "propane"]), .text("petrol"), main: true, "Petrol leaves a darker cloud than propane. Wood is fine dust of it."),
        number("amount", "Amount", 0.01...1000, "kg", 1, main: true, "More fuel makes a larger fireball that lasts longer. The room of the air grows with it."),
        number("time", "Goes Off", 0...3600, "s", 0.5, main: true, "When it goes off on the timeline."),
        number("push", "Push", 0...100, "m/s", 20, main: true, "How fast it throws light things beside it that are loose. Heavy and distant ones get less, and 0 moves nothing."),
        number("speed", "Throw", 0...100, "m/s", 25, "How fast the fuel is thrown apart. Faster makes a wider and shorter fireball."),
        number("uneven", "Uneven", 0...1, "", 0.5, "More of it makes the fireball more ragged."),
        vector("offset", "Offset", -100...100, "m", .zero, "Moves the place where it goes off."),
      ])
    case .burning:
      return .init("Burning", .sources, outputs: [out], settings: [
        .init("object", "Object", .object, .text(""), "This object catches fire where flames heat it. With none, all that are marked to burn do."),
        number("strength", "Flames", 0...20, "", 1, main: true, "More of it gives more gas to burn, and larger flames. 1 is smooth wood, and split logs have 2."),
        number("pace", "Pace", 0.1...500, "", 10, main: true, "How many times faster than in truth it burns down."),
        number("moisture", "Moisture", 0...2, "", 0.12, "Wetter wood catches fire later and burns weaker."),
        number("crackle", "Crackle", 0...20, "", 1, "More of it makes more pops, which throw embers."),
      ])
    case .wheels:
      return .init("Wheels", .sources, outputs: [out], settings: [
        .init("object", "Car", .object, .text(""), "The car whose tyres smoke. With none it is the first one of the scene."),
        number("smoke", "Smoke", 0...20, "", 1, main: true, "How much smoke comes from tyres that slide. 1 is a street tyre."),
        number("mist", "Mist", 0...20, "", 1, main: true, "How much of the water that tyres throw up from a wet road floats as mist."),
        number("heat", "Heat", 0...20, "", 1, "More heat makes the smoke rise faster."),
        number("uneven", "Uneven", 0...1, "", 0.6, "Turns a steady stream into puffs."),
      ])
    case .exhaust:
      return .init("Exhaust", .sources, outputs: [out], settings: [
        .init("object", "Machine", .object, .text(""), "The car or engine whose exhaust it is. With none it is the first one of the scene."),
        number("flames", "Flames", 0...20, "", 1, main: true, "How large the flames are that leave the exhaust with a bang."),
      ])
    case .dust:
      return .init("Dust", .sources, outputs: [out], settings: [
        number("amount", "Dust", 0...20, "", 1, main: true, "How much comes up where wheels, feet and falling things meet dusty ground."),
        number("uneven", "Uneven", 0...1, "", 0.6, "Turns a steady stream into puffs."),
      ])
    case .wind:
      return .init("Wind", .forces, outputs: [out], settings: [
        vector("wind", "Wind", -50...50, "m/s", [0.6, 0, 0], main: true, "Smoke drifts this way, and spray of water, faster with larger numbers."),
        number("gusts", "Gusts", 0...1, "", 0.3, "More gusts make the drift come and go."),
      ])
    case .turbulence:
      return .init("Turbulence", .forces, outputs: [out], settings: [
        number("strength", "Turbulence", 0...50, "m/s²", 1.5, main: true, "More of it tosses the smoke about harder."),
        number("size", "Size", 0.01...20, "m", 0.6, "A larger size makes broader bends in the smoke."),
        number("swirl", "Swirl", 0...20, "1/s", 3, main: true, "More swirl keeps the small curls lively."),
      ])
    case .objects:
      return .init("Objects", .forces, outputs: [out], settings: [
        .init("meets", "Meets", .choice(["all", "marked"]), .text("all"), "Which objects the smoke or water flows around."),
      ])
    case .air:
      return .init("Air", .solvers, inputs: [.init("sources", "Sources", .source, many: true), .init("forces", "Forces", .force, many: true)],
                  outputs: [.init("gas", "Gas", .gas)], settings: [
        number("cell", "Cell", 0.002...1, "m", 0.04, main: true, "Smaller cells show finer movement and take longer."),
        number("fine", "Fine Cell", 0.001...1, "m", 0.015, "Smaller fine cells show sharper detail in the smoke."),
        vector("size", "Box", 0.1...200, "m", [4, 6, 4], "A larger box lets the smoke travel further before it vanishes."),
        .init("floor", "Floor", .flag, .flag(true), "With a floor, the smoke cannot go below the ground."),
        number("cooling", "Cooling", 0...10, "1/s", 0.25, "Faster cooling stops the smoke rising sooner."),
        number("fading", "Fading", 0...10, "1/s", 0, "Faster fading makes the smoke disappear sooner."),
        number("settling", "Settling", 0...10, "m/s", 0, "Faster settling lets the smoke sink to the ground like dust."),
      ])
    case .smokeLook:
      return .init("Smoke Look", .look, inputs: [.init("gas", "Gas", .gas)], outputs: [.init("look", "Look", .look)], settings: [
        .init("color", "Colour", .color, .vector([0.8, 0.8, 0.8]), main: true, "The colour of the smoke in the light."),
        number("density", "Density", 0...20, "", 1, main: true, "Higher density makes the smoke harder to see through."),
        number("onwards", "Onwards", 0...0.95, "", 0.5, "More of it lets light go through the smoke more straight: bright rims against the light. Only on NVIDIA GPUs."),
      ])
    case .fireLook:
      return .init("Fire Look", .look, inputs: [.init("gas", "Gas", .gas)], outputs: [.init("look", "Look", .look)], settings: [
        number("brightness", "Brightness", 0...20, "", 1, main: true, "Higher brightness makes the flames glow more."),
        number("blue", "Blue", 0...10, "", 1, "More of it makes the blue at the foot of the flames stronger."),
        number("shimmer", "Shimmer", 0...10, "", 1, "How much the hot air bends what is seen through it. 1 is as in truth."),
        number("sheets", "Sheets", 0...1, "", 0.8, "How much the glow gathers in thin sheets. 0 spreads it evenly."),
      ])
    case .embers:
      return .init("Embers", .particles, inputs: [.init("gas", "Gas", .gas)], outputs: [.init("look", "Look", .look)], settings: [
        number("amount", "Embers", 0...20, "", 1, main: true, "More of it lets more embers fly from what glows."),
      ])
    case .sparks:
      return .init("Sparks", .particles, inputs: [.init("gas", "Gas", .gas)], outputs: [.init("look", "Look", .look)], settings: [
        number("amount", "Sparks", 0...2000, "", 400, main: true, "How many fly from each source: all at once from a burst, in a second from others."),
        number("speed", "Speed", 0...100, "m/s", 12, main: true, "Faster sparks fly farther."),
        number("size", "Size", 0.1...5, "mm", 0.6, "Larger sparks fly farther and glow longer."),
        vector("way", "Way", -1...1, "", .zero, "Where they fly to. Zero throws them to all sides."),
        number("spread", "Spread", 0...2, "", 0.3, "How far they spread around that way."),
      ])
    case .tap:
      return .init("Tap", .sources, outputs: [stream], settings: [
        number("flow", "Flow", 0...500, "l/s", 0.2, main: true, "How much water comes out. A kitchen tap gives 0.2 litres a second, a fire hose 10."),
        number("radius", "Radius", 0.001...5, "m", 0.01, main: true, "The same flow through a narrower mouth is faster."),
        vector("way", "Way", -1...1, "", [0, -1, 0], "Where the water flows to."),
        .init("object", "Object", .object, .text(""), "The tap moves and turns with this object."),
        vector("offset", "Offset", -100...100, "m", .zero, "Moves the place where the water comes out."),
        number("starts", "Opens", 0...3600, "s", 0, "When the water begins to flow on the timeline."),
        number("lasts", "Lasts", 0...3600, "s", 0, "The tap closes after so long. 0 leaves it open."),
      ])
    case .filled:
      return .init("Filled With Water", .sources, outputs: [stream], settings: [
        number("level", "Level", 0...1, "", 0.5, main: true, "How full it is: 1 is up to the brim."),
        .init("object", "Object", .object, .text(""), "The vessel that is full of water at the start, such as a glass or a bucket."),
        .init("shape", "Shape", .choice(["tank", "box", "cylinder", "sphere"]), .text("tank"), "Without a vessel, the tank is the whole Box of the Water node, and the others are bodies of water that fall."),
        vector("size", "Size", 0.01...100, "m", [0.5, 0.5, 0.5], "How large the box, cylinder or sphere is."),
        vector("offset", "Offset", -100...100, "m", .zero, "Moves the box, cylinder or sphere."),
      ])
    case .water:
      return .init("Water", .solvers, inputs: [.init("sources", "Sources", .stream, many: true), .init("forces", "Forces", .force, many: true)],
                  outputs: [.init("water", "Water", .water)], settings: [
        number("cell", "Cell", 0.001...1, "m", 0.04, main: true, "Smaller cells show finer waves and take longer."),
        number("fine", "Fine Cell", 0.001...1, "m", 0.02, "The cells of renders. Smaller ones show sharper splashes."),
        vector("size", "Box", 0.02...200, "m", [2, 1, 2], "The room that the water can be in."),
        .init("walls", "Walls", .flag, .flag(true), "With walls the water stays in the box, and without them it runs off at its sides."),
        .init("floor", "Floor", .flag, .flag(true), "With a floor, the water cannot fall below the ground."),
        .init("floats", "Floats", .flag, .flag(true), "Loose objects swim or sink, and the water carries them along."),
        number("splash", "Splash", 0...1, "", 0.9, "More of it keeps small waves and splashes alive for longer."),
      ])
    case .spray:
      return .init("Spray and Foam", .particles, inputs: [.init("water", "Water", .water)], outputs: [.init("look", "Look", .look)], settings: [
        number("spray", "Spray", 0...20, "", 1, main: true, "How many fine drops fly off where the water is torn."),
        number("foam", "Foam", 0...20, "", 1, main: true, "How many bubbles there are where water and air are stirred."),
        number("lasts", "Lasts", 0.1...60, "s", 3, "How long foam lies on the water. Soapy or salty water keeps it longer."),
      ])
    case .waterLook:
      return .init("Water Look", .look, inputs: [.init("water", "Water", .water)], outputs: [.init("look", "Look", .look)], settings: [
        .init("color", "Colour", .color, .vector([0.86, 0.976, 0.996]), main: true, "The colour that white light has once it has gone through the water."),
        number("depth", "Depth", 0.001...1000, "m", 1, main: true, "How far the light goes until it has that colour. A smaller depth makes the colour stronger."),
      ])
    case .rain:
      return .init("Rain", .solvers, inputs: [.init("forces", "Forces", .force, many: true)], outputs: [.init("look", "Look", .look)], settings: [
        number("rate", "Rain", 0.1...200, "mm/h", 25, main: true, "How much falls. Drizzle is 1, a shower 10 to 30, a cloudburst 100."),
        number("strength", "Strength", 0...20, "", 1, main: true, "How plainly the drops show, 1 as they do. Films make them plainer."),
        number("streak", "Streak", 0.0005...0.05, "s", 0.004, "How long a camera looks at each drop where no shutter says so. In longer streaks each drop is fainter."),
        number("pace", "Pace", 1...1000, "", 1, "How many times faster than in truth water gathers and runs together."),
        number("before", "Rained Before", 0...600, "min", 5, main: true, "How long it has rained when the timeline starts."),
        number("uneven", "Hollows", 0...50, "mm", 20, main: true, "How deep the ground's hollows are, where puddles stand. A good road has 5, a worn yard 20."),
        number("soaks", "Soaks", 0...200, "mm/h", 0, "How much of it goes into the ground."),
        number("size", "Area", 1...400, "m", 24, "How wide the ground is on which puddles are worked out. Beyond it everything is evenly wet."),
        number("cell", "Cell", 0.01...1, "m", 0.06, "Smaller cells show finer edges of puddles."),
      ])
    case .cloud:
      return .init("Cloud", .solvers, inputs: [.init("forces", "Forces", .force, many: true)], outputs: [.init("gas", "Gas", .gas)], settings: [
        .init("shape", "Shape", .choice(["ball", "box"]), .text("ball"), "A ball suits a single cloud, and a box a bank of fog."),
        vector("size", "Size", 0.01...100_000, "m", [4, 2.6, 4], main: true, "How wide, high and long it is."),
        number("distance", "Sight", 0.001...100_000, "m", 0.2, main: true, "How far one can see in it where it is thickest."),
        number("fill", "Filled", 0...1, "", 0.85, main: true, "How much of its shape is cloud. With little of it only shreds are left."),
        number("billows", "Billows", 0.001...100_000, "m", 2.2, main: true, "How large its largest bulges are."),
        .init("detail", "Detail", .whole(1...10), .number(7), "How many sizes of bulges there are, each half as large as the one before."),
        number("rough", "Rough", 0...1, "", 0.7, "How much the small bulges stand out from the large ones."),
        number("soft", "Soft Edges", 0...1, "", 0.1, "How slowly it gets thicker from its edges on."),
        number("wisps", "Shreds", 0...1, "", 0, "More of it leaves thin shreds at the edges instead of round bulges."),
        number("flat", "Flat Foot", 0...1, "", 0.6, "How much of a ball is cut off below. Heap clouds stand on a flat foot."),
        number("settles", "Settles", 0...1, "", 0, "How much thinner it is on top. Fog lies thickest on the ground."),
        .init("seed", "Seed", .whole(0...9999), .number(3), "Another number makes another cloud of the same kind."),
        number("pace", "Changes", 0...600, "1/min", 0, "How often in a minute its bulges come and go. 0 leaves them as they are."),
        number("cell", "Cell", 0.0005...1000, "m", 0.02, "Smaller cells show finer edges. A cloud that would have too many gets larger ones."),
      ])
    case .cloudFile:
      return .init("Cloud File", .solvers, outputs: [.init("gas", "Gas", .gas)], settings: [
        .init("path", "File", .file, .text(""), main: true, "A file of OpenVDB (.vdb) with a cloud or smoke in it."),
        .init("grid", "Grid", .text, .text(""), "Which of its grids says how dense it is. Without a name it is the one called density."),
        number("density", "Density", 0...100_000, "1/m", 1, main: true, "How fast it swallows light where the file says 1. More of it makes a thicker cloud."),
        .init("up", "Up", .choice(VDBFile.Up.allCases.map(\.rawValue)), .text("auto"), "Which way is up in the file. By itself it is z in files of Blender and y in others."),
        .init("stands", "On Its Place", .flag, .flag(true), "The cloud stands on its own place. Without it, it is where the file has it."),
        number("rate", "Files a Second", 0...240, "1/s", 0, "Plays the files that are numbered on from this one. 0 shows only this one."),
        number("start", "Starts", 0...36_000, "s", 0, "When the row of files begins."),
      ])
    case .output:
      return .init("Output", .look, inputs: [.init("looks", "Looks", .look, many: true)])
    }
  }
}
