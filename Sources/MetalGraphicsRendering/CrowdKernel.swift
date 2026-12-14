import Foundation
import Metal
import MetalGraphicsPhysics
import os
import simd

/// Immutable Metal columns and one reusable scratch output. A tick publishes
/// an immutable palette snapshot, also used by CPU picking and pose baking.
/// Access is serialized by the document clock.
final class CrowdKernel {
  private let queue: any MTL4CommandQueue
  private let pipeline: any MTLComputePipelineState
  private let table: any MTL4ArgumentTable
  private let allocator: any MTL4CommandAllocator
  private let command: any MTL4CommandBuffer
  private let residency: any MTLResidencySet
  private let buffers: [any MTLBuffer]
  private let count: Int
  private let terrain, rise: Float
  private let gait: [SIMD4<Float>]
  private var corrected = [Int]()
  private let gate = DispatchSemaphore(value: 0)
  private let feedback = OSAllocatedUnfairLock(initialState: (String?.none, 0.0))
  private(set) var milliseconds = 0.0
  var bytes: Int { buffers.reduce(0) { $0 + $1.length } }
  init(_ plan: CrowdPlan, _ settings: CrowdSettings, surface: CrowdSurface? = nil) throws {
    terrain = surface == nil ? settings.ground.code : 4
    rise = settings.elevation
    gait = plan.gait
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeMTL4CommandQueue(),
      let allocator = device.makeCommandAllocator(), let command = device.makeCommandBuffer()
    else { throw ComputeError.unavailable }
    self.queue = queue
    self.command = command
    self.allocator = allocator
    count = plan.paths.count
    pipeline = try BatchCompute.shared.preparedPipeline(source: Self.source, device: device).0
    let layout = MTL4ArgumentTableDescriptor()
    layout.maxBufferBindCount = 10
    table = try device.makeArgumentTable(descriptor: layout)
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    var list = [any MTLBuffer]()
    for column in [plan.paths, plan.gait, plan.windows, plan.pushes] {
      guard
        let b = column.withUnsafeBytes({
          device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        })
      else { throw ComputeError.allocation }
      list.append(b)
    }
    for length in [16, count * 12 * 64, count * 16, count * 48] {
      guard let b = device.makeBuffer(length: length, options: .storageModeShared) else {
        throw ComputeError.allocation
      }
      list.append(b)
    }
    let terrainData = surface?.data ?? [SIMD4<Float>.zero]
    guard
      let terrainBuffer = terrainData.withUnsafeBytes({
        device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
      })
    else { throw ComputeError.allocation }
    list.append(terrainBuffer)
    guard let nav = device.makeBuffer(length: count * 32, options: .storageModeShared) else {
      throw ComputeError.allocation
    }
    memset(nav.contents(), 0, count * 32)
    list.append(nav)
    for (i, b) in list.enumerated() {
      residency.addAllocation(b)
      table.setAddress(b.gpuAddress, index: i)
    }
    memset(list[7].contents(), 0, count * 48)
    residency.commit()
    buffers = list
  }
  func setWindows(_ values: [SIMD4<Float>]) {
    values.withUnsafeBytes { src in
      buffers[2].contents().copyMemory(from: src.baseAddress!, byteCount: src.count)
    }
  }
  private var routed = [Int]()
  func evaluate(_ tick: Int, distant: Int, contacts: [Int: CrowdResponse], routes: [Int: WalkPath])
    throws -> (
      [SkinMatrix], [SkinMatrix], [SIMD4<Float>]
    )
  {
    let nav = buffers[9].contents().assumingMemoryBound(to: SIMD4<Float>.self)
    for k in routed { nav[k * 2] = .zero }
    routed.removeAll(keepingCapacity: true)
    let time = Float(tick) / 120
    for (k, path) in routes {
      routed.append(k)
      let p = path.position(time)
      let d = path.direction(time) * (path.length == 0 ? 2 : 1)
      let a = path.ankle(time, gait[k], 0)
      let b = path.ankle(time, gait[k], 1)
      nav[2 * k] = [p.x, p.y, d.x, d.y]
      nav[2 * k + 1] = [a.x, a.y, b.x, b.y]
    }
    let body = buffers[7].contents().assumingMemoryBound(to: SIMD4<Float>.self)
    for i in corrected {
      body[i * 3] = .zero
      body[i * 3 + 1] = .zero
      body[i * 3 + 2] = .zero
    }
    corrected.removeAll(keepingCapacity: true)
    for (i, response) in contacts {
      corrected.append(i)
      let f = response.sample(tick)
      let left = response.correction(tick, gait[i], 0)
      let right = response.correction(tick, gait[i], 1)
      body[i * 3] = [f.delta.x, f.delta.y, f.velocity.x, f.velocity.y]
      body[i * 3 + 1] = [left.x, left.y, right.x, right.y]
      body[i * 3 + 2] = [
        f.stress, Float(response.begin) / 120 - 0.25, Float(response.end) / 120 + 0.4, 1,
      ]
    }
    buffers[4].contents().storeBytes(
      of: SIMD4<Float>(Float(tick) / 120, Float(count), terrain, rise), as: SIMD4<Float>.self)
    allocator.reset()
    command.beginCommandBuffer(allocator: allocator)
    command.useResidencySet(residency)
    guard let encoder = command.makeComputeCommandEncoder() else {
      command.endCommandBuffer()
      throw ComputeError.unavailable
    }
    encoder.setComputePipelineState(pipeline)
    encoder.setArgumentTable(table)
    encoder.dispatchThreads(
      threadsPerGrid: MTLSize(width: count, height: 1, depth: 1),
      threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
    encoder.endEncoding()
    command.endCommandBuffer()
    let options = MTL4CommitOptions()
    options.addFeedbackHandler { [feedback, gate] f in
      let result = (f.error?.localizedDescription, (f.gpuEndTime - f.gpuStartTime) * 1000)
      feedback.withLock { $0 = result }
      gate.signal()
    }
    queue.commit([command], options: options)
    gate.wait()
    let (error, ms) = feedback.withLock { $0 }
    if let error { throw ComputeError.failed(error) }
    milliseconds = ms
    let raw = buffers[5].contents().assumingMemoryBound(to: SkinMatrix.self)
    return (
      Array(UnsafeBufferPointer(start: raw, count: distant * 12)),
      Array(
        UnsafeBufferPointer(start: raw.advanced(by: distant * 12), count: (count - distant) * 12)),
      Array(
        UnsafeBufferPointer(
          start: buffers[6].contents().assumingMemoryBound(to: SIMD4<Float>.self), count: count))
    )
  }

  // Joint frames have local +Y from the distal to proximal end. The planted
  // anchor is sampled at mid-stance on the authored path, independent of tier.
  private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    static float window(float t,float begin,float end) {
      return smoothstep(begin-0.12f,begin,t)*(1-smoothstep(end,end+0.12f,t));
    }
    static float4x4 frame(float3 p,float3 y,float3 side,float size) {
      float3 up=normalize(y), f=normalize(cross(side,up));
      return float4x4(float4(cross(up,f)*size,0),float4(up*size,0),float4(f*size,0),float4(p,0));
    }
    // Damped spring impulse response, sampled analytically at the same time
    // as the stance anchors. A strong push also displaces the next footstep.
    static float recovery(float t,float4 push) {
      float u=max(0.f,t-push.y);
      return push.x*0.41f*u*exp(-5.f*u);
    }
    static float stepShift(float t,float4 push) {
      float u=t-push.y;
      return push.x*0.026f*smoothstep(1.8f,3.5f,abs(push.x))*window(u,0.29f,0.57f);
    }
    static float4 meshHit(float2 p,device const float4* grid) {
      float2 uv=(p-grid[0].xy)*grid[0].zw;
      float n=grid[1].x;
      if(any(uv<0.f)||any(uv>n))return float4(0,1,0,0);
      uint2 q=uint2(min(uv,n-1.f));
      float4 cell=grid[2+q.y*uint(n)+q.x];
      float4 best=float4(0,1,0,0);
      bool hit=false;
      for(uint i=0;i<uint(cell.y);++i) {
        uint k=uint(grid[uint(cell.x)+i/4][i%4]);
        float4 a=grid[k], b=grid[k+1], c=grid[k+2];
        float2 d=p-a.xy;
        float s=(d.x*c.y-d.y*c.x)*a.w,t=(d.y*b.x-d.x*b.y)*a.w;
        float y=a.z+s*b.z+t*c.z;
        if(s>=-1e-5f && t>=-1e-5f && s+t<=1.00001f && (!hit||y>best.w)) {
          best=float4(normalize(float3((b.y*c.z-b.z*c.y)*a.w,1,(b.z*c.x-b.x*c.z)*a.w)),y);
          hit=true;
        }
      }
      return best;
    }
    static float ground(float2 p,float4 c) {
      if(c.z==0)return 0;
      if(c.z==1)return c.w*smoothstep(-2.f,1.2f,p.y);
      if(c.z==2)return c.w*(0.5f+0.33f*sin(1.7f*p.y+0.31f*p.x)+0.17f*sin(2.1f*p.x-0.91f*p.y));
      float h=0;
      for(int i=0;i<4;i++)h+=smoothstep(0.f,0.38f,p.y+1.8f-0.83f*i)*0.25f;
      return c.w*h;
    }
    static float3 surfaceNormal(float2 p,float4 c){
      float2 x=float2(0.02f,0),z=x.yx;
      return normalize(float3(ground(p-x,c)-ground(p+x,c),0.04f,ground(p-z,c)-ground(p+z,c)));
    }
    kernel void evaluate(device const float4* path [[buffer(0)]],device const float4* gait [[buffer(1)]],
      device const float4* windows [[buffer(2)]],device const float4* pulses [[buffer(3)]],
      constant float4 &clock [[buffer(4)]],device float4x4* out [[buffer(5)]],
      device float4* report [[buffer(6)]],device const float4* contactsIn [[buffer(7)]],device const float4* grid [[buffer(8)]],device const float4* paths [[buffer(9)]],uint id [[thread_position_in_grid]]) {
      if(id>=uint(clock.y))return;
      float t=clock.x;
      float4 p=path[id],g=gait[id],w=windows[id],event=pulses[id];
      float4 adjust=contactsIn[3*id], anchors=contactsIn[3*id+1], response=contactsIn[3*id+2];
      float scale=g.x,rate=g.y;
      float phase=fract(t*rate+g.z);
      float quality=event.z==0 ? max(window(t,w.x,w.y),window(t,w.z,w.w)) : saturate(event.z);
      if(response.w>0 && event.z==0) quality=max(quality,window(t,response.y,response.z));
      float3 f=float3(p.z,0,p.w)/g.w, side=float3(f.z,0,-f.x),up=float3(0,1,0);
      float3 origin=float3(p.x,0,p.y)+f*(g.w*t);
      float4 route=paths[2*id];
      bool routed=any(route.zw!=float2(0));
      if(routed){
        origin.xz=route.xy;
        f.xz=normalize(route.zw);
        side=float3(f.z,0,-f.x);
        if(dot(route.zw,route.zw)>2)phase=0.025f;
      }
      float lateral=recovery(t,event);
      float wave=cos(phase*2*M_PI_F);
      float3 hip=origin+side*lateral+up*((0.872f+0.027f*(1-wave*wave))*scale);
      hip.xz+=adjust.xy;
      hip.y+=clock.z==4 ? meshHit(hip.xz,grid).w : ground(hip.xz,clock);
      float lean=-lateral*1.6f;
      float3 impact=float3(adjust.z,0,adjust.w)*-0.13f;
      float3 spine=normalize(up+side*lean+f*0.056f+impact);
      float3 right=side;
      float3 head=spine;
      if(quality>0){
        // Counter-rotation, head stabilization and elbow flexion are
        // evaluated only in the reduced tier and during its transition.
        right=normalize(side+quality*(0.14f*wave*f-lean*up));
        head=normalize(mix(spine,up+0.044f*side*sin(3*t+event.w*6),quality));
      }
      device float4x4 *m=out+id*12;
      m[0]=frame(hip,spine,right,scale);
      m[1]=frame(hip+0.58f*scale*spine,head,right,scale);
      uint contacts=0;
      for(uint l=0;l<2;l++){
        uint j=2+l*5;
        float sign=l?-1.f:1.f;
        float cycle=fract(phase+float(l)*0.5f);
        float swing=saturate((cycle-0.56f)/0.44f);
        if(cycle<=0.56f)contacts|=1u<<l;
        float blend=smoothstep(0.f,1.f,swing);
        float anchor=t+(0.28f-cycle)/rate;
        float3 base=origin+side*(sign*0.106f*scale);
        float touchdown=anchor-0.28f/rate;
        float shift=mix(stepShift(touchdown,event),stepShift(touchdown+1/rate,event),blend);
        shift*=smoothstep(event.y,event.y+0.12f,t);
        float3 ankle=base+f*((0.28f-cycle+blend)*g.w/rate)+side*shift;
        if(routed){
          float4 feet=paths[2*id+1];
          ankle.xz=(l==0?feet.xy:feet.zw)+side.xz*shift;
        }
        ankle.xz+=(l==0?anchors.xy:anchors.zw);
        float4 support=clock.z==4?meshHit(ankle.xz,grid):
          float4(clock.z==0?up:surfaceNormal(ankle.xz,clock),ground(ankle.xz,clock));
        float3 normal=support.xyz;
        ankle.y=support.w+scale*(0.084f+(0.109f+response.x*0.04f)*4*swing*(1-swing));
        float3 socket=hip+side*(sign*0.099f*scale);
        float3 delta=socket-ankle;
        float3 mid=(socket+ankle)*0.5f;
        float3 bend=normalize(f-delta*(dot(f,delta)/dot(delta,delta)));
        float reach=sqrt(max(0.f,0.431f*0.431f*scale*scale-0.25f*dot(delta,delta)));
        float3 knee=mid+bend*reach;
        m[j]=frame(knee,socket-knee,side,scale);
        m[j+1]=frame(ankle,knee-ankle,side,scale);
        m[j+2]=frame(ankle,normal,side,scale);
        float3 shoulder=hip+scale*(0.49f*spine+sign*0.204f*right);
        float swingArm=-sign*wave*0.42f;
        float3 upper=normalize(up+f*swingArm-side*sign*0.15f);
        float3 elbow=shoulder-upper*(0.304f*scale);
        float flex=0.25f+0.48f*response.x;
        if(quality>0)flex+=quality*(0.16f+0.14f*sin(phase*6.283185f*sign));
        float3 fore=normalize(upper-f*flex);
        m[j+3]=frame(elbow,upper,side,scale);
        m[j+4]=frame(elbow-fore*(0.268f*scale),fore,side,scale);
      }
      report[id]=float4(quality,phase,float(contacts),lateral);
    }
    """
}
