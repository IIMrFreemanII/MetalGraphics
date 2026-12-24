import Foundation
import MetalGraphicsPhysics
import simd

public enum KernelDomain { case point, corner, edge, face }
@attached(peer, names: suffixed(Kernel))
public macro GeometryKernel(_ domain: KernelDomain) =
  #externalMacro(module: "GeometryKernelPlugin", type: "GeometryMacro")

@GeometryKernel(.point)
public func bulge(_ p: inout KernelPoint, _ u: KernelControls) {
  let offset = p[.activation] * u.amount
  p.position = p.restPosition + p.restNormal * offset
}

/// A typed view is resolved once per operator. Constant defaults allocate no array.
public enum Column<T: Sendable>: Sendable {
  case constant(T)
  case dense([T])
  public subscript(i: Int) -> T {
    switch self {
    case .constant(let v): return v
    case .dense(let a): return a[i]
    }
  }
}
public struct Attributes<D>: Sendable {
  public let count: Int
  private var columns: [String: any Sendable] = [:]
  public init(count: Int) { self.count = count }
  public mutating func bind<T>(_ key: AttributeKey<D, T>, _ data: [T]) throws {
    guard data.count == count, columns[key.name] == nil || columns[key.name] is [T] else {
      throw StudioError.invalid("Wrong type or count for \(key.name)")
    }
    columns[key.name] = data
  }
  public func resolve<T>(_ key: AttributeKey<D, T>) throws -> Column<T> {
    if let a = columns[key.name] as? [T] { return .dense(a) }
    if columns[key.name] == nil, let v = key.fallback { return .constant(v) }
    throw StudioError.invalid("Missing or incompatible attribute \(key.name)")
  }
}

public struct PolygonTopology: Sendable {
  public let corners: [Int], offsets: [Int], count: Int
  public init(_ surface: PolygonSurface) throws {
    _ = try surface.halfEdges()
    corners = surface.primitives.flatMap { $0 }
    offsets = surface.primitives.reduce(into: [0]) { $0.append($0.last! + $1.count) }
    count = surface.points.count
  }
  public func adjacency() -> (offsets: [Int], neighbors: [Int]) {
    var rows = [Set<Int>](repeating: [], count: count)
    for f in 1..<offsets.count {
      let start = offsets[f - 1]
      let end = offsets[f]
      for k in start..<end {
        let a = corners[k]
        let b = corners[k + 1 == end ? start : k + 1]
        rows[a].insert(b)
        rows[b].insert(a)
      }
    }
    return (rows.reduce(into: [0]) { $0.append($0.last! + $1.count) }, rows.flatMap { $0.sorted() })
  }
}
public struct PointReport: Sendable {
  public let positions: [SIMD3<Float>]
  public let backend: KernelBackend
  public let reason: String
  public let cacheHit: Bool
  public let bytes, allocations: Int
  public var dispatches: Int = 0
}
extension PointProgram {
  public var customInputs: [String] {
    var result = [String]()
    for case .attribute(let key) in ops where !result.contains(key) { result.append(key) }
    return result
  }
  private func inputs(_ columns: Attributes<PointDomain>, indices: IndexSet? = nil) throws
    -> [[Float]]
  {
    try customInputs.map { key in
      let column = try columns.resolve(AttributeKey<PointDomain, Float>(key))
      if let indices { return indices.map { column[$0] } }
      guard case .dense(let values) = column else { throw StudioError.invalid("Missing \(key)") }
      return values
    }
  }
  public func metalSource() throws -> String {
    guard version == 1, (1...128).contains(ops.count) else {
      throw StudioError.invalid("Unsupported point kernel version or size")
    }
    let keys = customInputs
    guard keys.count <= 8,
      keys.allSatisfy({
        !$0.isEmpty && $0.utf8.count <= 80
          && !["point.activation", "point.restPosition", "point.restNormal", "point.position"]
            .contains($0)
      })
    else {
      throw StudioError.invalid("Invalid point attribute bindings")
    }
    let arguments = keys.indices.map { "device const float *custom\($0) [[buffer(\(5+$0))]], " }
      .joined()
    var stack = [(name: String, vector: Bool, predicate: Bool)]()
    var lines = """
      #include <metal_stdlib>
      using namespace metal;
      kernel void evaluate(device const float4 *p [[buffer(0)]], device const float4 *n [[buffer(1)]],
        device const float *mask [[buffer(2)]], constant float4 &u [[buffer(3)]], device float4 *out [[buffer(4)]],
        \(arguments)uint i [[thread_position_in_grid]]) {
        if (i >= uint(u.z)) return;

      """
    for (i, op) in ops.enumerated() {
      let rhs: String
      var vector = false
      var predicate = false
      switch op {
      case .restPosition:
        rhs = "p[i].xyz"
        vector = true
      case .restNormal:
        rhs = "n[i].xyz"
        vector = true
      case .activation: rhs = "mask[i]"
      case .amount: rhs = "u.x"
      case .time: rhs = "u.y"
      case .constant(let value):
        guard value.isFinite else { throw StudioError.invalid("Non-finite literal") }
        rhs = "as_type<float>(\(value.bitPattern)u)"
      case .attribute(let key):
        guard let slot = keys.firstIndex(of: key) else {
          throw StudioError.invalid("Unknown input")
        }
        rhs = "custom\(slot)[i]"
      case .sine, .cosine:
        guard let v = stack.popLast(), !v.vector, !v.predicate else {
          throw StudioError.invalid("Expected scalar at \(i)")
        }
        rhs = (op == .sine ? "sin(" : "cos(") + v.name + ")"
      case .greater:
        guard let r = stack.popLast(), let l = stack.popLast(), !l.vector, !r.vector, !l.predicate,
          !r.predicate
        else { throw StudioError.invalid("Expected two scalars at \(i)") }
        rhs = l.name + ">" + r.name
        predicate = true
      case .choose:
        guard let no = stack.popLast(), let yes = stack.popLast(), let test = stack.popLast(),
          test.predicate,
          yes.vector == no.vector, !yes.predicate, !no.predicate
        else { throw StudioError.invalid("Invalid conditional at \(i)") }
        vector = yes.vector
        rhs = test.name + " ? " + yes.name + " : " + no.name
      case .add, .subtract, .multiply:
        guard let r = stack.popLast(), let l = stack.popLast(),
          !r.predicate, !l.predicate, op == .multiply ? !r.vector : r.vector == l.vector
        else { throw StudioError.invalid("Point kernel type error at operation \(i)") }
        vector = l.vector
        rhs = l.name + (op == .multiply ? "*" : op == .add ? "+" : "-") + r.name
      }
      stack.append(("v\(i)", vector, predicate))
      lines += "  \(predicate ? "bool":vector ? "float3" : "float") v\(i) = \(rhs);\n"
    }
    guard stack.count == 1, let output = stack.last, output.vector else {
      throw StudioError.invalid("Expected a single float3 position")
    }
    return lines + "  out[i] = float4(\(output.name),0.0f);\n}"
  }

