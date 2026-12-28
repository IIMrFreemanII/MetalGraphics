import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif

/// What one lot of work for the GPU needs. The CPU writes it, then the GPU has it until the event says that it is done.
final class AirFrame: @unchecked Sendable {
  /// The parts of a step, between the times that are taken.
  static let parts = ["skin", "move speed", "move smoke", "push", "pressure", "measure"]
  /// The same as the profiler shows them.
  static let titles: [StaticString] = ["air: skin", "air: move speed", "air: move smoke", "air: push", "air: pressure", "air: measure"]

  let allocator: any MTL4CommandAllocator
  let command: any MTL4CommandBuffer
  let table: any MTL4ArgumentTable
  let residency: any MTLResidencySet
  /// Where the times of its passes go: a heap that the frames of a solver share, and the first place of this one.
  var clock: (heap: any MTL4CounterHeap, first: Int)?
  private let frequency: UInt64
  private var buffers = [String: any MTLBuffer]()
  /// What the event says once the GPU is done with it.
  var value: UInt64 = 0
  /// The blocks it worked out, and how far the box had moved by then.
  var used: [Int]?, moves = SIMD3<Int>.zero
  /// How long its step is, in seconds.
  var seconds: Float = 0
  /// What has to stay as long as the GPU is at it.
  var needs = [AnyObject]()
  /// For a step that burns, how much of the time that was asked for it takes, and whether it is the last of it.
  var share: Double?, ends = true
  /// Square metres of skin that can burn.
  var skin: Float = 0
  /// The generation of blocks that its neighbours are written for.
  var generation = -1

  /// The parts of its own steps, between the times that are taken.
  let parts: [String]
  /// Whether these times are exact. The GPU then stops for each of them, and the air came out wrong with that where its cells are in tiles.
  private let isExact: Bool

  /// Gives frames a place for the times of their passes. The system has few of them for everyone, so there may be none: then `times` are empty.
  static func time(_ frames: [AirFrame], _ device: any MTLDevice) {
    let each = (frames.first?.parts.count ?? 0) + 1, descriptor = MTL4CounterHeapDescriptor()
    (descriptor.type, descriptor.count) = (.timestamp, frames.count * each)
    guard let heap = try? device.makeCounterHeap(descriptor: descriptor) else { return }
    for (i, frame) in frames.enumerated() { frame.clock = (heap, i * each) }
  }

  init(_ device: any MTLDevice, parts: [String] = AirFrame.parts, exact: Bool = false) throws {
    (self.parts, isExact) = (parts, exact)
    guard let allocator = device.makeCommandAllocator(), let command = device.makeCommandBuffer() else { throw EffectError("The GPU takes no more work.") }
    self.allocator = allocator
    self.command = command
    let layout = MTL4ArgumentTableDescriptor()
    (layout.maxBufferBindCount, layout.maxTextureBindCount, layout.initializeBindings) = (16, 6, true)
    table = try device.makeArgumentTable(descriptor: layout)
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    frequency = device.queryTimestampFrequency()
  }

  func begin() {
    residency.removeAllAllocations()
    for b in buffers.values { residency.addAllocation(b) }
    allocator.reset()
    command.beginCommandBuffer(allocator: allocator)
    command.useResidencySet(residency)
  }
  /// Memory that the CPU writes, kept from one time to the next. What was in it is lost when it has to grow.
  func room<T>(_ name: String, _ count: Int, of type: T.Type, _ device: any MTLDevice) throws -> UnsafeMutablePointer<T> {
    let bytes = count * MemoryLayout<T>.stride
    if (buffers[name]?.length ?? 0) < bytes {
      guard let made = device.makeBuffer(length: max(256, bytes + bytes / 2), options: .storageModeShared) else { throw EffectError("There is no memory for the air.") }
      if let old = buffers[name] { residency.removeAllocation(old) }
      buffers[name] = made
      residency.addAllocation(made)
      if name == "near" { generation = -1 }
    }
    return buffers[name]!.contents().assumingMemoryBound(to: type)
  }
  func contents<T>(_ name: String, of type: T.Type) -> UnsafeMutablePointer<T>? { buffers[name]?.contents().assumingMemoryBound(to: type) }
  func address(_ name: String) -> UInt64 { buffers[name]!.gpuAddress }
  func buffer(_ name: String) -> any MTLBuffer { buffers[name]! }

