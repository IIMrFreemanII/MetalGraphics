#pragma once
#include "Bodies.h"
#define RELAXED memory_order_relaxed
// The forms that solid bodies have, for all that look for where they touch (Contacts.metal, Exact.metal).
namespace bodies {
struct Shape {
  uint kind;
  float3 p;       // as seen from where the first of both was when the tick began
  float4 q;
  float3 size;
  float r;        // how thick a round one is around its line
  uint points,faces,edges;
  device const float4* data;
};
static inline Shape shapeOf(uint i,uint n,device const float4* s,device const float4* dims,device const uint4* tags,device const float4* geometry) {
  Shape a;
  a.kind=tags[i].x;
  a.p=s[i].xyz;
  a.q=s[n+i];
  a.size=dims[i].xyz;
  a.r=a.kind==BALL || a.kind==CAPSULE ? a.size.x : 0.0f;
  a.data=geometry+tags[i].y;
  if(a.kind==HULL) { a.points=uint(a.data[0].x); a.faces=uint(a.data[0].y); a.edges=uint(a.data[0].z); }
  else if(a.kind==BOX) { a.points=8; a.faces=6; a.edges=12; }
  else { a.points=a.kind==CAPSULE ? 2 : 1; a.faces=0; a.edges=a.kind==CAPSULE ? 1 : 0; }
  return a;
}
// The corners, faces and edges of a flat one, in its own axes. A box has them in its numbers, any other in a list.
static inline float3 corner(thread const Shape& a,uint i) {
  if(a.kind==BOX) return a.size*float3(i&1 ? 1.0f : -1.0f,i&2 ? 1.0f : -1.0f,i&4 ? 1.0f : -1.0f);
  if(a.kind==HULL) return a.data[1+i].xyz;
  return float3(0,a.points<2 ? 0.0f : i==0 ? -a.size.y : a.size.y,0);
}
static inline float4 plane(thread const Shape& a,uint i) {
  if(a.kind==HULL) return a.data[1+a.points+i];
  uint k=i>>1;
  float side=i&1 ? 1.0f : -1.0f;
  return float4(k==0 ? side : 0.0f,k==1 ? side : 0.0f,k==2 ? side : 0.0f,a.size[k]);
}
// Its two ends, and the two faces that meet there.
static inline uint4 edge(thread const Shape& a,uint i) {
  if(a.kind==HULL) return uint4(a.data[1+a.points+a.faces+i]);
  if(a.kind!=BOX) return uint4(0,1,0,0);
  uint k=i>>2,u=(k+1)%3,v=(k+2)%3,x=i&1,y=i>>1&1,from=(x<<u)|(y<<v);
  return uint4(from,from|(1u<<k),2*u+x,2*v+y);
}
// The corner that is farthest against a way in its own axes.
static inline uint lowest(thread const Shape& a,float3 l) {
  if(a.kind==BOX) return (l.x<0 ? 1u : 0u)|(l.y<0 ? 2u : 0u)|(l.z<0 ? 4u : 0u);
  uint best=0;
  float least=FAR;
  for(uint i=0;i<a.points;i++) { float x=dot(l,corner(a,i)); if(x<least) { least=x; best=i; } }
  return best;
}
// Where a shape begins along a way.
static inline float low(thread const Shape& a,float3 m) {
  float3 l=turn(back(a.q),m);
  float c=dot(m,a.p);
  if(a.kind==BOX) return c-dot(abs(l),a.size);
  if(a.kind!=HULL) return c-(a.kind==CAPSULE ? abs(l.y)*a.size.y : 0.0f)-a.r;
  float least=FAR;
  for(uint i=0;i<a.points;i++) least=min(least,dot(l,a.data[1+i].xyz));
  return c+least;
}
// Where two lines, p+su and q+tv, come closest: s and t, from 0 to 1.
static inline float2 closest(float3 p,float3 u,float3 q,float3 v) {
  float3 r=p-q;
  float a=dot(u,u),e=dot(v,v),f=dot(v,r),c=dot(u,r);
  if(a<1e-14f && e<1e-14f) return float2(0,0);
  if(a<1e-14f) return float2(0,saturate(f/e));
  if(e<1e-14f) return float2(saturate(-c/a),0);
  float b=dot(u,v),d=a*e-b*b,s=d>1e-6f*a*e ? saturate((b*f-c*e)/d) : 0.5f,t=(b*s+f)/e;
  if(t<0) { t=0; s=saturate(-c/a); } else if(t>1) { t=1; s=saturate((b-c)/a); }
  return float2(s,t);
}
static inline float turned2(float2 a,float2 b) { return a.x*b.y-a.y*b.x; }

// Places across the normal, half way along it between both, and how far these are apart there.
struct Spots { float4 at[24]; uint count; float most; };   // none that are farther apart than that
static inline void add(thread Spots& all,float2 at,float first,float second) {
  float gap=first-second;
  if(gap>all.most) return;
  uint k=0;
  while(k<all.count && distance_squared(all.at[k].xy,at)>=1e-8f) k++;
  if(k<all.count ? gap>=all.at[k].w : k==24) return;
  all.at[k]=float4(at,0.5f*(first+second),gap);
  if(k==all.count) all.count++;
}
constant float STEEP=0.1f;    // a face that looks less than this along the normal is where a body ends, and none to lie on
constant float LEVEL=0.02f;   // one that looks at least this much along it can be one of those that touch
// How far along n a flat one begins and ends, seen from a point in its own axes. Where it is not at all the first is more than the second.
static inline float2 through(thread const Shape& a,float3 p,float3 n) {
  float from=-FAR,till=FAR;
  for(uint f=0;f<a.faces;f++) {
    float4 m=plane(a,f);
    float left=m.w-dot(m.xyz,p),along=dot(m.xyz,n);
    if(abs(along)<STEEP) { if(left<-1e-5f-1e-6f*abs(m.w)) return float2(FAR,-FAR); }
    else if(along>0) till=min(till,left/along);
    else from=max(from,left/along);
  }
  return float2(from,till);
}

// The rows that a body had with `other` in the last tick: its pairs lie in the order of their numbers.
static inline uint2 sought(device const uint2* spans,device const uint4* pairs,uint i,uint other) {
  uint from=spans[i].x,till=from+spans[i].y,end=till;
  while(from<till) { uint k=(from+till)>>1; if(pairs[k].y<other) from=k+1; else till=k; }
  return from<end && pairs[from].y==other ? pairs[from].zw : uint2(NONE);
}
}
