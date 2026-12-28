import Foundation
import MetalGraphicsEffects
import simd

/// The water of an effect as it stands now: what a scene shows of it. An effect that plays gives a scene a new one for every picture.
public struct SceneWater: Equatable, Sendable {
  /// The object it stands for, which is hidden with it.
  public var id: UUID
  /// The surface, with drops as small balls and bubbles as holes. Nothing of it is drawn where it has no triangles.
  public var mesh: WaterMesh
  /// White and matt: what bubbles that lie close together look like.
  public var foam: WaterMesh?
  public var look: WaterLook
  /// Falling drops, as `WaterMesh.rain` makes them: light bends in each as in a ball, and goes by it as often as the first number for patterns of its points says.
  /// Only who looks at them meets them.
  public var isFine: Bool

  public init(id: UUID, mesh: WaterMesh, foam: WaterMesh? = nil, look: WaterLook = WaterLook(), isFine: Bool = false) {
    (self.id, self.mesh, self.foam, self.look, self.isFine) = (id, mesh, foam, look, isFine)
  }
  public static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.mesh === b.mesh && a.foam === b.foam && a.look == b.look && a.isFine == b.isFine }

  /// What light of each colour loses in a metre of it.
  static func absorption(_ look: WaterLook) -> SIMD3<Float> {
    let c = simd_clamp(look.color, SIMD3(repeating: 0.002), .one)
    func linear(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    return SIMD3(-log(linear(c.x)), -log(linear(c.y)), -log(linear(c.z))) / max(look.depth, 1e-4)
  }
  /// Water and foam as objects of a scene, with materials that the renderer knows. Their triangles come from the GPU: who draws a scene in another way than `SceneGPU` reads them.
  public func objects() -> [(object: SceneObject, mesh: WaterMesh)] {
    var glass = SceneMaterial(baseColor: .one, roughness: 0.035)
    (glass.transmission, glass.ior, glass.absorption) = (1, 1.333, Self.absorption(look))
    var all = [(SceneObject(shape: .mesh, name: "Water", id: Self.name(id, 1), material: glass), mesh)]
    if let foam { all.append((SceneObject(shape: .mesh, name: "Foam", id: Self.name(id, 2), material: SceneMaterial(baseColor: [0.93, 0.95, 0.96], roughness: 0.7)), foam)) }
    return all
  }
  /// The same from picture to picture, so that nothing is made anew but the triangles.
  private static func name(_ id: UUID, _ which: UInt8) -> UUID {
    var bytes = id.uuid
    bytes.0 ^= 0x5a
    bytes.15 ^= which
    return UUID(uuid: bytes)
  }
}

/// Triangles that the GPU gives for each picture, and how many of them the renderer has room for. Only another room makes it lay out its geometry again.
struct FluidRoom: Equatable, Sendable {
  struct Size: Hashable, Sendable {
    var vertices, triangles: Int
    /// `SceneWater.isFine`
    var isFine = false
    /// Grows by half more than is needed, and shrinks when it is much too large. Of rain there are more or fewer drops with every look: it starts with room for all that a viewport shows.
    static func fitting(_ mesh: WaterMesh, _ old: Size?, isFine: Bool = false) -> Size {
      func room(_ need: Int, _ old: Int?, _ least: Int) -> Int {
        if let old, need <= old, need > old / 8 || old <= least { return old }
        return max(least, (need + need / 2 + 4095) / 4096 * 4096)
      }
      return Size(vertices: room(mesh.vertexCount, old?.vertices, isFine ? 6 * 4096 * 8 : 4096), triangles: room(mesh.triangleCount, old?.triangles, isFine ? 8 * 4096 * 8 : 4096), isFine: isFine)
    }
  }
  var size: Size
  var mesh: WaterMesh
  static func == (a: Self, b: Self) -> Bool { a.size == b.size && a.mesh === b.mesh }
}
