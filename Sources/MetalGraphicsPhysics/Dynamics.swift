import Foundation
import simd

/// One independent, driven, loaded revolute joint per lane.
/// State columns are angle, angular velocity, min angle and max angle (radians).
public enum HingeSolver {
  public static let dt: Float = 1 / 120
  public static func step(_ state: SIMD4<Float>, target: Float, load: Float) -> SIMD4<Float> {
    let torque = min(80, max(-80, (target - state.x) * 360 - 34 * state.y))
    let speed = state.y + (torque - load * cos(state.x)) * dt
    let angle = state.x + speed * dt
    return [
      min(state.w, max(state.z, angle)), angle < state.z || angle > state.w ? 0 : speed, state.z,
      state.w,
    ]
  }
  public static func solve(
    _ states: [SIMD4<Float>], targets: [Float], load: Float, ticks: Int, metal: Bool
  ) throws -> [SIMD4<Float>] {
    guard targets.count == states.count, (0...7200).contains(ticks), load.isFinite,
      abs(load) <= 1000,
      targets.allSatisfy(\.isFinite),
      states.allSatisfy({
        $0.z <= $0.w && $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite
      })
    else { throw ComputeError.invalidBatch }
    if states.isEmpty { return [] }
    if metal {
      return try BatchCompute.shared.run(
        source: source, vectors: [states], scalars: targets,
        controls: [load, Float(ticks), dt, Float(states.count)], count: states.count
      ).values
    }
    var output = states
    for _ in 0..<ticks {
      for i in output.indices { output[i] = step(output[i], target: targets[i], load: load) }
    }
    return output
  }
  /// Tick-major storage. Each lane advances one independent joint across the shot.
  /// The caller reads all ticks once, then handles coupled contacts in temporal order.
  public static func trajectories(initial: [SIMD4<Float>], loads: [Float], targets: [Float]) throws
    -> [SIMD4<Float>]
  {
    let lanes = initial.count
    guard lanes > 0, loads.count == lanes, targets.count >= lanes, targets.count <= 4_000_000,
      targets.count % lanes == 0, targets.count / lanes <= 7200, targets.allSatisfy(\.isFinite),
      loads.allSatisfy(\.isFinite),
      initial.allSatisfy({
        $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite && $0.z <= $0.w
      })
    else { throw ComputeError.invalidBatch }
    var state = [SIMD4<Float>](repeating: .zero, count: targets.count)
    state.replaceSubrange(0..<lanes, with: initial)
    var load = [Float](repeating: 0, count: targets.count)
    load.replaceSubrange(0..<lanes, with: loads)
    var goal = [SIMD4<Float>](repeating: .zero, count: targets.count)
    for i in targets.indices { goal[i].x = targets[i] }
    return try BatchCompute.shared.run(
      source: trajectorySource, vectors: [state, goal], scalars: load,
      controls: [0, Float(targets.count / lanes), dt, Float(lanes)], count: targets.count
    ).values
  }
  static let common = """
    #include <metal_stdlib>
    using namespace metal;
    inline float4 motor(float4 s,float goal,float load,float dt){
      float torque=clamp((goal-s.x)*360.0f-34.0f*s.y,-80.0f,80.0f);
      float v=s.y+(torque-load*cos(s.x))*dt;
      float a=s.x+v*dt;
      s.xy=float2(clamp(a,s.z,s.w),a<s.z||a>s.w?0.0f:v);
      return s;
    }
    """
  static let source =
    common + """
      kernel void evaluate(device const float4 *states [[buffer(0)]],device const float *angles [[buffer(1)]],
        constant float4 &u [[buffer(2)]],device float4 *out [[buffer(3)]],uint i [[thread_position_in_grid]]) {
        if(i>=uint(u.w)) return;
        float4 s=states[i];
        for(uint k=0;k<uint(u.y);k++) s=motor(s,angles[i],u.x,u.z);
        out[i]=s;
      }
      """
  static let trajectorySource =
    common + """
      kernel void evaluate(device const float4 *states [[buffer(0)]],device const float4 *angles [[buffer(1)]],
        device const float *loads [[buffer(2)]],constant float4 &u [[buffer(3)]],device float4 *out [[buffer(4)]],
        uint i [[thread_position_in_grid]]) {
        if(i>=uint(u.w)) return;
        float4 s=states[i];
        for(uint k=0;k<uint(u.y);k++){
          uint j=k*uint(u.w)+i;
          s=motor(s,angles[j].x,loads[i],u.z);
          out[j]=s;
        }
      }
      """
}

