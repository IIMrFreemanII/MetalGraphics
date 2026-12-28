import Foundation
import simd

/// What the lens of a picture is set to: whatever is as far ahead of the camera is sharp.
public enum LensFocus: Equatable, Sendable {
  /// What the camera circles.
  case target
  /// So many metres ahead of the camera.
  case distance(Float)
  case point(SIMD3<Float>)
  /// This object, where the way from the camera to its middle first meets it.
  case object(UUID)
  /// Whatever is in the middle of the picture.
  case middle
}

/// What a camera adds to a path traced picture besides its place, its angle and `StudioSettings.exposure`. `OrbitCamera.find` and `StudioSettings.seen` work out the lens for any renderer.
/// The rest only the path tracer on NVIDIA GPUs shows yet: Metal draws the tone `agx` as `filmic`, and all else of this as it usually is.
public struct StudioPhoto: Equatable, Sendable {
  /// How far the lens is open, as the f-number of one for 35 mm film that sees as much as the camera does. Nil is what `StudioSettings.aperture` says in metres.
  public var fStop: Float?
  public var focus = LensFocus.target
  /// How many blades the lens closes with, from 3 to 16: what is not sharp gets as many corners. 0 is a round one.
  public var blades = 0
  /// How far the rim of the lens is in the way at a corner of the picture, as a part of its radius, from 0 to 1. What is not sharp there gets narrow like a cat's eye, and the corners get
  /// darker.
  public var catsEye: Float = 0
  /// Whether the picture's exposure is what a light meter says, with `StudioSettings.exposure` on top of it.
  public var autoExposure = false
  /// The light that looks white, in kelvin. Nil leaves colours as they are, as 6504 does.
  public var whiteBalance: Float?
  /// How much of the light the lens spreads into soft rings around where it came from, from 0 to 1.
  public var glare: Float = 0
  /// How steep the tone `agx` is, and how strong its colours: 1 as it was made.
  public var contrast: Float = 1
  public init() {}

  /// What makes a picture look like a photo, together with the tone `agx`.
  public static let usual: Self = {
    var photo = Self()
    (photo.fStop, photo.focus, photo.catsEye, photo.autoExposure, photo.glare, photo.contrast) = (4, .middle, 0.5, true, 0.04, 1.2)
    return photo
  }()
}

/// What a `LensFocus` is once it was looked for in a scene. In later pictures of a film it goes with the object that was found, so that this stays sharp.
public struct FoundFocus: Sendable {
  enum Place {
    case target, ahead(Float), point(SIMD3<Float>)
    /// So much nearer than an object's middle.
    case object(UUID, nearer: Float)
    /// The same, but as far away as it was while the object stands where it stood: then only the camera moves, and not away from it.
    case seen(UUID, nearer: Float, stood: SIMD3<Float>, away: Float)
  }
  var place: Place

  /// How far ahead of the camera that is now. Nil for what the camera circles, which it also is when the object is gone or behind the camera.
  public func distance(for camera: OrbitCamera, in scene: RenderScene) -> Float? {
    func away(_ point: SIMD3<Float>, _ nearer: Float = 0) -> Float? {
      let depth = camera.depth(of: point) - nearer
      return depth > 0.001 ? depth : nil
    }
    func middle(_ id: UUID) -> SIMD3<Float>? { scene.objects.first { $0.id == id }.map(OrbitCamera.middle) }
    switch place {
    case .target: return nil
    case .ahead(let distance): return distance
    case .point(let point): return away(point)
    case .object(let id, let nearer): return middle(id).flatMap { away($0, nearer) }
    case .seen(let id, let nearer, let stood, let first): return middle(id).flatMap { $0 == stood ? first : away($0, nearer) }
    }
  }
}

extension OrbitCamera {
  /// Looks for what a lens is set to. `hiding` are objects that the picture does not show.
  public func find(_ focus: LensFocus, viewportSize: SIMD2<Float>, in scene: RenderScene, hiding: Set<UUID> = []) -> FoundFocus {
    func object(_ id: UUID) -> SceneObject? { scene.objects.first { $0.id == id } }
    switch focus {
    case .target: return .init(place: .target)
    case .distance(let distance): return .init(place: .ahead(distance))
    case .point(let point): return .init(place: .point(point))
    case .object(let id):
      guard let found = object(id) else { return .init(place: .target) }
      let middle = Self.middle(found), others = Set(scene.objects.map(\.id)).subtracting([id])
      let met = hit(from: position, along: simd_normalize(middle - position), scene: scene, hiding: others)
      return .init(place: .object(id, nearer: met.map { depth(of: middle) - depth(of: $0.point) } ?? 0))
    case .middle:
      guard let met = hit(at: viewportSize / 2, viewportSize: viewportSize, scene: scene, hiding: hiding), let found = object(met.id) else { return .init(place: .target) }
      let middle = Self.middle(found), away = depth(of: met.point)
      return .init(place: .seen(met.id, nearer: depth(of: middle) - away, stood: middle, away: away))
    }
  }
}

extension StudioSettings {
  /// Whether a picture with these has a lens that not everything is sharp for.
  public var hasLens: Bool { aperture > 0 || photo.fStop != nil }

  /// The same for one picture: the radius of its lens in metres, and how far away it is sharp.
  public func seen(by camera: OrbitCamera, viewportSize: SIMD2<Float>, in scene: RenderScene, focus: FoundFocus) -> Self {
    var settings = self
    if let stop = photo.fStop { settings.aperture = camera.lensRadius(fStop: stop, viewportSize: viewportSize) }
    settings.photo.fStop = nil
    settings.photo.focus = focus.distance(for: camera, in: scene).map(LensFocus.distance) ?? .target
    return settings
  }
}
