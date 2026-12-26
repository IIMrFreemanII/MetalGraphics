import Foundation
import simd

extension SurfaceModel {
  public func normals() -> [V] {
    var n = [V](repeating: .zero, count: surface.points.count)
    let p = surface.points
    for f in surface.primitives {
      for k in 2..<f.count {
        let a = f[0]
        let b = f[k - 1]
        let c = f[k]
        let v = cross(p[b] - p[a], p[c] - p[a])
        n[a] += v
        n[b] += v
        n[c] += v
      }
    }
    return n.map { length_squared($0) > 1e-20 ? normalize($0) : V(0, 1, 0) }
  }
  /// Pack independent charts with gutters. UVs depend only on face order,
  /// so changing the pose or resizing the guide preserves texel ownership.
  public mutating func unwrap(padding: Float = 0.04) throws {
    guard (0...0.25).contains(padding) else { throw GeometryInputError.points }
    let side = Int(ceil(sqrt(Double(surface.primitives.count))))
    let square: [UV] = [[0, 0], [1, 0], [1, 1], [0, 1]]
    data.cornerUV = surface.primitives.enumerated().map { i, face in
      let origin = UV(Float(i % side), Float(i / side))
      return face.indices.map { k in
        let a = Float(k) * 2 * Float.pi / Float(face.count)
        let p = face.count == 4 ? square[k] : UV(0.5 + cos(a) * 0.5, 0.5 + sin(a) * 0.5)
        return (origin + padding + p * (1 - 2 * padding)) / Float(side)
      }
    }
  }
  public mutating func measure(rest: [V]) throws {
    let p = surface.points
    guard rest.count == p.count else { throw GeometryInputError.points }
    var strain = [Float](repeating: 0, count: p.count)
    var count = strain
    var delta = [V](repeating: .zero, count: p.count)
    let n = normals()
    var edgeStrain = [Float]()
    for edge in edges() {
      let a = edge.a
      let b = edge.b
      let stretch = distance(p[a], p[b]) / max(1e-7, distance(rest[a], rest[b])) - 1
      edgeStrain.append(stretch)
      strain[a] += stretch
      strain[b] += stretch
      count[a] += 1
      count[b] += 1
      delta[a] += p[b] - p[a]
      delta[b] += p[a] - p[b]
    }
    try set(AttributeKey<EdgeDomain, Float>.strain, edgeStrain)
    try set(
      AttributeKey<PointDomain, Float>.strain, p.indices.map { strain[$0] / max(1, count[$0]) })
    try set(.curvature, p.indices.map { dot(delta[$0], n[$0]) / max(1, count[$0]) })
    try set(
      .area,
      surface.primitives.map { f in
        var sum: Float = 0
        for j in 2..<f.count {
          sum += length(cross(p[f[j - 1]] - p[f[0]], p[f[j]] - p[f[0]])) * 0.5
        }
        return sum
      })
    if let uv = data.cornerUV {
      var first = [Int: UV]()
      var seams = Set<Int>()
      for (i, f) in surface.primitives.enumerated() {
        for j in f.indices {
          let k = f[j]
          if let old = first[k], old != uv[i][j] { seams.insert(k) } else { first[k] = uv[i][j] }
        }
      }
      try set(.seam, surface.primitives.flatMap { $0.map { seams.contains($0) ? Float(1) : 0 } })
    }
  }
  public mutating func corrective(_ key: AttributeKey<PointDomain, V>, weight: Float) throws {
    let delta = try values(key)
    try set(.position, zip(surface.points, delta).map { $0 + $1 * weight })
  }
  public mutating func smoothWeights(_ key: AttributeKey<PointDomain, Float>, iterations: Int = 1)
    throws
  {
    guard (1...64).contains(iterations) else { throw GeometryInputError.points }
    let rows = try PointNeighborhood(PolygonTopology(surface))
    var weights = try values(key)
    for _ in 0..<iterations {
      let prev = weights
      try rows.smooth(prev, changed: IndexSet(integersIn: weights.indices), into: &weights)
    }
    try set(key, weights)
  }
  /// Return one element center, normal and scalar input for each domain row.
  public func evaluate<D>(
    _ program: ElementProgram<D>, mask: AttributeKey<D, Float>, controls: KernelControls,
    backend: KernelBackend = .auto, scalar: Bool = false
  ) throws -> PointReport {
    let p = surface.points
    let n = normals()
    var points = [V]()
    var directions = [V]()
    func add(_ indices: [Int]) {
      var pos = V.zero
      var normal = V.zero
      for i in indices {
        pos += p[i]
        normal += n[i]
      }
      points.append(pos / Float(indices.count))
      directions.append(length_squared(normal) > 1e-18 ? normalize(normal) : V(0, 1, 0))
    }
    switch D.domain {
    case .point:
      points = p
      directions = n
    case .corner:
      for face in surface.primitives {
        for i in face {
          points.append(p[i])
          directions.append(n[i])
        }
      }
    case .face: for face in surface.primitives { add(face) }
    case .edge: for e in edges() { add([e.a, e.b]) }
    }
    if scalar { directions = Array(repeating: .one, count: points.count) }
    let extra = try program.program.customInputs.map { try values(AttributeKey<D, Float>($0)) }
    return try program.program.run(
      points, normals: directions, activation: values(mask), controls: controls, backend: backend,
      extra: extra)
  }
  @discardableResult public mutating func map<D: SurfaceElement>(
    _ input: AttributeKey<D, Float>, to output: AttributeKey<D, Float>, controls: KernelControls,
    backend: KernelBackend = .auto, _ expression: (Field<Float>, ControlFields) -> Field<Float>
  ) throws -> PointReport {
    let report = try evaluate(
      ElementProgram<D>(scalar: expression), mask: input, controls: controls, backend: backend,
      scalar: true)
    try set(output, report.positions.map(\.x))
    return report
  }
}

