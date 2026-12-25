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
  /// so it belongs where a recipe's result is read, off the main thread, and never into a frame.
  public func laid() throws -> Geometry {
    guard let quads else { return self }
    guard let surface else { throw GeometryInputError.topology }
    let made = try QuadLayer.lay(
      points: surface.points.map { SIMD3<Double>($0) }, faces: surface.primitives, edge: Double(quads.edge), guides: QuadGuides(quads))
    let quadsOnly = PolygonSurface(
      points: made.points.map { SIMD3<Float>($0) }, primitives: made.quads.map { [Int($0.x), Int($0.y), Int($0.z), Int($0.w)] })
    var next = try SurfaceModel(quadsOnly).geometry()
    next.deformation = deformation
    return next
  }
}

extension Assembly {
  /// The assembly with every prototype's quads laid.
  public func laid() throws -> Assembly {
    let laid = try nodes.map { node -> AssemblyNode in
      guard case .prototype(let old) = node, old.geometry.quads != nil else { return node }
      return .prototype(Prototype(old.id, try old.geometry.laid()))
    }
    return Assembly(name, groups: groups) { return laid }
  }
}
