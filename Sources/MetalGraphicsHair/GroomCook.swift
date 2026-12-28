import Foundation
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
  /// What the Guide Curves nodes of the graph ask for, by name, on `skin`.
  public var curves: [String: GroomCurves]

  public init(_ graph: GroomGraph, skin: HairSkin, form: HairSkin? = nil, body: HairBody? = nil, solid: HairSolid? = nil, pictures: [String: GroomPicture] = [:],
              curves: [String: GroomCurves] = [:]) {
    (self.graph, self.skin, self.form, self.body, self.solid, self.pictures, self.curves) = (graph, skin, form ?? skin, body, solid, pictures, curves)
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
  /// The guides, for hair that moves. Nil without a Simulate node.
  let leading: Leading?
  /// The points of the skin that `HairMotion` needs to know: those under the guides.
  public var led: [UInt32] { leading?.watched ?? [] }
  /// Whether a Simulate node moves it.
  public var moves: Bool { leading != nil }
  /// What holds the hair of Tie and Braid nodes together. It moves as the hair does.
  public let bands: [Band]
  public struct Band: Sendable {
    /// The loops, as a few thick hairs.
    public let hair: Groomed
    public let look: HairLook
  }
  public var hairs: Int { strands.count }

  /// The guides as they are styled, where they stand, and how they move. A tied one begins where it is tied, and a braid is one thick guide of its own.
  struct Leading: Sendable {
    var places: [SIMD3<Float>], points: Int
    /// The roots among `watched`, as `Follow.guides` has them, and where those are at rest.
    var holds: [Hold], watched: [UInt32], skin: [SIMD3<Float>]
    var settings: HairSettings
    /// For each guide, or none when all are hairs.
    var kinds = [HairGuides.Kind]()
  }

  /// What it takes to go along with the skin.
  struct Follow: Sendable {
    /// The guides' roots among `watched`, and that frame at rest, turned around. When something is tied, from `first` on; before them is what each guide that moves
    /// hangs on, which for a tied one is the skin under its tie.
    var guides: [(hold: Hold, back: simd_float4x4)]
    var holds: [Hold]
    var seats: [HairSeat]
    var first = 0
    /// Which guide that moves a tied hair hangs on.
    func chain(_ seat: HairSeat) -> Int { Int(seat.guides.w > 0 ? seat.guides.w - 1 : seat.guides.x) }
    let buffers = Once<Buffers?>()
  }
  struct Hold { var a, b, c: UInt32; var u, v: Float }

  init(strands: HairStrands, guides: Int, area: Float, lengths: SIMD3<Float>, milliseconds: Double, gpuMilliseconds: Double, isKeptOut: Bool, watched: [UInt32],
       follow: Follow, leading: Leading?, bands: [Band] = []) {
    (self.strands, self.guides, self.area, self.lengths) = (strands, guides, area, lengths)
    (self.milliseconds, self.gpuMilliseconds, self.isKeptOut, self.watched, self.follow, self.leading) = (milliseconds, gpuMilliseconds, isKeptOut, watched, follow, leading)
    self.bands = bands
  }
  public static func == (a: Groomed, b: Groomed) -> Bool { a === b }
}

/// What does the steps of a groom to all hairs: `GroomGPU`, or without one the processor.
protocol GroomWorker: AnyObject {
  /// The hairs, and the milliseconds that they took the GPU.
  func run(_ job: GroomJob) throws -> (HairStrands, Double)
  /// The same hairs where the skin has gone: turned by `turns`, which each root names, or along with the corners of `skin`.
  func follow(_ hair: Groomed, _ turns: [simd_float4x4], _ skin: [SIMD3<Float>]) throws -> HairStrands

  /// Hair at rest at the first of two moments, ready to move.
  func begin(_ guides: HairGuides, _ a: HairMoment, _ b: HairMoment, _ numbers: HairNumbers) throws -> HairState
  /// Some ticks later, all between the same two moments, and the milliseconds that they took the GPU.
  func move(_ guides: HairGuides, _ state: HairState, _ a: HairMoment, _ b: HairMoment, _ ticks: [HairNumbers]) throws -> (HairState, Double)
  /// Every hair where its guides have gone.
  func carry(_ hair: Groomed, _ guides: HairGuides, _ state: HairState, _ now: HairMoment, _ skin: [SIMD3<Float>], _ into: HairTurn, _ out: HairTurn) throws -> HairStrands
}

