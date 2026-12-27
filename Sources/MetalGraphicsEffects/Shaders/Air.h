#pragma once
#include <metal_stdlib>
using namespace metal;
// What the shaders of the air share: how a step is told, and what a place in the air and in a solid thing is like.
namespace air {
constant int BLOCK=32;
typedef texture3d<float,access::sample> In;
typedef texture3d<half,access::write> Out;
typedef texture3d<float,access::read_write> Both;

struct Step {
  float4 box;    // the lowest corner, and the side of a cell in w
  int4 cells;    // of the box, and which of its sides are closed, as in AirSides
  float4 wind;   // and the length of the step in w
  float4 push;   // turbulence in m/s², 1 / its size, swirl, and the time
  float4 keep;   // what is left of heat and of smoke after a step, the speed below which air counts as still, and the same for smoke
  uint4 count;   // of the steps so far, and over how many cells smoke is shown thinner before an open side
  float4 fuel;   // what a gram of it gives: warmth to a cubic metre, grams of oxygen it takes, grams of soot, and megawatts when it burns in a step
  float4 fire;   // how much of the fuel burns in a step in still air, above how many kelvins, what is left of the warmth, and how hot its flame gets at
                 // most, 0 without fire
  float4 glow;   // the warmth that gas of 1000 kelvins radiates in a step, the grams of glowing soot for each megawatt that burns, and how many cells
                 // smoke sinks in a step
};
// `at` is the lowest cell and the place in the pressure. `of` is the place among those with weights or -1, then a bit for each obstacle
// and for each source that is near, and 1 more than the place among those with skin that burns, or 0.
struct Block { int4 at; int4 of; };
// The kind in place.w: 0 ball, 1 box, 2 capsule, 3 cylinder, 4 any other form; its reach in size.w. Then for a form the first place of its field and the metres from one
// to the next, the last place, and how many there are, all seen from its middle.
struct Solid { float4 place,turn,size,speed,spin,low,high,many; texture3d<float> field; };
struct Source { Solid shape; float4 gives,burns; };   // soot and warmth of a step where it is full, and how uneven; fuel of a step, whether it is lit, how fast it is thrown apart, and which way each lump goes
// For each place in the pressure: its 27 neighbours, itself among them, then where its weights are.
constant uint OPEN=0xffffffff, HELD=1u<<28, PLACE=HELD-1;
struct Near { uint of[27]; int weights; };

constexpr sampler LINEAR(filter::linear,address::clamp_to_zero,coord::normalized);
constexpr sampler NOISE(filter::linear,address::repeat,coord::normalized);
constexpr sampler EDGE(filter::linear,address::clamp_to_edge,coord::normalized);

// Where a closed side keeps a place from going beyond the middle of the last cell.
struct Room { float3 low,high,texel; };
static inline uint3 sizeOf(In t) { return uint3(t.get_width(),t.get_height(),t.get_depth()); }
static inline Room room(constant Step& u,In t) {
  int s=u.cells.w;
  return {select(float3(-1e6),float3(0.5f),bool3(s&1,s&4,s&16)),select(float3(1e6),float3(u.cells.xyz)-0.5f,bool3(s&2,s&8,s&32)),1/float3(sizeOf(t))};
}
// The speed along one axis at `p`, in cells from the corner of the box.
static inline float along(In v,Room r,float3 p,int a) {
  float3 q=clamp(p,r.low,r.high);
  q[a]=p[a]+0.5f;
  return v.sample(LINEAR,q*r.texel)[a];
}
static inline float3 speed(In v,Room r,float3 p) { return float3(along(v,r,p,0),along(v,r,p,1),along(v,r,p,2)); }
// Where the air at `p` was, `time` steps earlier.
static inline float3 back(In v,Room r,float3 p,float time,constant Step& u) {
  float k=time*u.wind.w/u.box.w;
  float3 there=p-0.5f*k*(speed(v,r,p)+u.wind.xyz);
  return clamp(p-k*(speed(v,r,there)+u.wind.xyz),r.low-0.5f,r.high+0.5f);
}

// The textures keep 11 bits of a number, and a write to one cuts off the rest. That would wear down everything that moves, step by step, and a small
// change would never get through. So a number goes up or down by chance, more often to the nearer side, and comes out right on average. Chance is the
// same each time.
static inline uint mixed(uint3 p) { uint h=p.x*0x9E3779B1u^p.y*0x85EBCA77u^p.z*0xC2B2AE3Du; h^=h>>15; h*=0x2C1B3C6Du; h^=h>>12; h*=0x297A2D39u; return h^(h>>15); }
static inline half4 kept(float4 x,int3 at,uint pass,constant Step& u) {
  uint h=mixed(uint3(at)+uint3(0,0,4096*(pass+8*(u.count.x&1023))));
  float4 chance=(float4((uint4(h)>>uint4(0,8,16,24))&255)+0.5f)/256-0.5f;
  // One step of the last of the bits.
  float4 bit=as_type<float4>(as_type<uint4>(x)&0x7f800000u)*0x1p-10f;
  return half4(x+chance*bit);
}

// Kelvins, and grams in a cubic metre, of the air around.
constant float AROUND=293, AIR=1204;
// Hot gas takes more heat for each kelvin: this part more for each kelvin that it is hotter.
constant float MORE=1.3e-4f;

// Water in the air. Its grid has cells of `cells.w` of the air's a side, from the cell `low` on, and none at all where there is no water. Each has four whole numbers: the part of it that is
// water, in millionths; the grams of steam in a cubic metre that wet skin gave in this step, in 10,000ths; the most water that is just above it or beside it, which
// runs down and around what it falls on; and one to work that out with.
struct Wet { int4 low,cells; float4 box,each; };   // the corner of the water's own room and its cell, in metres; and the part of a cell of this grid that a particle fills
constant float DROPS=1e6f;
static inline int wetCell(int3 c,constant Wet& w) {
  int3 k=c-w.low.xyz;
  if(w.cells.x<=0 || any(k<0)) return -1;
  k/=w.cells.w;
  return any(k>=w.cells.xyz) ? -1 : 4*(k.x+w.cells.x*(k.y+w.cells.y*k.z));
}
// How many kelvins gas is hotter than the air around, from its warmth.
static inline float hotter(float x) {
  x=max(x,0.f);
  float b=AROUND-x;
  return 2*x*AROUND/(b+sqrt(b*b+4*AROUND*AROUND*MORE*x));
}
// With fire, `props` has for each cell: how much its gas swells in the step, the megawatts that burn in a cubic metre, how much lighter than the
// air around it is as a part of 1, and its temperature in kelvins.
static inline float lighterOn(In props,int3 at,int a,constant Step& u) {
  int3 to=at;
  to[a]=max(at[a]-1,0);
  float d=props.read(uint3(at)).z;
  return 0.5f*(d+(at[a]>=u.cells[a] ? 0 : props.read(uint3(to)).z));
}

#define EVERY device const Block* blocks [[buffer(1)]],constant Step& u [[buffer(0)]],uint3 g [[thread_position_in_grid]]
static inline int3 cellOf(device const Block* blocks,uint3 g) { return blocks[g.z/BLOCK].at.xyz+int3(g.x,g.y,g.z%BLOCK); }

// How far `p` is outside of a shape, in metres. Below 0 inside.
static inline float3 turned(float4 q,float3 v) { return v+2*cross(q.xyz,cross(q.xyz,v)+q.w*v); }
static inline float outside(Solid s,float3 p) {
  float3 q=turned(float4(-s.turn.xyz,s.turn.w),p-s.place.xyz);
  if(s.place.w==0) return length(q)-s.size.x;
  if(s.place.w==1) { float3 d=abs(q)-s.size.xyz; return length(max(d,0.f))+min(max3(d.x,d.y,d.z),0.f); }
  if(s.place.w==2) { q.y-=clamp(q.y,-s.size.y,s.size.y); return length(q)-s.size.x; }
  if(s.place.w==4) {
    float3 near=clamp(q,s.low.xyz,s.high.xyz);
    return s.field.sample(EDGE,((near-s.low.xyz)/s.low.w+0.5f)/s.many.xyz,level(0)).x+length(q-near);
  }
  float2 d=float2(length(q.xz)-s.size.x,abs(q.y)-s.size.y);
  return length(max(d,0.f))+min(max(d.x,d.y),0.f);
}
// How far the nearest obstacle is from a place, and how fast it goes there, seen from the wind.
struct Met { float away; float3 speed; };
static inline Met meet(device const Solid* solids,uint bits,float3 p,constant Step& u) {
  Met m={INFINITY,0};
  for(;bits;bits&=bits-1) {
    Solid s=solids[ctz(bits)];
    float d=outside(s,p);
    if(d<m.away) m={d,s.speed.xyz+cross(s.spin.xyz,p-s.place.xyz)-u.wind.xyz};
  }
  return m;
}
static inline float3 placeOf(int3 at,float3 within,constant Step& u) { return u.box.xyz+u.box.w*(float3(at)+within); }
static inline float3 onSide(int a,float k) { float3 in=0.5f; in[a]=k; return in; }
// How much more light gas of so many kelvins gives off than the air around takes back, over what it would give off at 1000 kelvins.
static inline float glows(float kelvins) {
  float k=kelvins/1000;
  return max(k*k*k*k-0.0074f,0.f);
}
// So many bits after the first of a number are kept. What a picture leaves out nobody sees, and without it the picture packs well.
static inline float rounded(float x,uint bits) {
  uint last=1u<<(23-bits);
  return as_type<float>((as_type<uint>(x)+last/2)&~(last-1));
}
}
