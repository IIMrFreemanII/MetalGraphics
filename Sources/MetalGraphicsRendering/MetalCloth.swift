import Foundation
import Metal
import MetalGraphicsPhysics
import os
import simd

/// One threadgroup per independent panel. A color contains only disjoint edges,
/// so each lane can project one constraint without a global atomic or a race.
/// The entire trajectory is read at preparation time, never during display.
enum MetalCloth {
  private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    static bool sweep(float3 start,float3 end,float radius,thread float3& move) {
      float3 v=end-start;
      float b=dot(start,v), c=dot(start,start)-radius*radius, a=dot(v,v);
      if(b>=0 || c<0 || a<=1e-12f) return false;
      float det=b*b-a*c;
      if(det<0) return false;
      float t=c/(-b+sqrt(det));
      if(t>=1) return false;
      float3 n=(start+v*t)/radius;
      move=n*max(0.f,radius-dot(end,n));
      return true;
    }
    kernel void evaluate(uint i [[thread_index_in_threadgroup]], device const float4* rest [[buffer(0)]],
      device const float4* edges [[buffer(1)]], device const uint* offsets [[buffer(2)]],
      device const float4* bones [[buffer(3)]], constant uint4* info [[buffer(4)]],
      device float4* result [[buffer(5)]]) {
      threadgroup float3 x[256],prior[256];
      threadgroup float lambda[1536];
      uint n=info[0].x,cols=info[0].y,groups=info[0].z,joints=info[0].w;
      float wind=as_type<float>(info[1].x);
      uint iterations=info[1].w>>1; bool tube=(info[1].w&1)!=0; bool pinned=i<cols || (tube && i>=n-cols);
      bool groom=info[1].y!=0; float h=as_type<float>(info[1].z);
      uint stride=joints+4;
      float3 old=0;
      for (uint tick=0;tick<=720;++tick) {
        device const float4* pose=bones+tick*stride;
        if(i<n){
          prior[i]=tick ? x[i]:float3(0);
          float3 original=rest[i].xyz;
          if(tube && (pinned || tick==0)) { x[i]=pose[4+i].xyz; old=x[i]; }
          else if(i<cols || tick==0) {
            x[i]=pose[0].xyz*original.x+pose[1].xyz*original.y+pose[2].xyz*original.z+pose[3].xyz;
            old=x[i];
          } else {
            float3 last=x[i];
            float gust=wind*(1.f+0.32f*sin(4.f*(float(tick)/120.f)+float(i%cols)*0.4f));
            x[i]+=(last-old)*(groom ? 0.975f:0.986f)+float3(gust*0.9f,-9.81f,-abs(gust)*0.68f)/14400.f;
            old=last;
          }
        }
        for(uint j=i;j<offsets[groups];j+=256) lambda[j]=0;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if(tick>0) for(uint iteration=0;iteration<iterations;++iteration){
          for(uint g=0;g<groups;++g){
            uint j=offsets[g]+i;
            if(j<offsets[g+1]){
              float4 edge=edges[j];
              uint a=uint(edge.x),b=uint(edge.y);
              float u=float(a>=cols && (!tube || a<n-cols)),v=float(b>=cols && (!tube || b<n-cols));
              float3 delta=x[a]-x[b];float len=length(delta);
              if(len>1e-7f && u+v>0){
                float alpha=edge.w*14400.f;
                float dl=(edge.z-len-alpha*lambda[j])/(u+v+alpha);
                lambda[j]+=dl;
                float3 corr=delta*(dl/len);
                x[a]+=corr*u; x[b]-=corr*v;
              }
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
          }
          if(tube && !pinned && i<n){
            float3 anchor=pose[4+i].xyz, delta=x[i]-anchor;
            x[i]=anchor+delta*min(1.f,0.018f/max(length(delta),1e-7f));
          } else if(!tube && i>=cols && i<n){
            float3 p=x[i];
            for(uint j=0;j<joints;++j){
              float3 center=pose[j+4].xyz;
              float3 d=p-center;
              float r=groom ? 0.145f:0.135f;
              float l=dot(d,d);
              float3 move;
              if(iteration+1==iterations && sweep(prior[i]-(pose-stride)[j+4].xyz,d,r,move)) p+=move;
              else if(l<r*r) p=center+(l>1e-10f ? d*(r/sqrt(l)):float3(0,0,-r));
            }
            p.y=max(0.006f,p.y);
            x[i]=p;
          }
          threadgroup_barrier(mem_flags::mem_threadgroup);
        }
        float3 correction=0;
        uint hits=0; float limit=h;
        if(tick>0 && h>1e-7f && i>=cols && i<n) {
          for(uint j=0;j<n;j++) {
            if(abs(int(i/cols)-int(j/cols))<=1 && abs(int(i%cols)-int(j%cols))<=1) continue;
            float3 d=x[i]-x[j];
            float l=dot(d,d);
            float3 move;
            if(sweep(prior[i]-prior[j],d,h,move)){
              correction+=move*(j<cols ? 1.f:0.5f);
              limit=max(limit,length(move));
              hits+=uint(i>j);
              continue;
            }
            if(l>=h*h) continue;
            float3 dir=l>1e-12f ? d/sqrt(l):float3(0,0,i>j ? 1.f:-1.f);
            correction+=dir*((h-sqrt(l))*(j<cols ? 1.f:0.5f));
            hits+=uint(i>j);
          }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if(i<n) {
          if(tick>0 && h>1e-7f && i>=cols) {
            x[i]+=correction*min(1.f,limit/max(1e-7f,length(correction)));
            x[i].y=max(0.006f,x[i].y);
          }
          result[tick*n+i]=float4(x[i],float(hits));
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
      }
    }
    """
  static func prepare(_ d: ClothPattern, _ frames: [[Frame]], wind: Float) throws -> ([V3], [Int]) {
    let n = d.rest.count
    guard n <= 256, d.edges.count <= 1536, frames.count == 721,
      let device = MTLCreateSystemDefaultDevice(), let queue = device.makeMTL4CommandQueue(),
      let allocator = device.makeCommandAllocator(), let cmd = device.makeCommandBuffer()
    else { throw ComputeError.invalidBatch }
    let (pipeline, _) = try BatchCompute.shared.preparedPipeline(source: source, device: device)
    guard pipeline.maxTotalThreadsPerThreadgroup >= 256 else { throw ComputeError.unavailable }
    let layout = MTL4ArgumentTableDescriptor()
    layout.maxBufferBindCount = 6
    let table = try device.makeArgumentTable(descriptor: layout)
    let resident = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    var buffers = [any MTLBuffer]()
    func bind<T>(_ data: [T]) throws {
      let b = try data.withUnsafeBytes { raw -> any MTLBuffer in
        guard
          let b = device.makeBuffer(
            bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
        else { throw ComputeError.allocation }
        return b
      }
      table.setAddress(b.gpuAddress, index: buffers.count)
      buffers.append(b)
      resident.addAllocation(b)
    }
    try bind(d.rest)
    try bind(d.edges.map { SIMD4<Float>(Float($0.a), Float($0.b), $0.length, $0.compliance) })
    try bind(d.offsets)
    var bones = [SIMD4<Float>]()
    for frame in frames {
      let m = frame[d.parent].matrix
      bones.append(contentsOf: [m[0], m[1], m[2], m[3]])
      for j in frame { bones.append(SIMD4(j.p, 0)) }
    }
    try bind(bones)
    try bind([
      UInt32(n), UInt32(d.cols), UInt32(d.offsets.count - 1), UInt32(frames[0].count),
      wind.bitPattern, d.groom ? 1 : 0, d.thickness.bitPattern,
      UInt32(d.iterations * 2 + (d.tube ? 1 : 0)),
    ])
    guard let output = device.makeBuffer(length: n * 721 * 16, options: .storageModeShared) else {
      throw ComputeError.allocation
    }
    resident.addAllocation(output)
    resident.commit()
    table.setAddress(output.gpuAddress, index: 5)
    cmd.beginCommandBuffer(allocator: allocator)
    cmd.useResidencySet(resident)
    guard let e = cmd.makeComputeCommandEncoder() else {
      cmd.endCommandBuffer()
      throw ComputeError.unavailable
    }
    e.setComputePipelineState(pipeline)
    e.setArgumentTable(table)
    e.dispatchThreadgroups(
      threadgroupsPerGrid: MTLSize(width: 1, height: 1, depth: 1),
      threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
    e.endEncoding()
    cmd.endCommandBuffer()
    let signal = DispatchSemaphore(value: 0)
    let error = OSAllocatedUnfairLock(initialState: String?.none)
    let options = MTL4CommitOptions()
    options.addFeedbackHandler { feedback in
      let message = feedback.error?.localizedDescription
      error.withLock { $0 = message }
      signal.signal()
    }
    queue.commit([cmd], options: options)
    withExtendedLifetime((buffers, allocator, table, queue, resident, cmd, pipeline)) {
      signal.wait()
    }
    if let s = error.withLock({ $0 }) { throw ComputeError.failed(s) }
    let data = Array(
      UnsafeBufferPointer(start: output.contents().assumingMemoryBound(to: V3.self), count: n * 721)
    )
    guard data.allSatisfy(\.isFiniteVector) else { throw ComputeError.invalidBatch }
    let raw = output.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    var counts = [Int](repeating: 0, count: 721)
    for i in 0..<(721 * n) { counts[i / n] += Int(raw[i].w) }
    return (data, counts)
  }
}
