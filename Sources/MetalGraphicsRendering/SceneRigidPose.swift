import Foundation
import MetalGraphicsPhysics
import simd

/// Read-only slice published after compute feedback. A completed pose is
/// immutable, including when the writer forks the world at a checkpoint.
struct SceneRigidPose: @unchecked Sendable, Equatable {
  let slice: RigidPoseBuffer
  let ids: [UUID]
  let centers: [SIMD3<Float>]
  /// How each body is turned in its object. Empty when none is.
  let axes: [simd_quatf]
  static func == (a: Self, b: Self) -> Bool {
    a.slice.version == b.slice.version && a.slice.tick == b.slice.tick && a.ids == b.ids
      && a.centers == b.centers && a.axes == b.axes
  }
  func undo(_ i: Int) -> SIMD4<Float> { axes.isEmpty ? SIMD4(0, 0, 0, 1) : axes[i].inverse.vector }

  static let source = """
    #include <metal_stdlib>
    using namespace metal;
    float3 turn(float4 q,float3 v){return v+2*cross(q.xyz,cross(q.xyz,v)+q.w*v);}
    kernel void evaluate(device const float4* pose [[buffer(0)]],device const float4* mapping [[buffer(1)]],
        device float* output [[buffer(2)]],uint i [[thread_position_in_grid]]){
      uint4 key=as_type<uint4>(mapping[4*i]);
      float3 scale=mapping[4*i+1].xyz;
      float3 center=mapping[4*i+2].xyz;
      float4 u=mapping[4*i+3],r=pose[i+key.x];
      float4 q=float4(r.w*u.xyz+u.w*r.xyz+cross(r.xyz,u.xyz),r.w*u.w-dot(r.xyz,u.xyz));
      float3 p=pose[i].xyz-turn(q,center);
      float3 x=turn(q,float3(1,0,0)),y=turn(q,float3(0,1,0)),z=turn(q,float3(0,0,1));
      device float* dst=output+key.y*key.z;
      if(key.w){
        device packed_float3* packed=(device packed_float3*)dst;
        packed[0]=x*scale.x;packed[1]=y*scale.y;packed[2]=z*scale.z;packed[3]=p;
      }else{
        device float4* m=(device float4*)dst;
        m[0]=float4(x*scale.x,0);m[1]=float4(y*scale.y,0);m[2]=float4(z*scale.z,0);m[3]=float4(p,1);
        m[4]=float4(x,-dot(p,x))/scale.x;m[5]=float4(y,-dot(p,y))/scale.y;
        m[6]=float4(z,-dot(p,z))/scale.z;m[7]=float4(0,0,0,1);
      }
    }
    """
}
extension RenderScene {
  /// Attach a transient simulation frame. Scene files retain authored inputs.
  /// The first bodies are the objects `ids`, in the order of the scene; others of its objects with physics stay where their transforms say. `centers` are the bodies' middles in their objects, `axes`
  /// how the bodies are turned in them: empty when none is.
  public mutating func bindRigidPose(_ slice: RigidPoseBuffer, ids: [UUID], centers: [SIMD3<Float>], axes: [simd_quatf] = [],
                                       internalBodyCount: Int = 0)
    throws
  {
    // Renderable bodies are the leading rows. The GPU still strides by
    // slice.count to find rotations after any internal solver participants.
    guard internalBodyCount >= 0, !ids.isEmpty, ids.count == slice.count - internalBodyCount,
      centers.count == ids.count, axes.isEmpty || axes.count == ids.count
    else { throw ComputeError.invalidBatch }
    var i = 0
    for object in objects where i < ids.count && object.id == ids[i] {
      guard object.physics != nil else { throw ComputeError.invalidBatch }
      i += 1
    }
    guard i == ids.count else { throw ComputeError.invalidBatch }
    rigidPose = SceneRigidPose(slice: slice, ids: ids, centers: centers, axes: axes)
  }
  /// Its objects are where their transforms say from here on.
  public mutating func unbindRigidPose() { rigidPose = nil }
}
