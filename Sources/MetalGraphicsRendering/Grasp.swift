import Foundation
import simd

/// The owning scene root supplies the first frame. Offsets are in each
/// frame's local space. The start tick is inclusive and release is exclusive.
public struct Grasp: Codable, Sendable, Equatable {
  public let id: UUID
  public let source: String
  public let target: UUID
  public let frame: String
  public let offset, targetOffset: SIMD3<Float>
  public let gap: Float?
  public let start: Int
  public var release: Int?
  public let compliance, breakDistance: Float
  public init(
    id: UUID = UUID(), source: String, target: UUID, frame: String,
    offset: SIMD3<Float> = .zero, targetOffset: SIMD3<Float> = .zero,
    gap: Float? = nil, start: Int = 0, release: Int? = nil, compliance: Float = 0,
    breakDistance: Float = 0
  ) {
    self.id = id
    self.source = source
    self.target = target
    self.frame = frame
    self.offset = offset
    self.targetOffset = targetOffset
    self.gap = gap
    self.start = start
    self.release = release
    self.compliance = compliance
    self.breakDistance = breakDistance
  }
  public func active(at tick: Int) -> Bool { tick >= start && tick < (release ?? 721) }
}
extension RenderScene {
  public func validateGrasps() throws {
    var ids = Set<UUID>()
    let table = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    for root in objects {
      if let layer = root.anatomyLayer, layer != .surface {
        guard root.assembly?.definition.parents.contains(where: { $0 >= 0 }) == true else {
          throw StudioError.invalid("Anatomy needs an articulated assembly")
        }
      }
      guard let links = root.grasps else { continue }
      for g in links {
        guard ids.insert(g.id).inserted, root.id != g.target, let other = table[g.target],
          root.assembly?.definition.frameIDs.contains(g.source) == true,
          other.assembly?.definition.frameIDs.contains(g.frame) == true,
          (0...720).contains(g.start), (g.release ?? 721) > g.start, (g.release ?? 721) <= 721,
          (0...10000).contains(g.gap ?? 0), (0...1).contains(g.compliance),
          (0...10000).contains(g.breakDistance),
          length(g.offset) <= 10000, length(g.targetOffset) <= 10000
        else {
          throw StudioError.invalid(
            "Check grasp frames, distinct characters, offsets and tick range")
        }
      }
    }
  }
}
