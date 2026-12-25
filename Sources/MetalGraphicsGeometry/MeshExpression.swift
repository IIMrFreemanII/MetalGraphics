import Dispatch
import Foundation
import MetalGraphicsNodes
import simd

/// One number of an element, worked out from numbers before it. Vectors are three of these, so every step is a plain loop.
struct ExpressionStep: Hashable {
  /// The signs between two values.
  enum Pair: UInt8 { case or, and, equal, notEqual, less, greater, atMost, atLeast, add, subtract, multiply, divide, remainder }
  enum Work: Hashable {
    case constant(UInt32), given(Int), pair(Pair)
    case not, choose
    case abs, floor, ceil, sqrt, sin, cos, tan, asin, acos, atan2, exp, log, power, least, most
    /// By the identity of the element and a seed.
    case random
    case noise
  }
  let work: Work
  var a: Int32 = -1, b: Int32 = -1, c: Int32 = -1, d: Int32 = -1
}

/// The elements of a mesh as an expression sees them.
struct ExpressionGround {
  let mesh: PolyMesh, domain: PolyDomain, topology: PolyTopology
  let count: Int

  init(_ mesh: PolyMesh, _ domain: PolyDomain, _ topology: PolyTopology) {
    self.mesh = mesh
    self.domain = domain
    self.topology = topology
    count = mesh.count(of: domain, topology)
  }

  /// Names that every mesh has.
  static let names = ["position", "normal", "number", "count", "pi"]

  var known: [String] { Self.names + mesh.columns.keys.sorted() + mesh.groups.keys.sorted() }

  /// The identity of each element: the same after steps that leave it alone.
  func identities() -> [UInt64] {
    switch domain {
    case .point: mesh.pointIDs
    case .edge: topology.edges.map { PolyID.edge(mesh.pointIDs[Int($0.x)], mesh.pointIDs[Int($0.y)]) }
    case .face: mesh.faceIDs
    case .corner: mesh.corners.indices.map { PolyID.edge(mesh.pointIDs[Int(mesh.corners[$0])], mesh.faceIDs[Int(topology.faceOf[$0])] ^ 0xC0) }
    }
  }

  /// Three lists of numbers, one for each axis.
  func lanes(_ vectors: [SIMD3<Float>]) -> [[Float]] { (0..<3).map { axis in vectors.map { $0[axis] } } }

  /// What a name stands for: one list of numbers or three; nil when the mesh has no such thing.
  func values(_ name: String) -> [[Float]]? {
    switch name {
    case "position": return lanes(mesh.places(domain, topology))
    case "normal": return lanes(mesh.normals(domain, topology))
    case "number": return [(0..<count).map(Float.init)]
    default: break
    }
    if let column = mesh.columns[name] {
      let values = mesh.values(of: column, on: domain, topology), width = column.kind.width
      var lanes = (0..<width).map { k in stride(from: k, to: values.count, by: width).map { values[$0] } }
      if width == 2 { lanes.append(Array(repeating: 0, count: count)) }
      return lanes
    }
    if let group = mesh.groups[name] { return [group.to(domain, in: mesh, topology).members.map { $0 ? 1 : 0 }] }
    return nil
  }
}

/// An expression, ready to work on the elements of one mesh.
struct MeshExpression {
  /// A number is one step, a vector three.
  private typealias Slots = [Int32]
  private let ground: ExpressionGround
  private var steps: [ExpressionStep] = [], places: [ExpressionStep: Int32] = [:]
  private var given: [[Float]] = [], names: [String: Slots] = [:]
  private var result: Slots = []
  private static let mostSteps = 6000

  init(_ text: String, _ ground: ExpressionGround) throws {
    self.ground = ground
    result = try make(try ExpressionReader.read(text))
  }

  /// What it gives: one number, or three, for each element.
  var isVector: Bool { result.count == 3 }

  // MARK: From the tree to steps

