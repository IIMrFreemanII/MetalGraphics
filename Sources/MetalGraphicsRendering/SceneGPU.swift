import Foundation
import Metal
import os
#if MG_PROFILER
import ProfilerRuntime
#endif
import simd

private struct RenderFailure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// The fixed-size head of the uniforms buffer. `maxLights` GPULight values follow it.
private struct UniformsHeader {
  var viewProjection: simd_float4x4
  var cameraPosition: SIMD4<Float>
  /// x light count, y shadows enabled, z shading (0 lit, 1 unlit, 2 normals, 3 wireframe, 4 clay), w grid on.
  var counts: SIMD4<UInt32>
}

private struct GPULight {
  /// xyz position, w kind (0 directional, 1 point, 2 spot).
  var positionKind: SIMD4<Float>
  /// xyz unit direction, w cos(outer angle).
  var direction: SIMD4<Float>
  /// rgb color, w intensity.
  var colorIntensity: SIMD4<Float>
  /// x range, y cos(inner angle), z casts shadows.
  var params: SIMD4<Float>
}

private let uniformsLength = MemoryLayout<UniformsHeader>.stride + RenderScene.maxLights * MemoryLayout<GPULight>.stride

private struct Instance {
  var model: simd_float4x4
  var normalMatrix: simd_float4x4
  /// rgb base color, a roughness.
  var color: SIMD4<Float>
  /// x metallic, y emission strength.
  var params: SIMD4<Float>
  var emission: SIMD4<Float>
  /// x selected, y plane, z hovered.
  var flags: SIMD4<UInt32>
}

public enum SceneShading: String, CaseIterable, Codable, Sendable { case lit, unlit, normals, wireframe, clay }

public struct SceneDrawOptions: Equatable, Sendable {
  public var shading: SceneShading
  public var grid: Bool
  public init(shading: SceneShading = .lit, grid: Bool = true) {
    self.shading = shading
    self.grid = grid
  }
}

private struct GeometryKey: Equatable {
  var id: UUID
  var shape: SceneShape
  var transform: SceneTransform
}

private func bufferRange(_ buffer: any MTLBuffer, offset: Int = 0) -> MTL4BufferRange {
  MTL4BufferRange(bufferAddress: buffer.gpuAddress + UInt64(offset), length: UInt64(buffer.length - offset))
}

private func sharedBuffer<T>(_ values: [T], device: any MTLDevice) throws -> any MTLBuffer {
  let buffer = values.withUnsafeBytes { bytes in
    bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
  }
  guard let buffer else { throw RenderFailure("Metal could not allocate a scene buffer.") }
  return buffer
}

private func texture(_ format: MTLPixelFormat, _ size: SIMD2<Int>, device: any MTLDevice) throws -> any MTLTexture {
  let descriptor = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: format, width: size.x, height: size.y, mipmapped: false)
  descriptor.storageMode = .private
  descriptor.usage = format == .depth32Float ? [.renderTarget] : [.renderTarget, .shaderRead]
  guard let texture = device.makeTexture(descriptor: descriptor) else {
    throw RenderFailure("Metal could not allocate a \(size.x) × \(size.y) render target.")
  }
  return texture
}

/// Each slot is exclusively owned by the CPU encoder until submitted, then by its GPU completion handler.
private final class FrameSlot: @unchecked Sendable {
  let available = DispatchSemaphore(value: 1)
  let allocator: any MTL4CommandAllocator
  let command: any MTL4CommandBuffer
  let table: any MTL4ArgumentTable
  let residency: any MTLResidencySet
  let uniforms: any MTLBuffer
  private var instances: (any MTLBuffer)?
  var depth: (any MTLTexture)?
  private var retained: [any MTLAllocation] = []

  init(device: any MTLDevice) throws {
    guard let allocator = device.makeCommandAllocator(), let command = device.makeCommandBuffer() else {
      throw RenderFailure("Metal could not create a frame command buffer.")
    }
    guard let uniforms = device.makeBuffer(length: uniformsLength, options: .storageModeShared) else {
      throw RenderFailure("Metal could not allocate frame uniforms.")
    }
    self.uniforms = uniforms
    self.allocator = allocator
    self.command = command
    let layout = MTL4ArgumentTableDescriptor()
    layout.maxBufferBindCount = 4
    layout.initializeBindings = true
    table = try device.makeArgumentTable(descriptor: layout)
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
  }

