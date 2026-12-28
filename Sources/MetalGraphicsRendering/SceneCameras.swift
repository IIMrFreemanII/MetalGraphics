import Foundation
import simd

/// Two moments of the timeline are the same when they are closer than half a tick, which is 1/120 s.
private let sameTime: Float = 0.5 / 120

/// How pictures are taken with a camera: what `StudioSettings` has of that, without how finely they are drawn.
public struct CameraSettings: Equatable, Sendable, Codable {
  public var tone = ToneCurve.classic
  /// In stops.
  public var exposure: Float = 0
  /// The radius of the lens in metres, where `photo` has no f-number.
  public var aperture: Float = 0
  public var photo = StudioPhoto()
  public init() {}

  private enum CodingKeys: String, CodingKey { case tone, exposure, aperture, photo }
  /// Only what is not as in new ones is in a file.
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if let word = try c.decodeIfPresent(String.self, forKey: .tone) {
      guard let found = ToneCurve(rawValue: word) else { throw DecodingError.dataCorruptedError(forKey: .tone, in: c, debugDescription: "There is no tone \"\(word)\".") }
      tone = found
    }
    exposure = try c.decodeIfPresent(Float.self, forKey: .exposure) ?? 0
    aperture = try c.decodeIfPresent(Float.self, forKey: .aperture) ?? 0
    photo = try c.decodeIfPresent(StudioPhoto.self, forKey: .photo) ?? StudioPhoto()
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    if tone != .classic { try c.encode(tone.rawValue, forKey: .tone) }
    if exposure != 0 { try c.encode(exposure, forKey: .exposure) }
    if aperture != 0 { try c.encode(aperture, forKey: .aperture) }
    if photo != StudioPhoto() { try c.encode(photo, forKey: .photo) }
  }
}

extension StudioSettings {
  /// What a camera that a scene keeps takes along of these.
  public var camera: CameraSettings {
    get {
      var settings = CameraSettings()
      (settings.tone, settings.exposure, settings.aperture, settings.photo) = (tone, exposure, aperture, photo)
      return settings
    }
    set { (tone, exposure, aperture, photo) = (newValue.tone, newValue.exposure, newValue.aperture, newValue.photo) }
  }
}

/// Where a camera is at a moment of the timeline, and what its lens does there.
public struct CameraKey: Equatable, Sendable, Codable {
  /// In seconds from the start of the timeline.
  public var time: Float
  public var target: SIMD3<Float>, distance: Float
  /// Not wrapped: from 0 to 2π the camera goes once round what it circles.
  public var yaw: Float, pitch: Float
  /// As in `OrbitCamera`.
  public var fieldOfView: Float, roll: Float
  /// What is sharp then. Nil leaves it to the keys that say it, or to the camera's settings when none does. Never `.middle`: what is there has to be looked for first.
  public var focus: LensFocus?

  public init(time: Float, view: OrbitCamera, focus: LensFocus? = nil) {
    self.time = time
    (target, distance, yaw, pitch) = (view.target, view.distance, view.yaw, view.pitch)
    (fieldOfView, roll) = (view.fieldOfView, view.roll)
    self.focus = focus
  }

  private enum CodingKeys: String, CodingKey { case time, target, distance, yaw, pitch, fieldOfView, roll, focus }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    time = try c.decode(Float.self, forKey: .time)
    target = try c.decode(SIMD3<Float>.self, forKey: .target)
    distance = try c.decode(Float.self, forKey: .distance)
    yaw = try c.decode(Float.self, forKey: .yaw)
    pitch = try c.decode(Float.self, forKey: .pitch)
    fieldOfView = try c.decodeIfPresent(Float.self, forKey: .fieldOfView) ?? OrbitCamera.usualFieldOfView
    roll = try c.decodeIfPresent(Float.self, forKey: .roll) ?? 0
    focus = try c.decodeIfPresent(LensFocus.self, forKey: .focus)
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(time, forKey: .time)
    try c.encode(target, forKey: .target)
    try c.encode(distance, forKey: .distance)
    try c.encode(yaw, forKey: .yaw)
    try c.encode(pitch, forKey: .pitch)
    if fieldOfView != OrbitCamera.usualFieldOfView { try c.encode(fieldOfView, forKey: .fieldOfView) }
    if roll != 0 { try c.encode(roll, forKey: .roll) }
    try c.encodeIfPresent(focus, forKey: .focus)
  }
}

