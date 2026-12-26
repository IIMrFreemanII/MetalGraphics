import Foundation
import Metal
import ProfilerRuntime
import simd

/// A groom to work out, and what it is worked out on.
public struct GroomOrder: Sendable {
  public var graph: GroomGraph
  /// The skin that the hair is planted on: lines, masks and roots go by it.
  public var skin: HairSkin
  /// The same triangles as they are now. The hair is styled on these, so that a body can change its form and every hair keeps its place on it.
  public var form: HairSkin
  /// What hair is kept out of, around `form`. `solid` finds it by itself when there is none.
  public var body: HairBody?
  public var solid: HairSolid?
  public var pictures: [String: GroomPicture]

  public init(_ graph: GroomGraph, skin: HairSkin, form: HairSkin? = nil, body: HairBody? = nil, solid: HairSolid? = nil, pictures: [String: GroomPicture] = [:]) {
    (self.graph, self.skin, self.form, self.body, self.solid, self.pictures) = (graph, skin, form ?? skin, body, solid, pictures)
  }
}

/// Hair as a groom has it, on a skin at rest.
public final class Groomed: Equatable, Sendable {
  public let strands: HairStrands
  public let guides: Int
  /// Square metres of skin with hair on it, those with little hair counted as little.
  public let area: Float
  /// The shortest hair, the mean and the longest, in metres.
  public let lengths: SIMD3<Float>
  /// How long it took, all in all and on the GPU.
  public let milliseconds, gpuMilliseconds: Double
  /// Whether something keeps it out of the body: not when that has holes.
  public let isKeptOut: Bool
  /// The points of the skin that `GroomCook.follow` needs to know.
  public let watched: [UInt32]
  let follow: Follow
  public var hairs: Int { strands.count }

  /// What it takes to go along with the skin.
  struct Follow: Sendable {
    /// The guides' roots among `watched`, and that frame at rest, turned around.
    var guides: [(hold: Hold, back: simd_float4x4)]
    var holds: [Hold]
    var seats: [HairSeat]
    let buffers = Once<Buffers?>()
  }
  struct Hold { var a, b, c: UInt32; var u, v: Float }
  /// The seats and the holds where the GPU reads them.
  struct Buffers: @unchecked Sendable { let seats, holds: any MTLBuffer }

  init(strands: HairStrands, guides: Int, area: Float, lengths: SIMD3<Float>, milliseconds: Double, gpuMilliseconds: Double, isKeptOut: Bool, watched: [UInt32],
       follow: Follow) {
    (self.strands, self.guides, self.area, self.lengths) = (strands, guides, area, lengths)
    (self.milliseconds, self.gpuMilliseconds, self.isKeptOut, self.watched, self.follow) = (milliseconds, gpuMilliseconds, isKeptOut, watched, follow)
  }
  public static func == (a: Groomed, b: Groomed) -> Bool { a === b }
}

/// Works out grooms: plants roots and styles the guides on the CPU, then all hairs on the GPU. What a change does not touch is kept from the time before.
///
/// Never on the main thread or in a frame: it waits for the GPU. One at a time; others wait.
public final class GroomCook: @unchecked Sendable {
  private let device: any MTLDevice
  private let lock = NSLock()
  private let gpu: GroomGPU
  private var planted = Kept<PlantKey, HairRoots>(), lines = Kept<LineKey, HairLine>(), regions = Kept<LineKey, HairRegion>()
  private var styled = Kept<StyleKey, GuideSet>(12), led = Kept<LeadKey, Leads>(3), gathered = Kept<GroupKey, [UInt32]>(8)

  public init(on device: any MTLDevice) throws {
    self.device = device
    gpu = try GroomGPU(device)
  }

