import Foundation
import Metal
import MetalFX
import MetalGraphicsEffects
import MetalGraphicsGeometry
import MetalGraphicsHair
import MetalGraphicsMeshlets
import MetalGraphicsPhysics
import os
#if MG_PROFILER
import ProfilerRuntime
#endif
import simd

struct RenderFailure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// The fixed-size head of the uniforms buffer. `mostDrawnLights` GPULight values follow it.
private struct UniformsHeader {
  var viewProjection: simd_float4x4
  var cameraPosition: SIMD4<Float>
  /// x light count, y shadows enabled, z shading (0 lit, 1 unlit, 2 normals, 3 wireframe, 4 clay, 5 solid, 6 X-ray), w grid on.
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

private let uniformsLength = MemoryLayout<UniformsHeader>.stride + RenderScene.mostDrawnLights * MemoryLayout<GPULight>.stride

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
  /// What a machine's state lays over it: a colour (display sRGB) and how much of it; then light (linear), w millimetres of water.
  var tint: SIMD4<Float>
  var state: SIMD4<Float>
}

/// `SelectionOutline.metal`'s uniforms.
private struct OutlineUniforms {
  var inverseVP: simd_float4x4
  var camera: SIMD4<Float>
  var primary: SIMD4<Float>
  var others: SIMD4<Float>
  var hover: SIMD4<Float>
  var widths: SIMD4<Float>
  var counts: SIMD4<UInt32>
}

/// Objects that move together, traced as one structure with one geometry per object.
private struct RigidBatch {
  /// Indices into the scene's objects. The first one places the others.
  var members: [Int]
  let ids: [UUID]
  let shapes: [AssetKey]
  /// Each member's place relative to the first.
  let locals: [simd_float4x4]
  let structure: any MTLAccelerationStructure
}

private struct GeometryKey: Equatable {
  var id: UUID
  var shape: AssetKey
  var transform: SceneTransform
  /// Another one when its copies are somewhere else.
  var moves: UUID?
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

/// The values, then room for what the GPU adds.
private func sharedBuffer<T>(_ values: [T], room: Int, device: any MTLDevice) throws -> any MTLBuffer {
  if room == 0 { return try sharedBuffer(values, device: device) }
  let stride = MemoryLayout<T>.stride
  guard (values.count + room) * stride <= device.maxBufferLength,
    let buffer = device.makeBuffer(length: (values.count + room) * stride, options: .storageModeShared) else {
    throw RenderFailure("Metal could not allocate a scene buffer.")
  }
  values.withUnsafeBytes { bytes in
    if let from = bytes.baseAddress { buffer.contents().copyMemory(from: from, byteCount: bytes.count) }
  }
  return buffer
}

private func texture(_ format: MTLPixelFormat, _ size: SIMD2<Int>, device: any MTLDevice) throws -> any MTLTexture {
  let descriptor = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: format, width: size.x, height: size.y, mipmapped: false)
  descriptor.storageMode = .private
  descriptor.usage = format == .depth32Float ? [.renderTarget, .shaderRead] : [.renderTarget, .shaderRead, .shaderWrite]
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
  var palette:(any MTLBuffer)?
  var rigidMaps = [Bool: any MTLBuffer]()
  var skinPipelines = [any MTLComputePipelineState]()
  private var instances: (any MTLBuffer)?
  var depth: (any MTLTexture)?
  var inspection: (any MTLTexture)?
  var config: (any MTLBuffer)?
  /// The trails of marks that the scene shows.
  var trails: (any MTLBuffer)?
  /// What rain leaves: `WetUniform`, then its cells.
  var wet: (any MTLBuffer)?
  /// How many surface points the frame works out.
  var newCounts: (any MTLBuffer)?
  /// The selection outline's per-pixel classes, its uniforms and its per-object classes.
  var outlineMask: (any MTLTexture)?
  var outlineUniforms: (any MTLBuffer)?
  var outlineClasses: (any MTLBuffer)?
  private var retained: [any MTLAllocation] = []
  /// The hair the frame shows: once let go, its memory is used for other hair.
  var hair = [HairStrands]()
  /// The picture from elsewhere that the frame shows: its memory is its owner's.
  var picture: ScenePicture?
  /// Where the frame has its solid bodies: once let go, its memory is used for other ticks.
  var poses: KernelMemory?
  var hairSets: (any MTLBuffer)?
  /// The same for smoke that the air carries.
  var airs = [AirVolume]()
  var volumes: (any MTLBuffer)?
  /// The places of all copies once more, while something moves some of them: the ones that `StudioResources` has may still be read by another frame.
  private var moved: MovedCopies?
  /// How the skin of what burns is, how far hot air turns what is seen through it, and what was drawn before that.
  var charred: (any MTLBuffer)?
  var turns, drawn: (any MTLTexture)?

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
    layout.maxBufferBindCount = 20
    layout.maxTextureBindCount = 9
    layout.initializeBindings = true
    table = try device.makeArgumentTable(descriptor: layout)
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
  }

  func begin() {
    residency.removeAllAllocations()
    retained.removeAll(keepingCapacity: true)
    hair.removeAll(keepingCapacity: true)
    airs.removeAll(keepingCapacity: true)
    (picture, poses) = (nil, nil)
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

  /// Puts the copies of `objects` where they are now. Those that stay where they were cost a comparison.
  func move(_ objects: [SceneObject], _ resources: StudioResources, _ device: any MTLDevice) throws {
    let now = objects.map { $0.mesh?.moves }
    guard now != resources.moves else { return moved = nil }
    var places = try moved.flatMap { $0.of == resources.number ? $0 : nil } ?? MovedCopies(resources, device)
    for i in now.indices where now[i] != places.moves[i] {
      if case .placed(let copies) = objects[i].mesh?.copies { places.write(copies, of: i, resources) }
      places.moves[i] = now[i]
    }
    moved = places
  }
  /// Where the shaders find the places of all copies.
  func placements(_ resources: StudioResources) -> any MTLBuffer { moved?.of == resources.number ? moved!.buffer : resources.placements }
  /// Whether those of the copies in regular grids are still to be worked out there.
  func needsGrids(_ resources: StudioResources) -> Bool { resources.gridSpecs != nil && !(moved?.of == resources.number ? moved!.hasGrids : resources.hasMadeGrids) }
  func gridsAreMade(_ resources: StudioResources) { if moved?.of == resources.number { moved!.hasGrids = true } else { resources.hasMadeGrids = true } }
}

/// The places of a scene's copies as one frame has them.
private struct MovedCopies {
  /// Of which resources they are, and which of its `moves` each object is at.
  let of: UUID
  let buffer: any MTLBuffer
  var moves: [UUID?]
  var hasGrids = false

  init(_ resources: StudioResources, _ device: any MTLDevice) throws {
    guard let buffer = device.makeBuffer(length: resources.placements.length, options: .storageModeShared) else { throw RenderFailure("Metal could not allocate the places of copies.") }
    // Of those in grids only whose they are counts here: the GPU works out the rest once more.
    buffer.contents().copyMemory(from: resources.placements.contents(), byteCount: buffer.length)
    (of, self.buffer, moves) = (resources.number, buffer, resources.moves)
  }

  func write(_ places: CopyPlaces, of object: Int, _ resources: StudioResources) {
    let start = resources.turnedStart + 2 * (resources.firstCopies[object] - resources.turnedStart)
    precondition(16 * (start + 2 * places.count) <= buffer.length)
    places.write(owner: Float(object), to: buffer.contents().assumingMemoryBound(to: SIMD4<Float>.self) + start)
  }
}

private struct TimingState {
  var milliseconds: Double?
  var handler: (@Sendable (Double) -> Void)?
  var error: String?
  var stopped: (@Sendable () -> Void)?

  /// Whom to tell about it: only once.
  mutating func stop(_ failure: String) -> (@Sendable () -> Void)? {
    guard error == nil else { return nil }
    error = failure
    return stopped
  }
}

extension StudioQuality {
  /// Those that `SceneGPU` draws. `reference` and `final` are the same to it.
  public static let offered: Set<Self> = [.reference, .final]
}
extension StudioSurfaces {
  public static let offered: Set<Self> = [.plain]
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
  private var rowStarts: (any MTLBuffer)?
  /// For tests: in so many, however long they take.
  var inPieces: Int?
  /// For tests: whether the rays of a still aim at the sun in a picture of the sky, and do not only meet it by chance.
  var aimsAtTheSun = true
  /// How rough polished things are at least for a ray that has left something rough, for the first sample of a still: see `dull` in Studio.metal. With 0, for
  /// tests, such a ray only meets a small lamp in them by chance.
  var softestGlint: Float = 0.25
  private var sequence: UInt64 = 0
  private var primitiveAS: [AssetKey: any MTLAccelerationStructure] = [:]
  private var geometry: [GeometryKey] = []
  private var lastRigidPose: SceneRigidPose?
  private var lastHidden = Set<UUID>()
  /// How often the geometry of a scene was prepared.
  private(set) var geometryBuilds = 0
  /// How many times the last frame worked on relief.
  private(set) var reliefDispatches = 0
  /// How often the materials' programs have been made, and how often controls have only written numbers in one.
  var materialWrites: (made: Int, driven: Int) { (Int(cache?.generation ?? 0), cache?.driven ?? 0) }
  private var rigidPipeline: (any MTLComputePipelineState)?
  public private(set) var rigidDispatches = 0
  private var sceneAS: (any MTLAccelerationStructure)?
  private var batches = [RigidBatch]()
  /// Objects that were found to move against the rest of their body.
  private var loose = Set<UUID>()
  /// The object behind an instance's `userID` plus the geometry that was hit.
  private var tracedParts: (any MTLBuffer)?
  private lazy var hairStore = HairStore(device)
  /// The hair that rays meet, as of the last frame.
  private var tracedHair = [SceneHair]()
  /// Bytes on the GPU of the curves that rays meet.
  public var hairStructureBytes: Int { hairStore.bytes }
  /// The smoke that the air carries, as of this frame, and how bright the light is in it. That is worked out again only when `lighting`
  /// has changed.
  private var airs = [SceneSmoke]()
  private var smokeLights = [SmokeLight]()
  private var smokeSides: (any MTLBuffer)?
  private var lighting: Lighting?
  private struct Lighting: Equatable {
    var airs: [SceneSmoke]
    var objects: [SceneObject]
    var lights: [SceneLight]
    var world: StudioWorld?
    var shadows: Bool
  }
  /// How often the light in the smoke was worked out.
  private(set) var smokeLightings = 0
  /// How many times it was worked out where the light of flames comes from.
  private(set) var flameLightings = 0
  /// How the brightness of their flames is shared out, for those that have any, and the balls that stand for it. Worked out again for other flames.
  private var flares = [Int: FlareLight]()
  private var torches: (any MTLBuffer)?
  private var burning = [SceneSmoke]()
  /// How many instances the scene's acceleration structure holds.
  public private(set) var tracedInstances = 0

  /// The shaders for plain scenes, which also inspect every other scene.
  private var studio: StudioPipelines?
  /// The same shaders with patterns and layers, or with relief too, made when a scene first has one.
  private var richStudio = [StudioVariant: StudioPipelines]()
  /// How surfaces with relief are cut. Changing it cuts them again.
  public var reliefPolicy = ReliefPolicy()
  /// How the objects of the last frame were cut, in the scene's order.
  private var assetKeys = [AssetKey]()
  private var lastView: ReliefView?
  private var reliefPipelines = [any MTLComputePipelineState]()
  /// How many triangles the relief of the last frame has.
  public var reliefTriangles: Int { cache?.reliefFaces ?? 0 }
  /// How much larger than asked those triangles are, so that they stay below `ReliefPolicy.limit`.
  public var reliefGrowth: Float { cache?.reliefGrowth ?? 1 }
  /// Patterned surface points the viewport has already worked out, and what makes them stale.
  private var surfacePoints: (any MTLBuffer)?
  /// The points a frame works out apart from the rest.
  private var newPoints: (any MTLBuffer)?
  private var surfaceGeneration: UInt32 = 0
  /// 1 to 15, one for each frame in turn.
  private var surfaceStamp: UInt32 = 0
  private var denoiser: StudioDenoiser?
  private var failedFXSize: SIMD2<Int>?
  private var selectionPipeline: (any MTLComputePipelineState)?
  private var markPass: MarkPass?
  private var outlinePipelines: (classify: any MTLComputePipelineState, outline: any MTLComputePipelineState)?
  private var picturePipeline: (any MTLComputePipelineState)?
  private var cache: StudioResources?

