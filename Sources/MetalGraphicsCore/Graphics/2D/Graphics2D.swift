import MetalKit

private struct ShapeArgBuffer {
  package var circles: UInt64 = 0
  package var circlesCount: Int32 = 0

  package var squares: UInt64 = 0
  package var squaresCount: Int32 = 0

  package var lines: UInt64 = 0
  package var linesCount: Int32 = 0

  package var glyphs: UInt64 = 0
  package var glyphsCount: Int32 = 0

  package var images: UInt64 = 0
  package var imagesCount: Int32 = 0
  /// `MTLResourceID`s of the textures `images` index.
  package var textures: UInt64 = 0

  package var vectors: UInt64 = 0
  package var vectorsCount: Int32 = 0

  /// The `GPUClip`s `Shape.clip` indexes.
  package var clips: UInt64 = 0
  package var clipsCount: Int32 = 0

  package var glasses: UInt64 = 0
  package var glassesCount: Int32 = 0
}

/// One frosted glass panel, laid out as `Glass` in Shaders.metal: a rounded rect filled with
/// the blurred scene behind it, which this frame's passes leave in `regionMin`...`regionMax` of
/// the glass atlas. Rects are min x, min y, max x, max y in centered points, y down.
struct GlassItem {
  package var rect = float4()
  package var radii = float4()
  /// Composited over the blurred backdrop, straight alpha.
  package var tint = float4()
  /// Where atlas texel `regionMin` samples the scene, in centered points.
  package var sceneOrigin = float2()
  /// In texels; an empty region is a glass without a backdrop.
  package var regionMin = float2()
  package var regionMax = float2()
  package var pointsPerTexel: Float = 1
  package var saturation: Float = 1
  package var noise: Float = 0
  package var opacity: Float = 1
  package var depth: Float = 0
  private var padding: Float = 0
  /// The tint at the bottom edge: a vertical gradient from `tint`. Straight alpha.
  package var tintBottom = float4()
  /// A light inner edge, straight alpha, strongest at the top and `rimBottom` of it at the bottom.
  package var rim = float4()
  /// Under the backdrop where it is transparent (a translucent window), straight alpha.
  package var fallback = float4()
  /// The rim's width, in points.
  package var rimWidth: Float = 0
  package var rimBottom: Float = 0
  private var padding2 = float2()

  package init(
    rect: float4, radii: float4, material: GlassMaterial, sceneOrigin: float2, regionMin: float2, regionMax: float2,
    pointsPerTexel: Float, opacity: Float, depth: Float
  ) {
    self.rect = rect
    self.radii = radii
    self.tint = material.tint
    self.tintBottom = material.tintBottom ?? material.tint
    self.rim = material.rim
    self.rimWidth = material.rimWidth
    self.rimBottom = material.rimBottom
    self.fallback = material.fallback
    self.sceneOrigin = sceneOrigin
    self.regionMin = regionMin
    self.regionMax = regionMax
    self.pointsPerTexel = pointsPerTexel
    self.saturation = material.saturation
    self.noise = material.noise
    self.opacity = opacity
    self.depth = depth
  }

  /// Where the glass covers anything, with a pixel for anti-aliasing.
  package func bounds(pixelsPerPoint: Float) -> BoundingBox2D {
    let aa = 1 / pixelsPerPoint
    return BoundingBox2D(
      center: float2(self.rect.x + self.rect.z, self.rect.y + self.rect.w) * 0.5,
      size: float2(self.rect.z - self.rect.x, self.rect.w - self.rect.y) + 2 * aa
    )
  }
}

/// One glass's backdrop pass, or one direction of its blur, laid out as `GlassPass` in
/// Shaders.metal. Regions are in texels.
private struct GlassPass {
  /// Where the region starts in the glass atlas.
  package var atlasOrigin = SIMD2<Int32>()
  package var size = SIMD2<Int32>()
  /// Where texel (0, 0) samples the scene, in centered points.
  package var sceneOrigin = float2()
  package var pointsPerTexel: Float = 1
  /// Only what is drawn below the glass is its backdrop.
  package var maxDepth: Float = 0
  /// The blur's standard deviation, in texels.
  package var sigma: Float = 0
  private var padding: Int32 = 0
  /// (1, 0) for the horizontal blur, (0, 1) for the vertical one.
  package var direction = float2()

  package init(atlasOrigin: SIMD2<Int32>, size: SIMD2<Int32>, sceneOrigin: float2, pointsPerTexel: Float, maxDepth: Float, sigma: Float) {
    self.atlasOrigin = atlasOrigin
    self.size = size
    self.sceneOrigin = sceneOrigin
    self.pointsPerTexel = pointsPerTexel
    self.maxDepth = maxDepth
    self.sigma = sigma
  }
}

/// What a glass's backdrop in the atlas was rendered from: its region and how it samples the
/// scene, and the hash of the shapes below the glass there.
private struct GlassBackdrop {
  package var atlasOrigin = SIMD2<Int32>()
  package var size = SIMD2<Int32>()
  package var sceneOrigin = float2()
  package var pointsPerTexel: Float = 0
  package var sigma: Float = 0
  package var shapes: UInt64 = 0

  package init(_ pass: GlassPass, shapes: UInt64) {
    self.atlasOrigin = pass.atlasOrigin
    self.size = pass.size
    self.sceneOrigin = pass.sceneOrigin
    self.pointsPerTexel = pass.pointsPerTexel
    self.sigma = pass.sigma
    self.shapes = shapes
  }

  /// Whether `pass` lands where this backdrop is and samples the scene the same way.
  package func isInPlace(for pass: GlassPass) -> Bool {
    self.atlasOrigin == pass.atlasOrigin && self.size == pass.size && self.sceneOrigin == pass.sceneOrigin
      && self.pointsPerTexel == pass.pointsPerTexel && self.sigma == pass.sigma
  }
}

/// One entry of the clip table, laid out as `Clip` in Shaders.metal. Rects are min x, min y,
/// max x, max y in centered points, y down.
struct GPUClip: Equatable {
  /// Everything drawn under this clip is inside it: its own rect cut to every clip above.
  /// Shapes outside are rejected, and not filed in the grid at all.
  package var bounds: float4
  /// This clip's own rounded rect, tested only when some radius is not zero.
  package var rect: float4
  /// Corner radii, in `sdRoundedBox`'s order: see `UIShape.radii`.
  package var radii: float4
  /// The next entry up whose rounded rect applies as well, 0 when none does.
  package var rounded: Int32 = 0
  /// A shadow's soft clip: `rect` rounded by `radii`, blurred by this standard deviation in
  /// points, caps the coverage of what is drawn under it. 0 for a hard clip.
  package var blur: Float = 0
  private var padding1: Int32 = 0
  private var padding2: Int32 = 0

  package init(bounds: float4, rect: float4, radii: float4, rounded: Int32, blur: Float = 0) {
    self.bounds = bounds
    self.rect = rect
    self.radii = radii
    self.rounded = rounded
    self.blur = blur
  }
}

public struct DebugData: Sendable {
  public var drawGrid: Bool = false
  public var showFilledCells: Bool = false
  /// Tints what was shaded again lately, over the frame as it is presented: steady where it
  /// keeps redrawing, fading once it stops. What is shaded itself is left as it is.
  public var showDamage: Bool = false
}

public struct SceneData {
  public var windowSize = SIMD2<Int32>()
  public var time = Float()
  public var debug = DebugData()
  /// Under everything, premultiplied. See `Graphics2D.background`.
  package var background = float4(1, 1, 1, 1)
}

/// Where a frame is presented: the drawable the display link handed the frame, which the frame
/// is sized and formatted by. Without one this time, the canvas is still shaded, and the next
/// frame presents it.
public struct FrameTarget {
  public var drawable: CAMetalDrawable?

  public init(drawable: CAMetalDrawable?) {
    self.drawable = drawable
  }

  package var pixelSize: SIMD2<Int>? {
    self.drawable.map { SIMD2($0.texture.width, $0.texture.height) }
  }
}

/// What a shape buffer's upload compares between frames. Each frame the shapes of one type
/// make a key each, in order (`Graphics2D.uploadKey`); the buffer holds last frame's shapes,
/// so the copy starts at the first shape whose key differs, or past the end of the shorter of
/// the two lists.
private struct UploadKeys {
  var keys: [UInt64] = []
  private var last: [UInt64] = []

  mutating func beginFrame() {
    self.keys.removeAll(keepingCapacity: true)
  }

  /// The buffer was made anew: it holds none of last frame's shapes.
  mutating func forgetLastFrame() {
    self.last.removeAll(keepingCapacity: true)
  }

  func firstChanged() -> Int {
    let shared = min(self.keys.count, self.last.count)
    var i = 0
    while i < shared, self.keys[i] == self.last[i] { i += 1 }
    return i
  }

  /// The frame's shapes are in the buffer: they are the next frame's last.
  mutating func endFrame() {
    swap(&self.keys, &self.last)
  }
}

/// The index each shape buffer was last copied from.
package struct UploadStarts: Equatable {
  package var glyphs = 0
  package var images = 0
  package var vectors = 0
}

public final class Graphics2D {
  // `@exclusivity(unchecked)` marks what every draw call touches per shape or per glyph (the
  // shape arrays, their hashes and upload keys, the draw log, depth, clips, shadows, size, theme):
  // the runtime exclusivity check on each was a large part of drawing (docs/HotSpotsPlan.md, H5).
  // A renderer belongs to one window's thread, and no closure run while one of them is being
  // mutated touches the same property (`fileShapes` walks `drawLog` in place and reads only the
  // clips and the grid meanwhile), so no two accesses to one overlap. Keep it so. The attribute
  // covers only accesses compiled in this module: another module reading `size` or `theme` is
  // still checked, so per-element code elsewhere reads them once, or through the inlinable
  // `halfSize` and `currentTextForeground`, whose reads are compiled here.
  @exclusivity(unchecked) private var depth = Float()
  lazy package var grid: GraphicsGrid2D = .init(position: float2(), size: int2(10, 10), cellSize: Float(50), graphics: self)
  package var resizeCb: (() -> Void)?
  
  /// This window's frame timings. See `FrameProfiler`.
  public let profiler = FrameProfiler()
  /// This window's id in profiler recordings (set by its renderer); 0 for a graphics context
  /// with no window.
  public var profilerWindow: UInt32 = 0
  #if MG_PROFILER
  /// Timestamps of the passes of the frame in flight, while recording.
  fileprivate var gpuPassTimer: GPUPassTimer?
  /// Set when the device cannot sample timestamps, so each frame does not try again.
  fileprivate var gpuPassTimerFailed = false
  #endif
  /// This window's vector path atlas. See `VectorBaker`.
  package let vectorBaker = VectorBaker()
  /// The native views this frame placed (`NativeViewHost`), committed after it is drawn.
  package let nativeViews = NativeViewFrame()
  /// What a UI layer caches per window for itself, made on first use: the retained UI's
  /// animated glyph shapes and poses (`AnimatedIconCache`).
  package var uiCache: AnyObject?

  /// The window's size in points, as of the frame's `UIContext.update`.
  @exclusivity(unchecked) public package(set) var size = float2()

  /// Half of `size`: where the window's top left is in the centred space shapes are drawn in.
  /// For per-element drawing in other modules. This module compiles the read, so it carries no
  /// exclusivity check, while `renderer.size` written in another module pays one.
  @inlinable public var halfSize: float2 { self.size * 0.5 }

  /// `textForeground`, read without an exclusivity check from other modules, as `halfSize` is.
  @inlinable public var currentTextForeground: float4? { self.textForeground }
  /// Seconds the window has been drawing for, handed to the shaders.
  public var time: Float = 0
  /// The look to draw with: the window's `UIContext.theme`, handed over at the start of each
  /// render. Drawing code reads colours, materials and radii from here.
  @exclusivity(unchecked) public package(set) var theme: Theme = .light

  /// What shows where nothing is drawn: the theme's window background, or clear in a window that
  /// lets the desktop through (`AppScene.chrome`). A role follows the theme. Output is
  /// premultiplied, as a layer that is not opaque takes it; glass there sees its material's
  /// fallback.
  public var background: float4 = .windowBackground
  /// `background` as the last frame shaded it: a change shades every pixel again.
  private var shadedBackground = float4(-1, -1, -1, -1)

  // The buffers the frame in flight reads by address are not retained by its command buffer.
  deinit {
    self.inFlight?.waitUntilCompleted()
  }

  public init() {
    self.device = GPUDevice.main
    self.commandQueue = self.device.makeCommandQueue()

    do {
      self.library = try self.device.makeDefaultLibrary(bundle: .module)
      //      if let path = Bundle(for: Graphics.self).path(forResource: "default", ofType: "metallib") {
      //        library = try device.makeLibrary(URL: URL(fileURLWithPath: path))
      //      } else {
      //        fatalError("Could not find metallib file in bundle")
      //      }
    } catch {
      fatalError("Could not create Metal library: \(error)")
    }

    self.shapeArgBuffer = self.device.makeBuffer(length: MemoryLayout<ShapeArgBuffer>.stride * 1)
    self.circleBuffer = self.device.makeBuffer(length: MemoryLayout<Circle2D>.stride * 1)
    self.squareBuffer = self.device.makeBuffer(length: MemoryLayout<Square>.stride * 1)
    self.lineBuffer = self.device.makeBuffer(length: MemoryLayout<Line>.stride * 1)
    self.glyphBuffer = self.device.makeBuffer(length: MemoryLayout<Glyph>.stride * 1)
    self.imageBuffer = self.device.makeBuffer(length: MemoryLayout<ImageQuad>.stride * 1)
    self.textureTableBuffer = self.device.makeBuffer(length: MemoryLayout<MTLResourceID>.stride * 1)
    self.vectorBuffer = self.device.makeBuffer(length: MemoryLayout<VectorItem>.stride * 1)
    self.clipBuffer = self.device.makeBuffer(length: MemoryLayout<GPUClip>.stride * 1)
    self.dirtyCellBuffer = self.device.makeBuffer(length: MemoryLayout<Int32>.stride * 1)
    self.glassBuffer = self.device.makeBuffer(length: MemoryLayout<GlassItem>.stride * 1)
    self.glassAtlas = Self.makeGlassTexture(self.device, width: 1, height: 1, label: "Glass atlas")
    self.glassScratchA = Self.makeGlassTexture(self.device, width: 1, height: 1, label: "Glass scratch A")
    self.glassScratchB = Self.makeGlassTexture(self.device, width: 1, height: 1, label: "Glass scratch B")

    do {
      try self.makePipelines(self.library)
    } catch {
      fatalError(String(describing: error))
    }
  }

  private struct PipelineError: Error, CustomStringConvertible {
    let description: String
  }

