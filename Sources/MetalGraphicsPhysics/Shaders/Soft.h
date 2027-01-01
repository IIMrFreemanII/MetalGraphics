#pragma once
#include "Cloth.h"
// What the shaders of soft bodies share (Soft.metal). Metres, seconds, kilograms.
//
// A soft body is a cloth that is filled: its surface is one of the cloths (Cloth.h), after all that are not filled, and touches what these touch. But its points have no threads. They hang on the corners of
// boxes that lie in a lattice through all of it, the nodes, and go where these go; what pushes them pushes these.
//
// A fine step has four parts. What the boxes do to their nodes (`bodySoftCell`), while the surface goes along (`bodySoftFollow`). How fast the nodes would go by that and by what pulls at all alike
// (`bodySoftFree`), beside the threads of the cloths and all that touches between their points. What holds the points of the surface off things (`bodySoftHold`), beside the steps of the cloths' own. And how
// fast the nodes are with that, and where they go (`bodySoftNode`).
namespace softs {
using namespace cloths;
// What one body is made of. There is a row for each, and all of them again for ticks whose small steps are cut in 4 and in 16.
struct Flesh {
  float4 cut;     // 1 over four times how long a box is along each of its axes, 1/m; and how large it is, m³
  float4 edge;    // 1 over how long it is, 1/m
  float4 law;     // how hard it is to push askew and to squeeze, and how much stiffer it is at first, Pa; and what share of that it forgets in a fine step
  float4 inner;   // how hard the box is to bend and to twist in itself, Pa: with what, what that does across, twisted, and all corners against each other
};
struct Cell { uint who[8],mail[8]; float fill; uint body; };         // a box: its nodes, bit 0 for the farther ones along x, 1 along y, 2 along z; where what they get goes; and how much of it is filled
struct Laid { packed_float3 a,b,c,q1,q2,q3,q4; };                    // how a box is as the small step begins: its edges, each over how long it was made, and the four ways to be bent in itself
struct Node { float mass; uint first,many,pin,from,till; };          // its mass, below 0 when it is held; where what pulls at it begins, and how much that is; 1 more than the number of its pin; and which of the rows of `Carry` are its own
struct Carry { uint point; float by; };                              // a point of the surface, counted among those alone, and which share of what pushes that the node gets
struct Hung { uint4 who; float4 by; float mass; uint first,many; float deep; };   // a point of the surface: its nodes and their shares; what it weighs for whatever touches it, 0 when all of them are held; where the air's pushes on it are; and how far the body goes on behind it, m
// Where such a surface touches another one, a cloth or itself (Rubs.metal): a point and a triangle, or two edges. For a group of fine steps it is a plane that goes along with both.
//   who      the point and the triangle's corners, or two and two; with ROUND when one of both is only a cloth
//   by       the shares of the last three in how far they are apart, below 0 for the second; what is left for the first makes all four 0
//   out      from the second to the first
//   far      how far apart they would be, less the layer between them, if nothing had moved since the small step began. Those that were too near when they met may be that much nearer: that is in it
//   clings   what keeps the first from sliding over the second, in N·s for each fine step: the more the farther it slid, but no more than their friction bears
//   was      how hard it pushed at last, in N·s for a fine step
//   push, slows    as in a Meet
//   grip     their friction
//   of       where in `clung` it is kept what a point clings with when a group of fine steps ends, or NONE
//   near     how much too near they were when this was listed
struct Rub { uint4 who; packed_float3 by; float far; packed_float3 out; float near; packed_float3 clings; float was,push,slows,grip; uint of; };   // 80 B
// Behind what `Cloth.h` counts, and behind the sizes there.
constant uint RUBS_NEW=12, RUBS_NOW=13, OF_RUBS=6;
// For each point there are places for four bodies in `clung`, by the last bits of their number: with what each pushed and held it at last, and how hard at most an edge that ends in it was pushed, in N; and behind
// all four how near each is.
constant uint CLUNG=20, NEARNESS=16;

// From 0 to 1, by the bits of something that is never twice the same.
static inline float3 oddsOf(float3 of) {
  uint3 b=as_type<uint3>(of);
  uint x=shuffle(b.x^shuffle(b.y^shuffle(b.z+1))),y=shuffle(x+0x9e3779b9u),z=shuffle(y+0x9e3779b9u);
  return float3(uint3(x,y,z)>>8)*(1.0f/16777216);
}
// What a thing is pushed with, as `shove` in Cloth.metal has it.
static inline void tell(device atomic_int* pushes,uint slot,device const Lent& t,float3 arm,float3 J,float each,float3 of) {
  float3 by=oddsOf(of),turns=cross(arm,J);
  int3 q=int3(floor(clamp(J*(t.at.w*each),-2.6e8f,2.6e8f)+by)),r=int3(floor(clamp(turns*(t.light.w*each),-2.6e8f,2.6e8f)+by.yzx));
  for(uint k=0;k<3;k++) {
    if(q[k]!=0) atomic_fetch_add_explicit(pushes+8*slot+k,q[k],RELAXED);
    if(r[k]!=0) atomic_fetch_add_explicit(pushes+8*slot+4+k,r[k],RELAXED);
  }
}
}
