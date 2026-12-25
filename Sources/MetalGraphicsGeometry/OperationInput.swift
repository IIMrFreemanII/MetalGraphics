import MetalGraphicsNodes
import simd

/// What an operation gets to work with.
public struct OperationInput {
  public let node: GeometryNode
  /// What comes in; empty for a source.
  public let mesh: PolyMesh
  /// What the wires into its other sockets pick, by the socket's name. A socket without a wire is not here.
  public let picks: [String: PolyPick]
  /// The values that wires into its other sockets bring, by the socket's name: one number for each element.
  public let masks: [String: PolyColumn]
  /// The other object's mesh, in this one's own measure, for a step that uses one.
  public let other: PolyMesh?
  /// The objects that are copied, by the setting that names each, for a step that sets copies.
  public let models: [String: CopyModel]
  /// How the object that has these steps stands.
  public let frame: GeometryFrame
  /// Call it now and then in long work: throws when nobody waits for the result any more.
  public let goOn: () throws -> Void
  /// Says something about the result that is no fault, such as that it stopped before it went too far.
  public let note: (String) -> Void
  /// Its part of the identities it makes.
  public let operation: UInt64

  public init(_ node: GeometryNode, _ mesh: PolyMesh, picks: [String: PolyPick] = [:], masks: [String: PolyColumn] = [:], other: PolyMesh? = nil, models: [String: CopyModel] = [:], frame: GeometryFrame = GeometryFrame(),
              goOn: @escaping () throws -> Void = {}, note: @escaping (String) -> Void = { _ in }) {
    self.node = node
    self.mesh = mesh
    self.picks = picks
    self.masks = masks
    self.other = other
    self.models = models
    self.frame = frame
    self.goOn = goOn
    self.note = note
    operation = PolyID.operation(node.id)
  }

  public func double(_ setting: String) -> Double { if case .number(let n) = node.value(setting) { n } else { 0 } }
  public func float(_ setting: String) -> Float { Float(double(setting)) }
  public func int(_ setting: String) -> Int { Int(double(setting)) }
  /// Degrees, in radians.
  public func radians(_ setting: String) -> Float { Float(double(setting) * .pi / 180) }
  public func vector(_ setting: String) -> SIMD3<Float> { if case .vector(let v) = node.value(setting) { SIMD3<Float>(v) } else { .zero } }
  public func counts(_ setting: String) -> SIMD3<Int> { let v = vector(setting); return [Int(v.x), Int(v.y), Int(v.z)] }
  public func text(_ setting: String) -> String { if case .text(let t) = node.value(setting) { t } else { "" } }
  public func flag(_ setting: String) -> Bool { node.value(setting) == .flag(true) }
  /// 0, 1 or 2 for x, y or z.
  public func axis(_ setting: String = "axis") -> Int { ["x": 0, "y": 1, "z": 2][text(setting)] ?? 1 }

  /// How much each point is picked: 1 in the pick, fading to 0 over the Soft Edge around it, along the surface. Nil: all of them fully.
  func pickWeights() -> [Float]? { picks["only"].map { mesh.weights($0, soft: float("soft")) } }

  /// The mask on some elements, never below 0 or above 1. Nil without a wire.
  public func mask(on domain: PolyDomain, _ topology: @autoclosure () -> PolyTopology) -> [Float]? {
    masks["mask"].map { mesh.values(of: $0, on: domain, topology()).map { min(1, max(0, $0)) } }
  }
  func mask(on domain: PolyDomain) -> [Float]? { mask(on: domain, PolyTopology(mesh)) }

  /// How much each point takes part: as it is picked, times the mask. Nil: all of them fully.
  public func weights() -> [Float]? {
    let picked = pickWeights()
    guard let mask = mask(on: .point) else { return picked }
    return picked.map { zip($0, mask).map(*) } ?? mask
  }

  /// The points moved, each some way there: as much as it takes part. The shading follows the new shape.
  public func moving(_ place: (Int, SIMD3<Float>) -> SIMD3<Float>) -> PolyMesh {
    turning { i, p, w in
      let q = place(i, p)
      return w == 1 ? q : p + (q - p) * w
    }
  }

  /// The same where the way there is no straight line: `place` gets how much the point takes part, above 0 to 1.
  public func turning(_ place: (Int, SIMD3<Float>, Float) -> SIMD3<Float>) -> PolyMesh {
    var out = mesh
    let weights = weights()
    for i in out.positions.indices {
      let w = weights?[i] ?? 1
      if w > 0 { out.positions[i] = place(i, mesh.positions[i], w) }
    }
    return out
  }
}

extension PolyMesh {
  /// 1 for the points of a pick, falling smoothly to 0 at a distance of `soft` along the edges.
  public func weights(_ pick: PolyPick, soft: Float) -> [Float] {
    let topology = PolyTopology(self)
    let points = pick.to(.point, in: self, topology)
    var weights = points.members.map { $0 ? Float(1) : 0 }
    guard soft > 0 else { return weights }
    var distance = points.members.map { $0 ? Float(0) : .infinity }
    let around = topology.edgesOfPoints(pointCount)
    // Dijkstra from the whole pick at once; equal distances go by number, so the result is always the same.
    var heap = Heap()
    for i in points.members.indices where points.members[i] { heap.push(0, Int32(i)) }
    while let (d, i) = heap.pop() {
      guard d <= distance[Int(i)] else { continue }
      for k in around.starts[Int(i)]..<around.starts[Int(i) + 1] {
        let e = topology.edges[Int(around.list[Int(k)])], j = Int(e.x == i ? e.y : e.x)
        let far = d + simd_distance(positions[Int(i)], positions[j])
        if far < soft, far < distance[j] {
          distance[j] = far
          heap.push(far, Int32(j))
        }
      }
    }
    for i in weights.indices where distance[i] > 0 && distance[i] < soft {
      let t = 1 - distance[i] / soft
      weights[i] = t * t * (3 - 2 * t)
    }
    return weights
  }
}

/// Smallest first.
struct Heap {
  private var items: [(Float, Int32)] = []
  mutating func push(_ key: Float, _ value: Int32) {
    items.append((key, value))
    var i = items.count - 1
    while i > 0, items[i] < items[(i - 1) / 2] {
      items.swapAt(i, (i - 1) / 2)
      i = (i - 1) / 2
    }
  }
  mutating func pop() -> (Float, Int32)? {
    guard let top = items.first else { return nil }
    let last = items.removeLast()
    guard !items.isEmpty else { return top }
    items[0] = last
    var i = 0
    while true {
      var least = i
      for child in [2 * i + 1, 2 * i + 2] where child < items.count && items[child] < items[least] { least = child }
      if least == i { return top }
      items.swapAt(i, least)
      i = least
    }
  }
}
