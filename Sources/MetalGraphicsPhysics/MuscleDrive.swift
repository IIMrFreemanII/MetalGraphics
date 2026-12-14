import Foundation
import simd

/// A pair of antagonistic tendons wrapping opposite sides of a circular
/// guide. Straight runs end at the tangencies. The signed derivative of
/// total route length with respect to flexion is the moment arm, ±radius.
public struct TendonPair: Equatable, Sendable {
  public let origin, insertion, radius, rest, inertia, gravity, maximum, passive, limit: Float
  public init(
    upper: Float, lower: Float, handLoad: Float, radius: Float, force: Float, passive: Float,
    limit: Float = 2.3561945
  ) throws {
    guard (0.08...1.5).contains(upper), (0.08...1.5).contains(lower), (0...12).contains(handLoad),
      (0.005...0.08).contains(radius), radius < min(upper, lower) * 0.4, (0...4000).contains(force),
      (0...1).contains(passive), (0.1...3).contains(limit)
    else { throw ComputeError.invalidBatch }
    origin = upper * 0.81
    insertion = lower * 0.43
    self.radius = radius
    rest =
      sqrt(origin * origin - radius * radius) + sqrt(insertion * insertion - radius * radius)
      + radius * 1.4
    let mass = lower * 2.8
    inertia = (mass / 3 + handLoad) * lower * lower + 0.012
    gravity = (mass / 2 + handLoad) * 9.81 * lower
    maximum = force
    self.passive = passive
    self.limit = limit
  }
  public func forces(_ s: MuscleSample) -> SIMD2<Float> {
    let stretch = SIMD2<Float>(-1, 1) * radius * (s.angle - 1.05) / rest
    let rate = SIMD2<Float>(-1, 1) * radius * s.speed / rest
    let elastic = simd_max(.zero, stretch - 0.025)
    let active = s.activation * simd_max(SIMD2(repeating: 0.12), 1 - 9 * stretch * stretch)
    let velocity = simd_clamp(1 + 0.65 * rate, SIMD2(repeating: 0.08), SIMD2(repeating: 1.55))
    return maximum * (active * velocity + passive * elastic * elastic * 12)
  }
  public func torque(_ s: MuscleSample) -> Float {
    let tension = forces(s)
    return radius * (tension.x - tension.y)
  }
  public func lengths(_ s: MuscleSample) -> SIMD2<Float> {
    rest + SIMD2<Float>(-1, 1) * radius * (s.angle - 1.05)
  }
  public func bulge(_ s: MuscleSample) -> Float {
    let ratios = lengths(s) / rest
    let shortening = simd_max(SIMD2<Float>(repeating: 0.48), ratios * (1 - s.activation * 0.24))
    return max(0, 1 / sqrt(shortening.min()) - 1)
  }
  /// Integrate only tendon torque, gravity, joint viscosity and external impulse.
  public func step(_ previous: MuscleSample, excitation: SIMD2<Float>, impulse: Float = 0)
    -> MuscleSample
  {
    var s = previous
    s.speed += impulse / inertia
    s.activation += (simd_clamp(excitation, .zero, .one) - s.activation) * 0.18
    let damping: Float = 0.14 + inertia * 3.5
    s.speed += (torque(s) - gravity * sin(s.angle) - damping * s.speed) / (120 * inertia)
    s.speed = max(-16, min(16, s.speed))
    s.angle += s.speed / 120
    if s.angle < 0 || s.angle > limit {
      s.speed = 0
      s.angle = max(0, min(limit, s.angle))
    }
    return s
  }
  /// Feed-forward recruitment with angle and velocity feedback. This
  /// produces excitation only. It never writes a drive torque to the hinge.
  public func recruit(_ s: MuscleSample, goal: Float, velocity: Float, reserve: Float = 0.12)
    -> SIMD2<Float>
  {
    let moment =
      gravity * sin(s.angle) + inertia * (200 * (goal - s.angle) + 19 * (velocity - s.speed))
    let u = moment / max(0.001, maximum * radius)
    return SIMD2(max(0, u), max(0, -u)) + reserve
  }
}
public struct MuscleSample: Equatable, Sendable {
  public var angle: Float, speed: Float = 0
  public var activation = SIMD2<Float>.zero
  public init(angle: Float) { self.angle = angle }
}

