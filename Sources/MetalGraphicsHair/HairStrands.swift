import Foundation
#if canImport(Metal)
import Metal
#endif
import simd

public struct HairError: LocalizedError, Equatable, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}

/// Hairs as a renderer takes them. Every hair has the same number of points, from its root to its tip: xyz in
/// metres and half its thickness in w. They never change once made; hair that moves is a new set of them.
///
/// In memory each hair has two more points, one before the root and one after the tip, which a Catmull–Rom curve
/// needs to go through all of them: hair `i` takes `stride` points from `i * stride` on, its root is the second.
public final class HairStrands: Equatable, @unchecked Sendable {
  public static let mostHairs = 1_000_000
  public static let pointRange = 2...128
  /// The thickest a hair may be, as half its thickness: 5 mm.
  public static let mostRadius: Float = 0.005

  public let count: Int
  /// Points a hair has, without the two around them.
  public let points: Int
  public var stride: Int { points + 2 }
  /// Around all of the hairs, without their thickness.
  public let low, high: SIMD3<Float>
  /// The points are in one of these. `lock` guards both.
  private var memory: [SIMD4<Float>]?
  private let lock = NSLock()
#if canImport(Metal)
  private var made: (any MTLBuffer)?
  /// Gives the memory back once nobody shows the hairs any more.
  private let release: (@Sendable (any MTLBuffer) -> Void)?
#endif

  /// `points` holds `perHair` of them for each hair, root first.
  public init(_ values: [SIMD4<Float>], perHair: Int) throws {
    guard Self.pointRange.contains(perHair) else { throw HairError("A hair has 2 to 128 points.") }
    guard !values.isEmpty, values.count % perHair == 0 else { throw HairError("The points do not make whole hairs.") }
    guard values.count / perHair <= Self.mostHairs else { throw HairError("At most a million hairs.") }
    var low = SIMD3<Float>(repeating: .infinity), high = -low, sound = true
    for p in values {
      let at = SIMD3(p.x, p.y, p.z)
      sound = sound && at.x.isFinite && at.y.isFinite && at.z.isFinite && p.w > 0 && p.w <= Self.mostRadius
      low = simd_min(low, at)
      high = simd_max(high, at)
    }
    guard sound else { throw HairError("A hair needs finite points and a thickness of up to 1 cm.") }
    count = values.count / perHair
    points = perHair
    self.low = low
    self.high = high
    var memory = [SIMD4<Float>]()
    memory.reserveCapacity(count * (perHair + 2))
    for i in 0..<count {
      let own = values[i * perHair..<(i + 1) * perHair]
      let a = own.startIndex, z = own.endIndex - 1
      memory.append(Self.beyond(own[a], own[a + 1]))
      memory += own
      memory.append(Self.beyond(own[z], own[z - 1]))
    }
    self.memory = memory
#if canImport(Metal)
    release = nil
#endif
  }

#if canImport(Metal)
  /// Hairs that the GPU has written, laid out as described above. `release` gets the memory back at the end.
  public init(buffer: any MTLBuffer, count: Int, points: Int, low: SIMD3<Float>, high: SIMD3<Float>,
              release: (@Sendable (any MTLBuffer) -> Void)? = nil) {
    precondition(buffer.length >= count * (points + 2) * 16)
    self.count = count
    self.points = points
    self.low = low
    self.high = high
    made = buffer
    self.release = release
  }

  deinit {
    if let release, let made { release(made) }
  }
#endif

  /// The point that goes on past `a`, away from `b`.
  static func beyond(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    var p = 2 * a - b
    p.w = a.w
    return p
  }

  public static func == (a: HairStrands, b: HairStrands) -> Bool { a === b }

#if canImport(Metal)
  /// The hairs in memory the GPU can read, for the life of this set.
  public func buffer(on device: any MTLDevice) throws -> any MTLBuffer {
    lock.lock()
    defer { lock.unlock() }
    if let made { return made }
    guard let buffer = memory!.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else {
      throw HairError("There is no memory for the hair.")
    }
    made = buffer
    memory = nil
    return buffer
  }
#endif

  /// Reads the points as they lie in memory, with the two around each hair.
  public func read<R>(_ body: (UnsafeBufferPointer<SIMD4<Float>>) throws -> R) rethrows -> R {
#if canImport(Metal)
    lock.lock()
    let (memory, made) = (memory, made)
    lock.unlock()
    if let memory { return try memory.withUnsafeBufferPointer(body) }
    let start = made!.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    return try withExtendedLifetime(made) { try body(UnsafeBufferPointer(start: start, count: count * stride)) }
#else
    return try memory!.withUnsafeBufferPointer(body)
#endif
  }
  /// The points of one hair, root first.
  public func hair(_ index: Int) -> [SIMD4<Float>] { read { Array($0[index * stride + 1..<(index + 1) * stride - 1]) } }

  /// Bytes the hairs take, without what a ray tracer makes of them.
  public var bytes: Int { count * stride * 16 }

  /// Straight hairs that stand on a ball, spread evenly: what the tests of light and of hits look at.
  public static func ball(hairs: Int = 20_000, points: Int = 8, radius: Float = 0.1, length: Float = 0.05,
                          root: Float = 40e-6, tip: Float = 17.5e-6, centre: SIMD3<Float> = .zero) throws -> HairStrands {
    var values = [SIMD4<Float>]()
    values.reserveCapacity(hairs * points)
    for i in 0..<hairs {
      // The golden angle leaves no rows.
      let y = 1 - 2 * (Float(i) + 0.5) / Float(hairs), ring = (1 - y * y).squareRoot(), turn = Float(i) * 2.399963
      let way = SIMD3(ring * cos(turn), y, ring * sin(turn))
      for k in 0..<points {
        let t = Float(k) / Float(points - 1)
        values.append(SIMD4(centre + way * (radius + length * t), root + (tip - root) * t))
      }
    }
    return try HairStrands(values, perHair: points)
  }
}
