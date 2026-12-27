import MetalGraphicsNodes
import simd

/// A node with all that it takes in, as far as it matters for what it gives: where it stands and what it is called does not. Equal traces give equal hair.
struct GroomTrace: Equatable, Sendable {
  let kind: GroomNodeKind
  let settings: [String: WiredValue]
  let picture: GroomPicture?
  let curves: GroomCurves?
  let inputs: [String: GroomTrace]

  /// The graph must be a sound one: without circles.
  init(_ node: GroomNode, in graph: GroomGraph, pictures: [String: GroomPicture], curves: [String: GroomCurves]) throws {
    kind = node.kind
    settings = node.settings
    var inputs = [String: GroomTrace]()
    for input in node.kind.definition.inputs {
      if let from = graph.giver(of: node.id, input.name) { inputs[input.name] = try GroomTrace(from, in: graph, pictures: pictures, curves: curves) }
    }
    self.inputs = inputs
    if node.kind == .picture, case .text(let name) = node.value("picture"), !name.isEmpty {
      guard let known = pictures[name] else { throw HairError("The groom has no picture \"\(name)\".") }
      picture = known
    } else {
      picture = nil
    }
    if node.kind == .guideCurves {
      guard case .text(let name) = node.value("set"), !name.isEmpty else { throw HairError("\"\(node.kind.definition.title)\" needs the name of a set of curves.") }
      guard let known = curves[name] else { throw HairError("The groom has no guide curves \"\(name)\".") }
      self.curves = known
    } else {
      self.curves = nil
    }
  }

  private func value(_ name: String) -> WiredValue { settings[name] ?? kind.definition.settings.first { $0.name == name }!.standard }
  func number(_ name: String) -> Float {
    guard case .number(let x) = value(name) else { return 0 }
    return Float(x)
  }
  func whole(_ name: String) -> Int { Int(number(name)) }
  func flag(_ name: String) -> Bool { value(name) == .flag(true) }
  var seed: UInt32 { UInt32(whole("seed")) }
  func vector(_ name: String) -> SIMD3<Float> {
    guard case .vector(let v) = value(name) else { return .zero }
    return SIMD3<Float>(v)
  }
  /// Two points are six numbers, and a single one reads as a vector.
  func places(_ name: String) -> [SIMD3<Float>] {
    guard case .numbers(let all) = value(name) else { return [] }
    return stride(from: 0, to: all.count - 2, by: 3).map { SIMD3(Float(all[$0]), Float(all[$0 + 1]), Float(all[$0 + 2])) }
  }
}

/// What was worked out for some orders, the last few of them.
struct Kept<Key: Equatable, Value> {
  private var all = [(key: Key, value: Value)]()
  private let most: Int
  init(_ most: Int = 6) { self.most = most }
  mutating func callAsFunction(_ key: Key, _ make: () throws -> Value) rethrows -> Value {
    if let i = all.firstIndex(where: { $0.key == key }) {
      all.append(all.remove(at: i))
    } else {
      let new = try make()
      if all.count >= most { all.removeFirst() }
      all.append((key, new))
    }
    return all.last!.value
  }
}