  private mutating func step(_ work: ExpressionStep.Work, _ a: Int32 = -1, _ b: Int32 = -1, _ c: Int32 = -1, _ d: Int32 = -1) -> Int32 {
    let step = ExpressionStep(work: work, a: a, b: b, c: c, d: d)
    if let old = places[step] { return old }
    steps.append(step)
    places[step] = Int32(steps.count - 1)
    return Int32(steps.count - 1)
  }
  private mutating func constant(_ value: Float) -> Int32 { step(.constant(value.bitPattern)) }
  private mutating func pair(_ pair: ExpressionStep.Pair, _ a: Int32, _ b: Int32) -> Int32 { step(.pair(pair), a, b) }

  /// Both as wide as the wider one.
  private func even(_ parts: [Slots]) -> [Slots] {
    let width = parts.map(\.count).max() ?? 1
    return parts.map { $0.count == width ? $0 : Array(repeating: $0[0], count: width) }
  }
  private mutating func dot(_ a: Slots, _ b: Slots) -> Int32 {
    var sum = pair(.multiply, a[0], b[0])
    for i in 1..<3 { sum = pair(.add, sum, pair(.multiply, a[i], b[i])) }
    return sum
  }
  private mutating func clamped(_ x: Int32, _ low: Int32, _ high: Int32) -> Int32 { step(.least, step(.most, x, low), high) }

  private mutating func make(_ tree: ExpressionTree) throws -> Slots {
    guard steps.count < Self.mostSteps else { throw ExpressionFault(message: "This is too much work for one expression.", letter: 1) }
    switch tree {
    case .number(let number): return [constant(number)]
    case .name(let name, let at): return try find(name, at)
    case .part(let tree, let name, let at): return try part(try make(tree), name, at)
    case .minus(let tree):
      let zero = constant(0)
      return try make(tree).map { pair(.subtract, zero, $0) }
    case .not(let tree): return [step(.not, try number(tree, "\"!\"", 1))]
    case .pair(let sign, let left, let right, let at):
      let sides = even([try make(left), try make(right)])
      if sides[0].count == 3 {
        switch sign {
        case .add, .subtract, .multiply, .divide, .remainder: break
        default: throw ExpressionFault(message: "Only numbers can be compared; take .x, .y or .z, or length(…).", letter: at)
        }
      }
      return (0..<sides[0].count).map { pair(sign, sides[0][$0], sides[1][$0]) }
    case .choose(let condition, let yes, let no, let at):
      let test = try number(condition, "What stands before \"?\"", at)
      let sides = even([try make(yes), try make(no)])
      return (0..<sides[0].count).map { step(.choose, test, sides[0][$0], sides[1][$0]) }
    case .call(let name, let trees, let at): return try call(name, trees, at)
    }
  }

  private mutating func number(_ tree: ExpressionTree, _ what: String, _ at: Int) throws -> Int32 {
    let slots = try make(tree)
    guard slots.count == 1 else { throw ExpressionFault(message: "\(what) needs a number, not a vector.", letter: at) }
    return slots[0]
  }

  private func part(_ slots: Slots, _ name: String, _ at: Int) throws -> Slots {
    var slots = slots
    for word in name.split(separator: ".") {
      guard slots.count == 3 else { throw ExpressionFault(message: "A number has no \".\(word)\".", letter: at) }
      guard let k = ["x": 0, "y": 1, "z": 2][word] else { throw ExpressionFault(message: "A vector has .x, .y and .z, no \".\(word)\".", letter: at) }
      slots = [slots[k]]
    }
    return slots
  }

  private mutating func find(_ name: String, _ at: Int) throws -> Slots {
    if name == "pi" { return [constant(.pi)] }
    if name == "count" { return [constant(Float(ground.count))] }
    // "corner.uv.x": the longest that is a name, and parts of it.
    var words = name.split(separator: "."), rest = [Substring]()
    while !words.isEmpty {
      let short = words.joined(separator: ".")
      if let slots = names[short] ?? load(short) { return try part(slots, rest.joined(separator: "."), at) }
      rest.insert(words.removeLast(), at: 0)
    }
    if Self.functions[name] != nil { throw ExpressionFault(message: "\"\(name)\" needs brackets: \(name)(…).", letter: at) }
    throw ExpressionFault(message: "There is no \"\(name)\" here.\(Self.hint(name, among: ground.known + Self.functions.keys.sorted()))", letter: at)
  }