  /// Nil when no hair reaches Output, or none has skin to grow on.
  public func cook(_ order: GroomOrder) throws -> Groomed? {
    try lock.withLock {
      let start = Date()
      guard let plan = try plan(order) else { return nil }
      let (strands, time) = try gpu.run(plan.job)
      let guides = plan.guides, form = order.form
      var watched = [UInt32](), known = [UInt32: UInt32]()
      func hold(_ root: HairRoot) -> Groomed.Hold {
        let (i, j, k) = form.corners(Int(root.triangle))
        func slot(_ i: Int) -> UInt32 {
          if let old = known[UInt32(i)] { return old }
          known[UInt32(i)] = UInt32(watched.count)
          watched.append(UInt32(i))
          return UInt32(watched.count - 1)
        }
        return .init(a: slot(i), b: slot(j), c: slot(k), u: root.b, v: root.c)
      }
      let leads = guides.roots.roots.map { root -> (Groomed.Hold, simd_float4x4) in
        let (i, j, k) = form.corners(Int(root.triangle))
        return (hold(root), Self.frame(form.positions[i], form.positions[j], form.positions[k], root.b, root.c).inverse)
      }
      let holds = plan.roots.roots.map { hold($0) }
      return Groomed(strands: strands, guides: guides.count, area: plan.roots.area, lengths: Self.lengths(plan.job, strands),
                     milliseconds: Date().timeIntervalSince(start) * 1000, gpuMilliseconds: time, isKeptOut: plan.job.body != nil,
                     watched: watched, follow: .init(guides: leads, holds: holds, seats: plan.job.seats))
    }
  }

  /// Every hair is as long as it was planted, unless it was cut: then up to 2000 of them are measured.
  private static func lengths(_ job: GroomJob, _ strands: HairStrands) -> SIMD3<Float> {
    var low = Float.infinity, high: Float = 0, sum = 0.0, count = 0
    func add(_ length: Float) { (low, high, sum, count) = (min(low, length), max(high, length), sum + Double(length), count + 1) }
    if job.steps.contains(where: { $0.kind == .trim }) {
      strands.read { all in
        for i in Swift.stride(from: 0, to: strands.count, by: max(1, strands.count / 2000)) {
          let first = i * strands.stride + 1
          add((first + 1..<first + job.points).reduce(0) { $0 + simd_distance(all[$1], all[$1 - 1]) })
        }
      }
    } else { for seat in job.seats { add(seat.place.w) } }
    return [low, Float(sum / Double(max(count, 1))), high]
  }

  /// The hair where the skin has gone: `posed` has the points that `watched` asks for. Hair keeps the form it has at rest and turns with its roots.
  public func follow(_ hair: Groomed, _ posed: [SIMD3<Float>]) throws -> HairStrands {
    precondition(posed.count == hair.watched.count)
    return try lock.withLock {
      let turns = hair.follow.guides.map { lead -> simd_float4x4 in
        let h = lead.hold
        return Self.frame(posed[Int(h.a)], posed[Int(h.b)], posed[Int(h.c)], h.u, h.v) * lead.back
      }
      return try gpu.follow(hair, turns, posed)
    }
  }
  /// How a triangle lies, seen from a place on it.
  private static func frame(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ u: Float, _ v: Float) -> simd_float4x4 {
    let x = unit(b - a, or: [1, 0, 0]), z = unit(simd_cross(b - a, c - a), or: [0, 0, 1])
    return simd_float4x4(SIMD4(x, 0), SIMD4(simd_cross(z, x), 0), SIMD4(z, 0), SIMD4(a + u * (b - a) + v * (c - a), 1))
  }

  // MARK: from the graph to numbers

  struct Plan {
    var job: GroomJob
    var roots: HairRoots
    var guides: GuideSet
  }
  private struct PlantKey: Equatable { var count: Int, seed: UInt32, masks: [GroomTrace?], skin: HairSkin, isSpread: Bool }
  private struct LineKey: Equatable { var line: GroomTrace, skin: HairSkin }
  private struct StyleKey: Equatable { var node: GroomTrace, skin, form: HairSkin, body: HairBody? }
  private struct LeadKey: Equatable { var hairs, guides: HairRoots, parts: [HairLine], sides: [HairSides], share: Int }
  private struct GroupKey: Equatable { var hairs: HairRoots, sides: [HairSides], size: Float, seed: UInt32 }
  /// Which guides each hair follows, how much of each, and on which side of the partings it is.
  private struct Leads: Sendable { var guides: [SIMD4<UInt32>], weights: [SIMD4<Float>], sides: [HairSides] }

