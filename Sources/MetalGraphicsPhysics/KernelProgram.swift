import Foundation
import Metal
import os

/// Memory that the processor and a kernel both see.
public final class KernelMemory: @unchecked Sendable {
  public let buffer: any MTLBuffer
  fileprivate init(_ buffer: any MTLBuffer) { self.buffer = buffer }
  public var contents: UnsafeMutableRawPointer { buffer.contents() }
  public var length: Int { buffer.length }
}

/// The kernel `evaluate` of a Metal source with the memory it works on, run as often as wanted and waited for each time. One caller at a time.
///
/// Physics and motion run all kernels that outlive one call through this, so that they need no Metal of their own: without Metal another file stands
/// in for this one (`Headless/KernelProgram.swift`).
public final class KernelProgram {
  private let device: any MTLDevice
  private let pipeline: any MTLComputePipelineState
  private let queue: any MTL4CommandQueue
  private let allocator: any MTL4CommandAllocator
  private let command: any MTL4CommandBuffer
  private let table: any MTL4ArgumentTable
  private let residency: any MTLResidencySet
  private var bound: [KernelMemory?], isChanged = false
  private let done = DispatchSemaphore(value: 0)
  private let feedback = OSAllocatedUnfairLock(initialState: (String?.none, 0.0))
  /// How long the GPU worked on the last run.
  public private(set) var milliseconds = 0.0
  /// The most threads that one group can have.
  public var widest: Int { pipeline.maxTotalThreadsPerThreadgroup }

  /// `slots` is how many buffers the kernel takes.
  public init(source: String, slots: Int) throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeMTL4CommandQueue(),
      let allocator = device.makeCommandAllocator(), let command = device.makeCommandBuffer()
    else { throw ComputeError.unavailable }
    (self.device, self.queue, self.allocator, self.command) = (device, queue, allocator, command)
    pipeline = try BatchCompute.shared.preparedPipeline(source: source, device: device).0
    let layout = MTL4ArgumentTableDescriptor()
    layout.maxBufferBindCount = slots
    table = try device.makeArgumentTable(descriptor: layout)
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    bound = Array(repeating: nil, count: slots)
  }

  public func memory(_ bytes: Int) throws -> KernelMemory {
    guard let buffer = device.makeBuffer(length: max(16, bytes), options: .storageModeShared) else { throw ComputeError.allocation }
    return KernelMemory(buffer)
  }
  public func memory<T>(_ values: [T]) throws -> KernelMemory {
    let new = try memory(values.count * MemoryLayout<T>.stride)
    values.withUnsafeBytes { if let from = $0.baseAddress { new.contents.copyMemory(from: from, byteCount: $0.count) } }
    return new
  }
  public func bind(_ memory: KernelMemory, at slot: Int) {
    if let old = bound[slot] { residency.removeAllocation(old.buffer) }
    bound[slot] = memory
    residency.addAllocation(memory.buffer)
    table.setAddress(memory.buffer.gpuAddress, index: slot)
    isChanged = true
  }

  /// So many threads in groups of at most `group`, `times` after each other.
  public func run(threads: Int, group: Int, times: Int = 1) throws {
    if isChanged { residency.commit(); isChanged = false }
    allocator.reset()
    command.beginCommandBuffer(allocator: allocator)
    command.useResidencySet(residency)
    guard let encoder = command.makeComputeCommandEncoder() else {
      command.endCommandBuffer()
      throw ComputeError.unavailable
    }
    encoder.setComputePipelineState(pipeline)
    encoder.setArgumentTable(table)
    for i in 0..<times {
      if i > 0 { encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch) }
      encoder.dispatchThreads(threadsPerGrid: MTLSize(width: threads, height: 1, depth: 1),
                              threadsPerThreadgroup: MTLSize(width: min(group, widest), height: 1, depth: 1))
    }
    encoder.endEncoding()
    command.endCommandBuffer()
    let options = MTL4CommitOptions()
    options.addFeedbackHandler { [feedback, done] f in
      let result = (f.error?.localizedDescription, (f.gpuEndTime - f.gpuStartTime) * 1000)
      feedback.withLock { $0 = result }
      done.signal()
    }
    queue.commit([command], options: options)
    done.wait()
    let (error, time) = feedback.withLock { $0 }
    if let error { throw ComputeError.failed(error) }
    milliseconds = time
  }
}

extension RigidPoseBuffer {
  public var buffer: any MTLBuffer { memory.buffer }
}
