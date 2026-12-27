import Foundation
import MetalGraphicsNodes
import simd

/// How an effect is made: nodes, and the wires from what one gives to what another takes.
public typealias EffectGraph = WiredGraph<EffectNodeKind>
public typealias EffectNode = WiredNode<EffectNodeKind>

extension EffectGraph {
  /// The ready effect of + Add ▸ Effect ▸ Smoke.
  public static var smoke: EffectGraph {
    EffectGraph(nodes: [
      EffectNode(id: "point", kind: .point),
      EffectNode(id: "wind", kind: .wind, position: [0, 120]),
      EffectNode(id: "turbulence", kind: .turbulence, position: [0, 240]),
      EffectNode(id: "objects", kind: .objects, position: [0, 360]),
      EffectNode(id: "air", kind: .air, position: [220, 120]),
      EffectNode(id: "smokeLook", kind: .smokeLook, position: [440, 180]),
      EffectNode(id: "output", kind: .output, position: [660, 160]),
    ], wires: [
      WiredLink(.init("point", "out"), .init("air", "sources")),
      WiredLink(.init("wind", "out"), .init("air", "forces")),
      WiredLink(.init("turbulence", "out"), .init("air", "forces")),
      WiredLink(.init("objects", "out"), .init("air", "forces")),
      WiredLink(.init("air", "gas"), .init("smokeLook", "gas")),
      WiredLink(.init("smokeLook", "look"), .init("output", "looks")),
    ])
  }

