import Foundation
import Metal
import MetalGraphicsPhysics
import os

/// A reusable GPU slot. Commands in the chain share the original normals and
/// attributes. Each stage reads its predecessor's output as its position column.
/// Retain one graph per in-flight command until completion. After a failed or
/// abandoned command, invalidate before reuse. No waits occur in encode().
public final class MetalPointGraph {
  public let count: Int
  public let programs: [PointProgram]
  public let device: any MTLDevice
  public var output: any MTLBuffer { stages.last!.result }
  public private(set) var dispatches = 0
  public private(set) var uploadedBytes = 0
  public private(set) var allocations = 0
  public private(set) var pipelinesReused = true
  private struct Stage {
    let pipeline: any MTLComputePipelineState
    let table: any MTL4ArgumentTable
    let result, uniform: any MTLBuffer
    let reads: Set<String>
    let amount, time: Bool
    var previous: SIMD4<Float>?
  }
  private let residency: any MTLResidencySet
  private let position, normal: any MTLBuffer
  private let scalarBuffers: [String: any MTLBuffer]
  private var stages = [Stage]()
  private var oldPositions = [SIMD3<Float>](), oldNormals = [SIMD3<Float>]()
  private var oldScalars = [String: [Float]]()
  private var pending = Set<String>()
  private var upload = 0
  private var invalid = true

  public init(_ programs: [PointProgram], count: Int) throws {
    guard (1...16).contains(programs.count), (1...4_000_000).contains(count),
      let device = MTLCreateSystemDefaultDevice()
    else { throw ComputeError.invalidBatch }
    let sources = try programs.map { try $0.metalSource() }
    let keys = Set(programs.flatMap(\.customInputs) + ["point.activation"])
    guard keys.count <= 32, count * (32 + 16 * programs.count + 4 * keys.count) <= 512 * 1024 * 1024
    else { throw ComputeError.invalidBatch }
    self.device = device
    self.programs = programs
    self.count = count
    let set = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    residency = set
    var total = 0
    func buffer(_ bytes: Int) throws -> any MTLBuffer {
      guard let b = device.makeBuffer(length: bytes, options: .storageModeShared) else {
        throw ComputeError.allocation
      }
      set.addAllocation(b)
      total += 1
      return b
    }
    position = try buffer(count * 16)
    normal = try buffer(count * 16)
    var scalar = [String: any MTLBuffer]()
    for key in keys { scalar[key] = try buffer(count * 4) }
    scalarBuffers = scalar
    for (i, program) in programs.enumerated() {
      let (pipeline, hit) = try BatchCompute.shared.preparedPipeline(
        source: sources[i], device: device)
      pipelinesReused = pipelinesReused && hit
      let layout = MTL4ArgumentTableDescriptor()
      layout.maxBufferBindCount = 5 + program.customInputs.count
      let table = try device.makeArgumentTable(descriptor: layout)
      let result = try buffer(count * 16)
      let uniform = try buffer(16)
      let inputs: [any MTLBuffer] =
        [stages.last?.result ?? position, normal, scalar["point.activation"]!, uniform, result]
        + program.customInputs.map { scalar[$0]! }
      for (j, input) in inputs.enumerated() { table.setAddress(input.gpuAddress, index: j) }
      stages.append(
        Stage(
          pipeline: pipeline, table: table, result: result, uniform: uniform,
          reads: Set(program.reads), amount: program.ops.contains(.amount),
          time: program.ops.contains(.time)))
    }
    set.commit()
    allocations = total
  }
  public func invalidate() { invalid = true }

