import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// Where the skin and the things beside it are at a moment of the timeline.
public struct HairPose: Sendable {
  /// The points of the skin that `Groomed.led` names, in the space of what the hair grows on.
  public var skin: [SIMD3<Float>]
  /// From that space into the scene.
  public var place: simd_float4x4
  /// From the space of each obstacle into the scene.
  public var obstacles: [simd_float4x4]
  public init(skin: [SIMD3<Float>], place: simd_float4x4, obstacles: [simd_float4x4] = []) { (self.skin, self.place, self.obstacles) = (skin, place, obstacles) }
}

/// Where the points of all guides are at a tick, and how fast they go: two numbers after each other for every point. Those after a root are as seen from it.
final class HairState: @unchecked Sendable {
  let memory: [SIMD4<Float>]?
  let buffer: (any MTLBuffer)?
  private let release: (@Sendable (any MTLBuffer) -> Void)?
  init(_ memory: [SIMD4<Float>]) { (self.memory, buffer, release) = (memory, nil, nil) }
  init(_ buffer: any MTLBuffer, release: @escaping @Sendable (any MTLBuffer) -> Void) { (memory, self.buffer, self.release) = (nil, buffer, release) }
  deinit { if let buffer { release?(buffer) } }

  func read<R>(_ count: Int, _ body: (UnsafeBufferPointer<SIMD4<Float>>) throws -> R) rethrows -> R {
    if let memory { return try memory.withUnsafeBufferPointer(body) }
    return try withExtendedLifetime(buffer) { try body(UnsafeBufferPointer(start: buffer!.contents().assumingMemoryBound(to: SIMD4<Float>.self), count: count)) }
  }
}

/// Hair that moves along a timeline: 120 ticks a second, whoever asks for them.
///
/// A tick has the same hair however one gets there. What was worked out is kept twice a second, so that going back takes 60 ticks at most. Where the skin is it asks for
/// every few ticks, and goes evenly from one to the next. One at a time; never on the main thread or in a frame, unless the GPU is quick enough for you: it waits for it.
public final class HairMotion {
  public let hair: Groomed
  let guides: HairGuides
  /// The tick that it is at. Nil before the first.
  public private(set) var tick: Int?
  /// How many ticks it has worked out since it was made, and how many milliseconds the GPU took for them.
  public private(set) var worked = 0, gpuMilliseconds = 0.0
  /// How large what the hair grows on is in the scene. Hair is moved as if that were 1.
  let scale: Float
  private let cook: GroomCook
  private let stretch: SIMD3<Float>, gravity: SIMD3<Float>, rest: [simd_float4x4]
  private(set) var state: HairState?
  private var kept = [(tick: Int, state: HairState)]()
  private var moments = [(tick: Int, moment: HairMoment, pose: HairPose)]()
  /// A state is kept every so many ticks, and at most so many are.
  static let keep = 60
  private let most: Int

  /// `place` is what takes the style into the scene when nothing moves: the way that it hangs there is how it was made. Nil when the groom has no Simulate node.
  /// The first `bones` of the obstacles are the skin, by the bones that move it.
  public init?(_ hair: Groomed, by cook: GroomCook, place: simd_float4x4, obstacles: [HairObstacle] = [], bones: Int = 0) {
    guard let led = hair.leading else { return nil }
    let settings = led.settings
    (self.hair, self.cook) = (hair, cook)
    let x = SIMD3(place.columns.0.x, place.columns.0.y, place.columns.0.z), y = SIMD3(place.columns.1.x, place.columns.1.y, place.columns.1.z),
      z = SIMD3(place.columns.2.x, place.columns.2.y, place.columns.2.z)
    let size = SIMD3(max(simd_length(x), 1e-6), max(simd_length(y), 1e-6), max(simd_length(z), 1e-6))
    let scale = pow(size.x * size.y * size.z, 1 / 3)
    let stretch = size / scale
    (self.scale, self.stretch) = (scale, stretch)
    gravity = [0, -HairSettings.gravity * settings.weight, 0]
    let turn = simd_float3x3(x / size.x, y / size.y, z / size.z)
    guides = HairGuides(led.places.map { $0 * stretch }, points: led.points, settings: settings, gravity: turn.transpose * gravity / scale, obstacles: obstacles, bones: bones, kinds: led.kinds)
    rest = led.holds.map { hold in GroomCook.frame(led.skin[Int(hold.a)] * stretch, led.skin[Int(hold.b)] * stretch, led.skin[Int(hold.c)] * stretch, hold.u, hold.v).inverse }
    most = max(4, 400_000_000 / max(1, guides.beads.count * 32))
  }