/// Works out grooms: plants roots and styles the guides on the CPU, then all hairs on the GPU. What a change does not touch is kept from the time before.
///
/// Never on the main thread or in a frame: it waits for the GPU. One at a time; others wait.
public final class GroomCook: @unchecked Sendable {
  private let lock = NSLock()
  private let worker: any GroomWorker
  private var planted = Kept<PlantKey, HairRoots>(), lines = Kept<LineKey, HairLine>(), regions = Kept<LineKey, HairRegion>()
  private var styled = Kept<StyleKey, GuideSet>(12), led = Kept<LeadKey, Leads>(3), gathered = Kept<GroupKey, [UInt32]>(8)

  init(_ worker: any GroomWorker) { self.worker = worker }

  /// Nil when no hair reaches Output, or none has skin to grow on.
  public func cook(_ order: GroomOrder) throws -> Groomed? {
    try lock.withLock {
      let start = Date()
      guard let plan = try plan(order) else { return nil }
      let (strands, time) = try worker.run(plan.job)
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
      let chains = guides.ties.isEmpty ? nil : HairChains(guides)
      let leads = ((chains?.roots ?? []) + (chains?.order.map { guides.roots.roots[$0] } ?? guides.roots.roots)).map { root -> (Groomed.Hold, simd_float4x4) in
        let (i, j, k) = form.corners(Int(root.triangle))
        return (hold(root), Self.frame(form.positions[i], form.positions[j], form.positions[k], root.b, root.c).inverse)
      }
      // Those under the guides come first.
      let leading = plan.settings.map { settings in
        Groomed.Leading(places: chains?.places ?? guides.places, points: chains?.points ?? guides.points, holds: leads.map(\.0), watched: watched,
                        skin: watched.map { form.positions[Int($0)] }, settings: settings, kinds: chains?.kinds ?? [])
      }
      let holds = plan.roots.roots.map { hold($0) }
      let follow = Groomed.Follow(guides: leads, holds: holds, seats: chains?.seats(plan.job.seats) ?? plan.job.seats, first: chains?.roots.count ?? 0)
      let bands = try chains?.bands.map { band -> Groomed.Band in
        let seat = HairSeat(place: .zero, normal: [0, 0, 0, -1], guides: [0, 0, 0, UInt32(band.chain + 1)], weights: [1, 0, 0, 0]), n = band.tie.band.count
        let own = Groomed.Follow(guides: leads, holds: Array(repeating: leads[band.chain].0, count: n), seats: Array(repeating: seat, count: n), first: follow.first)
        let hair = Groomed(strands: try HairStrands(band.tie.band.flatMap { $0 }, perHair: band.tie.band[0].count), guides: 0, area: 0, lengths: .zero, milliseconds: 0, gpuMilliseconds: 0,
                           isKeptOut: false, watched: watched, follow: own, leading: nil)
        return Groomed.Band(hair: hair, look: band.tie.look)
      } ?? []
      return Groomed(strands: strands, guides: guides.count, area: plan.roots.area, lengths: Self.lengths(plan.job, strands),
                     milliseconds: Date().timeIntervalSince(start) * 1000, gpuMilliseconds: time, isKeptOut: plan.job.body != nil,
                     watched: watched, follow: follow, leading: leading, bands: bands)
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
      return try worker.follow(hair, turns, posed)
    }
  }
  // Hair that moves: `HairMotion` asks for it.
  func begin(_ guides: HairGuides, _ a: HairMoment, _ b: HairMoment, _ numbers: HairNumbers) throws -> HairState { try lock.withLock { try worker.begin(guides, a, b, numbers) } }
  func move(_ guides: HairGuides, _ state: HairState, _ a: HairMoment, _ b: HairMoment, _ ticks: [HairNumbers]) throws -> (HairState, Double) {
    try lock.withLock { try worker.move(guides, state, a, b, ticks) }
  }
  func carry(_ hair: Groomed, _ guides: HairGuides, _ state: HairState, _ now: HairMoment, _ skin: [SIMD3<Float>], _ into: HairTurn, _ out: HairTurn) throws -> HairStrands {
    try lock.withLock { try worker.carry(hair, guides, state, now, skin, into, out) }
  }