  /// All that the GPU needs to know.
  func plan(_ order: GroomOrder) throws -> Plan? {
    guard order.skin.matches(order.form) else { throw HairError("The skin that hair is planted on has other triangles than the one it is styled on.") }
    try order.graph.validate()
    guard let output = order.graph.nodes.first(where: { $0.kind == .output && !$0.isOff }) else { return nil }
    let trace = try GroomTrace(output, in: order.graph, pictures: order.pictures)
    var chain = [GroomTrace](), next = trace.inputs["hairs"]
    while let one = next, one.kind != .hair { chain.append(one); next = one.inputs["hairs"] }
    guard let hair = next, let source = hair.inputs["guides"] else { return nil }
    var order = order
    if order.body == nil, let solid = order.solid, let (low, high) = try reach(of: source, order) { order.body = solid.body(low, high) }
    let guides = try style(source, order)
    guard guides.count > 0 else { return nil }
    var first = source
    while let before = first.inputs["guides"] { first = before }
    let masks = [first.inputs["skin"], hair.inputs["mask"]]
    let count = hair.whole("count"), n = hair.whole("points"), seed = hair.seed &+ 0x4a17
    let roots = try planted(PlantKey(count: count, seed: seed, masks: masks, skin: order.skin, isSpread: false)) {
      HairRoots.plant(count, on: order.skin, mask: try mask(masks, order), seed: seed)
    }
    guard roots.count > 0 else { return nil }
    let leads = led(LeadKey(hairs: roots, guides: guides.roots, parts: guides.parts, sides: guides.sides, share: hair.whole("share"))) {
      Self.lead(roots, by: guides, share: hair.whole("share"))
    }
    let lengths = (0..<guides.count).map { guides.length($0) }, form = order.form
    let seats = filled(roots.count, HairSeat(place: .zero, normal: .zero, guides: .zero, weights: .zero)) { range, out in
      for i in range {
        let g = leads.guides[i], w = leads.weights[i]
        let length = w.x * lengths[Int(g.x)] + w.y * lengths[Int(g.y)] + w.z * lengths[Int(g.z)]
        out[i] = HairSeat(place: SIMD4(form.place(roots.roots[i]), length), normal: SIMD4(form.normal(roots.roots[i]), 0), guides: g, weights: w)
      }
    }
    var steps = [GroomStep(kind: .fill)]
    for node in chain.reversed() { steps += try self.steps(node, roots, leads.sides, points: n, order) }
    steps.append(GroomStep(kind: .finish))
    let job = GroomJob(seats: seats, guides: guides.places.map { SIMD4($0, 0) }, guidePoints: guides.points, points: n, steps: steps, body: order.body)
    return Plan(job: job, roots: roots, guides: guides)
  }

  /// Masks times each other.
  private func mask(_ traces: [GroomTrace?], _ order: GroomOrder) throws -> HairMask {
    var mask = HairMask()
    for case var trace? in traces {
      while true {
        switch trace.kind {
        case .scalp:
          if let line = trace.inputs["line"] {
            let region = try region(line, order)
            mask.parts.append(.region(region, soft: trace.number("soft") * 0.01, other: trace.flag("other")))
          }
        case .noise:
          mask.parts.append(.cloud(size: trace.number("size") * 0.01, low: trace.number("low"), high: trace.number("high"),
                                   edge: 0.35 * (1 - trace.number("contrast")) + 0.01, seed: trace.seed))
        case .random: mask.parts.append(.random(low: trace.number("low"), high: trace.number("high"), seed: trace.seed))
        case .along:
          mask.parts.append(.along(root: trace.number("root"), middle: trace.number("middle"), tip: trace.number("tip"), at: trace.number("at")))
        case .picture:
          guard let picture = trace.picture else { break }
          guard !order.skin.uv.isEmpty else { throw HairError("A picture needs a skin with a texture.") }
          mask.parts.append(.picture(picture, low: trace.number("low"), high: trace.number("high")))
        default: break
        }
        guard let next = trace.inputs["mask"] else { break }
        trace = next
      }
    }
    return mask
  }
  private func line(_ trace: GroomTrace, _ order: GroomOrder) throws -> HairLine {
    try lines(LineKey(line: trace, skin: order.skin)) {
      let knots = trace.places("points"), closed = trace.flag("closed")
      guard knots.count >= (closed ? 3 : 2) else { throw HairError("A closed line needs three points, another one two.") }
      return HairLine(knots, closed: closed, on: order.skin, laid: trace.flag("onSkin"))
    }
  }
  private func region(_ trace: GroomTrace, _ order: GroomOrder) throws -> HairRegion {
    let line = try line(trace, order)
    guard line.closed else { throw HairError("A hairline has to be a closed line.") }
    return regions(LineKey(line: trace, skin: order.skin)) { HairRegion(line, on: order.skin) }
  }