/// A camera that a scene keeps under a name.
public struct SceneCamera: Identifiable, Equatable, Sendable, Codable {
  public static let longestName = 48, mostKeys = 1000
  public var id: UUID, name: String
  /// Its lens, its lean, its shift and its projection, and where it stands while it has no keys.
  public var view: OrbitCamera
  public var settings: CameraSettings
  /// In the order of their times.
  public private(set) var keys: [CameraKey]
  /// Whether it goes at an even speed from its first key on and up to its last, as round a turntable. If not it starts and stops softly.
  public var isEven: Bool
  /// The vehicle that it goes with. Where it stands is then as seen from where that one begins its way.
  public var follows: UUID?

  public init(id: UUID = UUID(), name: String, view: OrbitCamera, settings: CameraSettings = .init(), keys: [CameraKey] = [], isEven: Bool = false,
              follows: UUID? = nil) {
    self.id = id
    self.name = name
    self.view = view
    self.settings = settings
    self.keys = keys.sorted { $0.time < $1.time }
    self.isEven = isEven
    self.follows = follows
  }

  /// Whether it is ever elsewhere, or sees otherwise, than at another moment.
  public var moves: Bool {
    guard let first = keys.first else { return false }
    return keys.dropFirst().contains { key in
      var then = key
      then.time = first.time
      return then != first
    }
  }

  /// The curve through values at moments of the timeline, at one moment.
  private func curve(_ values: [RigKey], at seconds: Float) -> Float {
    ControlCurve(values, joins: false, soft: !isEven).value(seconds)
  }

  /// Where it is so many seconds from the start of the timeline, and with which lens.
  public func view(at seconds: Float) -> OrbitCamera {
    guard let first = keys.first else { return view }
    // What all keys share is taken from the first one, to the bit.
    func isShared(_ value: (CameraKey) -> Float) -> Bool {
      let shared = value(first)
      return keys.allSatisfy { value($0) == shared }
    }
    func now(_ value: (CameraKey) -> Float) -> Float {
      isShared(value) ? value(first) : curve(keys.map { RigKey($0.time, value($0)) }, at: seconds)
    }
    var camera = view
    camera.place(target: [now { $0.target.x }, now { $0.target.y }, now { $0.target.z }], distance: now { $0.distance }, yaw: now { $0.yaw }, pitch: now { $0.pitch })
    // A lens goes by its focal length.
    camera.setFieldOfView(isShared { $0.fieldOfView } ? first.fieldOfView : 2 * atan(1 / now { 1 / tan($0.fieldOfView / 2) }))
    camera.setRoll(now { $0.roll })
    return camera
  }

  /// How far ahead of it things are sharp then, where its keys say so: `away` tells how far what a key names is from it at that moment,
  /// nil for what the camera circles. Nil when no key says it.
  public func focus(at seconds: Float, away: (LensFocus) -> Float?) -> Float? {
    let said = keys.compactMap { key in key.focus.map { (time: key.time, focus: $0) } }
    guard !said.isEmpty else { return nil }
    // Through one over the metres, so that the blur changes evenly.
    let values = said.map { RigKey($0.time, 1 / max(away($0.focus) ?? view(at: seconds).distance, 0.001)) }
    return 1 / curve(values, at: seconds)
  }

  /// Adds a key, or puts it in the place of one at its time. Its yaw is turned by whole rounds until it is nearest to where the camera
  /// would be then without it, so that it goes the shorter way.
  public mutating func put(_ key: CameraKey) {
    var key = key
    if !keys.isEmpty { key.yaw += ((view(at: key.time).yaw - key.yaw) / (2 * .pi)).rounded() * 2 * .pi }
    if let at = index(at: key.time) {
      keys[at] = key
    } else {
      keys.insert(key, at: keys.firstIndex { $0.time > key.time } ?? keys.endIndex)
    }
  }

  private func index(at seconds: Float) -> Int? { keys.firstIndex { abs($0.time - seconds) < sameTime } }

  /// Takes away the key at a time. False when there is none.
  @discardableResult public mutating func removeKey(at seconds: Float) -> Bool {
    guard let at = index(at: seconds) else { return false }
    keys.remove(at: at)
    return true
  }

  public mutating func removeKeys() { keys.removeAll() }

  /// Has two keys instead of all it had, between which it goes so many times round what it circles, to its right when there are more than none,
  /// at an even speed. It begins where it is at `start`.
  public mutating func goRound(_ turns: Float, from start: Float, to end: Float) {
    guard end > start else { return }
    let there = view(at: start)
    let focus = keys.filter { $0.focus != nil }.min { abs($0.time - start) < abs($1.time - start) }?.focus
    var last = CameraKey(time: end, view: there, focus: focus)
    last.yaw += turns * 2 * .pi
    keys = [CameraKey(time: start, view: there, focus: focus), last]
    isEven = true
  }