  public var reads: [String] {
    var keys = [String]()
    if ops.contains(.restPosition) {
      keys.append(AttributeKey<PointDomain, SIMD3<Float>>.restPosition.name)
    }
    if ops.contains(.restNormal) {
      keys.append(AttributeKey<PointDomain, SIMD3<Float>>.restNormal.name)
    }
    if ops.contains(.activation) { keys.append(AttributeKey<PointDomain, Float>.activation.name) }
    return keys + customInputs
  }

  public func run(
    columns: Attributes<PointDomain>, controls: KernelControls, backend: KernelBackend = .auto
  ) throws -> PointReport {
    guard case .dense(let points) = try columns.resolve(.restPosition),
      case .dense(let normals) = try columns.resolve(.restNormal),
      case .dense(let activation) = try columns.resolve(.activation)
    else { throw StudioError.invalid("Missing dense point input") }
    return try run(
      points, normals: normals, activation: activation, controls: controls, backend: backend,
      extra: inputs(columns))
  }

  public func run(
    _ points: [SIMD3<Float>], normals: [SIMD3<Float>], activation: [Float],
    controls: KernelControls, backend: KernelBackend = .auto, extra: [[Float]] = []
  ) throws -> PointReport {
    _ = try metalSource()
    let count = points.count
    func finite(_ v: SIMD3<Float>) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }
    let keys = customInputs
    guard extra.count == keys.count,
      extra.allSatisfy({ $0.count == count && $0.allSatisfy(\.isFinite) }),
      count <= 4_000_000, normals.count == count, activation.count == count,
      controls.amount.isFinite, controls.time.isFinite, points.allSatisfy(finite),
      normals.allSatisfy(finite), activation.allSatisfy(\.isFinite)
    else {
      throw StudioError.invalid(
        "Point kernel requires matching finite point, normal and activation columns")
    }
    var reason = backend == .cpu ? "CPU requested" : "Small batch"
    if count > 0 && (backend == .metal || (backend == .auto && count >= 100_000)) {
      do {
        return try PointSnapshotCache.shared.run(
          self, points, normals, activation, extra, controls, backend)
      } catch {
        if backend == .metal { throw error }
        reason = "Metal failed: \(error)"
      }
    }
    var stack = [SIMD3<Float>](repeating: .zero, count: ops.count)
    let slots = ops.map { op -> Int in
      if case .attribute(let name) = op { return keys.firstIndex(of: name) ?? 0 }
      return 0
    }
    var result = points
    for i in points.indices {
      var k = 0
      for (index, op) in ops.enumerated() {
        switch op {
        case .restPosition: stack[k] = points[i]
        case .restNormal: stack[k] = normals[i]
        case .activation: stack[k] = SIMD3(repeating: activation[i])
        case .amount: stack[k] = SIMD3(repeating: controls.amount)
        case .time: stack[k] = SIMD3(repeating: controls.time)
        case .constant(let v): stack[k] = SIMD3(repeating: v)
        case .attribute: stack[k] = SIMD3(repeating: extra[slots[index]][i])
        case .sine, .cosine:
          k -= 1
          let v = stack[k].x
          stack[k] = SIMD3(repeating: op == .sine ? sin(v) : cos(v))
        case .greater:
          k -= 2
          stack[k] = SIMD3(repeating: stack[k].x > stack[k + 1].x ? 1 : 0)
        case .choose:
          k -= 3
          stack[k] = stack[k].x == 1 ? stack[k + 1] : stack[k + 2]
        case .add, .subtract, .multiply:
          k -= 2
          let a = stack[k]
          let b = stack[k + 1]
          stack[k] = op == .add ? a + b : op == .subtract ? a - b : a * b
        }
        k += 1
      }
      guard finite(stack[0]) else { throw StudioError.invalid("Non-finite CPU result") }
      result[i] = stack[0]
    }
    return PointReport(
      positions: result, backend: count == 0 ? backend : .cpu,
      reason: count == 0 ? "Empty" : reason, cacheHit: false, bytes: 0, allocations: 0)
  }
}
/// Retain just the most recently edited rest shape. Changes to extrusion parameters
/// still rebuild the solid, including dimensions shared by a solid and its deformer.
private final class RestCache: @unchecked Sendable {
  static let shared = RestCache()
  private let lock = NSLock()
  private var last: (Geometry, [String: Double], SceneMesh)?
  func resolve(_ recipe: Geometry, _ overrides: [String: Double]) throws -> SceneMesh {
    var base = recipe
    base.deformation = nil
    let keys = Set(try base.parameters().compactMap(\.name))
    let values = overrides.filter { keys.contains($0.key) }
    if let hit = lock.withLock({ last }), hit.0 == base, hit.1 == values { return hit.2 }
    let mesh = try base.restMesh(overrides: values)
    lock.withLock { last = (base, values, mesh) }
    return mesh
  }
}
extension Geometry {
  public func evaluate(
    overrides: [String: Double] = [:], time: Float = 0, backend: KernelBackend? = nil
  ) throws -> (mesh: SceneMesh, report: PointReport?, mask: [Float]) {
    if recipe != nil {
      let evaluated=try buildModel(overrides:overrides,backend:backend ?? .auto)
      let model=try evaluated.geometry()
      return try model.evaluate(backend:backend)
    }
    guard let d = deformation else {
      return (try renderUV(restMesh(overrides: overrides)), nil, [])
    }
    _ = try parameters(overrides)
    let rest = try RestCache.shared.resolve(self, overrides)
    let amount = Float(d.amount.name.flatMap { overrides[$0] } ?? d.amount.value)
    let lo = rest.bounds.min.y
    let size = max(0.00001, rest.bounds.max.y - lo)
    let mask =
      d.mask ?? modelData?.scalars["point.activation"] ?? rest.positions.map { ($0.y - lo) / size }
    var columns = Attributes<PointDomain>(count: rest.positions.count)
    try columns.bind(.restPosition, rest.positions)
    try columns.bind(.restNormal, rest.normals)
    try columns.bind(.activation, mask)
    for name in d.program.customInputs {
      guard let values = modelData?.scalars[name] else { throw GeometryInputError.points }
      try columns.bind(AttributeKey<PointDomain, Float>(name), values)
    }
    let report = try d.program.run(
      columns: columns,
      controls: KernelControls(amount: amount, time: time), backend: backend ?? d.backend)
    let mesh = try SceneMesh(
      positions: report.positions, uv: rest.uv, indices: rest.indices, copies: rest.copies, inner: rest.inner)
    return (try renderUV(mesh), report, mask)
  }
  public func mesh(overrides: [String: Double] = [:]) throws -> SceneMesh {
    try evaluate(overrides: overrides).mesh
  }
}