  func begin() {
    residency.removeAllAllocations()
    retained.removeAll(keepingCapacity: true)
    allocator.reset()
    command.beginCommandBuffer(allocator: allocator)
    command.useResidencySet(residency)
  }

  func uploadInstances(_ values: [Instance], device: any MTLDevice) throws -> any MTLBuffer {
    let byteCount = values.count * MemoryLayout<Instance>.stride
    if (instances?.length ?? 0) < byteCount {
      instances = device.makeBuffer(length: max(byteCount, (instances?.length ?? 0) * 2), options: .storageModeShared)
    }
    guard let instances else { throw RenderFailure("Metal could not allocate scene instances.") }
    values.withUnsafeBytes { bytes in
      instances.contents().copyMemory(from: bytes.baseAddress!, byteCount: byteCount)
    }
    return instances
  }

  func use(_ allocation: any MTLAllocation) {
    retained.append(allocation)
    residency.addAllocation(allocation)
  }
}

private struct TimingState {
  var milliseconds: Double?
  var handler: (@Sendable (Double) -> Void)?
  var error: String?
}

/// Metal 4 rasterization and hardware ray-traced directional shadows. Drive one instance
/// from a single rendering thread. Returned frames remain valid across subsequent submissions.
public final class SceneGPU {
  private let device: any MTLDevice
  private let queue: any MTL4CommandQueue
  private let event: any MTLSharedEvent
  private var pipeline: any MTLRenderPipelineState
  private let defaultLibrary: any MTLLibrary
  private var pipelineGeneration: UInt64
  private let depthState: any MTLDepthStencilState
  private let vertices: any MTLBuffer
  private let spans: [SceneShape: Range<Int>]
  private let slots: [FrameSlot]
  private let timing = OSAllocatedUnfairLock(initialState: TimingState())
  private var sequence: UInt64 = 0
  private var primitiveAS: [SceneShape: any MTLAccelerationStructure] = [:]
  private var geometry: [GeometryKey] = []
  private var sceneAS: (any MTLAccelerationStructure)?

  public var lastGPUTimeMilliseconds: Double? { timing.withLock { $0.milliseconds } }

  /// Called on Metal's completion thread when a GPU duration is available.
  public var onGPUTime: (@Sendable (Double) -> Void)? {
    get { timing.withLock { $0.handler } }
    set { timing.withLock { $0.handler = newValue } }
  }

  public init(device: any MTLDevice) throws {
    guard device.supportsFamily(.metal4), device.supportsRaytracing, device.supportsRaytracingFromRender else {
      throw RenderFailure("The scene renderer requires Metal 4 and ray tracing in render shaders.")
    }
    guard let queue = device.makeMTL4CommandQueue(), let event = device.makeSharedEvent() else {
      throw RenderFailure("Metal could not create a rendering queue.")
    }
    self.device = device
    self.queue = queue
    self.event = event
    let library = try device.makeDefaultLibrary(bundle: .module)
    defaultLibrary = library
    let generation = SceneShaderLibrary.shared.generation
    var override: (any MTLLibrary)?
    var built = generation
    if generation != 0, let current = try? SceneShaderLibrary.shared.current(for: device) {
      override = current.library
      built = current.generation
    }
    var initial: (any MTLRenderPipelineState)?
    if let override { initial = try? SceneShaderLibrary.makePipeline(library: override, device: device) }
    pipeline = try initial ?? SceneShaderLibrary.makePipeline(library: library, device: device)
    pipelineGeneration = built

    let depth = MTLDepthStencilDescriptor()
    depth.depthCompareFunction = .less
    depth.isDepthWriteEnabled = true
    guard let depthState = device.makeDepthStencilState(descriptor: depth) else {
      throw RenderFailure("Metal could not configure depth testing.")
    }
    self.depthState = depthState
    let meshes = PrimitiveMeshes()
    vertices = try sharedBuffer(meshes.vertices, device: device)
    spans = meshes.spans
    slots = try (0..<3).map { _ in try FrameSlot(device: device) }
  }

