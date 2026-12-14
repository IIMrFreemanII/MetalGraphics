import Foundation
import MetalGraphicsPhysics
import simd

extension Quadruped {
  static func level(_ x: Float, _ z: Float) -> Float {
    0.65 * sin(x * 4.3 + z * 2.1) + 0.35 * sin(x * 6.8 - z * 3.4)
  }
  static let groundMesh: SceneMesh? = {
    var p = [V]()
    var tri = [UInt32]()
    for i in 0...160 {
      for j in 0...96 {
        let x = Float(i - 80) / 16
        let z = Float(j - 48) / 16
        p.append([x, level(x, z), z])
        if i > 0 && j > 0 {
          let k = UInt32(p.count - 1)
          tri += [k - 98, k - 97, k, k - 98, k, k - 1]
        }
      }
    }
    return try? SceneMesh(positions: p, indices: tri)
  }()
  /// One lane for each of the 2,884 possible stance/swing samples.
  /// Phase ownership is decided on the CPU, including exact footfalls.
  func prepare(_ c: BodyDynamics) throws -> [BodySample] {
    let n = 721 * 4
    var rows = [SIMD4<Float>]()
    rows.reserveCapacity(n)
    for tick in 0...720 {
      for i in 0..<4 {
        let base = hip(i)
        let phase = cycle(c, Float(tick) / 120, i)
        rows.append([base.x, base.z, floor(phase), phase - floor(phase)])
      }
    }
    let prepared = try BatchCompute.shared.run(
      source: Self.anchors, vectors: [rows], scalars: Array(repeating: legs, count: n),
      controls: [c.pace, c.phase, c.trot, c.terrain ? c.ground : 0], count: n
    ).values
    guard prepared.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
      throw ComputeError.invalidBatch
    }
    return (0...720).map { evaluate(c, $0, prepared) }
  }
  private static let anchors = """
    #include <metal_stdlib>
    using namespace metal;
    float ease(float v){float u=clamp(v,0.f,1.f);return u*u*(3-2*u);}
    kernel void evaluate(device const float4 *rows [[buffer(0)]],device const float *legs [[buffer(1)]],
        constant float4 &c [[buffer(2)]],device float4 *out [[buffer(3)]],uint id [[thread_position_in_grid]]) {
      if(id>=2884)return;
      float4 r=rows[id];
      uint i=id%4;
      float off=i==0?0.f:i==1?0.5f:i==2?0.75f:0.25f;
      float2 low=-4,high=10;
      float2 goal=float2(r.z,r.z+1)+0.27f;
      for(int k=0;k<20;k++){
        float2 t=(low+high)*0.5f;
        float2 u=clamp((t-c.z+0.7f)/1.4f,0.f,1.f);
        float2 f=t*c.x+c.y+off;
        if(i>=2)f-=0.25f*(u*u*(3-2*u));
        low=select(low,t,f<goal);
        high=select(t,high,f<goal);
      }
      float2 p=0.49f*c.x*legs[id]*((low+high)*0.5f-3)+r.x;
      float t=max(0.f,(r.w-0.56f)/0.44f);
      float x=mix(p.x,p.y,ease(t));
      float ground=c.w*(0.65f*sin(x*4.3f+r.y*2.1f)+0.35f*sin(x*6.8f-r.y*3.4f));
      out[id]=float4(x,ground+0.116f*legs[id]*sin(M_PI_F*t),r.y,t);
    }
    """
  private func cycle(_ c: BodyDynamics, _ t: Float, _ i: Int) -> Float {
    let offset: Float = i == 0 ? 0 : i == 1 ? 0.5 : i == 2 ? 0.75 : 0.25
    return t * c.pace + c.phase + offset
      - (i >= 2 ? 0.25 * smoothStep((t - c.trot + 0.7) / 1.4) : 0)
  }
  func evaluate(_ c: BodyDynamics, _ tick: Int, _ prepared: [SIMD4<Float>]? = nil) -> BodySample {
    let time = Float(tick) / 120
    var frame = BodySample()
    func mixAt(_ t: Float) -> Float { smoothStep((t - c.trot + 0.7) / 1.4) }
    let speed = 0.49 * c.pace * legs
    func x(_ t: Float) -> Float { speed * (t - 3) }
    let travel = x(time)
    let mix = mixAt(time)
    frame.blend = mix
    frame.response = mix <= 0 ? "walk" : mix >= 1 ? "trot" : "transition"
    let phase = 2 * Float.pi * (time * c.pace + c.phase)
    let height = c.terrain ? c.ground : 0
    func ground(_ x: Float, _ z: Float) -> Float { height * Self.level(x, z) }
    // Each stance anchor is evaluated at a fixed phase crossing. Never
    // interpolate two planted transforms during a gait change.
    for i in 0..<4 {
      if let prepared {
        let v = prepared[tick * 4 + i]
        frame.feet.append([v.x, v.y, v.z])
        frame.clearance.append(v.y - ground(v.x, v.z))
        frame.contacts.append(v.w == 0)
        continue
      }
      let f = cycle(c, time, i)
      let index = floor(f)
      let u = f - index
      let base = hip(i)
      func anchor(_ n: Float) -> V {
        var a: Float = -4
        var b: Float = 10
        for _ in 0..<20 {
          let mid = (a + b) * 0.5
          if cycle(c, mid, i) < n + 0.27 { a = mid } else { b = mid }
        }
        let pos = x((a + b) * 0.5) + base.x
        return [pos, ground(pos, base.z), base.z]
      }
      let start = anchor(index)
      let t = max(0, (u - 0.56) / 0.44)
      var foot = start
      if t > 0 {
        foot += (anchor(index + 1) - start) * smoothStep(t)
        foot.y = ground(foot.x, foot.z) + 0.116 * legs * sin(Float.pi * t)
      }
      frame.feet.append(foot)
      frame.clearance.append(foot.y - ground(foot.x, foot.z))
      frame.contacts.append(t == 0)
    }
    let rear = ground(travel - 0.36 * spine, 0)
    let front = ground(travel + 0.36 * spine, 0)
    let pitch = atan2(front - rear, 0.72 * spine)
    let tilt = simd_quatf(angle: pitch, axis: [0, 0, 1])
    let rest = V(0, y, 0)
    var root = V(travel, y - 0.082 * legs + 0.015 * cos(2 * phase) + (rear + front) * 0.5, 0)
    let length = 0.315 * legs
    let ankle = V(0, 0.115, 0)
    for i in 0..<4 {
      let v = root + tilt.act(hip(i) - rest) - frame.feet[i] - ankle
      root.y -= max(0, v.y - sqrt(max(0, 3.98 * length * length - v.x * v.x)))
    }
    frame.root = root
    let bob = simd_quatf(angle: 0.048 * sin(phase), axis: [0, 1, 0])
    func trunk(_ p: V) -> V { root + tilt.act(p - rest) }
    frame.socket("back", root + tilt.act([0, 0.21, 0]), tilt)
    frame.palette = [
      skinPose(rest, root, tilt), skinPose(rest, root, tilt * bob), skinPose(rest, root, tilt),
    ]
    let turn = c.head * sin(time * 2.7)
    frame.headAngle = turn
    let neck = tilt * simd_quatf(angle: turn * 0.36, axis: [0, 1, 0])
    let gaze =
      tilt * simd_quatf(angle: turn, axis: [0, 1, 0])
      * simd_quatf(angle: 0.075 * cos(phase), axis: [0, 0, 1])
    frame.palette.append(skinPose(head, trunk(head), neck))
    frame.palette.append(skinPose(head, trunk(head), gaze))
    frame.socket("head", trunk(head), gaze)
    var tailPoint = trunk(tailBase(0))
    var tailQ = tilt
    for i in 0..<4 {
      let wag = c.wag * sin(5.6 * time - Float(i) * 0.53)
      if i == 0 { frame.tailAngle = wag }
      tailQ =
        tilt * simd_quatf(angle: wag, axis: [0, 1, 0])
        * simd_quatf(angle: 0.12 * wag, axis: [0, 0, 1])
      frame.palette.append(skinPose(tailBase(i), tailPoint, tailQ))
      tailPoint += tailQ.act(tailBase(i + 1) - tailBase(i))
    }
    frame.socket("tail", tailPoint, tailQ)
    for i in 0..<4 {
      let a = trunk(hip(i))
      let b = frame.feet[i] + ankle
      let axis = normalize(b - a)
      let perpendicular = V(-axis.y, axis.x, 0) * (i < 2 ? -1 : 1)
      let depth = sqrt(max(0, length * length - distance_squared(a, b) / 4))
      let knee = (a + b) * 0.5 + perpendicular * depth
      frame.joints.append(knee)
      let upper = simd_quatf(from: V(0, -1, 0), to: normalize(knee - a))
      let lower = simd_quatf(from: V(0, -1, 0), to: normalize(b - knee))
      let slope = atan2(ground(b.x + 0.09, b.z) - ground(b.x - 0.09, b.z), 0.18)
      let paw = simd_quatf(angle: slope, axis: [0, 0, 1])
      frame.palette.append(skinPose(hip(i), a, upper, depth * 0.055))
      frame.palette.append(skinPose(hip(i) - V(0, length, 0), knee, lower))
      frame.palette.append(skinPose(hip(i) - V(0, 2 * length, 0), b, paw))
    }
    return frame
  }
}
