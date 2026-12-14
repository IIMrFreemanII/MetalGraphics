import Foundation
import simd

public struct SkinBrush: Codable, Equatable, Sendable {
  public let part, joint: String
  public let radius, weight: Float
  public init(part: String, joint: String, radius: Float = 0.12, weight: Float = 1) {
    self.part = part
    self.joint = joint
    self.radius = radius
    self.weight = weight
  }
}

/// Sparse per-instance edits over generated weights. The ordered joint names
/// and topology signature prevent an edit from silently addressing a new limb.
public struct WeightLayer: Codable, Equatable, Sendable {
  fileprivate var revision = UUID()
  fileprivate let chain: [String]
  fileprivate let topology: UInt64
  fileprivate var edits = [Int: SkinWeight]()
  public var count: Int { edits.count }
}
extension AssemblyInstance {
  public var skinnedParts: [String] {
    let keys = definition.partIDs
    return definition.actions.skins.keys.sorted().map { keys[$0] }
  }
  public func joints(on part: String) -> [String] {
    guard let i = definition.partIDs.firstIndex(of: part), let skin = definition.actions.skins[i]
    else { return [] }
    return skin.chain.map { definition.frameIDs[$0] }
  }
  func checkPaint() throws {
    if let brush {
      guard joints(on: brush.part).contains(brush.joint), (0.001...10).contains(brush.radius),
        (0...1).contains(brush.weight)
      else { throw StudioError.invalid("Invalid skin brush or missing joint") }
    }
    guard let paint else { return }
    for (key, layer) in paint {
      guard let i = definition.partIDs.firstIndex(of: key), let skin = definition.actions.skins[i],
        layer.chain == joints(on: key), skin.signature == layer.topology
      else {
        throw StudioError.invalid(
          "Clear painted weights before replacing the joint chain or topology of \(key)")
      }
      for (k, w) in layer.edits {
        guard skin.weights.indices.contains(k), w.joints.max() < UInt32(skin.chain.count),
          (0..<4).allSatisfy({ (0...1).contains(w.factors[$0]) }),
          abs(w.factors.sum() - 1) < 1e-5, w.bulge.isFinite
        else { throw StudioError.invalid("Invalid vertex weight") }
      }
    }
  }
  func paintedPlan() -> RigPlan {
    var plan = definition.actions
    for (part, layer) in paint ?? [:] {
      guard let i = definition.partIDs.firstIndex(of: part), var skin = plan.skins[i] else {
        continue
      }
      skin.paintID = layer.revision
      for (index, var weight) in layer.edits where skin.weights.indices.contains(index) {
        weight.bulge = skin.weights[index].bulge
        skin.weights[index] = weight
      }
      plan.skins[i] = skin
    }
    return plan
  }
  public func weights(on part: String, vertex: Int) throws -> [String: Float] {
    guard let i = definition.partIDs.firstIndex(of: part), let skin = definition.actions.skins[i],
      skin.weights.indices.contains(vertex)
    else { throw StudioError.invalid("Select a valid skin vertex") }
    let w = paint?[part]?.edits[vertex] ?? skin.weights[vertex]
    var answer = [String: Float]()
    for j in 0..<4 where w.factors[j] > 0 {
      answer[definition.frameIDs[skin.chain[Int(w.joints[j])]], default: 0] += w.factors[j]
    }
    return answer
  }
  public func stamp(vertex: Int) throws -> WeightLayer {
    guard let b = brush, let i = definition.partIDs.firstIndex(of: b.part),
      let skin = definition.actions.skins[i],
      let mesh = definition.skinMesh(i), mesh.positions.indices.contains(vertex),
      let slot = joints(on: b.part).firstIndex(of: b.joint)
    else { throw StudioError.invalid("Choose a skin brush and vertex") }
    var layer = paint?[b.part] ?? WeightLayer(chain: joints(on: b.part), topology: skin.signature)
    let center = mesh.positions[vertex]
    for j in mesh.positions.indices {
      let dist = distance(mesh.positions[j], center)
      if dist >= b.radius { continue }
      let t = 1 - dist / b.radius
      let strength = t * t * (3 - 2 * t)
      var w = layer.edits[j] ?? skin.weights[j]
      var other = [UInt32: Float]()
      for k in 0..<4 where w.factors[k] > 0 { other[w.joints[k], default: 0] += w.factors[k] }
      let old = other.removeValue(forKey: UInt32(slot)) ?? 0
      let amount = min(1, max(0, old + strength * (b.weight - old)))
      var ranked = other.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
      if ranked.isEmpty { ranked = [(UInt32(slot == 0 ? 1 : slot - 1), 1)] }
      let tail = ranked.prefix(3)
      let sum = tail.reduce(Float(0)) { $0 + $1.value }
      w.joints = [UInt32(slot), 0, 0, 0]
      w.factors = [amount, 0, 0, 0]
      for (k, pair) in tail.enumerated() {
        w.joints[k + 1] = pair.key
        w.factors[k + 1] = (1 - amount) * (pair.value / sum)
      }
      layer.edits[j] = w
    }
    layer.revision = UUID()
    return layer
  }
}

extension VertexMotion {
  public func influences(_ index: Int) -> [Float] {
    weights.map { w in
      var v: Float = 0
      for j in 0..<4 where w.joints[j] == UInt32(index) { v += w.factors[j] }
      return v
    }
  }
}