extension Geometry {
  public func buildModel(overrides: [String: Double] = [:], backend: KernelBackend = .auto) throws
    -> SurfaceModel
  {
    let parameters = try parameters(overrides)
    if operated != nil { return try SurfaceModel(operatedFaces(overrides, asSurface: true)) }
    guard let recipe else {
      guard let surface else { throw GeometryInputError.topology }
      var result = try SurfaceModel(surface)
      if let modelData {
        result.data = modelData
        result.nextPoint = (modelData.pointIDs.max() ?? 0) &+ 1
        result.nextFace = (modelData.faceIDs.max() ?? 0) &+ 1
      }
      return result
    }
    let args = Dictionary(
      uniqueKeysWithValues: parameters.map { ($0.name!, Float(overrides[$0.name!] ?? $0.value)) })
    func value(_ d: Dimension) -> Float { Float(d.name.flatMap { overrides[$0] } ?? d.value) }
    var model: SurfaceModel
    switch recipe.source {
    case .quadruped:
      model = try Quadruped(args).surface()
      let reference = try Quadruped([:]).surface().surface.points
      try model.set(AttributeKey<PointDomain, SIMD3<Float>>("point.uvReference"), reference)
    case .biped:
      let instance = GeneratorInstance(
        GeneratorDefinition(source: "", geometry: self), overrides: overrides)
      var body = try BodySurface(rig: BodyRig(instance))
      model = try body.build()
      var neutral = try BodySurface(rig: BodyRig(GeneratorInstance(instance.definition)))
      let reference = try neutral.build().surface.points
      try model.set(AttributeKey<PointDomain, SIMD3<Float>>("point.uvReference"), reference)
    case .arm:
      var arm = ArmSurface(args)
      var neutral = ArmSurface(args, neutral: true)
      model = try SurfaceModel(arm.build())
      let canonical = neutral.build().points
      var unbent = args
      unbent["Bend"] = 0
      unbent["Twist"] = 90
      unbent["Grip"] = 0
      unbent["Load"] = 0
      var rest = ArmSurface(unbent)
      try model.set(.restPosition, rest.build().points)
      try model.set(AttributeKey<PointDomain, SIMD3<Float>>("point.uvReference"), canonical)
      model.data.groups = arm.labels
      try model.set(.elbowWeight, arm.weights)
      try model.set(.activation, arm.mask)
      try model.set(.region, arm.regions)
    case .organic:
      let a = SignedVolume.capsule([-0.55, 0, 0], [0.35, 0.26, 0], radius: 0.59)
      let b = SignedVolume.sphere([0.47, -0.12, 0], radius: 0.68)
      let hole = SignedVolume.capsule([0, 0, -1], [0, 0, 1], radius: args["Carve"]!)
      model = try a.union(b, blend: args["Blend"]!).subtract(hole).remesh(
        minimum: .init(repeating: -1.35), maximum: .init(repeating: 1.35),
        resolution: Int(args["Resolution"]!.rounded()))
      try model.set(.restPosition, model.surface.points)
      try model.set(.activation, model.surface.points.map { max(0, 1 - abs($0.y)) })
      try model.set(
        .region, model.surface.primitives.map { model.surface.points[$0[0]].x > 0 ? Float(1) : 0 })
    }
    try model.unwrap()
    for step in recipe.steps {
      switch step {
      case .subdivide(let d):
        let level = Int(value(d).rounded())
        if level > 0 { try model.subdivide(level) }
      case .relax(let d): try model.relax(value(d))
      case .displace(let d):
        if value(d) == 0 { continue }
        let p = model.data.vectors?["point.uvReference"] ?? model.surface.points
        let noise = p.map { v -> Float in
          let a = sin(v.x * 76 + sin(v.y * 34)) * sin(v.z * 59)
          return a * 0.65 + 0.35 * cos(v.y * 109 + v.z * 127)
        }
        let points = try PointProgram { p, u in
          p.position = p.restPosition + p.restNormal * (p.activation * u.amount)
        }.run(
          model.surface.points, normals: model.normals(), activation: noise,
          controls: KernelControls(amount: value(d)), backend: backend
        ).positions
        try model.set(.position, points)
      }
    }
    try model.measure(rest: model.values(.restPosition))
    return model
  }
}
