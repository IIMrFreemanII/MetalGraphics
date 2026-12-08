import CoreGraphics
import MetalKit

// Outlines are turned into signed distance fields once, on first use, and baked into a single
// atlas texture that `compute2D` samples. Glyphs (see SDFFont.swift) and SVG icons (see
// SVGIcon.swift) share it: both are quads whose coverage comes from a baked distance.
//
// A region's metrics and atlas uv are known on the CPU as soon as it is requested. The bake
// itself is queued and encoded into the next frame's command buffer, ahead of `compute2D`, so
// nothing waits on the GPU.

// type
// 0 - moveToPoint, starts new path
// 1 - addLineToPoint, adds line from current point to a new point. Element holds 1 point for destination
// 2 - addQuadCurveToPoint, adds a quadratice curve from current point to the specified point.
//     Element holds control point (point0) and a destination point (point1).
// 4 - closePath, path element that closes and completes a subpath. The element does not contain any points.
struct PathElement {
  package var point0 = float2()
  package var point1 = float2()
  package var type: UInt8 = 0
}

struct SubPath {
  package var start: UInt32 = 0
  package var end: UInt32 = 0
}

/// How a shape's distance is signed. Laid out as `mode` of `SDFShape` in GlyphSDF.metal.
enum SDFShapeMode: UInt32 {
  /// Inside where the winding number is not zero, the way fonts fill glyphs.
  case fillNonZero = 0
  /// Inside where the winding number is odd.
  case fillEvenOdd = 1
  /// Inside within `halfWidth` of the outline. Round caps and joins, as a distance field has.
  case stroke = 2
}

/// One fill or stroke of a bake region, laid out as `SDFShape` in GlyphSDF.metal.
private struct SDFShape {
  package var subPathStart: UInt32 = 0
  package var subPathEnd: UInt32 = 0
  package var mode: UInt32 = 0
  package var halfWidth: Float = 0
}

/// A fill or stroke to bake, in em space, y up. Its subpaths index into its own elements.
struct SDFShapeGeometry {
  package var mode: SDFShapeMode
  /// Half the stroke width in em. Unused by fills.
  package var halfWidth: Float = 0
  package var pathElements: [PathElement]
  package var subPaths: [SubPath]
}

/// Where a baked region landed.
struct SDFRegion {
  /// Em space bounds of the baked region, y up. The outline plus padding.
  package var boundsMin = float2()
  package var boundsMax = float2()
  /// The centers of the region's top left and bottom right texels, in atlas texels (sampled
  /// with `coord::pixel`), so they hold when the atlas grows.
  package var uvMin = float2()
  package var uvMax = float2()
}

private struct SDFBakeParams {
  package var origin = SIMD2<UInt32>()
  package var size = SIMD2<UInt32>()
  package var emTopLeft = float2()
  package var emPerTexel = Float()
  package var shapeStart = UInt32()
  package var shapeEnd = UInt32()
  package var pathElementCount = UInt32()
  package var subPathCount = UInt32()
}

/// A region waiting to be baked. Its shapes index into its own subpaths, and its subpaths into
/// its own elements; all of them are rebased when the batch is encoded.
private struct PendingBake {
  package var params: SDFBakeParams
  package var shapes: [SDFShape]
  package var pathElements: [PathElement]
  package var subPaths: [SubPath]
}

/// Builds the element list `bakeSDF` walks, one subpath at a time.
struct SDFPathBuilder {
  private(set) var pathElements: [PathElement] = []
  private(set) var subPaths: [SubPath] = []
  private(set) var currentPoint = float2()
  /// Fills close every subpath, as filling implies; strokes only close the ones that say so.
  package let closesOpenSubPaths: Bool

  private var subPathStart = 0
  private var startPoint = float2()
  private var isSubPathOpen = false

  package init(closesOpenSubPaths: Bool = true) {
    self.closesOpenSubPaths = closesOpenSubPaths
  }

  package var isEmpty: Bool { self.subPaths.isEmpty && !self.isSubPathOpen }

