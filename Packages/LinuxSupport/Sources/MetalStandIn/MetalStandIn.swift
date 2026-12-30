public import Foundation
internal import Synchronization

/// As much of Metal, under its names, as `MetalGraphicsEffects` and `MetalGraphicsHair` use, for a machine without it: air, fire and hair are worked out by the same Swift there, and by the same shaders.
///
/// There are only the names here. What is behind them comes from the app, which knows a GPU: it sets `standInDevice`, as the Renderer does for NVIDIA's. Whoever makes one
/// may take its barriers and residency sets for nothing when its work comes one after the other anyway and its memory is always there.
public let standInDevice = StandInDevice()
public final class StandInDevice: Sendable {
  private let state = Mutex<(@Sendable () throws -> any MTLDevice)?>(nil), found = Mutex<Result<any MTLDevice, any Error>?>(nil)
  /// Is asked once, when somebody needs the device.
  public func set(_ make: @escaping @Sendable () throws -> any MTLDevice) {
    state.withLock { $0 = make }
    found.withLock { $0 = nil }
  }
  /// The device, or why there is none.
  public func get() throws -> any MTLDevice {
    try found.withLock { found in
      if let found { return try found.get() }
      guard let make = state.withLock({ $0 }) else { throw NoDevice() }
      let made = Result { try make() }
      found = made
      return try made.get()
    }
  }
  public struct NoDevice: LocalizedError { public var errorDescription: String? { "There is no GPU for this." } }
}
public func MTLCreateSystemDefaultDevice() -> (any MTLDevice)? { try? standInDevice.get() }

#if !canImport(ObjectiveC)
/// Nothing waits for its end without Objective-C.
public func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result { try body() }
#endif

// MARK: numbers

public struct MTLSize: Equatable, Sendable {
  public var width: Int, height: Int, depth: Int
  public init(width: Int, height: Int, depth: Int) { (self.width, self.height, self.depth) = (width, height, depth) }
}
public struct MTLOrigin: Equatable, Sendable {
  public var x = 0, y = 0, z = 0
  public init() {}
  public init(x: Int, y: Int, z: Int) { (self.x, self.y, self.z) = (x, y, z) }
}
public struct MTLRegion: Equatable, Sendable {
  public var origin: MTLOrigin, size: MTLSize
  public init(origin: MTLOrigin, size: MTLSize) { (self.origin, self.size) = (origin, size) }
}
public func MTLRegionMake3D(_ x: Int, _ y: Int, _ z: Int, _ width: Int, _ height: Int, _ depth: Int) -> MTLRegion {
  MTLRegion(origin: MTLOrigin(x: x, y: y, z: z), size: MTLSize(width: width, height: height, depth: depth))
}
/// What a shader finds a texture by, when it stands in a struct in memory.
public struct MTLResourceID: Hashable, Sendable {
  public var _impl: UInt64
  public init(_impl: UInt64) { self._impl = _impl }
}

public enum MTLPixelFormat: Sendable { case r16Float, rg16Float, rgba16Float, r16Uint, rg16Uint, r32Uint }
public enum MTLTextureType: Sendable { case type3D }
public enum MTLStorageMode: Sendable { case shared, `private` }
public enum MTLSparsePageSize: Sendable { case size16 }
public enum MTLSparseTextureMappingMode: Sendable { case map, unmap }
public enum MTLHeapType: Sendable { case placement }
public enum MTLHazardTrackingMode: Sendable { case untracked }
public enum MTLGPUFamily: Sendable { case metal4 }
public enum MTL4CounterHeapType: Sendable { case timestamp }
public enum MTL4TimestampGranularity: Sendable { case relaxed, precise }
public struct MTLTextureUsage: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let shaderRead = Self(rawValue: 1), shaderWrite = Self(rawValue: 2)
}
public struct MTLResourceOptions: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let storageModeShared = Self([]), storageModePrivate = Self(rawValue: 32)
}
public struct MTLStages: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let dispatch = Self(rawValue: 1), blit = Self(rawValue: 2), resourceState = Self(rawValue: 4)
}
public struct MTL4VisibilityOptions: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let device = Self(rawValue: 1), resourceAlias = Self(rawValue: 2)
}
public struct MTL4TimestampHeapEntry: BitwiseCopyable, Sendable {
  public var timestamp: UInt64
  public init(timestamp: UInt64) { self.timestamp = timestamp }
}
/// What the GPU's work ended with, when it did not end well.
public struct MTL4CommandQueueError: Error, Sendable {
  public enum Code: Sendable { case timeout, internalError }
  public let code: Code
  public init(_ code: Code) { self.code = code }
}

