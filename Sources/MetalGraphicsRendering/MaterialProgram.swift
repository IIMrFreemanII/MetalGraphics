import Foundation
import simd

/// One step of a material's program, as `studio::Step` reads it.
public struct MaterialStep: Hashable, Sendable {
  /// x operation, y result register, z sources (a byte each), w a count or option.
  public internal(set) var code: SIMD4<UInt32>
  public internal(set) var data: SIMD4<Float>
}

extension SceneMaterial {
  /// The look as the shader runs it, for a path tracer elsewhere: two rows for the whole surface, then what works out its look, then what works out
  /// its height. Each of these two begins with its constants, and `surface` and `height` hold how many there are, and how many rows of steps shifted by 16.
  /// Nil for a plain one, whose numbers say it all. With `SurfaceLayers` five more rows follow, and the flag 16 of the first one says so.
  ///
  /// `driven` holds what controls have set, as `SceneObject.driven` does. `pictures` says what number each picture has there, by its `id` and counted from 1. One
  /// that has none is as even as its average.
  public func program(driven: [String: Float]? = nil, pictures: [UUID: UInt32] = [:]) throws -> (steps: [MaterialStep], surface: UInt32, height: UInt32)? {
    var even = self
    if let graph {
      even.graph = MaterialGraph(nodes: graph.nodes.map { node in
        guard node.kind == .image, let image = node.image, pictures[image.id] == nil else { return node }
        return .init(node.id, .vector, value: image.role == .normal ? .zero : image.average)
      })
    }
    return try SurfaceKey(even, driven, layers: true)?.program(pictures)
  }

  /// The number by which the steps of `program` hand something to a socket of the surface node, such as "baseColor". Nil for a socket that they have none for.
  public static func step(for socket: String) -> Int? { MaterialCompiler.number(of: socket) }
}

/// What the shader needs of a surface besides the numbers every object has. Nil for a plain one,
/// which then costs what it always did.
struct SurfaceKey: Hashable {
  let graph: MaterialGraph?
  let coat, coatRoughness, anisotropy, transmissionRoughness: Float
  let grain: SIMD3<Float>
  let turned: Bool
  let sheen, sheenRoughness, subsurface: Float
  let sheenColor, reach: SIMD3<Float>
  let relief: MaterialRelief?
  /// Nil for Metal, and for what has none.
  let layers: SurfaceLayers?

  /// `driven` holds what controls have set of the graph's `driven` nodes. Without `layers` it is what Metal draws of it.
  init?(_ m: SceneMaterial, _ driven: [String: Float]? = nil, layers layered: Bool = false) {
    let drawn = layered ? m.graph : m.graph?.withoutLayers, patterned = drawn?.isPatterned == true
    layers = layered && m.hasLayers ? m.layers ?? SurfaceLayers() : nil
    guard patterned || layers != nil || m.relief != nil || (m.coat ?? 0) > 0 || (m.anisotropy ?? 0) > 0 || (m.transmissionRoughness ?? 0) > 0
      || (m.sheen ?? 0) > 0 || (m.subsurface ?? 0) > 0 else { return nil }
    graph = patterned ? drawn?.driven(by: driven) : nil
    coat = m.coat ?? 0
    coatRoughness = m.coatRoughness ?? 0.03
    anisotropy = m.anisotropy ?? 0
    transmissionRoughness = m.transmissionRoughness ?? 0
    grain = m.grain ?? [1, 0, 0]
    turned = m.turned == true
    sheen = m.sheen ?? 0
    sheenRoughness = m.sheenRoughness ?? 0.5
    sheenColor = m.sheenColor ?? .one
    subsurface = m.subsurface ?? 0
    reach = m.subsurfaceRadius ?? SceneMaterial.skinReach
    relief = m.relief
  }

