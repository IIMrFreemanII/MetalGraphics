import Foundation
import MetalGraphicsNodes
import simd

/// What the graph of an effect of rain comes to: the plain settings of the rain and of the water that it leaves. `EffectRecipe` is the same for air.
public struct RainRecipe: Equatable, Sendable {
  public var rain: RainFall
  /// How plainly the drops show, 1 as they do.
  public var strength: Float
  /// Seconds that a camera would look at each drop.
  public var streak: Float
  /// How many times faster than in truth water gathers and runs together.
  public var pace: Float
  /// Minutes that it has rained when the timeline starts.
  public var before: Float
  /// Millimetres: how deep the ground's hollows are, and how much goes into it in an hour.
  public var uneven, soaks: Float
  /// Metres across of the ground on which puddles are worked out, and of its cells.
  public var size, cell: Float
  /// The water on all that is out in it.
  public var film: RainFilm { RainFilm(rate: rain.rate, pace: pace, before: before) }
}

extension EffectGraph {
  /// The ready effect of rain: a shower with some wind.
  public static var rain: EffectGraph {
    EffectGraph(nodes: [
      EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.8, 0, 0.3])]),
      EffectNode(id: "rain", kind: .rain, position: [220, 0]),
      EffectNode(id: "output", kind: .output, position: [440, 0]),
    ], wires: [
      WiredLink(.init("wind", "out"), .init("rain", "forces")),
      WiredLink(.init("rain", "look"), .init("output", "looks")),
    ])
  }

  /// What an effect of rain comes to. Only what is wired up counts, as in `recipe()`.
  public func rainfall() throws -> RainRecipe {
    try validate()
    guard let rain = nodes.first(where: { $0.kind == .rain }) else { throw EffectError("This effect has no rain.") }
    guard rainShows else { throw EffectError("Nothing leads to \"Output\".") }
    var wind = SIMD3<Float>.zero
    for force in leading(to: rain, "forces") {
      switch force.kind {
      case .wind: wind += force.vector("wind")
      case .turbulence: throw EffectError("Turbulence moves only air.")
      default: break
      }
    }
    let size = rain.number("size")
    // At most 512 cells a side.
    return RainRecipe(
      rain: RainFall(rate: rain.number("rate"), wind: wind), strength: rain.number("strength"), streak: rain.number("streak"), pace: rain.number("pace"), before: rain.number("before"),
      uneven: rain.number("uneven"), soaks: rain.number("soaks"), size: size, cell: max(rain.number("cell"), size / 512))
  }
}
