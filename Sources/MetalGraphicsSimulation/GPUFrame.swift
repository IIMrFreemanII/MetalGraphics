import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif

/// What one lot of work for the GPU needs. The CPU writes it, then the GPU has it until the event says that it is done.
// `open` only because Swift lets no other class be subclassed by another module of the package.
open class GPUFrame: @unchecked Sendable {
  package let allocator: any MTL4CommandAllocator
  package let command: any MTL4CommandBuffer
  /// What the kernels are given: a list of buffers for each lot of them that take turns, so that only what changes is set again.
  package private(set) var tables: [any MTL4ArgumentTable]
  package let residency: any MTLResidencySet
  /// Where the times of its passes go: a heap that the frames of a solver share, and the first place of this one.
  package var clock: (heap: any MTL4CounterHeap, first: Int)?
  private let frequency: UInt64
  private var buffers = [String: any MTLBuffer]()
  /// What the event says once the GPU is done with it.
  package var value: UInt64 = 0
  /// What has to stay as long as the GPU is at it.
  package var needs = [AnyObject]()
  /// Is told the name of memory that had to grow, and so lost what was in it.
  package var grew: ((String) -> Void)?

  /// The parts of its own steps, between the times that are taken.
  package let parts: [String]
  /// Whether these times are exact. The GPU then stops for each of them, and the air came out wrong with that where its cells are in tiles.
  private let isExact: Bool

  /// Gives frames a place for the times of their passes. The system has few of them for everyone, so there may be none: then `times` are empty.
  package static func time(_ frames: [GPUFrame], _ device: any MTLDevice) {
    let each = (frames.first?.parts.count ?? 0) + 1, descriptor = MTL4CounterHeapDescriptor()
    (descriptor.type, descriptor.count) = (.timestamp, frames.count * each)
    guard let heap = try? device.makeCounterHeap(descriptor: descriptor) else { return }
    for (i, frame) in frames.enumerated() { frame.clock = (heap, i * each) }
  }

  package init(_ device: any MTLDevice, parts: [String] = [], exact: Bool = false) throws {
    (self.parts, isExact) = (parts, exact)
    guard let allocator = device.makeCommandAllocator(), let command = device.makeCommandBuffer() else { throw SimulationError("The GPU takes no more work.") }
    self.allocator = allocator
    self.command = command
    tables = [try Self.table(device)]
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    frequency = device.queryTimestampFrequency()
  }

  private static func table(_ device: any MTLDevice) throws -> any MTL4ArgumentTable {
    let layout = MTL4ArgumentTableDescriptor()
    (layout.maxBufferBindCount, layout.maxTextureBindCount, layout.initializeBindings) = (16, 6, true)
    return try device.makeArgumentTable(descriptor: layout)
  }
  /// Gives it more lists, before anything is put into it.
  package func add(tables more: Int, _ device: any MTLDevice) throws { for _ in 0..<more { tables.append(try Self.table(device)) } }

  package func begin() {
    residency.removeAllAllocations()
    for b in buffers.values { residency.addAllocation(b) }
    allocator.reset()
    command.beginCommandBuffer(allocator: allocator)
    command.useResidencySet(residency)
  }
  /// Memory that the CPU writes, kept from one time to the next. What was in it is lost when it has to grow.
  package func room<T>(_ name: String, _ count: Int, of type: T.Type, _ device: any MTLDevice) throws -> UnsafeMutablePointer<T> {
    let bytes = count * MemoryLayout<T>.stride
    if (buffers[name]?.length ?? -1) < bytes {
      guard let made = device.makeBuffer(length: max(256, bytes + bytes / 2), options: .storageModeShared) else { throw SimulationError("There is no memory for this work on the GPU.") }
      if let old = buffers[name] { residency.removeAllocation(old) }
      buffers[name] = made
      residency.addAllocation(made)
      grew?(name)
    }
    return buffers[name]!.contents().assumingMemoryBound(to: type)
  }
  package func contents<T>(_ name: String, of type: T.Type) -> UnsafeMutablePointer<T>? { buffers[name]?.contents().assumingMemoryBound(to: type) }
  package func address(_ name: String) -> UInt64 { buffers[name]!.gpuAddress }
  package func buffer(_ name: String) -> any MTLBuffer { buffers[name]! }

