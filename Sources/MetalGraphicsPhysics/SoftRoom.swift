import Foundation
import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// What soft bodies need on the GPU besides what their surfaces need as cloths, and their part of a tick (Shaders/Soft.metal).
final class SoftRoom {
  let input: SoftInput
  private let flesh, cells, rows, carries, pins, held: any MTLBuffer
  let skin: any MTLBuffer
  private let nodes, there, laid, kept, mail, arms, takes: any MTLBuffer
  /// Which way each point of the surfaces looks, and what each point of all cloths clings with.
  let outs, clung: any MTLBuffer
  var all: [any MTLBuffer] { [flesh, cells, rows, carries, skin, pins, held, nodes, there, laid, kept, mail, arms, takes, outs, clung] }

  /// `steps` is how long a fine step is, for each time that the small ones may be cut in four.
  init(_ input: SoftInput, steps: [Float], on device: any MTLDevice, own: (Int) throws -> any MTLBuffer) throws {
    self.input = input
    let n = input.nodes.count, c = input.cells.count
    (flesh, cells, rows) = try (ClothRoom.fixed(steps.flatMap(input.flesh(step:)), device), ClothRoom.fixed(input.cells, device), ClothRoom.fixed(input.nodes, device))
    (carries, skin, pins, held) = try (ClothRoom.fixed(input.carries, device), ClothRoom.fixed(input.skin, device), ClothRoom.fixed(input.pins, device), ClothRoom.fixed(input.held, device))
    (nodes, there, arms, takes) = try (own(24 * n), own(32 * n), own(16 * n), own(16 * input.skin.count))
    (laid, kept, mail) = try (own(84 * c), own(Self.memory * c), own(96 * c))
    (outs, clung) = try (own(16 * input.skin.count), own(80 * (input.first + input.skin.count)))
  }

  /// What a box remembers, and with what a point clings to others, in bytes.
  static let memory = 24, clings = 32
  /// How it begins, as a slice has it: where the nodes are, and what the boxes were like for a while.
  static func start(_ input: SoftInput) -> Data {
    input.state.withUnsafeBytes { Data($0) } + (0..<input.cells.count).flatMap { _ in [1, 1, 1, 0, 0, 0] as [Float] }.withUnsafeBytes { Data($0) }
  }

  /// Its kernels in a part of a tick: `ClothRoom.Pass` puts them between its own. Those of the nodes and boxes have one list of buffers, those of the surface another, so in a fine step hardly anything is set anew.
  struct Pass {
    private let inner, outer: GPUPass, room: SoftRoom
    /// Where in `flesh` the rows begin for so long fine steps.
    private let fleshFrom: Int
    private(set) var dispatches = 0
    init(_ run: GPUPass, _ room: SoftRoom, sheets: Int, level: Int) {
      (inner, outer, self.room) = (run.beside(1), run.beside(2), room)
      fleshFrom = level * room.input.bodies.count * MemoryLayout<SoftInput.Flesh>.stride
      for pass in [inner, outer] { pass.buffer("sheets", 0, offset: sheets) }
      set([2: room.nodes, 3: room.there, 6: room.kept, 7: room.rows, 8: room.mail, 9: room.arms, 10: room.takes, 11: room.carries, 13: room.held])
      on([4: room.skin, 5: room.nodes, 9: room.arms, 12: room.takes])
    }
    private func set(_ list: KeyValuePairs<Int, any MTLBuffer>) { for (i, b) in list { inner.table.setAddress(b.gpuAddress, index: i) } }
    private func set(_ index: Int, _ buffer: any MTLBuffer, _ from: Int) { inner.table.setAddress(buffer.gpuAddress + UInt64(from), index: index) }
    private func on(_ list: KeyValuePairs<Int, any MTLBuffer>) { for (i, b) in list { outer.table.setAddress(b.gpuAddress, index: i) } }
    private mutating func row(_ name: String, _ count: Int) {
      guard count > 0 else { return }
      inner.row(name, count)
      dispatches += 1
    }
    private mutating func over(_ name: String) { outer.row(name, room.input.skin.count); dispatches += 1 }

    /// Takes it out of a slice. `at` is where its nodes lie there, `kept` what its boxes remember.
    mutating func begin(from: any MTLBuffer, at: Int, kept: Int) {
      set(4, from, at)
      row("bodySoftStart", room.input.nodes.count)
      set(4, from, kept)
      row("bodySoftRecall", room.input.cells.count)
    }
    /// Asks for the bodies that hold its nodes.
    mutating func claim(_ b: ClothRoom.Bodies, claimed: any MTLBuffer, tally: any MTLBuffer) {
      set([1: room.pins, 3: b.state, 5: b.dims, 10: claimed, 11: tally])
      row("bodySoftClaim", room.input.pins.count)
    }
    /// Where each node is as a part of a small step begins.
    mutating func place(_ b: ClothRoom.Bodies, lent: any MTLBuffer) {
      set([1: room.pins, 3: room.there, 5: b.state, 6: b.dims, 14: lent])
      row("bodySoftBegin", room.input.nodes.count)
    }
    /// Then where the points of its surface are.
    mutating func cover(now: any MTLBuffer, begun: any MTLBuffer, heavy: any MTLBuffer, grains: any MTLBuffer, marks: any MTLBuffer) {
      on([1: room.there, 2: now, 3: begun, 6: heavy, 7: grains, 10: marks])
      over("bodySoftSkin")
    }
    /// And how each box is. What the fine steps have to know besides is told here too.
    mutating func lay(mail: any MTLBuffer, had: any MTLBuffer, tally: any MTLBuffer, touches: any MTLBuffer, lent: any MTLBuffer, pushes: any MTLBuffer) {
      set(1, room.flesh, fleshFrom)
      set([4: room.cells, 5: room.laid, 6: room.kept, 10: room.takes, 11: room.carries, 15: pushes])
      on([6: mail, 8: had, 11: tally, 13: touches, 14: lent, 15: pushes])
      row("bodySoftLay", room.input.cells.count)
    }
    /// The first part of a fine step: what the boxes do to their nodes, while the surface goes along with these.
    mutating func pull(now: any MTLBuffer) {
      row("bodySoftCell", room.input.cells.count)
      follow(now: now)
    }
    mutating func follow(now: any MTLBuffer) {
      on([2: now])
      over("bodySoftFollow")
    }
    /// The three others.
    mutating func free() { row("bodySoftFree", room.input.nodes.count) }
    mutating func hold() { over("bodySoftHold") }
    mutating func go() { row("bodySoftNode", room.input.nodes.count) }
    /// Nodes that something loose holds go where that went.
    mutating func pin() { row("bodySoftPin", room.input.held.count) }
    /// Puts it into the next slice.
    mutating func end(_ ctl: any MTLBuffer, to: any MTLBuffer, at: Int, kept: Int) {
      set([4: ctl])
      set(5, to, at)
      row("bodySoftEnd", room.input.nodes.count)
      set(5, to, kept)
      row("bodySoftKeep", room.input.cells.count)
    }
  }
}
