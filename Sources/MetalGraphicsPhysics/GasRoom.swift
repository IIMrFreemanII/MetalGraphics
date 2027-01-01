import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif

/// What the gas in closed cloths needs on the GPU, and its part of a fine step (Shaders/Gas.metal).
final class GasRoom {
  private(set) var told: [GasInput.Gas]
  /// How much room each had when its valve was shut, in m³: 0 as long as that is open.
  private(set) var shut: [Float]
  private let gases, parts, rooms: any MTLBuffer, count: Int
  var all: [any MTLBuffer] { [gases, parts, rooms] }
  /// How large each is and how fast it grows is there three times: while one is read, another one is written and the last begins at 0.
  private static let turns = 3, row = 8
  private var turn = 0

  init(_ input: GasInput, on device: any MTLDevice, own: (Int) throws -> any MTLBuffer) throws {
    (told, shut, count) = (input.gases, Array(repeating: 0, count: input.gases.count), input.parts.count)
    (gases, parts) = try (ClothRoom.fixed(input.gases, device), ClothRoom.fixed(input.parts, device))
    rooms = try own(Self.turns * Self.row * input.gases.count)
  }
  /// The valve of one of them is shut, when it has so much room, while nothing is on its way.
  func shut(_ k: Int, _ gas: GasInput.Gas, room: Float) {
    (told[k], shut[k]) = (gas, room)
    gases.contents().storeBytes(of: gas, toByteOffset: k * MemoryLayout<GasInput.Gas>.stride, as: GasInput.Gas.self)
  }

  struct Pass {
    private let run: GPUPass, room: GasRoom
    private(set) var dispatches = 0
    /// Whether it is known how large they are where their points are now.
    private(set) var isMeasured = false
    /// `run` has a list of buffers of its own for them.
    init(_ run: GPUPass, _ room: GasRoom, _ cloth: ClothRoom, sheets: Int) {
      (self.run, self.room) = (run, room)
      run.buffer("sheets", 0, offset: sheets)
      for (i, b) in [(3, cloth.begun), (4, cloth.threads), (5, cloth.laid), (6, room.gases), (7, room.parts), (10, cloth.mail)] { run.table.setAddress(b.gpuAddress, index: i) }
    }
    private func at(_ turn: Int) -> UInt64 { room.rooms.gpuAddress + UInt64(turn % GasRoom.turns * GasRoom.row * room.told.count) }
    private mutating func row(_ name: String, _ count: Int) { run.row(name, count); dispatches += 1 }
    /// Before all else in a tick.
    mutating func start() {
      room.turn = GasRoom.turns - 1
      run.table.setAddress(at(0), index: 8)
      row("bodyGasStart", GasRoom.turns * GasRoom.row / 4 * room.told.count)
    }
    /// How large they are where the points are in `now`.
    mutating func measure(now: any MTLBuffer) {
      room.turn = (room.turn + 1) % GasRoom.turns
      run.table.setAddress(now.gpuAddress, index: 2)
      run.table.setAddress(at(room.turn), index: 8)
      run.table.setAddress(at(room.turn + 1), index: 9)
      row("bodyGasMeasure", 32 * room.count)
      isMeasured = true
    }
    /// What they push the same points with, beside what the threads do. These go on after that.
    mutating func push() {
      row("bodyGasPush", 32 * room.count)
      isMeasured = false
    }
  }
}
