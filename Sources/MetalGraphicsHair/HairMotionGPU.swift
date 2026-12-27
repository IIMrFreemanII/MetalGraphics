import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import ProfilerRuntime
import simd

/// What the GPU needs to know of guides for as long as they move.
struct HairMotionBuffers: @unchecked Sendable { let beads, fields: any MTLBuffer, places: [HairField] }

/// Where an obstacle's numbers are. As the shaders take it.
struct HairField {
  /// The size of a cell in w.
  var origin: SIMD4<Float>
  /// The first of its numbers in w.
  var count: SIMD4<Int32>
  /// Those of its share of the skin; the last of `shareCount` is -1 when it is all of it.
  var shareOrigin: SIMD4<Float> = .zero, shareCount = SIMD4<Int32>(0, 0, 0, -1)
}

// HairSolver.metal, called.
extension GroomGPU {
  private struct Obstacle { var intoA, intoB, outA, outB: HairTurn, field: HairField }
  private struct Carry {
    var hairs: UInt32, points: UInt32, each: UInt32, obstacles: UInt32, bones: UInt32, isHeld: UInt32, first: UInt32, spare: UInt32 = 0
    var into, out: HairTurn
  }

  private func buffers(_ guides: HairGuides) throws -> HairMotionBuffers {
    let all = guides.buffers.value { [device] in
      var numbers = [Float](), places = [HairField](), known = [ObjectIdentifier: Int32]()
      func count(_ c: SIMD3<Int>, _ first: Int32) -> SIMD4<Int32> { SIMD4(Int32(c.x), Int32(c.y), Int32(c.z), first) }
      for one in guides.obstacles {
        // The bones of a skin share one body.
        let first = known[ObjectIdentifier(one.body)] ?? Int32(numbers.count)
        if known.updateValue(first, forKey: ObjectIdentifier(one.body)) == nil { numbers += one.body.distances }
        var place = HairField(origin: SIMD4(one.body.origin, one.body.cell), count: count(one.body.count, first))
        if let share = one.share {
          (place.shareOrigin, place.shareCount) = (SIMD4(share.origin, share.cell), count(share.count, Int32(numbers.count)))
          numbers += share.values
        }
        places.append(place)
      }
      if numbers.isEmpty { numbers = [0, 0, 0, 0] }
      let beads = guides.beads.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
      let fields = numbers.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
      guard let beads, let fields else { return nil }
      return HairMotionBuffers(beads: beads, fields: fields, places: places)
    }
    guard let all else { throw HairError("There is no memory for the hair.") }
    return all
  }
  private func obstacles(_ name: String, _ places: [HairField], _ a: HairMoment, _ b: HairMoment) throws -> any MTLBuffer {
    try places.isEmpty ? room("nothing", 256) : write(name, places.indices.map { Obstacle(intoA: a.into[$0], intoB: b.into[$0], outA: a.out[$0], outB: b.out[$0], field: places[$0]) })
  }