  /// The sheen's colour (as roots of linear light) and strength, its roughness and the share of light that
  /// goes under the surface, then the longest way there and the others as parts of it.
  private var soft: SIMD4<UInt32> {
    func bytes(_ v: SIMD4<Float>) -> UInt32 {
      let b = SIMD4<UInt32>((simd_clamp(v, .zero, .one) * 255).rounded(.toNearestOrEven))
      return b.x | b.y << 8 | b.z << 16 | b.w << 24
    }
    func short(_ v: Float) -> UInt32 { UInt32((min(1, max(0, v)) * 65535).rounded()) }
    let c = SIMD3((0..<3).map { i -> Float in
      let v = sheenColor[i]
      return (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)).squareRoot()
    }), far = reach.max()
    return [bytes(SIMD4(c, sheen)), short(sheenRoughness) | short(subsurface) << 16, far.bitPattern, bytes(SIMD4(reach / far, 0))]
  }

  /// Two rows for the whole surface, the steps of its look, then those of its height alone, which
  /// the shader runs at two more points to find the slope of small bumps. A part's rows are its
  /// constants and then its steps; `surface` and `height` hold both counts, the steps shifted by 16.
  ///
  /// `pictures` numbers the pictures the shader has at hand. Whatever sets a `driven` node, the program keeps its length and
  /// its order: only constants change.
  func program(_ pictures: [UUID: UInt32] = [:]) throws -> (steps: [MaterialStep], surface: UInt32, height: UInt32) {
    let length = simd_length(grain)
    var steps = [
      // The bits of x above the first count how often controls have set it anew, for the points the viewport remembers.
      MaterialStep(code: [turned ? 1 : 0, 0, 0, 0], data: [coat, coatRoughness, anisotropy, transmissionRoughness]),
      MaterialStep(code: soft, data: SIMD4(length > 0 ? grain / length : [1, 0, 0], 0)),
    ]
    if sheen > 0 || subsurface > 0 { steps[0].code.y = 2 }
    if transmissionRoughness > 0 { steps[0].code.y |= 8 }
    if let relief { steps[1].data.w = try relief.reach(graph).gain }
    let last = layers?.rows ?? []
    if layers != nil { steps[0].code.y |= 16 }
    guard let graph else { return (steps + last, 0, 0) }
    let compiler = try MaterialCompiler(graph, pictures)
    let surface = try compiler.surface(), height = try compiler.height(), opacity = try compiler.opacity()
    // Bit 0: what varies does not fit one remembered point. Bit 1: it is cloth or skin. Bit 2: how much light it lets through varies.
    // Bit 3: it may be frosted.
    let fuzzy = compiler.drives(["sheen", "sheenRoughness", "subsurface"])
    if fuzzy || compiler.drives(["emission", "strength", "ior", "anisotropy"]) { steps[0].code.y |= 1 }
    if fuzzy { steps[0].code.y |= 2 }
    if compiler.drives(["transmission"]) { steps[0].code.y |= 4 }
    if compiler.drives(["transmissionRoughness"]) { steps[0].code.y |= 8 }
    // Its z is the number of the table that says what its bumps lose with distance (`BumpFades`).
    steps[0].code.w = compiler.drives(["normal"]) ? 1 : 0
    steps += surface.constants + surface.steps + height.constants + height.steps + last
    func counts(_ p: MaterialCompiler.Part) -> UInt32 { UInt32(p.constants.count) | UInt32(p.steps.count) << 16 }
    if !opacity.steps.isEmpty {
      steps[0].code.y |= 32
      steps += [MaterialStep(code: [counts(opacity), 0, 0, 0], data: .zero)] + opacity.constants + opacity.steps
    }
    return (steps, counts(surface), counts(height))
  }
}

extension MaterialRelief {
  /// How much a graph's height is stretched to fill the depth, and its highest value.
  public func reach(_ graph: MaterialGraph?) throws -> (gain: Float, top: Float) {
    guard let graph, graph.isPatterned, let range = try MaterialCompiler(graph).heightRange() else { return (1, 0) }
    let span = range.upperBound - range.lowerBound
    // Heights that follow the position have no such limits: they are metres as they stand.
    guard span.isFinite, span > 1e-9, span < 10 else { return (1, 0) }
    return (depth / span, range.upperBound)
  }

  /// The steps that move the points of a cut surface.
  func program(_ graph: MaterialGraph?, _ pictures: [UUID: UInt32]) throws -> (steps: [MaterialStep], counts: UInt32, gain: Float, top: Float) {
    let (gain, top) = try reach(graph)
    guard let graph, graph.isPatterned else { return ([], 0, gain, top) }
    let part = try MaterialCompiler(graph, pictures).height()
    return (part.constants + part.steps, UInt32(part.constants.count) | UInt32(part.steps.count) << 16, gain, top)
  }
}