  /// How a triangle lies, seen from a place on it.
  static func frame(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ u: Float, _ v: Float) -> simd_float4x4 {
    let x = unit(b - a, or: [1, 0, 0]), z = unit(simd_cross(b - a, c - a), or: [0, 0, 1])
    return simd_float4x4(SIMD4(x, 0), SIMD4(simd_cross(z, x), 0), SIMD4(z, 0), SIMD4(a + u * (b - a) + v * (c - a), 1))
  }

  /// How the skin has turned at a root from one form to another.
  static func turn(_ root: HairRoot, from old: HairSkin, to new: HairSkin) -> simd_float3x3 {
    guard old !== new else { return matrix_identity_float3x3 }
    let (i, j, k) = old.corners(Int(root.triangle))
    func turned(_ skin: HairSkin) -> simd_float3x3 {
      let all = frame(skin.positions[i], skin.positions[j], skin.positions[k], root.b, root.c).columns
      return simd_float3x3([all.0.x, all.0.y, all.0.z], [all.1.x, all.1.y, all.1.z], [all.2.x, all.2.y, all.2.z])
    }
    return turned(new) * turned(old).transpose
  }

  // MARK: from the graph to numbers

  struct Plan {
    var job: GroomJob
    var roots: HairRoots
    var guides: GuideSet
    /// What the Simulate node says that is closest to the hairs.
    var settings: HairSettings?
  }
  private struct PlantKey: Equatable { var count: Int, seed: UInt32, masks: [GroomTrace?], skin: HairSkin, isSpread: Bool, curves: GroomCurves? = nil }
  private struct LineKey: Equatable { var line: GroomTrace, skin: HairSkin }
  private struct StyleKey: Equatable { var node: GroomTrace, skin, form: HairSkin, body: HairBody? }
  private struct LeadKey: Equatable { var hairs, guides: HairRoots, parts: [HairLine], sides: [HairSides], share: Int, locks: HairLocks? }
  private struct GroupKey: Equatable { var hairs: HairRoots, sides: [HairSides], size: Float, seed: UInt32, locks: HairLocks?, leads: [SIMD4<UInt32>]? = nil, middles = [Int]() }
  /// Which guides each hair follows, how much of each, and on which side of the partings it is.
  private struct Leads: Sendable {
    var guides: [SIMD4<UInt32>], weights: [SIMD4<Float>], sides: [HairSides]
    /// Which hairs are one lock, when the guides are sorted into locks.
    var locks: HairLocks?
  }

