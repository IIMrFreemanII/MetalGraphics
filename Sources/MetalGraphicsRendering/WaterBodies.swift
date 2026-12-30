import MetalGraphicsEffects
import MetalGraphicsPhysics
import simd

extension WaterFloats {
  /// Bodies of a world that water carries, each with the shape that the water meets, around the middle of its mass. What stands is left out: it is an obstacle of the water. `name` tells
  /// the world from any other. From now on nobody else may ask the world for a tick that the water has not got to (`SolidWorld.pushed`).
  public init(_ world: any SolidWorld, _ bodies: [(body: Int, shape: AirShape)], name: [UInt8]) {
    let all = bodies.compactMap { b in world.weight(of: b.body).map { (body: b.body, shape: b.shape, mass: $0.mass, inertia: $0.inertia) } }
    self.init(name: name, told: { world.pushed + 1 }, bodies: { tick in
      try all.map {
        let p = try world.body($0.body, at: tick)
        return WaterBody(AirObstacle(shape: $0.shape, position: p.position, rotation: p.rotation, velocity: p.velocity, spin: p.angular), mass: $0.mass, inertia: $0.inertia)
      }
    }, push: { tick, pushes in
      _ = try world.poseBuffer(at: tick)
      try world.push(at: tick, zip(all, pushes).map { ($0.body, $1.velocity, $1.spin) })
    })
  }
}
