import Foundation
import Metal
import os

public enum ComputeError: Error {
  case unavailable, allocation, invalidBatch
  case failed(String)
}

/// CPU snapshot boundary for editing and baking. Serialize access to the single reusable slot.
/// Metal functions must bounds-check their own input and write every output element.
public final class BatchCompute: @unchecked Sendable {
  public static let shared = BatchCompute()
  private let lock = NSLock()
  private let device = MTLCreateSystemDefaultDevice()
  private var pipelines: [String: any MTLComputePipelineState] = [:]
  private var buffers: [any MTLBuffer] = []
  private lazy var queue = device?.makeMTL4CommandQueue()
  private init() {}

  public struct Result: Sendable {
    public let values: [SIMD4<Float>]
    public let cacheHit: Bool
    public let bytes: Int
    public let allocations: Int
  }

  package func preparedPipeline(source: String, device: any MTLDevice) throws -> (
    any MTLComputePipelineState, Bool
  ) {
    try lock.withLock {
      guard self.device?.registryID == device.registryID else { throw ComputeError.unavailable }
      return try compile(source, device: device)
    }
  }
  private func compile(_ source: String, device: any MTLDevice) throws -> (
    any MTLComputePipelineState, Bool
  ) {
    let hit = pipelines[source] != nil
    if !hit {
      let fn = MTL4LibraryFunctionDescriptor()
      let opts = MTLCompileOptions()
      opts.mathMode = .safe
      fn.library = try device.makeLibrary(source: source, options: opts)
      fn.name = "evaluate"
      let descriptor = MTL4ComputePipelineDescriptor()
      descriptor.computeFunctionDescriptor = fn
      let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
      let pipeline = try compiler.makeComputePipelineState(descriptor: descriptor)
      if pipelines.count >= 64 { pipelines.removeValue(forKey: pipelines.keys.first!) }
      pipelines[source] = pipeline
    }
    let pipeline = pipelines[source]!
    return (pipeline, hit)
  }

  public func run<Vector: SIMD>(
    source: String, vectors: [[Vector]], scalars: [Float], controls: SIMD4<Float>, count: Int,
    extra: [[Float]] = []
  ) throws -> Result where Vector.Scalar == Float {
    guard MemoryLayout<Vector>.stride == 16, Vector.scalarCount == 3 || Vector.scalarCount == 4,
      count > 0, count <= 4_000_000, vectors.count <= 6, extra.count <= 8,
      extra.allSatisfy({ $0.count == count }),
      vectors.allSatisfy({ $0.count == count }), scalars.count == count
    else { throw ComputeError.invalidBatch }
    lock.lock()
    defer { lock.unlock() }
    guard let device, let queue, let allocator = device.makeCommandAllocator(),
      let command = device.makeCommandBuffer()
    else { throw ComputeError.unavailable }
    let (pipeline, hit) = try compile(source, device: device)
    let layout = MTL4ArgumentTableDescriptor()
    layout.maxBufferBindCount = vectors.count + 3 + extra.count
    let table = try device.makeArgumentTable(descriptor: layout)
    let residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    var allocations = 0
    var bytes = 0
    func bind(_ index: Int, _ length: Int) throws -> UnsafeMutableRawPointer {
      if index >= buffers.count || buffers[index].length < length {
        guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else {
          throw ComputeError.allocation
        }
        if index == buffers.count { buffers.append(buffer) } else { buffers[index] = buffer }
        allocations += 1
      }
      bytes += length
      residency.addAllocation(buffers[index])
      table.setAddress(buffers[index].gpuAddress, index: index)
      return buffers[index].contents()
    }
    for (i, vector) in vectors.enumerated() {
      try vector.withUnsafeBytes {
        try bind(i, $0.count).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
      }
    }
    let n = vectors.count
    try scalars.withUnsafeBytes {
      try bind(n, $0.count).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
    }
    try bind(n + 1, 16).storeBytes(of: controls, as: SIMD4<Float>.self)
    let output = try bind(n + 2, count * 16)
    for (i, column) in extra.enumerated() {
      try column.withUnsafeBytes {
        try bind(n + 3 + i, $0.count).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
      }
    }
    residency.commit()
    command.beginCommandBuffer(allocator: allocator)
    command.useResidencySet(residency)
    guard let encoder = command.makeComputeCommandEncoder() else {
      command.endCommandBuffer()
      throw ComputeError.unavailable
    }
    encoder.setComputePipelineState(pipeline)
    encoder.setArgumentTable(table)
    encoder.dispatchThreads(
      threadsPerGrid: MTLSize(width: count, height: 1, depth: 1),
      threadsPerThreadgroup: MTLSize(
        width: min(128, pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
    encoder.endEncoding()
    command.endCommandBuffer()
    let options = MTL4CommitOptions()
    let done = DispatchSemaphore(value: 0)
    let failure = OSAllocatedUnfairLock(initialState: String?.none)
    options.addFeedbackHandler { feedback in
      let message = feedback.error?.localizedDescription
      failure.withLock { $0 = message }
      done.signal()
    }
    queue.commit([command], options: options)
    withExtendedLifetime((allocator, command, table, residency, pipeline)) { done.wait() }
    if let message = failure.withLock({ $0 }) { throw ComputeError.failed(message) }
    return Result(
      values: Array(
        UnsafeBufferPointer(start: output.assumingMemoryBound(to: SIMD4<Float>.self), count: count)),
      cacheHit: hit, bytes: bytes, allocations: allocations)
  }
}
