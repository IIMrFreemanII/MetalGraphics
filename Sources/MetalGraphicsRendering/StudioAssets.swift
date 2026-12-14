import Foundation
import simd

public enum StudioError: LocalizedError {
  case invalid(String)
  public var errorDescription: String? {
    if case .invalid(let s) = self { return s }
    return nil
  }
}

/// Embedded, indexed triangle data. Edits create a new immutable version.
public struct SceneMesh: Codable, Equatable, Sendable {
  public let id: UUID
  public let positions: [SIMD3<Float>]
  public let normals: [SIMD3<Float>]
  public let uv: [SIMD2<Float>]
  public let indices: [UInt32]
  public let copies: PointCloud?
  public init(
    positions: [SIMD3<Float>], normals: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = [],
    indices: [UInt32], copies: PointCloud? = nil
  ) throws {
    id = UUID()
    self.positions = positions
    self.indices = indices
    self.copies = copies
    self.uv = uv.isEmpty ? Array(repeating: .zero, count: positions.count) : uv
    guard !positions.isEmpty, !indices.isEmpty, indices.count % 3 == 0,
      indices.allSatisfy({ Int($0) < positions.count })
    else { throw StudioError.invalid("Invalid triangle indices.") }
    if normals.isEmpty {
      var ns = [SIMD3<Float>](repeating: .zero, count: positions.count)
      for i in stride(from: 0, to: indices.count, by: 3) {
        let a = Int(indices[i])
        let b = Int(indices[i + 1])
        let c = Int(indices[i + 2])
        let n = cross(positions[b] - positions[a], positions[c] - positions[a])
        ns[a] += n
        ns[b] += n
        ns[c] += n
      }
      self.normals = ns.map { length_squared($0) > 0 ? normalize($0) : [0, 1, 0] }
    } else {
      self.normals = normals
    }
    try validate()
  }

  func validate() throws {
    try copies?.validate()
    guard !positions.isEmpty, !indices.isEmpty, indices.count % 3 == 0,
      uv.count == positions.count, normals.count == positions.count,
      indices.allSatisfy({ Int($0) < positions.count }),
      positions.allSatisfy(\.isFiniteVector),
      normals.allSatisfy({ $0.isFiniteVector && length_squared($0) > 0 }),
      uv.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
    else { throw StudioError.invalid("Malformed indexed mesh.") }
  }

  public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
    let base = localBounds
    guard let copies else { return base }
    switch copies {
    case .grid: return (base.min + copies[0], base.max + copies[copies.count - 1])
    case .points(let points):
      let lo = points.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
      let hi = points.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
      return (base.min + lo, base.max + hi)
    }
  }

  private var localBounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
    positions.reduce((SIMD3<Float>(repeating: .infinity), SIMD3<Float>(repeating: -.infinity))) {
      (simd_min($0.0, $1), simd_max($0.1, $1))
    }
  }

  func hit(_ o: SIMD3<Float>, _ d: SIMD3<Float>) -> Float? {
    guard let copies else { return hitPrototype(o, d) }
    let box = localBounds
    var nearest = Float.infinity
    for i in 0..<copies.count {
      let origin = o - copies[i]
      let a = (box.min - origin) / d
      let b = (box.max - origin) / d
      if simd_min(a, b).max() > min(simd_max(a, b).min(), nearest) || simd_max(a, b).min() < 0 {
        continue
      }
      if let t = hitPrototype(origin, d) { nearest = min(t, nearest) }
    }
    return nearest.isFinite ? nearest : nil
  }

  private func hitPrototype(_ o: SIMD3<Float>, _ d: SIMD3<Float>) -> Float? {
    var closest = Float.infinity
    for i in stride(from: 0, to: indices.count, by: 3) {
      let a = positions[Int(indices[i])]
      let e = positions[Int(indices[i + 1])] - a
      let f = positions[Int(indices[i + 2])] - a
      let p = cross(d, f)
      let det = dot(p, e)
      if abs(det) < 1e-10 { continue }
      let t = o - a
      let u = dot(t, p) / det
      if u < 0 || u > 1 { continue }
      let q = cross(t, e)
      let v = dot(d, q) / det
      let distance = dot(f, q) / det
      if v >= 0 && u + v <= 1 && distance >= 0 { closest = min(distance, closest) }
    }
    return closest.isFinite ? closest : nil
  }
}

