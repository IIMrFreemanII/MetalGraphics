import Foundation
import Metal
import MetalGraphicsEffects
import simd

/// The drops of the last pictures by who looked at them, so that a picture of many samples makes them once.
struct RainStore {
  private struct Seen: Equatable {
    var rain: SceneRain
    var camera: OrbitCamera
    var aspect: Float
    var live: Bool
  }
  private var known = [(seen: Seen, water: SceneWater)]()
  /// As many as an open shutter has moments.
  private static let most = 8

  /// The water of a scene with its rain.
  mutating func water(_ scene: RenderScene, _ camera: OrbitCamera, aspect: Float, live: Bool, on device: any MTLDevice) throws -> [SceneWater] {
    guard !scene.rain.isEmpty else {
      if !known.isEmpty { known = [] }
      return scene.water
    }
    return try scene.water + scene.rain.map { rain in
      let seen = Seen(rain: rain, camera: camera, aspect: aspect, live: live)
      if let i = known.firstIndex(where: { $0.seen == seen }) { return known[i].water }
      let drops = rain.drops(seen: camera, aspect: aspect, live: live)
      let water = SceneWater(id: rain.id, mesh: try WaterMesh.rain(drops.drops, splashes: drops.splashes, open: rain.open, strength: rain.strength, on: device), look: rain.look, isFine: true)
      known.append((seen, water))
      if known.count > Self.most { known.removeFirst() }
      return water
    }
  }
}