// MARK: what is asked for

public final class MTLTextureDescriptor {
  public var textureType = MTLTextureType.type3D, pixelFormat = MTLPixelFormat.r16Float, storageMode = MTLStorageMode.shared, usage = MTLTextureUsage.shaderRead
  public var width = 1, height = 1, depth = 1, placementSparsePageSize = MTLSparsePageSize.size16
  public init() {}
}
public final class MTLHeapDescriptor {
  public var type = MTLHeapType.placement, storageMode = MTLStorageMode.private, hazardTrackingMode = MTLHazardTrackingMode.untracked, size = 0
  public var maxCompatiblePlacementSparsePageSize = MTLSparsePageSize.size16
  public init() {}
}
public final class MTLResidencySetDescriptor { public init() {} }
public final class MTL4ArgumentTableDescriptor {
  public var maxBufferBindCount = 0, maxTextureBindCount = 0, initializeBindings = false
  public init() {}
}
public final class MTL4CounterHeapDescriptor {
  public var type = MTL4CounterHeapType.timestamp, count = 0
  public init() {}
}
public struct MTL4UpdateSparseTextureMappingOperation: Sendable {
  public var mode = MTLSparseTextureMappingMode.map, textureRegion = MTLRegionMake3D(0, 0, 0, 0, 0, 0), heapOffset = 0
  public init() {}
}

// MARK: what there is

public protocol MTLAllocation: AnyObject, Sendable { var allocatedSize: Int { get } }
public protocol MTLResource: MTLAllocation {}
public protocol MTLBuffer: MTLResource {
  var length: Int { get }
  var gpuAddress: UInt64 { get }
  func contents() -> UnsafeMutableRawPointer
}
public protocol MTLTexture: MTLResource {
  var width: Int { get }
  var height: Int { get }
  var depth: Int { get }
  var pixelFormat: MTLPixelFormat { get }
  var gpuResourceID: MTLResourceID { get }
  func replace(region: MTLRegion, mipmapLevel: Int, slice: Int, withBytes bytes: UnsafeRawPointer, bytesPerRow: Int, bytesPerImage: Int)
  func getBytes(_ bytes: UnsafeMutableRawPointer, bytesPerRow: Int, bytesPerImage: Int, from region: MTLRegion, mipmapLevel: Int, slice: Int)
}
public protocol MTLHeap: MTLAllocation { var size: Int { get } }
public protocol MTLResidencySet: AnyObject, Sendable {
  func addAllocation(_ allocation: any MTLAllocation)
  func removeAllocation(_ allocation: any MTLAllocation)
  func removeAllAllocations()
  func commit()
}
public protocol MTLSharedEvent: AnyObject, Sendable {
  var signaledValue: UInt64 { get set }
  @discardableResult func wait(untilSignaledValue value: UInt64, timeoutMS milliseconds: UInt64) -> Bool
}
public protocol MTLComputePipelineState: AnyObject, Sendable {}

public protocol MTLDevice: AnyObject, Sendable {
  var name: String { get }
  var registryID: UInt64 { get }
  /// How many bytes of its memory are taken.
  var currentAllocatedSize: Int { get }
  func supportsFamily(_ family: MTLGPUFamily) -> Bool
  func makeBuffer(length: Int, options: MTLResourceOptions) -> (any MTLBuffer)?
  func makeTexture(descriptor: MTLTextureDescriptor) -> (any MTLTexture)?
  func makeHeap(descriptor: MTLHeapDescriptor) -> (any MTLHeap)?
  /// All zero where textures have no memory of their own that comes in tiles.
  func sparseTileSize(textureType: MTLTextureType, pixelFormat: MTLPixelFormat, sampleCount: Int, sparsePageSize: MTLSparsePageSize) -> MTLSize
  func makeResidencySet(descriptor: MTLResidencySetDescriptor) throws -> any MTLResidencySet
  func makeSharedEvent() -> (any MTLSharedEvent)?
  func makeMTL4CommandQueue() -> (any MTL4CommandQueue)?
  func makeCommandAllocator() -> (any MTL4CommandAllocator)?
  func makeCommandBuffer() -> (any MTL4CommandBuffer)?
  func makeArgumentTable(descriptor: MTL4ArgumentTableDescriptor) throws -> any MTL4ArgumentTable
  func makeCounterHeap(descriptor: MTL4CounterHeapDescriptor) throws -> any MTL4CounterHeap
  /// How often its clock ticks in a second.
  func queryTimestampFrequency() -> UInt64
  /// This is not Metal's: all kernels of these files in its language, by their names. `headers` are the files that they include.
  func makeKernels(_ files: [(name: String, text: String)], headers: [String: String]) throws -> [String: any MTLComputePipelineState]
}