  /// All objects touching a point or rectangle, nearest first, including occluded surfaces.
  /// Coordinates are local points, y down. Run on the render thread on release only.
  public func selectThrough(scene: RenderScene, camera: OrbitCamera, viewportSize size: SIMD2<Float>,
                            from: SIMD2<Float>, to: SIMD2<Float>, hiding hidden: Set<UUID> = []) throws -> [UUID] {
    guard !scene.objects.isEmpty, size.min() > 0 else { return [] }
    var hidden = hidden.union(scene.hiddenByOperations)
    let (scene, owners) = whole(scene)
    for (id, owner) in owners where hidden.contains(owner) { hidden.insert(id) }
    let low = simd_max(.zero, simd_min(from, to))
    let high = simd_min(size, simd_max(from, to))
    guard (high - low).min() >= 0 else { return [] }
    // Give a collapsed axis a very small footprint to avoid coincident clipping planes.
    let a = (low - 0.001) / size * 2 - 1
    let b = (high + 0.001) / size * 2 - 1
    let rect = try sharedBuffer([SIMD4(a.x, -b.y, b.x, -a.y)], device: device)
    let vp = camera.viewProjection(aspect: size.x / size.y)
    let transforms = try sharedBuffer(scene.objects.map { vp * $0.transform.matrix }, device: device)
    let depths = try sharedBuffer(Array(repeating: UInt32.max, count: scene.objects.count), device: device)
    guard preparation == nil else { throw RenderFailure("Preparing meshlets…") }
    let resources = try (matchesGeometry(scene) && posed(scene) ? cache : nil)
      ?? StudioResources(scene, device, builder: meshletBuilder, store: store, refined: automaticRefinement, policy: reliefPolicy, view: lastView)
    if selectionPipeline == nil {
      let function = MTL4LibraryFunctionDescriptor()
      function.library = defaultLibrary
      function.name = "studio::selectThrough"
      let descriptor = MTL4ComputePipelineDescriptor()
      descriptor.computeFunctionDescriptor = function
      let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
      selectionPipeline = try compiler.makeComputePipelineState(descriptor: descriptor)
    }
    let pipeline = selectionPipeline!
    let slot = slots[Int(sequence % UInt64(slots.count))]
    slot.available.wait()
    slot.begin()
    do { try slot.move(scene.objects, resources, device); resources.bindGeometry(slot); try generateGrid(resources, slot); try deform(scene, resources, slot); _ = try cutRelief(scene, resources, slot); resources.bindGeometry(slot) }
    catch { slot.command.endCommandBuffer(); slot.available.signal(); throw error }
    for (index, buffer) in [transforms, rect, depths].enumerated() {
      slot.use(buffer)
      slot.table.setAddress(buffer.gpuAddress, index: index + 1)
    }
    guard let encoder = slot.command.makeComputeCommandEncoder() else {
      slot.command.endCommandBuffer()
      slot.available.signal()
      throw RenderFailure("Selection encoding failed.")
    }
    encoder.barrier(afterQueueStages: .dispatch, beforeStages: .dispatch)
    encoder.setComputePipelineState(pipeline)
    encoder.setArgumentTable(slot.table)
    encoder.dispatchThreadgroups(threadgroupsPerGrid: MTLSize(width: resources.jobCount, height: 1, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
    encoder.endEncoding()
    slot.residency.commit()
    slot.command.endCommandBuffer()
    let options = MTL4CommitOptions()
    let done = DispatchSemaphore(value: 0)
    let failure = OSAllocatedUnfairLock(initialState: String?.none)
    options.addFeedbackHandler { [slot, pipeline] feedback in
      withExtendedLifetime(pipeline) {}
      let error = feedback.error?.localizedDescription
      failure.withLock { $0 = error }
      slot.available.signal()
      done.signal()
    }
    queue.commit([slot.command], options: options)
    guard done.wait(timeout: .now() + 5) == .success else { throw RenderFailure("Selection timed out.") }
    if let error = failure.withLock({ $0 }) { throw RenderFailure(error) }
    return withExtendedLifetime(depths) {
      let values = depths.contents().assumingMemoryBound(to: UInt32.self)
      return scene.objects.indices.filter { values[$0] != .max && !scene.objects[$0].isStandIn && !hidden.contains(scene.objects[$0].id) }
        .sorted { values[$0] < values[$1] }.map { owners[scene.objects[$0].id] ?? scene.objects[$0].id }
        // An object and what stands on it are one.
        .reduce(into: []) { if owners.isEmpty || !$0.contains($1) { $0.append($1) } }
    }
  }


  /// Whether everything that bends is bent as the last frame showed it.
  private func posed(_ scene: RenderScene) -> Bool {
    scene.objects.allSatisfy { $0.deformation == nil } || lastScene?.objects.map(\.deformation) == scene.objects.map(\.deformation)
  }

  /// The matrices of everything that bends, one object after another.
  private func fillPalette(_ scene: RenderScene, _ cache: StudioResources, _ slot: FrameSlot) throws -> any MTLBuffer {
    let bytes = cache.paletteCount * MemoryLayout<SkinMatrix>.stride
    guard bytes > 0 else { throw RenderFailure("Invalid motion palette") }
    if (slot.palette?.length ?? 0) < bytes { slot.palette = device.makeBuffer(length: bytes, options: .storageModeShared) }
    guard let palette = slot.palette else { throw RenderFailure("Could not allocate skin matrices") }
    var offset = 0
    for object in scene.objects {
      guard let motion = object.deformation else { continue }
      try motion.matrices.withUnsafeBytes { data in
        guard data.count > 0, offset + data.count <= bytes else { throw RenderFailure("Invalid skin matrix range") }
        palette.contents().advanced(by: offset).copyMemory(from: data.baseAddress!, byteCount: data.count)
        offset += data.count
      }
    }
    guard offset == bytes else { throw RenderFailure("Incomplete skin matrix range") }
    return palette
  }

  private var skinPipelines = [any MTLComputePipelineState]()
  public private(set) var deformedVertices = 0
  public private(set) var skinDispatches = 0
  private func deform(_ scene:RenderScene, _ cache:StudioResources, _ slot:FrameSlot) throws {
    guard let inputs=cache.bindings, let groups=cache.movingBatches else {return}
    if skinPipelines.isEmpty {
      let compiler=try device.makeCompiler(descriptor:MTL4CompilerDescriptor())
      skinPipelines=try ["studio::poseSkin","studio::poseBounds","studio::poseWalkers"].map { name in
        let fn=MTL4LibraryFunctionDescriptor()
        fn.library=defaultLibrary
        fn.name=name
        let desc=MTL4ComputePipelineDescriptor()
        desc.computeFunctionDescriptor=fn
        return try compiler.makeComputePipelineState(descriptor:desc)
      }
    }
    slot.skinPipelines=skinPipelines
    let palette=try fillPalette(scene,cache,slot)
    cache.bindGeometry(slot)
    for (i,b) in [inputs,palette,groups].enumerated() {
      slot.use(b);slot.table.setAddress(b.gpuAddress,index:i+1)
    }
    guard let e=slot.command.makeComputeCommandEncoder() else {throw RenderFailure("Skin encoding failed")}
    // One ordered queue owns the dynamic vertex and bounds streams. Serialize
    // across frames before overwriting data still used by rays or rasterization.
    e.barrier(afterQueueStages:[.dispatch,.vertex,.object,.mesh,.fragment,.accelerationStructure],beforeStages:.dispatch)
    if let ranges=cache.walkerBuffer {
      slot.use(ranges)
      e.setComputePipelineState(skinPipelines[2])
      for (k,r) in cache.walkerRanges.enumerated() {
        slot.table.setAddress(ranges.gpuAddress+UInt64(k*16),index:14)
        e.setArgumentTable(slot.table)
        e.dispatchThreads(threadsPerGrid:MTLSize(width:Int(r.y*r.z),height:1,depth:1),threadsPerThreadgroup:MTLSize(width:128,height:1,depth:1))
      }
    }
    for (i,n) in [inputs.length/MemoryLayout<SkinInput>.stride,groups.length/4].enumerated() {
      if i>0 {e.barrier(afterEncoderStages:.dispatch,beforeEncoderStages:.dispatch)}
      e.setComputePipelineState(skinPipelines[i])
      e.setArgumentTable(slot.table)
      e.dispatchThreads(threadsPerGrid:MTLSize(width:n,height:1,depth:1),threadsPerThreadgroup:MTLSize(width:64,height:1,depth:1))
    }
    e.endEncoding()
    skinDispatches=2+cache.walkerRanges.count
  }
  /// Moves the points of every surface with relief that is new, whose height has changed or that bends another way, and
  /// returns those surfaces. What stays the same costs a comparison.
  ///
  /// Relief is cut on the surface at rest. One that bends keeps those points and takes them along after that, so a
  /// face that moves only pays for the second half.
  private func cutRelief(_ scene: RenderScene, _ cache: StudioResources, _ slot: FrameSlot) throws -> Set<AssetKey> {
    reliefDispatches = 0
    guard let cut = cache.cut else { return [] }
    let stale = cache.relief.indices.filter { cache.reliefLooks[$0] != ReliefLook(scene.objects[cache.relief[$0].object]) }
    let bent = cache.relief.indices.filter { i in
      cache.relief[i].bends && (stale.contains(i) || cache.reliefPoses[i] != scene.objects[cache.relief[i].object].deformation)
    }
    let changed = stale + bent.filter { !stale.contains($0) }
    guard !changed.isEmpty else { return [] }
    if reliefPipelines.isEmpty {
      let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
      reliefPipelines = try ["reliefPoints", "reliefBends", "reliefPose", "reliefFaces"].map { name in
        let descriptor = MTL4ComputePipelineDescriptor()
        descriptor.computeFunctionDescriptor = studioFunction(name, defaultLibrary, StudioVariant(.deep, pictured: true))
        return try compiler.makeComputePipelineState(descriptor: descriptor)
      }
    }
    let pictures = try cache.loadPictures(scene, device)
    var jobs = [ReliefJob](), steps = [MaterialStep(code: .zero, data: .zero)]
    for i in changed {
      let asset = cache.relief[i], object = scene.objects[asset.object]
      let relief = object.material.relief!, scale = simd_abs(object.transform.scale), kept = asset.key.relief!.scale
      let program = try relief.program(object.material.graph?.withoutLayers.driven(by: object.driven), pictures)
      jobs.append(ReliefJob(
        base: [UInt32(cut.vertices), UInt32(cut.rests), UInt32(cut.indices), UInt32(cut.remap)],
        more: [UInt32(cut.local), UInt32(cut.batches), UInt32(asset.patches.lowerBound), UInt32(steps.count)],
        scale: SIMD4(scale, scale.x / kept.x),
        height: [program.gain, program.top, relief.depth, relief.level * relief.depth],
        band: [asset.key.relief!.band, 0, 0, 0], program: [program.counts, asset.key.relief!.mapped ? 1 : 0, 0, 0],
        bend: asset.bends ? [cut.still(asset), 1, UInt32(asset.seeds.lowerBound), 0] : .zero))
      steps += program.steps
      cache.reliefLooks[i] = ReliefLook(object)
      cache.reliefPoses[i] = object.deformation
    }
    let uniforms = try sharedBuffer(jobs, device: device), programs = try sharedBuffer(steps, device: device)
    cache.bindGeometry(slot)
    for (i, buffer) in [cut.seeds, cut.triangles].enumerated() {
      slot.use(buffer)
      slot.table.setAddress(buffer.gpuAddress, index: 2 + i)
    }
    for (i, buffer) in [cut.pieces, cut.patches, cut.creases, cut.nearby].enumerated() {
      slot.use(buffer)
      slot.table.setAddress(buffer.gpuAddress, index: 9 + i)
    }
    slot.use(uniforms)
    slot.use(programs)
    slot.table.setAddress(programs.gpuAddress, index: 14)
    cache.bindPictures(slot, 13)
    guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Relief encoding failed.") }
    defer { encoder.endEncoding() }
    // An earlier frame may still trace or draw the points that are about to move.
    encoder.barrier(afterQueueStages: [.dispatch, .vertex, .object, .mesh, .fragment, .accelerationStructure], beforeStages: .dispatch)
    let threads = MTLSize(width: 64, height: 1, depth: 1)
    var first = true
    func run(_ pass: Int, _ which: [Int], _ size: (ReliefAsset) -> Int) {
      guard !which.isEmpty else { return }
      if !first { encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch) }
      first = false
      encoder.setComputePipelineState(reliefPipelines[pass])
      for i in which {
        slot.table.setAddress(uniforms.gpuAddress + UInt64(changed.firstIndex(of: i)! * MemoryLayout<ReliefJob>.stride), index: 1)
        encoder.setArgumentTable(slot.table)
        reliefDispatches += 1
        let grid = MTLSize(width: size(cache.relief[i]), height: 1, depth: 1)
        // Points come in groups, one for each patch.
        if pass == 0 || pass == 2 {
          encoder.dispatchThreadgroups(threadgroupsPerGrid: grid, threadsPerThreadgroup: threads)
        } else {
          encoder.dispatchThreads(threadsPerGrid: grid, threadsPerThreadgroup: threads)
        }
      }
    }
    run(0, stale) { $0.patches.count }
    if !bent.isEmpty, let bends = cut.bends, let frames = cut.frames {
      let palette = try fillPalette(scene, cache, slot)
      for (buffer, index) in [(frames, 11), (bends, 12), (palette, 14)] {
        slot.use(buffer)
        slot.table.setAddress(buffer.gpuAddress, index: index)
      }
      run(1, bent) { $0.seeds.count }
      run(2, bent) { $0.patches.count }
    }
    run(3, changed) { $0.patches.count }
    return Set(changed.map { cache.relief[$0].key })
  }

  private var fluidPipelines = [any MTLComputePipelineState]()
  /// Puts the triangles of water that has changed among those of the scene, and returns whose they are.
  private func pour(_ scene: RenderScene, _ cache: StudioResources, _ slot: FrameSlot) throws -> Set<AssetKey> {
    let changed = cache.fluids.filter { cache.poured[$0.key] !== scene.objects[$0.object].fluid?.mesh }
    guard !changed.isEmpty else { return [] }
    if fluidPipelines.isEmpty {
      let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
      fluidPipelines = try ["studio::pourPoints", "studio::pourFaces"].map { name in
        let function = MTL4LibraryFunctionDescriptor()
        (function.library, function.name) = (defaultLibrary, name)
        let descriptor = MTL4ComputePipelineDescriptor()
        descriptor.computeFunctionDescriptor = function
        return try compiler.makeComputePipelineState(descriptor: descriptor)
      }
    }
    let places = try sharedBuffer(changed.map { SIMD4(UInt32(cache.fluidStart + $0.points.lowerBound), UInt32(cache.spans[$0.key]!.lowerBound), 0, 0) }, device: device)
    cache.bindGeometry(slot)
    slot.use(places)
    guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Water encoding failed.") }
    defer { encoder.endEncoding() }
    // An earlier frame may still trace the triangles that are about to go.
    encoder.barrier(afterQueueStages: [.dispatch, .vertex, .object, .mesh, .fragment, .accelerationStructure], beforeStages: .dispatch)
    for (i, fluid) in changed.enumerated() {
      let mesh = scene.objects[fluid.object].fluid!.mesh
      for (index, buffer) in [(1, places), (2, mesh.vertices), (3, mesh.indices)] {
        slot.use(buffer)
        slot.table.setAddress(buffer.gpuAddress + (index == 1 ? UInt64(16 * i) : 0), index: index)
      }
      for (pipeline, count) in zip(fluidPipelines, [mesh.vertexCount, 3 * mesh.triangleCount]) {
        encoder.setComputePipelineState(pipeline)
        encoder.setArgumentTable(slot.table)
        encoder.dispatchThreads(threadsPerGrid: MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
      }
      cache.poured[fluid.key] = mesh
      cache.fluidFaces[fluid.key] = mesh.triangleCount
    }
    return Set(changed.map(\.key))
  }

  /// The points and triangles of a surface with relief as the last frame placed them, in the object's
  /// own space. Only for after the frame event signals.
  func cutSurface(_ object: UUID) -> (points: [SIMD3<Float>], normals: [SIMD3<Float>], uv: [SIMD2<Float>], indices: [UInt32])? {
    guard let cache, let asset = cache.relief.first(where: { $0.key.relief?.object == object }), let span = cache.spans[asset.key] else { return nil }
    let vertices = cache.vertices.contents().assumingMemoryBound(to: StudioVertex.self)
    let indices = Array(UnsafeBufferPointer(start: cache.indices.contents().assumingMemoryBound(to: UInt32.self) + span.lowerBound, count: span.count))
    guard let first = indices.min(), let last = indices.max() else { return nil }
    let range = Int(first)...Int(last)
    return (range.map { SIMD3(vertices[$0].p.x, vertices[$0].p.y, vertices[$0].p.z) },
            range.map { SIMD3(vertices[$0].n.x, vertices[$0].n.y, vertices[$0].n.z) },
            range.map { [vertices[$0].p.w, vertices[$0].n.w] }, indices.map { $0 - first })
  }

  // Only tests call this after the frame event signals.
  func posedVertexForTest(_ i:Int) -> SIMD4<Float>? {
    guard let cache,let inputs=cache.bindings,i>=0,i<inputs.length/MemoryLayout<SkinInput>.stride else {return nil}
    let slot=inputs.contents().assumingMemoryBound(to:SkinInput.self)[i].vertex
    return cache.vertices.contents().assumingMemoryBound(to:StudioVertex.self)[Int(slot)].p
  }


  private var gridPipeline: (any MTLComputePipelineState)?
  // Generate all regular grids once per geometry upload, and once more for a frame that has places of its own. Explicit point arrays share the same buffer.
  private func generateGrid(_ resources: StudioResources, _ slot: FrameSlot) throws {
    guard slot.needsGrids(resources), let specs = resources.gridSpecs else { return }
    if gridPipeline == nil {
      let fn = MTL4LibraryFunctionDescriptor()
      fn.library = defaultLibrary
      fn.name = "studio::generateGrid"
      let descriptor = MTL4ComputePipelineDescriptor()
      descriptor.computeFunctionDescriptor = fn
      let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
      gridPipeline = try compiler.makeComputePipelineState(descriptor: descriptor)
    }
    slot.use(specs)
    slot.table.setAddress(specs.gpuAddress, index: 14)
    guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Grid encoding failed.") }
    encoder.setComputePipelineState(gridPipeline!)
    encoder.setArgumentTable(slot.table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: resources.turnedStart, height: 1, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
    encoder.endEncoding()
  }

  /// How often the tree over all instances has only been stretched to where copies went since it was made. The further they get from there the slower rays find them, so now and then it is made anew,
  /// which takes about half a millisecond for 10,000 of them.
  private var stretches = 0
  private static let mostStretches = 16
  private var lastScene: RenderScene?
  /// What is on the GPU of the marks of each vehicle in the scene.
  private var skids = [SkidStore]()
  private static let mostTrails = 8
  /// The picture of the sky, ready for what is no mirror, and how often one was made so.
  private var skylight: Skylight?
  private var skylightPipelines: Skylight.Pipelines?
  private(set) var skylights = 0
  private var lastCamera: OrbitCamera?
  private var lastSettings: StudioSettings?
  private var lastSize = SIMD2<Int>.zero
  public private(set) var sampleCount = 0
  /// How many quarters of the picture have worked out what they mirror since anything changed. The first
  /// picture and a change after a frame without one do all at once, a moving picture one a frame.
  private var mirrorTurns = 4, mirrorRested = true, changing = false
  /// The patterns in the viewport's reflections are not complete yet: up to three more frames of the
  /// same picture finish them. Draw those once nothing moves.
  public private(set) var isSettling = false
  public private(set) var linearBuffer: (any MTLBuffer)?
  /// Submitted meshlet instances before frustum culling.
  public var meshletCount: Int { backend == "mesh" ? cache?.jobCount ?? 0 : 0 }
  public private(set) var backend = "classic"
  public private(set) var fallbackReason: String?
  public var lastGPUTimeMilliseconds: Double? { timing.withLock { $0.milliseconds } }

  /// Why the GPU was stopped at something that this renderer drew, as macOS does now and then (docs/GPUStops.md); nil while all is well. The renderer
  /// draws nothing any more after that: begin the picture again with another one.
  public var stopReason: String? { timing.withLock { $0.error } }

  /// Called on Metal's completion thread, once, when that happens. No GPU duration comes for what was stopped.
  public var onStop: (@Sendable () -> Void)? {
    get { timing.withLock { $0.stopped } }
    set { timing.withLock { $0.stopped = newValue } }
  }

  /// For tests: as if the GPU had been stopped at what was drawn last.
  func stop() { timing.withLock { $0.stop("The GPU was stopped.") }?() }

  /// Waits until all that was drawn is there. Throws when the GPU stopped any of it, which `render` only tells about earlier pictures.
  public func finish() throws {
    for slot in slots { slot.available.wait() }
    for slot in slots { slot.available.signal() }
    if let stopReason { throw RenderFailure(stopReason) }
  }

  /// Called on Metal's completion thread when a GPU duration is available.
  public var onGPUTime: (@Sendable (Double) -> Void)? {
    get { timing.withLock { $0.handler } }
    set { timing.withLock { $0.handler = newValue } }
  }

  /// From so many groups of triangles on that are copies with a turn of their own, rays find what shows of a scene: that is faster than
  /// to draw triangles as small as a pixel.
  @_spi(MeshletTesting) public var crowd = 20_000

  // Test-only readback. Consume after the frame's ready event, before reusing its slot.
  @_spi(MeshletTesting) public var storeDepthForComparison = false
  @_spi(MeshletTesting) public private(set) var comparisonDepth: (any MTLTexture)?
  private var profilingMeshlets = false
  private var visibilityBuffer: (any MTLBuffer)?

  /// Blocks for a separate instrumented frame. Timed frames never bind a readback buffer.
  @_spi(MeshletTesting) public func profileVisibility(
    scene: RenderScene, camera: OrbitCamera, culling: Bool, size: SIMD2<Int>
  ) throws -> (groups: Int, triangles: Int) {
    profilingMeshlets = true
    defer {
      profilingMeshlets = false
      visibilityBuffer = nil
    }
    var draw = SceneDrawOptions(shading: .meshlets, grid: false)
    draw.studio.mode = .realtime
    draw.studio.culling = culling
    let frame = try render(scene: scene, camera: camera, selected: nil, options: draw, pixelSize: size)
    guard let buffer = visibilityBuffer, let ready = frame.readyEvent,
          ready.wait(untilSignaledValue: frame.readyValue, timeoutMS: 30_000) else {
      throw RenderFailure("No meshlet visibility results.")
    }
    let values = buffer.contents().assumingMemoryBound(to: UInt32.self)
    var groups = 0, triangles = 0
    for i in 0..<meshletCount where values[i] > 0 {
      groups += 1
      triangles += Int(values[i])
    }
    return (groups, triangles)
  }

  @_spi(MeshletTesting) public func meshletMetrics() -> [String: Double] {
    cache?.metrics() ?? [:]
  }

  /// Opt in to deferred preparation for large imports. The callback fires off the
  /// drawing thread. Request one redraw there via the viewport's executor.
  public var onGeometryReady: (@Sendable () -> Void)?
  public var isPreparingGeometry: Bool { preparation != nil }
  /// Builder for the installed streams. Refinement never blocks rendering or picking.
  public var meshletBuilderName: String { cache?.streams.builder.rawValue ?? "none" }
  public var isRefiningMeshlets: Bool { refinement != nil }

  private var preparation: GeometryPreparation?
  /// The geometry that could not be made, and why: nobody tries it again for every picture.
  private var failure: (of: GeometryPreparation, error: any Error)? { didSet { geometryFailures += failure == nil ? 0 : 1 } }
  /// Internal for tests.
  private(set) var geometryFailures = 0
  private var automaticRefinement = false
  private var refinement: MeshletRefinement?
  private let refinementQueue = DispatchQueue(label: "renderer.meshlets.refine", qos: .utility)
  private let geometryQueue = DispatchQueue(label: "renderer.meshlets", qos: .userInitiated)

  /// Call on the render thread before drawing a changed scene. While this returns
  /// false the existing frame remains valid. Synchronous consumers can skip it.
  /// `hidden` as it will be drawn: water that is hidden has no triangles.
  public func prepareGeometry(scene: RenderScene, hidden: Set<UUID> = []) -> Bool {
    // Drops are made when a picture is drawn. Here only how much room they have counts.
    var scene = scene
    scene.water += scene.rain.compactMap { rains.last(of: $0, on: device) }
    scene.rain = []
    scene = whole(scene, but: hidden.union(scene.hiddenByOperations)).scene
    if refinement != nil && !matchesGeometry(scene) {
      refinement = nil
      // An undo may restore this cache before the replacement finishes.
      cache?.attemptedRefinement = false
    }
    guard let ready = onGeometryReady, cache == nil || !matchesGeometry(scene), failure?.of.matches(scene) != true else {
      preparation = nil
      return true
    }
    if let preparation, preparation.matches(scene) {
      return preparation.result.withLock { $0 != nil }
    }
    guard scene.objects.contains(where: { $0.material.relief != nil || ($0.mesh?.copies?.count ?? 0) >= 10_000 || ($0.deformation?.walkers ?? 1) > 300 })
            || unsorted(scene) >= 900_000 else {
      preparation = nil
      return true
    }
    let job = GeometryPreparation(scene, reliefPolicy, lastView)
    preparation = job
    geometryQueue.async { [weak job, builder = meshletBuilder, store, refined = automaticRefinement, objects = scene.objects, policy = reliefPolicy, view = lastView] in
      guard job != nil else { return }
      let start = DispatchTime.now().uptimeNanoseconds
      let built = Result {
        try StudioGeometry(objects, builder: builder, store: store, refined: refined, policy: policy, view: view, cancelled: { job == nil })
      }
      guard let job else { return } // A newer topology superseded this work.
      let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
      job.result.withLock { $0 = (built, elapsed) }
      ready()
    }
    return false
  }

  /// How many corners of the scene's meshes are still to be sorted, about 10 ms for 900,000. The ones that were sorted before only
  /// have to be joined: then a drag on one object shows at every step, whatever else is there.
  private func unsorted(_ scene: RenderScene) -> Int {
    var seen = Set<UUID>()
    return scene.objects.reduce(0) { sum, object in
      guard let mesh = object.mesh, seen.insert(mesh.id).inserted else { return sum }
      let name = mesh.id.uuidString
      let isKept = store.parts.find(.init(name, .shape)) != nil || store.parts.find(.init(name, meshletBuilder)) != nil
      return isKept ? sum : sum + mesh.indices.count
    }
  }

  // Debounce topology edits. Only a live ticket holds the geometry snapshot. An old
  // worker can finish, but cannot publish into a new topology or stall its Morton build.
  private func refine(_ scene: RenderScene, _ resources: StudioResources) {
    resources.attemptedRefinement = true
    // Cut surfaces bring their own meshlets, whose places a second partition would move.
    guard automaticRefinement, resources.cut == nil, resources.streams.builder != .shape, let ready = onGeometryReady,
          scene.objects.contains(where: { ($0.mesh?.indices.count ?? 0) > 3 }) else { return }
    let job = MeshletRefinement(objects: scene.objects)
    refinement = job
    refinementQueue.asyncAfter(deadline: .now() + .milliseconds(350)) { [weak job, device, store] in
      guard let objects = job?.objects else { return }
      let start = DispatchTime.now().uptimeNanoseconds
      let built = Result {
        let data = try StudioGeometry(objects, builder: .shape, store: store, cancelled: { job == nil })
        guard job != nil else { throw CancellationError() }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        return try MeshletStreams(data, device, elapsed: elapsed)
      }
      guard let job else { return }
      job.result.withLock { $0 = built }
      ready()
    }
  }

  /// FrameSlot retains every buffer used by an in-flight draw. Only replace the
  /// partition streams. Keep vertices, source indices, placements, materials and AS.
  private func installRefinement(_ resources: StudioResources) -> Bool {
    guard let job = refinement, let result = job.result.withLock({ $0 }) else { return false }
    refinement = nil
    // A duplicated asset can exceed the job budget after splitting into smaller
    // patches. A failed optional refinement must leave the Morton frame usable.
    guard case .success(let streams) = result else { return false }
    resources.streams = streams
    return true
  }

  /// The drops of the rain in the last pictures.
  private var rains = RainStore()
  /// How much room the triangles of each water have.
  private var rooms = [UUID: FluidRoom.Size]()
  /// The scene with its copies and its water as objects of their own.
  private func whole(_ scene: RenderScene, but hidden: Set<UUID> = []) -> (scene: RenderScene, owners: [UUID: UUID]) {
    guard !scene.water.isEmpty else {
      rooms = [:]
      return scene.withCopies()
    }
    var (whole, owners) = scene.withCopies(), known = [UUID: FluidRoom.Size]()
    for water in scene.water where !hidden.contains(water.id) {
      for (object, mesh) in water.objects() where mesh.triangleCount > 0 {
        var object = object
        let size = FluidRoom.Size.fitting(mesh, rooms[object.id], isFine: water.isFine)
        object.fluid = FluidRoom(size: size, mesh: mesh)
        known[object.id] = size
        owners[object.id] = water.id
        whole.objects.append(object)
      }
    }
    rooms = known
    return (whole, owners)
  }

  private func matchesGeometry(_ scene: RenderScene) -> Bool {
    scene.objects.count == geometry.count && zip(scene.objects, geometry).allSatisfy {
      $0.id == $1.id && AssetKey($0, reliefPolicy, lastView) == $1.shape
    }
  }

  private func makeResources(_ scene: RenderScene) throws -> StudioResources {
    if let failure, failure.of.matches(scene) { throw failure.error }
    failure = nil
    if let preparation, preparation.matches(scene) {
      guard let (result, elapsed) = preparation.result.withLock({ $0 }) else {
        throw RenderFailure("Preparing meshlets…")
      }
      self.preparation = nil
      do {
        return try StudioResources(result.get(), device, elapsed: elapsed)
      } catch {
        failure = (preparation, error)
        throw error
      }
    }
    preparation = nil
    do {
      return try StudioResources(scene, device, builder: meshletBuilder, store: store, refined: automaticRefinement, policy: reliefPolicy, view: lastView)
    } catch {
      failure = (GeometryPreparation(scene, reliefPolicy, lastView), error)
      throw error
    }
  }

  private let meshletBuilder: MeshletBuilder
  /// The sorted meshes of the last scene. Internal for tests.
  let store = GeometryStore()

  public convenience init(device: any MTLDevice) throws {
    try self.init(device: device, meshletBuilder: .production)
    automaticRefinement = true
  }

  @_spi(MeshletTesting) public init(device: any MTLDevice, meshletBuilder: MeshletBuilder) throws {
    self.meshletBuilder = meshletBuilder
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
    let meshes = PrimitiveMeshes.shared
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
    primaryIDs: Set<UUID> = [], options: SceneDrawOptions = SceneDrawOptions(), pixelSize: SIMD2<Int>
  ) throws -> ViewportFrame {
    guard pixelSize.min() > 0, pixelSize.max() <= 16384 else {
      throw RenderFailure("Viewport dimensions must be between 1 and 16384 pixels.")
    }
    if let error = timing.withLock({ $0.error }) { throw RenderFailure(error) }
    refreshPipeline()
    airs = options.shading == .lit && !scene.smoke.isEmpty ? Array(scene.smoke.lazy.filter { !options.hidden.contains($0.id) }.prefix(Self.mostAirs)) : []
    var options = options, scene = scene
    if scene.objects.isEmpty, !airs.isEmpty || !scene.water.isEmpty || !scene.rain.isEmpty {
      scene.objects = [Self.nothing]
      options.hidden.insert(Self.nothing.id)
    }
    // Hair is hidden with what it grows on.
    var bald = options.hidden
    for object in scene.objects { if let groom = object.groom, options.hidden.contains(groom.on) { bald.insert(object.id) } }
    // So is water with its effect, and copies with what they stand on: with what was hidden, not with what only stands for something else.
    let concealed = options.hidden.union(scene.hiddenByOperations)
    // An effect shows what it makes and hair itself, not the shape that stands for them.
    for object in scene.objects where object.isStandIn { options.hidden.insert(object.id) }
    options.hidden.formUnion(scene.hiddenByOperations)
    // Before the copies are made: they have lamps too.
    if scene.hasOtherLamps { scene.lights = scene.drawnLights(around: camera.target).lights }
    // Copies are selected and pointed at with the object they stand on too.
    let owners: [UUID: UUID]
    scene.water = try rains.water(scene, camera, aspect: Float(pixelSize.x) / Float(pixelSize.y), live: options.studio.mode != .pathTraced, on: device)
    scene.rain = []
    (scene, owners) = whole(scene, but: concealed)
    var (selectedIDs, primaryIDs, hoveredIDs) = (selectedIDs, primaryIDs, hovered.map { [$0] as Set } ?? [])
    for (id, owner) in owners {
      if concealed.contains(owner) { options.hidden.insert(id) }
      if selectedIDs.contains(owner) || owner == selected { selectedIDs.insert(id) }
      if primaryIDs.contains(owner) || owner == selected { primaryIDs.insert(id) }
      if owner == hovered { hoveredIDs.insert(id) }
    }
    let slot = slots[Int(sequence % UInt64(slots.count))]
    slot.available.wait()
    slot.begin()
    slot.airs = airs.map(\.volume)
    var submitted = false
    defer {
      if !submitted {
        slot.command.endCommandBuffer()
        slot.available.signal()
        // It may have been made in this frame, which nobody will see.
        skylight = nil
      }
    }
    let color = try texture(.rgba8Unorm, pixelSize, device: device)
    if slot.depth?.width != pixelSize.x || slot.depth?.height != pixelSize.y {
      slot.depth = try texture(.depth32Float, pixelSize, device: device)
    }
    slot.use(color)
    slot.use(slot.depth!)
    slot.use(vertices)
    let aspect = Float(pixelSize.x) / Float(pixelSize.y)
    lastView = reliefPolicy.followsCamera && scene.objects.contains(where: { $0.material.relief != nil })
      ? ReliefView(eye: camera.position, viewProjection: camera.viewProjection(aspect: aspect),
                   pixel: pixelFootprint(camera.sightlines(aspect: aspect), height: pixelSize.y)) : nil
    let blending = options.blends && options.studio.mode == .pathTraced
    let keys = scene.objects.enumerated().map { i, object in
      var shape = AssetKey(object, reliefPolicy, lastView)
      // A picture made of several moments keeps the relief that was cut for the first of them.
      if blending, shape.relief != nil, i < geometry.count, geometry[i].id == object.id, geometry[i].shape.isMoved(to: shape) { shape = geometry[i].shape }
      return GeometryKey(id: object.id, shape: shape, transform: object.transform, moves: object.mesh?.moves)
    }
    assetKeys = keys.map(\.shape)
    let topologyChanged = keys.count != geometry.count || !zip(keys,geometry).allSatisfy { $0.shape == $1.shape && $0.id == $1.id }
    let hiddenChanged = options.hidden != lastHidden
    let nothing = keys.allSatisfy { options.hidden.contains($0.id) }
    // Only the path tracer meets hair with rays.
    let hairs = options.shading == .lit && options.studio.mode == .pathTraced
      ? Array(scene.hair.lazy.filter { !bald.contains($0.id) }.prefix(HairStore.most)) : []
    let hairMoved = hairs.count != tracedHair.count || !zip(hairs, tracedHair).allSatisfy { $0.strands == $1.strands && $0.place == $1.place }
    let picture = options.shading.inspection ? nil : options.picture
    // Under a picture from elsewhere the outline still needs the tree that rays meet.
    let active = !keys.isEmpty && (picture != nil || options.shading.inspection || options.studio.mode != .classic || scene.needsStudio)
    if options.shading != .lit || !options.studio.denoise || options.studio.mode != .pathTraced || denoiser?.size != pixelSize {
      denoiser = nil
    }
    if topologyChanged {
      cache = nil
      refinement = nil
    }
    var refined = false
    isSettling = false
    if active {
      if studio == nil { studio = try StudioPipelines(device, defaultLibrary) }
      if cache == nil { cache = try makeResources(scene); geometryBuilds += 1 }
      if let cache {
        if refinement != nil { refined = installRefinement(cache) }
        if !cache.attemptedRefinement { refine(scene, cache) }
        try slot.move(scene.objects, cache, device)
      }
    }
    rigidDispatches=0
    skinDispatches=0
    deformedVertices=(cache?.bindings?.length ?? 0)/MemoryLayout<SkinInput>.stride+(cache?.walkerVertices ?? 0)
    let posed=(cache?.paletteCount ?? 0)>0 && (topologyChanged || lastScene?.objects.map(\.deformation) != scene.objects.map(\.deformation))
    // New batches need current skin bounds, even when the pose itself is unchanged.
    if posed || (refined && deformedVertices > 0), let cache { try deform(scene, cache, slot) }
    let recut = active ? try cache.map { cache in try timed("relief") { try cutRelief(scene, cache, slot) } } ?? [] : []
    let poured = active ? try cache.map { cache in try pour(scene, cache, slot) } ?? [] : []
    var settings = options.studio
    settings.exposure = 0
    settings.tone = .classic
    let blends = blending && !topologyChanged && !posed && lastScene != nil
    if options.shading != .lit || !active || settings != lastSettings || (!blends && (lastScene?.looksSame(as: scene) != true || lastCamera != camera || hairMoved)) || hiddenChanged || lastSize != pixelSize {
      sampleCount = 0
      mirrorRested = !changing
      mirrorTurns = 0
      changing = true
      if options.shading != .lit || lastSize != pixelSize || options.studio.mode != .pathTraced { linearBuffer = nil }
    } else { changing = false }
    // Dirt gathers where objects meet, so it is found again when one moves. Parts that move on their
    // assembly's joints, and bodies in a simulation, carry theirs along.
    if topologyChanged || hiddenChanged { surfaceGeneration &+= 1 } else if surfacePoints != nil, let last = lastScene, last.objects.count == scene.objects.count {
      let moved = scene.objects.withUnsafeBufferPointer { now in
        last.objects.withUnsafeBufferPointer { old in
          now.indices.contains { now[$0].body == nil && now[$0].physics == nil && now[$0].transform != old[$0].transform }
        }
      }
      if moved { surfaceGeneration &+= 1 }
    }
    if active { lastScene = scene; lastCamera = camera; lastSize = pixelSize; lastSettings = settings }
    var meshes = primitiveAS
    if topologyChanged {
      let live = Set(keys.map(\.shape))
      meshes = meshes.filter { live.contains($0.key) }
    }
    var top = sceneAS
    var batches = self.batches
    if !recut.isEmpty {
      meshes = meshes.filter { !recut.contains($0.key) }
      batches.removeAll { $0.shapes.contains(where: recut.contains) }
      top = nil
    }
    if !poured.isEmpty {
      meshes = meshes.filter { !poured.contains($0.key) }
      top = nil
    }
    if posed && options.shading.inspection { meshes=meshes.filter{$0.key.moving == nil} }
    if keys != geometry || top == nil || posed || hiddenChanged || hairMoved || lastRigidPose != scene.rigidPose {
      lighting = nil
      if (nothing && hairs.isEmpty && airs.isEmpty) || options.shading.inspection {
        top = nil
      } else {
        guard let encoder = slot.command.makeComputeCommandEncoder() else {
          throw RenderFailure("Metal could not encode scene acceleration structures.")
        }
        defer { encoder.endEncoding() }
        // A refit may consume a structure built by an earlier frame on this queue.
        encoder.barrier(afterQueueStages: [.dispatch,.accelerationStructure], beforeStages: .accelerationStructure)
        let sameTopology = keys.count == geometry.count && zip(keys, geometry).allSatisfy {
          $0.0.id == $0.1.id && $0.0.shape == $0.1.shape
        }
        let batchesChanged = try updateBatches(&batches, keys, scene, hidden: options.hidden, changed: !sameTopology || top == nil || hiddenChanged, encoder: encoder, slot: slot)
        let batched = Set(batches.flatMap(\.members))
        // Rigid playback writes the place of every object, so there the hidden ones keep an entry no ray meets.
        // Smoke alone needs something for its rays to miss, too.
        let present = scene.rigidPose != nil || (nothing && hairs.isEmpty)
        let absent = present ? [] : options.hidden
        let single = Set(keys.indices.lazy.filter { !batched.contains($0) && !absent.contains(keys[$0].id) }.map { keys[$0].shape })
        // A bending mesh may have moved while it was hidden.
        for shape in single where meshes[shape] == nil || ((posed || hiddenChanged) && shape.moving != nil) {
          // Refit of the indexed, GPU-skinned stream can leave stale triangle
          // bounds after a bend. Rebuild only moving meshes and their instance
          // table. Rigid-only changes still take the cheaper instance refit.
          meshes[shape] = try buildMesh(shape, encoder: encoder, slot: slot)
        }
        for (strands, descriptor, buffers) in try hairStore.missing(hairs) {
          for buffer in buffers { slot.use(buffer) }
          hairStore.keep(strands, try encodeStructure(descriptor, source: nil, encoder: encoder, slot: slot))
        }
        encoder.barrier(afterEncoderStages: .accelerationStructure, beforeEncoderStages: .accelerationStructure)
        var source = sameTopology && !posed && poured.isEmpty && !batchesChanged && !hiddenChanged && !hairMoved ? sceneAS : nil
        if source != nil, zip(keys, geometry).contains(where: { $0.moves != $1.moves }) {
          stretches += 1
          if stretches >= Self.mostStretches { source = nil }
        }
        if source == nil { stretches = 0 }
        top = try buildInstances(keys, objects: scene.objects, rigid:scene.rigidPose, meshes: meshes, batches: batches, batched: batched, hair: hairs,
                                 hidden: options.hidden, present: present, source: source, encoder: encoder, slot: slot)
      }
    }
    tracedHair = hairs
    for hair in hairs { if let structure = hairStore.structure(hair.strands) { slot.use(structure) } }
    slot.hair = hairs.map(\.strands)
    for mesh in meshes.values { slot.use(mesh) }
    if let top { slot.use(top) }
    if let tracedParts {
      for batch in batches { slot.use(batch.structure) }
      slot.use(tracedParts)
      slot.table.setAddress(tracedParts.gpuAddress, index: 15)
    }
    backend = "classic"
    fallbackReason = nil
    if let picture {
      try show(picture, color: color, slot: slot)
      // What comes after it is drawn from the beginning.
      (sampleCount, lastSettings, backend) = (0, nil, "picture")
    } else {
      try draw(scene: scene, camera: camera, selected: selected, selectedIDs: selectedIDs, hovered: hoveredIDs, options: options, top: top, color: color, slot: slot)
    }
    if let style = options.selection, let top, !options.shading.inspection {
      try drawOutline(scene: scene, camera: camera, selected: selected, primaryIDs: primaryIDs, selectedIDs: selectedIDs,
                      hovered: hoveredIDs, style: style, top: top, color: color, slot: slot)
    }
    if picture == nil, let marks = options.marks, let depth = slot.depth {
      if markPass == nil { markPass = try MarkPass(device, defaultLibrary) }
      try markPass!.draw(marks, camera: camera, color: color, depth: depth, command: slot.command, table: slot.table) { slot.use($0) }
    }

    slot.residency.commit()
    slot.command.endCommandBuffer()
    let commit = MTL4CommitOptions()
    let timing = self.timing
    commit.addFeedbackHandler { [slot, pipeline, depthState, studio, richStudio, reliefPipelines, denoiser, markPass, skylightPipelines, picturePipeline] feedback in
      // Metal 4 command buffers do not retain referenced objects.
      withExtendedLifetime((pipeline, depthState, studio, richStudio, reliefPipelines, denoiser, markPass, skylightPipelines, picturePipeline)) {}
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
      let failure = feedback.error.map { whyStopped($0) }
      let callback = timing.withLock { state -> (@Sendable () -> Void)? in
        if let failure { return state.stop(failure) }
        guard elapsed > 0 else { return nil }
        state.milliseconds = elapsed
        guard let handler = state.handler else { return nil }
        return { handler(elapsed) }
      }
      slot.available.signal()
      callback?()
    }
    for air in airs { if let ready = air.volume.ready { queue.waitForEvent(ready.event, value: ready.value) } }
    queue.commit([slot.command], options: commit)
    sequence += 1
    queue.signalEvent(event, value: sequence)
    if active, let cache { slot.gridsAreMade(cache) }
    submitted = true
    primitiveAS = meshes
    self.batches = batches
    lastRigidPose = scene.rigidPose
    lastHidden = options.hidden
    geometry = keys
    sceneAS = top
    return ViewportFrame(texture: color, readyEvent: event, readyValue: sequence)
  }

  private func triangles(_ shape: AssetKey, slot: FrameSlot) throws -> MTL4AccelerationStructureTriangleGeometryDescriptor {
    let geometry = MTL4AccelerationStructureTriangleGeometryDescriptor()
    let stride = MemoryLayout<MeshVertex>.stride
    if shape.relief == nil, let span = spans[shape.shape] {
      geometry.vertexBuffer = bufferRange(vertices, offset: span.lowerBound * stride)
      geometry.vertexStride = stride
      geometry.triangleCount = span.count / 3
    } else if let cache, let span = cache.spans[shape] {
      slot.use(cache.vertices); slot.use(cache.indices)
      geometry.vertexBuffer = bufferRange(cache.vertices)
      geometry.vertexStride = MemoryLayout<StudioVertex>.stride
      geometry.indexType = .uint32
      geometry.indexBuffer = bufferRange(cache.indices, offset: span.lowerBound * 4)
      geometry.triangleCount = cache.fluidFaces[shape] ?? span.count / 3
    } else { throw StudioError.invalid("Missing triangle buffers.") }
    geometry.vertexFormat = .float3
    geometry.opaque = true
    return geometry
  }

  private func buildMesh(_ shape: AssetKey, encoder: any MTL4ComputeCommandEncoder, slot: FrameSlot) throws
    -> any MTLAccelerationStructure {
    let descriptor = MTL4PrimitiveAccelerationStructureDescriptor()
    descriptor.geometryDescriptors = [try triangles(shape, slot: slot)]
    // Another picture has another one.
    if shape.fluid != nil { descriptor.usage = .preferFastBuild }
    return try encodeStructure(descriptor, source: nil, encoder: encoder, slot: slot)
  }

  /// Puts the small rigid objects of each body into one structure. Every ray that crosses a crowd of long
  /// parts, such as a wheel's spokes, would otherwise enter each part's box in turn. Returns whether any
  /// batch is new or gone, which rules out a refit of the instances.
  private func updateBatches(
    _ batches: inout [RigidBatch], _ keys: [GeometryKey], _ scene: RenderScene, hidden: Set<UUID>, changed: Bool,
    encoder: any MTL4ComputeCommandEncoder, slot: FrameSlot
  ) throws -> Bool {
    // Rigid playback writes each object's place on the GPU.
    guard scene.rigidPose == nil else {
      defer { batches = [] }
      return !batches.isEmpty
    }
    /// The members that are not where the batch has them.
    func astray(_ members: [Int], _ locals: [simd_float4x4]) -> [Int] {
      let first = keys[members[0]].transform.matrix
      return zip(members, locals).compactMap { index, local in
        let a = first * local, b = keys[index].transform.matrix
        let size = max(simd_length(b.columns.0), simd_length(b.columns.1), simd_length(b.columns.2), 1e-6)
        let turned = (0..<3).allSatisfy { simd_distance(a[$0], b[$0]) < 1e-3 * size }
        // Transforms keep Euler angles, which are only good to about 3e-4 near a quarter turn.
        let apart = simd_distance(b.columns.3, first.columns.3)
        return turned && simd_distance(a.columns.3, b.columns.3) < 1e-5 * max(1, simd_length(b.columns.3)) + 5e-4 * apart ? nil : index
      }
    }
    if !changed {
      var strays = [Int]()
      for batch in batches { strays += astray(batch.members, batch.locals) }
      if strays.isEmpty { return false }
      for index in strays { loose.insert(keys[index].id) }
    } else {
      loose.formIntersection(keys.map(\.id))
    }
    var bodies = [SceneBody: [Int]](), order = [SceneBody]()
    for (index, object) in scene.objects.enumerated() {
      guard let body = object.body, keys[index].shape.moving == nil, object.mesh?.copies == nil, !loose.contains(object.id),
            !hidden.contains(object.id)
      else { continue }
      if bodies[body] == nil { order.append(body) }
      bodies[body, default: []].append(index)
    }
    // A mesh in a batch is stored again for each member, so big ones stay on their own.
    let mostTriangles = 65_536, mostInBatch = 1_048_576
    var next = [RigidBatch]()
    for body in order {
      var parts = [[Int]](), size = mostInBatch
      for index in bodies[body]! {
        let shape = keys[index].shape
        guard let span = shape.relief == nil ? spans[shape.shape] ?? cache?.spans[shape] : cache?.spans[shape], span.count / 3 <= mostTriangles else { continue }
        if size + span.count / 3 > mostInBatch { parts.append([]); size = 0 }
        parts[parts.count - 1].append(index)
        size += span.count / 3
      }
      for members in parts where members.count > 1 {
        let ids = members.map { keys[$0].id }, shapes = members.map { keys[$0].shape }
        if var same = batches.first(where: { $0.ids == ids && $0.shapes == shapes }), astray(members, same.locals).isEmpty {
          same.members = members
          next.append(same)
          continue
        }
        let first = keys[members[0]].transform.matrix.inverse
        let locals = members.map { first * keys[$0].transform.matrix }
        let places = try sharedBuffer(locals.map { m -> MTLPackedFloat4x3 in
          func pack(_ v: SIMD4<Float>) -> MTLPackedFloat3 {
            var result = MTLPackedFloat3()
            result.elements = (v.x, v.y, v.z)
            return result
          }
          return MTLPackedFloat4x3(columns: (pack(m.columns.0), pack(m.columns.1), pack(m.columns.2), pack(m.columns.3)))
        }, device: device)
        slot.use(places)
        slot.use(vertices)
        let descriptor = MTL4PrimitiveAccelerationStructureDescriptor()
        descriptor.usage = .preferFastIntersection
        descriptor.geometryDescriptors = try members.enumerated().map { i, index in
          let geometry = try triangles(keys[index].shape, slot: slot)
          geometry.transformationMatrixBuffer = bufferRange(places, offset: i * MemoryLayout<MTLPackedFloat4x3>.stride)
          geometry.transformationMatrixLayout = .columnMajor
          return geometry
        }
        next.append(RigidBatch(
          members: members, ids: ids, shapes: shapes, locals: locals,
          structure: try encodeStructure(descriptor, source: nil, encoder: encoder, slot: slot)))
      }
    }
    batches = next
    return true
  }

  // Both descriptor tables consume the same published history slice.
  // The frame slot retains its history and index map until GPU completion.
  private func writeRigid(_ pose: SceneRigidPose, _ objects: [SceneObject], output: any MTLBuffer,
                          rays: Bool, encoder: any MTL4ComputeCommandEncoder, slot: FrameSlot) throws {
    typealias Ray = MTLIndirectAccelerationStructureInstanceDescriptor
    let stride = rays ? MemoryLayout<Ray>.stride : MemoryLayout<Instance>.stride
    let slice = pose.slice
    guard MemoryLayout<Ray>.offset(of: \.transformationMatrix) == 0,
          MemoryLayout<Instance>.offset(of: \.model) == 0,
          MemoryLayout<Instance>.offset(of: \.normalMatrix) == 64,
          slice.buffer.device.registryID == device.registryID else { throw RenderFailure("Rigid instance layout mismatch.") }
    if rigidPipeline == nil {
      rigidPipeline = try BatchCompute.shared.preparedPipeline(source: SceneRigidPose.source, device: device).0
    }
    var mapping = [SIMD4<Float>]()
    mapping.reserveCapacity(pose.ids.count*4)
    var offset = 0, i = 0
    for obj in objects {
      // Not everything with physics is a body itself: what moves by itself, and what falls in pieces, stays where its transform says.
      if obj.physics != nil, i < pose.ids.count, pose.ids[i] == obj.id {
        guard obj.mesh?.copies == nil, (offset+1)*stride <= output.length else { throw RenderFailure("Invalid physics binding.") }
        let key = SIMD4<UInt32>(UInt32(slice.count),UInt32(offset),UInt32(stride/4),rays ? 1 : 0)
        mapping.append(unsafeBitCast(key,to:SIMD4<Float>.self))
        mapping.append(SIMD4(obj.transform.scale,0))
        mapping.append(SIMD4(pose.centers[i],0))
        mapping.append(pose.undo(i))
        i += 1
      }
      offset += rays ? (obj.mesh?.copies?.count ?? 1) : 1
    }
    guard i == pose.ids.count else { throw RenderFailure("Incomplete physics binding.") }
    let bytes = mapping.count * MemoryLayout<SIMD4<Float>>.stride
    if (slot.rigidMaps[rays]?.length ?? 0) < bytes {
      slot.rigidMaps[rays] = device.makeBuffer(length: bytes, options: .storageModeShared)
    }
    guard let map = slot.rigidMaps[rays] else { throw RenderFailure("Rigid map allocation failed.") }
    mapping.withUnsafeBytes { map.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
    slot.use(map)
    slot.use(slice.buffer)
    slot.poses = slice.memory
    slot.table.setAddress(slice.buffer.gpuAddress + UInt64(slice.offset),index:0)
    slot.table.setAddress(map.gpuAddress,index:1)
    slot.table.setAddress(output.gpuAddress,index:2)
    encoder.setComputePipelineState(rigidPipeline!)
    encoder.setArgumentTable(slot.table)
    encoder.dispatchThreads(threadsPerGrid:MTLSize(width:i,height:1,depth:1),
                            threadsPerThreadgroup:MTLSize(width:64,height:1,depth:1))
    rigidDispatches += 1
  }

  private static let rayStride = MemoryLayout<MTLIndirectAccelerationStructureInstanceDescriptor>.stride

  private func buildInstances(
    _ keys: [GeometryKey], objects: [SceneObject], rigid: SceneRigidPose?, meshes: [AssetKey: any MTLAccelerationStructure],
    batches: [RigidBatch], batched: Set<Int>, hair: [SceneHair], hidden: Set<UUID>, present: Bool, source: (any MTLAccelerationStructure)?, encoder: any MTL4ComputeCommandEncoder, slot: FrameSlot
  ) throws -> any MTLAccelerationStructure {
    func pack(_ v: SIMD4<Float>) -> MTLPackedFloat3 {
      var result = MTLPackedFloat3()
      result.elements = (v.x, v.y, v.z)
      return result
    }
    var instances = [MTLIndirectAccelerationStructureInstanceDescriptor]()
    instances.reserveCapacity(objects.reduce(0) { $0 + ($1.mesh?.copies?.count ?? 1) })
    func add(_ c: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>), _ user: Int, _ structure: any MTLAccelerationStructure, mask: UInt32 = 0x01) {
      instances.append(MTLIndirectAccelerationStructureInstanceDescriptor(
        transformationMatrix: MTLPackedFloat4x3(columns: (pack(c.0), pack(c.1), pack(c.2), pack(c.3))),
        options: .opaque, mask: mask, intersectionFunctionTableOffset: 0, userID: UInt32(user),
        accelerationStructureID: structure.gpuResourceID))
    }
    // Objects on their own stand for themselves. A batch lists its members after them.
    var parts = keys.indices.map(UInt32.init)
    for batch in batches {
      add(keys[batch.members[0]].transform.matrix.columns, parts.count, batch.structure)
      parts += batch.members.map(UInt32.init)
    }
    // Then the copies with a turn of their own, each named by its place.
    var turned = [Int: Int]()
    for (index, object) in objects.enumerated() {
      guard case .placed(let places) = object.mesh?.copies, let cache else { continue }
      turned[index] = parts.count
      Streams.appendNames(turned: cache.turnedStart + 2 * (cache.firstCopies[index] - cache.turnedStart), count: places.count, to: &parts)
    }
    for (index,key) in keys.enumerated() where !batched.contains(index) {
      let out = hidden.contains(key.id)
      if out && !present { continue }
      let model = key.transform.matrix
      let c = model.columns
      let copies = objects[index].mesh?.copies, mask: UInt32 = out ? 0 : key.shape.fluid?.isFine == true ? 0x04 : 0x01
      if case .placed(let places) = copies {
        let first = instances.count
        add(c, 0, meshes[key.shape]!, mask: mask)
        instances += Array(repeating: instances[first], count: places.count - 1)
        instances.withUnsafeMutableBufferPointer {
          places.write(model, to: UnsafeMutableRawBufferPointer(rebasing: UnsafeMutableRawBufferPointer($0)[(first * Self.rayStride)...]), stride: Self.rayStride,
                       name: MemoryLayout<MTLIndirectAccelerationStructureInstanceDescriptor>.offset(of: \.userID)!, first: UInt32(turned[index]!))
        }
        continue
      }
      for i in 0..<(copies?.count ?? 1) {
        let origin = copies.map { model * SIMD4($0[i],1) } ?? c.3
        add((c.0, c.1, c.2, origin), index, meshes[key.shape]!, mask: mask)
      }
    }
    // Hair is met by its own rays only, and says that it is hair.
    let strands = parts.count
    parts += hair.indices.map { 0x8000_0000 | UInt32($0) }
    for (i, one) in hair.enumerated() {
      if let structure = hairStore.structure(one.strands) { add(one.place.columns, strands + i, structure, mask: 0x02) }
    }
    if source == nil || tracedParts == nil { tracedParts = try sharedBuffer(parts, device: device) }
    tracedInstances = instances.count
    let buffer = try sharedBuffer(instances, device: device)
    slot.use(buffer)
    if let rigid {
      try writeRigid(rigid, objects, output: buffer, rays: true, encoder: encoder, slot: slot)
      encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .accelerationStructure)
    }
    let descriptor = MTL4InstanceAccelerationStructureDescriptor()
    descriptor.usage = .refit
    descriptor.instanceDescriptorType = .indirect
    descriptor.instanceCount = instances.count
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

  private func computePipeline(_ name: String, _ compiler: any MTL4Compiler) throws -> any MTLComputePipelineState {
    let function = MTL4LibraryFunctionDescriptor()
    function.library = defaultLibrary
    function.name = name
    let descriptor = MTL4ComputePipelineDescriptor()
    descriptor.computeFunctionDescriptor = function
    return try compiler.makeComputePipelineState(descriptor: descriptor)
  }

  /// Fills `color` with a picture from elsewhere, stretched to its size.
  private func show(_ picture: ScenePicture, color: any MTLTexture, slot: FrameSlot) throws {
    if picturePipeline == nil { picturePipeline = try computePipeline("scenePicture", device.makeCompiler(descriptor: MTL4CompilerDescriptor())) }
    slot.picture = picture
    slot.use(picture.texture)
    slot.table.setTexture(color.gpuResourceID, index: 0)
    slot.table.setTexture(picture.texture.gpuResourceID, index: 1)
    guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Metal could not encode the picture.") }
    encoder.setArgumentTable(slot.table)
    encoder.setComputePipelineState(picturePipeline!)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: color.width, height: color.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    encoder.endEncoding()
  }

  /// The selection outline over `color`: a pass that classifies each pixel by the outlined object
  /// its ray meets, through anything in front of it, and a pass that draws the line outside each
  /// class's silhouette. Nothing is encoded when no object is selected or hovered.
  private func drawOutline(
    scene: RenderScene, camera: OrbitCamera, selected: UUID?, primaryIDs: Set<UUID>, selectedIDs: Set<UUID>, hovered: Set<UUID>,
    style: SceneSelectionStyle, top: any MTLAccelerationStructure, color: any MTLTexture, slot: FrameSlot
  ) throws {
    let count = scene.objects.count
    let length = max(count, 1) * MemoryLayout<UInt32>.stride
    if (slot.outlineClasses?.length ?? 0) < length {
      slot.outlineClasses = device.makeBuffer(length: max(length, (slot.outlineClasses?.length ?? 0) * 2), options: .storageModeShared)
    }
    guard let classes = slot.outlineClasses else { throw RenderFailure("Metal could not allocate the selection outline.") }
    let values = classes.contents().bindMemory(to: UInt32.self, capacity: count)
    var outlined = false
    for (index, object) in scene.objects.enumerated() {
      let id = object.id
      let value: UInt32 = id == selected || primaryIDs.contains(id) ? 1 : selectedIDs.contains(id) ? 2 : hovered.contains(id) ? 3 : 0
      values[index] = value
      if value != 0 { outlined = true }
    }
    guard outlined else { return }
    if outlinePipelines == nil {
      let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
      outlinePipelines = (try computePipeline("selectionClassify", compiler), try computePipeline("selectionOutline", compiler))
    }
    let pipelines = outlinePipelines!
    if slot.outlineMask?.width != color.width || slot.outlineMask?.height != color.height {
      slot.outlineMask = try texture(.r16Uint, SIMD2(color.width, color.height), device: device)
    }
    if slot.outlineUniforms == nil {
      slot.outlineUniforms = device.makeBuffer(length: MemoryLayout<OutlineUniforms>.stride, options: .storageModeShared)
    }
    guard let mask = slot.outlineMask, let uniforms = slot.outlineUniforms else {
      throw RenderFailure("Metal could not allocate the selection outline.")
    }
    let aspect = Float(color.width) / Float(color.height)
    uniforms.contents().storeBytes(of: OutlineUniforms(
      inverseVP: camera.sightlines(aspect: aspect), camera: SIMD4(camera.position, 1), primary: style.primary, others: style.others, hover: style.hover,
      widths: [style.width, style.hoverWidth, style.hiddenOpacity, 0], counts: [UInt32(count), 0, 0, 0]), as: OutlineUniforms.self)
    for allocation in [classes, uniforms] as [any MTLAllocation] { slot.use(allocation) }
    // Under a picture from elsewhere nothing else has asked for them.
    let placements = cache.map(slot.placements)
    if let placements { slot.use(placements) }
    slot.use(mask)
    slot.use(top)
    slot.table.setAddress(uniforms.gpuAddress, index: 13)
    slot.table.setAddress(classes.gpuAddress, index: 14)
    slot.table.setAddress((placements ?? classes).gpuAddress, index: 12)
    slot.table.setResource(top.gpuResourceID, bufferIndex: 3)
    slot.table.setTexture(color.gpuResourceID, index: 0)
    slot.table.setTexture(mask.gpuResourceID, index: 8)
    guard let encoder = slot.command.makeComputeCommandEncoder() else {
      throw RenderFailure("Metal could not encode the selection outline.")
    }
    let grid = MTLSize(width: color.width, height: color.height, depth: 1)
    let group = MTLSize(width: 8, height: 8, depth: 1)
    encoder.barrier(afterQueueStages: [.fragment, .dispatch, .blit, .accelerationStructure], beforeStages: .dispatch)
    encoder.setArgumentTable(slot.table)
    encoder.setComputePipelineState(pipelines.classify)
    encoder.dispatchThreads(threadsPerGrid: grid, threadsPerThreadgroup: group)
    encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch)
    encoder.setComputePipelineState(pipelines.outline)
    encoder.dispatchThreads(threadsPerGrid: grid, threadsPerThreadgroup: group)
    encoder.endEncoding()
  }

  /// Marks on the road go to the shaders as they come: only new ones are taken over.
  private func showTraces(_ scene: RenderScene, _ config: inout StudioConfig, _ slot: FrameSlot) throws {
    guard !scene.traces.isEmpty else {
      skids = []
      return
    }
    try timed("skid marks") {
      let shown = scene.traces.prefix(Self.mostTrails)
      skids = try shown.map { t in try skids.first { $0.trail === t.trail } ?? SkidStore(t.trail, device: device, frames: slots.count) }
      var trails = [SkidStore.Uniform]()
      for (store, t) in zip(skids, shown) {
        try store.take(t.marks)
        guard let (uniform, buffers) = store.uniform(t.marks, at: t.place) else { continue }
        for b in buffers { slot.use(b) }
        trails.append(uniform)
      }
      guard !trails.isEmpty else { return }
      let size = MemoryLayout<SkidStore.Uniform>.stride
      if slot.trails == nil { slot.trails = device.makeBuffer(length: Self.mostTrails * size, options: .storageModeShared) }
      guard let buffer = slot.trails else { throw RenderFailure("Could not allocate skid marks.") }
      buffer.contents().copyMemory(from: trails, byteCount: trails.count * size)
      slot.use(buffer)
      (config.traces.x, config.trails) = (UInt32(trails.count), buffer.gpuAddress)
    }
  }

  private func showWetness(_ scene: RenderScene, _ config: inout StudioConfig, _ slot: FrameSlot) throws {
    guard let wet = scene.wetness else { return }
    let head = MemoryLayout<WetUniform>.stride, need = head + 8 * wet.tops.heights.count
    if (slot.wet?.length ?? 0) < need { slot.wet = device.makeBuffer(length: need, options: .storageModeShared) }
    guard let buffer = slot.wet else { throw RenderFailure("Could not allocate the wet ground.") }
    let (area, falls) = wet.numbers
    let uniform = WetUniform(area: area, falls: falls, size: [UInt32(wet.tops.count.x), UInt32(wet.tops.count.y), 0, 0], cells: buffer.gpuAddress + UInt64(head))
    buffer.contents().storeBytes(of: uniform, as: WetUniform.self)
    wet.tops.pack(wet.depths, into: (buffer.contents() + head).assumingMemoryBound(to: SIMD2<Float>.self))
    slot.use(buffer)
    (config.traces.y, config.rained) = (1, buffer.gpuAddress)
  }

  /// Puts what the picture of the sky gives where the shaders find it.
  private func showSkylight(_ scene: RenderScene, _ config: inout StudioConfig, _ slot: FrameSlot) throws {
    guard let image = scene.world?.image else { skylight = nil; return }
    let sky = try skylight?.image == image.id ? skylight! : Skylight(image.id, device)
    skylight = sky
    slot.use(sky.dome)
    slot.use(sky.sun)
    slot.use(sky.aim)
    config.dome = sky.dome.gpuResourceID
    config.sun = sky.sun.gpuAddress
    config.aim = aimsAtTheSun ? sky.aim.gpuAddress : 0
    let turn = config.sky.y * 2 * .pi
    config.heading = [cos(turn), sin(turn), 0, 0]
  }
  /// Works that out, for a picture that is new. After `showSkylight`, before anything is shaded.
  private func makeSkylight(_ slot: FrameSlot) throws {
    guard let skylight, !skylight.isReady else { return }
    try timed("sky picture") {
      let pipelines = try skylightPipelines ?? Skylight.Pipelines(device, defaultLibrary)
      skylightPipelines = pipelines
      try skylight.encode(pipelines, slot.command, slot.table) { slot.use($0) }
      skylights += 1
    }
  }

  /// Puts the hair where the shaders find it.
  private func showHair(_ config: inout StudioConfig, _ slot: FrameSlot) throws {
    guard !tracedHair.isEmpty else { return }
    let size = MemoryLayout<HairUniform>.stride
    if slot.hairSets == nil { slot.hairSets = device.makeBuffer(length: HairStore.most * size, options: .storageModeShared) }
    guard let sets = slot.hairSets else { throw RenderFailure("Could not allocate hair.") }
    for (i, hair) in tracedHair.enumerated() {
      let points = try hair.strands.buffer(on: device)
      slot.use(points)
      sets.contents().storeBytes(of: HairUniform(hair, points), toByteOffset: i * size, as: HairUniform.self)
    }
    slot.use(sets)
    config.hair = sets.gpuAddress
  }

  /// What is drawn so far, for a pass that writes over it.
  private func copied(_ color: any MTLTexture, _ encoder: any MTL4ComputeCommandEncoder, _ slot: FrameSlot) throws -> any MTLTexture {
    if slot.drawn?.width != color.width || slot.drawn?.height != color.height { slot.drawn = try texture(.rgba8Unorm, [color.width, color.height], device: device) }
    let drawn = slot.drawn!
    slot.use(drawn)
    encoder.copy(sourceTexture: color, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: color.width, height: color.height, depth: 1),
                 destinationTexture: drawn, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
    return drawn
  }
  /// Neighbouring pixels of frosted glass follow different ways that light takes through it. Each gets the mean of those around it.
  private func blendFrost(_ pipeline: any MTLComputePipelineState, over color: any MTLTexture, _ slot: FrameSlot) throws {
    guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Frosted glass encoding failed.") }
    encoder.barrier(afterQueueStages: [.fragment, .dispatch], beforeStages: [.dispatch, .blit])
    slot.table.setTexture(color.gpuResourceID, index: 0)
    slot.table.setTexture(try copied(color, encoder, slot).gpuResourceID, index: 1)
    encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
    encoder.setComputePipelineState(pipeline)
    encoder.setArgumentTable(slot.table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: color.width, height: color.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    encoder.endEncoding()
  }

  private static let mostAirs = 8
  /// Stands hidden in a scene of smoke or water alone, so that rays have something to miss.
  private static let nothing = SceneObject(shape: .plane)
  /// Puts how the skin of what burns is where the shaders find it, and says which number each of these objects has there, from 1.
  private func showCharred(_ scene: RenderScene, _ slot: FrameSlot) throws -> (which: [UUID: UInt32], at: UInt64) {
    var all = [CharredUniform](), which = [UUID: UInt32]()
    for air in airs {
      guard let skins = air.volume.skins, air.burning.reduce(0, { $0 + $1.skin.points.count }) == air.volume.points else { continue }
      slot.use(skins)
      var first = 0
      for thing in air.burning {
        defer { first += thing.skin.points.count }
        guard let object = scene.objects.first(where: { $0.id == thing.id }) else { continue }
        let cubes = try thing.skin.texture(on: device)
        slot.use(cubes)
        all.append(CharredUniform(thing.skin, scale: object.transform.scale, cubes: cubes, points: skins.gpuAddress + UInt64(8 * first), brightness: air.fire.brightness))
        which[thing.id] = UInt32(all.count)
      }
    }
    guard !all.isEmpty else { return ([:], 0) }
    let bytes = all.count * MemoryLayout<CharredUniform>.stride
    if (slot.charred?.length ?? 0) < bytes { slot.charred = device.makeBuffer(length: 2 * bytes, options: .storageModeShared) }
    guard let charred = slot.charred else { throw RenderFailure("There is no memory for what burns.") }
    all.withUnsafeBytes { charred.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
    slot.use(charred)
    return (which, charred.gpuAddress)
  }
  /// In how many pieces a sample is path traced, so that each takes a few milliseconds. Other work on the GPU gets its turn between them, and when macOS stops one,
  /// it more often leaves the other apps alone (docs/GPUStops.md).
  private func pieces(of color: any MTLTexture) -> Int {
    if let inPieces { return inPieces }
    let last = timing.withLock { $0.milliseconds } ?? 0
    // Light goes from hair to hair for a dozen milliseconds, and every piece waits for its last ray: small ones would leave the GPU idle.
    let most = tracedHair.isEmpty ? 64 : min(color.width * color.height / 50_000 + 1, 64)
    return min(max(Int((last / 4).rounded(.up)), color.width * color.height / 400_000 + 1), most)
  }
  /// Where the pieces begin: every eighth row of a picture.
  private func rows() throws -> any MTLBuffer {
    if let rowStarts { return rowStarts }
    let starts = (0..<2048).map { SIMD4<UInt32>(0, UInt32(8 * $0), 0, 0) }
    guard let made = device.makeBuffer(bytes: starts, length: starts.count * 16, options: .storageModeShared) else { throw RenderFailure("There is no memory to path trace a picture.") }
    rowStarts = made
    return made
  }

  /// Puts the smoke that the air carries where the shaders find it.
  private func showAir(_ camera: OrbitCamera, _ size: SIMD2<Int>, _ config: inout StudioConfig, lit: Bool, _ slot: FrameSlot) throws {
    if lit {
      if smokeLights.count > airs.count { smokeLights.removeLast(smokeLights.count - airs.count) }
      for (i, air) in airs.enumerated() where i >= smokeLights.count || smokeLights[i].cells != air.volume.cells {
        guard let light = SmokeLight(air.volume.cells, device: device) else { throw RenderFailure("There is no memory for the light in the smoke.") }
        if i < smokeLights.count { smokeLights[i] = light } else { smokeLights.append(light) }
        lighting = nil
      }
      if smokeSides == nil { smokeSides = device.makeBuffer(length: 8 * 16, options: .storageModePrivate) }
      guard let sides = smokeSides else { throw RenderFailure("There is no memory for the light in the smoke.") }
      slot.use(sides)
      config.sides = sides.gpuAddress
    }
    flares = flares.filter { $0.key < airs.count && airs[$0.key].volume.fire != nil }
    for (i, air) in airs.enumerated() where air.volume.fire != nil {
      if flares[i]?.cells != air.volume.cells {
        guard let made = FlareLight(air.volume.cells, device: device) else { throw RenderFailure("There is no memory for the light of the flames.") }
        flares[i] = made
        burning = []
      }
      slot.use(flares[i]!.flares)
    }
    if !flares.isEmpty {
      if torches == nil { torches = device.makeBuffer(length: (2 * Self.mostAirs + FlareLight.most) * 64, options: .storageModePrivate) }
      guard let torches else { throw RenderFailure("There is no memory for the light of the flames.") }
      slot.use(torches)
      config.torches = torches.gpuAddress
      config.lit = [UInt32(flares.count), UInt32(flares.count * (FlareLight.balls(flares.count) + coals)), lit && airs.contains { $0.shimmers != nil } ? 1 : 0, 0]
    }
    let stride = MemoryLayout<VolumeUniform>.stride
    if slot.volumes == nil { slot.volumes = device.makeBuffer(length: Self.mostAirs * stride, options: .storageModeShared) }
    guard let volumes = slot.volumes else { throw RenderFailure("Could not allocate smoke.") }
    var low = size, high = SIMD2<Int>.zero
    let seen = camera.viewProjection(aspect: Float(size.x) / Float(size.y))
    for (i, air) in airs.enumerated() {
      let light = lit ? smokeLights[i] : nil
      volumes.contents().storeBytes(of: VolumeUniform(air, light, flares: flares[i]?.flares), toByteOffset: i * stride, as: VolumeUniform.self)
      slot.use(air.volume.bricks)
      slot.use(air.volume.pages)
      slot.use(air.volume.most)
      if let fire = air.volume.fire { slot.use(fire) }
      if let embers = air.volume.embers, let heads = air.volume.heads { slot.use(embers); slot.use(heads) }
      if let warm = air.shimmers { slot.use(warm) }
      if let light {
        for levels in [light.thin, light.first, light.all] {
          slot.use(levels.whole)
          for view in levels.each { slot.use(view) }
          for view in levels.larger { slot.use(view) }
        }
        slot.use(light.lit)
        slot.use(light.which)
      }
      let window = air.volume.window(seen, size)
      (low.x, low.y) = (min(low.x, window.low.x), min(low.y, window.low.y))
      (high.x, high.y) = (max(high.x, window.high.x), max(high.y, window.high.y))
    }
    slot.use(volumes)
    config.volumes = volumes.gpuAddress
    config.clouds.x = UInt32(airs.count)
    config.fog = [UInt32(low.x), UInt32(low.y), UInt32(max(0, high.x - low.x)), UInt32(max(0, high.y - low.y))]
  }
  /// 1 if each fire gets one more ball, for its coals.
  private var coals: Int { airs.contains { $0.volume.embers != nil } ? 1 : 0 }
  /// Works out where the light of the flames comes from, when they have changed.
  private func shareFlares(_ pipelines: StudioPipelines.Fire, _ slot: FrameSlot) throws {
    guard burning != airs else { return }
    try timed("light of flames") {
      guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Flame encoding failed.") }
      defer { encoder.endEncoding() }
      encoder.barrier(afterQueueStages: [.dispatch, .fragment], beforeStages: .dispatch)
      encoder.setThreadgroupMemoryLength(256, index: 0)
      let fires = flares.sorted { $0.key < $1.key }, balls = FlareLight.balls(fires.count)
      let which = try sharedBuffer(fires.indices.map { SIMD4(UInt32($0), UInt32(fires.count + $0 * (balls + coals)), UInt32(balls), UInt32(coals)) }, device: device)
      slot.use(which)
      func run(_ pipeline: any MTLComputePipelineState, _ size: SIMD3<Int>, _ side: Int) {
        encoder.setComputePipelineState(pipeline)
        encoder.setArgumentTable(slot.table)
        encoder.dispatchThreads(threadsPerGrid: MTLSize(width: size.x, height: size.y, depth: size.z), threadsPerThreadgroup: MTLSize(width: side, height: side, depth: side))
      }
      func each(_ work: (Int, SIMD3<Int>) -> Void) {
        for (n, (i, flare)) in fires.enumerated() {
          slot.table.setAddress(slot.volumes!.gpuAddress + UInt64(i * MemoryLayout<VolumeUniform>.stride), index: 19)
          work(n, flare.cells / 8)
        }
        encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch)
      }
      each { run(pipelines.flares, $1, 4) }
      run(pipelines.reckon, .one, 1)
      encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch)
      each { run(pipelines.escapes, $1, 4) }
      each { n, _ in
        slot.table.setAddress(which.gpuAddress + UInt64(n * 16), index: 17)
        run(pipelines.torches, .one, 1)
      }
    }
    burning = airs
    flameLightings += 1
  }
  /// Works out how bright the light is in the smoke, when something has changed there.
  private func lightAir(_ scene: RenderScene, _ pipelines: StudioPipelines.Air, _ slot: FrameSlot) throws {
    let now = Lighting(airs: airs, objects: scene.objects, lights: scene.lights, world: scene.world, shadows: scene.shadowsEnabled)
    guard lighting != now else { return }
    try timed("light in smoke") {
      guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Smoke encoding failed.") }
      defer { encoder.endEncoding() }
      encoder.barrier(afterQueueStages: [.accelerationStructure, .dispatch, .fragment], beforeStages: .dispatch)
      func run(_ pipeline: any MTLComputePipelineState, _ size: SIMD3<Int>, _ group: MTLSize = MTLSize(width: 4, height: 4, depth: 4)) {
        encoder.setComputePipelineState(pipeline)
        encoder.setArgumentTable(slot.table)
        encoder.dispatchThreads(threadsPerGrid: MTLSize(width: size.x, height: size.y, depth: size.z), threadsPerThreadgroup: group)
      }
      func next() { encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch) }
      let stride = UInt64(MemoryLayout<VolumeUniform>.stride)
      func use(_ i: Int) { slot.table.setAddress(slot.volumes!.gpuAddress + UInt64(i) * stride, index: 19) }
      run(pipelines.sides, [8, 1, 1], MTLSize(width: 8, height: 1, depth: 1))
      let most = smokeLights.map(\.thin.each.count).max() ?? 0
      func size(_ level: any MTLTexture) -> SIMD3<Int> { [level.width, level.height, level.depth] }
      /// Each size of texels from the one before.
      func average(_ part: KeyPath<SmokeLight, SmokeLight.Levels>) {
        for k in 1..<max(1, most) {
          next()
          for light in smokeLights where k < light.thin.each.count {
            let levels = light[keyPath: part].each
            slot.table.setTexture(levels[k - 1].gpuResourceID, index: 0)
            slot.table.setTexture(levels[k].gpuResourceID, index: 1)
            run(pipelines.thinner, size(levels[k]))
          }
        }
        next()
      }
      for (i, light) in smokeLights.enumerated() {
        use(i)
        slot.table.setTexture(light.thin.each[0].gpuResourceID, index: 0)
        run(pipelines.thin, light.cells / light.step)
      }
      average(\.thin)
      for (i, light) in smokeLights.enumerated() {
        use(i)
        slot.table.setTexture(light.first.each[0].gpuResourceID, index: 0)
        run(pipelines.first, light.cells / light.step)
      }
      average(\.first)
      func again(_ i: Int, _ light: SmokeLight, _ k: Int, from: any MTLTexture, to: any MTLTexture, last: Bool = false) {
        use(i)
        slot.table.setAddress(light.which.gpuAddress + UInt64((last ? light.thin.each.count : k) * MemoryLayout<SIMD2<UInt32>>.stride), index: 17)
        slot.table.setTexture(light.first.whole.gpuResourceID, index: 0)
        slot.table.setTexture(from.gpuResourceID, index: 1)
        slot.table.setTexture(to.gpuResourceID, index: 2)
        run(pipelines.again, size(to))
      }
      for k in (0..<most).reversed() {
        for (i, light) in smokeLights.enumerated() where k < light.all.each.count {
          again(i, light, k, from: light.all.larger[min(k + 1, light.all.larger.count - 1)], to: light.all.each[k])
        }
        next()
      }
      for (i, light) in smokeLights.enumerated() { again(i, light, 0, from: light.all.whole, to: light.lit, last: true) }
    }
    lighting = now
    smokeLightings += 1
  }
  /// Lays it over what is drawn there.
  private func drawAir(_ pipelines: StudioPipelines.Air, over color: any MTLTexture, _ window: SIMD4<UInt32>, _ slot: FrameSlot) throws {
    guard window.z > 0, window.w > 0 else { return }
    guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Smoke encoding failed.") }
    slot.table.setTexture(color.gpuResourceID, index: 0)
    slot.table.setTexture(slot.depth!.gpuResourceID, index: 1)
    encoder.barrier(afterQueueStages: [.fragment, .dispatch], beforeStages: [.dispatch, .blit])
    if airs.contains(where: { $0.shimmers != nil }) {
      // What lies behind hot air is taken from a copy.
      let few = (SIMD2(color.width, color.height) &+ 3) / 4
      if slot.turns?.width != few.x || slot.turns?.height != few.y { slot.turns = try texture(.rgba16Float, few, device: device) }
      let turns = slot.turns!
      slot.use(turns)
      let drawn = try copied(color, encoder, slot)
      slot.table.setTexture(turns.gpuResourceID, index: 2)
      slot.table.setTexture(drawn.gpuResourceID, index: 3)
      encoder.setComputePipelineState(pipelines.bends)
      encoder.setArgumentTable(slot.table)
      encoder.dispatchThreads(threadsPerGrid: MTLSize(width: min(few.x, Int(window.z) / 4 + 2), height: min(few.y, Int(window.w) / 4 + 2), depth: 1),
                              threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
      encoder.barrier(afterEncoderStages: [.dispatch, .blit], beforeEncoderStages: .dispatch)
    }
    let pipeline = pipelines.over
    encoder.setComputePipelineState(pipeline)
    encoder.setArgumentTable(slot.table)
    encoder.dispatchThreads(threadsPerGrid: MTLSize(width: Int(window.z), height: Int(window.w), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    encoder.endEncoding()
  }

  private func draw(
    scene: RenderScene, camera: OrbitCamera, selected: UUID?, selectedIDs: Set<UUID>, hovered: Set<UUID>, options: SceneDrawOptions, top: (any MTLAccelerationStructure)?,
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
    pass.depthAttachment.storeAction = storeDepthForComparison || !airs.isEmpty ? .store : .dontCare
    var fog = SIMD4<UInt32>.zero
    if storeDepthForComparison { comparisonDepth = slot.depth }
    if tracedHair.isEmpty, airs.isEmpty, scene.objects.allSatisfy({ options.hidden.contains($0.id) }) {
      guard let clear = slot.command.makeRenderCommandEncoder(descriptor: pass) else { throw RenderFailure("Clear failed.") }
      clear.endEncoding()
      return
    }
    writeUniforms(scene: scene, camera: camera, aspect: Float(color.width) / Float(color.height), options: options, into: slot.uniforms)
    let charred = try showCharred(scene, slot)
    let transforms = scene.objects.map { object in
      let model = object.transform.matrix
      let material = object.material
      return Instance(model: model, normalMatrix: model.inverse.transpose,
                      color: SIMD4(material.baseColor, material.roughness),
                      params: [material.metallic, material.emissionStrength, material.transmission ?? 0, material.ior ?? 1.5],
                      emission: SIMD4(material.emission, Self.packed(material.absorption)),
                      flags: [object.id == selected || selectedIDs.contains(object.id) ? 1 : 0,
                              object.shape == .plane ? 1 : 0, hovered.contains(object.id) ? 1 : 0, (options.hidden.contains(object.id) ? 1 : 0) | (object.state?.road == true ? 2 : 0) | (object.fluid?.size.isFine == true ? 4 : 0) | (charred.which[object.id] ?? 0) << 3],
                      tint: object.state?.tint ?? .zero, state: object.state.map { SIMD4($0.glow, $0.water) } ?? .zero)
    }
    let instances = try slot.uploadInstances(transforms, device: device)
    slot.use(slot.uniforms)
    slot.use(instances)
    if let pose = scene.rigidPose {
      guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Rigid pose encoding failed.") }
      defer { encoder.endEncoding() }
      try writeRigid(pose, scene.objects, output: instances, rays: false, encoder: encoder, slot: slot)
    }
    slot.table.setAddress(vertices.gpuAddress, index: 0)
    slot.table.setAddress(slot.uniforms.gpuAddress, index: 1)
    slot.table.setAddress(instances.gpuAddress, index: 2)
    if let top { slot.table.setResource(top.gpuResourceID, bufferIndex: 3) }
    let active = options.shading.inspection || options.studio.mode != .classic || scene.needsStudio
    let tracing = active && options.studio.mode == .pathTraced && options.shading == .lit
    var variant = StudioVariant(), traced = variant
    if active, let cache, let studio {
      cache.bindGeometry(slot)
      try generateGrid(cache, slot)
      if !options.shading.inspection {
        try cache.bindMaterials(scene, assetKeys, slot: slot, device: device)
        try cache.encodeFades(slot, defaultLibrary, device)
        // Known only now that the materials are.
        variant = cache.variant
        variant.turned = cache.hasTurned
        variant.flowing = !cache.fluids.isEmpty
        variant.skylit = cache.world.y != 0
        variant.airy = !airs.isEmpty
        variant.burning = airs.contains { $0.volume.fire != nil } || !charred.which.isEmpty
        variant.glassy = cache.glassy || transforms.contains { $0.params.z > 0 }
        if variant != StudioVariant() && richStudio[variant] == nil {
          richStudio[variant] = try StudioPipelines(device, defaultLibrary, variant)
        }
        // Hair is only for the path tracer.
        traced = variant
        traced.hairy = !tracedHair.isEmpty
        if tracing, traced != variant, richStudio[traced] == nil {
          richStudio[traced] = try StudioPipelines(device, defaultLibrary, traced)
        }
      }
      let layered = cache.layered && !options.shading.inspection
      let s = options.studio
      var config = StudioConfig(inverseVP: camera.sightlines(aspect: Float(color.width)/Float(color.height)),
          sampleInfo: [UInt32(sampleCount),UInt32(clamping: min(64,max(1,s.bounces))),s.seed,camera.projection == .orthographic ? 1 : 0],
          optical: [s.exposure,s.aperture,camera.distance,0], world: cache.world,
          sky: [scene.world?.strength ?? 1,(scene.world?.rotation ?? 0)/360,s.reflections ? 1 : 0,s.culling ? 1 : 0], look: .zero, memory: .zero,
          screen: [Float(color.width), Float(color.height), 0, 0])
      config.charred = charred.at
      let pixel = pixelFootprint(config.inverseVP, height: color.height)
      config.look = [s.tone == .classic ? 0 : 1, pixel.y, pixel.x, 0]
      config.world.w = UInt32(cache.jobCount)
      config.turned.x = cache.hasTurned ? UInt32(cache.turnedStart) : .max
      if tracing {
        config.optical.w = softestGlint * pow(max(1, Float(sampleCount + 1) / 16), -1 / 6)
        if case .distance(let sharp) = s.photo.focus { config.optical.z = sharp }
      }
      let remembers = layered && !tracing && cache.programmed
      if !remembers { mirrorTurns = 4 }
      if remembers {
        let slots = 1 << (Int.bitWidth - (max(1 << 18, color.width * color.height * 3 / 2) - 1).leadingZeroBitCount)
        let bytes = min(slots, 1 << 23) * 16
        if (surfacePoints?.length ?? 0) < bytes {
          guard let fresh = device.makeBuffer(length: bytes, options: .storageModePrivate) else { throw RenderFailure("Could not allocate surface points.") }
          surfacePoints = fresh
        }
        surfaceStamp = surfaceStamp % 15 + 1
        config.memory = [UInt32(surfacePoints!.length / 16 - 1), surfaceGeneration &+ cache.generation &* 65_537, surfaceStamp, s.reflectedPatterns ? 1 + UInt32(mirrorTurns & 3) : 0]
      } else if !layered { surfacePoints = nil; newPoints = nil }
      if !options.shading.inspection {
        try showTraces(scene, &config, slot)
        try showWetness(scene, &config, slot)
        config.traces.z = scene.objects.contains { $0.fluid?.size.isFine == true } ? 1 : 0
        try showSkylight(scene, &config, slot)
      }
      if tracing { try showHair(&config, slot) }
      if !airs.isEmpty { try showAir(camera, SIMD2(color.width, color.height), &config, lit: !tracing, slot); fog = config.fog }
      if slot.config == nil { slot.config = try sharedBuffer([config],device:device) }
      slot.config!.contents().storeBytes(of: config, as: StudioConfig.self)
      slot.use(slot.config!)
      slot.table.setAddress(slot.config!.gpuAddress,index:9)
      if !options.shading.inspection { try makeSkylight(slot) }
      if let fire = richStudio[variant]?.fire { try shareFlares(fire, slot) }
      if !tracing, let air = richStudio[variant]?.air { try lightAir(scene, air, slot) }
      if remembers, let points = surfacePoints {
        slot.use(points)
        slot.table.setAddress(points.gpuAddress, index: 12)
        slot.table.setTexture(color.gpuResourceID, index: 0)
        // A group of 32 threads lists fewer than 12 points of 40 bytes (`MANY` in Studio.metal).
        let room = (color.width + 7) / 8 * ((color.height + 7) / 8) * 2 * 11 * 40
        if (newPoints?.length ?? 0) < room {
          guard let fresh = device.makeBuffer(length: room, options: .storageModePrivate) else { throw RenderFailure("Could not allocate surface points.") }
          newPoints = fresh
        }
        slot.use(newPoints!)
        slot.table.setAddress(newPoints!.gpuAddress, index: 18)
        // How many there are, as the arguments of a dispatch: once for what is seen, then for each turn
        // of what that mirrors.
        let none = (0..<5).flatMap { [0, 1, 1, 64, 1, 1, UInt32(max($0, 1) - 1), 0] as [UInt32] }
        if slot.newCounts == nil { slot.newCounts = try sharedBuffer(none, device: device) }
        let counts = slot.newCounts!
        counts.contents().copyMemory(from: none, byteCount: none.count * 4)
        slot.use(counts)
        guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Surface encoding failed.") }
        encoder.barrier(afterQueueStages: [.accelerationStructure, .dispatch, .fragment], beforeStages: .dispatch)
        let pipelines = richStudio[variant]!
        // Finds the points that are not known, then works out just those.
        func learn(_ pass: Int, _ find: any MTLComputePipelineState, grid: MTLSize) {
          let count = counts.gpuAddress + UInt64(pass * 32)
          slot.table.setAddress(count, index: 17)
          encoder.setComputePipelineState(find)
          encoder.setArgumentTable(slot.table)
          encoder.dispatchThreads(threadsPerGrid: grid, threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
          encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch)
          encoder.setComputePipelineState(pipelines.learn!)
          encoder.setArgumentTable(slot.table)
          encoder.dispatchThreads(indirectBuffer: count)
        }
        learn(0, pipelines.remember!, grid: MTLSize(width: color.width, height: color.height, depth: 1))
        if s.reflectedPatterns, mirrorTurns < 4 {
          let turns = mirrorRested ? 4 : 1
          encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch)
          for turn in 0..<turns {
            if turn > 0 { encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch) }
            learn(1 + turn, pipelines.mirror!, grid: MTLSize(width: color.width / 2, height: color.height / 2, depth: 1))
          }
          mirrorTurns += turns
          isSettling = mirrorTurns < 4
        }
        encoder.endEncoding()
      }
      if tracing {
        let bytes = color.width*color.height*16
        if linearBuffer?.length != bytes {
          guard bytes <= device.maxBufferLength, let mean = device.makeBuffer(length: bytes, options:.storageModeShared)
          else { throw StudioError.invalid("Insufficient memory for linear accumulation.") }
          linearBuffer = mean
          sampleCount = 0
        }
        let mean = linearBuffer!
        slot.use(mean)
        slot.table.setAddress(mean.gpuAddress,index:12)
        slot.table.setTexture(color.gpuResourceID,index:0)
        variant = traced
        let rows = try rows(), high = 8 * max(color.height / 8 / pieces(of: color), 1)
        slot.use(rows)
        for from in stride(from: 0, to: color.height, by: high) {
          guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Path encoding failed.") }
          encoder.barrier(afterQueueStages: [.accelerationStructure, .dispatch], beforeStages: .dispatch)
          encoder.setComputePipelineState(variant != StudioVariant() ? richStudio[variant]!.path : studio.path)
          slot.table.setAddress(rows.gpuAddress + UInt64(from / 8 * 16), index: 17)
          encoder.setArgumentTable(slot.table)
          encoder.dispatchThreads(threadsPerGrid: MTLSize(width: color.width, height: min(high, color.height - from), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
          encoder.endEncoding()
        }
        backend = "pathTraced"
        if s.denoise {
          if denoiser?.variant != variant { denoiser = nil }
          let size = SIMD2(color.width,color.height)
          if denoiser == nil && failedFXSize != size {
            do { denoiser = try StudioDenoiser(device, defaultLibrary, size, variant) }
            catch { fallbackReason = error.localizedDescription; failedFXSize = size }
          }
          if let denoiser {
            if sampleCount == 0 { denoiser.fed = 0 }
            config.look.w = Float(denoiser.fed)
            slot.config!.contents().storeBytes(of: config, as: StudioConfig.self)
            try denoiser.encode(slot)
            backend = "pathTraced+MetalFX"
          } else if fallbackReason == nil { fallbackReason = "MetalFX unavailable for this size." }
        }
        sampleCount += 1
        return
      }
    }
    if active, !options.shading.inspection, let cache, let view = richStudio[variant]?.view, variant.kind == .deep {
      if surfacePoints == nil || !cache.programmed { slot.table.setAddress(slot.uniforms.gpuAddress, index: 12) }
      slot.table.setTexture(color.gpuResourceID, index: 0)
      guard let encoder = slot.command.makeComputeCommandEncoder() else { throw RenderFailure("Relief view encoding failed.") }
      encoder.barrier(afterQueueStages: [.accelerationStructure, .dispatch], beforeStages: .dispatch)
      encoder.setComputePipelineState(view)
      encoder.setArgumentTable(slot.table)
      encoder.dispatchThreads(threadsPerGrid: MTLSize(width: color.width, height: color.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
      encoder.endEncoding()
      if cache.frosted, let blend = richStudio[variant]?.blend { try blendFrost(blend, over: color, slot) }
      backend = "traced"
      return
    }
    let radiograph = options.shading == .xray
    var inspection: InspectionPipelines?
    if options.shading.inspection, let studio {
      inspection = try studio.inspection(device, defaultLibrary, radiograph: radiograph, profiling: profilingMeshlets)
      if profilingMeshlets, let cache {
        guard let result = device.makeBuffer(length: cache.jobCount * 4, options: .storageModeShared) else {
          throw RenderFailure("Could not allocate visibility results.")
        }
        slot.use(result)
        slot.table.setAddress(result.gpuAddress, index: 12)
        visibilityBuffer = result
      }
      let size = SIMD2(color.width, color.height)
      if slot.inspection?.width != color.width || slot.inspection?.height != color.height {
        slot.inspection = try texture(.rgba16Float, size, device: device)
      }
      let target = slot.inspection!
      slot.use(target)
      attachment.texture = target
      attachment.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
      if radiograph { pass.depthAttachment.texture = nil }
    } else {
      slot.inspection = nil
    }
    guard let encoder = slot.command.makeRenderCommandEncoder(descriptor: pass) else {
      throw RenderFailure("Metal could not encode the scene render pass.")
    }
    if cache?.hasGrids == true || deformedVertices>0 || scene.rigidPose != nil || cache?.cut != nil || variant.flowing || (cache?.layered == true && cache?.programmed == true) || variant.airy { encoder.barrier(afterQueueStages: .dispatch, beforeStages: [.vertex, .object, .mesh, .fragment]) }
    if inspection == nil { encoder.barrier(afterQueueStages: .accelerationStructure, beforeStages: .fragment) }
    encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(color.width), height: Double(color.height),
                                    znear: 0, zfar: 1))
    if !radiograph { encoder.setDepthStencilState(depthState) }
    if active, var studio, let cache {
      if inspection == nil && variant != StudioVariant() { studio = richStudio[variant]! }
      let selectedMesh = inspection == nil ? studio.mesh : inspection?.mesh
      if options.shading == .meshlets && selectedMesh == nil {
        encoder.endEncoding()
        throw RenderFailure(inspection?.failure ?? "Mesh shaders unavailable.")
      }
      if inspection == nil, variant.flowing || (cache.hasTurned && cache.turnedJobs >= crowd), let sight = studio.sight {
        backend = "traced"
        encoder.setRenderPipelineState(sight)
        encoder.setArgumentTable(slot.table, stages: [.vertex, .fragment])
        encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
      // Only meshlets know which sides of their triangles are sides of faces.
      } else if let mesh = selectedMesh, options.studio.mode != .classic || options.shading == .meshlets || options.shading == .wireframe {
        backend = "mesh"
        encoder.setRenderPipelineState(mesh)
        encoder.setArgumentTable(slot.table, stages:[.object,.mesh,.fragment])
        // Compact one SIMD group of visibility results into each object payload.
        let lanes = min(32, mesh.objectThreadExecutionWidth)
        encoder.drawMeshThreadgroups(threadgroupsPerGrid: MTLSize(width:(cache.jobCount+lanes-1)/lanes,height:1,depth:1),
          threadsPerObjectThreadgroup:MTLSize(width:lanes,height:1,depth:1),
          threadsPerMeshThreadgroup:MTLSize(width:64,height:1,depth:1))
      } else {
        backend = "indexed"
        fallbackReason = inspection == nil ? studio.failure : inspection?.failure
        encoder.setRenderPipelineState(inspection?.indexed ?? studio.indexed!)
        encoder.setArgumentTable(slot.table, stages:[.vertex,.fragment])
        for (index, o) in scene.objects.enumerated() {
          let count = o.mesh?.copies?.count ?? 1
          let span = cache.spans[assetKeys[index]]!
          if options.hidden.contains(o.id) { continue }
          encoder.drawIndexedPrimitives(primitiveType: .triangle, indexCount: span.count, indexType: .uint32,
            indexBuffer: cache.indices.gpuAddress + UInt64(span.lowerBound * 4), indexBufferLength: span.count * 4,
            instanceCount: count, baseVertex: 0, baseInstance: cache.firstCopies[index])
        }
      }
      encoder.endEncoding()
      if inspection == nil, cache.frosted, let blend = studio.blend { try blendFrost(blend, over: color, slot) }
      if inspection == nil, let air = studio.air { try drawAir(air, over: color, fog, slot) }
      if let inspection, let target = slot.inspection {
        guard let resolve = slot.command.makeComputeCommandEncoder() else {
          throw RenderFailure("Could not resolve inspection shading.")
        }
        slot.table.setTexture(color.gpuResourceID, index: 0)
        slot.table.setTexture(target.gpuResourceID, index: 1)
        resolve.barrier(afterQueueStages: .fragment, beforeStages: .dispatch)
        resolve.setComputePipelineState(inspection.resolve)
        resolve.setArgumentTable(slot.table)
        resolve.dispatchThreads(threadsPerGrid: MTLSize(width: color.width, height: color.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        resolve.endEncoding()
      }
      return
    }
    defer { encoder.endEncoding() }
    encoder.setRenderPipelineState(pipeline)
    encoder.setArgumentTable(slot.table, stages: [.vertex, .fragment])
    for (index, object) in scene.objects.enumerated() where !options.hidden.contains(object.id) {
      let span = spans[object.shape]!
      encoder.drawPrimitives(primitiveType: .triangle, vertexStart: span.lowerBound, vertexCount: span.count,
                             instanceCount: 1, baseInstance: index)
    }
  }

  /// What a metre takes of each colour as nine bits each, from 1/2048 to 128 in steps of a fortieth: `absorbed` in Studio.metal reads it. A bit above them keeps it a number that
  /// no step on the way takes for 0.
  private static func packed(_ absorption: SIMD3<Float>?) -> Float {
    guard let absorption, absorption.max() > 0 else { return 0 }
    func nine(_ x: Float) -> UInt32 { x < 1 / 2048 ? 0 : UInt32(1 + simd_clamp((log2(x) + 11) / 18 * 510, 0, 510).rounded()) }
    return Float(bitPattern: 1 << 29 | nine(absorption.x) | nine(absorption.y) << 9 | nine(absorption.z) << 18)
  }

  private static func shadingIndex(_ shading: SceneShading) -> Int {
    switch shading {
    case .lit: 0
    case .unlit: 1
    case .normals: 2
    case .wireframe: 3
    case .clay: 4
    case .solid: 5
    case .xray: 6
    case .meshlets: 7
    case .zebra: 8
    case .meanCurvature: 9
    case .gaussian: 10
    case .continuity: 11
    }
  }

  /// Writes the header and up to `mostDrawnLights` lights straight into the frame's buffer: no allocation.
  private func writeUniforms(scene: RenderScene, camera: OrbitCamera, aspect: Float, options: SceneDrawOptions, into buffer: any MTLBuffer) {
    let count = min(scene.lights.count, RenderScene.mostDrawnLights)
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
      let cone = light.cone
      let kind: Float = light.kind == .directional ? 0 : light.kind == .point ? 1 : light.kind == .area ? 3 : 2
      lights[index] = GPULight(
        positionKind: SIMD4(light.position, kind), direction: SIMD4(direction, cone.edge),
        colorIntensity: SIMD4(light.color, light.intensity),
        params: [kind == 3 ? light.size?.x ?? 1 : max(light.range, 0.01), kind == 3 ? light.size?.y ?? 1 : cone.full, light.castsShadows ? 1 : 0, 0])
    }
  }
}

private struct StudioConfig {
  var inverseVP: simd_float4x4
  var sampleInfo: SIMD4<UInt32>
  var optical: SIMD4<Float>
  var world: SIMD4<UInt32>
  var sky: SIMD4<Float>
  /// x tone curve, y a pixel's widening per metre, z its width at the camera, w guide samples.
  var look: SIMD4<Float>
  /// x last slot of the remembered surface points, y their generation, z this frame's stamp, w one more
  /// than the quarter of the picture whose mirrored points are next, or 0 without them.
  var memory: SIMD4<UInt32>
  /// The size of the picture in pixels.
  var screen: SIMD4<Float>
  /// x how many trails of marks there are at `trails`, y whether rain leaves things wet.
  var traces = SIMD4<UInt32>.zero
  var trails: UInt64 = 0
  /// Where `WetUniform` is, if `traces.y` is not 0.
  var rained: UInt64 = 0
  /// The sets of hairs that the path tracer meets.
  var hair: UInt64 = 0
  /// Smoke that the air carries, how many boxes of it, and where the picture shows some. See `Volume.h`.
  var volumes: UInt64 = 0, sides: UInt64 = 0
  var clouds = SIMD4<UInt32>.zero, fog = SIMD4<UInt32>.zero
  /// The balls that stand for flames: one for each fire, then the smaller ones, and how many there are of both.
  /// In z whether hot air bends what is seen through it.
  var torches: UInt64 = 0
  var lit = SIMD4<UInt32>.zero
  /// How the skin of each thing that burns is. See `CharredUniform`.
  var charred: UInt64 = 0
  /// x where the places of the copies with a turn of their own begin.
  var turned = SIMD4<UInt32>.zero
  /// What `Skylight` made of the sky's picture, and the cosine and sine of how far the sky is turned.
  var dome = MTLResourceID(), sun: UInt64 = 0
  var heading = SIMD4<Float>.zero
  var aim: UInt64 = 0
}

/// How wide one pixel of the picture's middle is: at the camera, and more with every metre.
private func pixelFootprint(_ inverse: simd_float4x4, height: Int) -> SIMD2<Float> {
  func ray(_ y: Float) -> (SIMD3<Float>, SIMD3<Float>) {
    let a = inverse * SIMD4(0, y, 0, 1), b = inverse * SIMD4(0, y, 1, 1)
    let p = SIMD3(a.x, a.y, a.z) / a.w
    return (p, simd_normalize(SIMD3(b.x, b.y, b.z) / b.w - p))
  }
  let a = ray(0), b = ray(2 / Float(max(1, height)))
  return [simd_distance(a.0, b.0), simd_distance(a.1, b.1)]
}

/// Built on first use and retained by the viewport's pipeline cache.
private final class InspectionPipelines {
  let indexed: any MTLRenderPipelineState
  let mesh: (any MTLRenderPipelineState)?
  let resolve: any MTLComputePipelineState
  var failure: String?

  init(_ device: any MTLDevice, _ library: any MTLLibrary, radiograph: Bool, profiling: Bool) throws {
    let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    func fn(_ name: String) -> MTL4LibraryFunctionDescriptor {
      let result = MTL4LibraryFunctionDescriptor()
      result.library = library
      result.name = "studio::" + name
      return result
    }
    func configure(_ target: MTL4RenderPipelineColorAttachmentDescriptor) {
      target.pixelFormat = .rgba16Float
      if radiograph {
        target.blendingState = .enabled
        target.sourceRGBBlendFactor = .one
        target.destinationRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationAlphaBlendFactor = .one
      }
    }
    let fragment = fn(radiograph ? "studioRadiograph" : "studioInspect")
    let classic = MTL4RenderPipelineDescriptor()
    classic.vertexFunctionDescriptor = fn("studioVertex")
    classic.fragmentFunctionDescriptor = fragment
    configure(classic.colorAttachments[0])
    indexed = try compiler.makeRenderPipelineState(descriptor: classic)
    let descriptor = MTL4MeshRenderPipelineDescriptor()
    descriptor.objectFunctionDescriptor = fn(profiling ? "profileCull" : "studioCull")
    descriptor.meshFunctionDescriptor = fn("studioInspectionMesh")
    descriptor.fragmentFunctionDescriptor = radiograph ? fragment : fn("studioMeshInspect")
    configure(descriptor.colorAttachments[0])
    do { mesh = try compiler.makeRenderPipelineState(descriptor: descriptor) }
    catch { failure = error.localizedDescription; mesh = nil }
    let compute = MTL4ComputePipelineDescriptor()
    compute.computeFunctionDescriptor = fn("studioInspectResolve")
    resolve = try compiler.makeComputePipelineState(descriptor: compute)
  }
}

extension RenderScene {
  /// Shows something the plain viewport cannot draw.
  fileprivate var needsStudio: Bool {
    objects.contains { $0.mesh != nil || $0.state != nil || $0.fluid != nil } || !traces.isEmpty || wetness != nil || !smoke.isEmpty || world != nil || lights.contains { $0.kind == .area }
      || !hair.isEmpty || objects.contains { $0.material.isLayered || $0.material.graph?.isPatterned == true }
  }
}

/// Which code the studio's shaders have. A scene uses the least that shows it, so that what one
/// scene needs costs nothing in another.
struct StudioVariant: Hashable, Sendable {
  enum Kind: Sendable {
    case plain
    /// Patterns, coats, grain and frost.
    case layered
    /// All that on surfaces that moved: real relief, and patterns that stick to what bends.
    case deep
  }
  var kind = Kind.plain
  /// Pictures of files, which are textures.
  var pictured = false
  /// Cloth, skin and wax.
  var soft = false
  /// Hair, which only the path tracer meets.
  var hairy = false
  /// Smoke that the air carries.
  var airy = false
  /// Flames in it.
  var burning = false
  /// Copies that each have a turn and a size of their own.
  var turned = false
  /// A picture of the sky.
  var skylit = false
  /// Something that lets light through: the viewport looks behind it, and the path tracer aims at the sun through it.
  var glassy = false
  /// Water, whose triangles only rays find.
  var flowing = false
  init(_ kind: Kind = .plain, pictured: Bool = false, soft: Bool = false, skylit: Bool = false) {
    self.kind = kind
    self.pictured = pictured
    self.soft = soft
    self.skylit = skylit
  }
}

func studioFunction(_ name: String, _ library: any MTLLibrary, _ variant: StudioVariant) -> MTL4FunctionDescriptor {
  let base = MTL4LibraryFunctionDescriptor()
  base.library = library
  base.name = "studio::" + name
  let values = MTLFunctionConstantValues()
  var layered = variant.kind != .plain, deep = variant.kind == .deep, pictured = variant.pictured, soft = variant.soft, hairy = variant.hairy, airy = variant.airy, burning = variant.burning, turned = variant.turned, skylit = variant.skylit, glassy = variant.glassy
  values.setConstantValue(&layered, type: .bool, index: 0)
  values.setConstantValue(&deep, type: .bool, index: 1)
  values.setConstantValue(&pictured, type: .bool, index: 2)
  values.setConstantValue(&soft, type: .bool, index: 3)
  values.setConstantValue(&hairy, type: .bool, index: 4)
  values.setConstantValue(&airy, type: .bool, index: 5)
  values.setConstantValue(&burning, type: .bool, index: 6)
  values.setConstantValue(&turned, type: .bool, index: 7)
  values.setConstantValue(&skylit, type: .bool, index: 8)
  values.setConstantValue(&glassy, type: .bool, index: 9)
  let result = MTL4SpecializedFunctionDescriptor()
  result.functionDescriptor = base
  result.constantValues = values
  return result
}

private final class StudioPipelines: @unchecked Sendable {
  private var inspections: [Bool: InspectionPipelines] = [:]
  private var diagnostic: InspectionPipelines?
  func inspection(_ device: any MTLDevice, _ library: any MTLLibrary, radiograph: Bool, profiling: Bool) throws -> InspectionPipelines {
    if profiling {
      if let diagnostic { return diagnostic }
      let result = try InspectionPipelines(device, library, radiograph: false, profiling: true)
      diagnostic = result
      return result
    }
    if let existing = inspections[radiograph] { return existing }
    let result = try InspectionPipelines(device, library, radiograph: radiograph, profiling: false)
    inspections[radiograph] = result
    return result
  }

  /// These draw the viewport, or `view` traces it.
  let indexed, mesh: (any MTLRenderPipelineState)?
  let view: (any MTLComputePipelineState)?
  /// The same as a part of a render pass, for a scene with very many copies.
  private(set) var sight: (any MTLRenderPipelineState)?
  let path: any MTLComputePipelineState
  let remember, mirror, learn: (any MTLComputePipelineState)?
  /// Makes frosted glass smooth, where a scene may have some.
  let blend: (any MTLComputePipelineState)?
  /// Smoke that the air carries: how thin it is, how bright, and it over what was drawn.
  struct Air { let thin, thinner, sides, first, again, over, bends: any MTLComputePipelineState }
  let air: Air?
  /// Where the light of flames comes from.
  struct Fire { let flares, reckon, escapes, torches: any MTLComputePipelineState }
  let fire: Fire?
  var failure: String?
  init(_ device: any MTLDevice, _ library: any MTLLibrary, _ variant: StudioVariant = StudioVariant()) throws {
    let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    func fn(_ name: String) -> MTL4FunctionDescriptor { studioFunction(name, library, variant) }
    let compute = MTL4ComputePipelineDescriptor()
    if variant.hairy {
      compute.computeFunctionDescriptor = fn("studioPath")
      path = try compiler.makeComputePipelineState(descriptor: compute)
      (view, blend, indexed, mesh, remember, mirror, learn, air, fire) = (nil, nil, nil, nil, nil, nil, nil, nil, nil)
      return
    }
    func kernel(_ name: String) throws -> any MTLComputePipelineState {
      compute.computeFunctionDescriptor = fn(name)
      return try compiler.makeComputePipelineState(descriptor: compute)
    }
    air = variant.airy ? Air(thin: try kernel("studioThin"), thinner: try kernel("studioThinner"), sides: try kernel("studioSides"),
                             first: try kernel("studioFirst"), again: try kernel("studioAgain"), over: try kernel("studioAir"), bends: try kernel("studioBends")) : nil
    fire = variant.burning ? Fire(flares: try kernel("studioFlares"), reckon: try kernel("studioReckon"), escapes: try kernel("studioEscapes"),
                                  torches: try kernel("studioTorches")) : nil
    blend = variant.glassy && variant.kind != .plain ? try kernel("studioBlend") : nil
    if variant.kind == .deep {
      compute.computeFunctionDescriptor = fn("studioView")
      view = try compiler.makeComputePipelineState(descriptor: compute)
      indexed = nil
      mesh = nil
    } else {
      view = nil
      let classic = MTL4RenderPipelineDescriptor()
      classic.vertexFunctionDescriptor = fn("studioVertex")
      classic.fragmentFunctionDescriptor = fn("studioShade")
      classic.colorAttachments[0].pixelFormat = .rgba8Unorm
      indexed = variant.flowing ? nil : try compiler.makeRenderPipelineState(descriptor: classic)
      if variant.turned || variant.flowing {
        classic.vertexFunctionDescriptor = fn("studioWhole")
        classic.fragmentFunctionDescriptor = fn("studioSight")
        sight = try compiler.makeRenderPipelineState(descriptor: classic)
      }
      let descriptor = MTL4MeshRenderPipelineDescriptor()
      descriptor.objectFunctionDescriptor = fn("studioCull")
      descriptor.meshFunctionDescriptor = fn("studioMesh")
      descriptor.fragmentFunctionDescriptor = fn("studioMeshShade")
      descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
      do { mesh = variant.flowing ? nil : try compiler.makeRenderPipelineState(descriptor: descriptor) }
      catch { failure = error.localizedDescription; mesh = nil }
    }
    compute.computeFunctionDescriptor = fn("studioPath")
    path = try compiler.makeComputePipelineState(descriptor: compute)
    if variant.kind != .plain {
      compute.computeFunctionDescriptor = fn("studioRemember")
      remember = try compiler.makeComputePipelineState(descriptor: compute)
      compute.computeFunctionDescriptor = fn("studioMirror")
      mirror = try compiler.makeComputePipelineState(descriptor: compute)
      compute.computeFunctionDescriptor = fn("studioLearn")
      learn = try compiler.makeComputePipelineState(descriptor: compute)
    } else {
      remember = nil
      mirror = nil
      learn = nil
    }
  }
}

private final class GeometryPreparation: Sendable {
  let assets: [AssetKey]
  let result = OSAllocatedUnfairLock<(Result<StudioGeometry, Error>, Double)?>(initialState: nil)

  let policy: ReliefPolicy
  let view: ReliefView?

  init(_ scene: RenderScene, _ policy: ReliefPolicy, _ view: ReliefView?) {
    self.policy = policy
    self.view = view
    assets = scene.objects.map { AssetKey($0, policy, view) }
  }

  func matches(_ scene: RenderScene) -> Bool {
    assets.count == scene.objects.count && zip(assets, scene.objects).allSatisfy { $0 == AssetKey($1, policy, view) }
  }
}

private final class MeshletRefinement: Sendable {
  let objects: [SceneObject]
  let result = OSAllocatedUnfairLock<Result<MeshletStreams, Error>?>(initialState: nil)

  init(objects: [SceneObject]) { self.objects = objects }
}

// Created with fresh buffers on one worker, transferred once under the job lock.
// Only the render thread submits or mutates them after publication.
private struct MeshletStreams: @unchecked Sendable {
  let builder: MeshletBuilder
  let movingBatches: (any MTLBuffer)?
  let remap, local, batches, jobs: any MTLBuffer
  let jobCount, scratchBytes: Int
  let buildMilliseconds: Double

  init(_ data: StudioGeometry, _ device: any MTLDevice, elapsed: Double) throws {
    builder = data.builder
    buildMilliseconds = elapsed
    scratchBytes = data.scratchBytes
    movingBatches = data.movingBatches.isEmpty ? nil : try sharedBuffer(data.movingBatches, device: device)
    remap = try sharedBuffer(data.remap, room: data.cuts.points, device: device)
    local = try sharedBuffer(data.local, room: 3 * data.cuts.faces, device: device)
    batches = try sharedBuffer(data.batches, room: data.cuts.patches.count, device: device)
    jobs = try sharedBuffer(data.jobs, device: device)
    jobCount = data.jobs.count
  }
}

/// What the GPU cuts relief from, and where its share of the geometry begins in each stream.
private struct ReliefBuffers {
  let seeds, triangles, pieces, patches, creases, nearby: any MTLBuffer
  let vertices, indices, remap, local, batches: Int
  /// Rest points of bending surfaces come first. After those of all relief, the points of relief on surfaces that bend
  /// follow once more: where relief put them before the surface bent.
  let rests, points: Int
  let bends, frames: (any MTLBuffer)?

  /// What turns the number of a point among those of all relief into that of its place before the surface bent.
  func still(_ asset: ReliefAsset) -> UInt32 { UInt32(rests + points + asset.still) &- UInt32(asset.points.lowerBound) }

  init?(_ data: StudioGeometry, _ device: any MTLDevice) throws {
    guard !data.relief.isEmpty else { return nil }
    let cuts = data.cuts
    seeds = try sharedBuffer(cuts.seeds, device: device)
    triangles = try sharedBuffer(cuts.triangles, device: device)
    pieces = try sharedBuffer(cuts.pieces, device: device)
    patches = try sharedBuffer(cuts.patches, device: device)
    creases = try sharedBuffer(cuts.creases, room: 1, device: device)
    nearby = try sharedBuffer(cuts.nearby, room: 1, device: device)
    rests = data.rests.count
    points = cuts.points
    bends = cuts.bends.isEmpty ? nil : try sharedBuffer(cuts.bends, device: device)
    frames = cuts.bends.isEmpty ? nil : device.makeBuffer(length: cuts.bends.count * MemoryLayout<simd_float4x4>.stride, options: .storageModePrivate)
    vertices = data.vertices.count
    indices = data.indices.count
    remap = data.remap.count
    local = data.local.count
    batches = data.batches.count
  }
}

private final class StudioResources {
  let relief: [ReliefAsset]
  let cut: ReliefBuffers?
  /// Where the points of bending surfaces and of relief lie before they move.
  let rests: (any MTLBuffer)?
  let restOffsets: [AssetKey: UInt32]
  let reliefFaces: Int
  let reliefGrowth: Float
  /// How each surface with relief looked when its points last moved.
  var reliefLooks: [ReliefLook?]
  /// How each that bends was bent then.
  var reliefPoses: [VertexMotion?]
  var streams: MeshletStreams
  var attemptedRefinement = false
  var movingBatches: (any MTLBuffer)? { streams.movingBatches }
  let bindings: (any MTLBuffer)?
  let walkerRanges:[SIMD4<UInt32>]
  let walkerBuffer:(any MTLBuffer)?
  let walkerVertices:Int
  let paletteCount:Int
  let vertices, indices: any MTLBuffer
  /// Water: where its points begin, and what was put there last.
  let fluids: [FluidAsset], fluidStart: Int
  var poured = [AssetKey: WaterMesh](), fluidFaces = [AssetKey: Int]()

  // Read the actual uploaded groups outside timed frames. Connectivity is measured
  // by shared vertex indices, so duplicated seam vertices count as separate islands.
  func metrics() -> [String: Double] {
    let (remap, local, batches, jobs) = (streams.remap, streams.local, streams.batches, streams.jobs)
    let count = batches.length / MemoryLayout<StudioBatch>.stride
    let groups = batches.contents().assumingMemoryBound(to: StudioBatch.self)
    let corners = local.contents().assumingMemoryBound(to: UInt8.self)
    let points = vertices.contents().assumingMemoryBound(to: StudioVertex.self)
    var lo = SIMD4<Float>(repeating: .infinity), hi = -lo
    for i in 0..<(vertices.length / MemoryLayout<StudioVertex>.stride) {
      lo = simd_min(lo, points[i].p)
      hi = simd_max(hi, points[i].p)
    }
    let d = hi - lo
    let diagonal = max(1e-20, length(SIMD3(d.x, d.y, d.z)))
    var components = 0, disconnected = 0
    var radii = [Float]()
    var parent = Array(0..<64)
    for i in 0..<count {
      let batch = groups[i]
      let r = batch.range
      radii.append(batch.bounds.w / diagonal)
      var islands = Int(r.y)
      for j in 0..<islands { parent[j] = j }
      for tri in 0..<Int(r.w) {
        let base = Int(r.z) + tri * 3
        var a = Int(corners[base] & 63)
        while parent[a] != a { a = parent[a] }
        for j in 1...2 {
          var b = Int(corners[base+j] & 63)
          while parent[b] != b { b = parent[b] }
          if a != b { parent[b] = a; islands -= 1 }
        }
      }
      components += islands
      if islands > 1 { disconnected += 1 }
    }
    radii.sort()
    let triangles = Double(indices.length / 12)
    let refs = Double(remap.length / 4)
    let bytes = [vertices, indices, remap, local, batches, jobs, placements].reduce(0) { $0 + $1.length }
    return [
      "buildMs": streams.buildMilliseconds, "scratchBytes": Double(streams.scratchBytes), "geometryBytes": Double(bytes),
      "groups": Double(count), "trianglesPerGroup": triangles / Double(count),
      "verticesPerGroup": refs / Double(count), "referencesPerTriangle": refs / triangles,
      "radiusP50": Double(radii[count/2]), "radiusP95": Double(radii[count*95/100]),
      "islandsPerGroup": Double(components) / Double(count), "disconnected": Double(disconnected) / Double(count)
    ]
  }

  /// Tells these resources from others.
  let number = UUID()
  /// Where the copies were when these were made, and which `moves` of each object's that is. A frame that has them somewhere else brings places of its own.
  let placements: any MTLBuffer, moves: [UUID?]
  let gridSpecs: (any MTLBuffer)?
  let hasGrids: Bool
  /// Whether the GPU has written the places of the grids into `placements`.
  var hasMadeGrids = false
  /// See `StudioGeometry`.
  let turnedStart: Int, firstCopies: [Int]
  /// How many groups of triangles the copies with turns of their own have together.
  let turnedJobs: Int
  var hasTurned: Bool { placements.length > 16 * turnedStart }
  var jobCount: Int { streams.jobCount }
  let spans: [AssetKey:Range<Int>]
  var maps, atlas: (any MTLBuffer)?
  var world = SIMD4<UInt32>.zero
  /// The textures of the pictures that come from files, and the number of each. Number 0 is an even grey.
  private var textures = [any MTLTexture]()
  private var pictures: [UUID: UInt32]?
  /// Their handles, then what the shader starts from: where the old atlas and the handles are.
  private var handles, images: (any MTLBuffer)?
  private var versions = [UUID?]()
  private var offsets = [UUID: SIMD4<UInt32>]()
  /// The parts of every object's material that its program is made from, as they were last frame.
  private struct Look {
    var graph: MaterialGraph?
    var relief: MaterialRelief?
    var numbers: SIMD8<Float>
    var soft: SIMD16<Float>
    /// What controls had set of it. Not part of `matches`: it only changes numbers.
    var driven: [String: Float]?
    init(_ o: SceneObject) {
      let m = o.material
      driven = o.driven
      graph = m.graph
      relief = m.relief
      numbers = Self.numbers(m)
      soft = Self.soft(m)
    }
    static func soft(_ m: SceneMaterial) -> SIMD16<Float> {
      let c = m.sheenColor ?? SIMD3(repeating: -1), r = m.subsurfaceRadius ?? SIMD3(repeating: -1)
      return [m.sheen ?? 0, m.sheenRoughness ?? -1, m.subsurface ?? 0, c.x, c.y, c.z, r.x, r.y, r.z, 0, 0, 0, 0, 0, 0, 0]
    }
    static func numbers(_ m: SceneMaterial) -> SIMD8<Float> {
      let g = m.grain ?? .zero
      return [m.coat ?? 0, m.coatRoughness ?? -1, m.anisotropy ?? 0, m.transmissionRoughness ?? 0, g.x, g.y, g.z, m.turned == true ? 1 : 0]
    }
    func matches(_ m: SceneMaterial) -> Bool { graph == m.graph && relief == m.relief && numbers == Self.numbers(m) && soft == Self.soft(m) }
  }
  private var looks = [Look]()
  private var programs: (any MTLBuffer)?
  /// The programs that controls set numbers of. Each belongs to one object. The steps are those of every program, kept only for these.
  private var driving = [(object: Int, rows: Range<Int>)]()
  private var steps = [MaterialStep]()
  /// How often a program has been written over because controls moved.
  private(set) var driven = 0
  private let fades = BumpFades()
  /// Whether any object needs the shaders with patterns and layers.
  var layered: Bool { variant.kind != .plain }
  private(set) var variant = StudioVariant()
  private(set) var programmed = false
  /// Whether a pattern decides what lets light through.
  private(set) var glassy = false
  /// Whether glass may be frosted.
  private(set) var frosted = false
  /// Rises whenever a material's program changes.
  private(set) var generation: UInt32 = 0
  convenience init(_ scene: RenderScene, _ device: any MTLDevice, builder: MeshletBuilder, store: GeometryStore, refined: Bool, policy: ReliefPolicy, view: ReliefView?) throws {
    let start = DispatchTime.now().uptimeNanoseconds
    let data = try StudioGeometry(scene.objects, builder: builder, store: store, refined: refined, policy: policy, view: view)
    try self.init(data, device, elapsed: Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
  }
  init(_ data: StudioGeometry, _ device: any MTLDevice, elapsed: Double) throws {
    streams = try MeshletStreams(data, device, elapsed: elapsed)
    bindings=data.bindings.isEmpty ? nil : try sharedBuffer(data.bindings,device:device)
    paletteCount=data.paletteCount
    walkerRanges=data.walkerRanges
    walkerVertices=data.walkerRanges.reduce(0){$0+Int($1.y*$1.z)}
    walkerBuffer=data.walkerRanges.isEmpty ? nil:try sharedBuffer(data.walkerRanges,device:device)
    relief = data.relief
    reliefFaces = data.cuts.faces
    reliefGrowth = data.reliefGrowth
    reliefLooks = Array(repeating: nil, count: data.relief.count)
    reliefPoses = Array(repeating: nil, count: data.relief.count)
    cut = try ReliefBuffers(data, device)
    rests = data.rests.isEmpty && cut == nil ? nil : try sharedBuffer(data.rests, room: data.cuts.points + data.stills, device: device)
    restOffsets = data.restOffsets
    vertices = try sharedBuffer(data.vertices, room: data.cuts.points + data.fluidPoints, device: device)
    indices = try sharedBuffer(data.indices, room: 3 * (data.cuts.faces + data.fluidFaces), device: device)
    (fluids, fluidStart) = (data.fluids, data.vertices.count + data.cuts.points)
    placements = try sharedBuffer(data.placements,device:device)
    moves = data.moves
    (turnedStart, firstCopies) = (data.turnedStart, data.firstCopies)
    turnedJobs = data.turnedJobs
    hasGrids = data.gridSpecs.contains { $0.y != 0 }
    gridSpecs = hasGrids ? try sharedBuffer(data.gridSpecs,device:device) : nil
    spans = data.spans
  }
  func bindGeometry(_ slot: FrameSlot) {
    func bind(_ b: any MTLBuffer,_ index:Int) { slot.use(b); slot.table.setAddress(b.gpuAddress,index:index) }
    bind(vertices,0); bind(indices,4); bind(streams.remap,5); bind(streams.local,6)
    bind(streams.batches,7); bind(streams.jobs,8); bind(slot.placements(self),13)
    if let rests { bind(rests, 16) }
  }
  /// Makes the textures of the scene's image files, unless they are the same as before.
  @discardableResult
  func loadPictures(_ scene: RenderScene, _ device: any MTLDevice) throws -> [UUID: UInt32] {
    var found = [UUID: SceneImage]()
    func add(_ image: SceneImage?) { if let image, image.file != nil { found[image.id] = image } }
    add(scene.world?.image)
    for o in scene.objects {
      let m = o.material
      add(m.baseMap); add(m.metalRoughMap); add(m.normalMap); add(m.emissionMap)
      if let graph = m.graph { for node in graph.nodes { if node.kind == .image { add(node.image) } } }
    }
    if let pictures, pictures.count == found.count, found.keys.allSatisfy({ pictures[$0] != nil }) { return pictures }
    let list = found.values.sorted { $0.id.uuidString < $1.id.uuidString }
    let grey = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
    grey.storageMode = .shared
    grey.swizzle = MTLTextureSwizzleChannels(red: .red, green: .red, blue: .red, alpha: .one)
    guard let blank = textures.first ?? device.makeTexture(descriptor: grey) else { throw StudioError.invalid("Image allocation failed.") }
    blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8(128)], bytesPerRow: 1)
    textures = [blank] + (try PictureStore.shared.textures(list, device))
    handles = try sharedBuffer(textures.map(\.gpuResourceID), device: device)
    images = nil
    let numbers = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1.id, UInt32($0 + 1)) })
    pictures = numbers
    return numbers
  }
  /// Bytes on the GPU of the pictures from files.
  var pictureBytes: Int { textures.reduce(0) { $0 + $1.allocatedSize } }

  /// What the shader calls `Images`.
  func bindPictures(_ slot: FrameSlot, _ index: Int) {
    if images == nil {
      let buffer = slot.command.device.makeBuffer(length: 24, options: .storageModeShared)!
      let addresses = [atlas?.gpuAddress ?? 0, handles?.gpuAddress ?? 0, fades.tables?.gpuAddress ?? 0]
      addresses.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
      images = buffer
    }
    if let atlas { slot.use(atlas) }
    if let handles { slot.use(handles) }
    if let tables = fades.tables { slot.use(tables) }
    for texture in textures { slot.use(texture) }
    slot.use(images!)
    slot.table.setAddress(images!.gpuAddress, index: index)
  }

  func bindMaterials(_ scene: RenderScene, _ keys: [AssetKey], slot: FrameSlot, device: any MTLDevice) throws {
    var ids: [UUID?] = [scene.world?.image?.id]
    for o in scene.objects {
      ids.append(o.material.baseMap?.id); ids.append(o.material.metalRoughMap?.id); ids.append(o.material.normalMap?.id); ids.append(o.material.emissionMap?.id)
    }
    // An unchanged graph shares its storage with last frame's, so this compares a pointer for each object.
    // Read in place: a copy of every object costs more than the comparison.
    let sameLooks = looks.count == scene.objects.count && scene.objects.withUnsafeBufferPointer { objects in
      looks.withUnsafeBufferPointer { looks in looks.indices.allSatisfy { looks[$0].matches(objects[$0].material) } }
    }
    if ids != versions || !sameLooks { try loadPictures(scene, device) }
    if ids != versions {
      var pixels = Data(count:8)
      offsets.removeAll()
      func store(_ image: SceneImage?) throws {
        guard let image, image.file == nil, offsets[image.id] == nil else { return }
        guard image.valid, pixels.count+image.pixels.count <= min(device.maxBufferLength,Int(UInt32.max)) else {
          throw StudioError.invalid("Image atlas exceeds memory budget.")
        }
        let range = SIMD4<UInt32>(UInt32(pixels.count/8),UInt32(image.width),UInt32(image.height),0)
        pixels.append(image.pixels); offsets[image.id] = range
      }
      try store(scene.world?.image)
      for o in scene.objects {
        for image in [o.material.baseMap, o.material.metalRoughMap, o.material.normalMap, o.material.emissionMap] { try store(image) }
      }
      guard let buffer = pixels.withUnsafeBytes({ device.makeBuffer(bytes:$0.baseAddress!,length:$0.count,options:.storageModeShared) }) else {
        throw StudioError.invalid("Image allocation failed.")
      }
      atlas = buffer
      images = nil
    }
    if ids != versions || !sameLooks {
      var records = [SIMD4<UInt32>]()
      /// Where the shader finds a picture: among the textures, or in the atlas.
      func place(_ image: SceneImage?) -> SIMD4<UInt32> {
        guard let image else { return .zero }
        if let number = pictures?[image.id] { return [number, UInt32(image.width), UInt32(image.height), 1] }
        return offsets[image.id] ?? .zero
      }
      world = place(scene.world?.image)
      // Its last number counts meshlets, so this says that it is a texture.
      if world.w != 0 { world.x |= 1 << 31 }
      // Row 0 is never a program, so an offset of 0 says there is none.
      var steps = [MaterialStep(code: .zero, data: .zero)]
      var known = [SurfaceKey: SIMD3<UInt32>](), alone = [SIMD3<UInt32>]()
      driving.removeAll()
      // `from` is the program that its table is measured with.
      var bumped = [(row: UInt32, from: UInt32, key: BumpFades.Key, object: Int)]()
      var soft = false, sticks = false, clear = false, rough = false
      looks = scene.objects.map(Look.init)
      let cuts = Dictionary(relief.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
      for (index, o) in scene.objects.enumerated() {
        var textured = o.material.graph?.isMapped == true
        for image in [o.material.baseMap, o.material.metalRoughMap, o.material.normalMap, o.material.emissionMap] {
          let record = place(image)
          records.append(record)
          if record.w != 0 { textured = true }
        }
        var program = SIMD3<UInt32>.zero
        if let key = SurfaceKey(o.material, o.driven) {
          let drives = key.graph?.isDriven == true
          if !drives, let old = known[key] { program = old } else {
            let made = try key.program(pictures ?? [:])
            if made.height != 0 || made.steps[0].code.w != 0 {
              var measured = made, from = UInt32(steps.count)
              if drives {
                // The table is that of the look at rest, whatever controls have set by now: a pose looks the same however it came about.
                let rest = SurfaceKey(o.material)!
                measured = try rest.program(pictures ?? [:])
                if let old = known[rest] { from = old.x } else {
                  known[rest] = [from, measured.surface, measured.height]
                  steps += measured.steps
                }
              }
              bumped.append((UInt32(steps.count), from, BumpFades.Key(measured, key.graph!), index))
            }
            program = [UInt32(steps.count), made.surface, made.height]
            if drives { driving.append((index, steps.count..<(steps.count + made.steps.count))) }
            steps += made.steps
            if drives { alone.append(program) } else { known[key] = program }
            soft = soft || made.steps[0].code.y & 2 != 0
            clear = clear || made.steps[0].code.y & 4 != 0
            rough = rough || made.steps[0].code.y & 8 != 0
          }
        }
        records.append([UInt32(spans[keys[index]]!.lowerBound), program.x, program.y, program.z])
        // Bit 0: the surface before it moved is known. Bit 1: its triangles were cut for relief.
        // Bit 2: it bends. Then what turns the number of a point into that of its rest, and with bit 0 whether the
        // shader has to know how texture coordinates run across it, with bit 1 that the green of its normal map is up.
        // Last, for one with relief that bends, the same for where the relief had put the point before that.
        let lies: UInt32 = (textured ? 1 : 0) | (o.material.normalMap?.role == .normal ? 2 : 0)
        if keys[index].relief != nil, let cut, let asset = cuts[keys[index]] {
          records.append([
            asset.bends ? 7 : 3, UInt32(cut.rests) &- UInt32(cut.vertices), lies,
            asset.bends ? cut.still(asset) &- UInt32(cut.vertices) : 0,
          ])
        } else if program.y >> 16 != 0 || program.z >> 16 != 0, let offset = restOffsets[keys[index]] {
          records.append([5, offset, lies, 0])
          sticks = true
        } else { records.append([0, 0, lies, 0]) }
      }
      let numbers = try fades.numbers(bumped.map { ($0.key, $0.object, spans[keys[$0.object]]!.count / 3, $0.from) }, device)
      for (one, number) in zip(bumped, numbers) { steps[Int(one.row)].code.z = number }
      images = nil
      maps = try sharedBuffer(records,device:device)
      programs = try sharedBuffer(steps,device:device)
      self.steps = driving.isEmpty ? [] : steps
      variant = StudioVariant(
        sticks || scene.objects.contains { $0.material.relief != nil } ? .deep : known.isEmpty && alone.isEmpty ? .plain : .layered,
        pictured: pictures?.isEmpty == false, soft: soft)
      (glassy, frosted) = (clear, rough)
      programmed = (Array(known.values) + alone).contains { $0.y >> 16 != 0 || $0.z >> 16 != 0 }
      generation &+= 1
      versions = ids
    } else {
      try drive(scene, device)
    }
    func bind(_ b: any MTLBuffer,_ index:Int) { slot.use(b); slot.table.setAddress(b.gpuAddress,index:index) }
    bind(maps!,10); bindPictures(slot,11); bind(programs!,14)
  }
  /// Writes what controls have set anew over the constants of the programs it belongs to. A program keeps its length, so nothing
  /// else changes, and the points that the viewport remembers of other surfaces stay good.
  private func drive(_ scene: RenderScene, _ device: any MTLDevice) throws {
    var written = false
    for (object, rows) in driving {
      let o = scene.objects[object]
      guard o.driven != looks[object].driven, let key = SurfaceKey(o.material, o.driven) else { continue }
      var made = try key.program(pictures ?? [:]).steps
      guard made.count == rows.count else { throw StudioError.invalid("The material of \(o.name) changed its shape while controls moved it.") }
      let old = steps[rows.lowerBound].code
      made[0].code.x |= (old.x >> 1 &+ 1) << 1
      made[0].code.z = old.z
      steps.replaceSubrange(rows, with: made)
      looks[object].driven = o.driven
      written = true
      driven += 1
    }
    // A frame in flight keeps the old ones.
    if written { programs = try sharedBuffer(steps, device: device) }
  }
  /// Fills the tables of bumps that are new. After `bindMaterials`, before anything is shaded.
  func encodeFades(_ slot: FrameSlot, _ library: any MTLLibrary, _ device: any MTLDevice) throws {
    try fades.encode(slot, library, device)
  }
}

/// How much of their slope a material's bumps lose where a pixel is too wide for them, so that they can
/// widen its highlights instead. A table is worked out on the GPU once for every kind of bumps, by
/// `studioFades`, on the first surface that has them.
private final class BumpFades {
  /// What the slopes depend on: the steps that give them, and the pictures these read by number.
  struct Key: Hashable {
    let steps: [MaterialStep]
    let pictures: [UUID]
    init(_ program: (steps: [MaterialStep], surface: UInt32, height: UInt32), _ graph: MaterialGraph) {
      let first = 2 + Int(program.surface & 0xffff) + Int(program.surface >> 16), tilts = program.steps[0].code.w != 0
      steps = [MaterialStep(code: .zero, data: [program.steps[1].data.w, 0, 0, 0])] + program.steps[(tilts ? 2 : first)...]
      pictures = graph.nodes.compactMap(\.image?.id)
    }
  }
  private struct Job {
    var out: UInt64
    var object, triangles: UInt32
    /// Where the program starts.
    var row, spare: UInt32
  }
  static let widths = 16
  private var known = [Key: UInt32]()
  private var waiting = [Job]()
  private var room = 0
  private(set) var tables: (any MTLBuffer)?
  private var pipeline: (any MTLComputePipelineState)?

  /// The number of each one's table. Number 0 is none.
  func numbers(_ list: [(key: Key, object: Int, triangles: Int, row: UInt32)], _ device: any MTLDevice) throws -> [UInt32] {
    if known.count + list.count >= room {
      // An edit by hand leaves a table behind for every step of it. A frame in flight keeps the old ones.
      known.removeAll()
      waiting.removeAll()
      room = max(512, 2 * list.count + 1)
      tables = device.makeBuffer(length: room * Self.widths * 8, options: .storageModeShared)
    }
    guard let tables else { throw StudioError.invalid("Material allocation failed.") }
    return list.map { one in
      if let number = known[one.key] { return number }
      let number = UInt32(known.count + 1)
      known[one.key] = number
      waiting.append(Job(out: tables.gpuAddress + UInt64(Int(number) * Self.widths * 8), object: UInt32(one.object), triangles: UInt32(one.triangles), row: one.row, spare: 0))
      return number
    }
  }

  func encode(_ slot: FrameSlot, _ library: any MTLLibrary, _ device: any MTLDevice) throws {
    guard !waiting.isEmpty else { return }
    if pipeline == nil {
      let descriptor = MTL4ComputePipelineDescriptor()
      descriptor.computeFunctionDescriptor = studioFunction("studioFades", library, StudioVariant(.deep, pictured: true))
      pipeline = try device.makeCompiler(descriptor: MTL4CompilerDescriptor()).makeComputePipelineState(descriptor: descriptor)
    }
    let jobs = try sharedBuffer(waiting, device: device)
    slot.use(jobs)
    slot.table.setAddress(jobs.gpuAddress, index: 12)
    guard let encoder = slot.command.makeComputeCommandEncoder() else { throw StudioError.invalid("Material encoding failed.") }
    // The surfaces may have been cut, posed or placed a moment ago.
    encoder.barrier(afterQueueStages: .dispatch, beforeStages: .dispatch)
    encoder.setComputePipelineState(pipeline!)
    encoder.setArgumentTable(slot.table)
    encoder.dispatchThreadgroups(threadgroupsPerGrid: MTLSize(width: Self.widths, height: waiting.count, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
    encoder.endEncoding()
    waiting.removeAll()
  }
}

/// One temporal history per viewport. Raw accumulated energy remains independent of the scaler.
private final class StudioDenoiser: @unchecked Sendable {
  let size: SIMD2<Int>
  let scaler: any MTL4FXTemporalDenoisedScaler
  let textures: [any MTLTexture]
  let guide, resolve: any MTLComputePipelineState
  let variant: StudioVariant
  /// Samples this history has seen. The guides are their average.
  var fed = 0
  init(_ device: any MTLDevice,_ library:any MTLLibrary,_ size:SIMD2<Int>,_ variant:StudioVariant) throws {
    self.size = size
    self.variant = variant
    guard size.min() >= 64, MTLFXTemporalDenoisedScalerDescriptor.supportsMetal4FX(device) else {
      throw StudioError.invalid("MetalFX denoising unavailable for this device or size.")
    }
    let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    func kernel(_ name:String) throws -> any MTLComputePipelineState {
      let d=MTL4ComputePipelineDescriptor()
      d.computeFunctionDescriptor=studioFunction(name,library,variant)
      return try compiler.makeComputePipelineState(descriptor:d)
    }
    guide=try kernel("studioGuides")
    resolve=try kernel("studioResolve")
    let d=MTLFXTemporalDenoisedScalerDescriptor()
    d.inputWidth=size.x;d.inputHeight=size.y;d.outputWidth=size.x;d.outputHeight=size.y
    d.colorTextureFormat = .rgba16Float
    d.depthTextureFormat = .r32Float
    d.motionTextureFormat = .rg16Float
    d.normalTextureFormat = .rgba16Float
    d.diffuseAlbedoTextureFormat = .rgba16Float
    d.specularAlbedoTextureFormat = .rgba16Float
    d.roughnessTextureFormat = .r16Float
    d.outputTextureFormat = .rgba16Float
    d.isAutoExposureEnabled=true
    guard let fx=d.makeTemporalDenoisedScaler(device:device,compiler:compiler) else {
      throw StudioError.invalid("MetalFX rejected preview formats.")
    }
    scaler=fx
    func make(_ format:MTLPixelFormat,_ usage:MTLTextureUsage) throws -> any MTLTexture {
      let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:size.x,height:size.y,mipmapped:false)
      desc.storageMode = .private
      desc.usage=usage.union([.shaderRead,.shaderWrite])
      guard let t=device.makeTexture(descriptor:desc) else { throw StudioError.invalid("MetalFX texture allocation failed.") }
      return t
    }
    textures=try [make(.rgba16Float,fx.colorTextureUsage),make(.r32Float,fx.depthTextureUsage),
      make(.rg16Float,fx.motionTextureUsage),make(.rgba16Float,fx.diffuseAlbedoTextureUsage),
      make(.rgba16Float,fx.specularAlbedoTextureUsage),make(.rgba16Float,fx.normalTextureUsage),
      make(.r16Float,fx.roughnessTextureUsage),make(.rgba16Float,fx.outputTextureUsage)]
    fx.colorTexture=textures[0]; fx.depthTexture=textures[1]; fx.motionTexture=textures[2]
    fx.diffuseAlbedoTexture=textures[3]; fx.specularAlbedoTexture=textures[4]; fx.normalTexture=textures[5]
    fx.roughnessTexture=textures[6]; fx.outputTexture=textures[7]; fx.isDepthReversed=false
    fx.motionVectorScaleX=1; fx.motionVectorScaleY=1; fx.preExposure=1
  }
  func encode(_ slot:FrameSlot) throws {
    for (i,t) in textures.enumerated() {
      slot.use(t); slot.table.setTexture(t.gpuResourceID,index:i+1)
    }
    func dispatch(_ pipeline:any MTLComputePipelineState) throws {
      guard let e=slot.command.makeComputeCommandEncoder() else { throw StudioError.invalid("MetalFX encoding failed.") }
      e.barrier(afterQueueStages:[.dispatch,.blit],beforeStages:.dispatch)
      e.setComputePipelineState(pipeline)
      e.setArgumentTable(slot.table)
      e.dispatchThreads(threadsPerGrid:MTLSize(width:size.x,height:size.y,depth:1),threadsPerThreadgroup:MTLSize(width:8,height:8,depth:1))
      e.barrier(afterEncoderStages:.dispatch,beforeEncoderStages:[.dispatch,.blit])
      e.endEncoding()
    }
    try dispatch(guide)
    scaler.shouldResetHistory=fed == 0
    fed += 1
    scaler.encode(commandBuffer:slot.command)
    try dispatch(resolve)
  }
}
