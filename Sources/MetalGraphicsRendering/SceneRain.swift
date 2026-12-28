import Foundation
import MetalGraphicsEffects
import simd

/// Rain as it falls now, and the drops that wheels throw up from a wet road. Which of the drops there are depends on who looks: they are made for a camera when a scene is drawn.
/// An effect that plays gives a scene a new one for every picture.
public struct SceneRain: Equatable, Sendable {
  /// The object it stands for, which is hidden with it.
  public var id: UUID
  public var fall: RainFall
  /// What the drops end on.
  public var tops: TopMap
  /// How long it has rained.
  public var seconds: Double
  /// How plainly drops show, 1 as they do.
  public var strength: Float
  /// Seconds that a shutter is open for each drop, which makes it as long.
  public var open: Float
  /// Drops that are there for whoever looks.
  public var spray: [RainFall.Drop]
  public var look: WaterLook

  public init(id: UUID, fall: RainFall, tops: TopMap, seconds: Double, strength: Float = 1, open: Float = 0.004, spray: [RainFall.Drop] = [], look: WaterLook = WaterLook()) {
    (self.id, self.fall, self.tops, self.seconds, self.strength, self.open, self.spray, self.look) = (id, fall, tops, seconds, strength, open, spray, look)
  }

  /// The same some seconds later, as a shutter sees it that is `open` for each drop.
  public func after(_ time: Float, open: Float? = nil) -> SceneRain {
    var next = self
    next.open = open ?? self.open
    next.seconds += Double(time)
    for i in spray.indices { next.spray[i].position += spray[i].velocity * time }
    return next
  }

  /// What of it a camera sees. In a viewport, which has to be on time, there are fewer drops, each of which stands for more.
  /// `allAround` for a lens that sees everywhere, a fisheye or a panorama.
  func view(_ camera: OrbitCamera, aspect: Float, live: Bool, allAround: Bool = false) -> (eye: SIMD3<Float>, view: RainFall.View) {
    let most = live ? 12_000 : 40_000, near: Float = live ? 1 : 3
    if allAround { return (camera.position, .init(forward: [0, 0, -1], cosine: -1, most: most, near: near)) }
    // Without a perspective there is no place that one looks from.
    guard camera.projection == .perspective else { return (camera.target, .init(forward: [0, 0, -1], cosine: -1, most: most, near: near)) }
    // A shifted lens has one corner further from its axis than the others.
    let eye = camera.position, high = tan(camera.fieldOfView / 2), x = aspect + abs(camera.shift.x), y = 1 + abs(camera.shift.y)
    let corner = high * (y * y + x * x).squareRoot()
    return (eye, .init(forward: simd_normalize(camera.target - eye), cosine: 1 / (1 + 1.1 * corner * corner).squareRoot(), most: most, near: near))
  }
  /// The drops that a camera sees, and the splashes, for `WaterMesh.rain`. `live` for a viewport.
  public func drops(seen camera: OrbitCamera, aspect: Float, live: Bool, allAround: Bool = false) -> (drops: [RainFall.Drop], splashes: [SIMD4<Float>]) {
    let (eye, view) = view(camera, aspect: aspect, live: live, allAround: allAround), found = fall.drops(near: eye, at: seconds, view: view, tops: tops)
    // Spray is a cloud of drops, of which one cannot see that every other one is missing.
    let thin = live && spray.count > view.most ? (spray.count + view.most - 1) / view.most : 1
    return (found.drops + (thin > 1 ? stride(from: 0, to: spray.count, by: thin).map {
      var one = spray[$0]
      one.more *= Float(thin)
      return one
    } : spray), found.splashes)
  }
}
