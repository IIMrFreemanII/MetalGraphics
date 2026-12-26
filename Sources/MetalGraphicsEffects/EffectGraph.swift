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
}