  package func stamp(_ index: Int, _ encoder: any MTL4ComputeCommandEncoder) {
    guard let clock else { return }
    encoder.writeTimestamp(granularity: isExact ? .precise : .relaxed, counterHeap: clock.heap, index: clock.first + index)
    if isExact { encoder.barrier(afterQueueStages: .dispatch, beforeStages: .dispatch, visibilityOptions: .device) }
  }
  /// Milliseconds of each part, once the GPU is done. Empty without a clock.
  package func times() -> [String: Double] {
    guard let clock, let data = try? clock.heap.resolveCounterRange(clock.first..<clock.first + parts.count + 1) else { return [:] }
    let stamps = data.withUnsafeBytes { Array($0.bindMemory(to: MTL4TimestampHeapEntry.self)).map(\.timestamp) }
    guard stamps.count > parts.count, frequency > 0 else { return [:] }
    return Dictionary(uniqueKeysWithValues: parts.enumerated().map { ($1, stamps[$0 + 1] > stamps[$0] ? Double(stamps[$0 + 1] - stamps[$0]) * 1000 / Double(frequency) : 0) })
  }
}

/// Puts passes into a frame, one after the other.
package struct GPUPass {
  package let encoder: any MTL4ComputeCommandEncoder
  package let frame: GPUFrame
  package let pipelines: GPUPipelines
  package let table: any MTL4ArgumentTable

  package init(_ encoder: any MTL4ComputeCommandEncoder, _ frame: GPUFrame, _ pipelines: GPUPipelines, table: Int = 0) {
    self.encoder = encoder
    self.frame = frame
    self.pipelines = pipelines
    self.table = frame.tables[table]
  }
  /// The same for passes that have a list of buffers of their own.
  package func beside(_ table: Int) -> GPUPass { GPUPass(encoder, frame, pipelines, table: table) }
  package func textures(_ list: any MTLTexture...) { for (i, t) in list.enumerated() { table.setTexture(t.gpuResourceID, index: i) } }
  package func buffer(_ name: String, _ index: Int, offset: Int = 0) { table.setAddress(frame.address(name) + UInt64(offset), index: index) }
  package func barrier() { encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch) }
  package func time(_ index: Int, _ wanted: Bool) { if wanted { frame.stamp(index, encoder) } }
  package func callAsFunction(_ name: String, _ size: SIMD3<Int>) {
    let x = min(size.x, 8), y = min(size.y, 8)
    encoder.setComputePipelineState(pipelines[name])
    encoder.setArgumentTable(table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: size.x, height: size.y, depth: size.z),
                            threadsPerThreadgroup: MTLSize(width: x, height: y, depth: min(size.z, x * y >= 64 ? 8 : 512 / (x * y))))
  }
  /// So many threads in a row.
  package func row(_ name: String, _ count: Int) {
    encoder.setComputePipelineState(pipelines[name])
    encoder.setArgumentTable(table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: min(count, 256), height: 1, depth: 1))
  }
  /// Threads in groups of 64 that put their sums together in memory of the group.
  package func sums(_ name: String, blocks: Int) {
    encoder.setThreadgroupMemoryLength(2048, index: 0)
    encoder.setComputePipelineState(pipelines[name])
    encoder.setArgumentTable(table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: 1, height: 8, depth: 8 * blocks), threadsPerThreadgroup: MTLSize(width: 1, height: 8, depth: 8))
  }
  /// One group of threads that does it all.
  package func single(_ name: String, threads: Int) {
    encoder.setComputePipelineState(pipelines[name])
    encoder.setArgumentTable(table)
    encoder.dispatchThreadgroups(threadgroupsPerGrid: MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: threads, height: 1, depth: 1))
  }
  /// As many groups of `width` threads in a row as three numbers in a buffer say when it is their turn. `address` is where they are, as Metal's `MTLDispatchThreadgroupsIndirectArguments` has them.
  package func indirect(_ name: String, _ address: UInt64, width: Int) {
    encoder.setComputePipelineState(pipelines[name])
    encoder.setArgumentTable(table)
    encoder.dispatchThreadgroups(indirectBuffer: address, threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
  }
}