  private mutating func load(_ name: String) -> Slots? {
    guard let lanes = ground.values(name) else { return nil }
    let slots = lanes.map { lane -> Int32 in
      given.append(lane)
      return step(.given(given.count - 1))
    }
    names[name] = slots
    return slots
  }

  /// How many values each takes.
  static let functions: [String: ClosedRange<Int>] = [
    "sin": 1...1, "cos": 1...1, "tan": 1...1, "asin": 1...1, "acos": 1...1, "atan2": 2...2, "wave": 1...1, "exp": 1...1, "log": 1...1,
    "abs": 1...1, "floor": 1...1, "ceil": 1...1, "round": 1...1, "fract": 1...1, "sign": 1...1, "sqrt": 1...1, "pow": 2...2,
    "min": 2...8, "max": 2...8, "clamp": 1...3, "mix": 3...3, "smoothstep": 3...3, "fit": 5...5,
    "length": 1...1, "distance": 2...2, "dot": 2...2, "cross": 2...2, "normalize": 1...1, "vector": 1...3,
    "random": 0...1, "noise": 1...2,
  ]

  private mutating func call(_ name: String, _ trees: [ExpressionTree], _ at: Int) throws -> Slots {
    guard let range = Self.functions[name] else {
      if ground.known.contains(name) { throw ExpressionFault(message: "\"\(name)\" is a value and takes no brackets.", letter: at) }
      throw ExpressionFault(message: "There is no \"\(name)\" here.\(Self.hint(name, among: Self.functions.keys.sorted()))", letter: at)
    }
    guard range.contains(trees.count) else {
      let many = range.lowerBound == range.upperBound ? "\(range.lowerBound)" : "\(range.lowerBound) to \(range.upperBound)"
      throw ExpressionFault(message: "\"\(name)\" takes \(many) \(many == "1" ? "value" : "values"), not \(trees.count).", letter: at)
    }
    var parts = [Slots]()
    for tree in trees { parts.append(try make(tree)) }
    func numbers() throws -> Slots {
      for part in parts where part.count != 1 { throw ExpressionFault(message: "\"\(name)\" takes numbers, not vectors.", letter: at) }
      return parts.map { $0[0] }
    }
    func vectors(_ count: Int) throws {
      for part in parts.prefix(count) where part.count != 3 { throw ExpressionFault(message: "\"\(name)\" takes a vector, such as position.", letter: at) }
    }
    /// The same for each of the three numbers of a vector.
    func each(_ work: (inout Self, [Int32]) -> Int32) -> Slots {
      let sides = even(parts)
      return (0..<sides[0].count).map { k in work(&self, sides.map { $0[k] }) }
    }
    switch name {
    case "sin": return each { $0.step(.sin, $1[0]) }
    case "cos": return each { $0.step(.cos, $1[0]) }
    case "tan": return each { $0.step(.tan, $1[0]) }
    case "asin": return each { $0.step(.asin, $1[0]) }
    case "acos": return each { $0.step(.acos, $1[0]) }
    case "exp": return each { $0.step(.exp, $1[0]) }
    case "log": return each { $0.step(.log, $1[0]) }
    case "abs": return each { $0.step(.abs, $1[0]) }
    case "floor": return each { $0.step(.floor, $1[0]) }
    case "ceil": return each { $0.step(.ceil, $1[0]) }
    case "sqrt": return each { $0.step(.sqrt, $1[0]) }
    case "round": return each { let half = $0.constant(0.5); return $0.step(.floor, $0.pair(.add, $1[0], half)) }
    case "fract": return each { $0.pair(.subtract, $1[0], $0.step(.floor, $1[0])) }
    case "sign": return each { let zero = $0.constant(0); return $0.pair(.subtract, $0.pair(.greater, $1[0], zero), $0.pair(.less, $1[0], zero)) }
    case "wave": return each { let turn = $0.constant(2 * .pi); return $0.step(.sin, $0.pair(.multiply, $1[0], turn)) }
    case "atan2": return each { $0.step(.atan2, $1[0], $1[1]) }
    case "pow": return each { $0.step(.power, $1[0], $1[1]) }
    case "min": return each { made, x in x.dropFirst().reduce(x[0]) { made.step(.least, $0, $1) } }
    case "max": return each { made, x in x.dropFirst().reduce(x[0]) { made.step(.most, $0, $1) } }
    case "clamp":
      guard parts.count != 2 else { throw ExpressionFault(message: "\"clamp\" takes one value, or a value, the least and the most.", letter: at) }
      return each { let low = $1.count > 1 ? $1[1] : $0.constant(0), high = $1.count > 1 ? $1[2] : $0.constant(1); return $0.clamped($1[0], low, high) }
    case "mix": return each { $0.pair(.add, $1[0], $0.pair(.multiply, $0.pair(.subtract, $1[1], $1[0]), $1[2])) }
    case "smoothstep":
      return each { made, x in
        let zero = made.constant(0), one = made.constant(1), two = made.constant(2), three = made.constant(3)
        let t = made.clamped(made.pair(.divide, made.pair(.subtract, x[2], x[0]), made.pair(.subtract, x[1], x[0])), zero, one)
        return made.pair(.multiply, made.pair(.multiply, t, t), made.pair(.subtract, three, made.pair(.multiply, two, t)))
      }
    case "fit":
      return each { made, x in
        let zero = made.constant(0), one = made.constant(1)
        let t = made.clamped(made.pair(.divide, made.pair(.subtract, x[0], x[1]), made.pair(.subtract, x[2], x[1])), zero, one)
        return made.pair(.add, x[3], made.pair(.multiply, made.pair(.subtract, x[4], x[3]), t))
      }
    case "length":
      try vectors(1)
      return [step(.sqrt, dot(parts[0], parts[0]))]
    case "distance":
      try vectors(2)
      let way = (0..<3).map { pair(.subtract, parts[0][$0], parts[1][$0]) }
      return [step(.sqrt, dot(way, way))]
    case "dot":
      try vectors(2)
      return [dot(parts[0], parts[1])]
    case "cross":
      try vectors(2)
      let (a, b) = (parts[0], parts[1])
      return (0..<3).map { k in
        let i = (k + 1) % 3, j = (k + 2) % 3
        return pair(.subtract, pair(.multiply, a[i], b[j]), pair(.multiply, a[j], b[i]))
      }
    case "normalize":
      try vectors(1)
      // A vector without length stays as it is.
      let length = step(.most, step(.sqrt, dot(parts[0], parts[0])), constant(1e-20))
      return parts[0].map { pair(.divide, $0, length) }
    case "vector":
      let slots = try numbers()
      guard slots.count != 2 else { throw ExpressionFault(message: "\"vector\" takes three numbers, or one for all three.", letter: at) }
      return slots.count == 1 ? [slots[0], slots[0], slots[0]] : slots
    case "random": return [step(.random, try numbers().first ?? constant(0))]
    default:  // noise
      try vectors(1)
      guard parts.count < 2 || parts[1].count == 1 else { throw ExpressionFault(message: "The seed of \"noise\" is a number.", letter: at) }
      return [step(.noise, parts[0][0], parts[0][1], parts[0][2], parts.count > 1 ? parts[1][0] : constant(0))]
    }
  }

