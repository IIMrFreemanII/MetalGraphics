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
      /// A picture laid onto the surface: a colour, a number, a height 0...1 or, for `normal`, a tilt.
      case image
      case add, subtract, power, minimum, maximum, range, ramp
      /// How far one thing goes along another: a channel of a picture, or one axis of a position.
      case dot
      /// A number that the controls of an assembly set (`RigOperator.look`), under its label or else its id. Its own value
      /// is what it has where nothing sets it.
      case driven
      /// A number 0...1 that is another one for each copy, object or part. Another `seed` gives another number. Only the path tracer on NVIDIA GPUs draws it; elsewhere it is 0.5.
      case varied
      /// The colour that the points of the mesh have (`SceneMesh.colors`, white where they have none), as light times that of the node's `value`, which is white in a new one. Only the path tracer on
      /// NVIDIA GPUs draws it; elsewhere it is the `value` alone.
      case painted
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
    /// The picture of an `image`. Without one the node is an even grey.
    public var image: SceneImage?
    /// A name for a colour or value that is one of the material's own controls.
    public var label: String?
    public init(
      _ id: String, _ kind: Kind, value: SIMD3<Float> = .zero, inputs: [String: String] = [:],
      settings: [String: Float]? = nil, stops: [Stop]? = nil, label: String? = nil, image: SceneImage? = nil
    ) {
      self.id = id
      self.kind = kind
      self.value = value
      self.inputs = inputs
      self.settings = settings
      self.stops = stops
      self.label = label
      self.image = image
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
  /// By the texture coordinates of the mesh. Only for an `image`.
  case mapped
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
    // How wide the picture is, in metres, and how it lies (`PatternLay`). `around` is how many fit the
    // whole way around the axis or, by texture coordinates, across the mesh's square. Once shows it a
    // single time and nothing beside it; start is where its lower edge lies along the axis or, on a
    // disc, away from it. Patches takes each bit of a large surface from another place of the picture,
    // turned another way, so that nothing repeats: for gravel, concrete, grass, what has no direction.
    // Second takes the mesh's other texture coordinates (`SceneMesh.uv2`), when it lies by those.
    case .image:
      [.init("size", 0.5, 0.0005...100), .init("lay", 0, 0...Float(PatternLay.mapped.rawValue)), .init("around", 1, 1...1000),
       .init("angle", 0, -180...180), .init("once", 0, 0...1), .init("start", 0, -100...100), .init("patches", 0, 0...1), .init("second", 0, 0...1)]
    // What a range maps to 0 and 1, and the limits of what is driven: they say how deep its relief can get.
    case .range, .driven: [.init("from", 0, -100...100), .init("to", 1, -100...100)]
    case .varied: [.init("seed", 0, 0...9999)]
    default: []
    }
  }
  private static func lay(_ scale: Float) -> [NodeSetting] {
    [.init("scale", scale, 0.01...20000), .init("lay", 0, 0...Float(PatternLay.disc.rawValue)), .init("around", 24, 1...20000)]
  }

  /// The links this kind of node must have, then those it may have.
  public var sockets: (needed: [String], optional: [String]) {
    switch self {
    case .color, .value, .vector, .position, .corners, .edges, .facing, .driven, .varied, .painted: ([], [])
    case .multiply, .add, .subtract, .minimum, .maximum, .dot: (["a", "b"], [])
    case .mix: (["a", "b", "factor"], [])
    case .power: (["value", "exponent"], [])
    case .range, .ramp: (["value"], [])
    case .noise, .cells, .scratches, .brushed, .bands, .knurl, .weave, .image: ([], ["position"])
    case .output: (["surface"], [])
    case .principled, .glass, .emission: ([], Self.surfaceSockets + Self.layerSockets)
    }
  }
  /// What every renderer knows. `layerSockets` are the others.
  public static let surfaceSockets = [
    "baseColor", "roughness", "metallic", "coat", "coatRoughness", "anisotropy", "sheen", "sheenRoughness",
    "subsurface", "transmission", "transmissionRoughness", "ior", "emission", "strength", "normal", "height",
  ]
}

/// A picture of a material or of the sky: the bytes of an image file as they were, or scene-linear
/// RGBA half pixels.
public struct SceneImage: Hashable, Sendable {
  /// What the numbers in a file mean.
  public enum Role: String, Codable, CaseIterable, Sendable {
    /// Colours as a display shows them.
    case color
    /// Plain numbers: roughness, metalness, a mask.
    case data
    /// How the surface leans. Red is to the right, green is up.
    case normal
    /// Grey: its darkest place is 0 and its brightest 1. Read at 16 bits.
    case height
    /// The light of a sky, as bright as it is.
    case light
    /// How much of a surface is there: how clear the picture is, or where all of it is solid how bright, as in a mask.
    case opacity
  }
  public let id: UUID
  public let width, height: Int
  /// Empty for the picture of a file.
  public let pixels: Data
  public let file: Data?
  public let role: Role?
  /// What stands for the picture where it cannot be shown: its average, 0...1, as its node gives it.
  public let average: SIMD3<Float>

  init(id: UUID = UUID(), width: Int, height: Int, pixels: Data = Data(), file: Data? = nil, role: Role? = nil, average: SIMD3<Float> = [0.5, 0.5, 0.5]) {
    self.id = id
    self.width = width
    self.height = height
    self.pixels = pixels
    self.file = file
    self.role = role
    self.average = average
  }

