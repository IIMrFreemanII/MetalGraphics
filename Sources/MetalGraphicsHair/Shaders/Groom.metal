#include <metal_stdlib>
using namespace metal;

// The hairs of a groom, worked out from its guides: every kernel does one step to all hairs at once, reading them from
// one buffer and writing them to another. GroomKernel.swift does the same in Swift, and the tests hold the two together.

// In normal.w how far from its root a hair is tied, in weights.w how far from there it hangs loose again: `HairSeat` says it.
struct Seat { float4 place, normal; uint4 guides; float4 weights; };
struct Numbers { uint hairs, points, guidePoints, seed; float4 a, b; };
struct Body { float4 origin; int4 count; };

constant uint MOST = 128;

static uint scramble(uint x) { x^=x>>16; x*=0x7feb352du; x^=x>>15; x*=0x846ca68bu; return x^(x>>16); }
static uint scramble(uint x, uint seed) { return scramble(x*0x9e3779b9u+scramble(seed+0x51edu)); }
static float share(uint bits) { return float(bits>>8)*(1.0f/16777216.0f); }
static float3 three(uint bits) { return 2*float3(share(bits),share(scramble(bits+1)),share(scramble(bits+2)))-1; }
static float3 wander(uint key, float x) {
  float whole=floor(x), f=x-whole; uint i=uint(int(whole));
  float3 a=three(scramble(i,key)), b=three(scramble(i+1,key));
  return a+f*f*(3-2*f)*(b-a);
}
static float soft(float x) { float t=saturate(x); return t*t*(3-2*t); }
static float3 unit(float3 v, float3 other) { float l=length(v); return l>1e-12f ? v/l : other; }

/// Walks along the line `q` with the steps `l`: a hair that was moved about is as long as before. A point as far off as the step is long, up to rounding, is taken as
/// reached: behind a sharp turn the line leaves the reach of the step once more further on, and rounding alone would decide which of the two places it is.
template<typename Out> static void settle(thread const float4* q, thread const float* l, uint n, Out out) {
  float3 from=q[0].xyz; out[0]=q[0]; uint j=0;
  for(uint k=0;k+1<n;k++) {
    float r=l[k];
    while(j+2<n && distance_squared(q[j+1].xyz,from)<0.9998f*r*r) j++;
    float3 a=q[j].xyz, d=q[j+1].xyz-a, m=a-from;
    float A=dot(d,d), B=dot(m,d), C=dot(m,m)-r*r;
    from = A>1e-14f ? a+(-B+sqrt(max(0.0f,B*B-A*C)))/A*d : from-float3(0,r,0);
    out[k+1]=float4(from,q[k+1].w);
  }
}
/// The hair, and how far its points are from each other. Gives its whole length.
static float take(device const float4* from, uint n, thread float4* p, thread float* l) {
  float whole=0;
  p[0]=from[0];
  for(uint k=1;k<n;k++) { p[k]=from[k]; l[k-1]=distance(p[k].xyz,p[k-1].xyz); whole+=l[k-1]; }
  return whole;
}

// Buffers: 0 numbers, 1 hairs before, 2 hairs after, 3 seats, 4 how much for each hair, 5 how much along it, 6 groups, 7 guides, 8 body, 9 its distances.

/// The same way in even steps, from its first point to its last.
static void even(thread const float4* q, thread float* l, uint n, device float4* out) {
  float whole=0, passed=0; uint j=0;
  for(uint k=0;k+1<n;k++) { l[k]=distance(q[k+1].xyz,q[k].xyz); whole+=l[k]; }
  out[0]=q[0]; out[n-1]=q[n-1];
  for(uint k=1;k+1<n;k++) {
    float x=whole*float(k)/float(n-1);
    while(j+2<n && passed+l[j]<x) { passed+=l[j]; j++; }
    out[k]=float4(q[j].xyz+min((x-passed)/max(l[j],1e-9f),1.0f)*(q[j+1].xyz-q[j].xyz),q[k].w);
  }
}
/// The steps of a hair that was moved onto the line `q`: it ends where that does if it is the shorter one.
static void within(thread const float4* q, thread float* l, uint n) {
  float way=0, whole=0;
  for(uint k=0;k+1<n;k++) { way+=distance(q[k+1].xyz,q[k].xyz); whole+=l[k]; }
  float scale=min(way/max(whole,1e-9f),1.0f);
  for(uint k=0;k+1<n;k++) l[k]*=scale;
}