  /// Builds every pipeline from `library` and swaps them in only once all of them compiled, so a
  /// failed hot reload leaves the previous set untouched.
  private func makePipelines(_ library: MTLLibrary) throws {
    // The main pass comes with and without the glass branch, which costs every pixel
    // occupancy even when no glass is drawn; only a backdrop pass cuts shapes off at a depth.
    func specialised(_ name: String, hasGlass: Bool, cutsAtDepth: Bool) throws -> MTLComputePipelineState {
      let constants = MTLFunctionConstantValues()
      var hasGlass = hasGlass
      var cutsAtDepth = cutsAtDepth
      constants.setConstantValue(&hasGlass, type: .bool, index: 0)
      constants.setConstantValue(&cutsAtDepth, type: .bool, index: 1)
      let function = try library.makeFunction(name: name, constantValues: constants)
      return try self.device.makeComputePipelineState(function: function)
    }
    let pipelineState = try specialised("compute2D", hasGlass: false, cutsAtDepth: false)
    let glassPipeline = try specialised("compute2D", hasGlass: true, cutsAtDepth: false)
    let cellPipeline = try specialised("compute2DCells", hasGlass: false, cutsAtDepth: false)
    let glassCellPipeline = try specialised("compute2DCells", hasGlass: true, cutsAtDepth: false)
    let backdropPipeline = try specialised("backdrop2D", hasGlass: true, cutsAtDepth: true)
    func plain(_ name: String) throws -> MTLComputePipelineState {
      guard let function = library.makeFunction(name: name) else {
        throw PipelineError(description: "No `\(name)` function in the Metal library")
      }
      return try self.device.makeComputePipelineState(function: function)
    }
    let glassBlurPipeline = try plain("glassBlur")
    let stampDamagePipeline = try plain("stampDamage")
    let presentDamagePipeline = try plain("presentDamage")

    self.pipelineState = pipelineState
    self.glassPipeline = glassPipeline
    self.cellPipeline = cellPipeline
    self.glassCellPipeline = glassCellPipeline
    self.backdropPipeline = backdropPipeline
    self.glassBlurPipeline = glassBlurPipeline
    self.stampDamagePipeline = stampDamagePipeline
    self.presentDamagePipeline = presentDamagePipeline
  }

#if DEBUG
  /// Hot reload: rebuilds the pipelines from a freshly compiled library (see `ShaderReloader`).
  /// Runs on the window's thread between frames; command buffers still in flight keep the old
  /// pipelines alive.
  package func reloadShaders(from library: MTLLibrary) throws {
    try self.makePipelines(library)
    self.library = library
    // What is on screen was shaded by the old code.
    self.needsFullDamage = true
  }
#endif