  private static func hint(_ name: String, among names: [String]) -> String {
    /// How many letters have to change.
    func far(_ a: [Character], _ b: [Character]) -> Int {
      var row = Array(0...b.count)
      for i in a.indices {
        var last = row[0]
        row[0] = i + 1
        for j in b.indices {
          let next = min(row[j] + 1, row[j + 1] + 1, last + (a[i] == b[j] ? 0 : 1))
          last = row[j + 1]
          row[j + 1] = next
        }
      }
      return row[b.count]
    }
    let word = Array(name.lowercased().prefix(40))
    let best = names.map { ($0, far(word, Array($0.lowercased()))) }.min { $0.1 < $1.1 }
    guard let best, best.1 <= max(1, min(3, word.count / 2)) else { return "" }
    return " Did you mean \"\(best.0)\"?"
  }

  // MARK: The work

  /// The values of all elements, one after another: one number each, or three. The same however many threads take part.
  func work(goOn: () throws -> Void = {}) throws -> [Float] {
    let count = ground.count, width = result.count, block = 512
    var out = [Float](repeating: 0, count: count * width)
    let identities = steps.contains { $0.work == .random } ? ground.identities() : []
    let blocks = (count + block - 1) / block, chunk = 64
    var at = 0
    while at < blocks {
      try goOn()
      let end = min(at + chunk, blocks), start = at
      let parts = min(end - start, 8)
      out.withUnsafeMutableBufferPointer { out in
        nonisolated(unsafe) let out = out
        DispatchQueue.concurrentPerform(iterations: parts) { part in
          var room = [Float](repeating: 0, count: steps.count * block)
          room.withUnsafeMutableBufferPointer { room in
            for b in stride(from: start + part, to: end, by: parts) {
              let first = b * block, many = min(block, count - first)
              run(room, first, many, block, identities)
              for (k, slot) in result.enumerated() {
                let from = Int(slot) * block
                for i in 0..<many { out[(first + i) * width + k] = room[from + i] }
              }
            }
          }
        }
      }
      at = end
    }
    if let bad = out.firstIndex(where: { !$0.isFinite }) {
      throw GeometryFault("This gives no number at \(ground.domain.rawValue) \(bad / width): it divides by 0, or takes a root or logarithm of nothing.")
    }
    return out
  }