  /// Goes to a tick. Where things are is asked for at every whole `step` around it, and at none of them twice in a row. False when `going` said no on the way: then it is
  /// where it had got to.
  @discardableResult
  public func go(to goal: Int, step: Int, pose: (Int) throws -> HairPose, going: (Int) -> Bool = { _ in true }) throws -> Bool {
    let goal = max(goal, 0)
    if tick == goal { return true }
    if let at = tick, at < goal, goal - at <= Self.keep || !kept.contains(where: { $0.tick > at && $0.tick <= goal }) {} else {
      let from = kept.last { $0.tick <= goal }
      (tick, state) = (from?.tick, from?.state)
    }
    if tick == nil {
      let first = try moment(0, pose), next = try moment(step, pose)
      state = try cook.begin(guides, first, next, numbers(0, step: step))
      tick = 0
      keep()
    }
    while tick! < goal {
      guard going(tick!) else { return false }
      let from = tick!, low = from - from % step, end = min(goal, low + step, from - from % Self.keep + Self.keep)
      let a = try moment(low, pose), b = try moment(low + step, pose)
      let (next, time) = try cook.move(guides, state!, a, b, (from + 1...end).map { numbers($0, step: step) })
      (state, tick) = (next, end)
      worked += end - from
      gpuMilliseconds += time
      keep()
    }
    return true
  }
  /// The step to a tick, as part of the way between two moments. At tick 0 the one after it.
  private func numbers(_ tick: Int, step: Int) -> HairNumbers {
    let to = max(tick, 1), low = (to - 1) / step * step
    return HairKernel.numbers(guides, tick: to, from: Float(to - 1 - low) / Float(step), to: Float(to - low) / Float(step), scale: scale, gravity: gravity)
  }
  private func keep() {
    guard let tick, let state, tick % Self.keep == 0, !kept.contains(where: { $0.tick == tick }) else { return }
    // The first one stays, and the rest thin out from the oldest on.
    if kept.count >= most { kept.remove(at: 1) }
    kept.insert((tick, state), at: kept.firstIndex { $0.tick > tick } ?? kept.count)
  }
  private func moment(_ tick: Int, _ pose: (Int) throws -> HairPose) throws -> HairMoment {
    if let old = moments.first(where: { $0.tick == tick }) { return old.moment }
    let pose = try pose(tick), moment = moment(pose)
    if moments.count >= 3 { moments.removeFirst() }
    moments.append((tick, moment, pose))
    return moment
  }
  func moment(_ pose: HairPose) -> HairMoment {
    let holds = hair.leading!.holds, into = Self.scaled(pose.place, 1 / scale)
    precondition(pose.obstacles.count == guides.obstacles.count)
    let roots = filled(holds.count, HairTurn(matrix_identity_float4x4)) { [rest] range, out in
      for g in range {
        let h = holds[g]
        func at(_ i: UInt32) -> SIMD3<Float> { let p = into * SIMD4(pose.skin[Int(i)], 1); return [p.x, p.y, p.z] }
        out[g] = HairTurn(GroomCook.frame(at(h.a), at(h.b), at(h.c), h.u, h.v) * rest[g])
      }
    }
    let out = pose.obstacles.map { Self.scaled($0, 1 / scale) }
    return HairMoment(roots: roots, into: out.map { HairTurn($0.inverse) }, out: out.map { HairTurn($0) })
  }
  private static func scaled(_ m: simd_float4x4, _ s: Float) -> simd_float4x4 { simd_float4x4(diagonal: [s, s, s, 1]) * m }

