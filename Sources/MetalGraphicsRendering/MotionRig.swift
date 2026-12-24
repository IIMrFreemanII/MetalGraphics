import Foundation
import MetalGraphicsPhysics
import simd

public enum RigKind: String, Codable, CaseIterable, Sendable {
  /// `vehicle` is what older versions had; it draws nothing, and an app turns it into
  /// something of its own.
  case arm, robot, humanoid, quadruped, human, vehicle, plant, mechanism, cable, crowd, workcell
}
public struct TargetSample: Codable, Equatable, Sendable {
  public let tick: Int
  public let value: SIMD2<Float>?
  public init(_ tick: Int, _ value: SIMD2<Float>?) {
    self.tick = tick
    self.value = value
  }
}
/// A switch affects only subsequent motor targets. Retain the earlier
/// controls so replay reaches exactly the same positions and velocities.
public struct ArmSwitch: Codable, Equatable, Sendable {
  public let tick: Int
  public let wrist: SIMD2<Float>
  public let angles: SIMD2<Float>?
  public init(at tick: Int, matching state: ArmState, fk: Bool) {
    self.tick = tick
    wrist = state.wrist
    angles = fk ? [state.upper.x, state.lower.x] : nil
  }
}
public struct MotionRig: Codable, Equatable, Sendable {
  public var version = 1
  public let kind: RigKind
  public var phase: Float = 0
  public var speed: Float = 1
  public var height: Float = 1
  public var grip: Float = 35
  public var impulse: Float = 0
  public var impulseTick = 0
  public var target: SIMD2<Float>?
  public var switches: [ArmSwitch]?
  public var fk: SIMD2<Float>?
  public var controllerSource: String?
  public var controllerSamples: [SIMD2<Float>]?
  public var take: [TargetSample] = []
  public var debug = false
  public var workcell: WorkcellSettings?
  public var crowd: CrowdSettings?
  public var flexible: FlexControls?
  public var flexInput: FlexControls? {
    guard kind == .plant || kind == .cable else { return nil }
    return flexible ?? FlexControls()
  }
  public var machine: MachineSettings?
  public var machineInput: MachineInput? {
    guard let kind = MachineKind(rawValue: kind.rawValue) else { return nil }
    return try? MachineInput(
      kind, settings: machine ?? MachineSettings(), speed: speed, phase: phase, height: height,
      impulse: impulse, impulseTick: impulseTick)
  }
  public init(_ kind: RigKind) { self.kind = kind }
  public func validate() throws {
    if let workcell {
      guard kind == .workcell else { throw ComputeError.invalidBatch }
      try workcell.validate()
    }
    if let crowd {
      guard kind == .crowd else { throw ComputeError.invalidBatch }
      try crowd.validate()
    }
    if let flexible {
      guard kind == .plant || kind == .cable else { throw ComputeError.invalidBatch }
      try flexible.validate()
    }
    if let machine {
      guard kind == .vehicle || MachineKind(rawValue: kind.rawValue) != nil else {
        throw ComputeError.invalidBatch
      }
      try machine.validate()
    }
    func valid(_ v: SIMD2<Float>?) -> Bool {
      guard let v else { return true }
      return abs(v.x) <= 10 && abs(v.y) <= 10
    }
    if let switches {
      guard switches.count <= 721,
        zip(switches, switches.dropFirst()).allSatisfy({ $0.tick < $1.tick }),
        switches.allSatisfy({ key in
          (0...720).contains(key.tick) && valid(key.wrist)
            && (key.angles.map { (-0.8...2.75).contains($0.x) && (-2.95...0).contains($0.y) }
              ?? true)
        })
      else { throw StudioError.invalid("Invalid IK/FK switches") }
    }
    guard (controllerSource?.utf8.count ?? 0) <= 65536,
      controllerSamples.map({ $0.count == 721 && $0.allSatisfy { valid($0) } }) ?? true,
      version == 1, (0...4).contains(speed), (0...1).contains(phase),
      (0.4...2).contains(height), (0...100).contains(grip),
      (-20...20).contains(impulse), (0...720).contains(impulseTick), valid(target), valid(fk),
      take.count <= 721, take.allSatisfy({ (0...720).contains($0.tick) && valid($0.value) }),
      zip(take, take.dropFirst()).allSatisfy({ $0.tick < $1.tick })
    else { throw StudioError.invalid("Invalid motion controls or unordered take") }
  }
  public func forwardAngles(at tick: Int) -> SIMD2<Float>? {
    let match = switches?.last(where: { $0.tick <= tick })
    if let event = take.last(where: { $0.tick <= tick }), event.tick >= (match?.tick ?? 0),
      event.value != nil || tick - event.tick < 24
    {
      return nil
    }
    if let match { return match.angles }
    return fk
  }
  public func path(_ tick: Int) -> SIMD2<Float> {
    let match = switches?.last(where: { $0.tick <= tick })
    let base = match?.wrist ?? defaultPath(tick)
    guard let event = take.last(where: { $0.tick <= tick }), event.tick >= (match?.tick ?? 0) else {
      return base
    }
    if let value = event.value { return value }
    guard tick - event.tick < 24, let p = take.last(where: { $0.tick < event.tick })?.value else {
      return base
    }
    let f = Float(tick - event.tick) / 24
    return p + (base - p) * (f * f * (3 - 2 * f))
  }
  private func defaultPath(_ tick: Int) -> SIMD2<Float> {
    if let target { return target }
    let t = (Float(tick) / 120 * speed + phase * 6).truncatingRemainder(dividingBy: 6)
    if let samples = controllerSamples, samples.count == 721 {
      let f = min(720, max(0, t * 120))
      let i = Int(f)
      return samples[i] + (samples[min(720, i + 1)] - samples[i]) * (f - Float(i))
    }
    func ramp(_ start: Float, _ end: Float) -> Float {
      let x = min(1, max(0, (t - start) / (end - start)))
      return x * x * (3 - 2 * x)
    }
    let x: Float = 0.26 - 0.93 * (ramp(2, 3.4) - ramp(5, 5.9))
    let y: Float = 0.2 + 0.96 * (1 - ramp(0, 0.7) + ramp(1.3, 2) - ramp(3.4, 4.1) + ramp(4.8, 5.4))
    return [x, y]
  }
  public func advance(
    _ state: inout ArmState, tick: Int, steer: SIMD2<Float>? = nil,
    driven: (SIMD4<Float>, SIMD4<Float>)? = nil
  ) {
    let t = (Float(tick) / 120 * speed + phase * 6).truncatingRemainder(dividingBy: 6)
    state.step(
      target: steer ?? path(tick), fk: steer == nil ? forwardAngles(at: tick) : nil,
      closed: t >= 0.9 && t < 4.55,
      force: grip, driven: driven)
  }
  public func response(_ tick: Int) -> String {
    if kind == .robot, let input = machineInput,
      case let .walker(w) = MachineTrack(input).sample(tick)
    {
      return w.response.rawValue
    }
    guard tick >= impulseTick, impulse != 0 else { return "walking" }
    let age = tick - impulseTick
    if age < 24 { return "balance" }
    if abs(impulse) > 7 && age > 65 { return "fall" }
    if age < 120 && abs(impulse) > 2 { return "recoveryStep" }
    return age < 120 ? "balance" : "walking"
  }
}
