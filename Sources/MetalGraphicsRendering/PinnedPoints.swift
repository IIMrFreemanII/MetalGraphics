import MetalGraphicsGeometry
import MetalGraphicsPhysics
import simd

/// The points of an object's surface among which a pin of cloth, or of something soft, finds those that it names (`RigidCloth.Pin`).
struct PinnedPoints {
  let object: SceneObject
  /// What its operations gave, for the groups of its points.
  let shape: PolyMesh?
  /// The points that some triangle has, by their numbers, and where all are in the world.
  let used: [Int], places: [SIMD3<Float>]
  let rim: SurfaceRim
  /// What counts as near to a side: a quarter of this.
  let side: Float

  /// The groups that an object's operations have, also those that no step takes.
  static func groups(of object: SceneObject) -> [GeometryNode] { object.operations?.graph.nodes.filter { $0.kind == .group } ?? [] }
  /// What a group of its operations picks, by its name or its id, or one that its mesh brings along.
  private func group(_ name: String) throws -> PolyPick? {
    if let node = Self.groups(of: object).first(where: { $0.name == name || $0.id == name }) { return try shape?.picked(by: node) }
    return shape?.groups[name]
  }

  /// The points that a pin names. `spread` says which of all points are picked when those of the shape are, for a surface that has some between them. `near` says which places are no farther from what holds
  /// them than so many metres; none may be. Throws with a sentence when there are none by a name.
  func named(_ pin: RigidCloth.Pin, spread: ([Bool]) -> [Bool] = { $0 }, near: (_ places: [SIMD3<Float>], _ within: Float) throws -> [Int]) throws -> [Int] {
    let name = pin.name
    if let shape, let group = try group(name) {
      let members = spread(group.to(.point, in: shape, PolyTopology(shape)).members), points = used.filter { members[$0] }
      guard !points.isEmpty else { throw GeometryFault("The group “\(name)” of \(object.name) has no points.") }
      return points
    }
    if pin.isNear {
      let isUsed = Set(used)
      return try near(places, pin.within ?? RigidCloth.Pin.near).filter(isUsed.contains)
    }
    guard !name.isEmpty, name != "rim", name != "corners" else {
      let found = name == "rim" ? rim.points : rim.corners
      guard !found.isEmpty else { throw rim.points.isEmpty ? isClosed : GeometryFault("\(object.name) has no corners: its rim is round.") }
      return found
    }
    var words = name.split(separator: " ")
    let isCorners = words.count == 2 && words[1] == "corners"
    if isCorners { words.removeLast() }
    guard words.count == 1, let side = RigidCloth.Pin.sides.first(where: { $0.name == words[0] }) else {
      let groups = Set(shape?.groups.keys.map { $0 } ?? []).union(Self.groups(of: object).map { $0.name ?? $0.id }).sorted()
      throw GeometryFault("\(object.name) has no group “\(name)”. It is held at a side (\(RigidCloth.Pin.sides.map(\.name).joined(separator: ", "))), \(rim.points.isEmpty ? "" : "at its corners, at those of a side as in “top corners”, at its rim, ")"
                          + "near to something, or at a group of its points\(groups.isEmpty ? ", of which it has none" : ": \(groups.joined(separator: ", "))").")
    }
    let far = used.map { dot(places[$0], side.way) }, high = far.max()!, low = far.min()!
    if isCorners {
      // Those that are nearer to this side than to the one across from it.
      let found = rim.corners.filter { dot(places[$0], side.way) >= (low + high) / 2 }
      guard !found.isEmpty else { throw rim.points.isEmpty ? isClosed : GeometryFault("\(object.name) has no corners at its \(side.name).") }
      return found
    }
    let found = zip(used, far).filter { $1 > high - 0.25 * self.side }.map(\.0)
    guard found.count * 2 <= used.count else {
      throw GeometryFault("All of \(object.name) is at its \(side.name): it lies across that way. Hold it at another side, at its corners, its rim or a group of its points.")
    }
    return found
  }
  private var isClosed: GeometryFault { GeometryFault("\(object.name) is closed all around, so it has no rim to hold it at, nor the corners of one.") }
}