  /// Rebuilds the pipeline when `SceneShaderLibrary` changed since the last frame. A failed
  /// rebuild keeps the old pipeline.
  private func refreshPipeline() {
    let generation = SceneShaderLibrary.shared.generation
    guard generation != pipelineGeneration else { return }
    do {
      let current = try SceneShaderLibrary.shared.current(for: device)
      pipeline = try SceneShaderLibrary.makePipeline(library: current.library ?? defaultLibrary, device: device)
      pipelineGeneration = current.generation
    } catch {
      pipelineGeneration = generation
    }
  }

  public func render(
    scene: RenderScene, camera: OrbitCamera, selected: UUID?, selectedIDs: Set<UUID> = [], hovered: UUID? = nil,
    options: SceneDrawOptions = SceneDrawOptions(), pixelSize: SIMD2<Int>
  ) throws -> ViewportFrame {
    guard pixelSize.min() > 0, pixelSize.max() <= 16384 else {
      throw RenderFailure("Viewport dimensions must be between 1 and 16384 pixels.")
    }
    if let error = timing.withLock({ $0.error }) { throw RenderFailure(error) }
    refreshPipeline()
    let slot = slots[Int(sequence % UInt64(slots.count))]
    slot.available.wait()
    slot.begin()
    var submitted = false
    defer {
      if !submitted {
        slot.command.endCommandBuffer()
        slot.available.signal()
      }
    }
    let color = try texture(.rgba8Unorm, pixelSize, device: device)
    if slot.depth?.width != pixelSize.x || slot.depth?.height != pixelSize.y {
      slot.depth = try texture(.depth32Float, pixelSize, device: device)
    }
    slot.use(color)
    slot.use(slot.depth!)
    slot.use(vertices)
    let keys = scene.objects.map { GeometryKey(id: $0.id, shape: $0.shape, transform: $0.transform) }
    var meshes = primitiveAS
    var top = sceneAS
    if keys != geometry {
      if keys.isEmpty {
        top = nil
      } else {
        guard let encoder = slot.command.makeComputeCommandEncoder() else {
          throw RenderFailure("Metal could not encode scene acceleration structures.")
        }
        defer { encoder.endEncoding() }
        // A refit may consume a structure built by an earlier frame on this queue.
        encoder.barrier(afterQueueStages: .accelerationStructure, beforeStages: .accelerationStructure)
        for shape in Set(keys.map(\.shape)) where meshes[shape] == nil {
          meshes[shape] = try buildMesh(shape, encoder: encoder, slot: slot)
        }
        encoder.barrier(afterEncoderStages: .accelerationStructure, beforeEncoderStages: .accelerationStructure)
        let sameTopology = keys.count == geometry.count && zip(keys, geometry).allSatisfy {
          $0.0.id == $0.1.id && $0.0.shape == $0.1.shape
        }
        top = try buildInstances(keys, meshes: meshes, source: sameTopology ? sceneAS : nil,
                                 encoder: encoder, slot: slot)
      }
    }
    for mesh in meshes.values { slot.use(mesh) }
    if let top { slot.use(top) }
    try draw(scene: scene, camera: camera, selected: selected, selectedIDs: selectedIDs, hovered: hovered, options: options, top: top, color: color, slot: slot)

    slot.residency.commit()
    slot.command.endCommandBuffer()
    let options = MTL4CommitOptions()
    let timing = self.timing
    options.addFeedbackHandler { [slot, pipeline, depthState] feedback in
      // Metal 4 command buffers do not retain referenced objects.
      withExtendedLifetime((pipeline, depthState)) {}
      let elapsed = (feedback.gpuEndTime - feedback.gpuStartTime) * 1000
      #if MG_PROFILER
      if Profiler.isRecording {
        // Seconds on `CACurrentMediaTime`'s clock → host ticks.
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let ticks = { (seconds: Double) -> UInt64 in UInt64(max(seconds, 0) * 1e9 * Double(info.denom) / Double(info.numer)) }
        Profiler.gpuPass("scene", start: ticks(feedback.gpuStartTime), end: ticks(feedback.gpuEndTime), window: 0)
      }
      #endif
      let failure = feedback.error?.localizedDescription
      let callback = timing.withLock { state -> (@Sendable (Double) -> Void)? in
        if let failure {
          state.error = failure
          return nil
        }
        guard elapsed > 0 else { return nil }
        state.milliseconds = elapsed
        return state.handler
      }
      slot.available.signal()
      callback?(elapsed)
    }
    queue.commit([slot.command], options: options)
    sequence += 1
    queue.signalEvent(event, value: sequence)
    submitted = true
    primitiveAS = meshes
    geometry = keys
    sceneAS = top
    return ViewportFrame(texture: color, readyEvent: event, readyValue: sequence)
  }