extension MaterialGraph {
  /// How far the surface's height goes, in metres: from its lowest to its highest possible value.
  /// Nil without a height that varies.
  public var heightSpan: Float? {
    guard isPatterned, let r = try? MaterialCompiler(self).heightRange(), (r.upperBound - r.lowerBound).isFinite else { return nil }
    return r.upperBound - r.lowerBound
  }
}

extension MaterialGraph.Node.Kind {
  /// Varies from point to point. Everything else is only as varied as what feeds it.
  var isPattern: Bool {
    switch self {
    case .position, .noise, .cells, .scratches, .brushed, .bands, .knurl, .weave, .image, .corners, .edges, .facing, .varied, .painted: true
    default: false
    }
  }
  var isSurface: Bool { self == .principled || self == .glass || self == .emission }
}

extension MaterialGraph.Node {
  /// An `image` without a picture is as even as a plain colour.
  var isPattern: Bool { kind == .image ? image != nil : kind.isPattern }
  /// Between which numbers a `driven` one stays.
  var limits: ClosedRange<Float> {
    let from = settings?["from"] ?? 0, to = settings?["to"] ?? 1
    return min(from, to)...max(from, to)
  }
  /// The name under which controls set it.
  var driver: String? { kind == .driven ? label ?? id : nil }
  /// A picture that follows the mesh's texture coordinates.
  var isMapped: Bool { kind == .image && image != nil && (settings?["lay"] ?? 0).rounded() == Float(PatternLay.mapped.rawValue) }
  /// A picture that each bit of a large surface takes from another place of it, turned another way.
  var isPatched: Bool {
    guard kind == .image, image != nil, (settings?["patches"] ?? 0) >= 0.5, (settings?["once"] ?? 0) < 0.5 else { return false }
    let lay = (settings?["lay"] ?? 0).rounded()
    return [PatternLay.sides, .flat, .mapped].contains { Float($0.rawValue) == lay }
  }
  /// A picture that follows the mesh's second texture coordinates.
  var isSecond: Bool { isMapped && (settings?["second"] ?? 0) >= 0.5 }
}

extension MaterialGraph {
  /// Whether the shader has to work it out: a node varies across the surface, or with the controls of an assembly.
  public var isPatterned: Bool { nodes.contains { $0.isPattern || $0.kind == .driven } }
  /// What controls can set of it: the names of its `driven` nodes.
  public var drivers: [String] { nodes.compactMap(\.driver) }
  var isDriven: Bool { nodes.contains { $0.kind == .driven } }
  /// The same graph with the numbers that controls have set in it.
  func driven(by values: [String: Float]?) -> MaterialGraph {
    guard let values, isDriven else { return self }
    var next = self
    for i in next.nodes.indices {
      if let name = next.nodes[i].driver, let v = values[name] { next.nodes[i].value = SIMD3(repeating: v) }
    }
    return next
  }
  /// The names of what is driven and reaches the height.
  var raised: Set<String> {
    let table = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var found = Set<String>(), seen = Set<String>(), waiting = nodes.filter(\.kind.isSurface).compactMap { $0.inputs["height"] }
    while let id = waiting.popLast() {
      guard seen.insert(id).inserted, let n = table[id] else { continue }
      if let name = n.driver { found.insert(name) }
      waiting += n.inputs.values
    }
    return found
  }
  /// Whether the texture coordinates of the mesh matter to it.
  public var isMapped: Bool { nodes.contains { $0.isMapped } }
  /// Whether something of it is another one for each copy, object or part.
  public var isVaried: Bool { nodes.contains { $0.kind == .varied } }
  /// Whether it asks for the colours at the points of a mesh, and for its second texture coordinates.
  public var isPainted: Bool { nodes.contains { $0.kind == .painted } }
  public var isSecond: Bool { nodes.contains { $0.isSecond } }
  /// Whether a picture of it lies in patches.
  public var isPatched: Bool { nodes.contains { $0.isPatched } }

  /// The surface's own controls: its labelled colours and values.
  public var controls: [Node] { nodes.filter { $0.label != nil && ($0.kind == .color || $0.kind == .value) } }
}