  /// A picture never changes, so its id stands for its bytes: materials are compared every frame.
  public static func == (a: Self, b: Self) -> Bool {
    a.id == b.id && a.width == b.width && a.height == b.height && a.role == b.role && a.pixels.count == b.pixels.count
      && a.file?.count == b.file?.count
  }
  public func hash(into h: inout Hasher) { h.combine(id) }
}

/// The pictures of a file, each kept once however many materials show it. Under `key` in a coder's
/// `userInfo`, materials write only the id of a picture and find it here when they are read.
public final class SceneImages: @unchecked Sendable {
  public static let key = CodingUserInfoKey(rawValue: "MetalGraphics.sceneImages")!
  public var all: [UUID: SceneImage]
  public init(_ images: [SceneImage] = []) { all = Dictionary(images.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

  /// A picture with its bytes.
  struct Whole: Codable {
    let image: SceneImage
    init(_ image: SceneImage) { self.image = image }
    init(from decoder: any Decoder) throws { image = try SceneImage(whole: decoder) }
    func encode(to encoder: any Encoder) throws { try image.encodeWhole(to: encoder, packed: true) }
  }
}

extension SceneImage: Codable {
  private enum CodingKeys: String, CodingKey { case id, width, height, pixels, packed, file, role, average }

  public init(from decoder: any Decoder) throws {
    if let known = decoder.userInfo[SceneImages.key] as? SceneImages {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      if let image = known.all[try c.decode(UUID.self, forKey: .id)] { self = image; return }
      guard c.contains(.pixels) || c.contains(.packed) || c.contains(.file) else {
        throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "The picture is not in this file.")
      }
    }
    try self.init(whole: decoder)
  }
  public func encode(to encoder: any Encoder) throws {
    guard let known = encoder.userInfo[SceneImages.key] as? SceneImages else { return try encodeWhole(to: encoder, packed: false) }
    known.all[id] = self
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(width, forKey: .width)
    try c.encode(height, forKey: .height)
    try c.encodeIfPresent(role, forKey: .role)
  }

  fileprivate init(whole decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let width = try c.decode(Int.self, forKey: .width), height = try c.decode(Int.self, forKey: .height)
    var pixels = try c.decodeIfPresent(Data.self, forKey: .pixels) ?? Data()
    if let packed = try c.decodeIfPresent(Data.self, forKey: .packed) {
      guard let raw = try? packed.unpacked() else {
        throw DecodingError.dataCorruptedError(forKey: .packed, in: c, debugDescription: "Damaged picture.")
      }
      pixels = raw
    }
    self.init(
      id: try c.decode(UUID.self, forKey: .id), width: width, height: height, pixels: pixels,
      file: try c.decodeIfPresent(Data.self, forKey: .file), role: try c.decodeIfPresent(Role.self, forKey: .role),
      average: try c.decodeIfPresent(SIMD3<Float>.self, forKey: .average) ?? [0.5, 0.5, 0.5])
  }
  fileprivate func encodeWhole(to encoder: any Encoder, packed: Bool) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(width, forKey: .width)
    try c.encode(height, forKey: .height)
    if let file {
      try c.encode(file, forKey: .file)
      try c.encodeIfPresent(role, forKey: .role)
      try c.encode(average, forKey: .average)
    } else if packed, let small = try? pixels.packed() {
      try c.encode(small, forKey: .packed)
    } else {
      try c.encode(pixels, forKey: .pixels)
    }
  }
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
  /// Cloth: how much its fibres glow at the edge of a shape, 0...1, in what colour and how widely.
  public var sheen, sheenRoughness: Float?
  public var sheenColor: SIMD3<Float>?
  /// Skin and wax: how much light goes in and comes out beside, 0...1, and how far red, green and blue go, in metres.
  public var subsurface: Float?
  public var subsurfaceRadius: SIMD3<Float>?
  /// Glass: the light it lets through, how far that light spreads, and the index of refraction.
  public var transmission, transmissionRoughness, ior: Float?
  public var emission: SIMD3<Float>?
  public var strength: Float?
  /// Coloured varnish, flakes, thin films and more, which only the path tracer on NVIDIA GPUs draws.
  public var layers: SurfaceLayers?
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
  /// kg/m³, for a `Machine` that moves parts made of it. Nil is steel, 7,850; 0 leaves them out of its masses.
  public let density: Float?
  public init(_ id: String, _ finish: SurfaceFinish, density: Float? = nil) {
    self.id = id
    self.finish = finish
    self.density = density
  }
  public init(
    _ id: String, _ preset: SurfacePreset, color: SIMD3<Float>? = nil, wear: Float = 0.2,
    dust: Float = 0.1, amount: Float? = nil, grain: SIMD3<Float> = [1, 0, 0], turned: Bool = false,
    density: Float? = nil
  ) {
    self.init(
      id, preset.finish(color: color, wear: wear, dust: dust, amount: amount, grain: grain, turned: turned),
      density: density ?? preset.density)
  }
}