  /// As far as the hair of these guides can get, however it is styled.
  private func reach(of node: GroomTrace, _ order: GroomOrder) throws -> (low: SIMD3<Float>, high: SIMD3<Float>)? {
    var longest: Float = 0, first: GroomTrace? = node
    while let one = first, one.kind != .guides {
      if one.kind == .length { longest = max(longest, one.number("length") * 0.01) }
      first = one.inputs["guides"]
    }
    guard let first else { return nil }
    let places = try rooted(first, order).roots.map { order.form.place($0) }
    guard var low = places.first else { return nil }
    var high = low
    for p in places { (low, high) = (simd_min(low, p), simd_max(high, p)) }
    // Guides are 5 cm long before a Length says otherwise.
    let far = max(longest, 0.05) + 0.02
    return (low - far, high + far)
  }
  /// The roots of the guides that a Guides node plants.
  private func rooted(_ node: GroomTrace, _ order: GroomOrder) throws -> HairRoots {
    let count = node.whole("count"), masks = [node.inputs["skin"]], area = try mask(masks, order)
    return planted(PlantKey(count: count, seed: node.seed, masks: masks, skin: order.skin, isSpread: true)) {
      let many = HairRoots.plant(count * 5, on: order.skin, mask: area, seed: node.seed)
      return HairRoots(HairRoots.spread(many.places, keep: count, area: many.area).map { many.roots[$0] }, on: order.skin, area: many.area)
    }
  }

  /// The guides as they leave a node.
  private func style(_ node: GroomTrace, _ order: GroomOrder) throws -> GuideSet {
    let key = StyleKey(node: node, skin: order.skin, form: order.form, body: order.body)
    // What comes before is asked for first: `styled` cannot be changed while it is being changed.
    let before = try node.inputs["guides"].map { try style($0, order) }
    let mask = try mask([node.inputs["mask"]], order)
    return try styled(key) {
      if node.kind == .guides {
        return GuideSet(try rooted(node, order), skin: order.form, body: order.body, points: node.whole("points"))
      }
      guard var set = before else { throw HairError("\"\(node.kind.definition.title)\" needs guides.") }
      switch node.kind {
      case .length: set.lengthen(to: node.number("length") * 0.01, spread: node.number("spread"), seed: node.seed, mask: mask)
      case .part:
        if let trace = node.inputs["line"] { set.part(try line(trace, order), reach: node.number("reach") * 0.01, lean: node.number("lean") * .pi / 180) }
      case .direction:
        set.direct(.init(lean: node.number("lean") * .pi / 180, fall: node.number("fall"), coat: node.number("coat") * 0.01, bend: node.number("bend") * 0.01,
                         whirl: node.number("whirl") * .pi / 180, split: node.number("split"), comb: node.vector("comb"), crown: node.vector("crown")), mask: mask)
      case .lift: set.lift(by: node.number("lift") * 0.01, at: node.number("at") * 0.01, mask: mask)
      case .bend: set.bend(by: node.number("angle") * .pi / 180, from: node.number("start"), mask: mask)
      case .smooth: set.soften(node.number("strength"), rounds: node.whole("rounds"), around: node.number("around"), mask: mask)
      default: throw HairError("\"\(node.kind.definition.title)\" gives no guides.")
      }
      if node.kind != .length, node.kind != .direction { set.keepOut() }
      return set
    }
  }

  /// Finds the guides for every hair: the nearest ones on its side of the partings. None jumps as a root goes from one guide to the next.
  private static func lead(_ roots: HairRoots, by set: GuideSet, share: Int) -> Leads {
    let grid = PlaceGrid(set.roots.places, cell: (roots.area / Float(set.count)).squareRoot() * 1.2)
    let sides = filled(roots.count, HairSides()) { range, out in
      for i in range { out[i] = set.sides(at: roots.places[i], beside: Int(grid.nearest(roots.places[i], 1).0.x)) }
    }
    let nothing = (SIMD4<UInt32>.zero, SIMD4<Float>.zero)
    let found = filled(roots.count, nothing) { [sides] range, out in
      for i in range {
        var (near, far) = grid.nearest(roots.places[i], share + 1) { set.sides[$0].agrees(with: sides[i]) }
        if near.x < 0 { (near, far) = grid.nearest(roots.places[i], share + 1) }
        let end = far[share].isFinite ? max(far[share], 1e-6) : 2 * max(far[max(0, (0..<share).last { near[$0] >= 0 } ?? 0)], 1e-6)
        var w = SIMD4<Float>.zero, sum: Float = 0
        for e in 0..<share where near[e] >= 0 { let x = max(1 - far[e] / end, 0); w[e] = x * x; sum += w[e] }
        if sum > 1e-9 { w /= sum } else { w = [1, 0, 0, 0] }
        out[i] = (SIMD4<UInt32>(clamping: near), w)
      }
    }
    return Leads(guides: found.map(\.0), weights: found.map(\.1), sides: sides)
  }