/// Turns a checked graph into steps. A subgraph of constants becomes one number, a node used twice
/// runs once, and a register is free again after its last reader.
private struct MaterialCompiler {
  typealias Part = (constants: [MaterialStep], steps: [MaterialStep])
  static let registers = 12
  private let table: [String: MaterialGraph.Node]
  private let surfaceNode: MaterialGraph.Node
  private let typical: [String: SIMD3<Float>]
  private let depth: [String: Int]
  /// The nodes that depend on one that is driven.
  private let moved: Set<String>
  private let pictures: [UUID: UInt32]

  init(_ graph: MaterialGraph, _ pictures: [UUID: UInt32] = [:]) throws {
    self.pictures = pictures
    let nodes = Dictionary(graph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    guard let output = graph.nodes.first(where: { $0.kind == .output })?.inputs["surface"], let node = nodes[output] else {
      throw StudioError.invalid("The material has no surface.")
    }
    table = nodes
    surfaceNode = node
    // Also finds missing nodes and cycles, so that the walks below end.
    var values = [String: SIMD3<Float>](), depths = [String: Int](), moved = Set<String>()
    func measure(_ id: String) -> Int {
      if let d = depths[id] { return d }
      let n = nodes[id]!, d = 1 + (n.inputs.values.map(measure).max() ?? 0)
      depths[id] = d
      if n.kind == .driven || n.inputs.values.contains(where: moved.contains) { moved.insert(id) }
      return d
    }
    for id in node.inputs.values {
      _ = try MaterialGraph.typical(id, nodes, &values)
      _ = measure(id)
    }
    typical = values
    depth = depths
    self.moved = moved
  }

  /// The order of `Socket` in the shader. The height follows, and then those of `SurfaceLayers`.
  private static let order = [
    "baseColor", "roughness", "metallic", "emission", "strength", "transmission", "ior", "coat", "coatRoughness",
    "anisotropy", "transmissionRoughness", "normal", "sheen", "sheenRoughness", "subsurface",
  ]

  static func number(of socket: String) -> Int? { order.firstIndex(of: socket) ?? SurfaceLayers.sockets.first { $0.isInRows && $0.name == socket }?.number }

  /// Whether any of these sockets varies, or is driven.
  func drives(_ sockets: [String]) -> Bool {
    var varied = [String: Bool]()
    return sockets.contains { surfaceNode.inputs[$0].map { moved.contains($0) || varies($0, &varied) } == true }
  }
  func surface() throws -> Part {
    var varied = [String: Bool]()
    let sockets = Self.order.enumerated().map { ($0.element, $0.offset) } + SurfaceLayers.sockets.filter(\.isInRows).map { ($0.name, $0.number) }
    let links = sockets.compactMap { name, number in
      surfaceNode.inputs[name].flatMap { moved.contains($0) || varies($0, &varied) ? (number, $0) : nil }
    }
    return try steps(links, masks: true)
  }
  func height() throws -> Part { try alone("height") }
  /// How much of the surface is there. What controls move of it counts too.
  func opacity() throws -> Part { try alone("opacity", orDriven: true) }
  /// A part that works out one number.
  private func alone(_ socket: String, orDriven: Bool = false) throws -> Part {
    var varied = [String: Bool]()
    guard let id = surfaceNode.inputs[socket], varies(id, &varied) || orDriven && moved.contains(id) else { return ([], []) }
    return try steps([(Self.order.count, id)], masks: false)
  }

  /// The least and the most the height can be, from what each node can give. What is driven counts with all it can become,
  /// so that relief keeps its depth while controls move it.
  func heightRange() throws -> ClosedRange<Float>? {
    var varied = [String: Bool]()
    guard let id = surfaceNode.inputs["height"], varies(id, &varied) else { return nil }
    typealias Reach = (low: SIMD3<Float>, high: SIMD3<Float>)
    var memo = [String: Reach]()
    func reach(_ id: String) -> Reach {
      if let r = memo[id] { return r }
      guard let n = table[id] else { return (.zero, .zero) }
      func read(_ key: String) -> Reach { n.inputs[key].map(reach) ?? (.zero, .zero) }
      func hull(_ v: [SIMD3<Float>]) -> Reach { (v.dropFirst().reduce(v[0], simd_min), v.dropFirst().reduce(v[0], simd_max)) }
      let r: Reach
      if !moved.contains(id) && varied[id] != true && !varies(id, &varied) { r = (typical[id] ?? .zero, typical[id] ?? .zero) } else {
        switch n.kind {
        case .position: r = (SIMD3(repeating: -.infinity), SIMD3(repeating: .infinity))
        case .corners, .edges, .facing: r = (typical[id] ?? .zero, typical[id] ?? .zero)
        case .image where n.image?.role == .normal: r = (SIMD3(repeating: -5), SIMD3(repeating: 5))
        case .add: r = (read("a").low + read("b").low, read("a").high + read("b").high)
        case .subtract: r = (read("a").low - read("b").high, read("a").high - read("b").low)
        case .multiply:
          let a = read("a"), b = read("b")
          r = hull([a.low * b.low, a.low * b.high, a.high * b.low, a.high * b.high])
        case .mix:
          let a = read("a"), b = read("b"), f = read("factor")
          let low = min(max(f.low.x, 0), 1), high = min(max(f.high.x, 0), 1)
          r = hull([a.low + (b.low - a.low) * low, a.low + (b.low - a.low) * high, a.high + (b.high - a.high) * low, a.high + (b.high - a.high) * high])
        case .dot:
          let a = read("a"), b = read("b")
          let ends = [a.low * b.low, a.low * b.high, a.high * b.low, a.high * b.high], each = hull(ends)
          r = (SIMD3(repeating: each.low.sum()), SIMD3(repeating: each.high.sum()))
        case .driven:
          let ends = n.limits
          r = (SIMD3(repeating: ends.lowerBound), SIMD3(repeating: ends.upperBound))
        case .minimum: r = (simd_min(read("a").low, read("b").low), simd_min(read("a").high, read("b").high))
        case .maximum: r = (simd_max(read("a").low, read("b").low), simd_max(read("a").high, read("b").high))
        case .power:
          let a = read("value"), e = read("exponent")
          let ends = [a.low, a.high].flatMap { v in [e.low.x, e.high.x].map { e in
            SIMD3(pow(max(v.x, 0), e), pow(max(v.y, 0), e), pow(max(v.z, 0), e))
          } }
          r = hull(ends)
        case .ramp:
          let colors = (n.stops ?? []).map(\.color)
          r = colors.isEmpty ? (.zero, .one) : hull(colors)
        default: r = (.zero, .one)
        }
      }
      memo[id] = r
      return r
    }
    let r = reach(id)
    guard r.low.x <= r.high.x else { return -.infinity ... .infinity }
    return r.low.x...r.high.x
  }

  private func varies(_ id: String, _ memo: inout [String: Bool]) -> Bool {
    if let known = memo[id] { return known }
    guard let n = table[id] else { return false }
    var result = n.isPattern
    // An `image` without a picture is its even grey wherever it lies: its position changes nothing.
    if n.kind != .image || n.image != nil {
      for input in n.inputs.values where varies(input, &memo) { result = true }
    }
    memo[id] = result
    return result
  }

  private func steps(_ links: [(Int, String)], masks: Bool) throws -> Part {
    var varied = [String: Bool]()
    // Readers of each node, so that its register is freed after the last one.
    var readers = [String: Int]()
    func constant(_ id: String) -> Bool {
      guard varies(id, &varied) else { return true }
      // The wear masks need the whole scene; small bumps are found without them.
      guard !masks, let kind = table[id]?.kind else { return false }
      return kind == .corners || kind == .edges || kind == .facing
    }
    func count(_ id: String) {
      readers[id, default: 0] += 1
      guard readers[id] == 1, !constant(id), let n = table[id] else { return }
      for key in n.inputs.keys.sorted() { count(n.inputs[key]!) }
    }
    for (_, id) in links { count(id) }

    var result = [MaterialStep](), constants = [MaterialStep]()
    var rows = [SIMD3<Float>: UInt32]()
    var places = [String: UInt32]()
    var free = Array((0..<UInt32(Self.registers)).reversed())
    func take() throws -> UInt32 {
      guard let r = free.popLast() else { throw StudioError.invalid("This material keeps too many patterns at once. Use fewer nodes.") }
      return r
    }
    func done(_ id: String) {
      guard !constant(id) else { return }
      readers[id]! -= 1
      if readers[id] == 0, let r = places.removeValue(forKey: id) { free.append(r) }
    }
    func place(_ id: String) throws -> UInt32 {
      if let r = places[id] { return r }
      guard let n = table[id] else { throw StudioError.invalid("Missing node \(id).") }
      if constant(id) {
        let v = typical[id]!, own = moved.contains(id)
        // What is driven has a row of its own: it may be equal to another number now and not a moment later.
        if !own, let row = rows[v] { return row }
        guard constants.count < 127 else { throw StudioError.invalid("This material has too many constants.") }
        let row = 0x80 | UInt32(constants.count)
        constants.append(.init(code: .zero, data: SIMD4(v, 0)))
        if own { places[id] = row } else { rows[v] = row }
        return row
      }
      func setting(_ i: Int) -> Float {
        let s = n.kind.settings[i]
        return n.settings?[s.name] ?? s.value
      }
      let names = n.kind.sockets
      let keys = names.needed + names.optional.filter { n.inputs[$0] != nil }
      // The deeper side first keeps fewer registers waiting; equal sides keep their order.
      for key in keys.sorted(by: { depth[n.inputs[$0]!]! > depth[n.inputs[$1]!]! }) { _ = try place(n.inputs[key]!) }
      var sources: UInt32 = 0
      for (i, key) in keys.enumerated() { sources |= try place(n.inputs[key]!) << UInt32(8 * i) }
      for key in keys { done(n.inputs[key]!) }
      let r = try take()
      places[id] = r
      // code.w bit 0: the position comes from a node.
      let placed = keys.contains("position") ? UInt32(1) : 0
      let axis = simd_length(n.value) > 0 ? simd_normalize(n.value) : SIMD3<Float>(0, 1, 0)
      switch n.kind {
      case .position: result.append(.init(code: [1, r, 0, 0], data: .zero))
      case .noise: result.append(.init(code: [2, r, sources, placed], data: [setting(0), setting(1).rounded(), setting(2), 0]))
      case .cells: result.append(.init(code: [3, r, sources, placed], data: [setting(0), setting(1), setting(2).rounded(), 0]))
      case .scratches: result.append(.init(code: [4, r, sources, placed], data: [setting(0), setting(1), setting(2), 0]))
      case .brushed: result.append(.init(code: [5, r, sources, placed | (setting(1) >= 0.5 ? 2 : 0)], data: SIMD4(axis, setting(0))))
      case .bands, .knurl, .weave:
        // code.w: bit 0 the position, then how it lies. The second row holds what the first has no room for.
        let kind: UInt32 = n.kind == .bands ? 19 : n.kind == .knurl ? 20 : 21
        result.append(.init(code: [kind, r, sources, placed | UInt32(setting(1).rounded()) << 4], data: SIMD4(axis, setting(0))))
        let own = (3..<n.kind.settings.count).map(setting) + [0, 0, 0]
        result.append(.init(code: .zero, data: [setting(2).rounded(), own[0], own[1], own[2]]))
      case .image:
        // code.w: bit 0 the position, 4 to 6 how it lies, 8 whether it shows only once, 9 whether it lies in patches, 10 whether by the mesh's second texture coordinates.
        let picture = n.image!, role = SceneImage.Role.allCases.firstIndex(of: picture.role ?? .color)!
        let options = placed | UInt32(setting(1).rounded()) << 4 | (setting(4) >= 0.5 ? 256 : 0) | (n.isPatched ? 512 : 0) | (n.isSecond ? 1024 : 0)
        result.append(.init(code: [22, r, sources, options], data: SIMD4(axis, 1 / setting(0))))
        result.append(.init(
          code: [pictures[picture.id] ?? 0, UInt32(role), 0, 0],
          data: [setting(2).rounded(), setting(3) * .pi / 180, setting(5), Float(picture.height) / Float(picture.width)]))
      case .dot: result.append(.init(code: [23, r, sources, 0], data: .zero))
      case .add: result.append(.init(code: [6, r, sources, 0], data: .zero))
      case .subtract: result.append(.init(code: [7, r, sources, 0], data: .zero))
      case .multiply: result.append(.init(code: [8, r, sources, 0], data: .zero))
      case .mix: result.append(.init(code: [9, r, sources, 0], data: .zero))
      case .power: result.append(.init(code: [10, r, sources, 0], data: .zero))
      case .minimum: result.append(.init(code: [11, r, sources, 0], data: .zero))
      case .maximum: result.append(.init(code: [12, r, sources, 0], data: .zero))
      case .range: result.append(.init(code: [13, r, sources, 0], data: [setting(0), setting(1), 0, 0]))
      case .ramp:
        let stops = n.stops ?? []
        result.append(.init(code: [14, r, sources, UInt32(stops.count)], data: .zero))
        for s in stops { result.append(.init(code: .zero, data: SIMD4(s.color, s.position))) }
      case .corners: result.append(.init(code: [15, r, 0, 0], data: [setting(0), 0, 0, 0]))
      case .edges: result.append(.init(code: [16, r, 0, 0], data: [setting(0), 0, 0, 0]))
      case .facing: result.append(.init(code: [17, r, 0, 0], data: SIMD4(axis, 0)))
      case .varied: result.append(.init(code: [24, r, 0, 0], data: [setting(0).rounded(), 0, 0, 0]))
      // Its tint is a factor for light.
      case .painted: result.append(.init(code: [25, r, 0, 0], data: SIMD4(displayToLinear(n.value), 0)))
      default: throw StudioError.invalid("A surface cannot feed another node.")
      }
      return r
    }
    for (socket, id) in links.sorted(by: { depth[$0.1]! > depth[$1.1]! }) {
      let r = try place(id)
      result.append(.init(code: [18, 0, r, UInt32(socket)], data: .zero))
      done(id)
    }
    return (constants, result)
  }
}

extension MaterialGraph {
  /// A node's value where nothing varies: a pattern stands at its average, wear at none. The
  /// Outliner, the plain viewport and exports show this.
  static func typical(_ id: String, _ table: [String: Node], _ memo: inout [String: SIMD3<Float>]) throws -> SIMD3<Float> {
    var visiting = Set<String>()
    return try typical(id, table, &memo, &visiting)
  }