  private func run(_ room: UnsafeMutableBufferPointer<Float>, _ first: Int, _ many: Int, _ block: Int, _ identities: [UInt64]) {
    for (s, step) in steps.enumerated() {
      let to = room.baseAddress! + s * block
      func slot(_ i: Int32) -> UnsafeMutablePointer<Float> { room.baseAddress! + Int(max(i, 0)) * block }
      let a = slot(step.a), b = slot(step.b), c = slot(step.c), d = slot(step.d)
      switch step.work {
      case .constant(let bits): let value = Float(bitPattern: bits); for i in 0..<many { to[i] = value }
      case .given(let lane): given[lane].withUnsafeBufferPointer { lane in for i in 0..<many { to[i] = lane[first + i] } }
      case .pair(let sign):
        switch sign {
        case .add: for i in 0..<many { to[i] = a[i] + b[i] }
        case .subtract: for i in 0..<many { to[i] = a[i] - b[i] }
        case .multiply: for i in 0..<many { to[i] = a[i] * b[i] }
        case .divide: for i in 0..<many { to[i] = a[i] / b[i] }
        // What is left has the sign of the divisor, so a pattern goes on evenly through 0.
        case .remainder: for i in 0..<many { to[i] = a[i] - b[i] * (a[i] / b[i]).rounded(.down) }
        case .or: for i in 0..<many { to[i] = a[i] != 0 || b[i] != 0 ? 1 : 0 }
        case .and: for i in 0..<many { to[i] = a[i] != 0 && b[i] != 0 ? 1 : 0 }
        case .equal: for i in 0..<many { to[i] = a[i] == b[i] ? 1 : 0 }
        case .notEqual: for i in 0..<many { to[i] = a[i] != b[i] ? 1 : 0 }
        case .less: for i in 0..<many { to[i] = a[i] < b[i] ? 1 : 0 }
        case .greater: for i in 0..<many { to[i] = a[i] > b[i] ? 1 : 0 }
        case .atMost: for i in 0..<many { to[i] = a[i] <= b[i] ? 1 : 0 }
        case .atLeast: for i in 0..<many { to[i] = a[i] >= b[i] ? 1 : 0 }
        }
      case .not: for i in 0..<many { to[i] = a[i] == 0 ? 1 : 0 }
      case .choose: for i in 0..<many { to[i] = a[i] != 0 ? b[i] : c[i] }
      case .abs: for i in 0..<many { to[i] = Swift.abs(a[i]) }
      case .floor: for i in 0..<many { to[i] = a[i].rounded(.down) }
      case .ceil: for i in 0..<many { to[i] = a[i].rounded(.up) }
      case .sqrt: for i in 0..<many { to[i] = a[i].squareRoot() }
      case .least: for i in 0..<many { to[i] = b[i] < a[i] ? b[i] : a[i] }
      case .most: for i in 0..<many { to[i] = b[i] > a[i] ? b[i] : a[i] }
      case .sin: for i in 0..<many { to[i] = sinf(a[i]) }
      case .cos: for i in 0..<many { to[i] = cosf(a[i]) }
      case .tan: for i in 0..<many { to[i] = tanf(a[i]) }
      case .asin: for i in 0..<many { to[i] = asinf(a[i]) }
      case .acos: for i in 0..<many { to[i] = acosf(a[i]) }
      case .atan2: for i in 0..<many { to[i] = atan2f(a[i], b[i]) }
      case .exp: for i in 0..<many { to[i] = expf(a[i]) }
      case .log: for i in 0..<many { to[i] = logf(a[i]) }
      case .power: for i in 0..<many { to[i] = powf(a[i], b[i]) }
      case .random:
        for i in 0..<many {
          let bits = PolyID.spread(identities[first + i] ^ PolyID.spread(UInt64((a[i] == 0 ? 0 : a[i]).bitPattern) ^ 0xE1))
          to[i] = Float(bits >> 40) / Float(1 << 24)
        }
      case .noise:
        for i in 0..<many {
          // Far out it is no number any more, and says so.
          let p = SIMD3<Double>(Double(a[i]), Double(b[i]), Double(c[i]))
          guard Swift.abs(p.x) < 1e15, Swift.abs(p.y) < 1e15, Swift.abs(p.z) < 1e15 else { to[i] = .nan; continue }
          to[i] = Float(PolyMesh.gradientNoise(p, PolyID.spread(UInt64((d[i] == 0 ? 0 : d[i]).bitPattern))))
        }
      }
    }
  }
}