  mutating package func move(to point: float2) {
    self.endSubPath()
    self.subPathStart = self.pathElements.count
    self.isSubPathOpen = true
    self.currentPoint = point
    self.startPoint = point
    self.pathElements.append(PathElement(point0: point, type: 0))
  }

  mutating package func line(to point: float2) {
    self.openIfNeeded()
    // a zero length segment adds nothing to the distance field
    guard point != self.currentPoint else { return }
    self.currentPoint = point
    self.pathElements.append(PathElement(point0: point, type: 1))
  }

  mutating package func quad(_ control: float2, _ end: float2) {
    self.openIfNeeded()
    self.pathElements.append(PathElement(point0: control, point1: end, type: 2))
    self.currentPoint = end
  }

  /// Approximates the cubic by `2^levels` quadratics: it is halved `levels` times, and each
  /// piece gets the quadratic through its ends whose control point is the mean of the cubic's
  /// two, which is exact at its midpoint.
  mutating package func cubic(_ c1: float2, _ c2: float2, _ end: float2, levels: Int = 1) {
    self.openIfNeeded()
    let p0 = self.currentPoint
    guard levels > 0 else {
      self.quad((3 * (c1 + c2) - p0 - end) * 0.25, end)
      return
    }
    let p01 = (p0 + c1) * 0.5, p12 = (c1 + c2) * 0.5, p23 = (c2 + end) * 0.5
    let p012 = (p01 + p12) * 0.5, p123 = (p12 + p23) * 0.5
    let mid = (p012 + p123) * 0.5
    self.cubic(p01, p012, mid, levels: levels - 1)
    self.cubic(p123, p23, end, levels: levels - 1)
  }

  /// Adds a cubic, split finely enough that no quadratic strays more than `tolerance` from it.
  mutating package func cubic(_ c1: float2, _ c2: float2, _ end: float2, tolerance: Float) {
    let p0 = self.currentPoint
    // The distance between a cubic and its midpoint quadratic is at most sqrt(3)/36 times this,
    // and shrinks with the cube of the number of pieces.
    let error = length(end - 3 * c2 + 3 * c1 - p0) * (Float(3).squareRoot() / 36)
    let pieces = error > tolerance ? cbrt(error / max(tolerance, 1e-9)) : 1
    let levels = Int(ceil(log2(max(pieces, 1))))
    self.cubic(c1, c2, end, levels: min(max(levels, 1), 6))
  }

  mutating package func close() {
    guard self.isSubPathOpen else { return }
    self.pathElements.append(PathElement(type: 4))
    self.subPaths.append(SubPath(start: UInt32(self.subPathStart), end: UInt32(self.pathElements.count)))
    self.isSubPathOpen = false
    self.currentPoint = self.startPoint
  }

  /// Ends the last subpath and returns the path.
  mutating package func finish() -> ([PathElement], [SubPath]) {
    self.endSubPath()
    return (self.pathElements, self.subPaths)
  }

  private mutating func endSubPath() {
    guard self.isSubPathOpen else { return }
    if self.closesOpenSubPaths {
      self.close()
      return
    }
    // A lone move draws nothing.
    if self.pathElements.count - self.subPathStart > 1 {
      self.subPaths.append(SubPath(start: UInt32(self.subPathStart), end: UInt32(self.pathElements.count)))
    } else {
      self.pathElements.removeLast(self.pathElements.count - self.subPathStart)
    }
    self.isSubPathOpen = false
  }

  /// Drawing after a close starts a new subpath where the closed one started, as in SVG.
  private mutating func openIfNeeded() {
    if !self.isSubPathOpen {
      self.move(to: self.currentPoint)
    }
  }
}

/// A shelf packer over one r16Float texture holding every baked region. Regions are never freed,
/// so a baked one never changes: any window can sample it once its bake has run. Allocated from
/// under `SDFBaker`'s lock only.
///
/// The texture is as wide as it will ever be and starts short: when a region does not fit, the
/// atlas takes a new texture twice as tall, up to `maxHeight`, and `SDFBaker` copies the old one
/// into its top before the next bake. Regions keep their texels, and their coordinates are in
/// texels, so nothing baked before moves. Frames still in flight keep sampling the old texture,
/// which their command buffers hold.
final class SDFAtlas {
  private(set) var texture: MTLTexture
  package let width: Int
  package let maxHeight: Int
  package var height: Int { self.texture.height }

  private let device: MTLDevice
  private var cursor = SIMD2<Int>()
  private var rowHeight = 0
  // Keeps bilinear filtering of one region from ever reaching into its neighbour.
  private let spacing = 1

  /// 4096 × 256 texels is 2 MiB, about a screen of text in one size; at its tallest it is 32 MiB.
  package init(device: MTLDevice, width: Int = 4096, height: Int = 256, maxHeight: Int = 4096) {
    self.device = device
    self.width = width
    self.maxHeight = max(maxHeight, height)
    self.texture = Self.makeTexture(device, width: width, height: height)
  }

  private static func makeTexture(_ device: MTLDevice, width: Int, height: Int) -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r16Float, width: width, height: height, mipmapped: false
    )
    descriptor.storageMode = .private
    descriptor.usage = [.shaderRead, .shaderWrite]
    guard let texture = device.makeTexture(descriptor: descriptor) else {
      fatalError("Could not create the SDF atlas")
    }
    texture.label = "SDF atlas"
    return texture
  }

  /// Returns the top left texel of a free region of `regionSize` texels, growing the texture
  /// when it has to, or nil when the atlas is full.
  package func allocate(_ regionSize: SIMD2<Int>) -> SIMD2<Int>? {
    var cursor = self.cursor
    var rowHeight = self.rowHeight
    if cursor.x + regionSize.x > self.width {
      cursor = SIMD2(0, cursor.y + rowHeight + self.spacing)
      rowHeight = 0
    }
    guard regionSize.x <= self.width, cursor.y + regionSize.y <= self.maxHeight else {
      return nil
    }
    var height = self.height
    while cursor.y + regionSize.y > height {
      height *= 2
    }
    if height != self.height {
      self.texture = Self.makeTexture(self.device, width: self.width, height: min(height, self.maxHeight))
    }

    self.cursor = SIMD2(cursor.x + regionSize.x + self.spacing, cursor.y)
    self.rowHeight = max(rowHeight, regionSize.y)
    return cursor
  }
}

final class SDFBaker: @unchecked Sendable {
  static package let shared = SDFBaker()

  /// Distance field kept around the outline, so anti-aliasing has room outside it.
  static package let paddingTexels = 4

  package let device: MTLDevice
  package let atlas: SDFAtlas
  private let bakePipelineState: MTLComputePipelineState
  /// Guards `atlas`'s allocator, `pendingBakes` and `reportedAtlasFull`: every window's thread
  /// bakes, and whichever flushes first encodes them all (see `SharedGPUWork`).
  private let lock = NSLock()
  private var pendingBakes: [PendingBake] = []
  private var reportedAtlasFull = false
  /// The atlas texture as of the last encoded bakes, which holds everything baked so far: what
  /// frames sample. It lags `atlas.texture` after a growth until the next flush copies it into
  /// the new one. Written by `encodePendingBakes`, under `SharedGPUWork`'s lock, and read there.
  private(set) var sampledTexture: MTLTexture

  private init() {
    self.device = GPUDevice.main
    self.atlas = SDFAtlas(device: self.device)
    self.sampledTexture = self.atlas.texture

    do {
      let library = try self.device.makeDefaultLibrary(bundle: .module)
      guard let kernel = library.makeFunction(name: "bakeSDF") else {
        fatalError("bakeSDF kernel is missing from the Metal library")
      }
      self.bakePipelineState = try self.device.makeComputePipelineState(function: kernel)
    } catch {
      fatalError("Could not create the SDF bake pipeline: \(error)")
    }
  }

  /// Allocates a region for the union of `shapes` and queues its bake. `bounds` is the em space
  /// extent of what is inside, y up; the region adds padding around it. Returns nil, and says
  /// why, when there is nothing to bake or no room for it.
  package func bake(
    _ shapes: [SDFShapeGeometry], bounds: CGRect, texelsPerEm: Float, maxRegionTexels: Int, label: String
  ) -> SDFRegion? {
    guard
      !bounds.isNull, !bounds.isInfinite,
      bounds.minX.isFinite, bounds.minY.isFinite, bounds.width.isFinite, bounds.height.isFinite,
      bounds.width > 0, bounds.height > 0
    else {
      print("Skipping \(label): invalid outline bounds \(bounds)")
      return nil
    }
    let emPerTexel = 1 / texelsPerEm
    let padding = Float(Self.paddingTexels) * emPerTexel
    // Texel centers sit on an em grid starting at the padded top left corner, so the texel
    // count includes both ends.
    let emTopLeft = float2(Float(bounds.minX) - padding, Float(bounds.maxY) + padding)
    let regionSize = SIMD2<Int>(
      Int(ceil(Float(bounds.width) * texelsPerEm)) + 2 * Self.paddingTexels + 1,
      Int(ceil(Float(bounds.height) * texelsPerEm)) + 2 * Self.paddingTexels + 1
    )
    guard regionSize.x <= maxRegionTexels, regionSize.y <= maxRegionTexels else {
      print("Skipping \(label): \(regionSize.x)x\(regionSize.y) texels is too large to bake")
      return nil
    }
    // Built before the allocation, so the lock is held only for the allocation and the queueing.
    var bakeShapes: [SDFShape] = []
    var pathElements: [PathElement] = []
    var subPaths: [SubPath] = []
    for shape in shapes {
      let elementBase = UInt32(pathElements.count)
      let subPathBase = UInt32(subPaths.count)
      pathElements += shape.pathElements
      subPaths += shape.subPaths.map { SubPath(start: $0.start + elementBase, end: $0.end + elementBase) }
      bakeShapes.append(SDFShape(
        subPathStart: subPathBase, subPathEnd: UInt32(subPaths.count),
        mode: shape.mode.rawValue, halfWidth: shape.halfWidth
      ))
    }

    self.lock.lock()
    defer { self.lock.unlock() }
    guard let origin = self.atlas.allocate(regionSize) else {
      if !self.reportedAtlasFull {
        self.reportedAtlasFull = true
        print("SDF atlas (\(self.atlas.width)x\(self.atlas.maxHeight)) is full, new glyphs and icons are not drawn")
      }
      return nil
    }
    let regionExtent = float2(Float(regionSize.x - 1), Float(regionSize.y - 1)) * emPerTexel

    var region = SDFRegion()
    region.boundsMin = float2(emTopLeft.x, emTopLeft.y - regionExtent.y)
    region.boundsMax = float2(emTopLeft.x + regionExtent.x, emTopLeft.y)
    region.uvMin = float2(Float(origin.x), Float(origin.y)) + 0.5
    region.uvMax = float2(Float(origin.x + regionSize.x), Float(origin.y + regionSize.y)) - 0.5

    self.pendingBakes.append(PendingBake(
      params: SDFBakeParams(
        origin: SIMD2(UInt32(origin.x), UInt32(origin.y)),
        size: SIMD2(UInt32(regionSize.x), UInt32(regionSize.y)),
        emTopLeft: emTopLeft,
        emPerTexel: emPerTexel
      ),
      shapes: bakeShapes,
      pathElements: pathElements,
      subPaths: subPaths
    ))

    return region
  }

  package var hasPendingBakes: Bool {
    self.lock.withLock { !self.pendingBakes.isEmpty || self.atlas.texture !== self.sampledTexture }
  }

  /// Encodes every region queued so far, from any window, after copying the atlas into its new
  /// texture if it grew. Called by `SharedGPUWork.flush` only, on the bake queue; frames wait
  /// for it through its event before sampling `sampledTexture`.
  package func encodePendingBakes(into commandBuffer: MTLCommandBuffer) {
    let (pendingBakes, texture) = self.lock.withLock {
      defer { self.pendingBakes.removeAll(keepingCapacity: true) }
      return (self.pendingBakes, self.atlas.texture)
    }
    let previous = self.sampledTexture
    if texture !== previous {
      // Everything baked so far is in `previous`, or queued ahead of this on the same queue.
      // Textures the atlas grew through without a flush in between were never baked into.
      guard let blit = commandBuffer.makeBlitCommandEncoder() else {
        fatalError("Could not encode the SDF atlas growth")
      }
      blit.label = "SDF atlas growth"
      blit.copy(
        from: previous, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
        sourceSize: MTLSize(width: previous.width, height: previous.height, depth: 1),
        to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
      )
      blit.endEncoding()
      self.sampledTexture = texture
    }
    guard !pendingBakes.isEmpty else {
      return
    }

    var pathElements: [PathElement] = []
    var subPaths: [SubPath] = []
    var shapes: [SDFShape] = []
    var params: [SDFBakeParams] = []
    for bake in pendingBakes {
      let elementBase = UInt32(pathElements.count)
      let subPathBase = UInt32(subPaths.count)
      let shapeBase = UInt32(shapes.count)
      pathElements += bake.pathElements
      subPaths += bake.subPaths.map { SubPath(start: $0.start + elementBase, end: $0.end + elementBase) }
      shapes += bake.shapes.map {
        var shape = $0
        shape.subPathStart += subPathBase
        shape.subPathEnd += subPathBase
        return shape
      }

      var bakeParams = bake.params
      bakeParams.shapeStart = shapeBase
      bakeParams.shapeEnd = shapeBase + UInt32(bake.shapes.count)
      params.append(bakeParams)
    }

    // A region with nothing in it still bakes, as all outside; Metal rejects empty buffers.
    if pathElements.isEmpty { pathElements.append(PathElement()) }
    if subPaths.isEmpty { subPaths.append(SubPath()) }
    if shapes.isEmpty { shapes.append(SDFShape()) }

    guard
      let pathElementBuffer = self.upload(pathElements, label: "SDF path elements"),
      let subPathBuffer = self.upload(subPaths, label: "SDF subpaths"),
      let shapeBuffer = self.upload(shapes, label: "SDF shapes"),
      let encoder = commandBuffer.makeComputeCommandEncoder()
    else {
      fatalError("Could not encode the SDF bakes")
    }
    encoder.label = "SDF bake"

    encoder.setComputePipelineState(self.bakePipelineState)
    encoder.setTexture(texture, index: 0)
    encoder.setBuffer(pathElementBuffer, offset: 0, index: 1)
    encoder.setBuffer(subPathBuffer, offset: 0, index: 2)
    encoder.setBuffer(shapeBuffer, offset: 0, index: 3)

    let width = self.bakePipelineState.threadExecutionWidth
    let height = self.bakePipelineState.maxTotalThreadsPerThreadgroup / width
    for var bakeParams in params {
      bakeParams.pathElementCount = UInt32(pathElements.count)
      bakeParams.subPathCount = UInt32(subPaths.count)
      encoder.setBytes(&bakeParams, length: MemoryLayout<SDFBakeParams>.stride, index: 0)

      let size = SIMD2<Int>(Int(bakeParams.size.x), Int(bakeParams.size.y))
      encoder.dispatchThreadgroups(
        MTLSize(width: (size.x + width - 1) / width, height: (size.y + height - 1) / height, depth: 1),
        threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1)
      )
    }
    encoder.endEncoding()
  }

  /// A buffer holding `values`, made for this flush: nothing waits for a flush to complete, so
  /// the next one can't reuse it.
  private func upload<T>(_ values: [T], label: String) -> MTLBuffer? {
    let buffer = values.withUnsafeBytes { bytes in
      self.device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
    }
    buffer?.label = label
    return buffer
  }
}