  static let problem = StudioError.invalid("Invalid node graph. Check socket types, links, ranges and cycles.")

  static func typical(
    _ id: String, _ table: [String: Node], _ memo: inout [String: SIMD3<Float>], _ visiting: inout Set<String>
  ) throws -> SIMD3<Float> {
    if let known = memo[id] { return known }
    guard let n = table[id], !n.kind.isSurface, n.kind != .output, visiting.insert(id).inserted else { throw problem }
    let sockets = n.kind.sockets
    guard sockets.needed.allSatisfy({ n.inputs[$0] != nil }),
      n.inputs.keys.allSatisfy({ sockets.needed.contains($0) || sockets.optional.contains($0) }) else { throw problem }
    for (name, v) in n.settings ?? [:] {
      guard let s = n.kind.settings.first(where: { $0.name == name }), s.range.contains(v) else {
        throw StudioError.invalid("\(name) is not a setting of a \(n.kind.rawValue) node, or is out of its range.")
      }
    }
    var inputs = [String: SIMD3<Float>]()
    for (key, child) in n.inputs { inputs[key] = try typical(child, table, &memo, &visiting) }
    func read(_ key: String) -> SIMD3<Float> { inputs[key] ?? .zero }
    let v: SIMD3<Float>
    switch n.kind {
    case .color, .vector: v = n.value
    case .value: v = SIMD3(repeating: n.value.x)
    case .position, .scratches, .corners, .edges: v = .zero
    case .noise, .cells, .brushed: v = SIMD3(repeating: 0.5)
    case .image: v = n.image.map { $0.role == .normal ? .zero : $0.average } ?? SIMD3(repeating: 0.5)
    case .facing: v = SIMD3(repeating: 0.25)
    case .varied: v = SIMD3(repeating: 0.5)
    case .painted: v = n.value
    case .bands: v = SIMD3(repeating: n.settings?["fill"] ?? 0.5)
    case .knurl: v = SIMD3(repeating: 0.4)
    case .weave: v = SIMD3(repeating: 0.6)
    case .driven:
      let limits = n.limits
      v = SIMD3(repeating: min(limits.upperBound, max(limits.lowerBound, n.value.x)))
    case .dot: v = SIMD3(repeating: simd_dot(read("a"), read("b")))
    case .add: v = read("a") + read("b")
    case .subtract: v = read("a") - read("b")
    case .multiply: v = read("a") * read("b")
    case .mix: v = read("a") + (read("b") - read("a")) * read("factor").x
    case .minimum: v = simd_min(read("a"), read("b"))
    case .maximum: v = simd_max(read("a"), read("b"))
    case .power:
      let a = simd_max(read("value"), .zero), e = read("exponent").x
      v = [pow(a.x, e), pow(a.y, e), pow(a.z, e)]
    case .range:
      let from = n.settings?["from"] ?? 0, to = n.settings?["to"] ?? 1
      guard from != to else { throw problem }
      let t = min(1, max(0, (read("value").x - from) / (to - from)))
      v = SIMD3(repeating: t * t * (3 - 2 * t))
    case .ramp:
      guard let stops = n.stops, (2...8).contains(stops.count), stops.allSatisfy({ $0.position.isFinite && $0.color.isFiniteVector }),
        zip(stops, stops.dropFirst()).allSatisfy({ $0.position < $1.position }) else {
        throw StudioError.invalid("A ramp needs 2 to 8 colours in order of position.")
      }
      let t = read("value").x
      var c = stops[0].color
      for (a, b) in zip(stops, stops.dropFirst()) where t > a.position {
        c = a.color + (b.color - a.color) * min(1, (t - a.position) / (b.position - a.position))
      }
      v = c
    case .principled, .output, .emission, .glass: throw problem
    }
    guard v.isFiniteVector else { throw problem }
    visiting.remove(id)
    memo[id] = v
    return v
  }

