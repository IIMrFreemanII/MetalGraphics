import Foundation
import simd

/// A layer of water on what lies under the open sky, millimetres thick: rain falls on it, it runs downhill, and gathers in puddles.
public final class ThinWater {
  /// What the water lies on.
  public struct Ground: Equatable, Sendable {
    public var tops: TopMap
    /// In mm: how deep its hollows are.
    public var uneven: Float
    /// Millimetres an hour that go into it.
    public var soaks: Float

    public init(tops: TopMap, uneven: Float, soaks: Float) { (self.tops, self.uneven, self.soaks) = (tops, uneven, soaks) }
  }

  /// The water at a moment, to come back to.
  public struct Moment: Equatable, Sendable {
    let depth, carry: [Float]
    let drained, soaked, fallen: Double
  }

  /// Metres of the tops and their hollows, x first, then z.
  public private(set) var bed: [Float]
  /// Litres so far that left over the edge, went into the ground and fell.
  public private(set) var drained: Double = 0, soaked: Double = 0, fallen: Double = 0

  private let ground: Ground
  private let width, count: Int
  /// Depth in mm, what rounding has left out of it, and 1 where there is ground. All with some cells to spare at the end.
  private var depth, carry: [Float]
  private var floor: [Float]
  /// For the cell after in x and in z: how much higher the bed is here in mm, and 1 where both have ground.
  private var dropX, dropZ, joinX, joinZ: [Float]
  /// What goes over to the cell after in mm, with a row to spare at the front.
  private var flowX, flowZ, out: [Float]
  /// The sides over which water is gone: the cell, the one on its other side or -1, and the most of the cell that goes.
  private var open: [(cell: Int, inward: Int, most: Float)] = []
  private let groundCells: Int

  public init(_ ground: Ground) throws {
    let tops = ground.tops, width = Int(tops.count.x), height = Int(tops.count.y), count = width * height
    let spare = count + width + 16
    (self.ground, self.width, self.count) = (ground, width, count)
    var bed = tops.heights
    for z in 0..<height {
      for x in 0..<width where bed[x + width * z].isFinite {
        bed[x + width * z] += Self.hollow(tops.origin + SIMD2(Float(x) + 0.5, Float(z) + 0.5) * tops.cell) * ground.uneven / 1000
      }
    }
    self.bed = bed
    depth = [Float](repeating: 0, count: spare)
    carry = depth
    floor = depth
    dropX = depth
    dropZ = depth
    joinX = depth
    joinZ = depth
    out = depth
    flowX = [Float](repeating: 0, count: spare + width)
    flowZ = flowX
    var cells = 0
    for z in 0..<height {
      for x in 0..<width {
        let i = x + width * z
        guard bed[i].isFinite else { continue }
        floor[i] = 1
        cells += 1
        if x + 1 < width, bed[i + 1].isFinite { (joinX[i], dropX[i]) = (1, (bed[i] - bed[i + 1]) * 1000) }
        if z + 1 < height, bed[i + width].isFinite { (joinZ[i], dropZ[i]) = (1, (bed[i] - bed[i + width]) * 1000) }
        // To the left, right, back and front.
        let sides = [x > 0 ? i - 1 : -1, x + 1 < width ? i + 1 : -1, z > 0 ? i - width : -1, z + 1 < height ? i + width : -1].map { $0 >= 0 && bed[$0].isFinite ? $0 : -1 }
        let gone = sides.count { $0 < 0 }
        guard gone > 0 else { continue }
        // Half of what it has at most, and never so much that with what goes to the others it is more than all.
        let most = min(0.5, 0.2 + 0.2 * Float(gone)) / Float(gone)
        for side in 0..<4 where sides[side] < 0 { open.append((i, sides[side ^ 1], most)) }
      }
    }
    groundCells = cells
  }

  /// Depths in mm, x first, then z, as the map.
  public var depths: [Float] { Array(depth[0..<count]) }
  /// Litres that lie on the ground.
  public var litres: Double {
    var sum: Double = 0
    for i in 0..<count { sum += Double(depth[i]) + Double(carry[i]) }
    return sum * area
  }
  /// Square metres of a cell: a mm on it is so many litres.
  private var area: Double { Double(ground.tops.cell) * Double(ground.tops.cell) }

  public func save() -> Moment { Moment(depth: depth, carry: carry, drained: drained, soaked: soaked, fallen: fallen) }
  public func restore(_ m: Moment) { (depth, carry, drained, soaked, fallen) = (m.depth, m.carry, m.drained, m.soaked, m.fallen) }

