import Foundation
import simd

/// A material as a graph of nodes. Recipes and the node panel write the same one. Positions and
/// distances are metres on the part, so a pattern keeps its size and moves with it.
public struct MaterialGraph: Codable, Sendable, Hashable {
  public struct Stop: Codable, Hashable, Sendable {
    public var position: Float
    public var color: SIMD3<Float>
    public init(_ position: Float, _ color: SIMD3<Float>) {
      self.position = position
      self.color = color
    }
  }
  public struct Node: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
      case color, value, multiply, mix, principled, output, emission, glass
      /// Constants and places: a constant vector, and where on the part a point lies.
      case vector, position
      /// Patterns, each 0...1.
      case noise, cells, scratches, brushed
      /// Patterns laid onto the surface, each 0...1: ribs or grooves, diamond knurling, woven threads.
      case bands, knurl, weave
      /// Wear, each 0...1: how closed in a point is, how near an edge, how far it faces an axis.
      case corners, edges, facing
      case add, subtract, power, minimum, maximum, range, ramp
    }
    public var id: String
    public var kind: Kind
    public var inputs: [String: String]
    /// A colour or number; the axis of `brushed`, `facing` and of what is laid onto a surface.
    public var value: SIMD3<Float>
    /// A pattern's numbers by name (`Kind.settings` lists them). What is left out has its default.
    public var settings: [String: Float]?
    /// The colours of a `ramp`, in order of position.
    public var stops: [Stop]?
    /// A name for a colour or value that is one of the material's own controls.
    public var label: String?
    public init(
      _ id: String, _ kind: Kind, value: SIMD3<Float> = .zero, inputs: [String: String] = [:],
      settings: [String: Float]? = nil, stops: [Stop]? = nil, label: String? = nil
    ) {
      self.id = id
      self.kind = kind
      self.value = value
      self.inputs = inputs
      self.settings = settings
      self.stops = stops
      self.label = label
    }
  }
  public var nodes: [Node]
  public init(nodes: [Node]) { self.nodes = nodes }
}

/// One number of a pattern node: its default and the range it accepts.
public struct NodeSetting: Hashable, Sendable {
  public let name: String
  public let value: Float
  public let range: ClosedRange<Float>
  init(_ name: String, _ value: Float, _ range: ClosedRange<Float>) {
    self.name = name
    self.value = value
    self.range = range
  }
}

/// How a flat pattern is laid onto a surface: the `lay` of its node.
public enum PatternLay: Int, CaseIterable, Sendable {
  /// From the side that each place faces most, blended where two meet.
  case sides
  /// Straight down along the axis.
  case flat
  /// Wrapped around the axis, `around` times.
  case around
  /// Around the axis on a face that looks along it, as the letters of a tyre.
  case disc
}

extension MaterialGraph.Node.Kind {
  /// The numbers this kind of node has, in the order an editor shows them.
  public var settings: [NodeSetting] {
    switch self {
    case .noise: [.init("scale", 20, 0.01...5000), .init("detail", 3, 1...6), .init("roughness", 0.5, 0...1)]
    // Style 0 is the distance to a cell's centre, 1 the distance to its border, 2 a number per cell.
    case .cells: [.init("scale", 20, 0.01...5000), .init("randomness", 1, 0...1), .init("style", 0, 0...2)]
    case .scratches: [.init("scale", 12, 0.01...1000), .init("density", 0.4, 0...1), .init("width", 0.0003, 0.00001...0.05)]
    // Lines run along the axis, or around it when turned is 1.
    case .brushed: [.init("scale", 1500, 1...20000), .init("turned", 0, 0...1)]
    // How many to a metre, how they lie (`PatternLay`) and, around the axis, how many fit the whole way.
    // At angle 0 bands run along the axis, at 90 they are rings. Fill is how wide a band is of its place.
    case .bands: Self.lay(200) + [.init("angle", 0, -90...90), .init("fill", 0.5, 0.02...0.98), .init("softness", 0.3, 0...1)]
    case .knurl: Self.lay(700) + [.init("sharpness", 0.8, 0...1)]
    // Style 0 is a plain weave, 1 a twill, 2 denim. It shows the threads' height, or which of the two
    // is on top when threads is 1.
    case .weave: Self.lay(1200) + [.init("style", 0, 0...2), .init("threads", 0, 0...1)]
    case .corners, .edges: [.init("distance", 0.01, 0.0001...10)]
    case .range: [.init("from", 0, -100...100), .init("to", 1, -100...100)]
    default: []
    }
  }
  private static func lay(_ scale: Float) -> [NodeSetting] {
    [.init("scale", scale, 0.01...20000), .init("lay", 0, 0...Float(PatternLay.allCases.count - 1)), .init("around", 24, 1...20000)]
  }