  func stamp(_ index: Int, _ encoder: any MTL4ComputeCommandEncoder) {
    guard let clock else { return }
    encoder.writeTimestamp(granularity: isExact ? .precise : .relaxed, counterHeap: clock.heap, index: clock.first + index)
    if isExact { encoder.barrier(afterQueueStages: .dispatch, beforeStages: .dispatch, visibilityOptions: .device) }
  }
  /// Milliseconds of each part, once the GPU is done. Empty without a clock.
  func times() -> [String: Double] {
    guard let clock, let data = try? clock.heap.resolveCounterRange(clock.first..<clock.first + parts.count + 1) else { return [:] }
    let stamps = data.withUnsafeBytes { Array($0.bindMemory(to: MTL4TimestampHeapEntry.self)).map(\.timestamp) }
    guard stamps.count > parts.count, frequency > 0 else { return [:] }
    return Dictionary(uniqueKeysWithValues: parts.enumerated().map { ($1, stamps[$0 + 1] > stamps[$0] ? Double(stamps[$0 + 1] - stamps[$0]) * 1000 / Double(frequency) : 0) })
  }
}

/// Puts passes into a frame, one after the other.
struct AirPass {
  let encoder: any MTL4ComputeCommandEncoder
  let frame: AirFrame
  let pipelines: AirPipelines
  var table: any MTL4ArgumentTable { frame.table }

  init(_ encoder: any MTL4ComputeCommandEncoder, _ frame: AirFrame, _ pipelines: AirPipelines) {
    self.encoder = encoder
    self.frame = frame
    self.pipelines = pipelines
  }
  func textures(_ list: any MTLTexture...) { for (i, t) in list.enumerated() { table.setTexture(t.gpuResourceID, index: i) } }
  func buffer(_ name: String, _ index: Int, offset: Int = 0) { table.setAddress(frame.address(name) + UInt64(offset), index: index) }
  func barrier() { encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch) }
  func time(_ index: Int, _ wanted: Bool) { if wanted { frame.stamp(index, encoder) } }
  func callAsFunction(_ name: String, _ size: SIMD3<Int>) {
    let x = min(size.x, 8), y = min(size.y, 8)
    encoder.setComputePipelineState(pipelines[name])
    encoder.setArgumentTable(table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: size.x, height: size.y, depth: size.z),
                            threadsPerThreadgroup: MTLSize(width: x, height: y, depth: min(size.z, x * y >= 64 ? 8 : 512 / (x * y))))
  }
  /// So many threads in a row.
  func row(_ name: String, _ count: Int) {
    encoder.setComputePipelineState(pipelines[name])
    encoder.setArgumentTable(table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: min(count, 256), height: 1, depth: 1))
  }
  /// Threads in groups of 64 that put their sums together in memory of the group.
  func sums(_ name: String, blocks: Int) {
    encoder.setThreadgroupMemoryLength(2048, index: 0)
    encoder.setComputePipelineState(pipelines[name])
    encoder.setArgumentTable(table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: 1, height: 8, depth: 8 * blocks), threadsPerThreadgroup: MTLSize(width: 1, height: 8, depth: 8))
  }
  /// One group of threads that does it all.
  func single(_ name: String, threads: Int) {
    encoder.setComputePipelineState(pipelines[name])
    encoder.setArgumentTable(table)
    encoder.dispatchThreadgroups(threadgroupsPerGrid: MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: threads, height: 1, depth: 1))
  }
}
