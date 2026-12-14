import Foundation
import simd

/// Four suspension points on a sprung body. X is forward, Y up, Z across.
/// Keep each wheel quantity in its own four-wide column.
public struct VehicleFrame: Sendable {
  public typealias F = SIMD4<Float>
  public typealias V = SIMD3<Float>
  public static let radius: Float = 0.275
  public static let axle: F = [0.68, 0.68, -0.68, -0.68]
  public static let track: F = [-0.505, 0.505, -0.505, 0.505]
  public var center: V = [-2.35, 0.57, 0]
  public var heading: Float = 0, pitch: Float = 0, roll: Float = 0, speed: Float = 0,
    distance: Float = 0
  public var springTravel = F.zero, normal = F(repeating: 735.75), slip = F.zero, steering = F.zero
  public var spin = F.zero, angularSpeed = F.zero, road = F.zero, hubHeight = F(repeating: radius)
  public var brake: Float = 0, longitudinal = F.zero
  private var lift: Float = 0, pitchRate: Float = 0, rollRate: Float = 0, wheelLift = F.zero
  public static func elevation(_ x: Float, _ z: Float, _ amplitude: Float) -> Float {
    let p = (x - 0.29 * z) / 0.53
    let across = max(0, abs(z) - 1.05) / 0.45
    return abs(p) < 1 && across < 1
      ? amplitude * pow(cos(p * .pi / 2), 2) * pow(cos(across * .pi / 2), 2) : 0
  }
  var preparedX: F?, preparedZ: F?
  public func hub(_ i: Int) -> V {
    if let preparedX, let preparedZ { return V(preparedX[i], hubHeight[i], preparedZ[i]) }
    let x = Self.axle[i]
    let z = Self.track[i]
    return V(
      center.x + cos(heading) * x - sin(heading) * z, hubHeight[i],
      center.z + sin(heading) * x + cos(heading) * z)
  }
  mutating func advance(_ input: MachineInput, tick: Int) {
    let cfg = input.settings
    let dt: Float = 1 / 480
    let time = Float(tick) / 120
    let accelLimit: Float = 2.85
    let goal = 1.31 * min(2, input.speed)
    brake = min(1, max(0, (time - cfg.brake) * 6))
    let turn = cfg.steer * sin((time * 0.49 + input.phase) * Float.pi) * min(1, time)
    let curvature = tan(turn) / 1.36
    for i in 0..<2 { steering[i] = atan(1.36 * curvature / (1 - Self.track[i] * curvature)) }
    let mass: Float = 300
    let g: Float = 9.81
    let tireMass: Float = 12
    let damper = 1.3 * sqrt(cfg.spring * mass / 4)
    for _ in 0..<4 {
      let old = hubHeight
      let velocity = (1 - Self.track * curvature) * speed
      let ride = center.y + Self.axle * pitch + Self.track * roll
      let rate = lift + Self.axle * pitchRate + Self.track * rollRate
      springTravel = hubHeight - Self.radius - (ride - 0.57)
      let force = mass * g / 4 + springTravel * cfg.spring + (wheelLift - rate) * damper
      var total: Float = 0
      for i in 0..<4 {
        let p = hub(i)
        road[i] = Self.elevation(p.x, p.z, cfg.bump)
        wheelLift[i] += (-force[i] / tireMass - g) * dt
        let predicted = old[i] + wheelLift[i] * dt
        hubHeight[i] = max(road[i] + Self.radius, predicted)
        normal[i] = max(0, (hubHeight[i] - predicted) * tireMass / (dt * dt))
        wheelLift[i] = (hubHeight[i] - old[i]) / dt
        let rolling = velocity[i] / cos(steering[i])
        let diff = angularSpeed[i] * Self.radius - rolling
        let limit = cfg.friction * normal[i]
        let traction = max(-limit, min(limit, diff * 2400))
        longitudinal[i] = traction
        let drive = max(0, min(accelLimit, (goal - speed) * 4)) * (1 - brake)
        let applied = (drive * mass / 4 - traction) * Self.radius
        let free = angularSpeed[i] + applied * dt / 1.1
        let decel = brake * 160 * dt / 1.1
        angularSpeed[i] = max(0, free - decel)
        spin[i] += angularSpeed[i] * dt
        slip[i] = (angularSpeed[i] * Self.radius - rolling) / max(0.35, abs(rolling))
        total += traction * cos(steering[i])
      }
      lift += (force.sum() / mass - g) * dt
      center.y += lift * dt
      pitchRate += (dot(force, Self.axle) + total * 0.32) * dt / 135
      rollRate += (dot(force, Self.track) - mass * speed * speed * curvature * 0.32) * dt / 81
      pitch += pitchRate * dt
      roll += rollRate * dt
      speed = max(0, speed + (total / mass - speed * 0.12) * dt)
      let dx = speed * dt
      distance += dx
      heading += dx * curvature
      center.x += dx * cos(heading)
      center.z += dx * sin(heading)
    }
  }
}

public struct TransmissionFrame: Sendable {
  public let inputAngle, outputAngle, ratio, slider, rodAngle, residual: Float
  public let pin: SIMD2<Float>
  public init(_ input: MachineInput, tick: Int) {
    let s = input.settings
    let a = (Float(tick) / 120 * input.speed + 2 * input.phase) * Float.pi
    let ratio = -Float(s.driver) / Float(s.follower)
    let b = a * ratio
    let y = s.crank * sin(b)
    let x = s.crank * cos(b)
    let distance = sqrt(max(0, s.rod * s.rod - y * y))
    self.init(s, values: [a, b, x + distance, atan2(-y, distance)])
  }
  init(_ s: MachineSettings, values: SIMD4<Float>) {
    inputAngle = values.x
    outputAngle = values.y
    ratio = -Float(s.driver) / Float(s.follower)
    pin = [s.crank * cos(values.y), s.crank * sin(values.y)]
    slider = values.z
    rodAngle = values.w
    let end = pin + SIMD2(cos(rodAngle), sin(rodAngle)) * s.rod
    residual = length(end - SIMD2(slider, 0))
  }
}
