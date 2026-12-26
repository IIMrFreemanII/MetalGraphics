import Foundation
import simd

/// How a renderer cuts surfaces with relief into triangles.
public struct ReliefPolicy: Hashable, Sendable {
  /// The most triangles that all relief of a scene may have. Above it every triangle grows alike.
  public var limit: Int
  /// Cuts for the camera of each frame, about a pixel fine where it looks, instead of by the
  /// material's `detail`. For stills: the surfaces are cut again when the camera moves.
  public var followsCamera: Bool

  public init(limit: Int = 1_500_000, followsCamera: Bool = false) {
    self.limit = limit
    self.followsCamera = followsCamera
  }
  /// For a finished picture.
  public static let still = Self(limit: 6_000_000, followsCamera: true)
}

/// What a cut surface is cut from: everything that changes its triangles, and nothing that only
/// moves their points. An edited height moves the points of the same triangles.
struct ReliefCut: Hashable {
  let object: UUID
  let scale: SIMD3<Float>
  /// How far from a sharp edge its two sides still move together.
  let band: Float
  let detail: Float
  let limit: Int
  /// Whether its height follows texture coordinates, so that both sides of a seam have to agree.
  let mapped: Bool
  let view: ReliefView?
  /// Only a view needs to know where the object is.
  let place: SceneTransform?

  init?(_ object: SceneObject, _ policy: ReliefPolicy, _ view: ReliefView?) {
    // The figures of a crowd share one rest, and have no relief of their own.
    guard let relief = object.material.relief, (object.deformation?.walkers ?? 1) == 1 else { return nil }
    self.object = object.id
    scale = ReliefShape.kept(simd_abs(object.transform.scale))
    band = ReliefShape.band(relief.depth)
    detail = relief.detail
    limit = policy.limit
    mapped = object.material.graph?.isMapped == true
    self.view = policy.followsCamera && object.mesh?.copies == nil ? view : nil
    place = self.view == nil ? nil : object.transform
  }

  /// The same without what only tells one cut from another.
  var shape: ReliefShape { ReliefShape(scale: scale, band: band, detail: detail, mapped: mapped, view: view, model: place?.matrix) }

  func hash(into h: inout Hasher) {
    h.combine(object)
    h.combine(detail)
  }
}

/// What of a material moves its points. The same look needs no new cut.
struct ReliefLook: Equatable {
  let graph: MaterialGraph?
  let relief: MaterialRelief
  let scale: SIMD3<Float>
  /// What controls have set of the material. Only what reaches the height moves points.
  let driven: [String: Float]?

  init?(_ o: SceneObject) {
    guard let relief = o.material.relief else { return nil }
    graph = o.material.graph
    driven = o.driven
    self.relief = relief
    scale = simd_abs(o.transform.scale)
  }
  static func == (a: Self, b: Self) -> Bool {
    guard a.relief == b.relief, a.scale == b.scale, a.graph == b.graph else { return false }
    return a.driven == b.driven || a.graph?.raised.allSatisfy { a.driven?[$0] == b.driven?[$0] } != false
  }
}
