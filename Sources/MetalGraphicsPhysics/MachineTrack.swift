import Foundation
import simd

public enum MachineFrame: Sendable {
  case walker(WalkerFrame)
  case car(VehicleFrame)
  case gears(TransmissionFrame)
}

/// One writer under the document clock. Repeated and reverse seeks reuse
/// completed fixed-step states. An edit replaces the track atomically.
public final class MachineTrack {
  public let input: MachineInput
  public private(set) var prepared = false
  private var walkers = [WalkerFrame]()
  private var cars = [VehicleFrame]()
  private var gears = [TransmissionFrame]()
  public init(_ input: MachineInput) {
    self.input = input
    switch input.kind {
    case .robot: walkers = [WalkerFrame(input)]
    case .vehicle: cars = [VehicleFrame()]
    case .mechanism: break
    }
  }
  public func sample(_ tick: Int) -> MachineFrame {
    let t = min(720, max(0, tick))
    switch input.kind {
    case .robot:
      while walkers.count <= t {
        var next = walkers.last!
        next.advance(input, tick: walkers.count)
        next.solveKnees()
        walkers.append(next)
      }
      return .walker(walkers[t])
    case .vehicle:
      while cars.count <= t {
        var next = cars.last!
        next.advance(input, tick: cars.count)
        cars.append(next)
      }
      return .car(cars[t])
    case .mechanism:
      return .gears(prepared ? gears[t] : TransmissionFrame(input, tick: t))
    }
  }

  /// During preparation, solve the closed form constraints over all ticks
  /// together. Contact feedback and integration remain sequential on CPU.
  public func prepareMetal() throws {
    guard !prepared else { return }
    let originalCount = walkers.count
    defer {
      // A failed dispatch must leave the last solved CPU pose intact.
      if !prepared { walkers.removeLast(walkers.count - originalCount) }
    }
    let n = 721
    let s = input.settings
    var a = [SIMD4<Float>]()
    var b = [SIMD4<Float>]()
    var mode: Float = 0
    switch input.kind {
    case .robot:
      while walkers.count < n {
        var next = walkers.last!
        next.advance(input, tick: walkers.count)
        walkers.append(next)
      }
      for w in walkers {
        for i in 0..<2 {
          a.append(SIMD4(w.hip(i), w.dimensions.halfLeg))
          b.append(SIMD4(w.ankle(i), w.yaw))
        }
      }
    case .vehicle:
      mode = 1
      _ = sample(720)
      for car in cars {
        for i in 0..<4 {
          a.append(SIMD4(car.center, car.heading))
          b.append([VehicleFrame.axle[i], VehicleFrame.track[i], car.hubHeight[i], car.steering[i]])
        }
      }
    case .mechanism:
      mode = 2
      for tick in 0..<n {
        a.append([Float(tick) / 120, input.speed, input.phase, s.crank])
        b.append([Float(s.driver), Float(s.follower), s.rod, 0])
      }
    }
    let out = try BatchCompute.shared.run(
      source: Self.kernel, vectors: [a, b],
      scalars: [Float](repeating: 0, count: a.count), controls: [mode, Float(a.count), 0, 0],
      count: a.count
    ).values
    guard out.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite })
    else { throw ComputeError.invalidBatch }
    for i in 0..<n {
      switch input.kind {
      case .robot:
        let l = out[i * 2]
        let r = out[i * 2 + 1]
        walkers[i].leftKnee = [l.x, l.y, l.z]
        walkers[i].rightKnee = [r.x, r.y, r.z]
        walkers[i].error = max(l.w, r.w)
      case .vehicle:
        let j = i * 4
        cars[i].preparedX = [out[j].x, out[j + 1].x, out[j + 2].x, out[j + 3].x]
        cars[i].preparedZ = [out[j].z, out[j + 1].z, out[j + 2].z, out[j + 3].z]
      case .mechanism:
        gears.append(TransmissionFrame(s, values: out[i]))
      }
    }
    prepared = true
  }
  private static let kernel = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void evaluate(device const float4 *A [[buffer(0)]],device const float4 *B [[buffer(1)]],
      device const float *unused [[buffer(2)]], constant float4 &c [[buffer(3)]],
      device float4 *out [[buffer(4)]], uint i [[thread_position_in_grid]]) {
      if (i>=uint(c.y)) return;
      float4 a=A[i],b=B[i];
      if(c.x==0) {
        float3 v=b.xyz-a.xyz;
        float3 n=float3(sin(b.w),0,cos(b.w));
        n-=v*(dot(n,v)/max(1e-7f,dot(v,v)));
        if(dot(n,n)<1e-8f) n=float3(cos(b.w),0,-sin(b.w));
        float d=sqrt(max(0.f,a.w*a.w-0.25f*dot(v,v)));
        out[i]=float4((a.xyz+b.xyz)*0.5f+normalize(n)*d,max(0.f,length(v)-2*a.w));
      } else if(c.x==1) {
        float co=cos(a.w),si=sin(a.w);
        out[i]=float4(a.x+co*b.x-si*b.y,b.z,a.z+si*b.x+co*b.y,b.w);
      } else {
        float driver=(a.x*a.y+2*a.z)*M_PI_F;
        float follower=driver*(-b.x/b.y);
        float y=a.w*sin(follower),d=sqrt(max(0.f,b.z*b.z-y*y));
        out[i]=float4(driver,follower,a.w*cos(follower)+d,atan2(-y,d));
      }
    }
    """
}
