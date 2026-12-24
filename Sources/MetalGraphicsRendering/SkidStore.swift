import Metal
import MetalGraphicsMachines
import simd

/// The marks of a trail for the shaders, which find those near a point by the square of the road it lies in: for each square a
/// chain from its last mark to its first. Marks and links are only ever added, so that a frame still being drawn has what it began with.
final class SkidStore {
  /// `Trail` in Studio.metal.
  struct Uniform {
    var into: simd_float4x4
    var marks, links, heads: UInt64
    var count, mask: UInt32
  }
  private struct Link { var mark, next, square: UInt32 }
  private struct Square { var links = 0, points: Int }

  /// Squares have this side. Marks reach this much further than they are wide, for a soft edge.
  private static let side: Float = 0.125, margin: Float = 0.03
  /// J/m² too few to be seen, and so many that it could not get blacker. A mark that finds only such black is left out: a wheel that
  /// spins on for minutes would else leave thousands over each other. Nor does a square get more than `most`.
  private static let faint: Float = 150, black: Float = 24_000, most = 160
  /// How much rubber lies in a square is known at 4 by 4 points.
  private static let across: SIMD4<Float> = (SIMD4(0, 1, 2, 3) + 0.5) / 4 * side
  private static let none = UInt32.max

  let trail: SkidTrail
  private let device: any MTLDevice
  private var squares = [UInt32: Square]()
  private var rubber = [SIMD4<Float>]()
  private var marks, links: any MTLBuffer
  private var count = 0, linked = 0
  private var heads: [UInt32]
  /// The heads as the last frames had them, and which of these is the latest.
  private var turns: [any MTLBuffer], turn = 0

  /// `frames` may be on their way at once.
  init(_ trail: SkidTrail, device: any MTLDevice, frames: Int) throws {
    self.trail = trail
    self.device = device
    heads = Array(repeating: Self.none, count: 4096)
    turns = try (0...frames).map { _ in try Self.buffer(device, 4096 * 4) }
    marks = try Self.buffer(device, 512 * MemoryLayout<SkidMark>.stride)
    links = try Self.buffer(device, 2048 * MemoryLayout<Link>.stride)
  }
  private static func buffer(_ device: any MTLDevice, _ length: Int) throws -> any MTLBuffer {
    guard let b = device.makeBuffer(length: length, options: .storageModeShared) else { throw StudioError.invalid("Could not allocate skid marks.") }
    return b
  }
  private func room(_ buffer: inout any MTLBuffer, for bytes: Int, used: Int) throws {
    guard buffer.length < bytes else { return }
    let next = try Self.buffer(device, max(bytes, buffer.length * 2))
    next.contents().copyMemory(from: buffer.contents(), byteCount: used)
    buffer = next
  }

  static func hash(_ square: UInt32) -> UInt32 {
    var h = square &* 2_654_435_761
    h ^= h >> 15
    return h &* 2_246_822_519
  }
  private static func number(_ x: Int, _ z: Int) -> UInt32 { UInt32(truncatingIfNeeded: x & 0xffff) | UInt32(truncatingIfNeeded: z & 0xffff) << 16 }

  /// Takes in the marks up to a count. What is drawn with fewer of them leaves the others out.
  func take(_ end: Int) throws {
    guard end > count else { return }
    try room(&marks, for: end * MemoryLayout<SkidMark>.stride, used: count * MemoryLayout<SkidMark>.stride)
    let out = marks.contents().bindMemory(to: SkidMark.self, capacity: end), from = count
    trail.read(from..<end) { (out + from).update(from: $0.baseAddress!, count: $0.count) }
    var changed = false
    for i in from..<end {
      out[i].from.w = max(0, out[i].from.w - Self.faint)
      out[i].to.w = max(0, out[i].to.w - Self.faint)
      if try link(UInt32(i), out[i]) { changed = true }
    }
    count = end
    guard changed else { return }
    turn = (turn + 1) % turns.count
    if turns[turn].length < heads.count * 4 { turns[turn] = try Self.buffer(device, heads.count * 4) }
    turns[turn].contents().copyMemory(from: heads, byteCount: heads.count * 4)
  }