extension MeshExpression {
  /// Whether the text can be read at all; names are looked up only with a mesh.
  static func check(_ text: String) throws { _ = try ExpressionReader.read(text) }
}

// MARK: Values on a mesh

extension PolyMesh {
  public func count(of domain: PolyDomain, _ topology: @autoclosure () -> PolyTopology) -> Int {
    switch domain { case .point: pointCount; case .edge: topology().edges.count; case .face: faceCount; case .corner: corners.count }
  }

  /// Where each element is: an edge at its middle, a face at the middle of its corners.
  public func places(_ domain: PolyDomain, _ topology: @autoclosure () -> PolyTopology) -> [SIMD3<Float>] {
    switch domain {
    case .point: positions
    case .edge: topology().edges.map { (positions[Int($0.x)] + positions[Int($0.y)]) / 2 }
    case .face: (0..<faceCount).map(center)
    case .corner: corners.map { positions[Int($0)] }
    }
  }

  /// The way out of the surface at each element; a corner has that of its face.
  public func normals(_ domain: PolyDomain, _ topology: @autoclosure () -> PolyTopology) -> [SIMD3<Float>] {
    func whole(_ v: SIMD3<Float>) -> SIMD3<Float> { let l = simd_length(v); return l > 0 ? v / l : .zero }
    if domain == .point { return pointNormals() }
    let faces = (0..<faceCount).map { whole(areaVector($0)) }
    if domain == .face { return faces }
    let topology = topology()
    if domain == .corner { return topology.faceOf.map { faces[Int($0)] } }
    var sum = [SIMD3<Float>](repeating: .zero, count: topology.edges.count)
    for c in corners.indices { sum[Int(topology.edgeOf[c])] += faces[Int(topology.faceOf[c])] }
    return sum.map(whole)
  }

