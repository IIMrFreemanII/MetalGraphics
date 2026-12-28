import Foundation
import MetalGraphicsEffects
import simd

/// A sky that is worked out and not read from a file. A scene keeps these few numbers, and makes the picture again when it is opened.
public enum MadeSky: Equatable, Sendable, Codable {
  case studio(StudioSky), day(DaySky)
  /// Rows of the picture; it is twice as wide.
  static let rows = 512

  private enum CodingKeys: String, CodingKey { case studio, day }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if let studio = try c.decodeIfPresent(StudioSky.self, forKey: .studio) {
      self = .studio(studio)
    } else {
      self = .day(try c.decode(DaySky.self, forKey: .day))
    }
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .studio(let studio): try c.encode(studio, forKey: .studio)
    case .day(let day): try c.encode(day, forKey: .day)
    }
  }

  /// The light from each side, row 0 straight up.
  public func picture() throws -> SceneImage {
    try validate()
    let pixels = switch self {
    case .studio(let studio): studio.pixels(rows: Self.rows)
    case .day(let day): day.points(rows: Self.rows).withUnsafeBytes { Data($0) }
    }
    return try SceneImage(width: 2 * Self.rows, height: Self.rows, pixels: pixels)
  }

  func validate() throws {
    switch self {
    case .studio(let studio): try studio.validate()
    case .day(let day):
      guard DaySky.heights.contains(day.height) else { throw StudioError.invalid("height must be in 0...90.") }
      guard day.heading.isFinite else { throw StudioError.invalid("heading must be finite degrees.") }
      guard DaySky.hazes.contains(day.haze) else { throw StudioError.invalid("haze must be in 1...10.") }
    }
  }
}

/// A studio: soft boxes and dark cards before a backdrop of light that goes from the ground over the horizon to straight up.
public struct StudioSky: Codable, Equatable, Sendable {
  public struct Box: Codable, Equatable, Sendable {
    public var name: String
    /// Degrees: where its middle is, around the scene as a camera's yaw is (0 in front, 90 to the right), and up from the level (-90...90).
    public var yaw, pitch: Float
    /// Degrees of the view, 0.5...170.
    public var width, height: Float
    /// Over how many degrees its light fades at the edge, 0...60.
    public var soft: Float
    public var round: Bool
    /// Display sRGB, 0...1.
    public var color: SIMD3<Float>
    /// 0...10000; 0 is a dark card.
    public var intensity: Float

    public init(name: String = "Box", yaw: Float = 0, pitch: Float = 30, width: Float = 30, height: Float = 30, soft: Float = 2,
                round: Bool = false, color: SIMD3<Float> = [1, 1, 1], intensity: Float = 10) {
      (self.name, self.yaw, self.pitch, self.width, self.height) = (name, yaw, pitch, width, height)
      (self.soft, self.round, self.color, self.intensity) = (soft, round, color, intensity)
    }