  /// The depths as they are kept for long, and back.
  func rounded() -> [Float16] { depth[0..<count].map { Float16($0) } }
  func load(_ kept: [Float16]) {
    for i in 0..<count { (depth[i], carry[i]) = (Float(kept[i]), 0) }
  }

  /// So many seconds with rain of so many mm/h. The water is conserved but for what soaks in and leaves over the edge.
  public func step(_ seconds: Float, rain: Float) { step(seconds, rain: rain, longest: seconds >= 5 ? 0.2 : 1.0 / 30) }
  /// In parts of at most `longest` seconds.
  func step(_ seconds: Float, rain: Float, longest: Float) {
    guard seconds > 0 else { return }
    let parts = max(1, Int((seconds / longest - 1e-3).rounded(.up)))
    let time = seconds / Float(parts)
    for _ in 0..<parts { part(time, rain: max(0, rain)) }
  }

  private func part(_ time: Float, rain: Float) {
    let count = count, width = width, cell = ground.tops.cell
    let falls = rain * time / 3600, soaks = max(0, ground.soaks) * time / 3600
    depth.withUnsafeBufferPointer { depth in
      let h = depth.baseAddress!
      flowX.withUnsafeMutableBufferPointer { flows in
        Self.flow(h, h + 1, dropX, joinX, flows.baseAddress! + width, count, time, cell)
      }
      flowZ.withUnsafeMutableBufferPointer { flows in
        Self.flow(h, h + width, dropZ, joinZ, flows.baseAddress! + width, count, time, cell)
      }
    }
    // Over the edge, and into holes without a bottom: as onto the same bed with no water on it, or down the slope that leads here.
    var gone: Double = 0
    for side in open { out[side.cell] = 0 }
    for side in open {
      let h = depth[side.cell]
      guard h > 0 else { continue }
      var fall = h
      if side.inward >= 0 { fall = max(h, (bed[side.inward] - bed[side.cell]) * 1000 + depth[side.inward] - h) }
      let slope = fall / 1000 / cell, deep = h / 1000, root = cbrt(deep)
      let speed = min(9.81 / 3e-6 * deep * deep * slope, root * root * slope.squareRoot() / 0.015)
      let goes = min(h * speed * time / cell, h * side.most)
      out[side.cell] += goes
      gone += Double(goes)
    }
    var soaked: Double = 0
    depth.withUnsafeMutableBufferPointer { depth in
      carry.withUnsafeMutableBufferPointer { carry in
        flowX.withUnsafeBufferPointer { flowX in
          flowZ.withUnsafeBufferPointer { flowZ in
            floor.withUnsafeBufferPointer { floor in
              out.withUnsafeBufferPointer { out in
                let h = depth.baseAddress!, left = carry.baseAddress!, x = flowX.baseAddress! + width, z = flowZ.baseAddress! + width
                let ground = floor.baseAddress!, out = out.baseAddress!
                var row = 0
                while row < count {
                  var sum: Float = 0
                  for i in row..<row + width {
                    let comes = falls * ground[i] + (x[i - 1] - x[i]) + (z[i - width] - z[i]) - out[i]
                    let sinks = min(soaks, max(0, h[i] + comes))
                    sum += sinks
                    let add = comes - sinks + left[i], next = h[i] + add
                    left[i] = add - (next - h[i])
                    h[i] = next
                  }
                  soaked += Double(sum)
                  row += width
                }
              }
            }
          }
        }
      }
    }
    fallen += Double(falls) * Double(groundCells) * area
    drained += gone * area
    self.soaked += soaked * area
  }