  /// All hair as it is at the tick, in the space of what it grows on. `pose` is where that is then; `skin` has the points that `Groomed.watched` names, or none when no
  /// bone bends the skin: then the guides say enough. `band` is one of `Groomed.bands`, for that instead of the hair.
  public func strands(_ pose: HairPose, skin: [SIMD3<Float>] = [], of band: Groomed.Band? = nil) throws -> HairStrands {
    guard let state else { throw HairError("The hair has not begun to move.") }
    let into = Self.scaled(pose.place, 1 / scale)
    let there = skin.isEmpty ? [] : filled(skin.count, SIMD3<Float>.zero) { range, out in for i in range { let p = into * SIMD4(skin[i], 1); out[i] = [p.x, p.y, p.z] } }
    return try cook.carry(band?.hair ?? hair, guides, state, moment(pose), there, HairTurn(simd_float4x4(diagonal: SIMD4(stretch, 1))), HairTurn(into.inverse))
  }

  /// The points of all guides in the scene, root first, and how fast they go. For tests, and for who looks at how it does.
  public func points() throws -> (places: [SIMD3<Float>], speeds: [SIMD3<Float>]) {
    guard let state else { return ([], []) }
    return state.read(2 * guides.beads.count) { all in
      (HairKernel.places(all, guides.points).map { scale * HairKernel.at($0) }, (0..<guides.beads.count).map { scale * HairKernel.at(all[2 * $0 + 1]) })
    }
  }

  /// How the hair does at the tick, against its style. `strands` are what `strands(_:skin:)` gave for `pose`. It looks at some thousand hairs, on the processor.
  public func measure(_ strands: HairStrands, _ pose: HairPose) throws -> HairMeasure {
    let moment = moment(pose), into = HairTurn(Self.scaled(pose.place, 1 / scale)), style = hair.strands, step = max(1, strands.count / HairMeasure.most)
    let chosen = Array(stride(from: 0, to: strands.count, by: step)), size: Float = 0.01 / scale
    func places(_ all: HairStrands, _ h: Int) -> [SIMD3<Float>] { all.hair(h).map { into.place(HairKernel.at($0)) } }
    func length(_ p: [SIMD3<Float>]) -> Float { zip(p, p.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } }
    var result = HairMeasure(), changes = [Float](), now = Set<SIMD3<Int32>>(), before = now, inside = 0
    // The style where the skin has gone as a whole, so that both fill the same boxes when nothing has moved.
    for h in chosen {
      let p = places(strands, h), q = places(style, h)
      changes.append(length(p) / max(length(q), 1e-6) - 1)
      for x in p { now.insert(SIMD3<Int32>((x / size).rounded(.down))) }
      for x in q { before.insert(SIMD3<Int32>((x / size).rounded(.down))) }
      var deep: Float = 0
      // A root is in the skin, and what is next to it may be.
      for x in p.dropFirst(max(2, p.count / 16)) {
        for j in 0..<guides.obstacles.count where j == 0 || j >= guides.bones {
          let near = j < guides.bones ? HairKernel.skin(guides, x, moment.into, moment.out, 1) : HairKernel.beside(guides, j, x, moment.into[j], moment.out[j], 1)
          if let near { deep = max(deep, -near.distance * scale) }
        }
      }
      if deep > 0.001 { inside += 1 }
      result.deepest = max(result.deepest, deep)
    }
    changes.sort { abs($0) < abs($1) }
    let speeds = try points().speeds.map { simd_length($0) }
    result.hairs = chosen.count
    result.inside = inside
    result.stretch = changes.isEmpty ? .zero : [abs(changes[changes.count / 2]), abs(changes[changes.count * 99 / 100])]
    result.volume = before.isEmpty ? 1 : Float(now.count) / Float(before.count)
    result.speed = speeds.isEmpty ? .zero : [speeds.reduce(0, +) / Float(speeds.count), speeds.max()!]
    return result
  }
}

/// How moving hair does against its style.
public struct HairMeasure: Sendable {
  static let most = 4000
  /// How many hairs were looked at, how many of them go more than a millimetre into what stops them, and how deep the deepest does, in metres.
  public var hairs = 0, inside = 0, deepest: Float = 0
  /// By which part of its length a hair is longer or shorter: that of half of them at most, and that of 99 in a hundred.
  public var stretch = SIMD2<Float>.zero
  /// How much room the hair fills, in boxes of a centimetre: 1 is as much as its style.
  public var volume: Float = 1
  /// Metres a second: the mean of its guides, and the fastest place.
  public var speed = SIMD2<Float>.zero
}