/// The caller owns the destination and tracks topology changes. A sparse pass reads from
/// immutable source columns and writes only after every changed point has been validated.
extension PointProgram {
  public func update(
    _ destination: inout [SIMD3<Float>], from columns: Attributes<PointDomain>,
    changed: IndexSet, controls: KernelControls, backend: KernelBackend = .auto
  ) throws {
    guard destination.count == columns.count, (changed.last ?? -1) < columns.count,
      (changed.first ?? 0) >= 0
    else { throw StudioError.invalid("Sparse point index outside topology") }
    guard !changed.isEmpty else { return }
    if changed.count == columns.count {
      destination = try run(columns: columns, controls: controls, backend: backend).positions
      return
    }
    let p = try columns.resolve(.restPosition)
    let n = try columns.resolve(.restNormal)
    let mask = try columns.resolve(.activation)
    let result = try run(
      changed.map { p[$0] }, normals: changed.map { n[$0] }, activation: changed.map { mask[$0] },
      controls: controls, backend: backend, extra: inputs(columns, indices: changed))
    for (index, value) in zip(changed, result.positions) { destination[index] = value }
  }
}

/// Build once per topology revision. Updating a mask affects the edited vertices and their
/// one-ring neighbors. Destination reads never feed another update in the same pass.
public struct PointNeighborhood: Sendable {
  public let offsets: [Int]
  public let neighbors: [Int]
  public init(_ topology: PolygonTopology) {
    (offsets, neighbors) = topology.adjacency()
  }
  @discardableResult public func smooth(
    _ source: [Float], changed: IndexSet, into destination: inout [Float]
  ) throws -> IndexSet {
    guard source.count + 1 == offsets.count, source.count == destination.count,
      (changed.first ?? 0) >= 0, (changed.last ?? -1) < source.count
    else { throw StudioError.invalid("Invalid smoothing domain") }
    var affected = changed
    for i in changed {
      for k in offsets[i]..<offsets[i + 1] { affected.insert(neighbors[k]) }
    }
    let values = try affected.map { i -> Float in
      var sum = Double(source[i])
      for k in offsets[i]..<offsets[i + 1] { sum += Double(source[neighbors[k]]) }
      guard sum.isFinite else { throw StudioError.invalid("Non-finite smoothing input") }
      return Float(sum / Double(offsets[i + 1] - offsets[i] + 1))
    }
    for (i, value) in zip(affected, values) { destination[i] = value }
    return affected
  }
}