  /// What goes from each cell to the next one along x or z, in mm of depth: a thin film's speed, the slower of the smooth and the turbulent one.
  private static func flow(_ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, _ drop: [Float], _ join: [Float], _ flows: UnsafeMutablePointer<Float>, _ count: Int, _ time: Float,
                           _ cell: Float) {
    typealias Eight = SIMD8<Float>
    let pace = time / cell, steep = 0.001 / cell
    drop.withUnsafeBytes { drop in
      join.withUnsafeBytes { join in
        var i = 0
        while i < count {
          let here = UnsafeRawPointer(a + i).loadUnaligned(as: Eight.self), there = UnsafeRawPointer(b + i).loadUnaligned(as: Eight.self)
          let fall = (drop.loadUnaligned(fromByteOffset: 4 * i, as: Eight.self) + here - there) * join.loadUnaligned(fromByteOffset: 4 * i, as: Eight.self)
          let down = fall .> Eight.zero
          let upper = simd_max(there.replacing(with: here, where: down), Eight.zero)
          let slope = simd_abs(fall) * steep, deep = upper * 0.001
          var speed = (9.81 / 3e-6) * deep * deep * slope
          // Only deep and steep water is turbulent.
          let square = deep * deep
          if any(square * square * slope * slope.squareRoot() .> Eight(repeating: 8.5e-15)) {
            let root = cubeRoot(deep)
            speed = simd_min(speed, root * root * slope.squareRoot() * (1 / 0.015))
          }
          let goes = simd_min(simd_min(upper * speed * pace, simd_abs(fall) * 0.25), upper * 0.2)
          let signed = (-goes).replacing(with: goes, where: down)
          // Past the last cell there is nothing to write.
          if i + 8 <= count {
            UnsafeMutableRawPointer(flows + i).storeBytes(of: signed, as: Eight.self)
          } else {
            for lane in 0..<count - i { flows[i + lane] = signed[lane] }
          }
          i += 8
        }
      }
    }
  }
  private static func cubeRoot(_ x: SIMD8<Float>) -> SIMD8<Float> {
    var y = unsafeBitCast(unsafeBitCast(x, to: SIMD8<UInt32>.self) / 3 &+ 0x2A51_4067, to: SIMD8<Float>.self)
    for _ in 0..<3 { y = (2 * y + x / (y * y)) * (1 / 3) }
    return y
  }

  /// The water in the cell at a place. Nil beside the map.
  public func millimetres(at p: SIMD2<Float>) -> Float? {
    let at = ((p - ground.tops.origin) / ground.tops.cell).rounded(.down)
    guard at.x >= 0, at.y >= 0, at.x < Float(ground.tops.count.x), at.y < Float(ground.tops.count.y) else { return nil }
    return depth[Int(at.x) + width * Int(at.y)]
  }

  /// Pushes water aside where a wheel rolls: `width` of it around the line from a to b goes to its sides, but for `left` mm.
  public func roll(from a: SIMD2<Float>, to b: SIMD2<Float>, width: Float, left: Float) {
    let long = simd_length(b - a)
    guard long > 1e-6, width > 0 else { return }
    let way = (b - a) / long, side = SIMD2(-way.y, way.x), tops = ground.tops, cell = tops.cell, half = width / 2
    let size = SIMD2(Float(tops.count.x), Float(tops.count.y))
    let from = simd_max(((simd_min(a, b) - half - tops.origin) / cell).rounded(.down), .zero)
    let to = simd_min(((simd_max(a, b) + half - tops.origin) / cell).rounded(.down), size - 1)
    guard from.x <= to.x, from.y <= to.y else { return }
    for z in Int(from.y)...Int(to.y) {
      for x in Int(from.x)...Int(to.x) {
        let i = x + self.width * z
        guard depth[i] > left else { continue }
        let p = tops.origin + SIMD2(Float(x) + 0.5, Float(z) + 0.5) * cell
        let q = a + way * simd_clamp(simd_dot(p - a, way), 0, long)
        guard simd_distance(p, q) <= half else { continue }
        let beside = q + side * ((simd_dot(p - q, side) < 0 ? -1 : 1) * (half + cell))
        let target = ((beside - tops.origin) / cell).rounded(.down)
        let over = depth[i] - max(0, left)
        depth[i] -= over
        if target.x >= 0, target.y >= 0, target.x < size.x, target.y < size.y, floor[Int(target.x) + self.width * Int(target.y)] > 0 {
          depth[Int(target.x) + self.width * Int(target.y)] += over
        } else {
          drained += Double(over) * area
        }
      }
    }
  }

  // MARK: Hollows

  /// -1 to 0 by the place in the world: smooth noise with waves of 2.4, 1.2 and 0.6 m.
  private static func hollow(_ p: SIMD2<Float>) -> Float {
    var sum: Float = 0
    for (octave, wave) in [Float(2.4), 1.2, 0.6].enumerated() {
      let at = p / wave, low = at.rounded(.down), t = at - low, s = t * t * (3 - 2 * t)
      let x = Int32(low.x), z = Int32(low.y)
      func corner(_ dx: Int32, _ dz: Int32) -> Float { chance(mixed(UInt32(bitPattern: x &+ dx), UInt32(bitPattern: z &+ dz), UInt32(octave))) }
      let near = corner(0, 0) + (corner(1, 0) - corner(0, 0)) * s.x, far = corner(0, 1) + (corner(1, 1) - corner(0, 1)) * s.x
      sum += (near + (far - near) * s.y) / Float(1 << octave)
    }
    // Such a sum seldom comes near its ends: stretched, so that the whole depth is there.
    return simd_clamp((sum / 1.75 - 0.5) * 1.3 + 0.5, 0, 1) - 1
  }
}