  /// The links this kind of node must have, then those it may have.
  public var sockets: (needed: [String], optional: [String]) {
    switch self {
    case .color, .value, .vector, .position, .corners, .edges, .facing: ([], [])
    case .multiply, .add, .subtract, .minimum, .maximum: (["a", "b"], [])
    case .mix: (["a", "b", "factor"], [])
    case .power: (["value", "exponent"], [])
    case .range, .ramp: (["value"], [])
    case .noise, .cells, .scratches, .brushed, .bands, .knurl, .weave: ([], ["position"])
    case .output: (["surface"], [])
    case .principled, .glass, .emission: ([], Self.surfaceSockets)
    }
  }
  public static let surfaceSockets = [
    "baseColor", "roughness", "metallic", "coat", "coatRoughness", "anisotropy", "transmission",
    "transmissionRoughness", "ior", "emission", "strength", "height",
  ]
}

/// Real relief: a material's `height` moves the surface instead of only tilting the light on it.
public struct MaterialRelief: Codable, Hashable, Sendable {
  /// From the lowest point to the highest, in metres. The height is stretched to fill it.
  public var depth: Float
  /// Where the part's own surface lies in that depth: 0 at the highest point, so that relief only
  /// goes inwards, 1 at the lowest.
  public var level: Float
  /// How large a triangle is in the viewport, in metres. A still chooses its own by the distance.
  public var detail: Float

  public init(depth: Float = 0.0005, level: Float = 0, detail: Float = 0.0005) {
    self.depth = depth
    self.level = level
    self.detail = detail
  }

  public static let depths: ClosedRange<Float> = 0.000001...0.02
  public static let details: ClosedRange<Float> = 0.00005...0.05
  var isValid: Bool { Self.depths.contains(depth) && (0...1).contains(level) && Self.details.contains(detail) }
}

/// How a surface looks, without the scene around it: what a recipe gives to its parts and a preset
/// makes. Colours are display sRGB.
public struct SurfaceFinish: Codable, Hashable, Sendable {
  public var color: SIMD3<Float>
  public var roughness, metallic: Float
  /// A layer of clear lacquer over the surface, 0...1, and its own roughness.
  public var coat, coatRoughness: Float?
  /// How much a highlight stretches across the grain, 0...1. The grain runs along an axis of the
  /// part, or around it when `turned`.
  public var anisotropy: Float?
  public var grain: SIMD3<Float>?
  public var turned: Bool?
  /// Glass: the light it lets through, how far that light spreads, and the index of refraction.
  public var transmission, transmissionRoughness, ior: Float?
  public var emission: SIMD3<Float>?
  public var strength: Float?
  public var graph: MaterialGraph?
  /// Makes the graph's height real relief.
  public var relief: MaterialRelief?
  public init(color: SIMD3<Float> = [0.72, 0.75, 0.78], roughness: Float = 0.5, metallic: Float = 0) {
    self.color = color
    self.roughness = roughness
    self.metallic = metallic
  }
}

/// A material of an assembly that any of its parts can use by name.
public struct PartMaterial: Codable, Equatable, Sendable {
  public let id: String
  public let finish: SurfaceFinish
  public init(_ id: String, _ finish: SurfaceFinish) {
    self.id = id
    self.finish = finish
  }
  public init(
    _ id: String, _ preset: SurfacePreset, color: SIMD3<Float>? = nil, wear: Float = 0.2,
    dust: Float = 0.1, amount: Float? = nil, grain: SIMD3<Float> = [1, 0, 0], turned: Bool = false
  ) {
    self.init(id, preset.finish(color: color, wear: wear, dust: dust, amount: amount, grain: grain, turned: turned))
  }
}

