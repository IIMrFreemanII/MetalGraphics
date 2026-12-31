import Foundation
import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// What cloth needs on the GPU, and its part of a tick (Shaders/Cloth.metal, Shaders/ClothThings.metal, Shaders/ClothSharp.metal).
final class ClothRoom {
  /// What a tick of cloth is told, as the shaders have it. There is one for each look at what the bodies touch.
  struct Sheets { var count, room, things: U4, step, unit, pull: R4 }
  /// How many pairs of patches, of what lies near each other, of what touches there is room for, and for how many things near a patch.
  struct Room: Equatable {
    var sides, nears, meets, things: Int
    fileprivate func most(_ o: Room) -> Room { Room(sides: max(sides, o.sides), nears: max(nears, o.nears), meets: max(meets, o.meets), things: max(things, o.things)) }
  }
  /// Where the kernels find the bodies in a part of a tick.
  struct Bodies { let state, dims, tags, geometry, bounds, base, given, ctl, light: any MTLBuffer, lightFrom: Int, world: Int }

  /// How often a tick is given at most, each time in steps four times finer than before.
  static let levels = 3
  let input: ClothInput
  private(set) var room: Room
  private let device: any MTLDevice, bodies: Int

  private let threads, tris, edges, patches, corners, grains, bends, creases, creased, pins, made, fabrics: any MTLBuffer
  private let begun, had, bent, marks, touches, mail, laid, boxes, sweeps, spans, claimed, counts, found, lent, pushes, tally, sizes, between, heavy: any MTLBuffer
  /// How far each point went, and how fast it is: the one is read while the other is written.
  private let went: [any MTLBuffer]
  private var turn = 0
  private var sides, nears, meets, things: any MTLBuffer
  /// What stays as it is, and what a scene with more in it than there was room for makes anew.
  let still: [any MTLBuffer]
  var grown: [any MTLBuffer] { [sides, nears, meets, things] }

  /// Where the kernels' sizes that are counted begin in `sizes`, four numbers each.
  private static let ofSides = 0, ofNears = 1, ofMeets = 2, ofThreads = 3, ofThings = 4, ofLent = 5

  /// Where in a slice, from its first point on, begins how its threads were for a while, in how many places it goes through itself, and what its points lie on; and how many bytes it is in all.
  static func bytes(_ input: ClothInput) -> (likes: Int, tangles: Int, lies: Int, all: Int) {
    let likes = MemoryLayout<ClothInput.Point>.stride * input.points, tangles = likes + (8 * input.threads.count + 15) / 16 * 16
    return (likes, tangles, tangles + 16, tangles + 16 + (4 * input.points + 15) / 16 * 16)
  }
  /// How it begins, as a slice has it behind the bodies.
  static func start(_ input: ClothInput) -> Data {
    var data = input.state.withUnsafeBytes { Data($0) }
    data.append(Data(count: bytes(input).all - data.count))
    return data
  }

  init(_ input: ClothInput, bodies n: Int, on device: any MTLDevice, own: (Int) throws -> any MTLBuffer) throws {
    (self.input, self.device, bodies) = (input, device, n)
    var all = [any MTLBuffer]()
    func fixed<T>(_ values: [T]) throws -> any MTLBuffer {
      let bytes = values.count * MemoryLayout<T>.stride
      guard let b = device.makeBuffer(length: max(16, bytes), options: .storageModeShared) else { throw ComputeError.allocation }
      values.withUnsafeBytes { if let from = $0.baseAddress { b.contents().copyMemory(from: from, byteCount: bytes) } }
      all.append(b)
      return b
    }
    func made(_ bytes: Int) throws -> any MTLBuffer {
      let b = try own(bytes)
      all.append(b)
      return b
    }
    let points = input.points, triangles = input.threads.count, patched = input.patches.count, cloths = input.cloths.count
    (threads, tris, edges, patches, corners) = try (fixed(input.threads), fixed(input.tris), fixed(input.edges), fixed(input.patches), fixed(input.corners))
    (grains, bends, pins, self.made) = try (fixed(input.grains), fixed(input.bends), fixed(input.pins), fixed(input.made))
    (creases, creased, between) = try (fixed(input.creases), fixed(input.creased), made(16 * input.creases.count))
    fabrics = try fixed((0..<Self.levels).flatMap { input.fabrics(parts: 1 << (2 * $0)) })
    (begun, had, bent, marks, touches) = try (made(32 * points), made(20 * points), made(48 * points), made(8 * points), made(128 * points))
    (mail, laid, boxes, sweeps, spans) = try (made(36 * triangles), made(40 * triangles), made(80 * patched), made(32 * patched), made(96 * cloths))
    heavy = try made(MemoryLayout<ClothInput.Grain>.stride * input.grains.count)
    (claimed, counts, found, lent, pushes, tally, sizes) = try (made(4 * n), made(4 * patched), made(4 * n), made(144 * n), made(32 * n), made(4 * (16 + n)), made(16 * 6))
    went = try (0..<2).map { _ in try made(24 * points) }
    still = all
    room = Room(sides: 16 * patched + 64, nears: 16 * points + 1024, meets: 4 * points + 1024, things: min(max(1, n), 8))
    (sides, nears, meets, things) = try Self.rooms(room, patched, own)
  }
  private static func rooms(_ r: Room, _ patches: Int, _ own: (Int) throws -> any MTLBuffer) throws -> (any MTLBuffer, any MTLBuffer, any MTLBuffer, any MTLBuffer) {
    try (own(8 * r.sides), own(8 * r.nears), own(64 * r.meets), own(4 * (r.things + 1) * patches))
  }
  /// Makes room for more, while nothing is on its way. Nothing of it is left from one tick to the next.
  func grow(_ more: Room, own: (Int) throws -> any MTLBuffer) throws {
    let new = room.most(more)
    (sides, nears, meets, things) = try Self.rooms(new, input.patches.count, own)
    room = new
  }