  /// Why there can be no such camera, or nil when there can.
  public var problem: String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...Self.longestName).contains(trimmed.count), !name.contains(where: \.isNewline) else {
      return "Its name must be one line of 1 to \(Self.longestName) characters."
    }
    guard keys.count <= Self.mostKeys else { return "It can have at most \(Self.mostKeys) keys." }
    func isStance(_ target: SIMD3<Float>, _ distance: Float, _ yaw: Float, _ pitch: Float, _ fieldOfView: Float, _ roll: Float) -> Bool {
      target.isFiniteVector && (0.05...10000).contains(distance) && abs(yaw) <= 10000 && abs(pitch) <= .pi / 2 + 1e-5
        && (0.01...2.6).contains(fieldOfView) && abs(roll) <= 100
    }
    guard isStance(view.target, view.distance, view.yaw, view.pitch, view.fieldOfView, view.roll), view.shift.x.isFinite, view.shift.y.isFinite else {
      return "Where it stands or its lens is out of range."
    }
    var before: Float?
    for key in keys {
      guard (0...RigControl.longest).contains(key.time) else { return "The key at \(key.time) s is not within 0 to \(Int(RigControl.longest)) seconds." }
      if let before, !(key.time - before >= sameTime) { return "The key at \(key.time) s does not come after the one before it." }
      before = key.time
      guard isStance(key.target, key.distance, key.yaw, key.pitch, key.fieldOfView, key.roll) else { return "The key at \(key.time) s is out of range." }
      switch key.focus {
      case .middle: return "The key at \(key.time) s cannot focus on the middle of the picture."
      case .distance(let metres) where !(metres > 0 && metres <= 100_000): return "The key at \(key.time) s must focus up to 100,000 metres away."
      case .point(let point) where !point.isFiniteVector: return "The point that the key at \(key.time) s focuses on must be somewhere."
      default: break
      }
    }
    if let problem = settings.photo.problem { return "In the settings of its pictures: \(problem)" }
    guard abs(settings.exposure) <= 16 else { return "Its exposure must be within 16 stops." }
    guard (0...10).contains(settings.aperture) else { return "The radius of its lens must be 0 to 10 metres." }
    return nil
  }

  /// A view as it is in a file: what is nil has its usual value.
  private struct Stored: Codable {
    var target: SIMD3<Float>
    var distance, yaw, pitch: Float
    var projection: CameraProjection?
    var fieldOfView, roll: Float?
    var shift: SIMD2<Float>?
  }

  private enum CodingKeys: String, CodingKey { case id, name, view, settings, keys, even, follows }
  /// Keys are read in the order of the file, so that `problem` says when it is wrong.
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    let stored = try c.decode(Stored.self, forKey: .view)
    view = OrbitCamera(target: stored.target, distance: stored.distance, yaw: stored.yaw, pitch: stored.pitch, projection: stored.projection ?? .perspective,
                       fieldOfView: stored.fieldOfView ?? OrbitCamera.usualFieldOfView, roll: stored.roll ?? 0, shift: stored.shift ?? .zero)
    settings = try c.decodeIfPresent(CameraSettings.self, forKey: .settings) ?? CameraSettings()
    keys = try c.decodeIfPresent([CameraKey].self, forKey: .keys) ?? []
    isEven = try c.decodeIfPresent(Bool.self, forKey: .even) ?? false
    follows = try c.decodeIfPresent(UUID.self, forKey: .follows)
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(name, forKey: .name)
    let stored = Stored(target: view.target, distance: view.distance, yaw: view.yaw, pitch: view.pitch,
                        projection: view.projection == .perspective ? nil : view.projection,
                        fieldOfView: view.fieldOfView == OrbitCamera.usualFieldOfView ? nil : view.fieldOfView, roll: view.roll == 0 ? nil : view.roll,
                        shift: view.shift == .zero ? nil : view.shift)
    try c.encode(stored, forKey: .view)
    if settings != CameraSettings() { try c.encode(settings, forKey: .settings) }
    if !keys.isEmpty { try c.encode(keys, forKey: .keys) }
    if isEven { try c.encode(true, forKey: .even) }
    try c.encodeIfPresent(follows, forKey: .follows)
  }
}

extension RenderScene {
  /// Whether nothing differs but the cameras that are kept, which no picture shows.
  public func looksSame(as other: Self) -> Bool {
    // The copy shares its arrays with `self`, so that those that `other` shares too are compared at once.
    var copy = self
    copy.cameras = other.cameras
    return copy == other
  }
}