  /// The hair in the middle of the clump that each one belongs to. Clumps are about `size` wide and never go across a parting.
  private func groups(_ roots: HairRoots, _ sides: [HairSides], size: Float, seed: UInt32) -> [UInt32] {
    gathered(GroupKey(hairs: roots, sides: sides, size: size, seed: seed)) {
      let count = min(max(Int(roots.area / (0.866 * size * size)), 1), max(roots.count / 3, 1)), step = max(1, roots.count / (count * 5))
      let some = Array(stride(from: Int(seed) % step, to: roots.count, by: step))
      let middles = HairRoots.spread(some.map { roots.places[$0] }, keep: count, area: roots.area).map { some[$0] }
      let grid = PlaceGrid(middles.map { roots.places[$0] }, cell: size)
      return filled(roots.count, 0) { range, out in
        for i in range {
          // Edges that wander, or all clumps would be cells of a honeycomb.
          let p = roots.places[i], off = SIMD3(cloud(p / size, seed), cloud(p / size, seed &+ 1), cloud(p / size, seed &+ 2)) - 0.5
          let near = Int(grid.nearest(p + 0.8 * size * off, 1) { sides[middles[$0]].agrees(with: sides[i]) }.0.x)
          out[i] = near < 0 ? UInt32(i) : UInt32(middles[near])
        }
      }
    }
  }

  private func steps(_ node: GroomTrace, _ roots: HairRoots, _ sides: [HairSides], points: Int, _ order: GroomOrder) throws -> [GroomStep] {
    let mask = try mask([node.inputs["mask"]], order)
    var step = GroomStep(kind: .fill, masks: mask.values(roots), along: mask.along(points: points))
    switch node.kind {
    case .clump:
      var size = node.number("size") * 0.01
      return (0..<node.whole("repeats")).map { round in
        var one = step
        one.kind = .clump
        one.seed = node.seed &+ UInt32(round)
        one.a = [node.number("tight"), node.number("start"), node.number("shape"), node.number("strays")]
        one.groups = groups(roots, sides, size: size, seed: one.seed)
        size *= node.number("shrink")
        return one
      }
    case .wave:
      // Locks of the size of a Clump, with its seed, are its clumps.
      step.kind = .wave
      step.a = [node.number("length") * 0.01, node.number("height") * 0.01, node.number("start") * 0.01, node.number("grow") * 0.01]
      step.b = [node.number("curl"), node.number("vary"), 0, 0]
      step.groups = groups(roots, sides, size: node.number("lock") * 0.01, seed: node.seed)
    case .frizz: (step.kind, step.a) = (.frizz, [node.number("height") * 0.001, node.number("length") * 0.01, node.number("start") * 0.01, 0])
    case .strays: (step.kind, step.a) = (.strays, [node.number("share"), node.number("height") * 0.01, node.number("length") * 0.01, 0])
    case .trim:
      (step.kind, step.a) = (.trim, [node.number("longest") * 0.01, node.number("uneven"), 0, 0])
      let level = node.number("level") * 0.01
      if level > 0 { step.b = [roots.places.reduce(-.infinity) { max($0, $1.y) } - level, 1, 0, 0] }
    case .thickness: return [GroomStep(kind: .thickness, a: [node.number("root") * 0.5e-6, node.number("tip") * 0.5e-6, node.number("taper"), 0])]
    default: throw HairError("\"\(node.kind.definition.title)\" gives no hairs.")
    }
    step.seed = node.seed &+ UInt32(node.kind.rawValue.utf8.reduce(0) { $0 * 7 + Int($1) } & 0xffff)
    return [step]
  }
}
