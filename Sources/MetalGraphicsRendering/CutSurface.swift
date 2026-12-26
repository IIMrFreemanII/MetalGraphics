import Metal
import simd

extension SceneObject {
  /// Its surface with its relief, cut into at most `limit` triangles on the GPU as for a picture.
  func cutSurface(limit: Int) throws -> (points: [SIMD3<Float>], normals: [SIMD3<Float>], uv: [SIMD2<Float>], indices: [UInt32]) {
    guard let device = MTLCreateSystemDefaultDevice() else { throw StudioError.invalid("No GPU.") }
    let gpu = try SceneGPU(device: device)
    gpu.reliefPolicy = ReliefPolicy(limit: limit)
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = .realtime
    let frame = try gpu.render(scene: RenderScene(objects: [self], lights: []), camera: OrbitCamera(target: .zero, distance: 1, yaw: 0, pitch: 0),
                               selected: nil, options: options, pixelSize: [16, 16])
    guard frame.readyEvent?.wait(untilSignaledValue: frame.readyValue, timeoutMS: 60_000) != false, let cut = gpu.cutSurface(id) else {
      throw StudioError.invalid("The relief could not be cut.")
    }
    return cut
  }
}