  /// The values of a column on other elements: the mean of those that touch, 0 where none does.
  public func values(of column: PolyColumn, on domain: PolyDomain, _ topology: @autoclosure () -> PolyTopology) -> [Float] {
    guard column.domain != domain else { return column.values }
    let topology = topology(), width = column.kind.width, count = count(of: domain, topology)
    var sum = [Float](repeating: 0, count: count * width), many = [Float](repeating: 0, count: count)
    func add(_ to: Int, _ from: Int) {
      for k in 0..<width { sum[to * width + k] += column.values[from * width + k] }
      many[to] += 1
    }
    /// The elements of a domain at a corner: an edge is at both its ends.
    func each(_ domain: PolyDomain, _ c: Int, _ found: (Int) -> Void) {
      switch domain {
      case .point: found(Int(corners[c]))
      case .face: found(Int(topology.faceOf[c]))
      case .corner: found(c)
      case .edge: found(Int(topology.edgeOf[c]))
      }
    }
    switch (column.domain, domain) {
    case (.point, .edge):
      for (e, edge) in topology.edges.enumerated() { add(e, Int(edge.x)); add(e, Int(edge.y)) }
    case (.edge, .point):
      for (e, edge) in topology.edges.enumerated() { add(Int(edge.x), e); add(Int(edge.y), e) }
    case (.corner, .edge):
      for c in corners.indices { add(Int(topology.edgeOf[c]), c); add(Int(topology.edgeOf[c]), Int(topology.next[c])) }
    default:
      for c in corners.indices { each(column.domain, c) { from in each(domain, c) { to in add(to, from) } } }
    }
    for i in 0..<count where many[i] > 1 { for k in 0..<width { sum[i * width + k] /= many[i] } }
    return sum
  }
}

extension PolyMesh {
  /// One row of numbers of the mesh by its name: a column, `position`, `normal`, a group (0 and 1), or a part of these such as `position.y`.
  public func numbers(_ name: String) throws -> PolyColumn {
    var words = name.split(separator: ".").map(String.init), part: Int?
    if columns[name] == nil, groups[name] == nil, let last = words.last, let k = ["x": 0, "y": 1, "z": 2][last] { part = k; words.removeLast() }
    let short = words.joined(separator: "."), topology = PolyTopology(self)
    let column: PolyColumn
    if let known = columns[short] {
      column = known
    } else if let group = groups[short] {
      column = PolyColumn(group.domain, .number, group.members.map { $0 ? 1 : 0 })
    } else if short == "position" || short == "normal" {
      column = PolyColumn(.point, .vector, (short == "position" ? positions : normals(.point, topology)).flatMap { [$0.x, $0.y, $0.z] })
    } else {
      throw GeometryFault("The mesh has no values \"\(name)\".")
    }
    if column.kind == .number, part == nil { return column }
    guard let part, part < column.kind.width else { throw GeometryFault("\"\(short)\" is not one number; say which, such as \(short).x.") }
    return PolyColumn(column.domain, .number, stride(from: part, to: column.values.count, by: column.kind.width).map { column.values[$0] })
  }

  /// The mesh with a picture's place at every corner that says how large a value is there, from left (the least of `range`) to right:
  /// drawn with a picture of colours it shows the values.
  public func painted(_ column: PolyColumn, over range: ClosedRange<Float>) -> PolyMesh {
    let values = values(of: column, on: .corner, PolyTopology(self)), size = range.upperBound - range.lowerBound
    var out = self
    out.columns[Self.uv] = PolyColumn(.corner, .pair, values.flatMap { [size > 0 ? 0.002 + 0.996 * min(1, max(0, ($0 - range.lowerBound) / size)) : 0.5, 0.5] })
    return out
  }
}
