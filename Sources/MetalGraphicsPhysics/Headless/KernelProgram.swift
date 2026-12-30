import Foundation
import MetalStandIn

/// What runs the kernels of physics and motion on a machine without Metal: a GPU of another maker, whose program puts itself in here at its start.
/// It gets them as they are written, in Metal's language.
public protocol KernelMachine: AnyObject, Sendable {
  /// Memory, all zero, that the processor and the kernels both see. Freed with `free`.
  func memory(_ bytes: Int) throws -> UnsafeMutableRawPointer
  func free(_ memory: UnsafeMutableRawPointer)
  /// Has the kernel `evaluate` of a Metal source ready. The answer names it for `run`.
  func prepare(_ source: String) throws -> Int
  /// Runs it on memory, its buffers in their order, with so many threads in groups of `group`, `times` after each other, and waits. The answer is the
  /// milliseconds that the GPU worked.
  func run(_ kernel: Int, _ memory: [UnsafeMutableRawPointer], threads: Int, group: Int, times: Int) throws -> Double
}

/// The machine that runs them, nil while there is none: then what needs one throws `ComputeError.unavailable`.
public nonisolated(unsafe) var kernelMachine: (any KernelMachine)?

/// Memory that the processor and a kernel both see.
public final class KernelMemory: @unchecked Sendable {
  public let contents: UnsafeMutableRawPointer
  public let length: Int
  /// Whose memory it is.
  private let machine: (any KernelMachine)?, buffer: (any MTLBuffer)?
  fileprivate init(_ bytes: Int, _ machine: any KernelMachine) throws {
    (self.machine, buffer, length) = (machine, nil, bytes)
    contents = try machine.memory(bytes)
  }
  /// To read from, once the GPU is done with it: who writes to it asks the buffer for its contents each time.
  init(_ buffer: any MTLBuffer) { (machine, self.buffer, contents, length) = (nil, buffer, buffer.contents(), buffer.length) }
  deinit { machine?.free(contents) }
}

/// The kernel `evaluate` of a Metal source with the memory it works on, as `KernelProgram.swift` runs it with Metal.
public final class KernelProgram {
  private let machine: any KernelMachine
  private let kernel: Int
  private var bound: [KernelMemory?]
  public private(set) var milliseconds = 0.0
  public var widest: Int { 1024 }

  public init(source: String, slots: Int) throws {
    guard let kernelMachine else { throw ComputeError.unavailable }
    machine = kernelMachine
    kernel = try machine.prepare(source)
    bound = Array(repeating: nil, count: slots)
  }
  public func memory(_ bytes: Int) throws -> KernelMemory { try KernelMemory(max(16, bytes), machine) }
  public func memory<T>(_ values: [T]) throws -> KernelMemory {
    let new = try memory(values.count * MemoryLayout<T>.stride)
    values.withUnsafeBytes { if let from = $0.baseAddress { new.contents.copyMemory(from: from, byteCount: $0.count) } }
    return new
  }
  public func bind(_ memory: KernelMemory, at slot: Int) { bound[slot] = memory }
  public func run(threads: Int, group: Int, times: Int = 1) throws {
    milliseconds = try machine.run(kernel, bound.map { $0!.contents }, threads: threads, group: min(group, widest), times: times)
  }
}