  /// A texture glass backdrops are rendered, blurred and kept in: half floats, so a soft
  /// gradient through the blur does not band.
  private static func makeGlassTexture(_ device: MTLDevice, width: Int, height: Int, label: String) -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .rgba16Float, width: max(width, 1), height: max(height, 1), mipmapped: false
    )
    descriptor.usage = [.shaderRead, .shaderWrite]
    descriptor.storageMode = .private
    guard let texture = device.makeTexture(descriptor: descriptor) else {
      fatalError("Could not create \(label)")
    }
    texture.label = label
    return texture
  }

  public var device: MTLDevice!
  package var commandQueue: MTLCommandQueue!
  package var library: MTLLibrary!
  package var pipelineState: MTLComputePipelineState!
  /// `pipelineState` with the glass branch, for a frame that draws glass.
  private var glassPipeline: MTLComputePipelineState!
  /// `compute2D` over the changed grid cells only, without and with the glass branch.
  private var cellPipeline: MTLComputePipelineState!
  private var glassCellPipeline: MTLComputePipelineState!
  private var backdropPipeline: MTLComputePipelineState!
  private var glassBlurPipeline: MTLComputePipelineState!
  /// `showDamage`: marks the rects a frame shaded with the time, then tints the frame by them.
  private var stampDamagePipeline: MTLComputePipelineState!
  private var presentDamagePipeline: MTLComputePipelineState!

  private var shapeArgBuffer: MTLBuffer!
  /// The glyph and icon atlas texture this frame samples, as its wait for the shared bakes
  /// returned it (`SharedGPUWork.wait`): the atlas may have grown into a newer one since.
  private var glyphAtlas: MTLTexture?

  /// Every shape of the frame in the order it was drawn, one entry each: its type in the top
  /// four bits (`ShapeType2D`) and its index in that type's array below. `endFrame` files
  /// shapes by walking it backwards, so each grid cell gets its shapes topmost first with no
  /// sort. A shape appended to a per-type array without an entry here is never filed.
  @exclusivity(unchecked) private var drawLog: [UInt32] = []
  private static let logIndexMask: UInt32 = 0x0FFF_FFFF

  /// Where the last `endFrame` began copying each shape type into its buffer: the shapes before
  /// it were already there. For tests.
  package private(set) var uploadStarts = UploadStarts()

  @exclusivity(unchecked) private var circles: [Circle2D] = []
  private var circleBuffer: MTLBuffer!
  private var circleBufferCount: Int = 0

  @exclusivity(unchecked) private var squares: [Square] = []
  private var squareBuffer: MTLBuffer!
  private var squareBufferCount: Int = 0

  @exclusivity(unchecked) private var lines: [Line] = []
  private var lineBuffer: MTLBuffer!
  private var lineBufferCount: Int = 0

  @exclusivity(unchecked) private var glyphs: [Glyph] = []
  /// Each glyph's `contentHash`, made where the glyph is: what `mapToGrid` files it under.
  @exclusivity(unchecked) private var glyphHashes: [UInt64] = []
  @exclusivity(unchecked) private var glyphUpload = UploadKeys()
  /// Last frame's glyphs and hashes, kept for `draw(textLayout:…stamp:)` to copy from.
  @exclusivity(unchecked) private var lastGlyphs: [Glyph] = []
  @exclusivity(unchecked) private var lastGlyphHashes: [UInt64] = []
  /// Counts `beginFrame`s: a `TextDrawStamp` made last frame says `frameIndex - 1`.
  @exclusivity(unchecked) private var frameIndex: UInt64 = 0
  /// Texts copied from last frame instead of built, since this renderer was made. What tests read.
  @exclusivity(unchecked) package private(set) var textReplays = 0
  private var glyphBuffer: MTLBuffer!
  private var glyphBufferCount: Int = 0

  @exclusivity(unchecked) private var images: [ImageQuad] = []
  @exclusivity(unchecked) private var imageHashes: [UInt64] = []
  @exclusivity(unchecked) private var imageUpload = UploadKeys()
  private var imageBuffer: MTLBuffer!
  private var imageBufferCount: Int = 0
  /// The textures this frame's images sample, each once, in the order `textureIndex` counts.
  private var imageTextures: [MTLTexture] = []
  /// The frame in flight's `imageTextures`, which its texture table names by ID only: kept
  /// alive until it completes. Swapped with `imageTextures`, so neither array reallocates.
  private var inFlightImageTextures: [MTLTexture] = []
  /// The last command buffer committed, while the GPU may still be running it. The CPU goes on
  /// to the next frame meanwhile and waits for it (`waitForGPU`) only in `endFrame`, before it
  /// rewrites the buffers that frame reads. One frame in flight at most.
  private var inFlight: MTLCommandBuffer?
  /// Whether `inFlight` is a frame, whose GPU time and errors are taken when it completes.
  private var inFlightIsFrame = false
  @exclusivity(unchecked) private var imageContentIDs: [UInt64] = []
  private var imageFences: [(MTLSharedEvent, UInt64)] = []
  private var imageTextureIndices: [ObjectIdentifier: Int32] = [:]
  private var textureTableBuffer: MTLBuffer!
  private var textureTableCount: Int = 0

  @exclusivity(unchecked) private var vectors: [VectorItem] = []
  @exclusivity(unchecked) private var vectorHashes: [UInt64] = []
  @exclusivity(unchecked) private var vectorUpload = UploadKeys()
  private var vectorBuffer: MTLBuffer!
  private var vectorBufferCount: Int = 0

  /// This frame's clips. Entry 0 clips nothing.
  @exclusivity(unchecked) private var clips: [GPUClip] = [Graphics2D.noClip]
  private var clipBuffer: MTLBuffer!
  private var clipBufferCount: Int = 0
  /// Which clip applies from which depth on, in depth order. Draws take increasing depths, so
  /// a shape's clip is the last run that starts at or before its depth — recorded once per
  /// change instead of once per shape.
  @exclusivity(unchecked) private var clipRuns: [(depth: Float, clip: Int32)] = [(0, 0)]
  private static let noClip: GPUClip = {
    let everything = float4(-.greatestFiniteMagnitude, -.greatestFiniteMagnitude, .greatestFiniteMagnitude, .greatestFiniteMagnitude)
    return GPUClip(bounds: everything, rect: everything, radii: .zero, rounded: 0)
  }()

  /// The shadows every draw casts until they are reset, outermost first. Each is drawn just
  /// beneath the shape that casts it. See `ShadowElement`.
  @exclusivity(unchecked) private var shadows: [ShadowState] = []

  /// The blur every draw gets until it is set again, as a standard deviation in points; 0 for
  /// none. Each shape is blurred on its own, analytically, from its distance field, like a
  /// shadow: no pass is added. See `BlurElement`.
  @exclusivity(unchecked) private var blur: Float = 0
  /// The colour texts draw in when nothing nearer sets one: the nearest `TextStyleElement`'s,
  /// which `UIContext` sets before each element renders.
  @exclusivity(unchecked) public package(set) var textForeground: float4? = nil

  /// This frame's frosted glass panels, in depth order, and the backdrop pass each needs; a
  /// glass without a backdrop has no pass.
  private var glasses: [GlassItem] = []
  private var glassBuffer: MTLBuffer!
  private var glassBufferCount: Int = 0
  private var glassPasses: [GlassPass] = []
  /// Which of `glassPasses` run this frame: a backdrop is kept in the atlas from frame to
  /// frame, and rendered again only when what it shows changed. See `damageGlasses`.
  private var glassPassNeeded: [Bool] = []
  /// Each pass's glass bounds, min x, min y, max x, max y, for the glasses above it.
  private var glassPassBounds: [float4] = []
  /// What each pass's backdrop in the atlas was last rendered from, by pass index.
  private var glassBackdrops: [GlassBackdrop] = []
  /// Set when the atlas was made anew: none of its backdrops are there any more.
  private var glassAtlasReset = true
  /// Backdrop passes the last frame ran. For tests.
  private(set) var lastGlassPasses = 0
  /// Every glass's blurred backdrop, each in a region of its own, so a glass above another
  /// samples the lower one's while its own is rendered. Regions are packed in rows in the
  /// glasses' order, the same every frame while the glasses keep their sizes, so a backdrop
  /// still in place is reused; the atlas grows, never shrinks.
  private var glassAtlas: MTLTexture!
  private var glassAtlasCursor = SIMD2<Int>(0, 0)
  private var glassAtlasRowHeight = 0
  /// Where a backdrop is rendered, then blurred along x, before its blur along y lands in the
  /// atlas; as large as the largest region so far.
  private var glassScratchA: MTLTexture!
  private var glassScratchB: MTLTexture!
  /// Texels either side of a glass's own rect the backdrop is rendered over, in standard
  /// deviations of its blur: where the Gaussian has all but vanished.
  private static let glassReach: Float = 3
  /// The coarsest backdrop resolution, as drawable pixels per texel.
  private static let maxGlassDownsample = 8
  /// Largest texture edge Metal allows on every Mac.
  private static let maxTextureSize = 16384

  // MARK: Damage
  //
  // Only the grid cells whose shapes changed since the last frame are shaded again (see
  // `GraphicsGrid2D.dirtyCells`); every other pixel keeps what the frame before left in the
  // target. On screen the target is `canvas`, which outlives the drawables it is copied into.

  /// False shades every pixel every frame, as before damage tracking: for comparing against, and
  /// as a fallback.
  public var partialRendering = true
  /// Set when the target's pixels cannot be trusted to hold the last frame: the next frame
  /// shades all of them.
  private var needsFullDamage = true
  /// The texture the last frame was shaded into, and what it was shaded with.
  private weak var lastTarget: MTLTexture?
  private var lastDebug = DebugData()
  /// Where frames are shaded on screen, before each is copied into its drawable.
  private var canvas: MTLTexture?
  private var dirtyCellBuffer: MTLBuffer!
  private var dirtyCellBufferCount: Int = 0
  /// Each clip's `GPUClip.contentHash`, by index into `clips`.
  private var clipHashes: [UInt64] = []
  /// `dirtyCells` as a mask over the grid, while glass spreads damage.
  private var dirtyMask: [Bool] = []
  /// Whether some glass is shaded this frame, and needs its backdrop.
  private var glassNeedsPasses = false
  /// Cells the last frame shaded: every cell when it shaded the whole target. For tests.
  private(set) var lastDamagedCells = 0
  /// Frames that reached the GPU. For tests.
  private(set) var gpuFrames = 0

  /// While `showDamage` is on: per pixel of the canvas, when it was last shaded, in seconds
  /// since `damageEpoch` plus one, so 0 is never.
  private var damageStamps: MTLTexture?
  private let damageEpoch = CACurrentMediaTime()
  private var lastDamageTime = -Double.infinity
  /// How long the tint takes to fade once an area stops redrawing.
  static package let damageFade: Double = 0.6

  /// True while the damage tint is still fading, and frames must be presented for it even
  /// though nothing changed.
  public var needsDamageFrames: Bool {
    self.sceneData.debug.showDamage && CACurrentMediaTime() - self.lastDamageTime < Self.damageFade
  }

  package enum Damage {
    /// Nothing looks different: no pass runs, nothing is presented.
    case none
    /// Only `grid.dirtyCells` are shaded.
    case cells
    case full
  }

  public var sceneData = SceneData()
  /// Drawable pixels per point, the ratio `compute2D` maps pixels to points with.
  @exclusivity(unchecked) package private(set) var pixelsPerPoint: Float = 1
  // Reported once, so a persistent GPU error doesn't flood the console every frame.
  private var reportedFrameError = false

  package func beginFrame() {
    self.depth = 0
    self.circles.removeAll(keepingCapacity: true)
    self.squares.removeAll(keepingCapacity: true)
    self.lines.removeAll(keepingCapacity: true)
    self.frameIndex &+= 1
    swap(&self.glyphs, &self.lastGlyphs)
    swap(&self.glyphHashes, &self.lastGlyphHashes)
    self.glyphs.removeAll(keepingCapacity: true)
    self.glyphHashes.removeAll(keepingCapacity: true)
    self.glyphUpload.beginFrame()
    self.images.removeAll(keepingCapacity: true)
    self.imageHashes.removeAll(keepingCapacity: true)
    self.imageUpload.beginFrame()
    self.drawLog.removeAll(keepingCapacity: true)
    self.imageTextures.removeAll(keepingCapacity: true)
    self.imageContentIDs.removeAll(keepingCapacity: true)
    self.imageFences.removeAll(keepingCapacity: true)
    self.imageTextureIndices.removeAll(keepingCapacity: true)
    self.vectors.removeAll(keepingCapacity: true)
    self.vectorHashes.removeAll(keepingCapacity: true)
    self.vectorUpload.beginFrame()
    self.clips.removeAll(keepingCapacity: true)
    self.clips.append(Self.noClip)
    self.clipRuns.removeAll(keepingCapacity: true)
    self.clipRuns.append((0, 0))
    self.shadows.removeAll(keepingCapacity: true)
    self.blur = 0
    self.glasses.removeAll(keepingCapacity: true)
    self.glassPasses.removeAll(keepingCapacity: true)
    self.glassAtlasCursor = .zero
    self.glassAtlasRowHeight = 0
  }

  /// Blurs every draw from now on by a Gaussian of standard deviation `sigma`, in points, or
  /// none for 0. Circles and lines, which have no anti-aliased edge to widen, stay sharp.
  package func setBlur(_ sigma: Float) {
    // Under a quarter pixel a blur is invisible next to the anti-aliasing band, and would only
    // trade that band for a harder edge; draw sharp instead.
    self.blur = sigma * self.pixelsPerPoint < 0.25 ? 0 : sigma
  }

  /// Every draw from now on casts `shadow` too, beneath itself and any shadow added before.
  package func addShadow(_ shadow: ShadowState) {
    var shadow = shadow
    shadow.color = self.resolve(shadow.color)
    self.shadows.append(shadow)
  }

  /// Draws from now on cast no shadow.
  package func resetShadows() {
    self.shadows.removeAll(keepingCapacity: true)
  }

  /// Switches to `shadow`'s clip for its copies, and returns the clip to switch back to.
  private func beginShadow(_ shadow: ShadowState) -> Int32 {
    let current = self.clipRuns[self.clipRuns.count - 1].clip
    if shadow.clip >= 0 {
      self.pushClipRun(shadow.clip)
    }
    return current
  }

  private func endShadow(_ shadow: ShadowState, _ clip: Int32) {
    if shadow.clip >= 0 {
      self.pushClipRun(clip)
    }
  }

  /// Draws a shadow of `item` for each shadow set, each above the last, all below what is drawn
  /// next. `alpha` is the opacity of what casts it.
  private func drawShadows(of item: VectorItem, alpha: Float) {
    for shadow in self.shadows {
      var copy = item
      // local = M (p - offset) + t
      copy.row0.z -= simd_dot(float2(item.row0.x, item.row0.y), shadow.offset)
      copy.row1.z -= simd_dot(float2(item.row1.x, item.row1.y), shadow.offset)
      // `item.clip` already reaches as far as the shape's own blur does.
      let sigma = Self.combined(shadow.sigma, item.blur)
      let margin = sigma * ShadowState.reach
      copy.clip = item.clip
        + float4(shadow.offset.x, shadow.offset.y, shadow.offset.x, shadow.offset.y)
        + float4(-margin, -margin, margin, margin)
      copy.color = shadow.color
      copy.color.w *= alpha
      guard copy.color.w > 0 else { continue }
      copy.blur = sigma
      let clip = self.beginShadow(shadow)
      self.append(vector: copy)
      self.endShadow(shadow, clip)
    }
  }

  /// The blur of two Gaussian blurs in a row: their variances add.
  private static func combined(_ a: Float, _ b: Float) -> Float {
    b <= 0 ? a : (a * a + b * b).squareRoot()
  }

  /// A rounded box centred at `center`, window centered, y down, in points, filled in `color`;
  /// what a shadow of a rect is drawn from.
  private func roundedBox(center: float2, half: float2, radii: float4, rotation: Float = 0, color: float4) -> VectorItem {
    let c = cos(rotation)
    let s = sin(rotation)
    // the rotation `compute2D` gives a square, about its center
    let row0 = float2(c, -s)
    let row1 = float2(s, c)
    let extent = float2(abs(c) * half.x + abs(s) * half.y, abs(s) * half.x + abs(c) * half.y) + 1 / self.pixelsPerPoint
    var item = VectorItem()
    item.row0 = float4(row0.x, row0.y, -simd_dot(row0, center), 1)
    item.row1 = float4(row1.x, row1.y, -simd_dot(row1, center), 0)
    item.params0 = float4(0, 0, half.x, half.y)
    item.params1 = simd_clamp(radii, .zero, float4(repeating: min(half.x, half.y)))
    item.color = color
    item.clip = float4(center.x - extent.x, center.y - extent.y, center.x + extent.x, center.y + extent.y)
    item.kind = VectorItem.Kind.roundedBox.rawValue
    item.flags = VectorItem.closedFlag
    return item
  }

  /// Keeps everything drawn from now on inside `min`...`max`, window top left origin, y down,
  /// in points, until the clip is set again or reset.
  public func setClip(min: float2, max: float2) {
    let rect = self.centered(ClipRect(min: min, max: max))
    let current = self.clipRuns[self.clipRuns.count - 1].clip
    guard self.clips[Int(current)].bounds != rect || self.clips[Int(current)].radii != .zero else { return }
    self.pushClipRun(self.addClip(bounds: ClipRect(min: min, max: max), rect: ClipRect(min: min, max: max), radii: .zero, rounded: 0))
  }

  /// Adds a clip to this frame's table and returns its index for `setClip(_:)`. Rects are window
  /// top left origin, y down, in points. What is drawn under it stays inside `bounds`, and inside
  /// `rect` rounded by `radii` — anti-aliased — and inside the rounded rect of entry `rounded`
  /// and the ones it chains to. With `blur`, `rect` is a shadow's soft clip instead: see
  /// `GPUClip.blur`.
  package func addClip(bounds: ClipRect, rect: ClipRect, radii: float4, rounded: Int32, blur: Float = 0) -> Int32 {
    let index = Int32(self.clips.count)
    self.clips.append(GPUClip(
      bounds: self.centered(bounds), rect: self.centered(rect), radii: simd_max(radii, .zero), rounded: rounded,
      blur: max(blur, 0)
    ))
    return index
  }

  /// Keeps everything drawn from now on inside the clip `addClip` returned `index` for.
  package func setClip(_ index: Int32) {
    self.pushClipRun(index)
  }

  private func centered(_ rect: ClipRect) -> float4 {
    let half = self.size * 0.5
    return float4(rect.min.x - half.x, rect.min.y - half.y, rect.max.x - half.x, rect.max.y - half.y)
  }

  /// The clip what is drawn now goes under, as `setClip(_:)` takes it: to put it back after
  /// drawing under a clip of one's own (an embedded immediate region).
  package var currentClipIndex: Int32 { self.clipRuns[self.clipRuns.count - 1].clip }

  /// The current clip's bounds, window top left origin, y down, in points; nil when nothing clips.
  package var currentClipBounds: float4? {
    let index = Int(self.currentClipIndex)
    guard index > 0 else { return nil }
    let b = self.clips[index].bounds
    let half = self.size * 0.5
    return float4(b.x + half.x, b.y + half.y, b.z + half.x, b.w + half.y)
  }

  /// Draws from now on unclipped.
  public func resetClip() {
    self.pushClipRun(0)
  }

  private func pushClipRun(_ clip: Int32) {
    let last = self.clipRuns.count - 1
    if self.clipRuns[last].clip == clip { return }
    if self.clipRuns[last].depth == self.depth {
      // Nothing was drawn under the previous clip.
      self.clipRuns[last].clip = clip
    } else {
      self.clipRuns.append((self.depth, clip))
    }
  }

  /// Files a shape under the grid cells its bounds cover, cut to its clip. A shape clipped away
  /// entirely is not filed at all, which is what keeps long scrolled content cheap to draw.
  ///
  /// `contentHash` is what the shape looks like; the clip it is drawn under is added here.
  private func mapToGrid(
    _ bounds: BoundingBox2D, index: Int, type: ShapeType2D, depth: Float, contentHash: UInt64, run: inout Int
  ) {
    // Walked topmost first, so depths only fall: the run moves down to the last one at or
    // below `depth`, which is the one a walk from the bottom up stops at.
    while run > 0, self.clipRuns[run].depth > depth {
      run -= 1
    }
    let clipIndex = self.clipRuns[run].clip
    let shape = Shape(index: Int32(index), shapeType: type.rawValue, clip: clipIndex, depth: depth)
    var hash = ContentHash()
    hash.add(UInt64(UInt32(bitPattern: type.rawValue)))
    hash.add(contentHash)
    hash.add(self.clipHashes[Int(clipIndex)])
    guard clipIndex != 0 else {
      self.grid.mapShapeBoundingBoxToGrid(bounds, shape, contentHash: hash.value)
      return
    }
    // Bounds are symmetric about their center, so which way y points does not matter here.
    let clip = self.clips[Int(clipIndex)].bounds
    let half = abs(bounds.size) * 0.5
    let lo = simd_max(bounds.center - half, float2(clip.x, clip.y))
    let hi = simd_min(bounds.center + half, float2(clip.z, clip.w))
    guard lo.x < hi.x, lo.y < hi.y else { return }
    self.grid.mapShapeBoundingBoxToGrid(BoundingBox2D(center: (lo + hi) * 0.5, size: hi - lo), shape, contentHash: hash.value)
  }

  /// For tests: whether each stored hash is what hashing its shape now gives, and whether the
  /// draw log names every shape of the frame once.
  package var storedHashesMatch: Bool {
    self.glyphs.indices.allSatisfy { self.glyphHashes[$0] == self.glyphs[$0].contentHash }
      && self.vectors.indices.allSatisfy { self.vectorHashes[$0] == self.vectors[$0].contentHash }
      && self.images.indices.allSatisfy {
        self.imageHashes[$0] == self.images[$0].contentHash(texture: self.imageContentIDs[Int(self.images[$0].textureIndex)])
      }
      && self.glyphHashes.count == self.glyphs.count && self.vectorHashes.count == self.vectors.count
      && self.imageHashes.count == self.images.count
  }

  package var drawLogNamesEveryShapeOnce: Bool {
    let total = self.circles.count + self.squares.count + self.lines.count + self.glyphs.count
      + self.images.count + self.vectors.count + self.glasses.count
    return self.drawLog.count == total && Set(self.drawLog).count == total
  }

  package var glyphCount: Int { self.glyphs.count }

  /// Files every shape under the grid cells it covers, topmost first, by walking the draw-order
  /// log from its end. Shapes drawn at one depth (a text's glyphs and underlines, an icon's
  /// layers) are filed in the order of their type and index, as the sort this replaced left
  /// them, so what is drawn is unchanged.
  private func fileShapes() {
    // Read once: reading a class's stored arrays per shape costs an access check each.
    let circles = self.circles, squares = self.squares, lines = self.lines
    let glyphs = self.glyphs, images = self.images, vectors = self.vectors, glasses = self.glasses
    let glyphHashes = self.glyphHashes, imageHashes = self.imageHashes, vectorHashes = self.vectorHashes
    let pixelsPerPoint = self.pixelsPerPoint
    let indexMask = Self.logIndexMask

    @inline(__always) func depth(_ entry: UInt32) -> Float {
      let i = Int(entry & indexMask)
      switch ShapeType2D(rawValue: Int32(entry >> 28)).unsafelyUnwrapped {
      case .Circle: return circles[i].depth
      case .Square: return squares[i].depth
      case .Line: return lines[i].depth
      case .Glyph: return glyphs[i].depth
      case .Image: return images[i].depth
      case .Vector: return vectors[i].depth
      case .Glass: return glasses[i].depth
      }
    }

    var run = self.clipRuns.count - 1
    self.drawLog.withUnsafeMutableBufferPointer { log in
      var end = log.count
      while end > 0 {
        let groupDepth = depth(log[end - 1])
        var start = end - 1
        var ascending = true
        while start > 0, depth(log[start - 1]) == groupDepth {
          ascending = ascending && log[start - 1] < log[start]
          start -= 1
        }
        if !ascending {
          var group = UnsafeMutableBufferPointer(rebasing: log[start ..< end])
          group.sort()
        }
        for k in start ..< end {
          let entry = log[k]
          let i = Int(entry & indexMask)
          switch ShapeType2D(rawValue: Int32(entry >> 28)).unsafelyUnwrapped {
          case .Circle:
            let item = circles[i]
            self.mapToGrid(item.bounds, index: i, type: .Circle, depth: item.depth, contentHash: item.contentHash, run: &run)
          case .Square:
            let item = squares[i]
            self.mapToGrid(item.bounds, index: i, type: .Square, depth: item.depth, contentHash: item.contentHash, run: &run)
          case .Line:
            let item = lines[i]
            self.mapToGrid(item.bounds, index: i, type: .Line, depth: item.depth, contentHash: item.contentHash, run: &run)
          case .Glyph:
            let item = glyphs[i]
            self.mapToGrid(item.bounds, index: i, type: .Glyph, depth: item.depth, contentHash: glyphHashes[i], run: &run)
          case .Image:
            let item = images[i]
            self.mapToGrid(item.bounds, index: i, type: .Image, depth: item.depth, contentHash: imageHashes[i], run: &run)
          case .Vector:
            let item = vectors[i]
            self.mapToGrid(item.bounds, index: i, type: .Vector, depth: item.depth, contentHash: vectorHashes[i], run: &run)
          case .Glass:
            let item = glasses[i]
            self.mapToGrid(item.bounds(pixelsPerPoint: pixelsPerPoint), index: i, type: .Glass, depth: item.depth, contentHash: item.contentHash, run: &run)
          }
        }
        end = start
      }
    }
  }

  /// Hashes every clip once, each after the rounded clip it chains to, which comes earlier.
  private func hashClips() {
    self.clipHashes.removeAll(keepingCapacity: true)
    for clip in self.clips {
      let rounded = Int(clip.rounded)
      let above = rounded > 0 && rounded < self.clipHashes.count ? self.clipHashes[rounded] : 0
      self.clipHashes.append(clip.contentHash(rounded: above))
    }
  }

  /// A glass shows the scene below it, blurred, from as far as its backdrop reaches. Its
  /// backdrop stays in the atlas from frame to frame, and is rendered again only when it moved
  /// there, samples the scene differently, the shapes below the glass in its reach changed, or
  /// a lower glass it shows was rendered again; all of the glass is shaded again then. What is
  /// drawn above a glass — text typed into it, a caret, a scrolled list — leaves its backdrop
  /// alone. Bottom glass first, so one a glass above samples has already spread its damage.
  private func damageGlasses() {
    self.glassNeedsPasses = false
    self.glassPassNeeded.removeAll(keepingCapacity: true)
    self.glassPassBounds.removeAll(keepingCapacity: true)
    defer { self.glassAtlasReset = false }
    guard !self.glasses.isEmpty else {
      self.glassBackdrops.removeAll(keepingCapacity: true)
      return
    }
    let grid = self.grid
    if self.dirtyMask.count != grid.cells.count {
      self.dirtyMask = Array(repeating: false, count: grid.cells.count)
    } else {
      for i in self.dirtyMask.indices { self.dirtyMask[i] = false }
    }
    for cell in grid.dirtyCells {
      self.dirtyMask[Int(cell)] = true
    }
    var passIndex = 0
    for glass in self.glasses {
      let region = glass.regionMax - glass.regionMin
      guard region.x > 0, region.y > 0, passIndex < self.glassPasses.count else { continue }
      let pass = self.glassPasses[passIndex]
      let bounds = glass.bounds(pixelsPerPoint: self.pixelsPerPoint)
      let boundsMin = bounds.center - abs(bounds.size) * 0.5
      let boundsMax = bounds.center + abs(bounds.size) * 0.5
      let reachMin = glass.sceneOrigin
      let reachMax = glass.sceneOrigin + region * glass.pointsPerTexel

      let last: GlassBackdrop? = passIndex < self.glassBackdrops.count && !self.glassAtlasReset
        ? self.glassBackdrops[passIndex] : nil
      var reachChanged = false
      grid.forEachCell(min: reachMin, max: reachMax) { reachChanged = reachChanged || self.dirtyMask[$0] }
      var shapes = last?.shapes ?? 0
      if last == nil || reachChanged {
        var hash = ContentHash()
        grid.forEachCell(min: reachMin, max: reachMax) { grid.addShapes(inCell: $0, below: pass.maxDepth, to: &hash) }
        shapes = hash.value
      }
      var needed = true
      if let last, last.isInPlace(for: pass), last.shapes == shapes {
        needed = false
        // A lower glass rendered again looks different through this one.
        for lower in 0 ..< passIndex where self.glassPassNeeded[lower] {
          let other = self.glassPassBounds[lower]
          if other.x <= reachMax.x, other.z >= reachMin.x, other.y <= reachMax.y, other.w >= reachMin.y {
            needed = true
            break
          }
        }
      }

      let backdrop = GlassBackdrop(pass, shapes: shapes)
      if passIndex < self.glassBackdrops.count {
        self.glassBackdrops[passIndex] = backdrop
      } else {
        self.glassBackdrops.append(backdrop)
      }
      self.glassPassNeeded.append(needed)
      self.glassPassBounds.append(float4(boundsMin.x, boundsMin.y, boundsMax.x, boundsMax.y))
      passIndex += 1

      if needed {
        self.glassNeedsPasses = true
        grid.forEachCell(min: boundsMin, max: boundsMax) { cell in
          if !self.dirtyMask[cell] {
            self.dirtyMask[cell] = true
            grid.dirtyCells.append(Int32(cell))
            grid.dirtyRects.append(grid.cellRect(cell))
          }
        }
      }
    }
    if self.glassBackdrops.count > passIndex {
      self.glassBackdrops.removeSubrange(passIndex...)
    }
  }

  package func endFrame() {
    let profiler = self.profiler
    // Everything from here on writes what the last frame's GPU work reads: the grid's and the
    // shapes' buffers, the glass textures. That frame has had this one's input, update, layout
    // and draw calls to finish in, so this rarely waits.
    let waitStart = profiler.start()
    Profiler.begin("gpuWait")
    self.waitForGPU()
    Profiler.end("gpuWait")
    profiler.add(.gpuWait, since: waitStart)
    let mappingStart = profiler.start()
    Profiler.begin("gridMapping")
    if let cb = self.resizeCb {
      cb()
      self.resizeCb = nil
    } else {
      self.grid.reset()
    }
    self.hashClips()

    self.fileShapes()

    Profiler.end("gridMapping")
    profiler.add(.gridMapping, since: mappingStart)

    let buffersStart = profiler.start()
    Profiler.begin("gridBuffers")
    self.grid.updateBuffers()
    // Before the damage, which needs to know whether the atlas still holds last frame's backdrops.
    self.growGlassTextures()
    self.damageGlasses()
    Profiler.end("gridBuffers")
    profiler.add(.gridBuffers, since: buffersStart)
    if Profiler.isRecording {
      Profiler.counter("shapes", self.circles.count + self.squares.count + self.lines.count + self.glyphs.count + self.images.count + self.vectors.count + self.glasses.count)
      Profiler.counter("glyphs", self.glyphs.count)
      Profiler.counter("vectors", self.vectors.count)
      Profiler.counter("filedShapes", self.grid.shapesPerCellCount)
      Profiler.counter("dirtyCells", self.grid.dirtyCells.count)
      Profiler.counter("maxPerCell", self.grid.maxShapesPerCell)
    }
    if profiler.isEnabled {
      profiler.set(.shapes, self.circles.count + self.squares.count + self.lines.count + self.glyphs.count + self.images.count + self.vectors.count + self.glasses.count)
      profiler.set(.glyphs, self.glyphs.count)
      profiler.set(.vectors, self.vectors.count)
      profiler.set(.filedShapes, self.grid.shapesPerCellCount)
      profiler.set(.dirtyCells, self.grid.dirtyCells.count)
      profiler.set(.maxPerCell, self.grid.maxShapesPerCell)
    }

    let uploadStart = profiler.start()
    Profiler.begin("upload")
    do {
      if self.circleBufferCount < self.circles.count {
        self.circleBufferCount += self.circles.count + 10
        self.circleBuffer = self.device.makeBuffer(length: MemoryLayout<Circle2D>.stride * self.circleBufferCount)
        self.circleBuffer.label = "Circle buffer"
      }

      self.circleBuffer.contents().copyMemory(from: &self.circles, byteCount: self.circles.byteCount)
    }

    do {
      if self.squareBufferCount < self.squares.count {
        self.squareBufferCount += self.squares.count + 10
        self.squareBuffer = self.device.makeBuffer(length: MemoryLayout<Square>.stride * self.squareBufferCount)
        self.squareBuffer.label = "Square buffer"
      }

      self.squareBuffer.contents().copyMemory(from: &self.squares, byteCount: self.squares.byteCount)
    }

    do {
      if self.lineBufferCount < self.lines.count {
        self.lineBufferCount += self.lines.count + 10
        self.lineBuffer = self.device.makeBuffer(length: MemoryLayout<Line>.stride * self.lineBufferCount)
        self.lineBuffer.label = "Line buffer"
      }

      self.lineBuffer.contents().copyMemory(from: &self.lines, byteCount: self.lines.byteCount)
    }

    do {
      if self.glyphBufferCount < self.glyphs.count {
        self.glyphBufferCount += self.glyphs.count + 10
        self.glyphBuffer = self.device.makeBuffer(length: MemoryLayout<Glyph>.stride * self.glyphBufferCount)
        self.glyphBuffer.label = "Glyph buffer"
        // A new buffer holds nothing of last frame's.
        self.glyphUpload.forgetLastFrame()
      }

      let first = self.glyphUpload.firstChanged()
      self.uploadStarts.glyphs = first
      Self.upload(self.glyphs, from: first, to: self.glyphBuffer)
      self.glyphUpload.endFrame()
    }

    do {
      if self.imageBufferCount < self.images.count {
        self.imageBufferCount += self.images.count + 10
        self.imageBuffer = self.device.makeBuffer(length: MemoryLayout<ImageQuad>.stride * self.imageBufferCount)
        self.imageBuffer.label = "Image buffer"
        self.imageUpload.forgetLastFrame()
      }

      let first = self.imageUpload.firstChanged()
      self.uploadStarts.images = first
      Self.upload(self.images, from: first, to: self.imageBuffer)
      self.imageUpload.endFrame()
    }

    do {
      if self.vectorBufferCount < self.vectors.count {
        self.vectorBufferCount += self.vectors.count + 10
        self.vectorBuffer = self.device.makeBuffer(length: MemoryLayout<VectorItem>.stride * self.vectorBufferCount)
        self.vectorBuffer.label = "Vector buffer"
        self.vectorUpload.forgetLastFrame()
      }

      let first = self.vectorUpload.firstChanged()
      self.uploadStarts.vectors = first
      Self.upload(self.vectors, from: first, to: self.vectorBuffer)
      self.vectorUpload.endFrame()
    }

    do {
      if self.clipBufferCount < self.clips.count {
        self.clipBufferCount += self.clips.count + 10
        self.clipBuffer = self.device.makeBuffer(length: MemoryLayout<GPUClip>.stride * self.clipBufferCount)
        self.clipBuffer.label = "Clip buffer"
      }

      self.clipBuffer.contents().copyMemory(from: &self.clips, byteCount: self.clips.byteCount)
    }

    do {
      if self.glassBufferCount < self.glasses.count {
        self.glassBufferCount += self.glasses.count + 10
        self.glassBuffer = self.device.makeBuffer(length: MemoryLayout<GlassItem>.stride * self.glassBufferCount)
        self.glassBuffer.label = "Glass buffer"
      }

      self.glassBuffer.contents().copyMemory(from: &self.glasses, byteCount: self.glasses.byteCount)
    }

    do {
      if self.textureTableCount < self.imageTextures.count {
        self.textureTableCount += self.imageTextures.count + 10
        self.textureTableBuffer = self.device.makeBuffer(length: MemoryLayout<MTLResourceID>.stride * self.textureTableCount)
        self.textureTableBuffer.label = "Texture table"
      }

      let table = self.textureTableBuffer.contents().bindMemory(to: MTLResourceID.self, capacity: self.imageTextures.count)
      for (i, texture) in self.imageTextures.enumerated() {
        table[i] = texture.gpuResourceID
      }
    }

    let shapeArgPointer = self.shapeArgBuffer.contents().bindMemory(to: ShapeArgBuffer.self, capacity: 1)
    shapeArgPointer.pointee.circles = self.circleBuffer.gpuAddress
    shapeArgPointer.pointee.circlesCount = Int32(self.circles.count)
    shapeArgPointer.pointee.squares = self.squareBuffer.gpuAddress
    shapeArgPointer.pointee.squaresCount = Int32(self.squares.count)
    shapeArgPointer.pointee.lines = self.lineBuffer.gpuAddress
    shapeArgPointer.pointee.linesCount = Int32(self.lines.count)
    shapeArgPointer.pointee.glyphs = self.glyphBuffer.gpuAddress
    shapeArgPointer.pointee.glyphsCount = Int32(self.glyphs.count)
    shapeArgPointer.pointee.images = self.imageBuffer.gpuAddress
    shapeArgPointer.pointee.imagesCount = Int32(self.images.count)
    shapeArgPointer.pointee.textures = self.textureTableBuffer.gpuAddress
    shapeArgPointer.pointee.vectors = self.vectorBuffer.gpuAddress
    shapeArgPointer.pointee.vectorsCount = Int32(self.vectors.count)
    shapeArgPointer.pointee.clips = self.clipBuffer.gpuAddress
    shapeArgPointer.pointee.clipsCount = Int32(self.clips.count)
    shapeArgPointer.pointee.glasses = self.glassBuffer.gpuAddress
    shapeArgPointer.pointee.glassesCount = Int32(self.glasses.count)
    Profiler.end("upload")
    profiler.add(.upload, since: uploadStart)
  }

  /// Shades what changed into `canvas`, then copies all of it into the drawable and presents it.
  /// When nothing changed, the drawable is not presented: the screen keeps showing the last one.
  package func drawData(at target: FrameTarget) {
    let profiler = self.profiler
    defer { profiler.frameEnded() }
    let encodeStart = profiler.start()
    Profiler.begin("encode")
    guard let drawableTexture = target.drawable?.texture else {
      // What this frame shaded never reached the canvas.
      self.needsFullDamage = true
      Profiler.end("encode")
      return
    }
    let canvas = self.canvas(width: drawableTexture.width, height: drawableTexture.height, format: drawableTexture.pixelFormat)
    guard let canvas else {
      Profiler.end("encode")
      return
    }
    let damage = self.takeDamage(for: canvas)
    guard let commandBuffer = self.commandQueue.makeCommandBuffer() else {
      self.needsFullDamage = true
      Profiler.end("encode")
      return
    }
    let stamps = self.damageStamps(like: canvas, commandBuffer)
    guard damage != .none || (stamps != nil && self.needsDamageFrames) else {
      Profiler.end("encode")
      // Bakes and uploads queued for anything not drawn yet still run. The vector bakes reuse
      // their segment buffer next frame, so this one is waited for too, as a frame is.
      _ = SharedGPUWork.shared.flush()
      if self.vectorBaker.hasPendingBakes {
        self.vectorBaker.encodePendingBakes(into: commandBuffer)
        self.submit(commandBuffer, isFrame: false)
      }
      return
    }
    if damage == .none {
      self.encodePendingWork(commandBuffer)
    } else {
      guard self.encodeFrame(into: canvas, commandBuffer, damage: damage) else {
        Profiler.end("encode")
        return
      }
    }
    Profiler.end("encode")
    profiler.add(.encode, since: encodeStart)
    let drawable = target.drawable
    if let stamps {
      if damage != .none {
        self.lastDamageTime = CACurrentMediaTime()
      }
      // Without a drawable the stamps still land; the next frame presents them.
      guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
        self.finishFrame(commandBuffer)
        return
      }
      encoder.label = "Damage tint"
      self.encodeDamageTint(damage, stamps: stamps, canvas: canvas, drawable: drawable, encoder)
      encoder.endEncoding()
      if let drawable {
        commandBuffer.present(drawable)
      }
    } else if let drawable, let blit = self.makeBlitEncoder(commandBuffer, pass: "present") {
      // Without a drawable this time the canvas is still up to date; the next frame copies it.
      let target = drawable.texture
      blit.label = "Canvas to drawable"
      blit.copy(
        from: canvas, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
        sourceSize: MTLSize(width: min(canvas.width, target.width), height: min(canvas.height, target.height), depth: 1),
        to: target, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
      )
      blit.endEncoding()
      commandBuffer.present(drawable)
    }
    self.finishFrame(commandBuffer)
  }

  /// `damageStamps` for `canvas` while `showDamage` is on, made and cleared when first needed;
  /// dropped again once it is off.
  private func damageStamps(like canvas: MTLTexture, _ commandBuffer: MTLCommandBuffer) -> MTLTexture? {
    guard self.sceneData.debug.showDamage else {
      self.damageStamps = nil
      return nil
    }
    if let stamps = self.damageStamps, stamps.width == canvas.width, stamps.height == canvas.height {
      return stamps
    }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r32Float, width: canvas.width, height: canvas.height, mipmapped: false
    )
    descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
    descriptor.storageMode = .private
    guard let stamps = self.device.makeTexture(descriptor: descriptor) else { return nil }
    stamps.label = "Damage stamps"
    let clear = MTLRenderPassDescriptor()
    clear.colorAttachments[0].texture = stamps
    clear.colorAttachments[0].loadAction = .clear
    clear.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    clear.colorAttachments[0].storeAction = .store
    commandBuffer.makeRenderCommandEncoder(descriptor: clear)?.endEncoding()
    self.damageStamps = stamps
    return stamps
  }

  /// Stamps what `damage` shaded with the time, then writes `canvas` into `drawable` tinted
  /// where the stamps are recent.
  private func encodeDamageTint(
    _ damage: Damage, stamps: MTLTexture, canvas: MTLTexture, drawable: CAMetalDrawable?,
    _ encoder: MTLComputeCommandEncoder
  ) {
    var now = Float(CACurrentMediaTime() - self.damageEpoch) + 1
    var windowSize = SIMD2<Int32>(Int32(self.size.x), Int32(self.size.y))
    if damage != .none {
      encoder.setComputePipelineState(self.stampDamagePipeline)
      encoder.setTexture(stamps, index: 0)
      encoder.setBytes(&now, length: MemoryLayout<Float>.stride, index: 0)
      encoder.setBytes(&windowSize, length: MemoryLayout<SIMD2<Int32>>.stride, index: 2)
      if damage == .full {
        let half = self.size * 0.5
        var all = float4(-half.x, -half.y, half.x, half.y)
        encoder.setBytes(&all, length: MemoryLayout<float4>.stride, index: 1)
        self.dispatch(self.stampDamagePipeline, width: stamps.width, height: stamps.height, encoder)
      } else {
        encoder.setBuffer(self.dirtyCellBuffer, offset: 0, index: 1)
        self.dispatchRects(self.stampDamagePipeline, span: self.dirtyRectSpan(stamps), encoder)
      }
    }
    guard let target = drawable?.texture else { return }
    encoder.setComputePipelineState(self.presentDamagePipeline)
    encoder.setTexture(canvas, index: 0)
    encoder.setTexture(stamps, index: 1)
    encoder.setTexture(target, index: 2)
    var fade = Float(Self.damageFade)
    encoder.setBytes(&now, length: MemoryLayout<Float>.stride, index: 0)
    encoder.setBytes(&fade, length: MemoryLayout<Float>.stride, index: 1)
    self.dispatch(self.presentDamagePipeline, width: min(canvas.width, target.width), height: min(canvas.height, target.height), encoder)
  }

  /// A texture the size of the drawable that keeps its pixels from frame to frame. A new one
  /// holds nothing yet, so the frame shades all of it.
  private func canvas(width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture? {
    guard width > 0, height > 0 else { return nil }
    if let canvas = self.canvas, canvas.width == width, canvas.height == height, canvas.pixelFormat == format {
      return canvas
    }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
    descriptor.usage = [.shaderRead, .shaderWrite]
    descriptor.storageMode = .private
    let canvas = self.device.makeTexture(descriptor: descriptor)
    canvas?.label = "Canvas"
    self.canvas = canvas
    self.needsFullDamage = true
    return canvas
  }

  /// What this frame shades of `texture`: everything when its pixels are not the last frame's
  /// or most cells changed anyway, else the changed cells, or nothing at all.
  package func takeDamage(for texture: MTLTexture) -> Damage {
    let debug = self.sceneData.debug
    let debugChanged = debug.drawGrid != self.lastDebug.drawGrid
      || debug.showFilledCells != self.lastDebug.showFilledCells
    let background = self.resolve(self.background)
    var full = self.needsFullDamage || !self.partialRendering || texture !== self.lastTarget || debugChanged
      || background != self.shadedBackground
    self.shadedBackground = background
    self.needsFullDamage = false
    self.lastTarget = texture
    self.lastDebug = debug
    let cellCount = self.grid.cells.count
    let dirty = self.grid.dirtyCells.count
    // Past this, one pass over the whole target costs less than the cells' ragged edges.
    if dirty * 10 >= cellCount * 7 {
      full = true
    }
    if full {
      self.lastDamagedCells = cellCount
      return .full
    }
    self.lastDamagedCells = dirty
    return dirty == 0 ? .none : .cells
  }

  /// Glyphs and icons first laid out this frame are baked, and images first drawn uploaded,
  /// before `compute2D` samples them: by any window, on the shared queue this waits for, and
  /// this window's paths into its own atlas.
  private func encodePendingWork(_ commandBuffer: MTLCommandBuffer) {
    self.glyphAtlas = SharedGPUWork.shared.wait(in: commandBuffer)
    self.vectorBaker.encodePendingBakes(into: commandBuffer)
  }

  /// Encodes this frame's bakes and the shading `damage` asks for into `texture`, which needs
  /// `.shaderWrite` usage and holds the last frame's pixels unless `damage` is `.full`. False
  /// when no encoder could be made; the bakes are committed on their own then.
  package func encodeFrame(into texture: MTLTexture, _ commandBuffer: MTLCommandBuffer, damage: Damage) -> Bool {
    self.encodePendingWork(commandBuffer)
    if damage != .none {
      for (event, value) in self.imageFences {
        commandBuffer.encodeWaitForEvent(event, value: value)
      }
    }
    guard damage != .none, let commandEncoder = self.makeComputeEncoder(commandBuffer, pass: "shapes") else {
      // The bakes are already dequeued, so they still have to run, and the vector bakes'
      // buffer is reused next frame: waited for as a frame is.
      self.submit(commandBuffer, isFrame: false)
      // What the target should hold now was never shaded.
      if damage != .none { self.needsFullDamage = true }
      return false
    }
    self.gpuFrames += 1

    commandEncoder.useResources([self.grid.cellBuffer, self.grid.shapeBuffer, self.circleBuffer, self.squareBuffer, self.lineBuffer, self.glyphBuffer, self.imageBuffer, self.textureTableBuffer, self.vectorBuffer, self.clipBuffer, self.glassBuffer], usage: .read)
    if !self.imageTextures.isEmpty {
      commandEncoder.useResources(self.imageTextures, usage: .read)
    }

    commandEncoder.setTexture(self.glyphAtlas, index: 1)
    commandEncoder.setTexture(self.vectorBaker.sampledTexture, index: 2)
    commandEncoder.setTexture(self.glassAtlas, index: 3)

    self.sceneData.windowSize = SIMD2<Int32>(Int32(self.size.x), Int32(self.size.y))
    self.sceneData.time = self.time
    let background = self.resolve(self.background)
    self.sceneData.background = float4(background.xyz * background.w, background.w)

    commandEncoder.setBytes(&self.sceneData, length: MemoryLayout<SceneData>.stride, index: 0)
    commandEncoder.setBuffer(self.shapeArgBuffer, offset: 0, index: 1)
    commandEncoder.setBuffer(self.grid.gridArgBuffer, offset: 0, index: 2)

    // Lowest glass first, so each one above finds the backdrops below it finished. The encoder
    // dispatches serially, so every pass sees the textures the one before it wrote. A full
    // redraw renders every backdrop too: it follows a lost frame or new shaders as often as a
    // resize, and the atlas may be as stale as the canvas then.
    self.lastGlassPasses = 0
    if damage == .full || self.glassNeedsPasses {
      for (i, pass) in self.glassPasses.enumerated() where damage == .full || (i < self.glassPassNeeded.count && self.glassPassNeeded[i]) {
        self.encodeGlass(pass, commandEncoder)
        self.lastGlassPasses += 1
      }
    }
    if self.profiler.isEnabled {
      self.profiler.set(.glassPasses, self.lastGlassPasses)
    }
    if Profiler.isRecording {
      Profiler.counter("glassPasses", self.lastGlassPasses)
    }

    if damage == .full {
      let pipeline: MTLComputePipelineState = self.glasses.isEmpty ? self.pipelineState : self.glassPipeline
      commandEncoder.setComputePipelineState(pipeline)
      commandEncoder.setTexture(texture, index: 0)
      commandEncoder.setTexture(self.glassAtlas, index: 3)
      self.dispatch(pipeline, width: texture.width, height: texture.height, commandEncoder)
    } else {
      self.dispatchCells(into: texture, commandEncoder)
    }

    commandEncoder.endEncoding()
    return true
  }

  /// Runs `compute2DCells` over the pixels of each of `grid.dirtyRects`: one slice of threads
  /// per rect, each as large as the largest rect's pixels and a little more, since a rect's
  /// edges need not fall on pixel boundaries.
  private func dispatchCells(into texture: MTLTexture, _ encoder: MTLComputeCommandEncoder) {
    let rects = self.grid.dirtyRects
    if self.dirtyCellBufferCount < rects.count {
      self.dirtyCellBufferCount = rects.count + 64
      self.dirtyCellBuffer = self.device.makeBuffer(length: MemoryLayout<float4>.stride * self.dirtyCellBufferCount)
      self.dirtyCellBuffer.label = "Dirty rects"
    }
    rects.withUnsafeBytes { bytes in
      self.dirtyCellBuffer.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
    }

    let pipeline: MTLComputePipelineState = self.glasses.isEmpty ? self.cellPipeline : self.glassCellPipeline
    encoder.setComputePipelineState(pipeline)
    encoder.setTexture(texture, index: 0)
    encoder.setTexture(self.glassAtlas, index: 3)
    encoder.setBuffer(self.dirtyCellBuffer, offset: 0, index: 3)
    self.dispatchRects(pipeline, span: self.dirtyRectSpan(texture), encoder)
  }

  /// The pixels the largest of `grid.dirtyRects` can reach in `texture`, and a little more.
  private func dirtyRectSpan(_ texture: MTLTexture) -> SIMD2<Int> {
    var largest = float2.zero
    for rect in self.grid.dirtyRects {
      largest = simd_max(largest, float2(rect.z - rect.x, rect.w - rect.y))
    }
    let pixelsPerPoint = float2(Float(texture.width), Float(texture.height)) / simd_max(self.size, float2(1, 1))
    let span = (largest * pixelsPerPoint).rounded(.up) + 2
    return SIMD2<Int>(Int(span.x), Int(span.y))
  }

  /// One slice of `span` threads per rect of `grid.dirtyRects`.
  private func dispatchRects(_ pipeline: MTLComputePipelineState, span: SIMD2<Int>, _ encoder: MTLComputeCommandEncoder) {
    let groupWidth = pipeline.threadExecutionWidth
    let groupHeight = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / groupWidth))
    encoder.dispatchThreadgroups(
      MTLSize(
        width: (span.x + groupWidth - 1) / groupWidth, height: (span.y + groupHeight - 1) / groupHeight,
        depth: self.grid.dirtyRects.count
      ),
      threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1)
    )
  }

  /// Commits a frame `encodeFrame` filled, without waiting for it: the GPU runs it while this
  /// thread goes on to the next frame, whose `endFrame` waits for it.
  package func finishFrame(_ commandBuffer: MTLCommandBuffer) {
    swap(&self.imageTextures, &self.inFlightImageTextures)
    self.submit(commandBuffer, isFrame: true)
  }

  /// Commits `commandBuffer` and keeps it as the one in flight.
  private func submit(_ commandBuffer: MTLCommandBuffer, isFrame: Bool) {
    // `endFrame` has waited already, so there is none: a frame commits once, after it.
    if self.inFlight != nil { self.waitForGPU() }
    commandBuffer.commit()
    self.inFlight = commandBuffer
    self.inFlightIsFrame = isFrame
  }

  /// True while the last frame's command buffer may still be running on the GPU.
  package var hasFrameInFlight: Bool { self.inFlight != nil }

  /// Blocks until the command buffer in flight, if any, has completed, and takes a frame's GPU
  /// time and errors from it. Work committed to this window's queue after it waits for it on
  /// the GPU already; this is for the CPU, before it rewrites what that work reads.
  package func waitForGPU() {
    guard let commandBuffer = self.inFlight else { return }
    self.inFlight = nil
    commandBuffer.waitUntilCompleted()
    guard self.inFlightIsFrame else { return }
    self.vectorBaker.frameCompleted(gpuTime: commandBuffer.gpuEndTime - commandBuffer.gpuStartTime)
    self.profiler.addGPUTime(commandBuffer.gpuEndTime - commandBuffer.gpuStartTime)
    self.recordGPUPasses(of: commandBuffer)

    if commandBuffer.status == .error {
      // The target may hold part of this frame; shade all of it next time.
      self.needsFullDamage = true
    }
    if commandBuffer.status == .error, !self.reportedFrameError {
      self.reportedFrameError = true
      print("2D frame failed on the GPU: \(commandBuffer.error.map(String.init(describing:)) ?? "unknown error")")
    }
  }

  /// Runs `pipeline` once per texel of a `width` by `height` region.
  private func dispatch(_ pipeline: MTLComputePipelineState, width: Int, height: Int, _ encoder: MTLComputeCommandEncoder) {
    let groupWidth = pipeline.threadExecutionWidth
    let groupHeight = pipeline.maxTotalThreadsPerThreadgroup / groupWidth
    encoder.dispatchThreadgroups(
      MTLSize(width: (width + groupWidth - 1) / groupWidth, height: (height + groupHeight - 1) / groupHeight, depth: 1),
      threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1)
    )
  }

  /// One glass's backdrop: the scene below it rendered over its region into scratch A, blurred
  /// along x into scratch B, then along y into its region of the atlas. The atlas is only read
  /// while the backdrop renders, and only written by the last blur.
  private func encodeGlass(_ pass: GlassPass, _ encoder: MTLComputeCommandEncoder) {
    var pass = pass
    let width = Int(pass.size.x)
    let height = Int(pass.size.y)

    encoder.setComputePipelineState(self.backdropPipeline)
    encoder.setTexture(self.glassScratchA, index: 0)
    encoder.setTexture(self.glassAtlas, index: 3)
    encoder.setBytes(&pass, length: MemoryLayout<GlassPass>.stride, index: 3)
    self.dispatch(self.backdropPipeline, width: width, height: height, encoder)

    encoder.setComputePipelineState(self.glassBlurPipeline)
    var origin = SIMD2<Int32>.zero
    pass.direction = float2(1, 0)
    encoder.setTexture(self.glassScratchA, index: 0)
    encoder.setTexture(self.glassScratchB, index: 1)
    encoder.setBytes(&pass, length: MemoryLayout<GlassPass>.stride, index: 0)
    encoder.setBytes(&origin, length: MemoryLayout<SIMD2<Int32>>.stride, index: 1)
    self.dispatch(self.glassBlurPipeline, width: width, height: height, encoder)

    origin = pass.atlasOrigin
    pass.direction = float2(0, 1)
    encoder.setTexture(self.glassScratchB, index: 0)
    encoder.setTexture(self.glassAtlas, index: 1)
    encoder.setBytes(&pass, length: MemoryLayout<GlassPass>.stride, index: 0)
    encoder.setBytes(&origin, length: MemoryLayout<SIMD2<Int32>>.stride, index: 1)
    self.dispatch(self.glassBlurPipeline, width: width, height: height, encoder)

    // `backdrop2D` and `compute2D` read the atlas at index 3; the blur wrote it at index 1.
    encoder.setTexture(self.glyphAtlas, index: 1)
    encoder.setBuffer(self.shapeArgBuffer, offset: 0, index: 1)
    encoder.setBuffer(self.grid.gridArgBuffer, offset: 0, index: 2)
    encoder.setBytes(&self.sceneData, length: MemoryLayout<SceneData>.stride, index: 0)
  }

  /// Makes the atlas tall enough for this frame's regions and the scratch textures as large as
  /// its largest, growing with slack so a panel that grows a little does not reallocate each
  /// frame. Regions ask for at most the drawable's width.
  private func growGlassTextures() {
    guard !self.glassPasses.isEmpty else { return }
    let atlasWidth = self.glassAtlasWidth
    let atlasHeight = self.glassAtlasCursor.y + self.glassAtlasRowHeight
    if self.glassAtlas.width != atlasWidth || self.glassAtlas.height < atlasHeight {
      let height = min(max(atlasHeight + atlasHeight / 4, self.glassAtlas.width == atlasWidth ? self.glassAtlas.height : 0), Self.maxTextureSize)
      self.glassAtlas = Self.makeGlassTexture(self.device, width: atlasWidth, height: height, label: "Glass atlas")
      self.glassAtlasReset = true
    }
    var largest = SIMD2<Int>(1, 1)
    for pass in self.glassPasses {
      largest = simd_max(largest, SIMD2<Int>(Int(pass.size.x), Int(pass.size.y)))
    }
    if self.glassScratchA.width < largest.x || self.glassScratchA.height < largest.y {
      let width = min(max(largest.x + largest.x / 4, self.glassScratchA.width), Self.maxTextureSize)
      let height = min(max(largest.y + largest.y / 4, self.glassScratchA.height), Self.maxTextureSize)
      self.glassScratchA = Self.makeGlassTexture(self.device, width: width, height: height, label: "Glass scratch A")
      self.glassScratchB = Self.makeGlassTexture(self.device, width: width, height: height, label: "Glass scratch B")
    }
  }

  /// As wide as the drawable, plus a texel for a region's rounding.
  private var glassAtlasWidth: Int {
    min(Int((self.size.x * self.pixelsPerPoint).rounded(.up)) + 2, Self.maxTextureSize)
  }

  /// Draws a frosted glass panel over the rect with its top left corner at `position`, window
  /// centered, y down, in points, rounded by `radii`: the scene drawn so far below it, blurred
  /// by a Gaussian of standard deviation `sigma` in points, made `saturation` times as vivid,
  /// under `tint`, with `noise` of grain. `opacity` fades the whole panel.
  ///
  /// The backdrop is rendered and blurred in passes of its own before the frame, over the
  /// panel's visible rect and as far past it as the blur reaches, at a resolution the blur can
  /// spare: about one texel per third of a standard deviation, so the blur's cost does not grow
  /// with its radius. The panel's own edge is never blurred, even under a `BlurElement`.
  package func draw(glass position: float2, size: float2, radii: float4, material: GlassMaterial, sigma: Float, opacity: Float) {
    guard size.x > 0, size.y > 0, opacity > 0 else { return }
    let half = size * 0.5
    let radii = simd_clamp(radii, .zero, float4(repeating: min(half.x, half.y)))
    // The glass's own shadow is drawn beneath it but is not behind it: a backdrop that took it
    // in would frost the panel grey.
    let backdropDepth = self.depth
    if !self.shadows.isEmpty {
      self.drawShadows(of: self.roundedBox(center: position + half, half: half, radii: radii, color: .one), alpha: opacity)
    }

    let rect = float4(position.x, position.y, position.x + size.x, position.y + size.y)
    let windowHalf = self.size * 0.5
    let clip = self.clips[Int(self.clipRuns[self.clipRuns.count - 1].clip)].bounds
    let visibleMin = simd_max(simd_max(position, float2(clip.x, clip.y)), -windowHalf)
    let visibleMax = simd_min(simd_min(position + size, float2(clip.z, clip.w)), windowHalf)
    guard visibleMin.x < visibleMax.x, visibleMin.y < visibleMax.y else { return }

    let sigma = max(sigma, 0)
    let sigmaPixels = sigma * self.pixelsPerPoint
    var downsample = 1
    while downsample < Self.maxGlassDownsample, sigmaPixels / Float(downsample * 2) >= 3 {
      downsample *= 2
    }
    let pointsPerTexel = Float(downsample) / self.pixelsPerPoint
    let reach = sigma * Self.glassReach
    // On a lattice fixed to the window, so the texels of a moving panel sample the same points
    // and its backdrop does not shimmer.
    let regionMin = simd_max(visibleMin - reach, -windowHalf)
    let regionMax = simd_min(visibleMax + reach, windowHalf)
    let sceneOrigin = ((regionMin + windowHalf) / pointsPerTexel).rounded(.down) * pointsPerTexel - windowHalf
    let texels = SIMD2<Int>(((regionMax - sceneOrigin) / pointsPerTexel).rounded(.up)) &+ 1

    var item = GlassItem(
      rect: rect, radii: radii, material: material, sceneOrigin: sceneOrigin, regionMin: .zero, regionMax: .zero,
      pointsPerTexel: pointsPerTexel, opacity: min(opacity, 1), depth: self.depth
    )
    // Without room in the atlas the glass is still drawn, as its tint alone.
    if let origin = self.allocateGlassRegion(texels) {
      item.regionMin = float2(Float(origin.x), Float(origin.y))
      item.regionMax = item.regionMin + float2(Float(texels.x), Float(texels.y))
      self.glassPasses.append(GlassPass(
        atlasOrigin: SIMD2<Int32>(Int32(origin.x), Int32(origin.y)), size: SIMD2<Int32>(Int32(texels.x), Int32(texels.y)),
        sceneOrigin: sceneOrigin, pointsPerTexel: pointsPerTexel, maxDepth: backdropDepth, sigma: sigmaPixels / Float(downsample)
      ))
    }
    self.drawLog.append(Self.logEntry(.Glass, self.glasses.count))
    self.glasses.append(item)
    self.depth += 1
  }

  /// A `size` region of the glass atlas for this frame, packed in rows, or nil when it would
  /// make the atlas taller than a texture can be.
  private func allocateGlassRegion(_ size: SIMD2<Int>) -> SIMD2<Int>? {
    let width = self.glassAtlasWidth
    guard size.x <= width else { return nil }
    if self.glassAtlasCursor.x + size.x > width {
      self.glassAtlasCursor = SIMD2(0, self.glassAtlasCursor.y + self.glassAtlasRowHeight)
      self.glassAtlasRowHeight = 0
    }
    guard self.glassAtlasCursor.y + size.y <= Self.maxTextureSize else { return nil }
    let origin = self.glassAtlasCursor
    self.glassAtlasCursor.x += size.x
    self.glassAtlasRowHeight = max(self.glassAtlasRowHeight, size.y)
    return origin
  }

  public func context(in target: FrameTarget, _ cb: (Rect) -> Void) {
    let windowRect = Rect(position: float2(), size: self.size)
    if self.size.x > 0, let pixels = target.pixelSize, pixels.x > 0 {
      self.setPixelsPerPoint(Float(pixels.x) / self.size.x)
    }

    self.beginFrame()
    cb(windowRect)
    self.endFrame()

    self.drawData(at: target)
  }

  /// `context(in:_:)` without a view: draws one frame into `texture` and waits for it, without
  /// presenting. For rendering headlessly, as tests do; `texture` needs `.shaderWrite` usage
  /// and `size * pixelsPerPoint` pixels. See `makeOffscreenTarget`. `waitsForGPU: false` leaves
  /// the frame in flight, as a window's frames are: the next one, or `readPixels`, waits for it.
  public func render(into texture: MTLTexture, pixelsPerPoint: Float, waitsForGPU: Bool = true, _ cb: (Rect) -> Void) {
    let windowRect = Rect(position: float2(), size: self.size)
    self.setPixelsPerPoint(pixelsPerPoint)
    // No view resizes the grid here: without this a window past 500 points drew only the
    // grid's 500 in its middle.
    self.fitGrid(to: self.size)

    self.beginFrame()
    cb(windowRect)
    self.endFrame()

    let damage = self.takeDamage(for: texture)
    guard let commandBuffer = self.commandQueue.makeCommandBuffer() else {
      self.needsFullDamage = true
      return
    }
    Profiler.begin("encode")
    if self.encodeFrame(into: texture, commandBuffer, damage: damage) {
      self.finishFrame(commandBuffer)
    }
    Profiler.end("encode")
    if waitsForGPU {
      self.waitForGPU()
    }
  }

  /// The grid covers the window in cells of a fixed size, centred on it, so a new window size
  /// means a new cell count. Pixels outside the grid are background only. Nothing when the size
  /// already fits: a compare per call.
  package func fitGrid(to windowSize: float2) {
    let newGridSize = int2(floor(windowSize / self.grid.cellSize)) &+ 1
    guard newGridSize.x > 0, newGridSize.y > 0, newGridSize != self.grid.size else {
      return
    }

    let prevCellSize = self.grid.cellSize
    let prevPosition = self.grid.position
    // Deferred rather than applied here: `endFrame` runs this immediately before mapping
    // shapes into the grid, so the replacement never lands mid-frame.
    self.resizeCb = { [unowned self] in
      // Built after the frame's wait for the GPU, so the old cell buffer is free to reuse.
      self.grid = GraphicsGrid2D(
        position: prevPosition, size: newGridSize, cellSize: prevCellSize, graphics: self, reusing: self.grid
      )
      // Other cells: nothing of the last frame's damage carries over.
      self.needsFullDamage = true
    }
  }

  /// Every shape is laid out anew for a new scale, and snapped to other pixels.
  private func setPixelsPerPoint(_ value: Float) {
    if value != self.pixelsPerPoint {
      self.pixelsPerPoint = value
      self.needsFullDamage = true
    }
  }

  /// Circles and lines are hard-edged debug primitives: they cast no shadow and take no blur.
  /// `color` as drawn: a `ThemeColor` role (`float4.role`) becomes the current theme's, with
  /// the alpha the role carries; any other colour is itself. Every draw goes through this, so a
  /// role reaches the screen in whatever appearance is showing.
  @inline(__always)
  public func resolve(_ color: float4) -> float4 {
    self.theme.resolve(color)
  }

  public func draw(circle: Circle2D) {
    var temp = circle
    temp.color = self.resolve(temp.color)
    temp.depth = self.depth
    self.drawLog.append(Self.logEntry(.Circle, self.circles.count))
    self.circles.append(temp)
    self.depth += 1
  }

  public func draw(square: Square) {
    var square = square
    square.color = self.resolve(square.color)
    // A square's edge is hard; blurred, it is drawn as the rounded box that has one to widen.
    if self.blur > 0 {
      guard square.size.x > 0, square.size.y > 0, square.color.w > 0 else { return }
      self.draw(vector: self.roundedBox(
        center: square.position, half: square.size * 0.5, radii: .zero, rotation: square.rotation, color: square.color
      ))
      return
    }
    if !self.shadows.isEmpty, square.size.x > 0, square.size.y > 0 {
      let box = self.roundedBox(
        center: square.position, half: square.size * 0.5, radii: .zero, rotation: square.rotation, color: square.color
      )
      self.drawShadows(of: box, alpha: square.color.w)
    }
    var temp = square
    temp.depth = self.depth
    self.drawLog.append(Self.logEntry(.Square, self.squares.count))
    self.squares.append(temp)
    self.depth += 1
  }

  public func draw(line: Line) {
    var temp = line
    temp.color = self.resolve(temp.color)
    temp.depth = self.depth
    self.drawLog.append(Self.logEntry(.Line, self.lines.count))
    self.lines.append(temp)
    self.depth += 1
  }

  /// Moves a top left corner onto the pixel grid, half a pixel off the samples `compute2D` takes,
  /// so something drawn 1:1 has every sample land on a texel center. `compute2D` samples pixel
  /// `gid` at `(gid - drawableSize / 2) / pixelsPerPoint`.
  private func snapToPixelEdge(_ point: float2) -> float2 {
    let halfWindow = self.size * 0.5
    return (((point + halfWindow) * self.pixelsPerPoint).rounded(.down) + 0.5) / self.pixelsPerPoint - halfWindow
  }

  /// Draws the `uvMin`...`uvMax` part of `image` over the rect with its top left corner at
  /// `position`. A template image is drawn in `tint`, its alpha a mask; an original one in its
  /// own colors, with `tint`'s alpha as its opacity.
  public func draw(
    image: BitmapTexture, at position: float2, size: float2,
    uvMin: float2 = float2(0, 0), uvMax: float2 = float2(1, 1),
    tint: float4, template: Bool = false, nearest: Bool = false
  ) {
    let tint = self.resolve(tint)
    guard size.x > 0, size.y > 0, tint.w > 0 else { return }

    var index = self.imageTextureIndices[ObjectIdentifier(image.texture)]
    if index == nil {
      index = Int32(self.imageTextures.count)
      self.imageTextures.append(image.texture)
      self.imageContentIDs.append(image.contentID)
      if let event = image.readyEvent {
        self.imageFences.append((event, image.readyValue))
      }
      self.imageTextureIndices[ObjectIdentifier(image.texture)] = index
    }

    // Sampling the mip level with about one texel per pixel is what keeps a shrunk image from
    // shimmering; a compute kernel has no derivatives to pick it itself.
    let pixels = float2(Float(image.pixelSize.x), Float(image.pixelSize.y))
    let texelsPerPixel = abs(uvMax - uvMin) * pixels / (size * self.pixelsPerPoint)
    var lod = max(0, log2(max(texelsPerPixel.x, texelsPerPixel.y)))

    var flags: UInt32 = 0
    if template { flags |= ImageQuad.templateFlag }
    if nearest { flags |= ImageQuad.nearestFlag }

    if !self.shadows.isEmpty {
      self.drawImageShadows(
        textureIndex: index!, at: position, size: size, uvMin: uvMin, uvMax: uvMax,
        texelsPerPixel: texelsPerPixel, alpha: tint.w
      )
    }

    if self.blur > 0 {
      guard uvMin == .zero, uvMax == float2(1, 1) else {
        // A cropped image's blur would reach into what was cropped off, so it blurs inside its
        // rect only, with a hard edge: the mip level alone.
        lod = max(lod, log2(2 * self.blur * self.pixelsPerPoint * max(texelsPerPixel.x, texelsPerPixel.y)))
        flags &= ~ImageQuad.nearestFlag
        self.append(image: ImageQuad(
          position: self.snapToPixelEdge(position), size: size,
          uvMin: uvMin, uvMax: uvMax, tint: tint, depth: self.depth,
          textureIndex: index!, flags: flags, lod: lod.isFinite ? lod : 0
        ))
        self.depth += 1
        return
      }
      self.append(image: self.blurredImage(
        textureIndex: index!, at: position, size: size, texelsPerPixel: texelsPerPixel,
        sigma: self.blur, tint: tint, flags: flags
      ))
      self.depth += 1
      return
    }

    self.append(image: ImageQuad(
      position: self.snapToPixelEdge(position), size: size,
      uvMin: uvMin, uvMax: uvMax, tint: tint, depth: self.depth,
      textureIndex: index!, flags: flags, lod: lod.isFinite ? lod : 0
    ))
    self.depth += 1
  }

  /// A whole image's shadow is its alpha, blurred by sampling a mip level whose texels are about
  /// as wide as the blur, over a quad grown by the shadow's reach. A cropped image's would show
  /// what was cropped off, so it casts its visible rect's instead.
  private func drawImageShadows(
    textureIndex: Int32, at position: float2, size: float2, uvMin: float2, uvMax: float2,
    texelsPerPixel: float2, alpha: Float
  ) {
    guard uvMin == .zero, uvMax == float2(1, 1) else {
      let half = size * 0.5
      var box = self.roundedBox(center: position + half, half: half, radii: .zero, color: .one)
      box.blur = self.blur
      self.drawShadows(of: box, alpha: alpha)
      return
    }
    for shadow in self.shadows {
      var tint = shadow.color
      tint.w *= alpha
      guard tint.w > 0 else { continue }
      let clip = self.beginShadow(shadow)
      self.append(image: self.blurredImage(
        textureIndex: textureIndex, at: position + shadow.offset, size: size, texelsPerPixel: texelsPerPixel,
        sigma: Self.combined(shadow.sigma, self.blur), tint: tint, flags: ImageQuad.templateFlag
      ))
      self.depth += 1
      self.endShadow(shadow, clip)
    }
  }

  /// A whole image blurred by `sigma` points: a mip level whose texels are about 2σ wide,
  /// sampled with nothing past the edges over a quad grown by the blur's reach. `flags` keeps
  /// it a template, or not.
  private func blurredImage(
    textureIndex: Int32, at position: float2, size: float2, texelsPerPixel: float2,
    sigma: Float, tint: float4, flags: UInt32
  ) -> ImageQuad {
    let uvPerPoint = float2(1, 1) / size
    let texelsPerPixel = max(texelsPerPixel.x, texelsPerPixel.y)
    let margin = sigma * ShadowState.reach
    // never sharper than the image itself
    let lod = max(0, log2(max(texelsPerPixel, 2 * sigma * self.pixelsPerPoint * texelsPerPixel)))
    return ImageQuad(
      position: position - margin, size: size + 2 * margin,
      uvMin: -margin * uvPerPoint, uvMax: float2(1, 1) + margin * uvPerPoint,
      tint: tint, depth: self.depth, textureIndex: textureIndex,
      flags: (flags & ~ImageQuad.nearestFlag) | ImageQuad.shadowFlag, lod: lod.isFinite ? lod : 0
    )
  }

  /// Draws `icon` with its view box stretched over the rect with its top left corner at
  /// `position`, keeping only what falls inside `clipMin`...`clipMax`. Each layer is drawn in
  /// `color(layer)`, above the ones before it.
  package func draw(
    icon: SVGIcon, at position: float2, size: float2, clipMin: float2, clipMax: float2,
    color: (SVGIcon.Layer) -> float4
  ) {
    guard size.x > 0, size.y > 0 else { return }
    // points per em, on each axis
    let scale = size / icon.viewBoxSize
    // Distances are scaled by one number; the smaller axis keeps edges from blurring.
    let distanceScale = min(scale.x, scale.y)
    let origin = self.snapToPixelEdge(position)
    let clipMin = clipMin + (origin - position)
    let clipMax = clipMax + (origin - position)

    // The icon casts one shadow per shadow set, all its layers' at one depth, beneath all of them.
    for shadow in self.shadows {
      let clip = self.beginShadow(shadow)
      for layer in icon.layers {
        var shadowColor = shadow.color
        shadowColor.w *= self.resolve(color(layer)).w
        guard shadowColor.w > 0 else { continue }
        self.appendIconLayer(
          layer, origin: origin + shadow.offset, scale: scale,
          clipMin: clipMin + shadow.offset, clipMax: clipMax + shadow.offset,
          color: shadowColor, distanceScale: distanceScale, blur: Self.combined(shadow.sigma, self.blur)
        )
      }
      self.depth += 1
      self.endShadow(shadow, clip)
    }

    for layer in icon.layers {
      let layerColor = self.resolve(color(layer))
      guard layerColor.w > 0 else { continue }
      self.appendIconLayer(
        layer, origin: origin, scale: scale, clipMin: clipMin, clipMax: clipMax,
        color: layerColor, distanceScale: distanceScale, blur: self.blur
      )
      self.depth += 1
    }
  }

  private func appendIconLayer(
    _ layer: SVGIcon.Layer, origin: float2, scale: float2, clipMin: float2, clipMax: float2,
    color: float4, distanceScale: Float, blur: Float
  ) {
    // em space is y up, from the view box's top left corner
    let quadMin = origin + float2(layer.boundsMin.x, -layer.boundsMax.y) * scale
    let quadSize = (layer.boundsMax - layer.boundsMin) * scale
    let visibleMin = simd_max(quadMin, clipMin)
    let visibleMax = simd_min(quadMin + quadSize, clipMax)
    guard visibleMin.x < visibleMax.x, visibleMin.y < visibleMax.y, quadSize.x > 0, quadSize.y > 0 else { return }
    let t0 = (visibleMin - quadMin) / quadSize
    let t1 = (visibleMax - quadMin) / quadSize

    self.append(glyph: Glyph(
      position: visibleMin,
      size: visibleMax - visibleMin,
      uvMin: simd_mix(layer.uvMin, layer.uvMax, t0),
      uvMax: simd_mix(layer.uvMin, layer.uvMax, t1),
      color: color,
      depth: self.depth,
      fontSize: distanceScale,
      blur: blur
    ))
  }

  /// Draws one shape of a `VectorCanvas` above everything drawn so far, above its shadows.
  package func draw(vector: VectorItem) {
    var vector = self.blurred(vector)
    vector.color = self.resolve(vector.color)
    if !self.shadows.isEmpty {
      self.drawShadows(of: vector, alpha: vector.color.w)
    }
    self.append(vector: vector)
  }

  /// `item` under the current blur: reaching as far past its outline as the blur does.
  private func blurred(_ item: VectorItem) -> VectorItem {
    guard self.blur > 0 else { return item }
    var item = item
    let margin = self.blur * ShadowState.reach
    item.blur = self.blur
    item.clip += float4(-margin, -margin, margin, margin)
    return item
  }

  private func append(vector: VectorItem) {
    var item = vector
    item.depth = self.depth
    self.append(placedVector: item)
    self.depth += 1
  }

  /// Appends `item`, which has its depth, with its hash and its place in the draw order.
  @inline(__always)
  private func append(placedVector item: VectorItem) {
    let hash = item.contentHash
    self.drawLog.append(Self.logEntry(.Vector, self.vectors.count))
    self.vectors.append(item)
    self.vectorHashes.append(hash)
    self.vectorUpload.keys.append(Self.uploadKey(hash, depth: item.depth))
  }

  @inline(__always)
  private func append(glyph: Glyph) {
    let hash = glyph.contentHash
    self.drawLog.append(Self.logEntry(.Glyph, self.glyphs.count))
    self.glyphs.append(glyph)
    self.glyphHashes.append(hash)
    self.glyphUpload.keys.append(Self.uploadKey(hash, depth: glyph.depth))
  }

  @inline(__always)
  private func append(image: ImageQuad) {
    let hash = image.contentHash(texture: self.imageContentIDs[Int(image.textureIndex)])
    self.drawLog.append(Self.logEntry(.Image, self.images.count))
    self.images.append(image)
    self.imageHashes.append(hash)
    self.imageUpload.keys.append(Self.uploadKey(hash, depth: image.depth, extra: UInt32(bitPattern: image.textureIndex)))
  }

  @inline(__always)
  private static func logEntry(_ type: ShapeType2D, _ index: Int) -> UInt32 {
    UInt32(type.rawValue) << 28 | UInt32(truncatingIfNeeded: index)
  }

  /// What the upload compares between frames: the shape's content hash, and what the hash
  /// leaves out but its bytes in the buffer have: its depth, and an image's texture index.
  @inline(__always)
  private static func uploadKey(_ contentHash: UInt64, depth: Float, extra: UInt32 = 0) -> UInt64 {
    var key = ContentHash()
    key.add(contentHash)
    key.add(depth)
    key.add(extra)
    return key.value
  }

  /// Copies `array` from `first` on into `buffer`; the shapes before it are already there.
  private static func upload<T>(_ array: [T], from first: Int, to buffer: MTLBuffer) {
    guard first < array.count else { return }
    let stride = MemoryLayout<T>.stride
    array.withUnsafeBufferPointer { source in
      (buffer.contents() + first * stride).copyMemory(
        from: source.baseAddress! + first, byteCount: (array.count - first) * stride
      )
    }
  }

  /// Fills the rect with its top left corner at `position`, window centered, y down, in points,
  /// with corners rounded by `radii` (see `UIShape.radii`) — or, given `strokeWidth`, strokes it
  /// that wide inside its outline, as SwiftUI's `strokeBorder`. Anti-aliased, and drawn as a
  /// `VectorItem` of the analytic rounded-box kind, so it needs no shader of its own.
  public func draw(roundedRect position: float2, size: float2, radii: float4, color: float4, strokeWidth: Float? = nil) {
    guard size.x > 0, size.y > 0, color.w != 0 else { return }
    var half = size * 0.5
    let center = position + half
    var radii = simd_clamp(radii, .zero, float4(repeating: min(half.x, half.y)))
    var halfWidth: Float = 0
    if let strokeWidth {
      // The outline runs down the middle of the stroke, so it moves in by half its width.
      halfWidth = min(max(strokeWidth, 0), min(size.x, size.y)) * 0.5
      guard halfWidth > 0 else { return }
      half -= halfWidth
      radii = simd_max(radii - halfWidth, .zero)
    }
    // a pixel beyond the edge for anti-aliasing
    let margin = half + halfWidth + 1 / self.pixelsPerPoint

    var item = VectorItem()
    item.row0 = float4(1, 0, 0, 1)
    item.row1 = float4(0, 1, 0, 0)
    item.params0 = float4(center.x, center.y, half.x, half.y)
    item.params1 = radii
    item.color = color
    item.clip = float4(center.x - margin.x, center.y - margin.y, center.x + margin.x, center.y + margin.y)
    item.stroke = float4(halfWidth, 0, 1, 0)
    item.kind = VectorItem.Kind.roundedBox.rawValue
    item.flags = VectorItem.closedFlag | (strokeWidth == nil ? 0 : VectorItem.strokeFlag)
    self.draw(vector: item)
  }

  /// Draws a wavy underline from `start`, window centered, y down, in points, `length` long along
  /// x: the squiggle under a misspelling or an error. One analytic shape, however long.
  public func draw(squiggle start: float2, length: Float, amplitude: Float, wavelength: Float, thickness: Float, color: float4) {
    guard length > 0, color.w != 0, wavelength > 0 else { return }
    let reach = amplitude + thickness + 1 / self.pixelsPerPoint
    var item = VectorItem()
    item.row0 = float4(1, 0, -start.x, 1)
    item.row1 = float4(0, 1, -start.y, 0)
    item.params0 = float4(length, amplitude, wavelength, thickness * 0.5)
    item.color = color
    item.clip = float4(start.x, start.y - reach, start.x + length, start.y + reach)
    item.kind = VectorItem.Kind.wave.rawValue
    self.draw(vector: item)
  }

  /// Draws a straight stroke from `start` to `end`, window centered, y down, in points, `width`
  /// wide with round caps. Anti-aliased: one rounded box turned along the segment, so a chevron
  /// or a check mark costs two of them.
  public func draw(stroke start: float2, to end: float2, width: Float, color: float4) {
    guard width > 0, color.w != 0 else { return }
    let delta = end - start
    let half = float2(simd_length(delta) + width, width) * 0.5
    self.draw(vector: self.roundedBox(
      center: (start + end) * 0.5, half: half, radii: float4(repeating: width * 0.5),
      rotation: -atan2(delta.y, delta.x), color: color
    ))
  }

  /// Draws `text` with its top left corner at `position`, and returns the size it occupies.
  /// All of its glyphs share one depth, so the text as a whole sits above earlier draws.
  @discardableResult
  public func draw(text: String, at position: float2, style: TextStyle = TextStyle(), maxSize: float2? = nil) -> float2 {
    let layout = layoutText(text, style: style, maxSize: maxSize)
    self.draw(textLayout: layout, at: position, color: style.color)

    return layout.size
  }

  /// Draws a layout made by `layoutText` with its top left corner at `position`, magnified by
  /// `scale` about that corner. Every run is drawn in `color`, and its underline and
  /// strikethrough too, unless `paints` gives each run colours of its own.
  public func draw(textLayout layout: TextLayout, at position: float2, color: float4, paints: [TextRunPaint]? = nil, scale: Float = 1) {
    self.drawText(layout, at: position, color: color, paints: paints, scale: scale)
  }

  /// `Graphics2D.replaysText` off turns the copy off, for tests that compare with and without.
  package nonisolated(unsafe) static var replaysText = true
  /// Texts of fewer glyphs are always built: placing a short label's few glyphs costs less than
  /// making its key, so replaying it made the redraw bench's walk about 2 ns per element slower.
  /// From about two dozen glyphs on, a copy saves a third of the walk. Tests set 0.
  package nonisolated(unsafe) static var replayMinGlyphs = 16
  /// `METALGRAPHICS_REPLAY_VERIFY=1` (debug builds): every replayed text is also built, and the
  /// two must agree glyph for glyph.
  private static let verifiesReplay: Bool = {
    #if DEBUG
    return ProcessInfo.processInfo.environment["METALGRAPHICS_REPLAY_VERIFY"] == "1"
    #else
    return false
    #endif
  }()

  /// `draw(textLayout:…)` for a text that is the same one frame after frame: when `stamp` says
  /// it was drawn last frame, with what `layoutVersion` and the same everything else that decides
  /// where and in what colour its glyphs land, those glyphs are copied from last frame's.
  /// `layoutVersion` changes whenever `layout` does.
  package func draw(
    textLayout layout: TextLayout, at position: float2, color: float4, paints: [TextRunPaint]? = nil, scale: Float = 1,
    layoutVersion: UInt64, stamp: inout TextDrawStamp
  ) {
    // Shadows and blur draw more than the glyphs; decorations are vectors. Not replayed.
    guard Self.replaysText, self.shadows.isEmpty, self.blur == 0, Self.replayableGlyphs(layout) >= Self.replayMinGlyphs else {
      stamp.frame = 0
      self.drawText(layout, at: position, color: color, paints: paints, scale: scale)
      return
    }
    // Packed two floats to a word: the key is made for every text, every frame, and each word
    // costs a multiply in a chain. This renderer's address rides along with the version.
    var hash = ContentHash()
    hash.add(layoutVersion ^ UInt64(UInt(bitPattern: ObjectIdentifier(self))) << 20)
    hash.add(position)
    hash.add(self.resolve(color))
    if let paints {
      for paint in paints {
        hash.add(self.resolve(paint.text))
      }
    }
    hash.add(float2(scale, self.pixelsPerPoint))
    hash.add(self.size.y)
    let key = hash.value

    if stamp.frame == self.frameIndex &- 1, stamp.key == key, Int(stamp.start) + Int(stamp.count) <= self.lastGlyphs.count {
      self.replay(&stamp)
      if Self.verifiesReplay {
        self.verifyReplay(stamp, layout, at: position, color: color, paints: paints, scale: scale)
      }
      self.depth += 1
      return
    }

    let start = self.glyphs.count
    self.drawText(layout, at: position, color: color, paints: paints, scale: scale)
    stamp = TextDrawStamp(
      frame: self.frameIndex, start: Int32(truncatingIfNeeded: start),
      count: Int32(truncatingIfNeeded: self.glyphs.count - start), key: key
    )
  }

  /// The layout's glyph count, or -1 when a line has decorations (vectors, never replayed).
  @inline(__always)
  private static func replayableGlyphs(_ layout: TextLayout) -> Int {
    layout.lines.withUnsafeBufferPointer { lines in
      var count = 0
      for i in 0 ..< lines.count {
        if !lines[i].decorations.isEmpty { return -1 }
        count += lines[i].glyphs.count
      }
      return count
    }
  }

  /// Copies the stamp's glyphs from last frame, at the current depth, and restamps it for this one.
  private func replay(_ stamp: inout TextDrawStamp) {
    let first = Int(stamp.start), count = Int(stamp.count)
    let depth = self.depth
    var glyphs: [Glyph] = []
    var hashes: [UInt64] = []
    var keys: [UInt64] = []
    var log: [UInt32] = []
    swap(&glyphs, &self.glyphs)
    swap(&hashes, &self.glyphHashes)
    swap(&keys, &self.glyphUpload.keys)
    swap(&log, &self.drawLog)
    defer {
      swap(&glyphs, &self.glyphs)
      swap(&hashes, &self.glyphHashes)
      swap(&keys, &self.glyphUpload.keys)
      swap(&log, &self.drawLog)
    }
    let needed = glyphs.count + count
    if glyphs.capacity < needed {
      let capacity = max(needed, glyphs.capacity * 2)
      glyphs.reserveCapacity(capacity)
      hashes.reserveCapacity(capacity)
      keys.reserveCapacity(capacity)
    }
    if log.capacity < log.count + count {
      log.reserveCapacity(max(log.count + count, log.capacity * 2))
    }
    let newStart = glyphs.count
    // Copied in bulk; only what depends on depth is written glyph by glyph.
    self.lastGlyphs.withUnsafeBufferPointer { glyphs.append(contentsOf: $0[first ..< first + count]) }
    self.lastGlyphHashes.withUnsafeBufferPointer { hashes.append(contentsOf: $0[first ..< first + count]) }
    glyphs.withUnsafeMutableBufferPointer { glyphs in
      hashes.withUnsafeBufferPointer { hashes in
        for k in newStart ..< newStart + count {
          glyphs[k].depth = depth
          log.append(Self.logEntry(.Glyph, k))
          keys.append(Self.uploadKey(hashes[k], depth: depth))
        }
      }
    }
    stamp.frame = self.frameIndex
    stamp.start = Int32(truncatingIfNeeded: newStart)
    self.textReplays += 1
  }

  /// Builds the text again, into scratch, and stops if the replayed glyphs differ from it.
  private func verifyReplay(_ stamp: TextDrawStamp, _ layout: TextLayout, at position: float2, color: float4, paints: [TextRunPaint]?, scale: Float) {
    let start = Int(stamp.start), count = Int(stamp.count)
    let replayed = Array(self.glyphs[start ..< start + count])
    let replayedHashes = Array(self.glyphHashes[start ..< start + count])
    let replayedKeys = Array(self.glyphUpload.keys[start ..< start + count])
    let logCount = self.drawLog.count
    self.glyphs.removeSubrange(start...)
    self.glyphHashes.removeSubrange(start...)
    self.glyphUpload.keys.removeSubrange(start...)
    self.drawLog.removeSubrange((logCount - count)...)
    self.appendText(layout, at: position, color: color, paints: paints, scale: scale, blur: 0, shadow: nil)
    precondition(self.glyphs.count == start + count, "text replay: \(self.glyphs.count - start) glyphs built, \(count) replayed")
    for k in 0 ..< count {
      let built = self.glyphs[start + k], copy = replayed[k]
      precondition(
        built.position == copy.position && built.size == copy.size && built.uvMin == copy.uvMin && built.uvMax == copy.uvMax
          && built.color == copy.color && built.depth == copy.depth && built.fontSize == copy.fontSize && built.blur == copy.blur,
        "text replay: glyph \(k) differs: built \(built), replayed \(copy)"
      )
      precondition(self.glyphHashes[start + k] == replayedHashes[k], "text replay: glyph \(k) hash differs")
      precondition(self.glyphUpload.keys[start + k] == replayedKeys[k], "text replay: glyph \(k) upload key differs")
    }
  }

  private func drawText(_ layout: TextLayout, at position: float2, color: float4, paints: [TextRunPaint]?, scale: Float) {
    // A text casts one shadow per shadow set, all its glyphs' at one depth, beneath all of them.
    for shadow in self.shadows {
      guard shadow.color.w > 0 else { continue }
      let clip = self.beginShadow(shadow)
      self.appendText(
        layout, at: position + shadow.offset, color: color, paints: paints, scale: scale,
        blur: Self.combined(shadow.sigma, self.blur), shadow: shadow.color
      )
      self.depth += 1
      self.endShadow(shadow, clip)
    }
    self.appendText(layout, at: position, color: color, paints: paints, scale: scale, blur: self.blur, shadow: nil)
    self.depth += 1
  }

  /// Glyphs and decorations at the current depth. A shadow's copy is in `shadow`'s colour, as
  /// opaque as what casts it.
  private func appendText(
    _ layout: TextLayout, at position: float2, color: float4, paints: [TextRunPaint]?, scale: Float, blur: Float,
    shadow: float4?
  ) {
    // Baselines land between two rows of pixel samples, so a flat glyph edge covers whole rows
    // instead of blurring across two. `compute2D` samples pixel `gid` at
    // `(gid - drawableSize / 2) / pixelsPerPoint`.
    // Everything the per-glyph loop reads off `self` is read once, and the arrays it appends to
    // are taken out of `self` for the call: a class's stored property costs an access check
    // per touch, and a glyph touches several.
    let depth = self.depth
    let pixelsPerPoint = self.pixelsPerPoint
    let halfWindow = self.size.y * 0.5
    let snapToPixelEdge = { (y: Float) -> Float in
      (((y + halfWindow) * pixelsPerPoint).rounded(.down) + 0.5) / pixelsPerPoint - halfWindow
    }
    let paintCount = paints?.count ?? 0
    func tinted(_ color: float4) -> float4 {
      guard var shadow else { return color }
      shadow.w *= color.w
      return shadow
    }

    var glyphCount = 0
    for line in layout.lines { glyphCount += line.glyphs.count }
    var glyphs: [Glyph] = []
    var hashes: [UInt64] = []
    var keys: [UInt64] = []
    var log: [UInt32] = []
    swap(&glyphs, &self.glyphs)
    swap(&hashes, &self.glyphHashes)
    swap(&keys, &self.glyphUpload.keys)
    swap(&log, &self.drawLog)
    defer {
      swap(&glyphs, &self.glyphs)
      swap(&hashes, &self.glyphHashes)
      swap(&keys, &self.glyphUpload.keys)
      swap(&log, &self.drawLog)
    }
    // `reserveCapacity` grows to exactly what it is asked for: ask for double, so a frame of
    // many texts does not reallocate for each.
    let needed = glyphs.count + glyphCount
    if glyphs.capacity < needed {
      let capacity = max(needed, glyphs.capacity * 2)
      glyphs.reserveCapacity(capacity)
      hashes.reserveCapacity(capacity)
      keys.reserveCapacity(capacity)
    }
    if log.capacity < log.count + glyphCount {
      log.reserveCapacity(max(log.count + glyphCount, log.capacity * 2))
    }

    // The colour of the last run drawn: a run's glyphs share one, resolved once.
    var colorRun = -1
    var runColor = float4()

    for line in layout.lines {
      let x = position.x + line.x * scale
      let baseline = snapToPixelEdge(position.y + line.baseline * scale)
      for glyph in line.glyphs {
        let run = Int(glyph.run)
        if run != colorRun {
          colorRun = run
          runColor = tinted(self.resolve(run < paintCount ? paints![run].text : color))
        }
        guard runColor.w > 0 else { continue }
        let metrics = glyph.metrics
        let fontSize = glyph.emSize * scale
        let topLeft = float2(
          x + glyph.origin.x * scale + metrics.boundsMin.x * fontSize,
          baseline - glyph.origin.y * scale - metrics.boundsMax.y * fontSize
        )
        let placed = Glyph(
          position: topLeft,
          size: (metrics.boundsMax - metrics.boundsMin) * fontSize,
          uvMin: metrics.uvMin,
          uvMax: metrics.uvMax,
          color: runColor,
          depth: depth,
          fontSize: fontSize,
          blur: blur
        )
        let hash = placed.contentHash
        log.append(Self.logEntry(.Glyph, glyphs.count))
        glyphs.append(placed)
        hashes.append(hash)
        keys.append(Self.uploadKey(hash, depth: depth))
      }

      // Kept on the pixel grid the baseline is snapped to, and at least a pixel thick.
      let snap = baseline - (position.y + line.baseline * scale)
      let pixel = 1 / pixelsPerPoint
      for decoration in line.decorations {
        let run = Int(decoration.run)
        let paint = run < paintCount ? paints![run] : nil
        let decorationColor = tinted(self.resolve(decoration.isStrikethrough ? paint?.strikethrough ?? color : paint?.underline ?? color))
        guard decorationColor.w > 0 else { continue }
        let height = max(decoration.size.y * scale, pixel)
        let top = ((position.y + decoration.origin.y * scale + snap) * pixelsPerPoint).rounded() / pixelsPerPoint
        let size = float2(decoration.size.x * scale, height)
        var item = self.roundedBox(
          center: float2(x + decoration.origin.x * scale, top) + size * 0.5, half: size * 0.5, radii: .zero,
          color: decorationColor
        )
        if blur > 0 {
          let margin = blur * ShadowState.reach
          item.blur = blur
          item.clip += float4(-margin, -margin, margin, margin)
        }
        item.depth = depth
        // Appended by hand: the glyph arrays and the log are out of `self` for this call.
        let hash = item.contentHash
        log.append(Self.logEntry(.Vector, self.vectors.count))
        self.vectors.append(item)
        self.vectorHashes.append(hash)
        self.vectorUpload.keys.append(Self.uploadKey(hash, depth: depth))
      }
    }
  }
}