  /// What the kernels are told in a tick that begins `seconds` after the timeline does, for a look that is `look` seconds long, its small steps cut in four `level` times.
  func sheets(gravity: R3, seconds: Float, look: Float, level: Int) -> Sheets {
    let parts = 1 << (2 * level), H = input.step / Float(parts), h = H / Float(input.fine), layer = input.cloths.reduce(0) { max($0, max($1.settings.thickness, ClothSettings.least)) }
    let whole: Float = 1 / 2_147_483_648, point = (100 + 2 * layer / h) * whole, thing = 400 * whole
    return Sheets(count: U4(UInt32(input.points), UInt32(input.threads.count), UInt32(input.patches.count), UInt32(input.cloths.count)),
                  room: U4(UInt32(room.sides), UInt32(room.nears), UInt32(room.meets), UInt32(room.things)), things: U4(UInt32(bodies), UInt32(input.pins.count), 0, UInt32(level)),
                  step: R4(h, H, h * Float((input.fine + input.groups - 1) / input.groups), look), unit: R4(point, thing, 1 / point, 1 / thing), pull: R4(gravity, seconds))
  }

  // MARK: A tick

  /// Puts its kernels into a part of a tick. `sheets` is where in the frame what they are told lies.
  struct Pass {
    let run: GPUPass, room: ClothRoom, sheets: Int, level: Int
    private(set) var dispatches = 0
    init(_ run: GPUPass, _ room: ClothRoom, sheets: Int, level: Int) { (self.run, self.room, self.sheets, self.level) = (run, room, sheets, level) }

    private func set(_ list: KeyValuePairs<Int, any MTLBuffer>) { for (i, b) in list { run.table.setAddress(b.gpuAddress, index: i) } }
    private func set(_ index: Int, _ buffer: any MTLBuffer, _ from: Int) { run.table.setAddress(buffer.gpuAddress + UInt64(from), index: index) }
    private mutating func row(_ name: String, _ count: Int) { run.row(name, count); dispatches += 1 }
    private mutating func sized(_ name: String, _ place: Int, _ width: Int) { run.indirect(name, room.sizes.gpuAddress + UInt64(16 * place), width: width); dispatches += 1 }
    private func told() {
      run.buffer("sheets", 0, offset: sheets)
      set(1, room.fabrics, level * room.input.cloths.count * MemoryLayout<ClothInput.Fabric>.stride)
    }
    private var points: Int { room.input.points }
    private var triangles: Int { room.input.threads.count }
    private var patches: Int { room.input.patches.count }

    /// Takes it out of a slice, where it lies behind the bodies.
    mutating func begin(from: any MTLBuffer, to: any MTLBuffer, at: Int) {
      let r = room, bytes = ClothRoom.bytes(r.input)
      told()
      r.turn = 0
      set([2: r.went[0], 3: r.begun, 8: r.had, 10: r.marks, 11: r.tally])
      set(4, from, at)
      row("bodyClothStart", max(points, 16))
      run.barrier()
      set([4: r.threads, 5: r.laid])
      set(6, from, at + bytes.likes)
      set(8, to, at + bytes.likes)
      row("bodyClothLike", triangles)
      run.barrier()
    }