  /// All that the GPU needs to know.
  func plan(_ order: GroomOrder) throws -> Plan? {
    guard order.skin.matches(order.form) else { throw HairError("The skin that hair is planted on has other triangles than the one it is styled on.") }
    try order.graph.validate()
    guard let output = order.graph.nodes.first(where: { $0.kind == .output && !$0.isOff }) else { return nil }
    let trace = try GroomTrace(output, in: order.graph, pictures: order.pictures, curves: order.curves)
    var chain = [GroomTrace](), next = trace.inputs["hairs"]
    while let one = next, one.kind != .hair { chain.append(one); next = one.inputs["hairs"] }
    guard let hair = next, let source = hair.inputs["guides"] else { return nil }
    var order = order
    if order.body == nil, let solid = order.solid, let (low, high) = try reach(of: source, order) { order.body = solid.body(low, high) }
    let guides = try style(source, order)
    guard guides.count > 0 else { return nil }
    var first = source, simulate: GroomTrace?
    while true {
      if first.kind == .simulate, simulate == nil { simulate = first }
      guard let before = first.inputs["guides"] else { break }
      first = before
    }
    let masks = [first.inputs["skin"], hair.inputs["mask"]]
    let count = hair.whole("count"), n = hair.whole("points"), seed = hair.seed &+ 0x4a17
    let roots = try planted(PlantKey(count: count, seed: seed, masks: masks, skin: order.skin, isSpread: false)) {
      HairRoots.plant(count, on: order.skin, mask: try mask(masks, order), seed: seed)
    }
    guard roots.count > 0 else { return nil }
    let leads = led(LeadKey(hairs: roots, guides: guides.roots, parts: guides.parts, sides: guides.sides, share: hair.whole("share"), locks: guides.locks)) {
      Self.lead(roots, by: guides, share: hair.whole("share"))
    }
    let lengths = (0..<guides.count).map { guides.length($0) }, form = order.form
    let ties = guides.ties.isEmpty ? nil : (0..<guides.count).map { i in guides.tie(i).map { SIMD2($0.held, $0.free) } ?? .zero }
    let seats = filled(roots.count, HairSeat(place: .zero, normal: .zero, guides: .zero, weights: .zero)) { range, out in
      for i in range {
        var g = leads.guides[i], w = leads.weights[i]
        let length = w.x * lengths[Int(g.x)] + w.y * lengths[Int(g.y)] + w.z * lengths[Int(g.z)]
        // The guides of a hair are all in one tie, or none is.
        let tie = ties.map { w.x * $0[Int(g.x)] + w.y * $0[Int(g.y)] + w.z * $0[Int(g.z)] } ?? .zero
        (g.w, w.w) = (0, tie.y)
        out[i] = HairSeat(place: SIMD4(form.place(roots.roots[i]), length), normal: SIMD4(form.normal(roots.roots[i]), tie.x), guides: g, weights: w)
      }
    }
    var steps = [GroomStep(kind: .fill, a: [hair.number("gather"), hair.number("within") * 0.01, leads.locks == nil ? 0 : 1, 0])]
    for node in chain.reversed() { steps += try self.steps(node, roots, leads, by: guides, points: n, order) }
    steps.append(GroomStep(kind: .finish))
    let job = GroomJob(seats: seats, guides: guides.places.map { SIMD4($0, 0) }, guidePoints: guides.points, points: n, steps: steps, body: order.body)
    return Plan(job: job, roots: roots, guides: guides, settings: simulate.map { HairSettings($0) })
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

  /// What a Tie or a Braid is to do, and the line it does so along: that is where the skin has gone since the line was drawn.
  private func gather(_ node: GroomTrace, _ set: inout GuideSet, _ mask: HairMask, _ shape: HairShape?, _ order: GroomOrder) throws {
    guard let trace = node.inputs["line"] else { throw HairError("\"\(node.kind.definition.title)\" needs a curve: from where the hair is held, the way it leaves there.") }
    let line = try line(trace, order)
    guard !line.closed else { throw HairError("The curve of \"\(node.kind.definition.title)\" has to be an open one.") }
    var how = HairGather(width: node.number("width") * 0.01, taper: node.number("taper"), coat: node.number("coat") * 0.01, lift: node.number("lift") * 0.01, sweep: node.number("sweep") * 0.01,
                         bend: node.number("bend") * 0.01, loops: node.whole("loops"), band: node.number("band") * 0.001, color: node.vector("color"), isFixed: node.flag("fixed"), seed: node.seed)
    if node.kind == .braid {
      how.tail = node.number("tuft") * 0.01
      how.weave = .init(length: node.number("length") * 0.01, tight: node.number("tight"))
    } else { (how.tail, how.uneven, how.full, how.flat) = (node.number("tail") * 0.01, node.number("uneven"), node.number("full") * 0.01, node.number("flat")) }
    let hold = order.skin.nearest(line.points[0]), foot = order.skin.place(hold), now = order.form.place(hold), turn = Self.turn(hold, from: order.skin, to: order.form)
    set.gather(along: line.points.map { now + turn * ($0 - foot) }, at: hold, how, under: shape, mask: mask)
  }

  /// As far as the hair of these guides can get, however it is styled.
  private func reach(of node: GroomTrace, _ order: GroomOrder) throws -> (low: SIMD3<Float>, high: SIMD3<Float>)? {
    var longest: Float = 0, first: GroomTrace? = node, more = [SIMD3<Float>]()
    while let one = first, one.kind != .guides, one.kind != .guideCurves {
      switch one.kind {
      case .length: longest = max(longest, one.number("length") * 0.01)
      case .tie, .braid:
        longest = max(longest, (one.kind == .tie ? one.number("tail") + one.number("full") : one.number("length") + one.number("tuft") + one.number("width")) * 0.01)
        if let line = one.inputs["line"] { more += try self.line(line, order).points }
      default: break
      }
      first = one.inputs["guides"]
    }
    guard let first else { return nil }
    var places = try rooted(first, order).roots.map { order.form.place($0) }
    if first.kind == .guideCurves { places = try style(first, order).places }
    guard var low = places.first else { return nil }
    places += more
    var high = low
    for p in places { (low, high) = (simd_min(low, p), simd_max(high, p)) }
    // Guides are 5 cm long before a Length says otherwise.
    let far = max(longest, 0.05) + 0.02
    return (low - far, high + far)
  }
  /// The roots of the guides that a Guides node plants.
  private func rooted(_ node: GroomTrace, _ order: GroomOrder) throws -> HairRoots {
    let masks = [node.inputs["skin"]], area = try mask(masks, order)
    if let curves = node.curves {
      // As many as there are curves. Those whose roots are not where hair grows only lead the hairs beside them.
      return planted(PlantKey(count: curves.count, seed: 0, masks: masks, skin: order.skin, isSpread: true, curves: curves)) {
        let places = curves.places, skin = order.skin
        let roots = filled(curves.count, HairRoot(triangle: 0, b: 0, c: 0), by: 16) { range, out in for i in range { out[i] = skin.nearest(places[i * curves.points]) } }
        let some = HairRoots.plant(1000, on: skin, mask: area, seed: 0)
        return HairRoots(roots, on: skin, area: some.area)
      }
    }
    let count = node.whole("count")
    return planted(PlantKey(count: count, seed: node.seed, masks: masks, skin: order.skin, isSpread: true)) {
      let many = HairRoots.plant(count * 5, on: order.skin, mask: area, seed: node.seed)
      return HairRoots(HairRoots.spread(many.places, keep: count, area: many.area).map { many.roots[$0] }, on: order.skin, area: many.area)
    }
  }

  /// The guides as they leave a node.
  private func style(_ node: GroomTrace, _ order: GroomOrder) throws -> GuideSet {
    // How guides move changes nothing about how they are styled.
    if node.kind == .simulate, let before = node.inputs["guides"] { return try style(before, order) }
    let key = StyleKey(node: node, skin: order.skin, form: order.form, body: order.body)
    // What comes before is asked for first: `styled` cannot be changed while it is being changed.
    let before = try node.inputs["guides"].map { try style($0, order) }
    let mask = try mask([node.inputs["mask"]], order), shape = try node.inputs["shape"].map { try HairShape(style($0, order)) }
    return try styled(key) {
      if node.kind == .guides {
        return GuideSet(try rooted(node, order), skin: order.form, body: order.body, points: node.whole("points"))
      }
      if let curves = node.curves {
        let roots = try rooted(node, order), line = try node.inputs["line"].map { try line($0, order) }, places = curves.places, each = curves.points
        var offsets = [SIMD3<Float>]()
        offsets.reserveCapacity(places.count)
        for i in 0..<curves.count {
          let first = places[i * each], turn = Self.turn(roots.roots[i], from: order.skin, to: order.form)
          for k in 0..<each { offsets.append(turn * (places[i * each + k] - first)) }
        }
        var set = GuideSet(roots, skin: order.form, body: order.body, points: node.whole("points"), offsets: offsets, each: each, parting: line, locks: curves.locks)
        set.keepOut()
        return set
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
      case .tie, .braid: try gather(node, &set, mask, shape, order)
      case .smooth: set.soften(node.number("strength"), rounds: node.whole("rounds"), around: node.number("around"), mask: mask)
      default: throw HairError("\"\(node.kind.definition.title)\" gives no guides.")
      }
      if node.kind != .length, node.kind != .direction { set.keepOut() }
      return set
    }
  }

  /// Finds the guides for every hair: the nearest ones on its side of the partings. None jumps as a root goes from one guide to the next, only from lock to lock:
  /// where the guides are sorted, a hair follows those of the lock that the nearest one is in.
  private static func lead(_ roots: HairRoots, by set: GuideSet, share: Int) -> Leads {
    let grid = PlaceGrid(set.roots.places, cell: (roots.area / Float(set.count)).squareRoot() * 1.2)
    let sides = filled(roots.count, HairSides()) { range, out in
      for i in range { out[i] = set.sides(at: roots.places[i], beside: Int(grid.nearest(roots.places[i], 1).0.x)) }
    }
    let nothing = (SIMD4<UInt32>.zero, SIMD4<Float>.zero, UInt32(0))
    let found = filled(roots.count, nothing) { [sides] range, out in
      for i in range {
        let wanted = set.locks == nil ? share + 1 : 1
        var (near, far) = grid.nearest(roots.places[i], wanted) { set.sides[$0].agrees(with: sides[i]) }
        if near.x < 0 { (near, far) = grid.nearest(roots.places[i], wanted) }
        var lock: UInt32 = 0
        if let locks = set.locks {
          let side = set.sides[Int(near.x)]
          lock = locks.of[Int(near.x)]
          let first = Int(near.x), isFit = { set.sides[$0].agrees(with: side) && set.goes($0, with: first) }
          // A tie may be all of the hair: too much to look through.
          if locks.members[Int(lock)].count > 64 { (near, far) = grid.nearest(roots.places[i], share + 1) { locks.of[$0] == lock && isFit($0) } } else {
            (near, far) = grid.nearest(roots.places[i], share + 1, among: locks.members[Int(lock)], isFit)
          }
        }
        let end = far[share].isFinite ? max(far[share], 1e-6) : 2 * max(far[max(0, (0..<share).last { near[$0] >= 0 } ?? 0)], 1e-6)
        var w = SIMD4<Float>.zero, sum: Float = 0
        for e in 0..<share where near[e] >= 0 { let x = max(1 - far[e] / end, 0); w[e] = x * x; sum += w[e] }
        if sum > 1e-9 { w /= sum } else { w = [1, 0, 0, 0] }
        out[i] = (SIMD4<UInt32>(clamping: near), w, lock)
      }
    }
    return Leads(guides: found.map(\.0), weights: found.map(\.1), sides: sides, locks: set.locks.map { HairLocks(of: found.map(\.2), count: $0.members.count) })
  }

  /// The hair in the middle of the clump that each one belongs to. Clumps are about `size` wide and never go across a parting, or from lock to lock.
  private func groups(_ roots: HairRoots, _ leads: Leads, size: Float, seed: UInt32) -> [UInt32] {
    let sides = leads.sides
    return gathered(GroupKey(hairs: roots, sides: sides, size: size, seed: seed, locks: leads.locks)) {
      if let locks = leads.locks { return Self.split(locks, roots, size: size, seed: seed) }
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

  /// Clumps of about `size` in every lock: at least one, which is all of it.
  private static func split(_ locks: HairLocks, _ roots: HairRoots, size: Float, seed: UInt32) -> [UInt32] {
    filledByLock(locks, roots.count) { all, put in
      let area = roots.area * Float(all.count) / Float(roots.count), count = min(max(Int((area / (0.866 * size * size)).rounded()), 1), max(all.count / 3, 1))
      let step = max(1, all.count / (count * 5)), some = stride(from: Int(seed) % step, to: all.count, by: step).map { all[$0] }
      let firsts = HairRoots.spread(some.map { roots.places[Int($0)] }, keep: count, area: area).map { roots.places[Int(some[$0])] }
      // Edges that wander, as those of other clumps.
      @Sendable func moved(_ i: UInt32) -> SIMD3<Float> {
        let p = roots.places[Int(i)], off = SIMD3(cloud(p / size, seed), cloud(p / size, seed &+ 1), cloud(p / size, seed &+ 2)) - 0.5
        return p + 0.8 * size * off
      }
      let clump: [Int]
      if all.count > 4096 {
        // A tie may be all of the hair.
        let grid = PlaceGrid(firsts, cell: size)
        clump = filled(all.count, 0) { range, out in for e in range { out[e] = Int(grid.nearest(moved(all[e]), 1).0.x) } }
      } else {
        clump = all.map { i in let q = moved(i); return firsts.indices.min { simd_distance_squared(firsts[$0], q) < simd_distance_squared(firsts[$1], q) }! }
      }
      // So few clumps have to be led from their middles, not from the edge of the lock.
      var means = [SIMD4<Float>](repeating: .zero, count: firsts.count), middles = [(hair: UInt32, far: Float)](repeating: (0, .infinity), count: firsts.count)
      for (i, c) in zip(all, clump) { means[c] += SIMD4(roots.places[Int(i)], 1) }
      for (i, c) in zip(all, clump) {
        let mean = means[c] / means[c].w, far = simd_distance_squared(roots.places[Int(i)], SIMD3(mean.x, mean.y, mean.z))
        if far < middles[c].far { middles[c] = (i, far) }
      }
      for (i, c) in zip(all, clump) { put(i, middles[c].hair) }
    }
  }
  /// `body` gets the hairs of a lock, and says for each what it is to have.
  private static func filledByLock(_ locks: HairLocks, _ count: Int, _ body: @Sendable ([UInt32], (UInt32, UInt32) -> Void) -> Void) -> [UInt32] {
    var out = [UInt32](repeating: 0, count: count)
    out.withUnsafeMutableBufferPointer { out in
      let shared = Shared(out)
      everywhere(locks.members.count, by: 8) { for lock in $0 where !locks.members[lock].isEmpty { body(locks.members[lock]) { shared.all[Int($0)] = $1 } } }
    }
    return out
  }

  /// The hair closest to the root of its first guide, for each hair that follows this guide before others. For a lock the one closest to the guide in its middle.
  private func groups(_ roots: HairRoots, _ leads: Leads, by set: GuideSet) -> [UInt32] {
    let guides = set.roots
    if let locks = leads.locks, let all = set.locks {
      let middles = set.middles(of: all)
      return gathered(GroupKey(hairs: roots, sides: leads.sides, size: 0, seed: 0, locks: locks, middles: middles)) {
        Self.filledByLock(locks, roots.count) { hairs, put in
          let place = guides.places[middles[Int(locks.of[Int(hairs[0])])]]
          let middle = hairs.min { simd_distance_squared(roots.places[Int($0)], place) < simd_distance_squared(roots.places[Int($1)], place) }!
          for i in hairs { put(i, middle) }
        }
      }
    }
    return gathered(GroupKey(hairs: roots, sides: leads.sides, size: 0, seed: 0, locks: nil, leads: leads.guides)) {
      var middles = [(hair: UInt32, far: Float)](repeating: (0, .infinity), count: guides.count)
      for i in 0..<roots.count {
        let guide = Int(leads.guides[i].x), far = simd_distance_squared(roots.places[i], guides.places[guide])
        if far < middles[guide].far { middles[guide] = (UInt32(i), far) }
      }
      return leads.guides.map { middles[Int($0.x)].hair }
    }
  }

  private func steps(_ node: GroomTrace, _ roots: HairRoots, _ leads: Leads, by guides: GuideSet, points: Int, _ order: GroomOrder) throws -> [GroomStep] {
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
        one.b = [leads.locks == nil ? 0 : 1, node.number("head"), 0, 0]
        // The hairs of one guide or lock first, then smaller clumps.
        if round == 0, node.flag("guides") { one.groups = groups(roots, leads, by: guides) } else {
          one.groups = groups(roots, leads, size: size, seed: one.seed)
          size *= node.number("shrink")
        }
        return one
      }
    case .wave:
      // Locks of the size of a Clump, with its seed, are its clumps.
      step.kind = .wave
      step.a = [node.number("length") * 0.01, node.number("height") * 0.01, node.number("start") * 0.01, node.number("grow") * 0.01]
      step.b = [node.number("curl"), node.number("vary"), 0, 0]
      step.groups = groups(roots, leads, size: node.number("lock") * 0.01, seed: node.seed)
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