/// Where a text's glyphs went last time it was drawn, for `Graphics2D.draw(textLayout:…stamp:)`:
/// the frame, the span of that frame's glyphs, and what the text was drawn from. A text owns one.
package struct TextDrawStamp {
  package var frame: UInt64 = 0
  package var start: Int32 = 0
  package var count: Int32 = 0
  package var key: UInt64 = 0

  package init(frame: UInt64 = 0, start: Int32 = 0, count: Int32 = 0, key: UInt64 = 0) {
    self.frame = frame
    self.start = start
    self.count = count
    self.key = key
  }
}

/// The colours one run of a text is drawn in, for `Graphics2D.draw(textLayout:at:color:paints:)`.
public struct TextRunPaint: Equatable, Sendable {
  public var text: float4
  public var underline: float4
  public var strikethrough: float4

  public init(text: float4, underline: float4, strikethrough: float4) {
    self.text = text
    self.underline = underline
    self.strikethrough = strikethrough
  }
}

// MARK: - Profiler: GPU pass timing

/// Host `mach_absolute_time` ticks of a time in seconds on `CACurrentMediaTime`'s clock, which is
/// what a command buffer's `gpuStartTime` and `gpuEndTime` are on.
#if MG_PROFILER
@inline(__always)
private func profilerTicks(seconds: Double) -> UInt64 {
  var info = mach_timebase_info_data_t()
  mach_timebase_info(&info)
  return UInt64(max(seconds, 0) * 1e9 * Double(info.denom) / Double(info.numer))
}