    /// Looks up which bodies are near.
    mutating func seek(_ b: Bodies) {
      let r = room, n = r.bodies
      told()
      set([2: r.spans, 10: r.claimed, 11: r.tally, 12: r.counts])
      row("bodyClothClear", max(n, patches, 24 * r.input.cloths.count))
      run.barrier()
      guard n > 0 else { return }
      set([1: r.went[r.turn], 3: r.begun, 6: r.corners, 7: r.grains, 9: r.sweeps])
      row("bodyClothExtent", patches)
      run.barrier()
      set([1: r.spans, 3: b.state, 5: b.dims, 6: b.tags, 7: b.bounds])
      row("bodyClothFast", n)
      run.barrier()
      set([8: r.found])
      row("bodyClothSift", n)
      run.barrier()
      set([3: r.sizes, 4: b.ctl])
      row("bodyClothRoomOfThings", 1)
      run.barrier()
      told()
      set([3: b.state, 13: r.things])
      sized("bodyClothThings", ClothRoom.ofThings, 256)
      if !r.input.pins.isEmpty {
        set([1: r.pins])
        row("bodyClothHold", r.input.pins.count)
      }
      run.barrier()
      set([3: r.sizes])
      row("bodyClothSort", max(1, patches))
      run.barrier()
    }

    /// For what is lent: as many threads as there may be of a few, and as many as there are of many.
    private mutating func lent(_ name: String) {
      if room.bodies <= 256 { row(name, room.bodies) } else { sized(name, ClothRoom.ofLent, 64) }
    }

    /// Goes through a small step of the bodies. `chance` tells for each of its parts when it is first looked at how the cloth bends: at even times a swing could keep step with that.
    mutating func go(_ b: Bodies, chance: (Int) -> Float) {
      let r = room, hasThings = r.bodies > 0
      told()
      if hasThings {
        run.buffer("worlds", 1, offset: b.world)
        set([2: b.state, 3: b.dims, 4: b.ctl, 5: b.base, 6: b.given, 11: r.tally, 14: r.lent, 15: r.pushes])
        set(7, b.light, b.lightFrom)
        lent("bodyClothLend")
        run.barrier()
      }
      for part in 0..<1 << (2 * level) {
        set([11: r.tally, 14: r.lent, 15: r.pushes])
        if part > 0, hasThings {
          lent("bodyClothGo")
          run.barrier()
        }
        look(b)
        steps(b.ctl, late: chance(part))
      }
      if hasThings {
        run.buffer("worlds", 1, offset: b.world)
        set([2: b.state, 4: b.ctl, 5: b.base])
        lent("bodyClothReturn")
        run.barrier()
      }
    }

    /// Where each point is as a part of a small step begins, what it may touch, and what may come near what.
    private mutating func look(_ b: Bodies) {
      let r = room
      set([1: r.pins, 2: r.went[r.turn], 3: r.begun, 5: b.state, 6: b.dims, 7: r.grains, 13: r.touches])
      set([9: r.heavy, 10: r.marks])
      row("bodyClothBegin", points + r.input.pins.count)
      run.barrier()
      told()
      set([4: r.threads, 5: r.laid, 9: r.bent, 12: r.bends])
      row("bodyClothLay", triangles)
      row("bodyClothBent", points)
      if !r.input.creases.isEmpty {
        run.barrier()
        crease()
      }
      set([4: b.state, 5: b.dims, 6: b.tags, 8: b.geometry, 12: r.things])
      if r.input.meetsSharp {
        set([2: r.patches, 7: r.edges, 9: r.meets, 13: r.tris])
        row("bodyClothSharp", 32 * patches)
        run.barrier()
        set([7: r.grains, 13: r.touches])
      }
      row("bodyClothTouch", points)
      run.barrier()
      set([4: r.patches, 5: r.laid, 6: r.corners, 9: r.boxes, 11: r.tally])
      row("bodyClothBoxes", patches)
      run.barrier()
      set([6: r.sides])
      row("bodyClothPairs", patches * ((patches + 31) / 32))
      run.barrier()
      set([3: r.sizes, 4: b.ctl])
      row("bodyClothRoomOfSides", 1)
      run.barrier()
      run.encoder.setThreadgroupMemoryLength(2048, index: 0)
      set([3: r.begun, 4: r.patches, 5: r.edges, 12: r.nears, 13: r.tris])
      sized("bodyClothNear", ClothRoom.ofSides, 32)
      run.barrier()
      set([3: r.sizes, 4: b.ctl])
      row("bodyClothRoomOfPairs", 1)
      run.barrier()
    }

