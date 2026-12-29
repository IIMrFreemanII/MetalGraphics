import Foundation
import simd

/// What a surface can have besides colour, shine, varnish and cloth, after OpenPBR: varnish with a colour, flakes, thin films, a second shine, clay, what is in its glass, and holes. Each is as
/// good as not there where it is nil. Only the path tracer on NVIDIA GPUs draws them so far: Metal leaves them out.
///
/// Most have a socket of their name, so a pattern or a picture can feed them. Guide: docs/Surfaces.md.
///
/// This file stands alone with `MaterialRecipe.swift`, because a live recipe is compiled with only a few of the files here. What needs more is in `SurfaceLayers+Scene.swift`.
public struct SurfaceLayers: Codable, Hashable, Sendable {
  /// How rough what is matt is by itself, 0...1. Clay, plaster and dust look flat for it, with bright edges.
  public var diffuseRoughness: Float?
  /// What a metal mirrors at its edge (display sRGB), white when nil. Gold and copper have a colour of their own there.
  public var edgeColor: SIMD3<Float>?
  /// How much of the shine is a second one, 0...1, and how rough that is: skin, and polish that is not quite even.
  public var haze, hazeRoughness: Float?
  /// The varnish: its colour (display sRGB), how much it bends light, 1...3, and how much darker and deeper what lies below looks for the light that it sends back down, 0...1.
  public var coatColor: SIMD3<Float>?
  public var coatIor, coatDarkening: Float?
  /// A film below the varnish, so thin that it has colours: how much of the surface has one, 0...1, how thick it is in nanometres, and how much it bends light, 1...3.
  public var film, filmThickness, filmIor: Float?
  /// Flakes of metal in paint: how much of it they cover, 0...1, how large one is in metres, how far they lean, 0...1, and their colour (display sRGB).
  public var flakes, flakeSize, flakeRoughness: Float?
  public var flakeColor: SIMD3<Float>?
  /// How far light has to go in glass or a liquid to get the base colour, in metres. With 0 it gets that at each side it goes through, however thick the glass is.
  public var transmissionDepth: Float?
  /// How far glass parts colours, 0...1: 20 divided by its Abbe number. Window glass has 0.3, heavy crystal 0.6.
  public var dispersion: Float?
  /// Whether glass is a sheet without a thickness, from 0.5 on: a window, a bulb, a bubble. It bends nothing, and nothing can be in it.
  public var thin: Float?
  /// Which of two counts where they overlap, 0...100: the higher one, and of two that are the same the one into which light comes last.
  public var rank: Float?
  /// How far light gets in glass or a liquid, on average, before it is thrown aside, in metres: a third of a millimetre in milk, a few in wax and jade, a hand in dirty water. With 0 it goes straight on.
  public var scatterDepth: Float?
  /// Which colours are thrown aside more than others (display sRGB), white for all alike. Thin milk and opal throw blue more: they look blue themselves, and light through them is orange.
  public var scatterColor: SIMD3<Float>?
  /// How much of that light still goes on about as it came, -0.95...0.95: the cosine on average. With 0 it goes to all sides alike.
  public var scatterOnwards: Float?
  /// How much of the surface is there, 0...1: a net, a leaf, a label. Below `opacityCut` nothing is, and above it everything; with 0 it can be there in part, as gauze is.
  public var opacity, opacityCut: Float?

  public init() {}

