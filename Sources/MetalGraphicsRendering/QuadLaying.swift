import MetalGraphicsQuads
import simd

extension QuadGuides {
  init(_ layout: QuadLayout) {
    self.init(
      curves: layout.curves.map {
        Curve($0.points.map { SIMD3<Double>($0) }, closed: $0.closed, strength: Double($0.strength), falling: $0.falling.map { SIMD3<Double>($0) })
      },
      rings: layout.rings.map {
        Rings(
          center: SIMD3($0.center), axis: SIMD3($0.axis), radius: Double($0.radius.lowerBound)...Double($0.radius.upperBound),
          along: Double($0.along.lowerBound)...Double($0.along.upperBound), strength: Double($0.strength))
      })
  }
}

extension Geometry {
  /// The geometry with the quads that `inQuads` asked for; without that, itself. It takes seconds on a large surface,
  /// so it belongs where a recipe's result is read, off the main thread, and never into a frame. Operations stay as they are, with their
  /// sliders; before quads they are done.
  public func laid() throws -> Geometry {
    var next = self
    next.operated = try operated?.laid()
    guard let quads else { return next }
    next.quads = nil
    guard let surface = try next.operated == nil ? surface : next.buildModel().surface else { throw GeometryInputError.topology }
    let made = try QuadLayer.lay(
      points: surface.points.map { SIMD3<Double>($0) }, faces: surface.primitives, edge: Double(quads.edge), guides: QuadGuides(quads))
    let quadsOnly = PolygonSurface(
      points: made.points.map { SIMD3<Float>($0) }, primitives: made.quads.map { [Int($0.x), Int($0.y), Int($0.z), Int($0.w)] })
    var laid = try SurfaceModel(quadsOnly).geometry()
    laid.deformation = deformation
    return laid
  }

  /// The surface that the operations give, as it is without a change of a slider; without operations, itself.
  func worked() throws -> Geometry {
    guard operated != nil else { return self }
    var made = try buildModel().geometry()
    made.deformation = deformation
    made.copies = copies
    return made
  }
}

extension Assembly {
  /// The assembly with every prototype's quads laid and its operations done.
  public func laid() throws -> Assembly {
    let laid = try nodes.map { node -> AssemblyNode in
      guard case .prototype(let old) = node, old.geometry.quads != nil || old.geometry.operated != nil else { return node }
      return .prototype(Prototype(old.id, try old.geometry.laid().worked()))
    }
    return Assembly(name, groups: groups) { return laid }
  }
}
