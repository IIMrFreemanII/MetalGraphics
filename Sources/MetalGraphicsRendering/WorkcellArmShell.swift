import Foundation
import simd

/// Bake the castings and repeated hardware into one indexed mesh per joint
/// and finish. Instances share all prototypes and use only rigid transforms.
struct WorkcellArmShell: Sendable {
  typealias V = SIMD3<Float>
  enum Mount: Sendable {
    case base, upper, fore, tool
    case jaw(Float)
  }
  enum Paint: String, CaseIterable, Sendable {
    case graphite, enamel, orange, steel
    var color: V {
      switch self {
      case .graphite: return [0.077, 0.096, 0.119]
      case .enamel: return [0.92, 0.9, 0.81]
      case .orange: return [1, 0.345, 0.048]
      case .steel: return [0.59, 0.65, 0.67]
      }
    }
    var metal: Float {
      switch self {
      case .graphite: return 0.41
      case .steel: return 0.78
      default: return 0.12
      }
    }
    var roughness: Float { self == .steel ? 0.27 : 0.36 }
  }
  let mount: Mount
  let paint: Paint
  let name: String
  let mesh: SceneMesh

  private struct Stock {
    var positions = [V]()
    var normals = [V]()
    var indices = [UInt32]()
    mutating func add(_ mesh: SceneMesh, at p: V, size: V, rotation: simd_quatf) {
      let start = UInt32(positions.count)
      for i in mesh.positions.indices {
        positions.append(p + rotation.act(mesh.positions[i] * size))
        normals.append(normalize(rotation.act(mesh.normals[i] / size)))
      }
      for i in mesh.indices { indices.append(start + i) }
    }
  }

