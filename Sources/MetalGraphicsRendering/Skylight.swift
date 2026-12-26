import Foundation
import Metal
import simd

/// A picture of the sky, made ready for what gathers light from more than one side of it: everything but smooth mirrors. The GPU does it once for each
/// picture, and turning the sky or making it stronger needs nothing new.
///
/// `dome` has copies of the picture, each as blurred as a surface of one roughness shows it. The last one is also what a surface scatters. `sun` is the
/// lamp that stands for something small and bright in the picture, which the copies leave out: as light that is only blurred it would cast no shadow.
/// The viewport needs both. The rays of a still meet the picture itself, and `aim` says how often to send one to which place in the sun: they would hardly
/// ever meet it by chance.
final class Skylight {
  /// Compiled when the first picture is shown.
  struct Pipelines {
    let paint, brightest, sun, ring, rings, cover, gather: any MTLComputePipelineState

    init(_ device: any MTLDevice, _ library: any MTLLibrary) throws {
      let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
      func kernel(_ name: String) throws -> any MTLComputePipelineState {
        let descriptor = MTL4ComputePipelineDescriptor()
        descriptor.computeFunctionDescriptor = studioFunction(name, library, StudioVariant(pictured: true, skylit: true))
        return try compiler.makeComputePipelineState(descriptor: descriptor)
      }
      paint = try kernel("studioPaint")
      brightest = try kernel("studioBrightest")
      sun = try kernel("studioSun")
      ring = try kernel("studioRing")
      rings = try kernel("studioRings")
      cover = try kernel("studioCover")
      gather = try kernel("studioGather")
    }
  }

  /// Texels along a side of the cube: `DOMED` in Studio.metal.
  static let side = 256
  /// How many places each copy asks for each of its texels. The wider it gathers, the more it takes, and the fewer texels it has.
  static let places: [UInt32] = [48, 96, 160, 256, 512, 1024]
  /// Into how many rings the picture is cut around its sun, and each of them into how many parts: `RINGS` and `PARTS` in Studio.metal.
  static let rings = 256, parts = 32

  let image: UUID
  let dome: any MTLTexture
  let sun, aim: any MTLBuffer
  /// Whether some frame has it made ready.
  private(set) var isReady = false

  init(_ image: UUID, _ device: any MTLDevice) throws {
    self.image = image
    dome = try Self.cube(device, levels: Self.places.count)
    guard let sun = device.makeBuffer(length: 64, options: .storageModePrivate),
          let aim = device.makeBuffer(length: 16 + Self.rings * (1 + Self.parts) * 4, options: .storageModePrivate) else { throw RenderFailure("Could not allocate the light of the sky.") }
    (self.sun, self.aim) = (sun, aim)
  }

  private static func cube(_ device: any MTLDevice, levels: Int) throws -> any MTLTexture {
    let shape = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba16Float, size: side, mipmapped: true)
    shape.mipmapLevelCount = levels
    (shape.storageMode, shape.usage) = (.private, [.shaderRead, .shaderWrite])
    guard let cube = device.makeTexture(descriptor: shape) else { throw RenderFailure("Could not allocate the light of the sky.") }
    return cube
  }

  /// The six sides of one level, to write.
  private static func sides(_ cube: any MTLTexture, _ level: Int) throws -> any MTLTexture {
    guard let view = cube.makeTextureView(pixelFormat: .rgba16Float, textureType: .type2DArray, levels: level..<level + 1, slices: 0..<6) else {
      throw RenderFailure("Could not allocate the light of the sky.")
    }
    return view
  }

  /// `table` has what `Config` and `Images` are in the shaders. `use` keeps what this needs until the frame is done.
  func encode(_ pipelines: Pipelines, _ command: any MTL4CommandBuffer, _ table: any MTL4ArgumentTable, use: (any MTLAllocation) -> Void) throws {
    let device = command.device, count = Self.places.count
    let whole = try Self.cube(device, levels: 9), flat = try Self.sides(whole, 0)
    let copies = Self.places.enumerated().map { SIMD2(UInt32($0), $1) }
    guard let rows = device.makeBuffer(length: 6 * Self.side * 16, options: .storageModePrivate),
          let which = device.makeBuffer(bytes: copies, length: count * MemoryLayout<SIMD2<UInt32>>.stride, options: .storageModeShared),
          let encoder = command.makeComputeCommandEncoder() else { throw RenderFailure("Could not allocate the light of the sky.") }
    defer { encoder.endEncoding() }
    // The views as well: the place of one that is let go is given to the next texture that is made, and the GPU would write there.
    for one in [whole, flat, rows, which] as [any MTLAllocation] { use(one) }
    func run(_ pipeline: any MTLComputePipelineState, _ size: MTLSize, _ group: MTLSize) {
      encoder.setComputePipelineState(pipeline)
      encoder.setArgumentTable(table)
      encoder.dispatchThreads(threadsPerGrid: size, threadsPerThreadgroup: group)
    }
    func each(_ side: Int) -> MTLSize { MTLSize(width: side, height: side, depth: 6) }
    let tile = MTLSize(width: 8, height: 8, depth: 1), one = MTLSize(width: 1, height: 1, depth: 1)
    func next() { encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch) }

    table.setTexture(flat.gpuResourceID, index: 0)
    run(pipelines.paint, each(Self.side), tile)
    next()
    table.setAddress(rows.gpuAddress, index: 17)
    run(pipelines.brightest, MTLSize(width: 6 * Self.side, height: 1, depth: 1), MTLSize(width: 32, height: 1, depth: 1))
    next()
    table.setTexture(whole.gpuResourceID, index: 0)
    run(pipelines.sun, one, one)
    next()
    table.setAddress(aim.gpuAddress, index: 17)
    run(pipelines.ring, MTLSize(width: Self.rings, height: 1, depth: 1), MTLSize(width: 32, height: 1, depth: 1))
    next()
    run(pipelines.rings, one, one)
    table.setTexture(flat.gpuResourceID, index: 0)
    run(pipelines.cover, each(Self.side), tile)
    encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .blit)
    encoder.generateMipmaps(texture: whole)
    encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
    table.setTexture(whole.gpuResourceID, index: 0)
    for level in 0..<count {
      let copy = try Self.sides(dome, level)
      use(copy)
      table.setTexture(copy.gpuResourceID, index: 1)
      table.setAddress(which.gpuAddress + UInt64(level * MemoryLayout<SIMD2<UInt32>>.stride), index: 17)
      run(pipelines.gather, each(Self.side >> level), tile)
    }
    // Whatever is drawn from now on, in later frames too, waits until this is done.
    encoder.barrier(afterStages: .dispatch, beforeQueueStages: [.dispatch, .fragment], visibilityOptions: .device)
    isReady = true
  }
}
