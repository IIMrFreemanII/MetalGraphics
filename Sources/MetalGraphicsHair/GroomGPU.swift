import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import ProfilerRuntime
import simd

extension GroomCook {
  public convenience init(on device: any MTLDevice) throws { self.init(try GroomGPU(device)) }
}

extension Groomed {
  /// The seats and the holds where the GPU reads them.
  struct Buffers: @unchecked Sendable { let seats, holds: any MTLBuffer }
}

/// Runs the steps of a groom on the GPU and waits for them. One at a time.
final class GroomGPU: GroomWorker {
  let device: any MTLDevice
  private let queue: any MTL4CommandQueue
  private let event: any MTLSharedEvent
  private let allocator: any MTL4CommandAllocator
  private let command: any MTL4CommandBuffer
  private let residency: any MTLResidencySet
  private let pipelines: [String: any MTLComputePipelineState]
  private var value: UInt64 = 0
  private var buffers = [String: any MTLBuffer]()
  private let spare = Spare()

  /// Memory of hair that nobody shows any more.
  private final class Spare: @unchecked Sendable {
    private let lock = NSLock()
    private var all = [any MTLBuffer]()
    /// At most three of one length, and of the last two lengths: hair, and the guides that move it.
    func give(_ buffer: any MTLBuffer) {
      lock.withLock {
        if all.count(where: { $0.length == buffer.length }) >= 3 { all.remove(at: all.firstIndex { $0.length == buffer.length }!) }
        all.append(buffer)
        while Set(all.map(\.length)).count > 2 { all.removeFirst() }
      }
    }
    func take(_ length: Int) -> (any MTLBuffer)? { lock.withLock { all.lastIndex { $0.length == length }.map { all.remove(at: $0) } } }
  }

  init(_ device: any MTLDevice) throws {
    guard device.supportsFamily(.metal4), let queue = device.makeMTL4CommandQueue(), let event = device.makeSharedEvent(),
          let allocator = device.makeCommandAllocator(), let command = device.makeCommandBuffer() else { throw HairError("Hair needs Metal 4.") }
    (self.device, self.queue, self.event, self.allocator, self.command) = (device, queue, event, allocator, command)
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    pipelines = try GroomPipelines.make(device)
  }

