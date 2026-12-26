import Foundation

/// One call of a kernel on columns of numbers, as `MetalExecutor.swift` makes it with Metal.
public final class BatchCompute: @unchecked Sendable {
  public static let shared = BatchCompute()
  private let lock = NSLock()
  private var programs = [String: KernelProgram]()
  private init() {}

  public struct Result: Sendable {
    public let values: [SIMD4<Float>]
    public let cacheHit: Bool
    public let bytes: Int
    public let allocations: Int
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
    return try lock.withLock {
      let known = programs[source], program = try known ?? KernelProgram(source: source, slots: vectors.count + 3 + extra.count)
      if known == nil {
        if programs.count >= 64 { programs.removeAll() }
        programs[source] = program
      }
      let output = try program.memory(count * 16)
      let memory = try vectors.map { try program.memory($0) } + [program.memory(scalars), program.memory([controls]), output] + extra.map { try program.memory($0) }
      for (i, m) in memory.enumerated() { program.bind(m, at: i) }
      try program.run(threads: count, group: 128)
      return Result(values: Array(UnsafeBufferPointer(start: output.contents.assumingMemoryBound(to: SIMD4<Float>.self), count: count)),
                    cacheHit: known != nil, bytes: memory.reduce(0) { $0 + $1.length }, allocations: memory.count)
    }
  }
}