/// a: how much closer a hair gets to its guides, how far from the root it has done so, and whether it ends where they do. A tied hair is on its guides at the tie, and ends where they do.
kernel void fill(constant Numbers& s [[buffer(0)]], device float4* to [[buffer(2)]], device const Seat* seats [[buffer(3)]],
                 device const float4* guides [[buffer(7)]], uint h [[thread_position_in_grid]]) {
  uint n=s.points, g=s.guidePoints; Seat seat=seats[h];
  float4 q[MOST]; float l[MOST];
  float3 off=0, last=0; float tie=seat.normal.w, along=0;
  if(s.a.x>0 || tie>0) { off=seat.place.xyz; for(uint e=0;e<3;e++) if(seat.weights[e]>0) off-=seat.weights[e]*guides[seat.guides[e]*g].xyz; }
  for(uint k=0;k<n;k++) {
    float x=float(k)/float(n-1)*float(g-1); uint i=min(uint(x),g-2); float f=x-float(i);
    float3 sum=0;
    for(uint e=0;e<3;e++) if(seat.weights[e]>0) {
      device const float4* p=guides+seat.guides[e]*g;
      float3 b=p[i].xyz, c=p[i+1].xyz, a=i>0 ? p[i-1].xyz : 2*b-c, d=i+2<g ? p[i+2].xyz : 2*c-b;
      float3 u=0.5f*(c-a), v=0.5f*(d-b), w=2*(b-c)+u+v, z=3*(c-b)-2*u-v;
      sum+=seat.weights[e]*(b+f*(u+f*(z+f*w))-p[0].xyz);
    }
    if(s.a.x>0 || tie>0) {
      if(tie>0) { along+=k>0 ? distance(sum,last) : 0; last=sum; } else along=seat.place.w*float(k)/float(n-1);
      float near=s.a.x>0 ? s.a.x*soft(along/s.a.y) : 0;
      sum-=(tie>0 ? max(near,soft(along/(0.7f*tie))) : near)*off;
    }
    q[k]=float4(seat.place.xyz+sum,4e-5f); l[k]=seat.place.w/float(n-1);
  }
  if(tie>0) { even(q,l,n,to+h*n); return; }
  if(s.a.z>0) within(q,l,n);
  settle(q,l,n,to+h*n);
}

kernel void clump(constant Numbers& s [[buffer(0)]], device const float4* from [[buffer(1)]], device float4* to [[buffer(2)]],
                  device const Seat* seats [[buffer(3)]], device const float* masks [[buffer(4)]], constant float* along [[buffer(5)]], device const uint* groups [[buffer(6)]],
                  uint h [[thread_position_in_grid]]) {
  uint n=s.points; float4 p[MOST]; float l[MOST];
  take(from+h*n,n,p,l);
  if(share(scramble(h,s.seed))<s.a.w) { for(uint k=0;k<n;k++) to[h*n+k]=p[k]; return; }
  device const float4* middle=from+groups[h]*n;
  float free=seats[h].weights.w, held=free>0 ? min(free/max(seats[h].place.w,1e-6f),1.0f) : 0, start=held+(1-held)*s.a.y, tied=min(seats[h].normal.w/max(seats[h].place.w,1e-6f),1.0f);
  for(uint k=1;k<n;k++) {
    float x=float(k)/float(n-1), t=saturate((x-start)/max(1-start,0.001f));
    float combed=x<tied ? s.b.y*soft(x/(0.2f*tied))*soft((tied-x)/(0.25f*tied)) : 0;
    float pull=max(t>0 ? s.a.x*pow(t,s.a.z) : 0.0f,combed)*masks[h]*along[k];
    p[k].xyz+=pull*(middle[k].xyz-p[k].xyz);
  }
  if(s.b.x>0) within(p,l,n);
  settle(p,l,n,to+h*n);
}