/// Timestamp samples for the passes of one frame: two per pass (start and end of its encoder),
/// reused every frame, since a frame is waited for before the next encodes.
fileprivate final class GPUPassTimer {
  static let capacity = 16
  let samples: MTLCounterSampleBuffer
  /// Samples reserved so far this frame.
  var used = 0
  var passes: [(name: StaticString, first: Int)] = []
  /// A CPU and GPU timestamp taken together when the frame's first pass was encoded.
  var cpuAtEncode: MTLTimestamp = 0
  var gpuAtEncode: MTLTimestamp = 0

  init?(device: MTLDevice) {
    guard device.supportsCounterSampling(.atStageBoundary),
      let set = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) else { return nil }
    let descriptor = MTLCounterSampleBufferDescriptor()
    descriptor.counterSet = set
    descriptor.storageMode = .shared
    descriptor.sampleCount = Self.capacity
    descriptor.label = "Profiler pass timestamps"
    guard let samples = try? device.makeCounterSampleBuffer(descriptor: descriptor) else { return nil }
    self.samples = samples
  }

  func reset() {
    self.used = 0
    self.passes.removeAll(keepingCapacity: true)
  }
}
#endif

extension Graphics2D {
  /// `commandBuffer.makeComputeCommandEncoder()`; in a recording frame of a profiling build, one
  /// that also stamps the pass's start and end for `recordGPUPasses`.
  @inline(__always)
  fileprivate func makeComputeEncoder(_ commandBuffer: MTLCommandBuffer, pass: StaticString) -> MTLComputeCommandEncoder? {
    #if MG_PROFILER
    if Profiler.isRecording, let timer = self.passTimer(), let first = self.reservePassSamples(timer) {
      let descriptor = MTLComputePassDescriptor()
      let attachment = descriptor.sampleBufferAttachments[0]
      attachment?.sampleBuffer = timer.samples
      attachment?.startOfEncoderSampleIndex = first
      attachment?.endOfEncoderSampleIndex = first + 1
      if let encoder = commandBuffer.makeComputeCommandEncoder(descriptor: descriptor) {
        timer.passes.append((pass, first))
        return encoder
      }
    }
    #endif
    return commandBuffer.makeComputeCommandEncoder()
  }