/// Ready materials. Each has a colour, one amount of its own, wear and dust; all four stay controls
/// of the finished graph. Those with real relief take its depth from `SceneMaterial.relief`.
public enum SurfacePreset: String, Codable, CaseIterable, Sendable {
  case clearCoat, brushed, cast, chrome, blued, rubber, leather, frosted
  /// With real relief.
  case grainedLeather, ribbedRubber, sandCast, knurled

  public var title: String {
    switch self {
    case .clearCoat: "Clear-Coat Paint"
    case .brushed: "Brushed Metal"
    case .cast: "Cast Aluminium"
    case .chrome: "Chrome"
    case .blued: "Blued Steel"
    case .rubber: "Rubber"
    case .leather: "Leather"
    case .frosted: "Frosted Glass"
    case .grainedLeather: "Grained Leather"
    case .ribbedRubber: "Ribbed Rubber"
    case .sandCast: "Sand-Cast Aluminium"
    case .knurled: "Knurled Steel"
    }
  }
  /// What the preset's own slider is called, and where it starts.
  public var control: (name: String, value: Float) {
    switch self {
    case .clearCoat: ("Flakes", 0.25)
    case .brushed: ("Brushing", 0.6)
    case .cast: ("Grain", 0.5)
    case .chrome: ("Haze", 0.1)
    case .blued: ("Heat", 0.5)
    case .rubber: ("Texture", 0.5)
    case .leather: ("Texture", 0.5)
    case .frosted: ("Frost", 0.5)
    case .grainedLeather: ("Creases", 0.5)
    case .ribbedRubber: ("Texture", 0.4)
    case .sandCast: ("Pits", 0.4)
    case .knurled: ("Flats", 0.25)
    }
  }
  public var color: SIMD3<Float> {
    switch self {
    case .clearCoat: [0.05, 0.16, 0.12]
    case .brushed: [0.78, 0.78, 0.8]
    case .cast: [0.66, 0.67, 0.69]
    case .chrome: [0.9, 0.91, 0.93]
    case .blued: [0.62, 0.6, 0.58]
    case .rubber: [0.1, 0.1, 0.105]
    case .leather: [0.32, 0.17, 0.09]
    case .frosted: [0.93, 0.97, 0.98]
    case .grainedLeather: [0.36, 0.19, 0.1]
    case .ribbedRubber: [0.1, 0.1, 0.105]
    case .sandCast: [0.62, 0.63, 0.65]
    case .knurled: [0.6, 0.6, 0.61]
    }
  }