kernel void wave(constant Numbers& s [[buffer(0)]], device const float4* from [[buffer(1)]], device float4* to [[buffer(2)]],
                 device const Seat* seats [[buffer(3)]], device const float* masks [[buffer(4)]], constant float* along [[buffer(5)]],
                 device const uint* groups [[buffer(6)]], uint h [[thread_position_in_grid]]) {
  uint n=s.points; float4 p[MOST], q[MOST]; float l[MOST];
  take(from+h*n,n,p,l);
  uint key=scramble(groups[h],s.seed); float3 r=three(key);
  // Locks side by side swing together, and Vary puts them out of step.
  float phase=s.b.y*share(scramble(key,7));
  float turns=1/(s.a.x*(1+0.5f*s.b.y*r.x)), height=s.a.y*(1-0.5f*s.b.y*(1+r.y))*masks[h], x=-seats[h].weights.w;
  // Half of the locks turn the other way, or spirals would all lean to one side.
  float hand=r.z<0 ? -1 : 1;
  float3 out=seats[h].normal.xyz;
  q[0]=p[0];
  for(uint k=1;k<n;k++) {
    x+=l[k-1];
    float3 t=unit(p[min(k+1,n-1)].xyz-p[k-1].xyz,float3(0,-1,0)), flat=out-dot(out,t)*t;
    if(length(flat)>1e-4f) out=normalize(flat);
    float angle=2*M_PI_F*(x*turns+phase), much=height*soft((x-s.a.z)/max(s.a.w,1e-4f))*along[k];
    q[k]=float4(p[k].xyz+much*(sin(angle)*cross(t,out)+hand*s.b.x*cos(angle)*out),p[k].w);
  }
  settle(q,l,n,to+h*n);
}

/// Nothing sticks out from under the band around tied hair.
static float loose(float free, float x) { return free>0 ? soft(abs(x-free)/0.025f) : 1; }

kernel void frizz(constant Numbers& s [[buffer(0)]], device const float4* from [[buffer(1)]], device float4* to [[buffer(2)]],
                  device const Seat* seats [[buffer(3)]], device const float* masks [[buffer(4)]], constant float* along [[buffer(5)]], uint h [[thread_position_in_grid]]) {
  uint n=s.points; float4 p[MOST]; float l[MOST];
  take(from+h*n,n,p,l);
  uint key=scramble(h,s.seed); float x=0;
  for(uint k=1;k<n;k++) {
    x+=l[k-1];
    p[k].xyz+=s.a.x*soft((x-s.a.z)/0.02f)*masks[h]*along[k]*loose(seats[h].weights.w,x)*wander(key,x/max(s.a.y,2*l[k-1]));
  }
  settle(p,l,n,to+h*n);
}

kernel void strays(constant Numbers& s [[buffer(0)]], device const float4* from [[buffer(1)]], device float4* to [[buffer(2)]],
                   device const Seat* seats [[buffer(3)]], device const float* masks [[buffer(4)]], constant float* along [[buffer(5)]],
                   uint h [[thread_position_in_grid]]) {
  uint n=s.points; float4 p[MOST]; float l[MOST];
  float whole=take(from+h*n,n,p,l), x=0;
  uint key=scramble(h,s.seed), other=scramble(key,3);
  if(share(key)>=s.a.x*masks[h]) { for(uint k=0;k<n;k++) to[h*n+k]=p[k]; return; }
  for(uint k=1;k<n;k++) {
    x+=l[k-1];
    p[k].xyz+=s.a.y*sqrt(x/max(whole,1e-6f))*along[k]*loose(seats[h].weights.w,x)*(wander(other,x/s.a.z)+0.5f*seats[h].normal.xyz);
  }
  settle(p,l,n,to+h*n);
}

kernel void trim(constant Numbers& s [[buffer(0)]], device const float4* from [[buffer(1)]], device float4* to [[buffer(2)]],
                 device const float* masks [[buffer(4)]], uint h [[thread_position_in_grid]]) {
  uint n=s.points; float4 p[MOST]; float l[MOST];
  float whole=take(from+h*n,n,p,l), most=min(whole,s.a.x);
  if(s.b.y>0) {
    float x=0;
    for(uint k=0;k<n;k++) {
      if(k>0) x+=l[k-1];
      if(p[k].y>=s.b.x) continue;
      // What grows lower than the cut stays as stubble.
      most=min(most,k==0 ? 0.01f : max(0.01f,x-l[k-1]*(s.b.x-p[k].y)/max(p[k-1].y-p[k].y,1e-6f)));
      break;
    }
  }
  float left=most*(1-s.a.y*share(scramble(h,s.seed)));
  float scale=whole>0 ? 1+masks[h]*(left/whole-1) : 1;
  for(uint k=0;k+1<n;k++) l[k]*=scale;
  settle(p,l,n,to+h*n);
}

kernel void thickness(constant Numbers& s [[buffer(0)]], device const float4* from [[buffer(1)]], device float4* to [[buffer(2)]],
                      uint h [[thread_position_in_grid]]) {
  uint n=s.points;
  for(uint k=0;k<n;k++) {
    float t=saturate((float(k)/float(n-1)-s.a.z)/max(1-s.a.z,0.001f));
    to[h*n+k]=float4(from[h*n+k].xyz,s.a.x+t*(s.a.y-s.a.x));
  }
}

