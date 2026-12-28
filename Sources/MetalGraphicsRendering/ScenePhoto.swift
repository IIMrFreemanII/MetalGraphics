import Foundation

/// A photograph or a film that the things of a scene are laid over, and what is known of how it was taken. When and where that was is not kept: only what follows from it.
public struct ScenePhoto: Codable, Equatable, Sendable {
  /// What it shows, with the role `.color`. Of a film that is its first picture.
  public var image: SceneImage
  /// How an app made it of light. Nil for one that a camera took.
  public var tone: ToneCurve?
  /// The millimetres of a lens for 35 mm film that sees as much from corner to corner, 1...10000. Nil where nobody knows.
  public var focalLength: Float?
  /// Which way the camera looked, in degrees from north over east.
  public var facing: Float?
  /// Where the sun stood.
  public var sun: Sun?
  /// The film that it is a picture of.
  public var film: Film?
  /// What is marked in it to find where its camera stood.
  public var marks: Marks?

  public init(image: SceneImage, tone: ToneCurve? = nil, focalLength: Float? = nil, facing: Float? = nil, sun: Sun? = nil, film: Film? = nil, marks: Marks? = nil) {
    (self.image, self.tone, self.focalLength, self.facing, self.sun, self.film, self.marks) = (image, tone, focalLength, facing, sun, film, marks)
  }

  /// How wide it is for its height.
  public var aspect: Float { Float(image.width) / Float(image.height) }

  public struct Sun: Codable, Equatable, Hashable, Sendable {
    /// Degrees above the horizon, and from north over east.
    public var height, azimuth: Float
    public init(height: Float, azimuth: Float) { (self.height, self.azimuth) = (height, azimuth) }
  }
  /// Its file stays where it is, and the scene names it. The camera that took it stood still.
  public struct Film: Codable, Equatable, Hashable, Sendable {
    public var path: String
    /// Pictures in a second.
    public var rate: Double
    /// How many pictures it has.
    public var count: Int
    /// The second of the film that the scene begins with.
    public var start: Double
    public init(path: String, rate: Double, count: Int, start: Double = 0) { (self.path, self.rate, self.count, self.start) = (path, rate, count, start) }

    /// Which of its pictures there is so many seconds into the scene. Its first and its last one stay.
    public func picture(at seconds: Double) -> Int { Int(min(max(((start + seconds) * rate + 1e-4).rounded(.down), 0), Double(count - 1))) }
  }

  /// Edges and lengths of what it shows. Places are said from its upper left corner: 1 is all across, or all down.
  public struct Marks: Codable, Equatable, Hashable, Sendable {
    public struct Line: Codable, Equatable, Hashable, Sendable {
      public var from, to: SIMD2<Float>
      public init(from: SIMD2<Float>, to: SIMD2<Float>) { (self.from, self.to) = (from, to) }
    }
    /// So many metres on the ground, or upright from the ground at `line.from`.
    public struct Length: Codable, Equatable, Hashable, Sendable {
      public var line: Line, metres: Float, isUpright: Bool
      public init(_ line: Line, metres: Float, isUpright: Bool = false) { (self.line, self.metres, self.isUpright) = (line, metres, isUpright) }
    }
    /// Edges that run side by side in reality: along the ground, which becomes the x of the scene, along the ground at a right angle to these, which becomes its z, and upright.
    public var x, z, up: [Line]
    /// Where the sky would meet a flat land.
    public var horizon: Line?
    public var length: Length?
    /// The place on the ground that becomes the scene's middle.
    public var origin: SIMD2<Float>?
    /// How high the camera stood, in metres, where no `length` tells it.
    public var height: Float?
    /// Whether the photograph's `focalLength` is right, whatever the edges say.
    public var keepsFocalLength: Bool

    public init(
      x: [Line] = [], z: [Line] = [], up: [Line] = [], horizon: Line? = nil, length: Length? = nil, origin: SIMD2<Float>? = nil, height: Float? = nil, keepsFocalLength: Bool = false
    ) {
      (self.x, self.z, self.up, self.horizon, self.length, self.origin, self.height, self.keepsFocalLength) = (x, z, up, horizon, length, origin, height, keepsFocalLength)
    }
    public static let most = 16
    var isValid: Bool {
      let lines = x + z + up + [horizon, length?.line].compactMap(\.self), places = lines.flatMap { [$0.from, $0.to] } + [origin].compactMap(\.self)
      return max(x.count, z.count, up.count) <= Self.most && places.allSatisfy { abs($0.x) <= 100 && abs($0.y) <= 100 } && lines.allSatisfy { $0.from != $0.to }
        && length.map { (0.001...100_000).contains($0.metres) } ?? true && height.map { (0.001...100_000).contains($0) } ?? true
    }
  }

  /// What is wrong with it, or nil.
  public var problem: String? {
    if !image.valid || image.role ?? .color != .color { return "The photograph cannot be read." }
    if let focalLength, !(1...10000).contains(focalLength) { return "focalLength must be in 1...10000 mm." }
    if let facing, !facing.isFinite { return "facing must be a number of degrees." }
    if let sun, !(-90...90).contains(sun.height) || !sun.azimuth.isFinite { return "The sun must be at most 90 degrees above or below the horizon." }
    if let film, film.path.isEmpty || !(0.1...1000).contains(film.rate) || !(1...10_000_000).contains(film.count) || !(0...1_000_000).contains(film.start) {
      return "A film needs a path, 0.1...1000 pictures in a second, at least one of them, and must not start before its beginning."
    }
    if let marks, !marks.isValid { return "Marks need two places each that are not the same, at most \(Marks.most) edges of a kind, and lengths and heights in 0.001...100000 metres." }
    return nil
  }
}