  private func buildMesh(_ shape: SceneShape, encoder: any MTL4ComputeCommandEncoder, slot: FrameSlot) throws
    -> any MTLAccelerationStructure {
    let span = spans[shape]!
    let geometry = MTL4AccelerationStructureTriangleGeometryDescriptor()
    let stride = MemoryLayout<MeshVertex>.stride
    geometry.vertexBuffer = bufferRange(vertices, offset: span.lowerBound * stride)
    geometry.vertexStride = stride
    geometry.vertexFormat = .float3
    geometry.triangleCount = span.count / 3
    geometry.opaque = true
    let descriptor = MTL4PrimitiveAccelerationStructureDescriptor()
    descriptor.geometryDescriptors = [geometry]
    return try encodeStructure(descriptor, source: nil, encoder: encoder, slot: slot)
  }

  private func buildInstances(
    _ keys: [GeometryKey], meshes: [SceneShape: any MTLAccelerationStructure],
    source: (any MTLAccelerationStructure)?, encoder: any MTL4ComputeCommandEncoder, slot: FrameSlot
  ) throws -> any MTLAccelerationStructure {
    func pack(_ v: SIMD4<Float>) -> MTLPackedFloat3 {
      var result = MTLPackedFloat3()
      result.elements = (v.x, v.y, v.z)
      return result
    }
    let instances = keys.map { key in
      let c = key.transform.matrix.columns
      return MTLIndirectAccelerationStructureInstanceDescriptor(
        transformationMatrix: MTLPackedFloat4x3(columns: (pack(c.0), pack(c.1), pack(c.2), pack(c.3))),
        options: .opaque, mask: 0xFF, intersectionFunctionTableOffset: 0, userID: 0,
        accelerationStructureID: meshes[key.shape]!.gpuResourceID)
    }
    let buffer = try sharedBuffer(instances, device: device)
    slot.use(buffer)
    let descriptor = MTL4InstanceAccelerationStructureDescriptor()
    descriptor.usage = .refit
    descriptor.instanceDescriptorType = .indirect
    descriptor.instanceCount = keys.count
    descriptor.instanceDescriptorStride = MemoryLayout<MTLIndirectAccelerationStructureInstanceDescriptor>.stride
    descriptor.instanceDescriptorBuffer = bufferRange(buffer)
    return try encodeStructure(descriptor, source: source, encoder: encoder, slot: slot)
  }

  private func encodeStructure(
    _ descriptor: MTL4AccelerationStructureDescriptor, source: (any MTLAccelerationStructure)?,
    encoder: any MTL4ComputeCommandEncoder, slot: FrameSlot
  ) throws -> any MTLAccelerationStructure {
    let sizes = device.accelerationStructureSizes(descriptor: descriptor)
    let scratchSize = source == nil ? sizes.buildScratchBufferSize : sizes.refitScratchBufferSize
    guard let result = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
          let scratch = device.makeBuffer(length: max(scratchSize, 1), options: .storageModePrivate) else {
      throw RenderFailure("Metal could not allocate scene acceleration structures.")
    }
    slot.use(scratch)
    slot.use(result)
    if let source {
      slot.use(source)
      encoder.refit(sourceAccelerationStructure: source, descriptor: descriptor,
                    destinationAccelerationStructure: result, scratchBuffer: bufferRange(scratch))
    } else {
      encoder.build(destinationAccelerationStructure: result, descriptor: descriptor, scratchBuffer: bufferRange(scratch))
    }
    return result
  }