/// One 120 Hz shot. The CPU reference can be sampled in any order.
public struct ElbowTrack: Sendable {
  public let pair: TendonPair
  let start: Float, excitation: SIMD2<Float>, impulse: Float, tick: Int
  private var samples: [MuscleSample]
  public private(set) var prepared = false
  public init(
    _ pair: TendonPair, start: Float, excitation: SIMD2<Float>, impulse: Float = 0, tick: Int = 120
  ) throws {
    guard (0...pair.limit).contains(start), (0...1).contains(excitation.x),
      (0...1).contains(excitation.y), abs(impulse) <= 2, (0...720).contains(tick)
    else { throw ComputeError.invalidBatch }
    self.pair = pair
    self.start = start
    self.excitation = excitation
    self.impulse = impulse
    self.tick = tick
    samples = [MuscleSample(angle: start)]
  }
  public mutating func sample(_ index: Int) -> MuscleSample {
    let i = min(720, max(0, index))
    while samples.count <= i {
      let t = samples.count
      samples.append(
        pair.step(samples[t - 1], excitation: excitation, impulse: t == max(1, tick) ? impulse : 0))
    }
    return samples[i]
  }
  public mutating func prepareMetal() throws {
    if prepared { return }
    let n = 721
    let a: SIMD4<Float> = [pair.radius, pair.rest, pair.inertia, pair.gravity]
    let b: SIMD4<Float> = [pair.maximum, pair.passive, pair.limit, start]
    let values = try BatchCompute.shared.run(
      source: Self.source, vectors: [Array(repeating: a, count: n), Array(repeating: b, count: n)],
      scalars: Array(repeating: 0, count: n),
      controls: [excitation.x, excitation.y, impulse, Float(max(1, tick))], count: n
    ).values
    guard values.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite })
    else { throw ComputeError.invalidBatch }
    samples = values.map {
      var s = MuscleSample(angle: $0.x)
      s.speed = $0.y
      s.activation = [$0.z, $0.w]
      return s
    }
    prepared = true
  }
  private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void evaluate(device const float4 *A [[buffer(0)]],device const float4 *B [[buffer(1)]],
    device const float *unused [[buffer(2)]],constant float4 &c [[buffer(3)]],device float4 *out [[buffer(4)]],
    uint i [[thread_position_in_grid]]) {
      if(i!=0)return;
      float4 a=A[0],b=B[0];
      float angle=b.w, speed=0;
      float2 activation=0;
      out[0]=float4(angle,0,0,0);
      for(uint t=1;t<=720;t++){
        if(t==uint(c.w)) speed+=c.z/a.z;
        activation+=(c.xy-activation)*0.18f;
        float2 span=float2(-1,1)*a.x*(angle-1.05f)/a.y;
        float2 rate=float2(-1,1)*a.x*speed/a.y;
        float2 e=max(0.f,span-0.025f);
        float2 tension=b.x*(activation*max(0.12f,1-9*span*span)*clamp(1+0.65f*rate,0.08f,1.55f)+b.y*e*e*12);
        float torque=a.x*(tension.x-tension.y);
        speed+=(torque-a.w*sin(angle)-(0.14f+a.z*3.5f)*speed)/(120*a.z);
        speed=clamp(speed,-16.f,16.f);
        angle+=speed/120;
        if(angle<0 || angle>b.z) {speed=0;angle=clamp(angle,0.f,b.z);}
        out[t]=float4(angle,speed,activation);
      }
    }
    """
}