  /// The ready effect of + Add ▸ Effect ▸ Fire. Things near it that are marked to burn catch fire from it.
  public static var fire: EffectGraph {
    EffectGraph(nodes: [
      EffectNode(id: "burner", kind: .burner),
      EffectNode(id: "burning", kind: .burning, position: [0, 120]),
      EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.1, 0, 0]), "gusts": .number(0.4)], position: [0, 240]),
      EffectNode(id: "turbulence", kind: .turbulence, settings: ["strength": .number(0.5), "size": .number(0.3), "swirl": .number(2)], position: [0, 360]),
      EffectNode(id: "objects", kind: .objects, position: [0, 480]),
      EffectNode(id: "air", kind: .air, settings: ["cell": .number(0.02), "fine": .number(0.005), "size": .vector([2.5, 2.5, 2.5]), "cooling": .number(0.1)],
                 position: [220, 160]),
      EffectNode(id: "fireLook", kind: .fireLook, position: [440, 120]),
      EffectNode(id: "embers", kind: .embers, position: [440, 240]),
      EffectNode(id: "smokeLook", kind: .smokeLook, settings: ["color": .vector([0.35, 0.34, 0.33])], position: [440, 360]),
      EffectNode(id: "output", kind: .output, position: [660, 200]),
    ], wires: [
      WiredLink(.init("burner", "out"), .init("air", "sources")),
      WiredLink(.init("burning", "out"), .init("air", "sources")),
      WiredLink(.init("wind", "out"), .init("air", "forces")),
      WiredLink(.init("turbulence", "out"), .init("air", "forces")),
      WiredLink(.init("objects", "out"), .init("air", "forces")),
      WiredLink(.init("air", "gas"), .init("fireLook", "gas")),
      WiredLink(.init("air", "gas"), .init("embers", "gas")),
      WiredLink(.init("air", "gas"), .init("smokeLook", "gas")),
      WiredLink(.init("fireLook", "look"), .init("output", "looks")),
      WiredLink(.init("embers", "look"), .init("output", "looks")),
      WiredLink(.init("smokeLook", "look"), .init("output", "looks")),
    ])
  }

  /// The ready effect of + Add ▸ Effect ▸ Explosion: a kilogram of petrol that goes off half a second after the start. The room is that of its fireball and the cloud that rises from it.
  public static var explosion: EffectGraph {
    EffectGraph(nodes: [
      EffectNode(id: "burst", kind: .burst),
      EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.3, 0, 0]), "gusts": .number(0.3)], position: [0, 120]),
      EffectNode(id: "turbulence", kind: .turbulence, settings: ["strength": .number(2), "size": .number(0.8), "swirl": .number(3)], position: [0, 240]),
      EffectNode(id: "objects", kind: .objects, position: [0, 360]),
      EffectNode(id: "air", kind: .air, settings: ["cell": .number(0.1), "fine": .number(0.04), "size": .vector([12, 14, 12]), "cooling": .number(0.2)], position: [220, 120]),
      EffectNode(id: "fireLook", kind: .fireLook, settings: ["blue": .number(0)], position: [440, 60]),
      EffectNode(id: "sparks", kind: .sparks, settings: ["amount": .number(600), "speed": .number(18)], position: [440, 180]),
      EffectNode(id: "smokeLook", kind: .smokeLook, settings: ["color": .vector([0.2, 0.19, 0.18])], position: [440, 300]),
      EffectNode(id: "output", kind: .output, position: [660, 140]),
    ], wires: [
      WiredLink(.init("burst", "out"), .init("air", "sources")),
      WiredLink(.init("wind", "out"), .init("air", "forces")),
      WiredLink(.init("turbulence", "out"), .init("air", "forces")),
      WiredLink(.init("objects", "out"), .init("air", "forces")),
      WiredLink(.init("air", "gas"), .init("fireLook", "gas")),
      WiredLink(.init("air", "gas"), .init("sparks", "gas")),
      WiredLink(.init("air", "gas"), .init("smokeLook", "gas")),
      WiredLink(.init("fireLook", "look"), .init("output", "looks")),
      WiredLink(.init("sparks", "look"), .init("output", "looks")),
      WiredLink(.init("smokeLook", "look"), .init("output", "looks")),
    ])
  }

  /// The ready effect of + Add ▸ Effect ▸ Sparks: a jet of them, as from a grinder, with a wisp of smoke.
  public static var sparks: EffectGraph {
    EffectGraph(nodes: [
      EffectNode(id: "point", kind: .point, settings: ["radius": .number(0.02), "smoke": .number(0.004), "heat": .number(0.05), "speed": .vector([0.5, 0.2, 0])]),
      EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.1, 0, 0]), "gusts": .number(0.3)], position: [0, 120]),
      EffectNode(id: "objects", kind: .objects, position: [0, 240]),
      EffectNode(id: "air", kind: .air, settings: ["cell": .number(0.03), "fine": .number(0.015), "size": .vector([4, 2, 3])], position: [220, 80]),
      EffectNode(id: "sparks", kind: .sparks, settings: ["amount": .number(700), "speed": .number(9), "size": .number(0.3), "way": .vector([1, 0.35, 0]), "spread": .number(0.18)],
                 position: [440, 60]),
      EffectNode(id: "smokeLook", kind: .smokeLook, position: [440, 180]),
      EffectNode(id: "output", kind: .output, position: [660, 100]),
    ], wires: [
      WiredLink(.init("point", "out"), .init("air", "sources")),
      WiredLink(.init("wind", "out"), .init("air", "forces")),
      WiredLink(.init("objects", "out"), .init("air", "forces")),
      WiredLink(.init("air", "gas"), .init("sparks", "gas")),
      WiredLink(.init("air", "gas"), .init("smokeLook", "gas")),
      WiredLink(.init("sparks", "look"), .init("output", "looks")),
      WiredLink(.init("smokeLook", "look"), .init("output", "looks")),
    ])
  }

  /// The ready effect of + Add ▸ Effect ▸ Campfire: a small flame that lights a pile of wood low at one side, and the wood, which burns down to coals in about a
  /// minute. The wood is the object that is given, or all that is marked to burn.
  public static func campfire(wood: UUID? = nil, lighting: SIMD3<Float>) -> EffectGraph {
    let place = SIMD3<Double>(lighting)
    return EffectGraph(nodes: [
      EffectNode(id: "burner", kind: .burner, settings: ["power": .number(6), "radius": .number(0.045), "lasts": .number(6), "offset": .vector(place)]),
      EffectNode(id: "burning", kind: .burning, settings: ["object": .text(wood?.uuidString ?? ""), "strength": .number(2), "pace": .number(25)], position: [0, 120]),
      EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.05, 0, 0]), "gusts": .number(0.4)], position: [0, 240]),
      EffectNode(id: "turbulence", kind: .turbulence, settings: ["strength": .number(0.6), "size": .number(0.3), "swirl": .number(2)], position: [0, 360]),
      EffectNode(id: "objects", kind: .objects, position: [0, 480]),
      EffectNode(id: "air", kind: .air, settings: ["cell": .number(0.015), "fine": .number(0.0075), "size": .vector([1.44, 1.92, 1.44]), "cooling": .number(0.1)],
                 position: [220, 160]),
      EffectNode(id: "fireLook", kind: .fireLook, settings: ["blue": .number(0.06)], position: [440, 120]),
      EffectNode(id: "embers", kind: .embers, position: [440, 240]),
      EffectNode(id: "smokeLook", kind: .smokeLook, settings: ["color": .vector([0.75, 0.75, 0.76]), "density": .number(0.4)], position: [440, 360]),
      EffectNode(id: "output", kind: .output, position: [660, 200]),
    ], wires: [
      WiredLink(.init("burner", "out"), .init("air", "sources")),
      WiredLink(.init("burning", "out"), .init("air", "sources")),
      WiredLink(.init("wind", "out"), .init("air", "forces")),
      WiredLink(.init("turbulence", "out"), .init("air", "forces")),
      WiredLink(.init("objects", "out"), .init("air", "forces")),
      WiredLink(.init("air", "gas"), .init("fireLook", "gas")),
      WiredLink(.init("air", "gas"), .init("embers", "gas")),
      WiredLink(.init("air", "gas"), .init("smokeLook", "gas")),
      WiredLink(.init("fireLook", "look"), .init("output", "looks")),
      WiredLink(.init("embers", "look"), .init("output", "looks")),
      WiredLink(.init("smokeLook", "look"), .init("output", "looks")),
    ])
  }

  /// The smoke of a car's sliding tyres: that of every car that has none of its own, and of + Add ▸ Effect ▸ Tyre Smoke. The room is as large as the cloud of a long skid, and goes along
  /// with the car. The car is the object that is given, or the first one of the scene.
  public static func tyreSmoke(of car: UUID? = nil) -> EffectGraph {
    line([
      EffectNode(id: "wheels", kind: .wheels, settings: ["object": .text(car?.uuidString ?? "")]),
      EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.4, 0, 0.2]), "gusts": .number(0.4)]),
      EffectNode(id: "turbulence", kind: .turbulence, settings: ["strength": .number(0.8), "size": .number(0.9), "swirl": .number(2)]),
      EffectNode(id: "objects", kind: .objects),
    ], EffectNode(id: "air", kind: .air, settings: ["cell": .number(0.08), "fine": .number(0.04), "size": .vector([40, 5, 40]), "cooling": .number(0.4), "fading": .number(0.25)]), [
      EffectNode(id: "smokeLook", kind: .smokeLook, settings: ["color": .vector([0.92, 0.92, 0.93])]),
    ])
  }

  /// The flames at the end of an exhaust when mixture burns there: those of every engine that has none of its own, and of + Add ▸ Effect ▸ Exhaust.
  public static func exhaust(of machine: UUID? = nil) -> EffectGraph {
    line([
      EffectNode(id: "exhaust", kind: .exhaust, settings: ["object": .text(machine?.uuidString ?? "")]),
      EffectNode(id: "turbulence", kind: .turbulence, settings: ["strength": .number(1), "size": .number(0.1), "swirl": .number(4)]),
      EffectNode(id: "objects", kind: .objects),
    ], EffectNode(id: "air", kind: .air, settings: ["cell": .number(0.02), "fine": .number(0.01), "size": .vector([2.5, 1.2, 2.5]), "floor": .flag(false), "cooling": .number(0.5)]), [
      EffectNode(id: "fireLook", kind: .fireLook),
    ])
  }

  /// The dust over ground that is marked as dusty: that of every scene with some that has none of its own, and of + Add ▸ Effect ▸ Dust.
  public static var dust: EffectGraph {
    line([
      EffectNode(id: "dust", kind: .dust),
      EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.4, 0, 0.2]), "gusts": .number(0.4)]),
      EffectNode(id: "turbulence", kind: .turbulence, settings: ["strength": .number(0.8), "size": .number(0.9), "swirl": .number(2)]),
      EffectNode(id: "objects", kind: .objects),
    ], EffectNode(id: "air", kind: .air, settings: ["cell": .number(0.08), "fine": .number(0.04), "size": .vector([40, 5, 40]), "fading": .number(0.15), "settling": .number(0.15)]), [
      EffectNode(id: "smokeLook", kind: .smokeLook, settings: ["color": .vector([0.72, 0.6, 0.46]), "density": .number(0.12)]),
    ])
  }

  /// The ready effect of + Add ▸ Effect ▸ Tap: that of a kitchen, or a garden hose with more flow. The water runs off over the ground.
  public static var tap: EffectGraph {
    line([
      EffectNode(id: "tap", kind: .tap),
      EffectNode(id: "objects", kind: .objects),
    ], EffectNode(id: "water", kind: .water, settings: ["cell": .number(0.01), "fine": .number(0.005), "size": .vector([0.8, 0.8, 0.8]), "walls": .flag(false)]), [
      EffectNode(id: "waterLook", kind: .waterLook),
      EffectNode(id: "spray", kind: .spray),
    ])
  }

  /// The ready effect of + Add ▸ Effect ▸ Water Tank: a box half full of still water, for things to fall into and swim.
  public static var tank: EffectGraph {
    line([
      EffectNode(id: "filled", kind: .filled),
      EffectNode(id: "objects", kind: .objects),
    ], EffectNode(id: "water", kind: .water), [
      EffectNode(id: "waterLook", kind: .waterLook),
      EffectNode(id: "spray", kind: .spray),
    ])
  }

  /// The ready effect of + Add ▸ Effect ▸ Fill With Water: a vessel that is nearly full at the start. The room and its cells go by how large the vessel is, in metres.
  public static func filled(_ vessel: UUID, size: SIMD3<Float>) -> EffectGraph {
    // Room to splash to all sides, and some 50 cells along the vessel.
    let room = simd_clamp(SIMD3<Double>(2 * size) + 0.5 * Double(size.max()), SIMD3(repeating: 0.02), SIMD3(repeating: 200))
    let cell = min(max(Double(size.max()) / 50, 0.002), 1)
    func round(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
    // Half as large in a render, or as small as such a room may have them, in tenths of a millimetre.
    let least = pow(room.x * room.y * room.z / (0.75 * Double(WaterBox.mostCells)), 1.0 / 3), fine = min(round(cell), max(0.001, (max(round(cell) / 2, least) * 10000).rounded(.up) / 10000))
    return line([
      EffectNode(id: "filled", kind: .filled, settings: ["object": .text(vessel.uuidString), "level": .number(0.9)]),
      EffectNode(id: "objects", kind: .objects),
    ], EffectNode(id: "water", kind: .water, settings: [
      "cell": .number(round(cell)), "fine": .number(fine), "size": .vector([round(room.x), round(room.y), round(room.z)]), "walls": .flag(false),
    ]), [
      EffectNode(id: "waterLook", kind: .waterLook),
      EffectNode(id: "spray", kind: .spray),
    ])
  }

  /// Sources and forces that lead into air or water, and looks of it: all of them wired up and placed.
  private static func line(_ into: [EffectNode], _ air: EffectNode, _ looks: [EffectNode]) -> EffectGraph {
    func placed(_ list: [EffectNode], _ x: Float) -> [EffectNode] {
      list.enumerated().map { i, n in EffectNode(id: n.id, kind: n.kind, settings: n.settings, position: [x, 120 * Float(i)]) }
    }
    let gives = air.kind.definition.outputs[0].name
    let nodes = placed(into, 0) + placed([air], 220) + placed(looks, 440) + placed([EffectNode(id: "output", kind: .output)], 660)
    return EffectGraph(nodes: nodes, wires: into.map { n in WiredLink(.init(n.id, "out"), .init(air.id, EffectNodeKind.isForce(n.kind) ? "forces" : "sources")) }
      + looks.flatMap { [WiredLink(.init(air.id, gives), .init($0.id, gives)), WiredLink(.init($0.id, "look"), .init("output", "looks"))] })
  }
}
