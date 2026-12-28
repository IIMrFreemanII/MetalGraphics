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
  /// Keeps the place of others while nobody sees any: it is there for no part of the time.
  private static let unseen = RainFall.Drop(position: .zero, velocity: .zero, diameter: 1, more: 0)

  /// The drops of a rain as somebody saw them last, for whoever only has to know that there are some.
  func last(of rain: SceneRain, on device: any MTLDevice) -> SceneWater? {
    known.last { $0.seen.rain.id == rain.id }?.water
      ?? (try? WaterMesh.rain([Self.unseen], splashes: [], open: 1, on: device)).map { SceneWater(id: rain.id, mesh: $0, look: rain.look, isFine: true) }
  }

  /// The water of a scene with its rain.
  mutating func water(_ scene: RenderScene, _ camera: OrbitCamera, aspect: Float, live: Bool, on device: any MTLDevice) throws -> [SceneWater] {
    guard !scene.rain.isEmpty else {
      if !known.isEmpty { known = [] }
      return scene.water
    }
    return try scene.water + scene.rain.map { rain in
      let seen = Seen(rain: rain, camera: camera, aspect: aspect, live: live)
      if let i = known.firstIndex(where: { $0.seen == seen }) { return known[i].water }
      var drops = rain.drops(seen: camera, aspect: aspect, live: live)
      if drops.drops.isEmpty, drops.splashes.isEmpty { drops.drops = [Self.unseen] }
      let water = SceneWater(id: rain.id, mesh: try WaterMesh.rain(drops.drops, splashes: drops.splashes, open: rain.open, strength: rain.strength, on: device), look: rain.look, isFine: true)
      known.append((seen, water))
      if known.count > Self.most { known.removeFirst() }
      return water
    }
  }
}