  private func draw(
    scene: RenderScene, camera: OrbitCamera, selected: UUID?, selectedIDs: Set<UUID>, hovered: UUID?, options: SceneDrawOptions, top: (any MTLAccelerationStructure)?,
    color: any MTLTexture, slot: FrameSlot
  ) throws {
    let pass = MTL4RenderPassDescriptor()
    let attachment = pass.colorAttachments[0]!
    attachment.texture = color
    attachment.loadAction = .clear
    attachment.clearColor = MTLClearColor(red: 0.115, green: 0.14, blue: 0.18, alpha: 1)
    attachment.storeAction = .store
    pass.depthAttachment.texture = slot.depth
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.clearDepth = 1
    pass.depthAttachment.storeAction = .dontCare
    guard let encoder = slot.command.makeRenderCommandEncoder(descriptor: pass) else {
      throw RenderFailure("Metal could not encode the scene render pass.")
    }
    defer { encoder.endEncoding() }
    guard let top else { return }
    writeUniforms(scene: scene, camera: camera, aspect: Float(color.width) / Float(color.height), options: options, into: slot.uniforms)
    let transforms = scene.objects.map { object in
      let model = object.transform.matrix
      let material = object.material
      return Instance(model: model, normalMatrix: model.inverse.transpose,
                      color: SIMD4(material.baseColor, material.roughness),
                      params: [material.metallic, material.emissionStrength, 0, 0],
                      emission: SIMD4(material.emission, 0),
                      flags: [object.id == selected || selectedIDs.contains(object.id) ? 1 : 0,
                              object.shape == .plane ? 1 : 0, object.id == hovered ? 1 : 0, 0])
    }
    let instances = try slot.uploadInstances(transforms, device: device)
    slot.use(slot.uniforms)
    slot.use(instances)
    slot.table.setAddress(vertices.gpuAddress, index: 0)
    slot.table.setAddress(slot.uniforms.gpuAddress, index: 1)
    slot.table.setAddress(instances.gpuAddress, index: 2)
    slot.table.setResource(top.gpuResourceID, bufferIndex: 3)
    encoder.barrier(afterQueueStages: .accelerationStructure, beforeStages: .fragment)
    encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(color.width), height: Double(color.height),
                                    znear: 0, zfar: 1))
    encoder.setRenderPipelineState(pipeline)
    encoder.setDepthStencilState(depthState)
    encoder.setTriangleFillMode(options.shading == .wireframe ? .lines : .fill)
    encoder.setArgumentTable(slot.table, stages: [.vertex, .fragment])
    for (index, object) in scene.objects.enumerated() {
      let span = spans[object.shape]!
      encoder.drawPrimitives(primitiveType: .triangle, vertexStart: span.lowerBound, vertexCount: span.count,
                             instanceCount: 1, baseInstance: index)
    }
  }

  private static func shadingIndex(_ shading: SceneShading) -> Int {
    switch shading {
    case .lit: 0
    case .unlit: 1
    case .normals: 2
    case .wireframe: 3
    case .clay: 4
    }
  }

  /// Writes the header and up to `maxLights` lights straight into the frame's buffer: no allocation.
  private func writeUniforms(scene: RenderScene, camera: OrbitCamera, aspect: Float, options: SceneDrawOptions, into buffer: any MTLBuffer) {
    let count = min(scene.lights.count, RenderScene.maxLights)
    let header = UniformsHeader(viewProjection: camera.viewProjection(aspect: aspect),
                                cameraPosition: SIMD4(camera.position, 1),
                                counts: [UInt32(count), scene.shadowsEnabled ? 1 : 0,
                                        UInt32(Self.shadingIndex(options.shading)), options.grid ? 1 : 0])
    let base = buffer.contents()
    base.storeBytes(of: header, as: UniformsHeader.self)
    let lights = (base + MemoryLayout<UniformsHeader>.stride).assumingMemoryBound(to: GPULight.self)
    for index in 0..<count {
      let light = scene.lights[index]
      let direction = simd_length_squared(light.direction) > 0 ? simd_normalize(light.direction) : [0, 1, 0]
      let outer = light.spotAngle * (.pi / 180)
      let kind: Float = light.kind == .directional ? 0 : light.kind == .point ? 1 : 2
      lights[index] = GPULight(
        positionKind: SIMD4(light.position, kind), direction: SIMD4(direction, cos(outer)),
        colorIntensity: SIMD4(light.color, light.intensity),
        params: [max(light.range, 0.01), cos(outer * 0.8), light.castsShadows ? 1 : 0, 0])
    }
  }
}
