import Foundation
import simd

/// All controls use SI units. The cable mass translates along a vertical
/// carriage, restrained by two compliant half-spans and a torsion spring.
public struct FlexControls: Codable, Equatable, Sendable {
  public var seed: Int = 17
  public var growth: Float = 1, age: Float = 0, wind: Float = 3.8, stiffness: Float = 1
  public var mass: Float = 2, twist: Float = 1.15, release: Float = 3
  public init() {}
  public func validate() throws {
    guard (0...65535).contains(seed), (0...2).contains(growth), (0...1).contains(age),
      abs(wind) <= 12, (0.25...3).contains(stiffness), (0.1...6).contains(mass), abs(twist) <= 3,
      (0...6).contains(release)
    else { throw ComputeError.invalidBatch }
  }
}
public struct FlexFrame: Sendable {
  public var displacement: Float = 0, speed: Float = 0, rotation: Float = 0, angularSpeed: Float = 0
  public var reaction = SIMD3<Float>.zero, acceleration: Float = 0, tension: Float = 0
  /// Reaction moment at the constrained root, opposite the restoring load on the stem.
  public var rootMoment: Float = 0
  public var bend: Float = 0, bendRate: Float = 0, age: Float = 0, wind: Float = 0
  public init() {}
  mutating func step(_ c: FlexControls, _ tick: Int) {
    let t = Float(tick) / 120
    wind =
      c.wind * (0.64 + 0.34 * sin(3.6 * t) + 0.26 * sin(6.1 * t)) * min(1, t * 3)
      * min(1, max(0, (5.1 - t) * 1.7))
    age = min(1, c.age + c.growth * t / 4.8)
    let dt: Float = 1 / 480
    let inv = 1 / c.mass
    let alpha = 1 / (1650 * c.stiffness * dt * dt)
    for _ in 0..<4 {
      let old = displacement
      let v = speed
      let damping = 3.8 * speed
      // A downward test load is removed at release, leaving the rigid
      // carriage and its gravity coupled to the cable.
      let force = c.mass * (9.81 + (t < c.release ? 10 : 0) - damping)
      displacement += speed * dt + force * inv * dt * dt
      var lambda: Float = 0
      for _ in 0..<4 {
        let span = hypot(1.12, displacement)
        let gradient = displacement / span
        let dl = (1.135 - span - alpha * lambda) / (2 * inv * gradient * gradient + alpha)
        let next = min(0, lambda + dl)
        displacement += 2 * inv * gradient * (next - lambda)
        lambda = next
      }
      tension = -lambda / (dt * dt)
      let span = hypot(1.12, displacement)
      reaction = SIMD3(1.12, -displacement, 0) * (tension / span)
      speed = (displacement - old) / dt
      acceleration = (speed - v) / dt
      let torque = t < c.release ? c.twist : 0
      angularSpeed += (torque - 1.5 * c.stiffness * rotation - 0.32 * angularSpeed) * dt / 0.045
      rotation += angularSpeed * dt
      rootMoment = 22 * c.stiffness * bend + 5.8 * bendRate
      bendRate += (wind * 0.62 - rootMoment) * dt
      bend += bendRate * dt
    }
  }
}
public final class FlexTrack {
  public let controls: FlexControls
  private var frames = [FlexFrame]()
  private var prepared: [SIMD4<Float>] = []
  public var isPrepared: Bool { !prepared.isEmpty }
  public init(_ c: FlexControls) throws {
    try c.validate()
    controls = c
    var initial = FlexFrame()
    initial.age = c.age
    initial.displacement = sqrt(1.135 * 1.135 - 1.12 * 1.12)
    frames.append(initial)
  }
  public func sample(_ tick: Int) -> FlexFrame {
    let t = max(0, min(720, tick))
    while frames.count <= t {
      var f = frames.last!
      f.step(controls, frames.count)
      frames.append(f)
    }
    return frames[t]
  }
  /// Parallel branch compliance and torsion. Rest frames depend on age
  /// alone. Time-varying wind never enters the branch generator.
  public func branch(_ index: Int, _ tick: Int) -> SIMD4<Float> {
    let t = max(0, min(720, tick))
    let i = max(0, min(15, index))
    if isPrepared { return prepared[t * 28 + i] }
    let f = sample(t)
    let phase = Float(i) * 2.4
    let flex = 0.7 + 0.3 * sin(phase)
    let lag = f.bend - 0.054 * f.bendRate
    return [lag * flex, f.bend * 0.48 * cos(phase), f.wind * 0.031 * flex, f.bendRate * 0.032]
  }
  /// Relative position from the left pin and cumulative twist. Mirror
  /// the x component to obtain the other half of the cable.
  public func cable(_ section: Int, _ tick: Int) -> SIMD4<Float> {
    let t = max(0, min(720, tick))
    let k = max(1, min(12, section))
    if isPrepared { return prepared[t * 28 + 15 + k] }
    let f = sample(t)
    let u = Float(k) / 12
    let bow = sin(u * Float.pi)
    return [1.12 * u, -f.displacement * u - 0.013 * bow, 0.12 * f.bend * bow, f.rotation * u]
  }
  public func prepareMetal() throws {
    if isPrepared { return }
    _ = sample(720)
    var a = [SIMD4<Float>]()
    a.reserveCapacity(721 * 28)
    for f in frames {
      for i in 0..<16 { a.append([f.bend, f.bendRate, f.wind, Float(i) * 2.4]) }
      for k in 1...12 { a.append([f.displacement, f.bend, f.rotation, Float(k) / 12]) }
    }
    prepared = try BatchCompute.shared.run(
      source: Self.source, vectors: [a], scalars: Array(repeating: 0, count: a.count),
      controls: [Float(a.count), 0, 0, 0], count: a.count
    ).values
  }
  private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void evaluate(device const float4 *input [[buffer(0)]], device const float *unused [[buffer(1)]],
      constant float4 &c [[buffer(2)]],device float4 *out [[buffer(3)]],uint i [[thread_position_in_grid]]){
      if(i>=uint(c.x))return;
      float4 f=input[i];
      if(i%28>=16){
        float bow=sin(M_PI_F*f.w);
        out[i]=float4(1.12f*f.w,-f.x*f.w-0.013f*bow,0.12f*f.y*bow,f.z*f.w);
        return;
      }
      float flex=0.7f+0.3f*sin(f.w);
      out[i]=float4((f.x-0.054f*f.y)*flex,f.x*0.48f*cos(f.w),f.z*0.031f*flex,f.y*0.032f);
    }
    """
}