    /// What was not made flat goes back to how it was made.
    private mutating func crease() {
      let r = room
      set([3: r.begun, 4: r.creases, 5: r.creased, 6: r.between])
      row("bodyClothCrease", r.input.creases.count)
      run.barrier()
      row("bodyClothCreased", points)
      set([5: r.laid])
    }

    /// The fine steps, by the forces alone. What is lent goes on beside the threads of the next one, unless these have to know where it is, or points where it went.
    private mutating func steps(_ ctl: any MTLBuffer, late: Float) {
      let r = room, i = r.input, every = Float(i.fine) / Float(i.looks), hasThings = r.bodies > 0, waits = i.hangsOnLoose || i.meetsSharp
      var k = 0, seen = 0
      for g in 0..<i.groups {
        set([2: r.went[r.turn], 3: r.begun, 4: r.tris, 5: r.edges, 6: r.nears, 7: r.heavy, 8: r.had, 9: r.made, 10: r.marks, 12: r.meets, 13: r.touches])
        sized("bodyClothList", ClothRoom.ofNears, 128)
        run.barrier()
        set([3: r.sizes, 4: ctl])
        row("bodyClothRoomOfMeets", 1)
        run.barrier()
        sized("bodyClothShare", ClothRoom.ofMeets, 128)
        run.barrier()
        set([4: r.threads, 5: r.laid, 6: r.mail, 9: r.bent])
        for _ in k..<(g + 1) * i.fine / i.groups {
          set([2: r.went[r.turn], 3: r.went[1 - r.turn]])
          let looks = seen < i.looks && k == Int((Float(seen) + late) * every)
          if looks {
            seen += 1
            set([12: r.bends])
            row("bodyClothBend", points)
            set([12: r.meets])
            if !i.creases.isEmpty {
              run.barrier()
              crease()
              set([3: r.went[1 - r.turn], 4: r.threads, 6: r.mail])
            }
          }
          sized("bodyClothThreads", ClothRoom.ofThreads, 256)
          if hasThings, !waits, k > 0 { lent("bodyClothBody") }
          run.barrier()
          row(looks ? "bodyClothStepBent" : "bodyClothStep", points)
          run.barrier()
          if waits {
            lent("bodyClothBody")
            run.barrier()
          }
          if i.hangsOnLoose {
            row("bodyClothPin", i.pins.count)
            run.barrier()
          }
          r.turn = 1 - r.turn
          k += 1
        }
      }
      if hasThings, !waits {
        lent("bodyClothBody")
        run.barrier()
      }
    }

    /// Puts it into the next slice, and looks whether it goes through itself there.
    mutating func end(_ ctl: any MTLBuffer, from: any MTLBuffer, to: any MTLBuffer, at: Int) {
      let r = room, bytes = ClothRoom.bytes(r.input)
      told()
      set([2: r.went[r.turn], 3: r.begun, 4: ctl, 7: r.grains, 10: r.marks, 13: r.touches, 14: r.lent])
      set(5, to, at)
      set(6, to, at + bytes.lies)
      row("bodyClothEnd", points)
      run.barrier()
      set(3, to, at)
      set([4: r.threads, 5: r.laid])
      row("bodyClothLay", triangles)
      run.barrier()
      set([4: r.patches, 6: r.corners, 7: r.grains, 9: r.boxes, 10: r.marks, 11: r.tally])
      row("bodyClothBoxes", patches)
      run.barrier()
      set([6: r.sides])
      row("bodyClothClose", patches * ((patches + 31) / 32))
      run.barrier()
      set([3: r.sizes, 4: ctl])
      row("bodyClothRoomOfSides", 1)
      run.barrier()
      run.encoder.setThreadgroupMemoryLength(2048, index: 0)
      set(3, to, at)
      set([4: r.patches, 5: r.edges, 13: r.tris])
      sized("bodyClothCross", ClothRoom.ofSides, 32)
      run.barrier()
      set([4: ctl])
      set(5, from, at + bytes.tangles)
      set(6, to, at + bytes.tangles)
      row("bodyClothJudge", 1)
      run.barrier()
    }
  }
}