  private func made(_ length: Int, _ options: MTLResourceOptions = .storageModeShared) throws -> any MTLBuffer {
    guard let buffer = device.makeBuffer(length: max(length, 16), options: options) else { throw HairError("There is no memory for the hair.") }
    return buffer
  }
  /// Memory kept under a name from one time to the next.
  func room(_ name: String, _ length: Int, _ options: MTLResourceOptions = .storageModeShared) throws -> any MTLBuffer {
    if let old = buffers[name], old.length >= length, old.length <= 4 * max(length, 65536) { return old }
    let new = try made(length, options)
    buffers[name] = new
    return new
  }
  func write<T>(_ name: String, _ values: [T]) throws -> any MTLBuffer {
    let length = values.count * MemoryLayout<T>.stride, buffer = try room(name, length)
    values.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: length) }
    return buffer
  }

  func write(skin: [SIMD3<Float>]) throws -> any MTLBuffer {
    let places = try room("skin", skin.count * 12), out = places.contents().assumingMemoryBound(to: Float.self)
    for (i, p) in skin.enumerated() { (out[3 * i], out[3 * i + 1], out[3 * i + 2]) = (p.x, p.y, p.z) }
    return places
  }
  /// Memory for something that is kept, and what gives it back.
  func taken(_ length: Int) throws -> any MTLBuffer { try spare.take(length) ?? made(length) }
  func kept(_ state: any MTLBuffer) -> HairState { HairState(state) { [spare] in spare.give($0) } }

  func table() throws -> any MTL4ArgumentTable {
    let layout = MTL4ArgumentTableDescriptor()
    (layout.maxBufferBindCount, layout.initializeBindings) = (11, true)
    return try device.makeArgumentTable(descriptor: layout)
  }
  /// Encodes, runs and waits. Gives the milliseconds on the GPU.
  func run(_ uses: [any MTLBuffer], _ encode: (any MTL4ComputeCommandEncoder) throws -> Void) throws -> Double {
    residency.removeAllAllocations()
    for buffer in uses { residency.addAllocation(buffer) }
    residency.commit()
    allocator.reset()
    command.beginCommandBuffer(allocator: allocator)
    command.useResidencySet(residency)
    guard let encoder = command.makeComputeCommandEncoder() else {
      command.endCommandBuffer()
      throw HairError("The GPU takes no more work.")
    }
    do { try encode(encoder) } catch {
      encoder.endEncoding()
      command.endCommandBuffer()
      throw error
    }
    encoder.endEncoding()
    command.endCommandBuffer()
    final class Outcome: @unchecked Sendable { var error: String?, time = 0.0 }
    let outcome = Outcome(), done = DispatchSemaphore(value: 0), options = MTL4CommitOptions()
    options.addFeedbackHandler { feedback in
      outcome.error = feedback.error?.localizedDescription
      outcome.time = (feedback.gpuEndTime - feedback.gpuStartTime) * 1000
      done.signal()
    }
    queue.commit([command], options: options)
    value += 1
    queue.signalEvent(event, value: value)
    done.wait()
    if let error = outcome.error { throw HairError("The GPU could not work out the hair: \(error)") }
    return outcome.time
  }

  func run(_ job: GroomJob) throws -> (HairStrands, Double) {
    try Profiler.zone("hair: groom") {
      let count = job.seats.count, n = job.points, bytes = count * n * 16
      precondition(n <= GroomKernel.most && job.steps.first?.kind == .fill && job.steps.last?.kind == .finish)
      let one = try room("one", bytes, .storageModePrivate), two = try room("two", bytes, .storageModePrivate)
      let length = count * (n + 2) * 16, final = try taken(length)
      let seats = try write("seats", job.seats), guides = try write("guides", job.guides)
      let ones = try write("ones", [Float](repeating: 1, count: max(count, 64)))
      let nothing = try room("nothing", 256), body = try write("body", [Self.uniform(job.body)])
      let distances = try self.distances(job.body) ?? nothing
      var uses = [one, two, final, seats, guides, ones, nothing, body, distances]
      var tables = [any MTL4ArgumentTable](), from = one, to = two
      for (i, step) in job.steps.enumerated() {
        let table = try table()
        let numbers = try write("numbers\(i)", [GroomNumbers(hairs: UInt32(count), points: UInt32(n), guidePoints: UInt32(job.guidePoints), seed: step.seed, a: step.a, b: step.b)])
        let masks = try step.masks.map { try write("masks\(i)", $0) } ?? ones
        let along = step.along.isEmpty ? ones : try write("along\(i)", step.along)
        let groups = try step.groups.map { try write("groups\(i)", $0) } ?? nothing
        uses += [numbers, masks, along, groups]
        for (k, buffer) in [numbers, from, step.kind == .finish ? final : to, seats, masks, along, groups, guides, body, distances].enumerated() {
          table.setAddress(buffer.gpuAddress, index: k)
        }
        tables.append(table)
        swap(&from, &to)
      }
      var seen = Set<ObjectIdentifier>()
      let time = try run(uses.filter { seen.insert(ObjectIdentifier($0)).inserted }) { encoder in
        for (step, table) in zip(job.steps, tables) { self.pass(step.kind.rawValue, table, count, encoder) }
      }
      // Much hair needs much memory in between: that is not held on to.
      if bytes > 128 << 20 { buffers["one"] = nil; buffers["two"] = nil }
      return (try strands(final, count, n), time)
    }
  }
  func pass(_ name: String, _ table: any MTL4ArgumentTable, _ count: Int, _ encoder: any MTL4ComputeCommandEncoder) {
    encoder.setComputePipelineState(pipelines[name]!)
    encoder.setArgumentTable(table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
    encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch)
  }

  /// The hairs that the GPU has written, with the room they take.
  private func strands(_ buffer: any MTLBuffer, _ count: Int, _ n: Int) throws -> HairStrands {
    let stride = n + 2, all = Shared(UnsafeMutableBufferPointer(start: buffer.contents().assumingMemoryBound(to: SIMD4<Float>.self), count: count * stride))
    let grain = 2048
    let bounds = filled((count + grain - 1) / grain, (SIMD4<Float>.zero, SIMD4<Float>.zero), by: 1) { range, out in
      for part in range {
        var low = SIMD4<Float>(repeating: .infinity), high = -low
        for h in part * grain..<min(count, (part + 1) * grain) {
          for k in 1...n { let p = all.all[h * stride + k]; low = simd_min(low, p); high = simd_max(high, p) }
        }
        out[part] = (low, high)
      }
    }
    let low = bounds.reduce(SIMD4<Float>(repeating: .infinity)) { simd_min($0, $1.0) }, high = bounds.reduce(SIMD4<Float>(repeating: -.infinity)) { simd_max($0, $1.1) }
    return try strands(buffer, count, n, low, high, isSound: true)
  }
  func strands(_ buffer: any MTLBuffer, _ count: Int, _ n: Int, _ low: SIMD4<Float>, _ high: SIMD4<Float>, isSound: Bool) throws -> HairStrands {
    guard isSound, simd_reduce_max(simd_abs(low)).isFinite, simd_reduce_max(simd_abs(high)).isFinite else { throw HairError("The hair went nowhere: a number in the groom is too large.") }
    return HairStrands(buffer: buffer, count: count, points: n, low: SIMD3(low.x, low.y, low.z), high: SIMD3(high.x, high.y, high.z)) { [spare] in spare.give($0) }
  }

  private struct Body { var origin: SIMD4<Float>, count: SIMD4<Int32> }
  private static func uniform(_ body: HairBody?) -> Body {
    guard let body else { return Body(origin: [0, 0, 0, 1], count: .zero) }
    return Body(origin: SIMD4(body.origin, body.cell), count: [Int32(body.count.x), Int32(body.count.y), Int32(body.count.z), 1])
  }
  private var held: (body: HairBody, buffer: any MTLBuffer)?
  private func distances(_ body: HairBody?) throws -> (any MTLBuffer)? {
    guard let body else { return nil }
    if let held, held.body == body { return held.buffer }
    let buffer = try made(body.distances.count * 4)
    body.distances.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    held = (body, buffer)
    return buffer
  }

  func seats(_ hair: Groomed) throws -> Groomed.Buffers {
    let kept = hair.follow.buffers.value { [device] in
      hair.follow.seats.withUnsafeBytes { a in
        hair.follow.holds.withUnsafeBytes { b in
          guard let seats = device.makeBuffer(bytes: a.baseAddress!, length: a.count, options: .storageModeShared),
                let holds = device.makeBuffer(bytes: b.baseAddress!, length: b.count, options: .storageModeShared) else { return nil }
          return Groomed.Buffers(seats: seats, holds: holds)
        }
      }
    }
    guard let kept else { throw HairError("There is no memory for the hair.") }
    return kept
  }

  private struct Turn { var x, y, z: SIMD4<Float> }
  func follow(_ hair: Groomed, _ turns: [simd_float4x4], _ skin: [SIMD3<Float>]) throws -> HairStrands {
    try Profiler.zone("hair: follow") {
      let count = hair.hairs, n = hair.strands.points, length = count * (n + 2) * 16
      let kept = try seats(hair)
      let final = try taken(length), rest = try hair.strands.buffer(on: device)
      let numbers = try write("follow", [GroomNumbers(hairs: UInt32(count), points: UInt32(n), guidePoints: UInt32(hair.follow.first), seed: 0)])
      let moved = try write("turns", turns.map { let t = $0.transpose; return Turn(x: t.columns.0, y: t.columns.1, z: t.columns.2) })
      let places = try write(skin: skin)
      let table = try table(), uses = [numbers, rest, final, kept.seats, moved, kept.holds, places]
      for (k, buffer) in uses.enumerated() { table.setAddress(buffer.gpuAddress, index: k) }
      _ = try run(uses) { self.pass("follow", table, count, $0) }
      return try strands(final, count, n)
    }
  }
}