  /// `makeComputeEncoder` for a blit.
  @inline(__always)
  fileprivate func makeBlitEncoder(_ commandBuffer: MTLCommandBuffer, pass: StaticString) -> MTLBlitCommandEncoder? {
    #if MG_PROFILER
    if Profiler.isRecording, let timer = self.passTimer(), let first = self.reservePassSamples(timer) {
      let descriptor = MTLBlitPassDescriptor()
      let attachment = descriptor.sampleBufferAttachments[0]
      attachment?.sampleBuffer = timer.samples
      attachment?.startOfEncoderSampleIndex = first
      attachment?.endOfEncoderSampleIndex = first + 1
      if let encoder = commandBuffer.makeBlitCommandEncoder(descriptor: descriptor) {
        timer.passes.append((pass, first))
        return encoder
      }
    }
    #endif
    return commandBuffer.makeBlitCommandEncoder()
  }

  #if MG_PROFILER
  /// The sample buffer, made the first time a recording frame encodes; nil where the device
  /// cannot sample timestamps at stage boundaries (only the whole frame is timed then).
  private func passTimer() -> GPUPassTimer? {
    if let timer = self.gpuPassTimer { return timer }
    guard !self.gpuPassTimerFailed else { return nil }
    guard let timer = GPUPassTimer(device: self.device) else {
      self.gpuPassTimerFailed = true
      return nil
    }
    self.gpuPassTimer = timer
    return timer
  }