  func begin(_ guides: HairGuides, _ a: HairMoment, _ b: HairMoment, _ numbers: HairNumbers) throws -> HairState {
    let state = HairKernel.begun(guides, a, b, numbers), length = state.count * 16, buffer = try taken(length)
    state.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: length) }
    return kept(buffer)
  }

  func move(_ guides: HairGuides, _ state: HairState, _ a: HairMoment, _ b: HairMoment, _ ticks: [HairNumbers]) throws -> (HairState, Double) {
    try Profiler.zone("hair: move") {
      let all = try buffers(guides), points = guides.beads.count, length = 2 * points * 16, cells = HairGuides.grid * HairGuides.grid * HairGuides.grid
      let final = try taken(length), grid = try room("hair grid", cells * 16, .storageModePrivate)
      let rooms = try ticks.count > 1 ? [room("hair one", length, .storageModePrivate), room("hair two", length, .storageModePrivate)] : []
      let rootsA = try write("hair roots before", a.roots), rootsB = try write("hair roots", b.roots), beside = try obstacles("hair obstacles", all.places, a, b)
      let gap = try write("hair gap", [SIMD4<Float>(repeating: guides.settings.gap)])
      var uses = [all.beads, all.fields, final, grid, rootsA, rootsB, beside, gap, state.buffer!] + rooms
      let clear = try table()
      clear.setAddress(grid.gpuAddress, index: 0)
      var steps = [(gather: any MTL4ArgumentTable, move: any MTL4ArgumentTable)](), from = state.buffer!
      for (i, tick) in ticks.enumerated() {
        let numbers = try write("hair numbers \(i)", [tick]), to = i == ticks.count - 1 ? final : rooms[i % 2]
        uses.append(numbers)
        let gather = try table(), move = try table()
        for (k, buffer) in [numbers, from, all.beads, grid].enumerated() { gather.setAddress(buffer.gpuAddress, index: k) }
        for (k, buffer) in [numbers, from, to, all.beads, grid, rootsA, rootsB, beside, all.fields, gap].enumerated() { move.setAddress(buffer.gpuAddress, index: k) }
        steps.append((gather, move))
        from = to
      }
      let time = try run(uses) { encoder in
        for step in steps {
          self.pass("hairClear", clear, cells * 4, encoder)
          self.pass("hairGather", step.gather, points, encoder)
          self.pass("hairMove", step.move, guides.count, encoder)
        }
      }
      return (kept(final), time)
    }
  }

  func carry(_ hair: Groomed, _ guides: HairGuides, _ state: HairState, _ now: HairMoment, _ skin: [SIMD3<Float>], _ into: HairTurn, _ out: HairTurn) throws -> HairStrands {
    try Profiler.zone("hair: carry") {
      let all = try buffers(guides), kept = try seats(hair), count = hair.hairs, n = hair.strands.points, length = count * (n + 2) * 16, grain = 64
      let final = try taken(length), rest = try hair.strands.buffer(on: device)
      let numbers = try write("hair carry", [Carry(hairs: UInt32(count), points: UInt32(n), each: UInt32(guides.points), obstacles: UInt32(guides.obstacles.count), bones: UInt32(guides.bones),
                                                   isHeld: skin.isEmpty ? 0 : 1, first: UInt32(hair.follow.first), into: into, out: out)])
      let turns = try room("hair turns", guides.beads.count * 48, .storageModePrivate), roots = try write("hair roots", now.roots), beside = try obstacles("hair obstacles", all.places, now, now)
      let places = try skin.isEmpty ? room("nothing", 256) : write(skin: skin), parts = (count + grain - 1) / grain, box = try room("hair box", parts * 32)
      let turn = try table(), carry = try table(), bounds = try table()
      for (k, buffer) in [numbers, state.buffer!, turns, all.beads, roots].enumerated() { turn.setAddress(buffer.gpuAddress, index: k) }
      for (k, buffer) in [numbers, rest, final, kept.seats, turns, kept.holds, places, all.beads, beside, all.fields, roots].enumerated() { carry.setAddress(buffer.gpuAddress, index: k) }
      for (k, buffer) in [numbers, final, box].enumerated() { bounds.setAddress(buffer.gpuAddress, index: k) }
      var seen = Set<ObjectIdentifier>()
      let uses = [numbers, state.buffer!, turns, all.beads, roots, rest, final, kept.seats, kept.holds, places, beside, all.fields, box]
      _ = try run(uses.filter { seen.insert(ObjectIdentifier($0)).inserted }) { encoder in
        self.pass("hairTurns", turn, guides.count, encoder)
        self.pass("hairCarry", carry, count, encoder)
        self.pass("hairBounds", bounds, parts, encoder)
      }
      let corners = box.contents().assumingMemoryBound(to: SIMD4<Float>.self)
      var low = SIMD4<Float>(repeating: .infinity), high = -low
      for i in 0..<parts { (low, high) = (simd_min(low, corners[2 * i]), simd_max(high, corners[2 * i + 1])) }
      return try strands(final, count, n, low, high, isSound: low.w == 1)
    }
  }
}
