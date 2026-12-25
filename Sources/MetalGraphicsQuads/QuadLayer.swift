import Foundation
import simd

/// What the rows of quads should follow, in the units of the surface.
public struct QuadGuides: Sendable {
  /// A line that the rows run along. It need only lie near the surface.
  public struct Curve: Sendable {
    public var points: [SIMD3<Double>]
    /// A closed curve starts again at its first point, which is not repeated.
    public var closed: Bool
    /// 1 for an edge that everything should follow, 0.4 for a crease that may give way to one.
    public var strength: Double
    /// The line falls onto the surface this way, from outside. Without it, it goes to the nearest place.
    public var falling: SIMD3<Double>?
    public init(_ points: [SIMD3<Double>], closed: Bool = false, strength: Double = 1, falling: SIMD3<Double>? = nil) {
      self.points = points
      self.closed = closed
      self.strength = strength
      self.falling = falling
    }
  }
  /// Rows that run round an axis, as they should in a socket, on a knob or along a limb. The axis points out of the
  /// body: what faces the other way, such as the far side of a wall, is left alone.
  public struct Rings: Sendable {
    public var center, axis: SIMD3<Double>
    /// How far from the axis, and how far along it from the center, the part reaches.
    public var radius, along: ClosedRange<Double>
    public var strength: Double
    public init(center: SIMD3<Double>, axis: SIMD3<Double>, radius: ClosedRange<Double>, along: ClosedRange<Double>, strength: Double = 1) {
      self.center = center
      self.axis = axis
      self.radius = radius
      self.along = along
      self.strength = strength
    }
  }
  public var curves: [Curve]
  public var rings: [Rings]
  public init(curves: [Curve] = [], rings: [Rings] = []) {
    self.curves = curves
    self.rings = rings
  }
}

public enum QuadLayingError: Error, Equatable, LocalizedError {
  case input
  case open
  case size
  case unlaid
  public var errorDescription: String? {
    switch self {
    case .input: "The quads need a surface of finite points and faces, and guides of at least two points."
    case .open: "The quads need a closed surface: every edge between exactly two faces."
    case .size: "The quads' edge is too long or too short for this surface."
    case .unlaid: "The quads could not be laid on this surface. Check it for torn or paper-thin places, or make the quads smaller."
    }
  }
}

/// A closed surface of quads laid along its form.
public struct QuadSurface: Sendable {
  public var points: [SIMD3<Double>]
  public var quads: [SIMD4<Int32>]
  /// The points where other than four quads meet.
  public var breaks: [Int]
}

/// Lays quads over a closed surface so that their rows follow its form.
///
/// 1. Directions: along the guides the rows run with them; everywhere else the directions change as little as they can.
///    They cannot agree everywhere: the few points where they do not are the breaks.
/// 2. Two coordinates run along the directions, one whole number per row of quads. They are whole at the breaks and
///    along the guides.
/// 3. The quads are read off: where both are whole is a point, where one is runs an edge.
/// 4. The points even out along the surface.
public enum QuadLayer {
  /// - Parameters:
  ///   - edge: the length of a quad's edge.
  ///   - log: says what each step did, for a test or a tool.
  ///   - goOn: called between the steps; what it throws ends the work.
  public static func lay(
    points: [SIMD3<Double>], faces: [[Int]], edge: Double, guides: QuadGuides, log: ((String) -> Void)? = nil,
    goOn: () throws -> Void = {}
  ) throws -> QuadSurface {
    let whole = try TriangleMesh(points: points, faces: faces)
    let size = whole.area.reduce(0, +).squareRoot()
    guard edge.isFinite, edge > 0, size / edge > 4, size / edge < 1500 else { throw QuadLayingError.size }
    guard guides.curves.allSatisfy({ $0.points.count > 1 && $0.points.allSatisfy(finite) && $0.strength.isFinite && $0.strength >= 0 && ($0.falling.map(finite) ?? true) }),
      guides.rings.allSatisfy({ finite($0.center) && finite($0.axis) && length($0.axis) > 0 && $0.strength.isFinite && $0.strength >= 0 })
    else { throw QuadLayingError.input }
    let boxes = TriangleBoxes(whole), step = min(edge / 4, size / 800)
    let lines = guides.curves.filter { $0.strength > 0 }.map { GuideLine($0, on: whole, boxes: boxes, step: step) }
    var result = QuadSurface(points: [], quads: [], breaks: [])
    for piece in whole.pieces() {
      var number = [Int32](repeating: -1, count: whole.triangles.count)
      for (i, f) in piece.faces.enumerated() { number[Int(f)] = Int32(i) }
      let own = lines.flatMap { $0.parts(in: number) }
      let laid = try lay(piece.mesh, lines: own, rings: guides.rings, edge: edge, log: log, goOn: goOn)
      let first = Int32(result.points.count)
      result.breaks += laid.breaks.map { $0 + result.points.count }
      result.points += laid.points
      result.quads += laid.quads.map { $0 &+ first }
    }
    return result
  }

  static func lay(_ mesh: TriangleMesh, lines: [GuideLine], rings: [QuadGuides.Rings], edge: Double, log: ((String) -> Void)?,
                  goOn: () throws -> Void = {}) throws -> QuadSurface {
    // The rows are planned on a softened copy, so that the small jags a mesher leaves along crisp edges do not turn them; the
    // points settle on the surface itself. Guides that pull hard against each other make more breaks than the quads have
    // room for: then they give way a little, and the copy is softened further.
    for (ease, rounds) in [(1, 8), (0.7, 8), (0.45, 20), (0.25, 40)] {
      var clock = ContinuousClock.now
      func lap(_ what: String) throws {
        try goOn()
        guard let log else { return }
        let now = ContinuousClock.now
        log("\(what), \(now - clock)")
        clock = now
      }
      let soft = mesh.softened(rounds)
      guard let directions = Directions(soft, lines: lines, rings: rings, edge: edge, ease: ease) else { log?("no directions"); continue }
      try lap("directions: \(directions.breaks.count) breaks")
      guard var grid = WholeGrid(soft, directions, lines: lines, edge: edge) else { log?("no grid"); continue }
      try lap("grid: \(grid.folded) triangles folded")
      grid.unfold()
      try lap("unfolded: \(grid.folded) left")
      guard grid.folded == 0, let read = grid.read(), read.closed(like: mesh) else { log?("eased"); continue }
      try lap("read: \(read.quads.count) quads")
      var settled = Settling(mesh, read, lines: lines, edge: edge)
      settled.run()
      try lap("settled: \(settled.turned) corners turned")
      return QuadSurface(points: settled.points, quads: read.quads, breaks: read.breaks)
    }
    throw QuadLayingError.unlaid
  }
}
func finite(_ v: SIMD3<Double>) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }
