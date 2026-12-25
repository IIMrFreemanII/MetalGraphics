import Metal
import MetalGraphicsGeometry
import simd

/// The edges of a mesh that is worked on, what is picked of it and what the pointer is at, drawn over the finished frame in every
/// shading. The mesh itself hides what lies behind it; other objects do not.
public struct SceneMarks: Equatable, Sendable {
  public struct Element: Equatable, Sendable {
    public var domain: PolyDomain
    public var index: Int
    public init(_ domain: PolyDomain, _ index: Int) { (self.domain, self.index) = (domain, index) }
  }
  /// Display sRGB with an opacity, and widths in pixels of the frame.
  public struct Style: Equatable, Sendable {
    public var edge: SIMD4<Float> = [1, 1, 1, 0.55]
    public var point: SIMD4<Float> = [1, 1, 1, 1]
    public var picked: SIMD4<Float> = [0.04, 0.52, 1, 1]
    public var hover: SIMD4<Float> = [0.04, 0.52, 1, 0.55]
    public var preview: SIMD4<Float> = [1, 0.8, 0.1, 1]
    /// How strongly a picked face takes the colour of the pick.
    public var tint: Float = 0.38
    /// The line round a point, and round a picked one.
    public var pointRim: SIMD4<Float> = [0.1, 0.1, 0.12, 0.8]
    public var pickedRim: SIMD4<Float> = [1, 1, 1, 1]
    public var edgeWidth: Float = 2
    public var pickedWidth: Float = 5
    public var pointSize: Float = 9
    /// How strongly the edges behind the mesh show when it is seen through.
    public var hidden: Float = 0.3
    public init() {}
  }
  public var mesh: EditedMesh
  public var transform: simd_float4x4
  public var pick: PolyPick?
  public var hovered: Element?
  public var showsPoints = false
  /// Lines that are not there yet, two ends each, in the mesh's own space.
  public var preview: [SIMD3<Float>] = []
  public var seesThrough = false
  public var style = Style()
  public init(_ mesh: EditedMesh, transform: simd_float4x4) {
    (self.mesh, self.transform) = (mesh, transform)
  }
}

/// `SceneMarks.metal`'s uniforms, one set for each draw.
private struct MarkUniforms {
  var clip: simd_float4x4
  var color: SIMD4<Float>
  /// The frame in pixels, how wide a line or point is, and how wide the rim of a point.
  var screen: SIMD4<Float>
  var rim: SIMD4<Float>
}

/// Draws `SceneMarks`. Everything is made when marks are first drawn.
final class MarkPass {
  private enum Shape { case faces, lines, points }
  private struct Draw {
    var shape: Shape
    var positions: UInt64
    var indices: UInt64
    var count: Int
    var color: SIMD4<Float>
    var width: Float = 0
    var rim = SIMD4<Float>.zero
  }
  /// What stays as long as the mesh does.
  private struct Store {
    let mesh: EditedMesh
    let positions, triangles, edges: any MTLBuffer
  }
  private let device: any MTLDevice
  private let depthOnly, faces, lines, points: any MTLRenderPipelineState
  private let writes, inFront, behind: any MTLDepthStencilState
  private var store: Store?

  init(_ device: any MTLDevice, _ library: any MTLLibrary) throws {
    self.device = device
    let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    func pipeline(_ vertex: String, _ fragment: String, colors: Bool = true) throws -> any MTLRenderPipelineState {
      func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
        let function = MTL4LibraryFunctionDescriptor()
        (function.library, function.name) = (library, name)
        return function
      }
      let descriptor = MTL4RenderPipelineDescriptor()
      descriptor.vertexFunctionDescriptor = function(vertex)
      descriptor.fragmentFunctionDescriptor = function(fragment)
      let color = descriptor.colorAttachments[0]!
      color.pixelFormat = .rgba8Unorm
      if colors {
        color.blendingState = .enabled
        (color.sourceRGBBlendFactor, color.destinationRGBBlendFactor) = (.sourceAlpha, .oneMinusSourceAlpha)
        (color.sourceAlphaBlendFactor, color.destinationAlphaBlendFactor) = (.zero, .one)
      } else {
        color.writeMask = []
      }
      return try compiler.makeRenderPipelineState(descriptor: descriptor)
    }
    depthOnly = try pipeline("markFace", "markFill", colors: false)
    faces = try pipeline("markFace", "markFill")
    lines = try pipeline("markLine", "markLineFill")
    points = try pipeline("markPoint", "markPointFill")
    func depth(_ compare: MTLCompareFunction, writes: Bool = false) throws -> any MTLDepthStencilState {
      let descriptor = MTLDepthStencilDescriptor()
      (descriptor.depthCompareFunction, descriptor.isDepthWriteEnabled) = (compare, writes)
      guard let state = device.makeDepthStencilState(descriptor: descriptor) else { throw RenderFailure("Metal could not configure depth testing.") }
      return state
    }
    writes = try depth(.less, writes: true)
    inFront = try depth(.lessEqual)
    behind = try depth(.greater)
  }

  private func buffer<T>(_ values: [T]) throws -> any MTLBuffer {
    let made = values.withUnsafeBytes { bytes in device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared) }
    guard let made else { throw RenderFailure("Metal could not allocate the marks of a mesh.") }
    return made
  }

  /// Draws into `color`; `depth` is cleared and used. `use` keeps a resource until the frame is done.
  func draw(_ marks: SceneMarks, camera: OrbitCamera, color: any MTLTexture, depth: any MTLTexture, command: any MTL4CommandBuffer,
            table: any MTL4ArgumentTable, use: (any MTLAllocation) -> Void) throws {
    let mesh = marks.mesh, topology = mesh.topology, style = marks.style
    guard !mesh.mesh.isEmpty else { return }
    if store?.mesh !== mesh {
      store = Store(mesh: mesh, positions: try buffer(mesh.mesh.positions), triangles: try buffer(mesh.triangles),
                    edges: try buffer(topology.edges.map { SIMD2<UInt32>(truncatingIfNeeded: $0) }))
    }
    let store = store!
    for made in [store.positions, store.triangles, store.edges] { use(made) }

    let clip = camera.viewProjection(aspect: Float(color.width) / Float(color.height)) * marks.transform
    let screen = SIMD2(Float(color.width), Float(color.height))
    // How many pixels an edge has, about. In a dense mesh lines and points step back, or nothing of the shape would be left.
    let row = SIMD3(clip.columns.0.y, clip.columns.1.y, clip.columns.2.y), away = max(1e-6, (clip * SIMD4(mesh.middle, 1)).w)
    let pixels = mesh.edgeLength * simd_length(row) / away * screen.y / 2
    let rimWidth = min(style.pickedWidth, max(style.edgeWidth, pixels / 6)), thin = min(1, max(0.12, pixels / 16))

    // What changes with every pick goes into one list for the frame.
    var list = [UInt32](), places = [(Shape, Int, Int, SIMD4<Float>, Float, SIMD4<Float>)]()
    func add(_ shape: Shape, _ indices: [UInt32], _ color: SIMD4<Float>, _ width: Float = 0, rim: SIMD4<Float> = .zero) {
      guard !indices.isEmpty else { return }
      let each = switch shape { case .faces: 3; case .lines: 2; case .points: 1 }
      // Edges are read in pairs.
      if list.count % 2 == 1 { list.append(0) }
      places.append((shape, list.count, indices.count / each, color, width, rim))
      list += indices
    }
    func triangles(_ f: Int) -> ArraySlice<UInt32> { mesh.triangles[3 * Int(mesh.firstTriangle[f])..<3 * Int(mesh.firstTriangle[f + 1])] }
    func ends(_ e: Int) -> [UInt32] { [UInt32(topology.edges[e].x), UInt32(topology.edges[e].y)] }
    func faint(_ color: SIMD4<Float>, _ part: Float) -> SIMD4<Float> { [color.x, color.y, color.z, color.w * part] }
    func rim(_ faces: [Int]) -> [UInt32] {
      var seen = Set<Int32>()
      return faces.flatMap { f in mesh.mesh.face(f).filter { seen.insert(topology.edgeOf[$0]).inserted }.flatMap { ends(Int(topology.edgeOf[$0])) } }
    }
    if let pick = marks.pick {
      let picked = pick.members.indices.filter { pick.members[$0] }
      switch pick.domain {
      case .point: add(.points, picked.map(UInt32.init), style.picked, min(style.pointSize * 1.4, max(4, pixels / 2)), rim: style.pickedRim)
      case .edge: add(.lines, picked.flatMap(ends), style.picked, style.pickedWidth)
      default:
        add(.faces, picked.flatMap(triangles), faint(style.picked, style.tint))
        add(.lines, rim(picked), faint(style.picked, max(thin, 0.4)), rimWidth)
      }
    }
    if let hovered = marks.hovered, hovered.index < mesh.count(hovered.domain) {
      switch hovered.domain {
      case .point: add(.points, [UInt32(hovered.index)], style.hover, style.pointSize * 1.6)
      case .edge: add(.lines, ends(hovered.index), style.hover, style.pickedWidth)
      default: add(.faces, Array(triangles(hovered.index)), faint(style.hover, style.tint))
      }
    }

    var draws = [Draw(shape: .faces, positions: store.positions.gpuAddress, indices: store.triangles.gpuAddress, count: mesh.triangles.count / 3, color: .zero)]
    draws.append(Draw(shape: .lines, positions: store.positions.gpuAddress, indices: store.edges.gpuAddress, count: topology.edges.count,
                      color: faint(style.edge, thin), width: style.edgeWidth))
    if marks.showsPoints, pixels > 6 {
      let all = try buffer(mesh.mesh.positions.indices.map(UInt32.init))
      use(all)
      draws.append(Draw(shape: .points, positions: store.positions.gpuAddress, indices: all.gpuAddress, count: mesh.mesh.pointCount,
                        color: style.point, width: min(style.pointSize, max(3, pixels / 3)), rim: style.pointRim))
    }
    if !list.isEmpty {
      let made = try buffer(list)
      use(made)
      for (shape, start, count, color, width, rim) in places {
        draws.append(Draw(shape: shape, positions: store.positions.gpuAddress, indices: made.gpuAddress + UInt64(4 * start), count: count,
                          color: color, width: width, rim: rim))
      }
    }
    if marks.preview.count > 1 {
      let positions = try buffer(marks.preview), indices = try buffer(marks.preview.indices.map(UInt32.init))
      use(positions)
      use(indices)
      draws.append(Draw(shape: .lines, positions: positions.gpuAddress, indices: indices.gpuAddress, count: marks.preview.count / 2,
                        color: style.preview, width: style.pickedWidth))
    }

    // The faint ones behind come first.
    func values(_ draw: Draw, _ part: Float = 1) -> MarkUniforms {
      MarkUniforms(clip: clip, color: faint(draw.color, part), screen: [screen.x, screen.y, draw.width, draw.rim.w > 0 ? draw.width * 0.2 : 0], rim: faint(draw.rim, part))
    }
    var uniforms = draws.map { values($0) }
    let hidden = marks.seesThrough ? draws.indices.dropFirst().filter { draws[$0].shape != .faces } : []
    uniforms += hidden.map { values(draws[$0], style.hidden) }
    // Metal wants each set of uniforms at a multiple of 256 bytes on some devices.
    let each = 256
    guard let sets = device.makeBuffer(length: each * uniforms.count, options: .storageModeShared) else {
      throw RenderFailure("Metal could not allocate the marks of a mesh.")
    }
    for (i, one) in uniforms.enumerated() { sets.contents().storeBytes(of: one, toByteOffset: i * each, as: MarkUniforms.self) }
    use(sets)

    let pass = MTL4RenderPassDescriptor()
    let attachment = pass.colorAttachments[0]!
    (attachment.texture, attachment.loadAction, attachment.storeAction) = (color, .load, .store)
    (pass.depthAttachment.texture, pass.depthAttachment.loadAction, pass.depthAttachment.clearDepth, pass.depthAttachment.storeAction) = (depth, .clear, 1, .dontCare)
    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw RenderFailure("Metal could not encode the marks of a mesh.") }
    defer { encoder.endEncoding() }
    encoder.barrier(afterQueueStages: [.fragment, .dispatch], beforeStages: [.vertex, .fragment])
    encoder.setArgumentTable(table, stages: [.vertex, .fragment])
    encoder.setCullMode(.none)
    func issue(_ i: Int, _ set: Int) {
      let draw = draws[i]
      table.setAddress(sets.gpuAddress + UInt64(set * each), index: 13)
      table.setAddress(draw.indices, index: 14)
      table.setAddress(draw.positions, index: 18)
      switch draw.shape {
      case .faces: encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3 * draw.count)
      case .lines, .points: encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: draw.count)
      }
    }
    func pipeline(_ shape: Shape) -> any MTLRenderPipelineState { switch shape { case .faces: faces; case .lines: lines; case .points: points } }
    // The surface lies a little further back than it is, so that a line on it shows on both sides of the edge.
    encoder.setDepthBias(8, slopeScale: 2.5, clamp: 0)
    encoder.setRenderPipelineState(depthOnly)
    encoder.setDepthStencilState(writes)
    issue(0, 0)
    encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
    encoder.setDepthStencilState(behind)
    for (k, i) in hidden.enumerated() {
      encoder.setRenderPipelineState(pipeline(draws[i].shape))
      issue(i, draws.count + k)
    }
    encoder.setDepthStencilState(inFront)
    for i in draws.indices.dropFirst() {
      encoder.setRenderPipelineState(pipeline(draws[i].shape))
      issue(i, i)
    }
  
  }
}