  public func finish(
    color: SIMD3<Float>? = nil, wear: Float = 0.2, dust: Float = 0.1, amount: Float? = nil,
    grain: SIMD3<Float> = [1, 0, 0], turned: Bool = false
  ) -> SurfaceFinish {
    let tint = color ?? self.color
    var g = SurfaceWriter()
    let paint = g.control("Color", tint)
    let own = g.control(control.name, amount ?? control.value)
    let worn = g.control("Wear", wear)
    let dusty = g.control("Dust", dust)
    var out = SurfaceFinish(color: tint)
    var look = [String: String]()
    // What an edge shows once its surface has rubbed off: bare metal, or only a paler self.
    var bare: (color: SIMD3<Float>, roughness: Float, metallic: Float)?
    switch self {
    case .clearCoat:
      // Metallic flakes under the lacquer: each cell a little lighter or darker, and tilted.
      let flake = g.cells(scale: 2600, style: 2)
      let sparkle = g.times(g.minus(flake, g.number(0.45)), own)
      look["baseColor"] = g.clamped(g.plus(paint, g.times(sparkle, g.number(0.28))))
      look["metallic"] = g.times(own, g.number(0.5))
      look["roughness"] = g.number(0.42)
      look["coat"] = g.number(1)
      look["coatRoughness"] = g.plus(g.number(0.03), g.times(g.scratches(scale: 14, density: 0.35), g.times(worn, g.number(0.45))))
      bare = ([0.62, 0.62, 0.63], 0.4, 1)
    case .brushed:
      let lines = g.brushed(scale: 1800, axis: grain, turned: turned)
      let broad = g.noise(scale: 9, detail: 3)
      look["baseColor"] = g.clamped(g.times(paint, g.plus(g.number(0.86), g.times(lines, g.number(0.22)))))
      look["metallic"] = g.number(1)
      look["roughness"] = g.clamped(g.sum(g.number(0.2), g.times(own, g.number(0.16)), g.times(lines, g.number(0.1)), g.times(broad, g.times(worn, g.number(0.22)))))
      look["anisotropy"] = own
      look["height"] = g.times(g.times(lines, own), g.number(0.000004))
      out.anisotropy = amount ?? control.value
      out.grain = grain
      out.turned = turned
    case .cast:
      let grit = g.noise(scale: 900, detail: 3, roughness: 0.6)
      let broad = g.noise(scale: 26, detail: 3)
      look["baseColor"] = g.clamped(g.times(paint, g.sum(g.number(0.78), g.times(grit, g.number(0.2)), g.times(broad, g.number(0.22)))))
      look["metallic"] = g.number(0.92)
      look["roughness"] = g.clamped(g.sum(g.number(0.4), g.times(grit, g.number(0.18)), g.times(own, g.number(0.14))))
      look["height"] = g.times(g.times(grit, own), g.number(0.00022))
      bare = (simd_min(tint * 1.18, .one), 0.3, 1)
    case .chrome:
      let marks = g.scratches(scale: 18, density: 0.3)
      let broad = g.noise(scale: 14, detail: 4)
      look["baseColor"] = paint
      look["metallic"] = g.number(1)
      look["roughness"] = g.clamped(g.sum(g.number(0.035), g.times(own, g.times(broad, g.number(0.3))), g.times(marks, g.times(worn, g.number(0.4)))))
    case .blued:
      // Heat colours, straw to blue, spread unevenly.
      let heat = g.clamped(g.plus(g.times(g.minus(g.noise(scale: 11, detail: 4), g.number(0.5)), g.number(0.55)), own))
      let hue = g.ramp(heat, [
        .init(0, tint), .init(0.3, [0.68, 0.56, 0.36]), .init(0.5, [0.5, 0.3, 0.32]),
        .init(0.7, [0.24, 0.25, 0.46]), .init(1, [0.32, 0.42, 0.52]),
      ])
      look["baseColor"] = g.mixed(paint, hue, g.number(0.8))
      look["metallic"] = g.number(1)
      look["roughness"] = g.clamped(g.sum(g.number(0.2), g.times(g.noise(scale: 60, detail: 3), g.number(0.14)), g.times(worn, g.number(0.1))))
      out.anisotropy = 0.35
      out.grain = grain
      out.turned = turned
    case .rubber:
      let grit = g.noise(scale: 700, detail: 2)
      let broad = g.noise(scale: 24, detail: 3)
      look["baseColor"] = g.clamped(g.times(paint, g.sum(g.number(0.8), g.times(broad, g.number(0.4)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.sum(g.number(0.62), g.times(broad, g.number(0.2)), g.times(worn, g.number(0.1))))
      look["height"] = g.times(g.times(grit, own), g.number(0.0001))
    case .leather:
      let pores = g.cells(scale: 420, style: 1)
      let folds = g.noise(scale: 38, detail: 4, roughness: 0.6)
      let crease = g.shaped(pores, from: 0, to: 0.34)
      look["baseColor"] = g.clamped(g.times(paint, g.sum(g.number(0.62), g.times(crease, g.number(0.3)), g.times(folds, g.number(0.3)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.sum(g.number(0.7), g.times(crease, g.number(-0.22)), g.times(folds, g.number(0.12)), g.times(worn, g.number(-0.12))))
      look["height"] = g.times(g.plus(g.times(crease, g.number(0.0003)), g.times(folds, g.number(0.0006))), own)
      bare = (simd_min(tint * 1.5 + 0.06, .one), 0.42, 0)
    case .frosted:
      let marks = g.noise(scale: 30, detail: 3)
      look["baseColor"] = paint
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.plus(g.number(0.05), g.times(own, g.number(0.45))))
      look["transmission"] = g.number(1)
      look["transmissionRoughness"] = g.clamped(g.times(own, g.plus(g.number(0.65), g.times(marks, g.number(0.4)))))
      out.transmission = 1
      out.transmissionRoughness = (amount ?? control.value) * 0.85
      out.ior = 1.5
    case .grainedLeather:
      // Pebbles with rounded tops, folds under them, and creases that cut through both.
      let pebble = g.shaped(g.cells(scale: 520, style: 1), from: 0, to: 0.32)
      let folds = g.noise(scale: 42, detail: 3, roughness: 0.55)
      let line = g.minus(g.noise(scale: 34, detail: 4, roughness: 0.62), g.number(0.5))
      let crease = g.shaped(g.most(line, g.times(line, g.number(-1))), from: 0, to: 0.05)
      let cut = g.mixed(g.number(1), crease, own)
      let grain = g.times(g.plus(g.times(pebble, g.number(0.5)), g.times(folds, g.number(0.5))), cut)
      look["baseColor"] = g.clamped(g.times(paint, g.sum(g.number(0.5), g.times(pebble, g.number(0.3)), g.times(cut, g.number(0.28)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.sum(g.number(0.72), g.times(pebble, g.number(-0.24)), g.times(worn, g.number(-0.12))))
      look["height"] = g.times(grain, g.number(0.0009))
      out.relief = MaterialRelief(depth: 0.0009, detail: 0.0004)
      bare = (simd_min(tint * 1.5 + 0.06, .one), 0.42, 0)
    case .ribbedRubber:
      let ribs = g.bands(scale: 220, angle: 90, fill: 0.55, softness: 0.35, axis: grain)
      let grit = g.times(g.noise(scale: 900, detail: 2), g.times(own, g.number(0.15)))
      look["baseColor"] = g.clamped(g.times(paint, g.plus(g.number(0.8), g.times(ribs, g.number(0.3)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.sum(g.number(0.78), g.times(ribs, g.number(-0.14)), g.times(worn, g.number(-0.1))))
      look["height"] = g.times(g.plus(ribs, grit), g.number(0.001))
      out.relief = MaterialRelief(depth: 0.0011, detail: 0.0004)
    case .sandCast:
      // The skin that sand leaves on metal, with a pit here and there.
      let grit = g.noise(scale: 620, detail: 3, roughness: 0.6)
      let broad = g.noise(scale: 26, detail: 3)
      let pit = g.shaped(g.cells(scale: 150, style: 0), from: 0.05, to: 0.3)
      let whole = g.mixed(g.number(1), pit, own)
      look["baseColor"] = g.clamped(g.times(paint, g.times(g.sum(g.number(0.74), g.times(grit, g.number(0.26)), g.times(broad, g.number(0.2))), g.plus(g.number(0.55), g.times(whole, g.number(0.45))))))
      look["metallic"] = g.number(0.92)
      look["roughness"] = g.clamped(g.plus(g.number(0.42), g.times(grit, g.number(0.22))))
      look["height"] = g.times(g.times(g.plus(g.times(grit, g.number(0.6)), g.times(broad, g.number(0.4))), whole), g.number(0.0006))
      out.relief = MaterialRelief(depth: 0.0006, detail: 0.0004)
      bare = (simd_min(tint * 1.18, .one), 0.3, 1)
    case .knurled:
      let diamonds = g.knurl(scale: 620, sharpness: 0.9, axis: grain)
      let top = g.minus(g.number(1), g.times(own, g.number(0.8)))
      let flat = g.least(diamonds, top)
      look["baseColor"] = g.clamped(g.times(paint, g.plus(g.number(0.45), g.times(flat, g.number(0.65)))))
      look["metallic"] = g.number(1)
      look["roughness"] = g.clamped(g.sum(g.number(0.42), g.times(flat, g.number(-0.16)), g.times(g.noise(scale: 40, detail: 3), g.number(0.08))))
      look["height"] = g.times(flat, g.number(0.0007))
      out.relief = MaterialRelief(depth: 0.0007, detail: 0.00035)
    }
    g.age(&look, worn: worn, dusty: dusty, bare: bare)
    out.graph = g.graph(look)
    return out
  }
}

/// Writes a material graph in Swift. Each call adds a node and gives its name, for the next call to
/// use; `finish` ends it. A number that occurs twice is one node.
public struct SurfaceWriter {
  private var nodes = [MaterialGraph.Node]()
  private var numbers = [Float: String]()
  public init() {}

  private mutating func put(
    _ kind: MaterialGraph.Node.Kind, _ value: SIMD3<Float> = .zero, _ inputs: [String: String] = [:],
    _ settings: [String: Float]? = nil, _ stops: [MaterialGraph.Stop]? = nil, _ label: String? = nil
  ) -> String {
    let id = label?.lowercased() ?? kind.rawValue + String(nodes.count)
    nodes.append(.init(id, kind, value: value, inputs: inputs, settings: settings, stops: stops, label: label))
    return id
  }
  /// A number or colour the finished material shows under this name, to be changed later.
  public mutating func control(_ name: String, _ v: Float) -> String { put(.value, SIMD3(repeating: v), [:], nil, nil, name) }
  public mutating func control(_ name: String, _ v: SIMD3<Float>) -> String { put(.color, v, [:], nil, nil, name) }
  public mutating func number(_ v: Float) -> String {
    if let old = numbers[v] { return old }
    let id = put(.value, SIMD3(repeating: v))
    numbers[v] = id
    return id
  }
  public mutating func color(_ v: SIMD3<Float>) -> String { put(.color, v) }
  public mutating func plus(_ a: String, _ b: String) -> String { put(.add, .zero, ["a": a, "b": b]) }
  public mutating func minus(_ a: String, _ b: String) -> String { put(.subtract, .zero, ["a": a, "b": b]) }
  public mutating func times(_ a: String, _ b: String) -> String { put(.multiply, .zero, ["a": a, "b": b]) }
  public mutating func sum(_ first: String, _ rest: String...) -> String {
    var total = first
    for v in rest { total = plus(total, v) }
    return total
  }
  public mutating func clamped(_ a: String) -> String {
    let low = number(0), high = number(1)
    let raised = put(.maximum, .zero, ["a": a, "b": low])
    return put(.minimum, .zero, ["a": raised, "b": high])
  }
  public mutating func mixed(_ a: String, _ b: String, _ f: String) -> String {
    put(.mix, .zero, ["a": a, "b": b, "factor": f])
  }
  /// 0 below `from`, 1 above `to`, smooth between.
  public mutating func shaped(_ v: String, from: Float, to: Float) -> String {
    put(.range, .zero, ["value": v], ["from": from, "to": to])
  }
  public mutating func ramp(_ v: String, _ stops: [MaterialGraph.Stop]) -> String {
    put(.ramp, .zero, ["value": v], nil, stops)
  }
  public mutating func noise(scale: Float, detail: Float, roughness: Float = 0.5) -> String {
    put(.noise, .zero, [:], ["scale": scale, "detail": detail, "roughness": roughness])
  }
  public mutating func cells(scale: Float, style: Float) -> String {
    put(.cells, .zero, [:], ["scale": scale, "style": style])
  }
  public mutating func scratches(scale: Float, density: Float) -> String {
    put(.scratches, .zero, [:], ["scale": scale, "density": density])
  }
  public mutating func brushed(scale: Float, axis: SIMD3<Float>, turned: Bool) -> String {
    put(.brushed, axis, [:], ["scale": scale, "turned": turned ? 1 : 0])
  }

  /// Where a point lies on its part, in metres, and a place or direction to add to it or stretch it by.
  public mutating func position() -> String { put(.position) }
  public mutating func vector(_ v: SIMD3<Float>) -> String { put(.vector, v) }
  public mutating func least(_ a: String, _ b: String) -> String { put(.minimum, .zero, ["a": a, "b": b]) }
  public mutating func most(_ a: String, _ b: String) -> String { put(.maximum, .zero, ["a": a, "b": b]) }

  private mutating func laid(
    _ kind: MaterialGraph.Node.Kind, _ lay: PatternLay, _ axis: SIMD3<Float>, _ around: Float, _ scale: Float, _ at: String?,
    _ own: [String: Float]
  ) -> String {
    let settings = own.merging(["scale": scale, "lay": Float(lay.rawValue), "around": around]) { a, _ in a }
    return put(kind, axis, at.map { ["position": $0] } ?? [:], settings)
  }
  /// Ribs, or grooves between them, `scale` to a metre. At angle 0 they run along the axis and
  /// `around` of them go around it; at 90 they are rings.
  public mutating func bands(
    scale: Float, angle: Float = 0, fill: Float = 0.5, softness: Float = 0.3, lay: PatternLay = .sides,
    axis: SIMD3<Float> = [0, 1, 0], around: Float = 24, at: String? = nil
  ) -> String { laid(.bands, lay, axis, around, scale, at, ["angle": angle, "fill": fill, "softness": softness]) }
  /// Diamonds, `scale` to a metre along the axis and `around` of them around it.
  public mutating func knurl(
    scale: Float, sharpness: Float = 0.8, lay: PatternLay = .sides, axis: SIMD3<Float> = [0, 1, 0], around: Float = 24, at: String? = nil
  ) -> String { laid(.knurl, lay, axis, around, scale, at, ["sharpness": sharpness]) }
  /// Woven threads, `scale` to a metre: their height or, for two colours, which of them is on top.
  /// Style 0 is a plain weave, 1 a twill, 2 denim.
  public mutating func weave(
    scale: Float, style: Float = 0, threads: Bool = false, lay: PatternLay = .sides, axis: SIMD3<Float> = [0, 1, 0], around: Float = 24,
    at: String? = nil
  ) -> String { laid(.weave, lay, axis, around, scale, at, ["style": style, "threads": threads ? 1 : 0]) }

  /// How closed in a point is by what lies within so many metres, its own part or another.
  public mutating func corners(within distance: Float) -> String { put(.corners, .zero, [:], ["distance": distance]) }
  /// How near a point is to an edge of its part.
  public mutating func edges(within distance: Float) -> String { put(.edges, .zero, [:], ["distance": distance]) }
  /// How far the surface faces a way of the world: up, for what settles on it.
  public mutating func facing(_ axis: SIMD3<Float>) -> String { put(.facing, axis) }

  /// Rubbed edges, then dirt where the surface is closed in, then dust on what faces up.
  public mutating func age(
    _ look: inout [String: String], worn: String, dusty: String,
    bare: (color: SIMD3<Float>, roughness: Float, metallic: Float)?
  ) {
    let uneven = noise(scale: 55, detail: 4, roughness: 0.6)
    let ragged = times(minus(uneven, number(0.5)), number(0.9))
    func cover(_ g: inout Self, _ mask: String, _ color: String, _ roughness: Float, _ metallic: Float, strips: Bool) {
      look["baseColor"] = g.mixed(look["baseColor"]!, color, mask)
      look["roughness"] = g.mixed(look["roughness"]!, g.number(roughness), mask)
      look["metallic"] = g.mixed(look["metallic"]!, g.number(metallic), mask)
      for key in ["coat", "transmission"] where strips && look[key] != nil {
        look[key] = g.mixed(look[key]!, g.number(0), mask)
      }
    }
    if let bare {
      let edge = edges(within: 0.0025)
      let reach = plus(plus(edge, ragged), times(worn, number(0.7)))
      let mask = times(shaped(reach, from: 0.95, to: 1.15), clamped(times(worn, number(3))))
      cover(&self, mask, color(bare.color), bare.roughness, bare.metallic, strips: true)
    }
    let closed = corners(within: 0.03)
    let dirt = times(shaped(plus(closed, times(ragged, number(0.5))), from: 0.35, to: 0.95), clamped(times(worn, number(1.6))))
    cover(&self, dirt, color([0.17, 0.145, 0.12]), 0.88, 0, strips: true)
    let up = facing([0, 1, 0])
    let settled = times(shaped(plus(up, times(ragged, number(0.35))), from: 0.45, to: 1), times(dusty, number(0.55)))
    cover(&self, settled, color([0.6, 0.56, 0.5]), 0.92, 0, strips: true)
  }

  /// Ends the graph. `look` names the node of each of `Kind.surfaceSockets` that has one.
  public mutating func graph(_ look: [String: String]) -> MaterialGraph {
    var all = nodes
    all.append(.init("surface", .principled, inputs: look))
    all.append(.init("output", .output, inputs: ["surface": "surface"]))
    // Drop what no longer leads anywhere: every node of a graph has to be used.
    var live: Set<String> = ["output"]
    for n in all.reversed() where live.contains(n.id) { live.formUnion(n.inputs.values) }
    return MaterialGraph(nodes: all.filter { live.contains($0.id) })
  }
}