/// Ready materials. Each has a colour, one amount of its own, wear and dust; all four stay controls
/// of the finished graph. Those with real relief take its depth from `SceneMaterial.relief`.
public enum SurfacePreset: String, Codable, CaseIterable, Sendable {
  case clearCoat, brushed, cast, chrome, blued, rubber, leather, frosted
  /// With real relief.
  case grainedLeather, ribbedRubber, sandCast, knurled
  /// Cloth, and what light goes into.
  case denim, wool, skin, wax
  /// With `SurfaceLayers`, which only the path tracer on NVIDIA GPUs draws; without them each still has its colour and shine. Then smudges on what is polished.
  case carPaint, candyPaint, chameleon, varnishedWood, oilFilm, anodized, velvet, clay, lacquer, smudgedGlass
  /// Glass and liquids that throw light about inside. What does not draw that shows them clear.
  case milk, jade, dirtyWater
  /// Another look on each copy (`varied`), which only the path tracer on NVIDIA GPUs draws.
  case pebbles, autumnLeaves, bricks, planks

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
    case .denim: "Denim"
    case .wool: "Wool"
    case .skin: "Skin"
    case .wax: "Wax"
    case .carPaint: "Car Paint"
    case .candyPaint: "Candy Paint"
    case .chameleon: "Chameleon Paint"
    case .varnishedWood: "Varnished Wood"
    case .oilFilm: "Oil Film"
    case .anodized: "Anodized Titanium"
    case .velvet: "Velvet"
    case .clay: "Clay"
    case .lacquer: "Piano Lacquer"
    case .smudgedGlass: "Smudged Glass"
    case .milk: "Milk"
    case .jade: "Jade"
    case .dirtyWater: "Dirty Water"
    case .pebbles: "Pebbles"
    case .autumnLeaves: "Autumn Leaves"
    case .bricks: "Bricks"
    case .planks: "Planks"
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
    case .denim: ("Fading", 0.35)
    case .wool: ("Fuzz", 0.7)
    case .skin: ("Pores", 0.5)
    case .wax: ("Glow", 0.9)
    case .carPaint: ("Flakes", 0.4)
    case .candyPaint: ("Flakes", 0.5)
    case .chameleon: ("Shift", 0.5)
    case .varnishedWood: ("Grain", 0.6)
    case .oilFilm: ("Thickness", 0.5)
    case .anodized: ("Thickness", 0.35)
    case .velvet: ("Nap", 0.8)
    case .clay: ("Powder", 1)
    case .lacquer, .smudgedGlass: ("Smudges", 0.4)
    case .milk: ("Cream", 0.5)
    case .jade: ("Polish", 0.8)
    case .dirtyWater: ("Mud", 0.6)
    case .pebbles: ("Wet", 0)
    case .autumnLeaves: ("Season", 0.5)
    case .bricks: ("Pits", 0.5)
    case .planks: ("Grain", 0.6)
    }
  }
  /// What it is made of weighs, kg/m³. Nil is steel.
  public var density: Float? {
    switch self {
    case .cast, .sandCast: 2700
    case .rubber, .ribbedRubber: 1150
    case .leather, .grainedLeather: 900
    case .frosted: 2500
    case .denim, .wool: 400
    case .skin: 1050
    case .wax: 950
    case .varnishedWood, .lacquer: 700
    case .oilFilm: 1000
    case .anodized: 4500
    case .velvet: 400
    case .clay: 1800
    case .smudgedGlass: 2500
    case .milk: 1030
    case .jade: 3000
    case .dirtyWater: 1010
    case .pebbles: 2600
    case .autumnLeaves: 400
    case .bricks: 1900
    case .planks: 600
    case .clearCoat, .brushed, .chrome, .blued, .knurled, .carPaint, .candyPaint, .chameleon: nil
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
    case .denim: [0.13, 0.2, 0.36]
    case .wool: [0.46, 0.14, 0.13]
    case .skin: [0.8, 0.59, 0.49]
    case .wax: [0.93, 0.85, 0.66]
    case .carPaint: [0.05, 0.13, 0.36]
    case .candyPaint: [0.86, 0.1, 0.08]
    case .chameleon: [0.42, 0.42, 0.46]
    case .varnishedWood: [0.72, 0.5, 0.31]
    case .oilFilm: [0.07, 0.075, 0.08]
    case .anodized: [0.76, 0.74, 0.72]
    case .velvet: [0.42, 0.05, 0.11]
    case .clay: [0.76, 0.47, 0.35]
    case .lacquer: [0.05, 0.05, 0.055]
    case .smudgedGlass: [0.95, 0.98, 0.98]
    // Of light that has gone so far as `transmissionDepth` in there.
    case .milk: [0.99, 0.98, 0.88]
    case .jade: [0.74, 0.94, 0.8]
    case .dirtyWater: [0.72, 0.6, 0.36]
    case .pebbles: [0.55, 0.52, 0.47]
    case .autumnLeaves: [0.8, 0.5, 0.14]
    case .bricks: [0.58, 0.36, 0.28]
    case .planks: [0.58, 0.45, 0.33]
    }
  }

  /// Whether it is poured: nothing rubs off, and no dust lies on it, so it has neither slider.
  public var isLiquid: Bool { self == .milk || self == .dirtyWater }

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
    // Where the patterns lie, for what has another look on each copy.
    var place: String?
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
    case .denim:
      // Dyed threads over pale ones. The dye goes first where the cloth rubs.
      let thread = g.weave(scale: 1300, style: 2, threads: true)
      let cord = g.weave(scale: 1300, style: 2)
      let faded = g.times(own, g.shaped(g.noise(scale: 14, detail: 4, roughness: 0.6), from: 0.35, to: 0.75))
      let dyed = g.mixed(paint, g.color(simd_min(tint * 1.6 + 0.16, .one)), faded)
      let slub = g.plus(g.number(0.78), g.times(g.noise(scale: 260, detail: 3), g.number(0.4)))
      look["baseColor"] = g.clamped(g.times(g.mixed(g.color(tint * 0.45 + 0.27), dyed, thread), g.times(slub, g.plus(g.number(0.6), g.times(cord, g.number(0.5))))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.86)
      look["height"] = g.times(cord, g.number(0.0003))
      out.sheen = 0.3
      out.sheenColor = simd_min(tint * 0.8 + 0.3, .one)
      out.sheenRoughness = 0.5
      bare = (simd_min(tint * 1.7 + 0.2, .one), 0.85, 0)
    case .wool:
      // Thick soft yarn, with hairs that stand up from it.
      let hairs = g.noise(scale: 1500, detail: 3, roughness: 0.65)
      let loose = g.times(g.minus(g.noise(scale: 420, detail: 3), g.number(0.5)), g.number(0.0022))
      let yarn = g.weave(scale: 520, style: 1, at: g.plus(g.position(), loose))
      let felted = g.mixed(yarn, hairs, g.number(0.5))
      look["baseColor"] = g.clamped(g.times(paint, g.sum(g.number(0.62), g.times(felted, g.number(0.45)), g.times(g.noise(scale: 30, detail: 3), g.number(0.2)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.95)
      look["height"] = g.times(felted, g.number(0.0007))
      look["sheen"] = own
      out.sheen = amount ?? control.value
      out.sheenColor = simd_min(tint * 0.75 + 0.25, .one)
      out.sheenRoughness = 0.55
    case .skin:
      let pores = g.shaped(g.cells(scale: 1300, style: 1), from: 0, to: 0.35)
      let lines = g.noise(scale: 340, detail: 4, roughness: 0.6)
      let flush = g.shaped(g.noise(scale: 22, detail: 3), from: 0.4, to: 0.75)
      look["baseColor"] = g.clamped(g.times(paint, g.mixed(g.color(.one), g.color([1.04, 0.84, 0.82]), flush)))
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.sum(g.number(0.5), g.times(pores, g.number(-0.1)), g.times(lines, g.number(0.12))))
      look["height"] = g.times(g.times(g.plus(g.times(pores, g.number(0.4)), g.times(lines, g.number(0.8))), own), g.number(0.00014))
      out.ior = 1.4
      out.subsurface = 1
      // A sharp shine of its oil beside the soft one.
      out.layers = SurfaceLayers()
      out.layers?.haze = 0.25
      out.layers?.hazeRoughness = 0.3
    case .wax:
      let broad = g.noise(scale: 28, detail: 3)
      look["baseColor"] = g.clamped(g.times(paint, g.plus(g.number(0.92), g.times(broad, g.number(0.14)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.plus(g.number(0.26), g.times(g.noise(scale: 160, detail: 3), g.number(0.26))))
      look["height"] = g.times(broad, g.number(0.0008))
      look["subsurface"] = own
      out.ior = 1.44
      out.subsurface = amount ?? control.value
      out.subsurfaceRadius = [0.012, 0.008, 0.004]
    case .carPaint:
      // Flakes of aluminium in paint, below a varnish that makes it deeper.
      look["baseColor"] = paint
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.5)
      look["flakes"] = g.times(own, g.number(0.8))
      look["coat"] = g.number(1)
      look["coatRoughness"] = g.smudged(0.025, 0.3, much: worn)
      out.layers = SurfaceLayers()
      out.layers?.flakeSize = 0.00022
      out.layers?.flakeRoughness = 0.36
      out.layers?.flakeColor = simd_min(tint * 0.75 + 0.3, .one)
      out.layers?.coatDarkening = 1
    case .candyPaint:
      // Silver that is seen through coloured varnish. It has some of the colour itself, for what does not draw that.
      look["baseColor"] = g.mixed(g.color([0.9, 0.9, 0.91]), paint, g.number(0.4))
      look["metallic"] = g.number(1)
      look["roughness"] = g.number(0.38)
      look["flakes"] = g.times(own, g.number(0.9))
      look["coat"] = g.number(1)
      look["coatRoughness"] = g.smudged(0.02, 0.3, much: worn)
      look["coatColor"] = paint
      out.layers = SurfaceLayers()
      out.layers?.flakeSize = 0.0003
      out.layers?.flakeRoughness = 0.34
      out.layers?.flakeColor = [0.92, 0.92, 0.93]
    case .chameleon:
      // Metal below a film, whose colour goes from one to another with the angle.
      look["baseColor"] = paint
      look["metallic"] = g.number(1)
      look["roughness"] = g.number(0.34)
      look["film"] = g.number(1)
      look["filmThickness"] = g.plus(g.number(260), g.times(own, g.number(320)))
      look["coat"] = g.number(1)
      look["coatRoughness"] = g.smudged(0.025, 0.3, much: worn)
      out.layers = SurfaceLayers()
      out.layers?.filmIor = 2.2
    case .varnishedWood:
      // The rings of a trunk that is cut along its grain, and pores that run the same way.
      let along = simd_length(grain) > 0 ? simd_normalize(simd_abs(grain)) : [1, 0, 0]
      let drawn = g.times(g.position(), g.vector(SIMD3(repeating: 1) - along * 0.94))
      let bent = g.times(g.minus(g.noise(scale: 14, detail: 2, at: drawn), g.number(0.5)), g.number(0.05))
      let rings = g.bands(scale: 95, fill: 0.5, softness: 1, axis: along, at: g.plus(drawn, bent))
      let pores = g.shaped(g.noise(scale: 900, detail: 2, at: drawn), from: 0.52, to: 0.75)
      let dark = g.sum(g.times(rings, g.number(0.5)), g.times(pores, g.number(0.35)), g.times(g.noise(scale: 24, detail: 3, at: drawn), g.number(0.3)))
      look["baseColor"] = g.clamped(g.times(paint, g.minus(g.number(1.3), g.times(dark, own))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.6)
      look["height"] = g.times(g.times(pores, own), g.number(-0.00003))
      look["coat"] = g.number(1)
      look["coatRoughness"] = g.smudged(0.05, 0.35, much: worn)
      out.layers = SurfaceLayers()
      out.layers?.coatColor = [0.99, 0.95, 0.86]
      out.layers?.coatDarkening = 0.8
      bare = (simd_min(tint * 1.15 + 0.06, .one), 0.75, 0)
    case .oilFilm:
      // Oil that spreads on something dark and wet, thinner here and thicker there.
      let spread = g.noise(scale: 7, detail: 4, roughness: 0.55)
      look["baseColor"] = paint
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.06)
      look["film"] = g.shaped(spread, from: 0.24, to: 0.36)
      look["filmThickness"] = g.times(g.times(g.plus(spread, g.number(0.15)), own), g.number(1500))
      out.ior = 1.33
      out.layers = SurfaceLayers()
      out.layers?.filmIor = 1.48
    case .anodized:
      // Oxide on titanium: how thick it has grown says which colour it has.
      let lines = g.brushed(scale: 1800, axis: grain, turned: turned)
      look["baseColor"] = paint
      look["metallic"] = g.number(1)
      look["roughness"] = g.clamped(g.plus(g.number(0.24), g.times(lines, g.number(0.1))))
      look["film"] = g.number(1)
      look["filmThickness"] = g.plus(g.number(20), g.times(own, g.plus(g.number(330), g.times(g.noise(scale: 8, detail: 3), g.number(60)))))
      out.anisotropy = 0.4
      out.grain = grain
      out.turned = turned
      out.layers = SurfaceLayers()
      out.layers?.filmIor = 2.4
      bare = ([0.62, 0.61, 0.6], 0.35, 1)
    case .velvet:
      // Threads that stand up, and lie this way in one place and that way in the next.
      let laid = g.noise(scale: 16, detail: 3)
      look["baseColor"] = g.clamped(g.times(paint, g.plus(g.number(0.65), g.times(laid, g.number(0.6)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.92)
      look["sheen"] = own
      out.sheen = amount ?? control.value
      out.sheenColor = simd_min(tint * 0.95 + 0.4, .one)
      out.sheenRoughness = 0.42
    case .clay:
      let grit = g.noise(scale: 520, detail: 3, roughness: 0.6)
      let broad = g.noise(scale: 20, detail: 3)
      look["baseColor"] = g.clamped(g.times(paint, g.sum(g.number(0.84), g.times(grit, g.number(0.12)), g.times(broad, g.number(0.18)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.92)
      look["diffuseRoughness"] = own
      look["height"] = g.times(g.plus(grit, g.times(broad, g.number(4))), g.number(0.00012))
    case .lacquer:
      look["baseColor"] = paint
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.5)
      look["coat"] = g.number(1)
      look["coatRoughness"] = g.smudged(0.02, 0.5, much: own)
      out.layers = SurfaceLayers()
      out.layers?.coatDarkening = 1
    case .smudgedGlass:
      let marks = g.smudged(0.02, 0.5, much: own)
      look["baseColor"] = paint
      look["metallic"] = g.number(0)
      look["roughness"] = marks
      look["transmission"] = g.number(1)
      look["transmissionRoughness"] = g.times(marks, g.number(0.5))
      out.transmission = 1
      out.transmissionRoughness = 0.02
      out.ior = 1.5
    case .milk:
      // Droplets of fat throw light aside, blue more than red, and hardly any of it is lost. Cream makes it yellow. The numbers are those of whole milk (Jensen and others, 2001).
      look["baseColor"] = g.mixed(g.color(.one), paint, own)
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.04)
      look["transmission"] = g.number(1)
      out.transmission = 1
      out.ior = 1.35
      out.layers = SurfaceLayers()
      out.layers?.transmissionDepth = 0.01
      out.layers?.scatterDepth = 0.000265
      out.layers?.scatterColor = [0.84, 0.93, 1]
    case .jade:
      look["baseColor"] = paint
      look["metallic"] = g.number(0)
      look["roughness"] = g.mixed(g.number(0.5), g.number(0.05), own)
      look["transmission"] = g.number(1)
      out.transmission = 1
      out.ior = 1.61
      out.layers = SurfaceLayers()
      out.layers?.transmissionDepth = 0.01
      out.layers?.scatterDepth = 0.0015
    case .dirtyWater:
      // Mud throws light on about as it came, so what lies behind is veiled before it is gone.
      look["baseColor"] = g.mixed(g.color(.one), paint, own)
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.04)
      look["transmission"] = g.number(1)
      out.transmission = 1
      out.ior = 1.33
      out.layers = SurfaceLayers()
      out.layers?.transmissionDepth = 0.1
      out.layers?.scatterDepth = 0.04
      out.layers?.scatterOnwards = 0.7
    case .pebbles:
      // Each stone has a colour of its own, and some have speckles or a vein. Water makes them dark and shiny.
      let which = g.varied(), at = g.moved(which)
      place = at
      let stone = g.ramp(which, [
        .init(0, [0.5, 0.51, 0.54]), .init(0.16, [0.82, 0.84, 0.88]), .init(0.34, [1.12, 1.14, 1.16]), .init(0.52, [1.14, 1.06, 0.95]),
        .init(0.7, [0.95, 0.79, 0.66]), .init(0.82, [0.84, 0.63, 0.57]), .init(0.92, [0.66, 0.73, 0.8]), .init(1, [1.55, 1.58, 1.62]),
      ])
      let light = g.plus(g.number(0.8), g.times(g.varied(seed: 1), g.number(0.4)))
      let broad = g.noise(scale: 90, detail: 4, roughness: 0.6, at: at), spots = g.noise(scale: 800, detail: 2, at: at)
      let speckles = g.times(g.shaped(spots, from: 0.52, to: 0.6), g.shaped(g.varied(seed: 3), from: 0.55, to: 0.9))
      let mottled = g.minus(g.sum(g.number(0.55), g.times(broad, g.number(0.5)), g.times(spots, g.number(0.4))), g.times(speckles, g.number(0.35)))
      // A vein is a sheet that goes through the stone, a little bent.
      let bent = g.times(g.minus(g.noise(scale: 55, detail: 3, at: at), g.number(0.5)), g.number(0.007))
      let there = g.times(g.minus(g.varied(seed: 1), g.number(0.5)), g.number(0.024))
      let off = g.sum(g.along(g.position(), g.vector([0.8, 0.36, 0.48])), bent, there)
      let vein = g.minus(g.number(1), g.shaped(g.most(off, g.times(off, g.number(-1))), from: 0.0004, to: 0.0014))
      let veined = g.times(vein, g.shaped(g.varied(seed: 2), from: 0.74, to: 0.95))
      let dry = g.mixed(g.times(g.times(paint, stone), g.times(light, mottled)), g.color([0.8, 0.78, 0.74]), veined)
      look["baseColor"] = g.clamped(g.times(dry, g.minus(g.number(1), g.times(own, g.number(0.25)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.plus(g.number(0.5), g.times(spots, g.number(0.3))))
      look["height"] = g.times(g.plus(broad, g.times(spots, g.number(0.15))), g.number(0.0002))
      look["coat"] = own
      look["coatRoughness"] = g.number(0.04)
      out.layers = SurfaceLayers()
      out.layers?.coatIor = 1.33
      out.layers?.coatDarkening = 1
    case .autumnLeaves:
      // How far each leaf has turned, not quite the same all over it, with spots, and a rib along the grain that has veins to both sides.
      let along: SIMD3<Float> = simd_length(grain) > 0 ? simd_normalize(simd_abs(grain)) : [1, 0, 0]
      let side: SIMD3<Float> = along.z > max(along.x, along.y) ? [1, 0, 0] : [0, 0, 1]
      let which = g.varied(), at = g.moved(which)
      place = at
      let uneven = g.noise(scale: 28, detail: 3, at: at)
      let turned = g.clamped(g.sum(g.times(which, g.number(0.75)), g.times(own, g.number(0.5)), g.times(uneven, g.number(0.3)), g.number(-0.275)))
      let leaf = g.ramp(turned, [
        .init(0, [0.5, 0.92, 0.9]), .init(0.2, [0.86, 1.18, 0.86]), .init(0.38, [1.1, 1.3, 0.8]), .init(0.54, [1.08, 0.92, 0.6]),
        .init(0.7, [0.88, 0.42, 0.5]), .init(0.82, [0.58, 0.26, 0.5]), .init(1, [0.44, 0.44, 0.8]),
      ])
      let sick = g.times(g.minus(g.varied(seed: 1), g.number(0.8)), g.number(0.2))
      let spots = g.shaped(g.plus(g.noise(scale: 190, detail: 3, roughness: 0.6, at: at), sick), from: 0.58, to: 0.68)
      let across = g.along(g.position(), g.vector(side)), off = g.most(across, g.times(across, g.number(-1)))
      let rib = g.minus(g.number(1), g.shaped(off, from: 0.0003, to: 0.001))
      let run = g.minus(g.along(g.position(), g.vector(along)), g.times(off, g.number(0.9)))
      let veins = g.bands(scale: 130, fill: 0.12, softness: 0.7, lay: .flat, axis: simd_cross(along, side), at: g.times(g.vector(along + side), run))
      let drawn = g.most(rib, g.times(veins, g.number(0.55)))
      let spotted = g.mixed(g.times(paint, leaf), g.color([0.2, 0.12, 0.07]), g.times(spots, g.number(0.8)))
      look["baseColor"] = g.clamped(g.mixed(spotted, g.color([0.78, 0.62, 0.34]), g.times(drawn, g.number(0.35))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.plus(g.number(0.45), g.times(uneven, g.number(0.3))))
      look["height"] = g.times(drawn, g.number(0.0003))
    case .bricks:
      // Clay from the middle of the kiln is pale, and from beside the fire nearly black.
      let which = g.varied(), at = g.moved(which)
      place = at
      let fired = g.ramp(which, [
        .init(0, [0.46, 0.56, 0.68]), .init(0.07, [0.7, 0.7, 0.78]), .init(0.26, [0.88, 0.84, 0.86]), .init(0.6, .one), .init(0.85, [1.09, 1.14, 1.13]), .init(1, [1.16, 1.32, 1.34]),
      ])
      let light = g.plus(g.number(0.88), g.times(g.varied(seed: 1), g.number(0.24)))
      let broad = g.noise(scale: 22, detail: 4, roughness: 0.6, at: at), grit = g.noise(scale: 700, detail: 3, roughness: 0.65, at: at)
      let sand = g.shaped(g.noise(scale: 420, detail: 2, at: at), from: 0.62, to: 0.72)
      let pits = g.mixed(g.number(1), g.shaped(g.cells(scale: 240, style: 0, at: at), from: 0.06, to: 0.3), own)
      let clay = g.times(g.times(paint, fired), g.times(light, g.sum(g.number(0.62), g.times(broad, g.number(0.46)), g.times(grit, g.number(0.3)))))
      look["baseColor"] = g.clamped(g.times(g.mixed(clay, g.color([0.78, 0.66, 0.55]), g.times(sand, g.number(0.35))), g.plus(g.number(0.55), g.times(pits, g.number(0.45)))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.number(0.92)
      look["height"] = g.times(g.times(g.plus(g.times(broad, g.number(0.6)), g.times(grit, g.number(0.4))), pits), g.number(0.0012))
      out.layers = SurfaceLayers()
      out.layers?.diffuseRoughness = 0.7
      bare = (simd_min(tint * 1.25 + 0.1, .one), 0.95, 0)
    case .planks:
      // Boards from many trunks: each has rings, pores and a tone of its own.
      let along: SIMD3<Float> = simd_length(grain) > 0 ? simd_normalize(simd_abs(grain)) : [1, 0, 0]
      let which = g.varied(), drawn = g.times(g.moved(which), g.vector(SIMD3(repeating: 1) - along * 0.96))
      place = g.moved(which)
      let tone = g.ramp(g.varied(seed: 1), [.init(0, [0.66, 0.62, 0.6]), .init(0.3, [0.88, 0.84, 0.8]), .init(0.6, [1.02, 1, 0.96]), .init(1, [1.2, 1.2, 1.16])])
      let bent = g.times(g.minus(g.noise(scale: 9, detail: 1, at: drawn), g.number(0.5)), g.number(0.08))
      // Summer's wood is dark and thin beside spring's.
      let rings = g.shaped(g.bands(scale: 130, fill: 0.5, softness: 1, axis: along, at: g.plus(drawn, bent)), from: 0.3, to: 1)
      let pores = g.shaped(g.noise(scale: 900, detail: 2, at: drawn), from: 0.5, to: 0.72)
      let dark = g.sum(g.times(rings, g.number(0.42)), g.times(pores, g.number(0.4)), g.times(g.noise(scale: 20, detail: 3, at: drawn), g.number(0.3)))
      look["baseColor"] = g.clamped(g.times(g.times(paint, tone), g.minus(g.number(1.3), g.times(dark, own))))
      look["metallic"] = g.number(0)
      look["roughness"] = g.clamped(g.plus(g.number(0.55), g.times(pores, g.number(0.25))))
      look["height"] = g.times(g.times(g.plus(g.times(pores, g.number(-0.5)), g.times(rings, g.number(0.25))), own), g.number(0.0003))
      bare = (simd_min(tint * 1.15 + 0.06, .one), 0.75, 0)
    }
    if !isLiquid { g.age(&look, worn: worn, dusty: dusty, bare: bare, at: place) }
    out.graph = g.graph(look)
    return out
  }
}

/// Writes a material graph in Swift. Each call adds a node and gives its name, for the next call to
/// use; `finish` ends it. A number that occurs twice is one node.
public struct SurfaceWriter {
  private var nodes = [MaterialGraph.Node]()
  private var numbers = [Float: String]()
  private var seeds = [Int: String]()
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
  /// A number that the controls of an assembly set under this name (`RigOperator.look`), and what it is until then.
  public mutating func driven(_ name: String, _ rest: Float = 0, within: ClosedRange<Float> = 0...1) -> String {
    put(.driven, SIMD3(repeating: rest), [:], ["from": within.lowerBound, "to": within.upperBound], nil, name)
  }
  public mutating func number(_ v: Float) -> String {
    if let old = numbers[v] { return old }
    let id = put(.value, SIMD3(repeating: v))
    numbers[v] = id
    return id
  }
  public mutating func color(_ v: SIMD3<Float>) -> String { put(.color, v) }
  /// A number 0...1 that is another one for each copy, object or part. The same seed gives the same node.
  public mutating func varied(seed: Int = 0) -> String {
    if let old = seeds[seed] { return old }
    let id = put(.varied, .zero, [:], ["seed": Float(seed)])
    seeds[seed] = id
    return id
  }
  /// The colour that the points of the mesh have, tinted.
  public mutating func painted(_ tint: SIMD3<Float> = .one) -> String { nodes.first { $0.kind == .painted && $0.value == tint }?.id ?? put(.painted, tint) }
  public mutating func plus(_ a: String, _ b: String) -> String { put(.add, .zero, ["a": a, "b": b]) }
  public mutating func minus(_ a: String, _ b: String) -> String { put(.subtract, .zero, ["a": a, "b": b]) }
  public mutating func times(_ a: String, _ b: String) -> String { put(.multiply, .zero, ["a": a, "b": b]) }
  /// `a` to the power of `b`. Below 0 it counts as 0.
  public mutating func raised(_ a: String, to b: String) -> String { put(.power, .zero, ["value": a, "exponent": b]) }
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
  public mutating func noise(scale: Float, detail: Float, roughness: Float = 0.5, at: String? = nil) -> String {
    put(.noise, .zero, at.map { ["position": $0] } ?? [:], ["scale": scale, "detail": detail, "roughness": roughness])
  }
  /// How rough something polished is with what hands and cloths leave on it: `clean`, and up to `most` more in patches and wiped streaks. `much` is the node that says how much, 0...1.
  public mutating func smudged(_ clean: Float, _ most: Float, much: String) -> String {
    let patches = shaped(noise(scale: 17, detail: 4, roughness: 0.6), from: 0.45, to: 0.75)
    let wiped = shaped(noise(scale: 70, detail: 2, at: times(position(), vector([1, 0.1, 0.6]))), from: 0.42, to: 0.8)
    let marks = plus(times(patches, number(0.65)), times(wiped, number(0.35)))
    return clamped(plus(number(clean), times(times(marks, much), number(most))))
  }
  public mutating func cells(scale: Float, style: Float, at: String? = nil) -> String {
    put(.cells, .zero, at.map { ["position": $0] } ?? [:], ["scale": scale, "style": style])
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
  /// Where a point lies on its part, moved along by a number that each copy has of its own: a pattern there is another one on each.
  public mutating func moved(_ number: String, by far: SIMD3<Float> = [5, 3, 4]) -> String { plus(position(), times(vector(far), number)) }
  public mutating func least(_ a: String, _ b: String) -> String { put(.minimum, .zero, ["a": a, "b": b]) }
  public mutating func most(_ a: String, _ b: String) -> String { put(.maximum, .zero, ["a": a, "b": b]) }
  /// How far `a` goes along `b`: with [1, 0, 0] the red of a picture or the x of a position.
  public mutating func along(_ a: String, _ b: String) -> String { put(.dot, .zero, ["a": a, "b": b]) }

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

  /// A picture `size` metres wide. See `Kind.settings` for the rest.
  public mutating func image(
    _ image: SceneImage, size: Float = 0.5, lay: PatternLay = .sides, axis: SIMD3<Float> = [0, 1, 0], around: Float = 1,
    angle: Float = 0, once: Bool = false, start: Float = 0, patches: Bool = false, second: Bool = false, at: String? = nil
  ) -> String {
    var settings: [String: Float] = ["size": size, "lay": Float(lay.rawValue), "around": around, "angle": angle, "once": once ? 1 : 0, "start": start]
    // Only where asked for: a file with the setting says so by its version.
    if patches { settings["patches"] = 1 }
    if second { settings["second"] = 1 }
    let id = put(.image, axis, at.map { ["position": $0] } ?? [:], settings)
    nodes[nodes.count - 1].image = image
    return id
  }

  /// How closed in a point is by what lies within so many metres, its own part or another.
  public mutating func corners(within distance: Float) -> String { put(.corners, .zero, [:], ["distance": distance]) }
  /// How near a point is to an edge of its part.
  public mutating func edges(within distance: Float) -> String { put(.edges, .zero, [:], ["distance": distance]) }
  /// How far the surface faces a way of the world: up, for what settles on it.
  public mutating func facing(_ axis: SIMD3<Float>) -> String { put(.facing, axis) }

  /// Rubbed edges, then dirt where the surface is closed in, then dust on what faces up.
  public mutating func age(
    _ look: inout [String: String], worn: String, dusty: String,
    bare: (color: SIMD3<Float>, roughness: Float, metallic: Float)?, at: String? = nil
  ) {
    let uneven = noise(scale: 55, detail: 4, roughness: 0.6, at: at)
    let ragged = times(minus(uneven, number(0.5)), number(0.9))
    func cover(_ g: inout Self, _ mask: String, _ color: String, _ roughness: Float, _ metallic: Float, strips: Bool) {
      look["baseColor"] = g.mixed(look["baseColor"]!, color, mask)
      look["roughness"] = g.mixed(look["roughness"]!, g.number(roughness), mask)
      look["metallic"] = g.mixed(look["metallic"]!, g.number(metallic), mask)
      for key in ["coat", "transmission", "film", "flakes"] where strips && look[key] != nil {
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

  /// Ends the graph. `look` names the node of each of `Kind.surfaceSockets` and `Kind.layerSockets` that has one.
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
