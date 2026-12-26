import Foundation
import Metal
import os
import simd

/// Shows smoke and flames a moment later than they were worked out: everything goes on along the speed that it has. A picture whose shutter stays open for a while is made
/// of such moments, and needs no further steps of the air.
///
/// Use it from one thread at a time.
public final class AirMover {
  private let device: any MTLDevice
  private let queue: any MTL4CommandQueue
  private let event: any MTLSharedEvent
  private let pipelines: AirPipelines
  private let frames: [AirFrame]
  private var made = 0
  private var value: UInt64 = 0
  private let pool = VolumePool()
  private let failure = OSAllocatedUnfairLock<String?>(initialState: nil)

  private struct Later { var cells, wind: SIMD4<Float> }
  private struct Then { var box, later: SIMD4<Float> }
  private struct Brick { var at: SIMD4<Int32>, to, fire: SIMD4<UInt32> }

  public init(on device: any MTLDevice) throws {
    guard device.supportsFamily(.metal4), let queue = device.makeMTL4CommandQueue(), let event = device.makeSharedEvent() else { throw EffectError("Effects need Metal 4.") }
    (self.device, self.queue, self.event) = (device, queue, event)
    pipelines = try AirPipelines.shared(device)
    frames = try (0..<3).map { _ in try AirFrame(device) }
  }
  deinit { if value > 0 { event.wait(untilSignaledValue: value, timeoutMS: 20_000) } }

  /// The picture `seconds` later, or earlier when that is below 0. It has to be one that knows how fast the air goes (`AirSolver.volume(moves:)`), and what comes back does
  /// not know it.
  public func moved(_ volume: AirVolume, by seconds: Float) throws -> AirVolume {
    guard let speeds = volume.speeds else { throw EffectError("That picture does not say how fast its air goes.") }
    if let ready = volume.ready, !ready.event.wait(untilSignaledValue: ready.value, timeoutMS: 20_000) { throw EffectError("The GPU does not answer.") }
    let frame = frames[made % frames.count]
    if frame.value > 0, !event.wait(untilSignaledValue: frame.value, timeoutMS: 20_000) { throw EffectError("The GPU does not answer.") }
    if let failure = failure.withLock({ $0 }) { throw EffectError(failure) }
    made += 1
    // Where its bricks are: they stay where they are, and only what is in them moves.
    let blocks = volume.cells / 32, burns = volume.fire != nil
    var pages = [UInt16](repeating: 0, count: blocks.x * blocks.y * blocks.z * (burns ? 2 : 1))
    let row = blocks.x * (burns ? 4 : 2)
    pages.withUnsafeMutableBytes {
      volume.pages.getBytes($0.baseAddress!, bytesPerRow: row, bytesPerImage: row * blocks.y, from: MTLRegionMake3D(0, 0, 0, blocks.x, blocks.y, blocks.z), mipmapLevel: 0, slice: 0)
    }
    func place(_ number: UInt16) -> SIMD4<UInt32> {
      number == 0 ? .zero : SIMD4(SIMD3<UInt32>(truncatingIfNeeded: AirVolume.Memory.place(Int(number) - 1)), UInt32(number))
    }
    let list = (0..<blocks.x * blocks.y * blocks.z).compactMap { i -> Brick? in
      let smoke = pages[burns ? 2 * i : i], fire = burns ? pages[2 * i + 1] : 0
      guard smoke > 0 || fire > 0 else { return nil }
      return Brick(at: SIMD4(32 &* SIMD3<Int32>(truncatingIfNeeded: SIMD3(i % blocks.x, i / blocks.x % blocks.y, i / (blocks.x * blocks.y))), 0), to: place(smoke), fire: place(fire))
    }
    let smokes = list.filter { $0.to.w > 0 }, fires = list.filter { $0.fire.w > 0 }
    let memory = try pool.take(volume.cells, room: max(1, volume.count), fires: burns ? max(1, volume.fires) : nil, embers: volume.embers != nil, device: device)

    frame.begin()
    var submitted = false
    defer { if !submitted { frame.command.endCommandBuffer() } }
    for t in memory.all { frame.residency.addAllocation(t) }
    for t in [volume.bricks, volume.pages, speeds] + [volume.fire].compactMap({ $0 }) { frame.residency.addAllocation(t) }
    if let embers = volume.embers { frame.residency.addAllocation(embers) }
    guard let encoder = frame.command.makeComputeCommandEncoder() else { throw EffectError("The GPU takes no more work.") }
    let run = AirPass(encoder, frame, pipelines), stride = MemoryLayout<Brick>.stride
    try frame.room("later", 1, of: Later.self, device)[0] = Later(cells: SIMD4(SIMD3<Float>(volume.cells), seconds / volume.cell), wind: SIMD4(volume.wind, 0))
    let bricks = try frame.room("bricks", max(1, 3 * list.count), of: Brick.self, device)
    for (i, b) in (smokes + fires + list).enumerated() { bricks[i] = b }
    run.textures(memory.bricks, memory.most, memory.pages)
    run("showNothing", volume.cells / 8)
    run.buffer("later", 0)
    if !smokes.isEmpty {
      run.buffer("bricks", 1)
      run.textures(volume.bricks, volume.pages, speeds, memory.bricks)
      run("moveSmoke", [34, 34, 34 * smokes.count])
    }
    if !fires.isEmpty, let from = volume.fire, let to = memory.fire {
      run.buffer("bricks", 1, offset: smokes.count * stride)
      run.textures(from, volume.pages, speeds, to)
      run("moveFire", [34, 34, 34 * fires.count])
    }
    if !list.isEmpty {
      run.barrier()
      run.buffer("bricks", 1, offset: (smokes.count + fires.count) * stride)
      run.textures(memory.bricks, memory.most, memory.pages, memory.fire ?? memory.bricks)
      run("showMost", [4, 4, 4 * list.count])
    }
    if let from = volume.embers, let to = memory.embers, let heads = memory.heads {
      try frame.room("then", 1, of: Then.self, device)[0] = Then(box: SIMD4(volume.origin, volume.cell), later: [seconds, 0, 0, 0])
      run.textures(heads)
      run.table.setAddress(to.gpuAddress, index: 1)
      run("noEmbers", volume.cells / 8)
      run.barrier()
      run.buffer("then", 0)
      run.table.setAddress(from.gpuAddress, index: 2)
      run.single("moveShown", threads: 256)
    }
    encoder.endEncoding()
    frame.residency.commit()
    frame.command.endCommandBuffer()
    submitted = true
    let options = MTL4CommitOptions()
    options.addFeedbackHandler { [failure, pipelines, frame, volume] feedback in
      withExtendedLifetime((pipelines, frame, volume)) {}
      if let error = feedback.error { failure.withLock { $0 = error.localizedDescription } }
    }
    queue.commit([frame.command], options: options)
    value += 1
    queue.signalEvent(event, value: value)
    frame.value = value
    return AirVolume(origin: volume.origin, cell: volume.cell, cells: volume.cells, memory, count: volume.count, fires: volume.fires, points: volume.points, source: volume, ready: (event, value)) { [pool] in pool.put($0) }
  }
}