extension Geometry {
  /// Run deformation on welded points first. Split only the render vertices
  /// whose face corners have a different texture coordinate.
  private func renderUV(_ mesh: SceneMesh) throws -> SceneMesh {
    guard let surface, let corners = modelData?.cornerUV else { return mesh }
    struct Corner: Hashable {
      let point: UInt32
      let uv: SIMD2<Float>
    }
    var map = [Corner: UInt32]()
    var positions = [SIMD3<Float>]()
    var normals = [SIMD3<Float>]()
    var uv = [SIMD2<Float>]()
    var indices = [UInt32]()
    for (f, face) in surface.primitives.enumerated() {
      let coords = Dictionary(uniqueKeysWithValues: zip(face.map { UInt32($0) }, corners[f]))
      for _ in 0..<((face.count - 2) * 3) {
        let i = mesh.indices[indices.count]
        guard let value = coords[i] else { throw GeometryInputError.topology }
        let key = Corner(point: i, uv: value)
        if let id = map[key] {
          indices.append(id)
          continue
        }
        let id = UInt32(positions.count)
        map[key] = id
        positions.append(mesh.positions[Int(i)])
        normals.append(mesh.normals[Int(i)])
        uv.append(value)
        indices.append(id)
      }
    }
    return try SceneMesh(
      positions: positions, normals: normals, uv: uv, indices: indices, copies: mesh.copies, inner: mesh.inner)
  }
}