  /// One of these numbers or colours: its name, what it is where nothing says so, and what it may be.
  public struct Socket: Hashable, Sendable {
    public let name: String
    public let value: SIMD3<Float>
    public let range: ClosedRange<Float>
    public let isColor: Bool
    /// Whether a pattern or a picture can feed it. The others are the same all over a surface.
    public let takesNodes: Bool
    /// What the path tracer calls it.
    let number: Int
    /// Whether it is in the rows that `SurfaceLayers.rows` gives.
    var isInRows: Bool { number < 30 }
  }
  /// In the order in which the path tracer knows them, after those of `MaterialCompiler`.
  public static let sockets: [Socket] = {
    let whole: [(String, Float, ClosedRange<Float>)] = [
      ("transmissionDepth", 0, 0...100), ("dispersion", 0, 0...1), ("thin", 0, 0...1), ("rank", 0, 0...100), ("opacityCut", 0, 0...1), ("scatterDepth", 0, 0...100), ("scatterColor", 1, 0...1),
      ("scatterOnwards", 0, -0.95...0.95),
    ]
    let numbers: [(String, Float, ClosedRange<Float>)?] = [
      ("diffuseRoughness", 0, 0...1), nil, ("haze", 0, 0...1), ("hazeRoughness", 0.5, 0...1), nil, ("coatIor", 1.5, 1...3), ("coatDarkening", 0, 0...1), ("film", 0, 0...1),
      ("filmThickness", 500, 0...3000), ("filmIor", 1.4, 1...3), ("flakes", 0, 0...1), ("flakeSize", 0.0002, 0.000005...0.02), ("flakeRoughness", 0.3, 0...1), nil,
    ]
    let colors: [Int: (String, SIMD3<Float>)] = [1: ("edgeColor", .one), 4: ("coatColor", .one), 13: ("flakeColor", [0.9, 0.9, 0.92])]
    return numbers.enumerated().map { i, number in
      number.map { Socket(name: $0.0, value: SIMD3(repeating: $0.1), range: $0.2, isColor: false, takesNodes: true, number: 16 + i) }
        ?? Socket(name: colors[i]!.0, value: colors[i]!.1, range: 0...1, isColor: true, takesNodes: true, number: 16 + i)
    } + [Socket(name: "opacity", value: .one, range: 0...1, isColor: false, takesNodes: true, number: 30)]
      + whole.enumerated().map { Socket(name: $1.0, value: SIMD3(repeating: $1.1), range: $1.2, isColor: $1.0 == "scatterColor", takesNodes: false, number: 31 + $0) }
  }()
  static let named = Dictionary(uniqueKeysWithValues: sockets.map { ($0.name, $0) })
  public static func socket(_ name: String) -> Socket? { named[name] }

  /// One of them by the name of its socket: a number three times over, or a colour. Nil when nothing is set.
  public subscript(name: String) -> SIMD3<Float>? {
    get {
      func same(_ v: Float?) -> SIMD3<Float>? { v.map { SIMD3(repeating: $0) } }
      return switch name {
      case "diffuseRoughness": same(diffuseRoughness)
      case "edgeColor": edgeColor
      case "haze": same(haze)
      case "hazeRoughness": same(hazeRoughness)
      case "coatColor": coatColor
      case "coatIor": same(coatIor)
      case "coatDarkening": same(coatDarkening)
      case "film": same(film)
      case "filmThickness": same(filmThickness)
      case "filmIor": same(filmIor)
      case "flakes": same(flakes)
      case "flakeSize": same(flakeSize)
      case "flakeRoughness": same(flakeRoughness)
      case "flakeColor": flakeColor
      case "transmissionDepth": same(transmissionDepth)
      case "dispersion": same(dispersion)
      case "thin": same(thin)
      case "rank": same(rank)
      case "opacity": same(opacity)
      case "opacityCut": same(opacityCut)
      case "scatterDepth": same(scatterDepth)
      case "scatterColor": scatterColor
      case "scatterOnwards": same(scatterOnwards)
      default: nil
      }
    }
    set {
      switch name {
      case "diffuseRoughness": diffuseRoughness = newValue?.x
      case "edgeColor": edgeColor = newValue
      case "haze": haze = newValue?.x
      case "hazeRoughness": hazeRoughness = newValue?.x
      case "coatColor": coatColor = newValue
      case "coatIor": coatIor = newValue?.x
      case "coatDarkening": coatDarkening = newValue?.x
      case "film": film = newValue?.x
      case "filmThickness": filmThickness = newValue?.x
      case "filmIor": filmIor = newValue?.x
      case "flakes": flakes = newValue?.x
      case "flakeSize": flakeSize = newValue?.x
      case "flakeRoughness": flakeRoughness = newValue?.x
      case "flakeColor": flakeColor = newValue
      case "transmissionDepth": transmissionDepth = newValue?.x
      case "dispersion": dispersion = newValue?.x
      case "thin": thin = newValue?.x
      case "rank": rank = newValue?.x
      case "opacity": opacity = newValue?.x
      case "opacityCut": opacityCut = newValue?.x
      case "scatterDepth": scatterDepth = newValue?.x
      case "scatterColor": scatterColor = newValue
      case "scatterOnwards": scatterOnwards = newValue?.x
      default: break
      }
    }
  }
  /// The same, or what it is where nothing says so.
  public func value(of name: String) -> SIMD3<Float> { self[name] ?? Self.named[name]?.value ?? .zero }
  public var isThin: Bool { value(of: "thin").x >= 0.5 }
}

extension MaterialGraph.Node.Kind {
  /// The surface's sockets that `SurfaceLayers` adds.
  public static let layerSockets = SurfaceLayers.sockets.filter(\.takesNodes).map(\.name)
}
