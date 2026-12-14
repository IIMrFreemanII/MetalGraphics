import Foundation
import MetalGraphicsPhysics
import simd

private typealias Q = simd_quatf
private typealias P = SIMD3<Float>
private let graphite = P(0.115, 0.15, 0.18)
private let steel = P(0.45, 0.52, 0.56)
private let ivory = P(0.9, 0.89, 0.82)
private let saffron = P(1, 0.51, 0.055)
private let marine = P(0.045, 0.43, 0.49)
private let copper = P(0.87, 0.41, 0.15)
private let white = P(1, 0.97, 0.84)
private func rx(_ a: Float) -> Q { Q(angle: a, axis: [1, 0, 0]) }
private func ry(_ a: Float) -> Q { Q(angle: a, axis: [0, 1, 0]) }
private func rz(_ a: Float) -> Q { Q(angle: a, axis: [0, 0, 1]) }

extension RigPose {
  private mutating func piece(
    _ id: String, _ p: P, _ size: P, _ color: P, _ q: Q = rz(0),
    _ mesh: SceneMesh? = MachineMeshes.block, _ metal: Float = 0.22
  ) {
    add(
      RigPart(id, p, size, color, mesh: mesh), orientation: q, metal: metal,
      roughness: metal > 0.5 ? 0.25 : 0.39)
  }
  private mutating func shaft(
    _ id: String, _ start: P, _ end: P, _ width: Float, _ depth: Float, _ color: P
  ) {
    let v = end - start
    let len = length(v)
    let q = len > 0.0001 ? Q(from: P(0, 1, 0), to: v / len) : rz(0)
    piece(id, (start + end) * 0.5, [width, max(0.001, len), depth], color, q)
  }
  mutating func drawMachine(_ input: MachineInput, _ frame: MachineFrame, debug: Bool) {
    switch frame {
    case .walker(let w): drawRobot(input, w, debug)
    case .car(let c): drawCar(input, c, debug)
    case .gears(let g): drawLinkage(input, g, debug)
    }
  }
  private mutating func drawRobot(_ input: MachineInput, _ w: WalkerFrame, _ debug: Bool) {
    let h = input.height
    let d = w.dimensions
    let orientation = ry(w.yaw) * rz(-w.lean)
    func local(_ p: P) -> P { w.root + orientation.act(p * h) }
    let shell = input.settings.leg == .heavy ? saffron : ivory
    piece("Hip", w.root, P(0.49, 0.205, 0.30) * h, graphite, orientation)
    piece("Spine", local([0, 0.159, 0]), P(0.29, 0.21, 0.245) * h, steel, orientation)
    piece("Chest", local([0, 0.395, 0]), P(0.56, 0.39, 0.335) * h, ivory, orientation)
    piece("Breastplate", local([0, 0.433, 0.162]), P(0.42, 0.195, 0.043) * h, marine, orientation)
    for k in 0..<3 {
      piece(
        "Status\(k)", local([-0.132 + Float(k) * 0.046, 0.43, 0.187]), P(0.024, 0.08, 0.013) * h,
        k == 2 ? saffron : white, orientation)
    }
    piece("Neck", local([0, 0.62, 0]), P(0.21, 0.15, 0.21) * h, graphite, orientation)
    piece("Head", local([0, 0.82, 0]), P(0.5, 0.345, 0.39) * h, ivory, orientation)
    piece("Visor", local([0, 0.83, 0.184]), P(0.445, 0.212, 0.076) * h, graphite, orientation)
    let gait: Float = [.walking, .recovered].contains(w.response) ? cos(w.phase * 2 * Float.pi) : 0
    for i in 0..<2 {
      let s: Float = i == 0 ? 1 : -1
      let suffix = i == 0 ? ".L" : ".R"
      let axis = orientation * ry(s * .pi / 2)
      piece(
        "Eye" + suffix, local([s * 0.093, 0.838, 0.227]), P(0.05, 0.096, 0.014) * h,
        [0.23, 0.96, 1], orientation)
      piece(
        "Ear" + suffix, local([s * 0.252, 0.819, 0]), P(0.163, 0.163, 0.05) * h, saffron, axis,
        MachineMeshes.disc)
      let shoulder = local([s * 0.35, 0.485, 0])
      let elbow = local([s * 0.39, 0.211, s * gait * 0.128])
      let palm = local([s * 0.385, 0.01 + abs(gait) * 0.06, 0.133 + s * gait * 0.209])
      piece(
        "Shoulder" + suffix, shoulder, P(0.245, 0.245, 0.175) * h, marine, axis, MachineMeshes.disc)
      shaft("Upper arm" + suffix, shoulder, elbow, 0.13 * h, 0.14 * h, ivory)
      shaft("Forearm" + suffix, elbow, palm, 0.152 * h, 0.158 * h, shell)
      piece("Elbow" + suffix, elbow, P(0.158, 0.158, 0.169) * h, graphite, axis, MachineMeshes.disc)
      piece("Hand" + suffix, palm, P(0.139, 0.146, 0.172) * h, graphite, orientation)
      let hip = w.hip(i)
      let knee = i == 0 ? w.leftKnee : w.rightKnee
      let foot = w.foot(i)
      let ankle = w.ankle(i)
      let footQ = ry(foot.yaw)
      shaft("Thigh" + suffix, hip, knee, 2 * d.radius, 2.13 * d.radius, shell)
      shaft("Shin" + suffix, knee, ankle, 1.78 * d.radius, 1.93 * d.radius, marine)
      piece(
        "Bearing" + suffix, knee, P(0.208, 0.208, 0.208) * h, graphite, axis, MachineMeshes.disc)
      piece(
        "Knee" + suffix, knee + axis.act([0, 0, 0.106 * h]), P(0.115, 0.115, 0.02) * h, saffron,
        axis, MachineMeshes.disc, 0.56)
      let sole = d.sole
      piece("Foot" + suffix, foot.center, P(2, 0.9, 3.18) * sole, graphite, footQ)
      piece(
        "Toe" + suffix, foot.center + footQ.act(P(0, 0.52, 0.4) * sole), P(1.83, 0.62, 2.25) * sole,
        shell, footQ)
      if debug {
        piece(
          "Contact" + suffix, foot.center - P(0, sole * 0.43, 0), P(2.2, 0.11, 3.3) * sole,
          foot.contact ? marine : saffron, footQ)
      }
    }
    if debug {
      let mark = w.path + w.side * w.capture
      piece(
        "Capture", [mark.x, 0.018, mark.z], P(0.12, 0.12, 0.025), saffron, rx(.pi / 2),
        MachineMeshes.disc)
      shaft("Support", w.path, w.path + w.side * w.support, 0.025, 0.025, marine)
    }
  }
  private mutating func drawCar(_ input: MachineInput, _ c: VehicleFrame, _ debug: Bool) {
    let attitude = ry(-c.heading) * rz(c.pitch) * rx(-c.roll)
    func local(_ offset: P) -> P { c.center + attitude.act(offset) }
    let enamel = P(0.94, 0.30, 0.086)
    let glass = P(0.095, 0.226, 0.293)
    piece("Chassis", local([0, -0.115, 0]), [1.96, 0.21, 0.84], graphite, attitude)
    piece("Body", c.center, [2.04, 0.315, 0.945], enamel, attitude)
    piece("Hood", local([0.649, 0.159, 0]), [0.677, 0.092, 0.882], enamel, attitude)
    piece(
      "Cabin", local([-0.228, 0.337, 0]), [1.245, 0.438, 0.854], glass, attitude,
      MachineMeshes.block, 0.56)
    piece("Roof", local([-0.228, 0.558, 0]), [1.28, 0.086, 0.91], ivory, attitude)
    piece("Grille", local([1.012, 0.015, 0]), [0.047, 0.152, 0.55], graphite, attitude)
    for j in 0..<3 {
      piece(
        "Slat\(j)", local([1.039, Float(j) * 0.04 - 0.025, 0]), [0.012, 0.011, 0.49], steel,
        attitude)
    }
    for side: Float in [-1, 1] {
      piece(
        "Bumper\(side)", local([side * 1.012, -0.134, 0]), [0.115, 0.107, 0.984], steel, attitude)
      piece(
        "Lamp\(side)", local([1.018, 0.046, side * 0.358]), [0.15, 0.15, 0.055], white,
        attitude * ry(.pi / 2), MachineMeshes.disc)
      piece(
        "Tail\(side)", local([-1.02, 0.045, side * 0.36]), [0.047, 0.148, 0.115],
        c.brake > 0 ? [1, 0.17, 0.04] : [0.43, 0.05, 0.02], attitude)
      piece(
        "Pillar\(side)", local([-0.264, 0.342, side * 0.43]), [0.063, 0.39, 0.037], enamel, attitude
      )
      piece(
        "Sill\(side)", local([-0.23, 0.165, side * 0.442]), [1.27, 0.049, 0.048], ivory, attitude)
      piece(
        "Mirror\(side)", local([0.30, 0.282, side * 0.504]), [0.092, 0.086, 0.14], graphite,
        attitude)
    }
    for i in 0..<4 {
      let side: Float = i % 2 == 0 ? -1 : 1
      let hub = c.hub(i)
      let q = ry(-c.heading - c.steering[i]) * rz(-c.spin[i])
      piece("Tire\(i)", hub, [0.55, 0.55, 0.201], [0.08, 0.093, 0.098], q, MachineMeshes.wheel)
      piece("Rim\(i)", hub, [0.309, 0.309, 0.206], ivory, q, MachineMeshes.disc, 0.48)
      let cap = hub + q.act([0, 0, side * 0.111])
      piece("Axle\(i)", cap, [0.121, 0.121, 0.032], graphite, q, MachineMeshes.disc)
      for j in 0..<5 {
        let spoke = q * rz(Float(j) * 2 * .pi / 5)
        piece(
          "Bolt\(i).\(j)", cap + spoke.act([0.099, 0, 0]), [0.041, 0.041, 0.016], steel, spoke,
          MachineMeshes.disc, 0.69)
      }
      if debug {
        shaft("Load\(i)", hub, hub + P(0, c.normal[i] / 1700, 0), 0.027, 0.027, saffron)
      }
    }
    piece(
      "Ramp", [0, -0.0005, 0], [1, max(0.001, input.settings.bump), 1], marine, rz(0),
      MachineMeshes.road)
  }
  private mutating func drawLinkage(_ input: MachineInput, _ g: TransmissionFrame, _ debug: Bool) {
    let s = input.settings
    let r1 = Float(s.driver) * 0.025
    let r2 = Float(s.follower) * 0.025
    let y = max(r1, r2) + 0.179
    let span = max(2 * r1 + 2 * r2, s.rod + s.crank + 2 * r1 + r2 + 0.236)
    let hub = P(2 * r1 + r2 - span / 2, y, 0)
    let motor = hub - P(r1 + r2, 0, 0)
    piece("Base", [0, 0.06, 0], [span + 0.27, 0.12, 0.82], graphite)
    piece("Frame", [0, y, -0.192], [span + 0.16, y * 2 - 0.15, 0.10], marine)
    for i in 0..<2 {
      let n = i == 0 ? s.driver : s.follower
      let radius = i == 0 ? r1 : r2
      let center = i == 0 ? motor : hub
      let q = rz(i == 0 ? g.inputAngle : g.outputAngle + (n % 2 == 0 ? Float.pi / Float(n) : 0))
      let color = i == 0 ? copper : saffron
      piece(
        "Gear\(i)", center, [2 * radius, 2 * radius, 0.154], color, q, MachineMeshes.gears[n - 10],
        0.66)
      piece(
        "Boss\(i)", center, [0.77 * radius, 0.77 * radius, 0.17], graphite, q, MachineMeshes.disc)
      piece(
        "Axle\(i)", center, [0.34 * radius, 0.34 * radius, 0.21], steel, q, MachineMeshes.disc, 0.78
      )
      for j in 0..<6 {
        let angle = q * rz(Float(j) * 2 * .pi / 6)
        let p = center + angle.act([0.615 * radius, 0, 0.076])
        piece(
          "Bolt\(i).\(j)", p, [radius * 0.139, radius * 0.139, 0.027], graphite, angle,
          MachineMeshes.disc)
      }
    }
    let pin = hub + P(g.pin.x, g.pin.y, 0.20)
    let slide = hub + P(g.slider, 0, 0.20)
    piece(
      "Crank", (pin + hub + P(0, 0, 0.06)) * 0.5, [s.crank + 0.095, 0.124, 0.05], steel,
      rz(g.outputAngle))
    for sign: Float in [-1, 1] {
      piece(
        "Guide\(sign)", hub + P(s.rod, sign * 0.181, 0.161), [2 * s.crank + 0.402, 0.043, 0.144],
        steel, rz(0), MachineMeshes.block, 0.67)
    }
    piece("Piston", slide, [0.313, 0.308, 0.139], copper)
    piece(
      "Connecting rod", (slide + pin) / 2 + P(0, 0, 0.127), [s.rod, 0.094, 0.062], ivory,
      rz(g.rodAngle))
    for i in 0..<2 {
      let p = i == 0 ? pin : slide
      piece(
        "Pin\(i)", p + P(0, 0, 0.058), [0.123, 0.123, 0.24], graphite, rz(0), MachineMeshes.disc)
      piece(
        "Cap\(i)", p + P(0, 0, 0.185), [0.072, 0.072, 0.02], saffron, rz(0), MachineMeshes.disc,
        0.63)
    }
    if debug {
      piece("Stroke", hub + P(s.rod, 0.27, 0.3), [2 * s.crank, 0.022, 0.022], saffron)
    }
  }
}