  private func link(_ index: UInt32, _ m: SkidMark) throws -> Bool {
    let a = SIMD2(m.from.x, m.from.z), b = SIMD2(m.to.x, m.to.z), ea = m.edges.lowHalf, eb = m.edges.highHalf
    let more = (m.from.w + m.to.w) / 2
    guard more > 0 else { return false }
    let points = [a - ea, a + ea, b - eb, b + eb], pad = SIMD2(repeating: Self.margin)
    let low = points.reduce(a, simd_min) - pad, high = points.reduce(a, simd_max) + pad
    let from = (low / Self.side).rounded(.down), to = (high / Self.side).rounded(.down)
    guard from.min() > -1e6, to.max() < 1e6 else { return false }
    let way = b - a, long = simd_length(way), half = (simd_length(ea) + simd_length(eb)) / 2
    guard long > 1e-6 else { return false }
    let ahead = way / long, aside = SIMD2(-ahead.y, ahead.x), reach = Self.side * 0.5 * (abs(ahead.x) + abs(ahead.y))
    // Its corners stand out from the plain rectangle as far as its edges lean.
    let lean = max(abs(simd_dot(ea, ahead)), abs(simd_dot(eb, ahead)))
    var any = false
    for z in Int(from.y)...Int(to.y) {
      for x in Int(from.x)...Int(to.x) {
        let off = (SIMD2(Float(x), Float(z)) + 0.5) * Self.side - (a + b) / 2
        guard abs(simd_dot(off, aside)) < half + reach + Self.margin, abs(simd_dot(off, ahead)) < long / 2 + lean + reach + Self.margin else { continue }
        let number = Self.number(x, z)
        var square = squares[number] ?? Square(points: rubber.count)
        if square.points == rubber.count { rubber += repeatElement(.zero, count: 4) }
        defer { squares[number] = square }
        guard square.links < Self.most, darken(square.points, off - Self.side / 2, ahead, long / 2 + lean, half, more) else { continue }
        square.links += 1
        try add(Link(mark: index, next: 0, square: number))
        any = true
      }
    }
    return any
  }
  /// Lays rubber on the points of a square that a mark covers. Whether there was one that was not black. `corner` is the square's from the
  /// middle of the mark.
  private func darken(_ points: Int, _ corner: SIMD2<Float>, _ ahead: SIMD2<Float>, _ long: Float, _ half: Float, _ more: Float) -> Bool {
    // Points a little further off count too, for what lies between them, but take only some of it.
    let near = Self.side / 6
    var any = false
    for i in 0..<4 {
      let x = Self.across + corner.x, z = Self.across[i] + corner.y
      let along = x * ahead.x + z * ahead.y, aside = z * ahead.x - x * ahead.y
      let under = (abs(along) .< long + near) .& (abs(aside) .< half + near)
      guard Swift.any(under) else { continue }
      let old = rubber[points + i]
      any = any || Swift.any(under .& (old .< Self.black))
      let within = (abs(along) .< long) .& (abs(aside) .< half)
      rubber[points + i] = old.replacing(with: old + SIMD4(repeating: 0.1 * more).replacing(with: more, where: within), where: under)
    }
    return any
  }
  private func add(_ link: Link) throws {
    let size = MemoryLayout<Link>.stride
    try room(&links, for: (linked + 1) * size, used: linked * size)
    if linked >= heads.count {
      // More heads need other chains, so the links go into a buffer of their own.
      heads = Array(repeating: Self.none, count: heads.count * 4)
      let old = links.contents().bindMemory(to: Link.self, capacity: linked), next = try Self.buffer(device, links.length)
      let new = next.contents().bindMemory(to: Link.self, capacity: linked)
      for i in 0..<linked { new[i] = chained(old[i], i) }
      links = next
    }
    links.contents().bindMemory(to: Link.self, capacity: linked + 1)[linked] = chained(link, linked)
    linked += 1
  }
  private func chained(_ link: Link, _ i: Int) -> Link {
    let h = Int(Self.hash(link.square)) & (heads.count - 1)
    defer { heads[h] = UInt32(i) }
    return Link(mark: link.mark, next: heads[h], square: link.square)
  }

  /// What the shaders need to find the first `count` marks, lying at `place`, and the buffers it is in. Nil without any.
  func uniform(_ count: Int, at place: simd_float4x4) -> (Uniform, [any MTLBuffer])? {
    guard count > 0, linked > 0 else { return nil }
    let heads = turns[turn]
    return (
      Uniform(into: place.inverse, marks: marks.gpuAddress, links: links.gpuAddress, heads: heads.gpuAddress, count: UInt32(min(count, self.count)), mask: UInt32(self.heads.count - 1)),
      [marks, links, heads])
  }
}
