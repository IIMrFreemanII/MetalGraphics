import simd

/// A piece of a tyre's mark: a strip between two edges.
public struct SkidMark: Equatable, Sendable {
  /// The middles of its two edges, in the ground's space. `w` is how much rubber lies there, in J/m².
  public var from, to: SIMD4<Float>
  /// From the middle of each edge to its end, on the ground (x and z): xy at `from`, zw at `to`.
  public var edges: SIMD4<Float>
}

/// The marks that tyres leave on a road, worked out tick by tick from what each of them did. 120 ticks are a second.
public struct SkidMarks: Sendable {
  private struct Tip: Sendable {
    /// The `to`, its edge and the way of the last piece: the next one goes on from them.
    var end: SIMD4<Float>
    var edge, way: SIMD2<Float>
  }
  private struct Corner: Sendable {
    /// Where it was the tick before, while it touches.
    var was: SIMD3<Float>?
    /// Where a strip may begin, while there is no tip.
    var begin = SIMD3<Float>.zero
    var joules: Float = 0
    var tip: Tip?
  }
  /// What of a `Scuff` makes marks, kept to do a tick again: 24 bytes.
  private struct Input: Sendable {
    var x, y, z, burns: Float
    var ahead: SIMD2<Float>
  }

  private static let every = 128
  private let width, length: Float
  private var corners: [Corner]
  /// How many of `marks` there were after each tick.
  private var ends: [Int32] = []
  /// The corners as they were before ticks 0, 128, 256 …, and what every tick was given: `corners.count` of each at a time.
  private var past: [Corner] = []
  private var inputs: [Input] = []

  /// All pieces, in the order in which they came to be. Those before a tick are never changed by later ones.
  public private(set) var marks: [SkidMark] = []
  /// The last tick that is in it, -1 at first.
  public private(set) var tick = -1

  /// `width` is the tread's and `length` that of the contact, in metres.
  public init(corners: Int, width: Float = 0.16, length: Float = 0.12) {
    self.corners = Array(repeating: Corner(), count: corners)
    self.width = width
    self.length = length
  }

  /// One more tick, `tick + 1`: what each corner did, `corners` of them.
  public mutating func add(_ scuffs: [Scuff]) {
    precondition(scuffs.count == corners.count)
    begin()
    for i in scuffs.indices {
      let s = scuffs[i]
      let input = Input(x: s.at.x, y: s.at.y, z: s.at.z, burns: s.burns, ahead: s.ahead)
      inputs.append(input)
      step(i, input)
    }
    ends.append(Int32(marks.count))
  }

  /// How many of `marks` there were at a tick, for one that is not past `tick`. 0 before the first.
  public func count(at tick: Int) -> Int {
    tick < 0 || ends.isEmpty ? 0 : Int(ends[min(tick, ends.count - 1)])
  }

  /// Takes back everything after a tick.
  public mutating func cut(after tick: Int) {
    let keep = max(tick + 1, 0)
    guard keep <= self.tick else { return }
    let point = keep / Self.every, from = point * Self.every, n = corners.count
    let again = Array(inputs[from * n ..< keep * n])
    corners.replaceSubrange(0 ..< n, with: past[point * n ..< (point + 1) * n])
    past.removeLast(past.count - point * n)
    inputs.removeLast(inputs.count - from * n)
    marks.removeLast(marks.count - count(at: from - 1))
    ends.removeLast(ends.count - from)
    self.tick = from - 1
    for t in 0 ..< keep - from {
      begin()
      for i in 0 ..< n {
        inputs.append(again[t * n + i])
        step(i, again[t * n + i])
      }
      ends.append(Int32(marks.count))
    }
  }

  private mutating func begin() {
    tick += 1
    if tick % Self.every == 0 { past.append(contentsOf: corners) }
  }

  private mutating func step(_ i: Int, _ s: Input) {
    var c = corners[i]
    defer { corners[i] = c }
    guard s.burns >= 0 else {
      c.was = nil
      c.tip = nil
      c.joules = 0
      return
    }
    let at = SIMD3<Float>(s.x, s.y, s.z)
    let was = c.was
    c.was = at
    if was == nil || simd_distance_squared(at, was!) > 0.36 {
      c.tip = nil
      c.joules = 0
      c.begin = at
      if was == nil { return }
    }
    c.joules += s.burns / 120
    if s.burns == 0 && c.joules == 0 {
      c.tip = nil
      c.begin = at
      return
    }
    let from = c.tip.map { SIMD3($0.end.x, $0.end.y, $0.end.z) } ?? c.begin
    let gone = SIMD2(at.x - from.x, at.z - from.z)
    let run = simd_length(gone)
    if run < 0.02 {
      let rubber = c.joules / (width * length)
      if rubber > 20_000 {
        spot(at, s.ahead, rubber)
        c.joules = 0
      }
      return
    }
    let way = gone / run
    // cos 12°
    if run < 0.08 {
      guard let tip = c.tip, simd_dot(way, tip.way) < 0.978_147_6 else { return }
    }
    let half = (width * abs(simd_dot(way, s.ahead)) + length * abs(way.x * s.ahead.y - way.y * s.ahead.x)) / 2
    let edge = SIMD2(-way.y, way.x) * half
    let to = SIMD4(at.x, at.y, at.z, c.joules / (run * 2 * half))
    var start = SIMD4(from.x, from.y, from.z, 0), startEdge = edge
    if let tip = c.tip {
      start = tip.end
      // cos 60°
      if simd_dot(way, tip.way) > 0.5 { startEdge = tip.edge }
    }
    c.joules = 0
    if start.w < 40 && to.w < 40 {
      c.tip = nil
      c.begin = at
      return
    }
    marks.append(SkidMark(from: start, to: to, edges: SIMD4(startEdge.x, startEdge.y, edge.x, edge.y)))
    c.tip = Tip(end: to, edge: edge, way: way)
  }

  /// What a wheel that burns where it stands leaves: the shape of its contact.
  private mutating func spot(_ at: SIMD3<Float>, _ ahead: SIMD2<Float>, _ rubber: Float) {
    let along = ahead * (length / 2), edge = SIMD2(-ahead.y, ahead.x) * (width / 2)
    marks.append(
      SkidMark(
        from: SIMD4(at.x - along.x, at.y, at.z - along.y, rubber), to: SIMD4(at.x + along.x, at.y, at.z + along.y, rubber),
        edges: SIMD4(edge.x, edge.y, edge.x, edge.y)))
  }
}
