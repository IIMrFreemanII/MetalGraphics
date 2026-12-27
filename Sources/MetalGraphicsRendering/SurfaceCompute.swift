import Foundation
import Metal
import simd

/// One compiler, queue, dispatch and buffer set shared across on-demand
/// generator bakes. Serialise access until readback has taken ownership.
final class SurfaceCompute: @unchecked Sendable {
  private let lock = NSLock()
  private let pipeline: any MTLComputePipelineState
  private let queue: any MTLCommandQueue
  private var buffers = [Int: any MTLBuffer]()

  init() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
      throw GeometryInputError.points
    }
    self.queue = queue
    let options = MTLCompileOptions()
    options.mathMode = .safe
    let library = try device.makeLibrary(source: Self.source, options: options)
    guard let fn = library.makeFunction(name: "surfaceGrid") else {
      throw GeometryInputError.topology
    }
    pipeline = try device.makeComputePipelineState(function: fn)
  }

  func generate(_ batch: GridBatch) throws -> [SurfaceGrid] {
    try lock.withLock {
      func reserve(_ slot: Int, _ count: Int) throws -> any MTLBuffer {
        if let current = buffers[slot], current.length >= count { return current }
        guard let next = queue.device.makeBuffer(length: count, options: .storageModeShared)
        else { throw GeometryInputError.points }
        buffers[slot] = next
        return next
      }
      func upload<T: BitwiseCopyable>(_ slot: Int, _ values: [T]) throws {
        try values.withUnsafeBytes { bytes in
          let target = try reserve(slot, bytes.count)
          target.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
      }
      guard MemoryLayout<GridJob>.stride == 48, MemoryLayout<GridBasis>.stride == 48,
        let cmd = queue.makeCommandBuffer()
      else { throw GeometryInputError.points }
      try upload(0, batch.points)
      try upload(1, batch.basis)
      try upload(2, batch.jobs)
      let points = try reserve(3, batch.vertices * MemoryLayout<GridVector>.stride)
      let normals = try reserve(4, batch.vertices * MemoryLayout<GridVector>.stride)
      let indices = try reserve(5, batch.elements * MemoryLayout<UInt32>.stride)
      guard let enc = cmd.makeComputeCommandEncoder() else { throw GeometryInputError.points }
      enc.setComputePipelineState(pipeline)
      for i in 0...5 { enc.setBuffer(buffers[i], offset: 0, index: i) }
      var count = UInt32(batch.jobs.count)
      enc.setBytes(&count, length: 4, index: 6)
      enc.dispatchThreads(
        MTLSize(width: batch.vertices, height: 1, depth: 1),
        threadsPerThreadgroup: MTLSize(
          width: min(pipeline.maxTotalThreadsPerThreadgroup, 128),
          height: 1, depth: 1))
      enc.endEncoding()
      cmd.commit()
      cmd.waitUntilCompleted()
      guard cmd.status == .completed else { throw GeometryInputError.topology }
      return try batch.unpack(
        UnsafeBufferPointer(
          start: points.contents().assumingMemoryBound(to: GridVector.self), count: batch.vertices),
        UnsafeBufferPointer(
          start: normals.contents().assumingMemoryBound(to: GridVector.self), count: batch.vertices),
        UnsafeBufferPointer(
          start: indices.contents().assumingMemoryBound(to: UInt32.self), count: batch.elements))
    }
  }

  private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Axis { uint4 ids; float4 weights; float4 derivative; };
    struct Grid { uint4 src; uint4 grid; uint4 dst; };

    kernel void surfaceGrid(
      device const float3* controls [[buffer(0)]],
      device const Axis* axes [[buffer(1)]],
      device const Grid* jobs [[buffer(2)]],
      device float3* vertices [[buffer(3)]],
      device float3* normals [[buffer(4)]],
      device uint* ids [[buffer(5)]],
      constant uint &count [[buffer(6)]],
      uint tid [[thread_position_in_grid]]) {
      uint lo = 0, hi = count;
      while (lo + 1 < hi) {
        const uint mid = (lo + hi) >> 1;
        if (jobs[mid].dst.x <= tid) lo = mid;
        else hi = mid;
      }
      const Grid job = jobs[lo];
      const uint i = tid - job.dst.x;
      const uint width = job.grid.z, height = job.grid.w;
      const uint x = i % width, y = i / width;
      const Axis u = axes[job.grid.x + x], v = axes[job.grid.y + y];
      float3 position = 0, du = 0, dv = 0;
      for (uint j = 0; j < 4; ++j) {
        const uint base = job.src.x + job.src.y * v.ids[j];
        float3 row = 0, tangent = 0;
        for (uint k = 0; k < 4; ++k) {
          const float3 point = controls[base + u.ids[k]];
          row += point * u.weights[k];
          tangent += point * u.derivative[k];
        }
        position += row * v.weights[j];
        du += tangent * v.weights[j];
        dv += row * v.derivative[j];
      }
      vertices[tid] = position;
      normals[tid] = normalize(cross(du,dv));
      const uint cells = job.dst.z ? width : width - 1;
      if (x < cells && y + 1 < height) {
        const uint start = job.dst.y + 6 * (y * cells + x);
        const uint b = x + 1 < width ? i + 1 : i + 1 - width;
        ids[start] = i; ids[start + 1] = b; ids[start + 2] = b + width;
        ids[start + 3] = i; ids[start + 4] = b + width; ids[start + 5] = i + width;
      }
    }
    """
}