/// How far a place is outside of the body, and in xyz the way out. `HairBody.sample` is the same.
static float4 outside(float3 p, constant Body& body, device const float* all) {
  float cell=body.origin.w; float3 at=(p-body.origin.xyz)/cell, most=float3(body.count.xyz-1), near=clamp(at,0.0f,most);
  float3 low=min(floor(near),most-1), f=near-low;
  int y=body.count.x, z=body.count.x*body.count.y, i=int(low.x)+y*int(low.y)+z*int(low.z);
  float4 a=float4(all[i],all[i+y],all[i+z],all[i+y+z]), across=float4(all[i+1],all[i+y+1],all[i+z+1],all[i+y+z+1])-a, c=a+f.x*across;
  float2 up=c.yw-c.xz, d=c.xz+f.y*up;
  float4 w=float4((1-f.y)*(1-f.z),f.y*(1-f.z),(1-f.y)*f.z,f.y*f.z);
  return float4(float3(dot(across,w),up.x+f.z*(up.y-up.x),d.y-d.x)/cell,d.x+f.z*(d.y-d.x)+cell*distance(at,near));
}

/// Keeps hair out of the body, and writes it as a renderer takes it: with one more point before the root and after the tip.
kernel void finish(constant Numbers& s [[buffer(0)]], device const float4* from [[buffer(1)]], device float4* to [[buffer(2)]],
                   constant Body& body [[buffer(8)]], device const float* distances [[buffer(9)]], uint h [[thread_position_in_grid]]) {
  uint n=s.points; float4 p[MOST], q[MOST]; float l[MOST];
  take(from+h*n,n,p,l);
  if(body.count.w>0) for(uint round=0;round<3;round++) {
    float x=0;
    for(uint k=1;k<n;k++) {
      x+=l[k-1];
      float4 near=outside(p[k].xyz,body,distances); float want=min(0.0005f,0.1f*x);
      if(near.w<want) p[k].xyz+=(want-near.w)*unit(near.xyz,float3(0,1,0));
    }
    if(round<2) { settle(p,l,n,(thread float4*)q); for(uint k=0;k<n;k++) p[k]=q[k]; }
  }
  device float4* out=to+h*(n+2);
  out[0]=float4(2*p[0].xyz-p[1].xyz,p[0].w);
  for(uint k=0;k<n;k++) out[k+1]=p[k];
  out[n+1]=float4(2*p[n-1].xyz-p[n-2].xyz,p[n-1].w);
}

/// A hair's root among the points of the skin that were given, and how much of the second and third.
struct Hold { uint a, b, c; float u, v; };
/// How a guide's root turned and moved: three rows.
struct Turn { float4 x, y, z; };

/// Takes hair along with its skin, as the guides around each hair went. Their turns begin at `guidePoints`; before them are those of what is tied together.
kernel void follow(constant Numbers& s [[buffer(0)]], device const float4* from [[buffer(1)]], device float4* to [[buffer(2)]],
                   device const Seat* seats [[buffer(3)]], device const Turn* turns [[buffer(4)]], device const Hold* holds [[buffer(5)]],
                   device const packed_float3* skin [[buffer(6)]], uint h [[thread_position_in_grid]]) {
  uint n=s.points+2; Seat seat=seats[h]; Hold hold=holds[h];
  float4 x=0, y=0, z=0;
  for(uint e=0;e<3;e++) if(seat.weights[e]>0) {
    Turn t=turns[s.guidePoints+seat.guides[e]]; float w=seat.weights[e];
    x+=w*t.x; y+=w*t.y; z+=w*t.z;
  }
  float3 a=skin[hold.a], b=skin[hold.b], c=skin[hold.c], root=a+hold.u*(b-a)+hold.v*(c-a);
  float4 old=float4(from[h*n+1].xyz,1);
  float3 off=root-float3(dot(x,old),dot(y,old),dot(z,old));
  float tie=seat.normal.w, way=0; Turn held=turns[seat.guides.w>0 ? seat.guides.w-1 : seat.guides.x];
  for(uint k=0;k<n;k++) {
    float4 p=from[h*n+k], q=float4(p.xyz,1);
    float3 there=float3(dot(x,q),dot(y,q),dot(z,q))+off;
    if(k>1) way+=distance(p.xyz,from[h*n+k-1].xyz);
    if(tie!=0) there+=(tie<0 ? 1 : soft(way/tie))*(float3(dot(held.x,q),dot(held.y,q),dot(held.z,q))-there);
    to[h*n+k]=float4(there,p.w);
  }
}
