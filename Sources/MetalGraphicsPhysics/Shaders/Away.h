#pragma once
#include "Shapes.h"
// What says how far a place is from a body, and which way leads out of it (Exact.metal, ClothThings.metal).
namespace bodies {
// A way in 32 bits: on the sides of an octahedron, laid flat.
static inline float3 opened(uint b) {
  float2 a=(float2(float(b&0xffff),float(b>>16))-1.0f)/32767.0f-1.0f;
  float up=1-abs(a.x)-abs(a.y);
  if(up<0) a=float2((1-abs(a.y))*(a.x<0 ? -1.0f : 1.0f),(1-abs(a.x))*(a.y<0 ? -1.0f : 1.0f));
  return normalize(float3(a.x,a.y,up));
}
// How far a place is from the surface of something loose, below 0 inside, and the way out: shorter than 1 where places on several sides are equally near.
static inline float4 inField(device const float4* g,float3 p) {
  float4 o=g[2];
  uint4 n=as_type<uint4>(g[3]);
  uint4 all=as_type<uint4>(g[0]);
  uint first=4+all.x+all.y+all.z;
  float3 at=(p-o.xyz)/o.w,near=clamp(at,float3(0),float3(float(n.x),float(n.y),float(n.z))-1.0f);
  uint3 low=min(uint3(near),uint3(n.x,n.y,n.z)-2u);
  float3 f=near-float3(low);
  uint i=low.x+n.x*(low.y+n.y*low.z);
  float d[8];
  for(uint k=0;k<4;k++) {
    uint a=i+(k&1 ? n.x : 0)+(k&2 ? n.x*n.y : 0);
    for(uint e=0;e<2;e++) {
      uint two=as_type<uint4>(g[first+((a+e)>>3)])[(a+e)>>1&3];
      d[2*k+e]=float(int((a+e)&1 ? two&0xffff0000u : two<<16)>>16);
    }
  }
  float a=mix(d[0],d[1],f.x),b=mix(d[2],d[3],f.x),c=mix(d[4],d[5],f.x),e=mix(d[6],d[7],f.x),low_=mix(a,b,f.y),high=mix(c,e,f.y),step_=as_type<float>(n.w);
  float3 out=float3(mix(mix(d[1]-d[0],d[3]-d[2],f.y),mix(d[5]-d[4],d[7]-d[6],f.y),f.z),mix(b-a,e-c,f.z),high-low_)*(step_/o.w);
  float beyond=distance(at,near)*o.w,far=mix(low_,high,f.z)*step_;
  if(beyond<=0) return float4(out,far);
  // Beyond the grid: at least this far, for the grid holds all of it.
  return float4((at-near)*(o.w/beyond),sqrt(beyond*beyond+far*far));
}
// The same for all kinds, in their own axes.
static inline float4 away(thread const Shape& b,float3 p) {
  if(b.kind==FIELD) return inField(b.data,p);
  if(b.kind==PLANE) return float4(0,1,0,p.y);
  if(b.kind==BOX) {
    float3 q=abs(p)-b.size,way=float3(p.x<0 ? -1.0f : 1.0f,p.y<0 ? -1.0f : 1.0f,p.z<0 ? -1.0f : 1.0f),o=max(q,float3(0));
    float l=length(o);
    if(l>0) return float4(way*o/l,l);
    if(q.x>=q.y && q.x>=q.z) return float4(way.x,0,0,q.x);
    return q.y>=q.z ? float4(0,way.y,0,q.y) : float4(0,0,way.z,q.z);
  }
  if(b.kind==HULL) {
    float4 most=float4(0,1,0,-FAR);
    for(uint i=0;i<b.faces;i++) { float4 l=plane(b,i); float x=dot(l.xyz,p)-l.w; if(x>most.w) most=float4(l.xyz,x); }
    return most;
  }
  float half_=b.kind==CAPSULE ? b.size.y : 0.0f;
  float3 d=p-float3(0,clamp(p.y,-half_,half_),0);
  float l=length(d);
  return float4(unit(d,float3(0,1,0)),l-b.r);
}
}