  static let shared = Result { () throws -> [Self] in
    guard let block = MachineMeshes.block, let disc = MachineMeshes.disc,
      let rim = MachineMeshes.wheel
    else {
      throw StudioError.invalid("Unable to build arm castings.")
    }
    var result = [Self]()
    var stock = [Paint: Stock]()
    func append(
      _ paint: Paint, _ p: V, _ size: V, _ mesh: SceneMesh = block, _ q: simd_quatf = identityQ
    ) {
      stock[paint, default: Stock()].add(mesh, at: p, size: size, rotation: q)
    }
    func finish(_ name: String, _ mount: Mount) throws {
      for paint in Paint.allCases {
        guard let data = stock[paint] else { continue }
        let mesh = try SceneMesh(
          positions: data.positions, normals: data.normals, indices: data.indices)
        result.append(
          Self(
            mount: mount, paint: paint, name: "Manipulator " + name + " " + paint.rawValue,
            mesh: mesh))
      }
      stock.removeAll(keepingCapacity: true)
    }
    func rz(_ angle: Float) -> simd_quatf { simd_quatf(angle: angle, axis: [0, 0, 1]) }
    let up = simd_quatf(angle: -Float.pi / 2, axis: [1, 0, 0])
    let sides: [Float] = [-1, 1]
    func drum(_ paint: Paint, _ y: Float, _ d: Float, _ h: Float) {
      append(paint, [0, y, 0], [d, d, h], disc, up)
    }

    // Turntable, brake ring and bearing yoke. The shoulder is local zero.
    drum(.graphite, -0.526, 0.615, 0.068)
    drum(.orange, -0.476, 0.517, 0.038)
    drum(.enamel, -0.401, 0.504, 0.120)
    drum(.graphite, -0.326, 0.441, 0.048)
    drum(.steel, -0.3, 0.427, 0.016)
    drum(.orange, -0.271, 0.473, 0.053)
    for i in 0..<8 {
      let a = Float(i) * .pi / 4
      append(.steel, [0.282 * cos(a), -0.488, 0.282 * sin(a)], [0.031, 0.031, 0.018], disc, up)
    }
    append(.enamel, [0, -0.16, 0], [0.352, 0.2, 0.371])
    for s in sides {
      append(.enamel, [0, -0.064, s * 0.149], [0.367, 0.181, 0.081])
      append(.enamel, [0, 0, s * 0.149], [0.37, 0.37, 0.084], disc)
    }
    try finish("Plinth", .base)

    // Stepped endcaps on both sides of the drive axles. The off-centre
    // timing index rotates with the member rather than the fixed yoke.
    func bearing(_ diameter: Float, _ width: Float) {
      append(.graphite, .zero, [diameter, diameter, width], disc)
      for s in sides {
        let z = s * width * 0.5
        append(.steel, [0, 0, z], [diameter * 0.85, diameter * 0.85, 0.022], rim)
        append(.orange, [0, 0, z + s * 0.012], [diameter * 0.78, diameter * 0.78, 0.019], rim)
        append(.graphite, [0, 0, z + s * 0.013], [diameter * 0.39, diameter * 0.39, 0.028], disc)
        append(.steel, [0, 0, z + s * 0.023], [diameter * 0.21, diameter * 0.21, 0.018], disc)
        append(.enamel, [0.29 * diameter, 0, z + s * 0.023], [diameter * 0.145, 0.013, 0.006])
      }
    }
    bearing(0.313, 0.405)
    let a = WorkcellArm.upper
    append(.orange, [a * 0.5, 0, 0], [a, 0.249, 0.191])
    append(.orange, [a, 0, 0], [0.302, 0.302, 0.211], disc)
    append(.graphite, [0.518, -0.128, 0], [0.78, 0.045, 0.145])
    for s in sides {
      append(.enamel, [0.537, 0, s * 0.098], [0.794, 0.214, 0.037])
      append(.graphite, [0.573, -0.005, s * 0.117], [0.523, 0.051, 0.011])
      for i in 0..<3 {
        append(
          .orange, [0.705 + 0.04 * Float(i), -0.005, s * 0.124], [0.023, 0.039, 0.005], block,
          rz(-0.3))
      }
    }
    try finish("Shoulder", .upper)

    bearing(0.277, 0.312)
    let b = WorkcellArm.fore
    append(.graphite, [b * 0.48, -0.012, 0], [b * 0.924, 0.122, 0.169])
    append(.enamel, [b * 0.46, 0.024, 0], [b * 0.8, 0.152, 0.197])
    append(.orange, [b * 0.84, 0.013, 0], [0.079, 0.174, 0.197])
    append(.steel, [b * 0.935, 0, 0], [0.15, 0.11, 0.132])
    append(.steel, [b * 0.48, -0.086, 0], [0.721, 0.052, 0.065])
    append(.graphite, [b * 0.46, 0.103, 0], [0.646, 0.028, 0.093])
    for s in sides {
      for i in 0..<5 {
        append(
          .graphite, [0.215 + 0.038 * Float(i), 0.025, 0.1 * s], [0.014, 0.081, 0.009], block,
          rz(-0.32))
      }
      append(.orange, [0.717, 0.025, 0.1 * s], [0.112, 0.03, 0.009])
    }
    try finish("Elbow", .fore)

    append(.enamel, [0, WorkcellArm.offset, 0], [0.194, 0.194, 0.172], disc)
    for s in sides {
      append(.graphite, [0, WorkcellArm.offset, 0.09 * s], [0.129, 0.129, 0.025], disc)
      append(.orange, [0, WorkcellArm.offset, 0.106 * s], [0.098, 0.098, 0.013], rim)
    }
    drum(.steel, 0.232, 0.115, 0.061)
    drum(.graphite, 0.21, 0.145, 0.038)
    drum(.orange, 0.188, 0.165, 0.023)
    append(.graphite, [0, 0.151, 0], [0.143, 0.06, 0.417])
    append(.steel, [0, 0.126, 0], [0.115, 0.022, 0.407])
    try finish("Wrist", .tool)

    for s in sides {
      append(.graphite, [0, 0.108, s * 0.037], [0.118, 0.039, 0.063])
      append(.orange, [0, 0.032, s * 0.033], [0.085, 0.17, 0.035])
      append(.graphite, [0, 0, s * 0.013], [0.092, 0.1, 0.014])
      // Seat the rubber pads in the backing plate. Their inward faces
      // coincide with the tangent planes of the solver's contact spheres.
      let r = WorkcellArm.padRadius
      for p in WorkcellArm.padPattern {
        let z = s * (r / 2 - WorkcellArm.compression)
        append(.graphite, V(p, z), [2 * r, 2 * r, r], disc)
      }
      append(.graphite, [0, 0.064, s * 0.054], [0.036, 0.036, 0.012], disc)
      try finish(s > 0 ? "Front jaw" : "Back jaw", .jaw(s))
    }
    return result
  }
}