/// Analytic planar IK, bounded PD servos, parallel jaw normal constraint and friction impulse.
/// All distances in meters. The block has one kg mass and rests on a horizontal work surface.
public struct ArmState: Sendable, Equatable {
  public static let shoulder: SIMD2<Float> = [-1, 0.46]
  public static let length: Float = 1.25
  public static let pickup: SIMD2<Float> = [0.26, 0.2]
  public var upper: SIMD4<Float> = [1, 0, -0.8, 2.75]
  public var lower: SIMD4<Float> = [-1.8, 0, -2.95, 0]
  public var block = pickup
  public var velocity = SIMD2<Float>.zero
  public var gap: Float = 0.34
  public var contact = false
  public var error: Float = 0
  public init() {}
  public static func direction(_ angle: Float) -> SIMD2<Float> {
    [cos(angle) * length, sin(angle) * length]
  }
  public var elbow: SIMD2<Float> { Self.shoulder + Self.direction(upper.x) }
  public var wrist: SIMD2<Float> { elbow + Self.direction(upper.x + lower.x) }
  public static func angles(_ target: SIMD2<Float>) -> SIMD2<Float> {
    let d = target - shoulder
    let b = -acos(min(1, max(-1, dot(d, d) / (2 * length * length) - 1)))
    return [min(2.75, max(-0.8, atan2(d.y, d.x) - b / 2)), max(-2.95, b)]
  }
  public mutating func step(
    target: SIMD2<Float>, fk: SIMD2<Float>? = nil, closed: Bool, force: Float,
    driven: (SIMD4<Float>, SIMD4<Float>)? = nil
  ) {
    let dt = HingeSolver.dt
    let desired = fk ?? Self.angles(target)
    let before = wrist
    upper = driven?.0 ?? HingeSolver.step(upper, target: desired.x, load: 1.2)
    lower = driven?.1 ?? HingeSolver.step(lower, target: desired.y, load: 0.6)
    let after = wrist
    error = distance(after, target)
    let jawSpeed = (after - before) / dt
    gap = max(0.2, min(0.34, gap + (closed ? -1 : 1) * dt))
    velocity.y -= 9.81 * dt
    contact =
      force > 0 && gap <= 0.201 && abs(block.y - after.y) < 0.245 && abs(block.x - after.x) < 0.065
    if contact {
      let normal = force * dt
      let friction = 2 * 0.55 * normal
      velocity.x += min(normal, max(-normal, jawSpeed.x - velocity.x + (after.x - block.x) * 12))
      velocity.y += min(friction, max(-friction, jawSpeed.y - velocity.y))
    }
    block += velocity * dt
    if block.y < 0.2 {
      block.y = 0.2
      velocity.y = 0
      velocity.x *= 0.88
    }
  }
}

/// Reference contact fixture. One independent vertical stack of two unit-mass bodies per lane.
/// Columns are lower center, upper center, lower velocity and upper velocity. Floor at zero.
/// Sequential non-penetration projection uses a fixed pass order for reproducible replay.
public enum StackSolver {
  public static func settle(_ states: [SIMD4<Float>], halfHeights: [Float], ticks: Int, metal: Bool)
    throws -> [SIMD4<Float>]
  {
    guard (0...1200).contains(ticks), states.count == halfHeights.count, states.count <= 100_000,
      states.allSatisfy({
        max(abs($0.x), abs($0.y), abs($0.z), abs($0.w)) <= 1000 && $0.x.isFinite && $0.y.isFinite
          && $0.z.isFinite && $0.w.isFinite
      }),
      halfHeights.allSatisfy({ (0.01...10).contains($0) })
    else { throw ComputeError.invalidBatch }
    if states.isEmpty || ticks == 0 { return states }
    let dt = HingeSolver.dt
    if metal {
      return try BatchCompute.shared.run(
        source: source, vectors: [states], scalars: halfHeights,
        controls: [dt, Float(ticks), Float(states.count), 0], count: states.count
      ).values
    }
    var output = states
    for i in states.indices {
      var s = states[i]
      let h = halfHeights[i]
      for _ in 0..<ticks {
        let previous = SIMD2(s.x, s.y)
        s.x += (s.z - 9.81 * dt) * dt
        s.y += (s.w - 9.81 * dt) * dt
        for _ in 0..<8 {
          s.x = max(s.x, h)
          let penetration = max(0, 2 * h - (s.y - s.x)) * 0.5
          s.x -= penetration
          s.y += penetration
        }
        s.z = (s.x - previous.x) / dt
        s.w = (s.y - previous.y) / dt
      }
      output[i] = s
    }
    return output
  }
  private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void evaluate(device const float4 *states [[buffer(0)]],device const float *radius [[buffer(1)]],
        constant float4 &u [[buffer(2)]],device float4 *out [[buffer(3)]],uint i [[thread_position_in_grid]]) {
      if (i>=uint(u.z)) return;
      float4 s=states[i];
      float dt=u.x,h=radius[i];
      for(uint k=0;k<uint(u.y);k++) {
        float2 previous=s.xy;
        s.xy+=(s.zw-9.81f*dt)*dt;
        for(uint pass=0;pass<8;pass++){
          s.x=max(s.x,h);
          float correction=max(0.0f,2*h-(s.y-s.x))*0.5f;
          s.xy+=float2(-correction,correction);
        }
        s.zw=(s.xy-previous)/dt;
      }
      out[i]=s;
    }
    """
}
