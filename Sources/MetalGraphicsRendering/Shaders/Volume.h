#pragma once
#include <metal_stdlib>
using namespace metal;

// Smoke that the air carries, as `AirVolume` holds it: a box along the axes of the world, whose cells lie in bricks of 32 a side with one
// more all around. `pages` says which brick a block of the box has, from 1, or 0 for none. `most` says how dense it is at most, for each
// 8 cells and one more around them, which is what lets a ray pass empty air and meet the rest by chance without being wrong.
namespace studio {
// Set for a scene with such smoke.
constant bool AIRY [[function_constant(5)]];
// How often light may be thrown about in smoke before a path counts what is left as gone out of it.
constant uint CLOUD_BOUNCES = 256;

// box: its lowest corner, and how many cells a metre has. look: the part of the light that a grain throws back, and how much light a gram
// in a cubic metre takes away on a metre. cells: w is how many lie along a texel of `thin` and `lit`. size: 1 over the bricks' texels.
// `thin` is how much light smoke takes away on a metre, in ever larger texels, and `lit` how bright the light is there on average from all
// sides. Only the viewport has those two.
struct Volume {
 float4 box,look; uint4 cells; float4 size;
 texture3d<float> bricks; texture3d<ushort> pages; texture3d<float> most,thin,lit;
};
constexpr sampler BRICKS(filter::linear,address::clamp_to_edge);
constexpr sampler AROUND(filter::linear,mip_filter::linear,address::clamp_to_zero);

static float random(thread uint& seed);

// Grams in a cubic metre, `p` cells from the lowest corner.
static float dense(device const Volume& v,float3 p) {
 int3 b=int3(floor(p/32));
 if(any(b<0) || any(b>=int3(v.cells.xyz/32))) return 0;
 uint page=v.pages.read(uint3(b)).x;
 if(!page) return 0;
 page--;
 float3 at=34*float3(page%8,page/8%8,page/64)+1+p-32*float3(b);
 return max(v.bricks.sample(BRICKS,at*v.size.xyz,level(0)).x,0.f);
}

// 1/v, and something large where a part of `v` is nothing: fast maths may take an infinity for anything.
static float3 over(float3 v) { return 1/select(v,select(float3(-1e-7f),float3(1e-7f),v>=0),abs(v)<1e-7f); }

// The way of a ray through the groups of 8 cells. Lengths along the ray are metres.
struct Wade { float3 p,e,next,each; int3 at,way,ends; float t,far; };
static bool wade(thread Wade& w,device const Volume& v,float3 o,float3 d,float far) {
 w.p=(o-v.box.xyz)*v.box.w;
 w.e=d*v.box.w;
 float3 inv=over(w.e);
 float3 a=-w.p*inv, b=(float3(v.cells.xyz)-w.p)*inv, lo=min(a,b), hi=max(a,b);
 w.t=max(max3(lo.x,lo.y,lo.z),0.f);
 w.far=min(far,min3(hi.x,hi.y,hi.z));
 if(!(w.t<w.far)) return false;
 w.ends=int3(v.cells.xyz/8);
 w.at=clamp(int3(floor((w.p+w.e*w.t)/8)),int3(0),w.ends-1);
 w.way=select(int3(-1),int3(1),inv>0);
 w.each=8*abs(inv);
 w.next=(8*float3(w.at+select(int3(0),int3(1),inv>0))-w.p)*inv;
 return true;
}
// Where the ray leaves the group that it is in.
static float leaves(thread const Wade& w) { return min(min3(w.next.x,w.next.y,w.next.z),w.far); }
static bool onward(thread Wade& w) {
 uint axis=w.next.x<w.next.y ? (w.next.x<w.next.z ? 0 : 2) : (w.next.y<w.next.z ? 1 : 2);
 w.t=max(w.t,w.next[axis]);
 w.at[axis]+=w.way[axis];
 w.next[axis]+=w.each[axis];
 return w.t<w.far && w.at[axis]>=0 && w.at[axis]<w.ends[axis];
}

static float chance(thread uint& seed) { return -log(max(1-random(seed),1e-7f)); }

// Where light that goes along a ray meets a grain, by chance: the volume and the place, or -1 when it gets through. Grains that are not
// there make up for the smoke being thinner than the most of its group, so the steps need no size (delta tracking).
static int meets(device const Volume* volumes,uint count,float3 o,float3 d,float far,thread uint& seed,thread float& where) {
 int found=-1;
 where=far;
 for(uint i=0;i<count;i++) {
  device const Volume& v=volumes[i];
  Wade w;
  if(!wade(w,v,o,d,where)) continue;
  float depth=chance(seed);
  bool met=false;
  do {
   float k=v.most.read(uint3(w.at)).x*v.look.w, end=leaves(w), t=w.t;
   while(k>0 && t<end) {
    if((end-t)*k<=depth) { depth-=(end-t)*k; break; }
    t+=depth/k;
    depth=chance(seed);
    if(random(seed)*k<dense(v,w.p+w.e*t)*v.look.w) { met=true; where=t; break; }
   }
  } while(!met && onward(w));
  if(met) found=int(i);
 }
 return found;
}
// How much light gets through on a way, right on average (ratio tracking).
static float passes(device const Volume* volumes,uint count,float3 o,float3 d,float far,thread uint& seed) {
 float left=1;
 for(uint i=0;i<count;i++) {
  device const Volume& v=volumes[i];
  Wade w;
  if(!wade(w,v,o,d,far)) continue;
  float depth=chance(seed);
  do {
   float k=v.most.read(uint3(w.at)).x*v.look.w, end=leaves(w), t=w.t;
   while(k>0 && t<end) {
    if((end-t)*k<=depth) { depth-=(end-t)*k; break; }
    t+=depth/k;
    depth=chance(seed);
    left*=max(1-dense(v,w.p+w.e*t)*v.look.w/k,0.f);
    if(left<0.1f) { if(random(seed)<0.5f) return 0; left*=2; }
   }
  } while(onward(w));
 }
 return left;
}

// What the viewport sees of smoke on a ray: its light, and how much gets through of what is behind it.
struct Cloud { float3 light; float left; };
static void crosses(device const Volume& v,float3 o,float3 d,float far,float width,float spread,thread Cloud& c) {
 Wade w;
 if(!wade(w,v,o,d,far)) return;
 float3 whole=1/float3(v.cells.xyz);
 do {
  float end=leaves(w), room=end-w.t;
  if(room<=0 || v.most.read(uint3(w.at)).x<=0) continue;
  float n=ceil(room/max(1/v.box.w,width+spread*w.t)), step=room/n;
  for(float i=0.5f;i<n;i++) {
   float3 p=w.p+w.e*(w.t+i*step);
   float k=dense(v,p)*v.look.w;
   if(k<=0) continue;
   float kept=exp(-k*step);
   c.light+=c.left*(1-kept)*v.look.xyz*v.lit.sample(BRICKS,p*whole,level(0)).xyz;
   c.left*=kept;
  }
  if(c.left<0.002f) { c.left=0; return; }
 } while(onward(w));
}
// All of them, the nearest first.
static Cloud crosses(device const Volume* volumes,uint count,float3 o,float3 d,float far,float width,float spread) {
 Cloud c={float3(0),1};
 uint done=0;
 for(uint k=0;k<count;k++) {
  float nearest=INFINITY;
  uint next=count;
  for(uint i=0;i<count;i++) {
   if(done>>i&1) continue;
   float3 inv=over(d), a=(volumes[i].box.xyz-o)*inv, b=a+float3(volumes[i].cells.xyz)/volumes[i].box.w*inv, lo=min(a,b);
   float t=max3(lo.x,lo.y,lo.z);
   if(next==count || t<nearest) { nearest=t; next=i; }
  }
  done|=1u<<next;
  crosses(volumes[next],o,d,far,width,spread,c);
  if(c.left<=0) break;
 }
 return c;
}
// How much light gets through on a way, as the viewport works it out: in texels as large as its steps. These are even, or with `grows` (how
// many texels the first is) ever longer, for a way that begins in the smoke.
static float veil(device const Volume* volumes,uint count,float3 o,float3 d,float far,float grows=0) {
 float sum=0;
 for(uint i=0;i<count;i++) {
  device const Volume& v=volumes[i];
  Wade w;
  if(!wade(w,v,o,d,far)) continue;
  float texel=float(v.cells.w)/v.box.w, step=grows>0 ? grows*texel : max(1.5f*texel,(w.far-w.t)/20);
  float3 whole=1/float3(v.cells.xyz);
  for(float t=w.t;t<w.far;) {
   // The last step is as much shorter as there is less way left, so that nothing jumps where the number of steps does.
   float part=min(step,w.far-t);
   sum+=part*v.thin.sample(AROUND,(w.p+w.e*(t+0.5f*part))*whole,level(log2(max(step/texel,1.f)))).x;
   t+=part;
   if(grows>0) step*=1.3f;
  }
 }
 return exp(-sum);
}
}
