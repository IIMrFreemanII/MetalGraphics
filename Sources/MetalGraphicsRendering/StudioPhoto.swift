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

/// What draws the picture on a camera's film. `straight` keeps lines straight. A `fisheye` gives each degree from its axis the same room, as many of them on a millimetre of film as a straight lens
/// that sees as much as the camera has in its middle. A `panorama` is no lens: all around from left to right and from straight up to straight down, level, with what the camera faces in its middle.
public enum StudioLens: String, CaseIterable, Codable, Sendable { case straight, fisheye, panorama }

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
  public var lens = StudioLens.straight
  /// How much further out a straight lens draws what belongs in a corner of the picture, as a part of the way from its middle, from -0.3 to 0.15: below 0 lines bulge, above they pinch.
  public var distortion: Float = 0
  /// How far the plane of what is sharp is turned out of the picture's own, in radians up to 89 degrees: with x what is further to the right is sharp further away, with y what is higher up.
  public var tilt = SIMD2<Float>.zero
  /// How many times as high as wide the lens is, from 1 to 4, as those for wide films are: what is not sharp gets oval.
  public var squeeze: Float = 1
  /// How long the camera takes to read a picture from its upper edge to its lower one, in seconds up to 0.25. What moves fast leans then.
  public var readout: Float = 0
  /// How many stops less light gets to a corner of the picture than to its middle, from 0 to 4.
  public var vignette: Float = 0
  /// How far apart the lens draws red and blue, as a part of the way from the middle of the picture to where they are, from 0 to 0.02.
  public var fringes: Float = 0
  /// The grain of film of this speed (ISO), from 100 to 409,600. Nil is none.
  public var grain: Float?
  /// The absolute path of a `.cube` table of colours, applied last to what a display shows. Nil is none.
  public var table: String?
  /// How much of what the table does is done, from 0 to 1.
  public var tableStrength: Float = 1
  public init() {}

  /// What makes a picture look like a photo, together with the tone `agx`.
  public static let usual: Self = {
    var photo = Self()
    (photo.fStop, photo.focus, photo.catsEye, photo.autoExposure, photo.glare, photo.contrast) = (4, .middle, 0.5, true, 0.04, 1.2)
    return photo
  }()
  /// The same with a little of what a real lens and film do wrong.
  public static let worn: Self = {
    var photo = usual
    (photo.distortion, photo.vignette, photo.fringes, photo.grain) = (-0.01, 0.7, 0.001, 400)
    return photo
  }()

  /// Why no camera can be set so, or nil when one can.
  public var problem: String? {
    func isIn(_ value: Float?, _ range: ClosedRange<Float>) -> Bool { value.map(range.contains) ?? true }
    guard isIn(fStop, 0.7...64) else { return "The f-number must be 0.7...64." }
    guard blades == 0 || (3...16).contains(blades) else { return "A lens has 3...16 blades, or 0 for a round one." }
    guard isIn(catsEye, 0...1), isIn(glare, 0...1), isIn(contrast, 0.5...2), isIn(whiteBalance, 1500...25000) else { return "The settings of its pictures are out of range." }
    guard isIn(distortion, -0.3...0.15) else { return "A lens can bend lines by -30 to 15 percent." }
    guard tilt.x.isFinite, tilt.y.isFinite, simd_abs(tilt).max() <= 1.56 else { return "What is sharp can be tilted by at most 89 degrees." }
    guard isIn(squeeze, 1...4) else { return "A lens can be 1 to 4 times as high as wide." }
    guard isIn(readout, 0...0.25), isIn(vignette, 0...4), isIn(fringes, 0...0.02), isIn(grain, 100...409_600) else { return "The flaws of its lens and film are out of range." }
    guard isIn(tableStrength, 0...1) else { return "The strength of its table of colours must be 0...1." }
    switch focus {
    case .distance(let metres): guard metres > 0, metres <= 100_000 else { return "What is sharp must be up to 100,000 metres away." }
    case .point(let point): guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { return "The point that is sharp must be somewhere." }
    case .target, .object, .middle: break
    }
    return nil
  }
}