  /// Check a graph and take its constants into the material. Patterns run in the shader; here they
  /// count with their average.
  public func resolve(_ base: SceneMaterial) throws -> SceneMaterial {
    let invalid = Self.problem
    guard (2...128).contains(nodes.count), Set(nodes.map(\.id)).count == nodes.count,
      nodes.allSatisfy({ !$0.id.isEmpty && $0.value.isFiniteVector && ($0.label?.utf8.count ?? 0) <= 48 }),
      nodes.filter({ $0.kind == .output }).count == 1,
      let output = nodes.first(where: { $0.kind == .output })
    else { throw invalid }
    let table = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
    var memo = [String: SIMD3<Float>]()
    guard output.inputs.count == 1, let key = output.inputs["surface"], let bsdf = table[key], bsdf.kind.isSurface
    else { throw invalid }
    var m = base
    m.graph = self
    if bsdf.kind == .glass { m.transmission = 1 }
    if bsdf.kind == .emission {
      m.emissionStrength = 1
      m.emission = bsdf.value
    }
    let patterned = isPatterned
    for (socket, input) in bsdf.inputs {
      var v = try Self.typical(input, table, &memo)
      let layer = SurfaceLayers.named[socket]
      if patterned && !["strength", "ior", "height", "normal"].contains(socket) {
        v = layer.map { simd_clamp(v, SIMD3(repeating: $0.range.lowerBound), SIMD3(repeating: $0.range.upperBound)) } ?? simd_clamp(v, .zero, .one)
      }
      switch socket {
      case "baseColor": m.baseColor = v
      case "roughness": m.roughness = v.x
      case "metallic": m.metallic = v.x
      case "emission": m.emission = v
      case "strength": m.emissionStrength = v.x
      case "ior": m.ior = v.x
      case "transmission": m.transmission = v.x
      case "transmissionRoughness": m.transmissionRoughness = v.x
      case "coat": m.coat = v.x
      case "coatRoughness": m.coatRoughness = v.x
      case "anisotropy": m.anisotropy = v.x
      case "sheen": m.sheen = v.x
      case "sheenRoughness": m.sheenRoughness = v.x
      case "subsurface": m.subsurface = v.x
      case "height", "normal": break
      case _ where layer != nil: m.layers = m.layers ?? SurfaceLayers(); m.layers![socket] = v
      default: throw invalid
      }
    }
    guard memo.count + 2 == nodes.count, m.isValid else { throw invalid }
    if patterned {
      _ = try SurfaceKey(m)?.program()
      if feedsLayers || m.hasLayers || isVaried { _ = try SurfaceKey(m, layers: true)?.program() }
    }
    return m
  }
}