  /// The first of two samples for a pass, taking the CPU/GPU clock pair with the frame's first.
  private func reservePassSamples(_ timer: GPUPassTimer) -> Int? {
    guard timer.used + 2 <= GPUPassTimer.capacity else { return nil }
    if timer.used == 0 {
      (timer.cpuAtEncode, timer.gpuAtEncode) = self.device.sampleTimestamps()
    }
    defer { timer.used += 2 }
    return timer.used
  }
  #endif

  /// Reports the completed frame `commandBuffer` to the profiler: the whole frame, and each pass
  /// that was stamped. Called by `waitForGPU` once it has completed.
  fileprivate func recordGPUPasses(of commandBuffer: MTLCommandBuffer) {
    #if MG_PROFILER
    let timer = self.gpuPassTimer
    defer { timer?.reset() }
    guard Profiler.isRecording else { return }
    let window = self.profilerWindow
    Profiler.gpuPass("frame", start: profilerTicks(seconds: commandBuffer.gpuStartTime), end: profilerTicks(seconds: commandBuffer.gpuEndTime), window: window)

    guard let timer, !timer.passes.isEmpty, commandBuffer.status == .completed,
      let data = try? timer.samples.resolveCounterRange(0 ..< timer.used) else { return }
    let (cpuNow, gpuNow) = self.device.sampleTimestamps()
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let gpuSpan = Double(Int64(bitPattern: gpuNow &- timer.gpuAtEncode))
    let cpuSpan = Double(Int64(bitPattern: cpuNow &- timer.cpuAtEncode))
    // The GPU clock may tick at another rate: map by the two pairs, linearly.
    let slope = gpuSpan > 0 && cpuSpan > 0 ? cpuSpan / gpuSpan : 1
    // Nanoseconds on the mach clock → ticks.
    let toTicks = { (gpu: UInt64) -> UInt64 in
      let ns = Double(timer.cpuAtEncode) + Double(Int64(bitPattern: gpu &- timer.gpuAtEncode)) * slope
      return UInt64(max(ns, 0) * Double(info.denom) / Double(info.numer))
    }
    data.withUnsafeBytes { raw in
      for (name, first) in timer.passes where (first + 2) * MemoryLayout<UInt64>.stride <= raw.count {
        let start = raw.load(fromByteOffset: first * MemoryLayout<UInt64>.stride, as: UInt64.self)
        let end = raw.load(fromByteOffset: (first + 1) * MemoryLayout<UInt64>.stride, as: UInt64.self)
        // `MTLCounterErrorValue` marks a sample the GPU did not take.
        guard start != UInt64.max, end != UInt64.max, end > start else { continue }
        Profiler.gpuPass(name, start: toTicks(start), end: toTicks(end), window: window)
      }
    }
    #endif
  }
}