    private enum CodingKeys: String, CodingKey { case name, yaw, pitch, width, height, soft, round, color, intensity }
    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      self.init()
      name = try c.decodeIfPresent(String.self, forKey: .name) ?? name
      yaw = try c.decodeIfPresent(Float.self, forKey: .yaw) ?? yaw
      pitch = try c.decodeIfPresent(Float.self, forKey: .pitch) ?? pitch
      width = try c.decodeIfPresent(Float.self, forKey: .width) ?? width
      height = try c.decodeIfPresent(Float.self, forKey: .height) ?? height
      soft = try c.decodeIfPresent(Float.self, forKey: .soft) ?? soft
      round = try c.decodeIfPresent(Bool.self, forKey: .round) ?? round
      color = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .color) ?? color
      intensity = try c.decodeIfPresent(Float.self, forKey: .intensity) ?? intensity
    }
  }
  public static let mostBoxes = 32
  /// At most 32, a later one lies over an earlier one.
  public var boxes: [Box]
  /// Display sRGB 0...1: straight up, at the horizon, below.
  public var top, level, ground: SIMD3<Float>

  public enum Kind: String, CaseIterable, Codable, Sendable { case softboxes, overhead, window, rim }

  public init(boxes: [Box] = [], top: SIMD3<Float> = [0.24, 0.24, 0.25], level: SIMD3<Float> = [0.19, 0.19, 0.20],
              ground: SIMD3<Float> = [0.15, 0.15, 0.15]) {
    (self.boxes, self.top, self.level, self.ground) = (boxes, top, level, ground)
  }

  private enum CodingKeys: String, CodingKey { case boxes, top, level, ground }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init()
    boxes = try c.decodeIfPresent([Box].self, forKey: .boxes) ?? boxes
    top = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .top) ?? top
    level = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .level) ?? level
    ground = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .ground) ?? ground
  }

  public init(_ kind: Kind) {
    switch kind {
    case .softboxes:
      self.init(boxes: [
        Box(name: "Key", yaw: -50, pitch: 28, width: 48, height: 62, soft: 4, color: [1, 0.98, 0.95], intensity: 9),
        Box(name: "Fill", yaw: 58, pitch: 22, width: 44, height: 58, soft: 6, color: [0.93, 0.96, 1], intensity: 3.5),
        Box(name: "Rim", yaw: 165, pitch: 35, width: 70, height: 14, soft: 2, intensity: 12),
      ])
    case .overhead:
      self.init(boxes: [
        Box(name: "Ceiling", yaw: 0, pitch: 88, width: 120, height: 62, soft: 8, intensity: 6),
        Box(name: "Left Strip", yaw: -78, pitch: 12, width: 60, height: 5, soft: 1.5, intensity: 9),
        Box(name: "Right Strip", yaw: 78, pitch: 12, width: 60, height: 5, soft: 1.5, intensity: 9),
      ])
    case .window:
      self.init(boxes: [
        Box(name: "Window", yaw: -68, pitch: 18, width: 46, height: 56, soft: 1, color: [0.93, 0.96, 1], intensity: 14),
        Box(name: "Upright", yaw: -68, pitch: 18, width: 2.4, height: 56, soft: 0.6, intensity: 0),
        Box(name: "Crossbar", yaw: -68, pitch: 18, width: 46, height: 2.4, soft: 0.6, intensity: 0),
      ], top: [0.33, 0.33, 0.34], level: [0.30, 0.30, 0.31], ground: [0.22, 0.21, 0.20])
    case .rim:
      let dark: SIMD3<Float> = [0.04, 0.04, 0.045]
      self.init(boxes: [
        Box(name: "Left Rim", yaw: -128, pitch: 14, width: 14, height: 74, soft: 2, color: [0.90, 0.95, 1], intensity: 26),
        Box(name: "Right Rim", yaw: 128, pitch: 14, width: 14, height: 74, soft: 2, color: [1, 0.95, 0.88], intensity: 26),
        Box(name: "Top", yaw: 180, pitch: 66, width: 90, height: 12, soft: 3, intensity: 8),
      ], top: dark, level: dark, ground: dark)
    }
  }

  func validate() throws {
    guard boxes.count <= Self.mostBoxes else { throw StudioError.invalid("boxes holds at most \(Self.mostBoxes) boxes.") }
    func color(_ c: SIMD3<Float>, _ field: String) throws {
      guard c.isFiniteVector, c.min() >= 0, c.max() <= 1 else { throw StudioError.invalid("\(field) components must be in 0...1.") }
    }
    try color(top, "top")
    try color(level, "level")
    try color(ground, "ground")
    for (number, box) in boxes.enumerated() {
      let who = "Box \(number + 1) (\(box.name)): "
      func check(_ value: Float, _ range: ClosedRange<Float>, _ field: String, _ words: String) throws {
        guard range.contains(value) else { throw StudioError.invalid("\(who)\(field) must be in \(words).") }
      }
      guard box.yaw.isFinite else { throw StudioError.invalid("\(who)yaw must be finite degrees.") }
      try check(box.pitch, -90...90, "pitch", "-90...90")
      try check(box.width, 0.5...170, "width", "0.5...170")
      try check(box.height, 0.5...170, "height", "0.5...170")
      try check(box.soft, 0...60, "soft", "0...60")
      try check(box.intensity, 0...10000, "intensity", "0...10000")
      try color(box.color, who + "color")
    }
  }

  /// A box as the loop over the points needs it.
  private struct Lit {
    var nx, ny, nz, rx, rz, ux, uy, uz, w, h, soft, red, green, blue, least: Float
    /// The cone around its middle that holds all of its light: its polar angle and how wide it is, both in radians.
    var polar, reach: Float
    var round: Bool

    init(_ box: Box) {
      let degree = Float.pi / 180, yaw = box.yaw * degree, pitch = box.pitch * degree
      (nx, ny, nz) = (sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
      (rx, rz) = (cos(yaw), -sin(yaw))
      // up = cross(n, right), with right level.
      (ux, uy, uz) = (ny * rz, nz * rx - nx * rz, -ny * rx)
      (w, h) = (tan(box.width / 2 * degree), tan(box.height / 2 * degree))
      soft = max(tan(box.soft * degree), 1e-4)
      let light = linear(box.color) * box.intensity
      (red, green, blue) = (light.x, light.y, light.z)
      least = min(w, h)
      round = box.round
      polar = acos(min(max(ny, -1), 1))
      reach = round ? atan(max(w, h) * (1 + soft / (2 * least))) : atan(hypot(w + soft / 2, h + soft / 2))
    }
  }

  /// Four half floats a point, in rows from straight up to straight down, twice as many to a row as there are rows. It is written with plain numbers and `while`
  /// so that a debug build is fast too.
  func pixels(rows: Int) -> Data {
    let wide = 2 * rows, lit = boxes.map(Lit.init)
    let above = linear(top), middle = linear(level), below = linear(ground)
    var cosines = [Float](repeating: 0, count: wide), sines = cosines
    for i in 0..<wide {
      let around = 2 * Float.pi * ((Float(i) + 0.5) / Float(wide) - 0.5)
      (cosines[i], sines[i]) = (cos(around), sin(around))
    }
    var data = Data(count: wide * rows * 8)
    data.withUnsafeMutableBytes { raw in
      nonisolated(unsafe) let out = raw.baseAddress!.assumingMemoryBound(to: Float16.self)
      cosines.withUnsafeBufferPointer { cosines in
        sines.withUnsafeBufferPointer { sines in
          nonisolated(unsafe) let cosines = cosines.baseAddress!, sines = sines.baseAddress!
          DispatchQueue.concurrentPerform(iterations: rows) { j in
            let polar = Float.pi * (Float(j) + 0.5) / Float(rows), flat = sin(polar), dy = cos(polar)
            let other = dy >= 0 ? above : below, share = dy >= 0 ? dy : min(-4 * dy, 1)
            let base = middle + (other - middle) * share
            let near = lit.filter { abs($0.polar - polar) <= $0.reach + 1e-3 }
            var i = 0
            while i < wide {
              let dx = flat * cosines[i], dz = flat * sines[i]
              var red = base.x, green = base.y, blue = base.z
              var b = 0
              while b < near.count {
                let box = near[b]
                b += 1
                let ahead = dx * box.nx + dy * box.ny + dz * box.nz
                if ahead <= 0 { continue }
                let x = (dx * box.rx + dz * box.rz) / ahead, z = (dx * box.ux + dy * box.uy + dz * box.uz) / ahead
                var cover: Float
                if box.round {
                  let across = x / box.w, up = z / box.h
                  cover = (1 - (across * across + up * up).squareRoot()) * box.least / box.soft + 0.5
                  if cover <= 0 { continue }
                  if cover > 1 { cover = 1 }
                } else {
                  var side = (box.w - (x < 0 ? -x : x)) / box.soft + 0.5
                  if side <= 0 { continue }
                  if side > 1 { side = 1 }
                  var end = (box.h - (z < 0 ? -z : z)) / box.soft + 0.5
                  if end <= 0 { continue }
                  if end > 1 { end = 1 }
                  cover = side * end
                }
                red += (box.red - red) * cover
                green += (box.green - green) * cover
                blue += (box.blue - blue) * cover
              }
              let at = out + (j * wide + i) * 4
              at[0] = Float16(red < 65504 ? red : 65504)
              at[1] = Float16(green < 65504 ? green : 65504)
              at[2] = Float16(blue < 65504 ? blue : 65504)
              at[3] = 1
              i += 1
            }
          }
        }
      }
    }
    return data
  }
}

/// A display sRGB colour as light.
private func linear(_ color: SIMD3<Float>) -> SIMD3<Float> {
  func one(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
  return [one(color.x), one(color.y), one(color.z)]
}