extension LensFocus: Codable {
  private enum CodingKeys: String, CodingKey { case object }
  /// `target`, `middle`, metres, a point, or `{"object": id}`.
  public init(from decoder: any Decoder) throws {
    if let c = try? decoder.container(keyedBy: CodingKeys.self) {
      self = .object(try c.decode(UUID.self, forKey: .object))
      return
    }
    let c = try decoder.singleValueContainer()
    if let metres = try? c.decode(Float.self) { self = .distance(metres) } else if let point = try? c.decode(SIMD3<Float>.self) { self = .point(point) } else {
      switch try c.decode(String.self) {
      case "target": self = .target
      case "middle": self = .middle
      case let word: throw DecodingError.dataCorruptedError(in: c, debugDescription: "Nothing is sharp at \"\(word)\".")
      }
    }
  }
  public func encode(to encoder: any Encoder) throws {
    if case .object(let id) = self {
      var c = encoder.container(keyedBy: CodingKeys.self)
      return try c.encode(id, forKey: .object)
    }
    var c = encoder.singleValueContainer()
    switch self {
    case .target, .object: try c.encode("target")
    case .middle: try c.encode("middle")
    case .distance(let metres): try c.encode(metres)
    case .point(let point): try c.encode(point)
    }
  }
}

/// Only what is not as in a new one is written, so that what comes later changes no file that does not use it.
extension StudioPhoto: Codable {
  private enum CodingKeys: String, CodingKey {
    case fStop, focus, blades, catsEye, autoExposure, whiteBalance, glare, contrast, lens, distortion, tilt, squeeze, readout, vignette, fringes, grain, table, tableStrength
  }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init()
    func take<T: Decodable>(_ value: inout T, _ key: CodingKeys) throws { if let found = try c.decodeIfPresent(T.self, forKey: key) { value = found } }
    fStop = try c.decodeIfPresent(Float.self, forKey: .fStop)
    whiteBalance = try c.decodeIfPresent(Float.self, forKey: .whiteBalance)
    grain = try c.decodeIfPresent(Float.self, forKey: .grain)
    table = try c.decodeIfPresent(String.self, forKey: .table)
    try take(&focus, .focus)
    try take(&blades, .blades)
    try take(&catsEye, .catsEye)
    try take(&autoExposure, .autoExposure)
    try take(&glare, .glare)
    try take(&contrast, .contrast)
    try take(&lens, .lens)
    try take(&distortion, .distortion)
    try take(&tilt, .tilt)
    try take(&squeeze, .squeeze)
    try take(&readout, .readout)
    try take(&vignette, .vignette)
    try take(&fringes, .fringes)
    try take(&tableStrength, .tableStrength)
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    let new = Self()
    func give<T: Encodable & Equatable>(_ path: KeyPath<Self, T>, _ key: CodingKeys) throws { if self[keyPath: path] != new[keyPath: path] { try c.encode(self[keyPath: path], forKey: key) } }
    try give(\.fStop, .fStop)
    try give(\.focus, .focus)
    try give(\.blades, .blades)
    try give(\.catsEye, .catsEye)
    try give(\.autoExposure, .autoExposure)
    try give(\.whiteBalance, .whiteBalance)
    try give(\.glare, .glare)
    try give(\.contrast, .contrast)
    try give(\.lens, .lens)
    try give(\.distortion, .distortion)
    try give(\.tilt, .tilt)
    try give(\.squeeze, .squeeze)
    try give(\.readout, .readout)
    try give(\.vignette, .vignette)
    try give(\.fringes, .fringes)
    try give(\.grain, .grain)
    try give(\.table, .table)
    try give(\.tableStrength, .tableStrength)
  }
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