extension MTLDevice {
  public func makeBuffer(bytes: UnsafeRawPointer, length: Int, options: MTLResourceOptions) -> (any MTLBuffer)? {
    guard let buffer = makeBuffer(length: length, options: options) else { return nil }
    buffer.contents().copyMemory(from: bytes, byteCount: length)
    return buffer
  }
}
public protocol MTL4CommandAllocator: AnyObject, Sendable { func reset() }
public protocol MTL4ArgumentTable: AnyObject, Sendable {
  func setAddress(_ address: UInt64, index: Int)
  func setTexture(_ texture: MTLResourceID, index: Int)
}
public protocol MTL4CounterHeap: AnyObject, Sendable { func resolveCounterRange(_ range: Range<Int>) throws -> Data? }
public protocol MTL4CommitFeedback {
  var error: (any Error)? { get }
  var gpuStartTime: Double { get }
  var gpuEndTime: Double { get }
}
public final class MTL4CommitOptions {
  public private(set) var handlers = [@Sendable (any MTL4CommitFeedback) -> Void]()
  public init() {}
  public func addFeedbackHandler(_ handler: @escaping @Sendable (any MTL4CommitFeedback) -> Void) { handlers.append(handler) }
}
public protocol MTL4CommandQueue: AnyObject, Sendable {
  func commit(_ commands: [any MTL4CommandBuffer], options: MTL4CommitOptions)
  /// After all that was given to it before.
  func signalEvent(_ event: any MTLSharedEvent, value: UInt64)
  func addResidencySet(_ set: any MTLResidencySet)
  func updateMappings(texture: any MTLTexture, heap: (any MTLHeap)?, operations: [MTL4UpdateSparseTextureMappingOperation])
}
public protocol MTL4CommandBuffer: AnyObject, Sendable {
  func beginCommandBuffer(allocator: any MTL4CommandAllocator)
  func useResidencySet(_ set: any MTLResidencySet)
  func makeComputeCommandEncoder() -> (any MTL4ComputeCommandEncoder)?
  func endCommandBuffer()
}
public protocol MTL4ComputeCommandEncoder: AnyObject {
  func barrier(afterEncoderStages: MTLStages, beforeEncoderStages: MTLStages)
  func barrier(afterQueueStages: MTLStages, beforeStages: MTLStages, visibilityOptions: MTL4VisibilityOptions)
  func barrier(afterStages: MTLStages, beforeQueueStages: MTLStages, visibilityOptions: MTL4VisibilityOptions)
  func setComputePipelineState(_ state: any MTLComputePipelineState)
  /// What is in it is taken when a kernel is dispatched.
  func setArgumentTable(_ table: (any MTL4ArgumentTable)?)
  func setThreadgroupMemoryLength(_ length: Int, index: Int)
  func dispatchThreads(threadsPerGrid: MTLSize, threadsPerThreadgroup: MTLSize)
  func dispatchThreadgroups(threadgroupsPerGrid: MTLSize, threadsPerThreadgroup: MTLSize)
  /// As many groups as three numbers in a buffer say when it is their turn.
  func dispatchThreadgroups(indirectBuffer: UInt64, threadsPerThreadgroup: MTLSize)
  func fill(buffer: any MTLBuffer, range: Range<Int>, value: UInt8)
  func copy(sourceBuffer: any MTLBuffer, sourceOffset: Int, destinationBuffer: any MTLBuffer, destinationOffset: Int, size: Int)
  func copy(sourceBuffer: any MTLBuffer, sourceOffset: Int, sourceBytesPerRow: Int, sourceBytesPerImage: Int, sourceSize: MTLSize,
            destinationTexture: any MTLTexture, destinationSlice: Int, destinationLevel: Int, destinationOrigin: MTLOrigin)
  func copy(sourceTexture: any MTLTexture, sourceSlice: Int, sourceLevel: Int, sourceOrigin: MTLOrigin, sourceSize: MTLSize,
            destinationBuffer: any MTLBuffer, destinationOffset: Int, destinationBytesPerRow: Int, destinationBytesPerImage: Int)
  func writeTimestamp(granularity: MTL4TimestampGranularity, counterHeap: any MTL4CounterHeap, index: Int)
  func endEncoding()
}

extension MTL4ComputeCommandEncoder {
  public func dispatchThreadgroups(indirectBuffer: UInt64, threadsPerThreadgroup: MTLSize) { preconditionFailure("This GPU takes no sizes from its memory.") }
}