  public func setColumns(_ columns: Attributes<PointDomain>) throws {
    guard columns.count == count,
      case .dense(let p) = try columns.resolve(.restPosition),
      case .dense(let n) = try columns.resolve(.restNormal)
    else { throw ComputeError.invalidBatch }
    var scalars = [String: [Float]]()
    for key in scalarBuffers.keys {
      guard case .dense(let values) = try columns.resolve(AttributeKey<PointDomain, Float>(key))
      else { throw ComputeError.invalidBatch }
      scalars[key] = values
    }
    guard p.allSatisfy(\.isFiniteVector), n.allSatisfy(\.isFiniteVector),
      scalars.values.allSatisfy({ $0.allSatisfy(\.isFinite) })
    else { throw ComputeError.invalidBatch }
    replace(p, n, scalars)
  }
  fileprivate func replace(_ p: [SIMD3<Float>], _ n: [SIMD3<Float>], _ scalars: [String: [Float]]) {
    func copy<T>(_ a: [T], _ b: any MTLBuffer, _ key: String) {
      a.withUnsafeBytes { bytes in
        b.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        upload += bytes.count
      }
      pending.insert(key)
    }
    if p != oldPositions {
      copy(p, position, "point.restPosition")
      oldPositions = p
    }
    if n != oldNormals {
      copy(n, normal, "point.restNormal")
      oldNormals = n
    }
    for (key, v) in scalars where oldScalars[key] != v {
      copy(v, scalarBuffers[key]!, key)
      oldScalars[key] = v
    }
  }
  /// No dynamic lookup in the point loop. Propagate invalidation through actual
  /// position dependencies, stopping where an operator replaces its input.
  @discardableResult public func encode(
    into command: any MTL4CommandBuffer, controls: [KernelControls], force: Bool = false
  ) throws -> any MTLBuffer {
    guard oldPositions.count == count, controls.count == stages.count,
      controls.allSatisfy({ $0.amount.isFinite && $0.time.isFinite }),
      command.device.registryID == device.registryID
    else { throw ComputeError.invalidBatch }
    dispatches = 0
    uploadedBytes = upload
    command.useResidencySet(residency)
    var upstream = pending.contains("point.restPosition")
    for i in stages.indices {
      let stage = stages[i]
      let u = controls[i]
      let uniform = SIMD4<Float>(
        stage.amount ? u.amount : 0, stage.time ? u.time : 0, Float(count), 0)
      let mustRun =
        invalid || force || stage.previous != uniform
        || (upstream && stage.reads.contains("point.restPosition"))
        || pending.contains(where: { $0 != "point.restPosition" && stage.reads.contains($0) })
      upstream = mustRun
      guard mustRun else { continue }
      if stage.previous != uniform {
        stage.uniform.contents().storeBytes(of: uniform, as: SIMD4<Float>.self)
        stages[i].previous = uniform
        uploadedBytes += 16
      }
      guard let encoder = command.makeComputeCommandEncoder() else {
        invalid = true
        throw ComputeError.unavailable
      }
      if dispatches > 0 { encoder.barrier(afterQueueStages: .dispatch, beforeStages: .dispatch) }
      encoder.setComputePipelineState(stage.pipeline)
      encoder.setArgumentTable(stage.table)
      encoder.dispatchThreads(
        threadsPerGrid: MTLSize(width: count, height: 1, depth: 1),
        threadsPerThreadgroup: MTLSize(
          width: min(128, stage.pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
      encoder.endEncoding()
      dispatches += 1
    }
    invalid = false
    pending.removeAll(keepingCapacity: true)
    upload = 0
    return output
  }

  private lazy var queue = device.makeMTL4CommandQueue()
  private lazy var allocator = device.makeCommandAllocator()
  private lazy var command = device.makeCommandBuffer()
  /// Read back only the final positions when the caller needs an editable CPU mesh.
  public func snapshot(_ controls: [KernelControls], force: Bool = false) throws -> [SIMD3<Float>] {
    guard let queue, let allocator, let command else { throw ComputeError.unavailable }
    allocator.reset()
    command.beginCommandBuffer(allocator: allocator)
    do { try encode(into: command, controls: controls, force: force) } catch {
      command.endCommandBuffer()
      invalidate()
      throw error
    }
    command.endCommandBuffer()
    if dispatches > 0 {
      let done = DispatchSemaphore(value: 0)
      let failure = OSAllocatedUnfairLock(initialState: String?.none)
      let options = MTL4CommitOptions()
      options.addFeedbackHandler { feedback in
        let message = feedback.error?.localizedDescription
        failure.withLock { $0 = message }
        done.signal()
      }
      queue.commit([command], options: options)
      done.wait()
      if let error = failure.withLock({ $0 }) {
        invalidate()
        throw ComputeError.failed(error)
      }
    }
    let raw = output.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    let values = (0..<count).map { i in
      let v = raw[i]
      return SIMD3(v.x, v.y, v.z)
    }
    guard values.allSatisfy(\.isFiniteVector) else {
      throw StudioError.invalid("Non-finite GPU result")
    }
    return values
  }
}

final class PointSnapshotCache: @unchecked Sendable {
  static let shared = PointSnapshotCache()
  private let lock = NSLock()
  private var slot: MetalPointGraph?
  func run(
    _ program: PointProgram, _ p: [SIMD3<Float>], _ n: [SIMD3<Float>], _ mask: [Float],
    _ extra: [[Float]], _ controls: KernelControls, _ backend: KernelBackend
  ) throws -> PointReport {
    try lock.withLock {
      let hit = slot?.count == p.count && slot?.programs.first == program
      if !hit { slot = try MetalPointGraph([program], count: p.count) }
      guard let slot else { throw ComputeError.unavailable }
      var scalars = Dictionary(uniqueKeysWithValues: zip(program.customInputs, extra))
      scalars["point.activation"] = mask
      slot.replace(p, n, scalars)
      let values = try slot.snapshot([controls])
      return PointReport(
        positions: values, backend: .metal,
        reason: backend == .metal ? "Metal required" : "Dense batch",
        cacheHit: hit || slot.pipelinesReused, bytes: slot.uploadedBytes + p.count * 16,
        allocations: hit ? 0 : slot.allocations, dispatches: slot.dispatches)
    }
  }
}