/// Scene-linear RGBA half pixels. Color and data maps are decoded separately on import.
public struct SceneImage: Codable, Equatable, Sendable {
  public let id: UUID
  public let width, height: Int
  public let pixels: Data
  public init(width: Int, height: Int, pixels: Data) throws {
    self.id = UUID()
    self.width = width
    self.height = height
    self.pixels = pixels
    guard valid else { throw StudioError.invalid("Invalid image data.") }
  }
  var valid: Bool {
    (1...16384).contains(width) && (1...16384).contains(height)
      && pixels.count == width * height * 8
  }
}

public struct StudioWorld: Codable, Equatable, Sendable {
  public var image: SceneImage?
  public var strength: Float
  public var rotation: Float
  public init(image: SceneImage? = nil, strength: Float = 1, rotation: Float = 0) {
    self.image = image
    self.strength = strength
    self.rotation = rotation
  }
}

public struct MaterialGraph: Codable, Sendable, Equatable {
  public struct Node: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
      case color, value, multiply, mix, principled, output, emission, glass
    }
    public var id: String
    public var kind: Kind
    public var inputs: [String: String]
    public var value: SIMD3<Float>
    public init(
      _ id: String, _ kind: Kind, value: SIMD3<Float> = .zero, inputs: [String: String] = [:]
    ) {
      self.id = id
      self.kind = kind
      self.value = value
      self.inputs = inputs
    }
  }
  public var nodes: [Node]
  public init(nodes: [Node]) { self.nodes = nodes }

  /// Compile constant subgraphs once during an edit. Both pipelines consume the resolved surface.
  public func resolve(_ base: SceneMaterial) throws -> SceneMaterial {
    let invalid = StudioError.invalid(
      "Invalid node graph. Check socket types, links, ranges and cycles.")
    guard (2...128).contains(nodes.count), Set(nodes.map(\.id)).count == nodes.count,
      nodes.allSatisfy({ !$0.id.isEmpty && $0.value.isFiniteVector }),
      nodes.filter({ $0.kind == .output }).count == 1,
      let output = nodes.first(where: { $0.kind == .output })
    else { throw invalid }
    let table = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
    var visiting = Set<String>()
    var memo = [String: SIMD3<Float>]()
    func evaluate(_ id: String) throws -> SIMD3<Float> {
      if let result = memo[id] { return result }
      guard let n = table[id], visiting.insert(id).inserted else { throw invalid }
      func read(_ socket: String) throws -> SIMD3<Float> {
        guard let child = n.inputs[socket] else { throw invalid }
        return try evaluate(child)
      }
      let v: SIMD3<Float>
      switch n.kind {
      case .color, .value:
        guard n.inputs.isEmpty else { throw invalid }
        v = n.kind == .color ? n.value : SIMD3(repeating: n.value.x)
      case .multiply:
        guard n.inputs.count == 2 else { throw invalid }
        v = try read("a") * read("b")
      case .mix:
        guard n.inputs.count == 3 else { throw invalid }
        let a = try read("a")
        v = try a + (read("b") - a) * read("factor").x
      default: throw invalid
      }
      guard v.isFiniteVector else { throw invalid }
      visiting.remove(id)
      memo[id] = v
      return v
    }
    guard output.inputs.count == 1, let key = output.inputs["surface"], let bsdf = table[key],
      [.principled, .glass, .emission].contains(bsdf.kind)
    else { throw invalid }
    var m = base
    m.graph = self
    if bsdf.kind == .glass { m.transmission = 1 }
    if bsdf.kind == .emission {
      m.emissionStrength = 1
      m.emission = bsdf.value
    }
    for (socket, input) in bsdf.inputs {
      let v = try evaluate(input)
      switch socket {
      case "baseColor": m.baseColor = v
      case "roughness": m.roughness = v.x
      case "metallic": m.metallic = v.x
      case "emission": m.emission = v
      case "strength": m.emissionStrength = v.x
      case "ior": m.ior = v.x
      case "transmission": m.transmission = v.x
      default: throw invalid
      }
    }
    guard memo.count + 2 == nodes.count, m.isValid else { throw invalid }
    return m
  }
}
