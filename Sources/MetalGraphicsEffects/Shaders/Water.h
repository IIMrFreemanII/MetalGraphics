#pragma once
#include "Air.h"
// What the shaders of water share. Places are in cells from the lowest corner of the grid, speeds in cells a step, and pressure is what it changes the speed by from one cell to the next.
// Cells outside of the room for water are part of the grid, one at least on every side, and never count as wet, so that every cell with water in it has neighbours.
namespace water {
using namespace air;
constant int SIDE=8, CELLS=512;
struct Tank {
  float4 box;    // the lowest corner of the grid, and the side of a cell in w, in metres
  int4 cells;    // of the grid, and which sides of the room are closed, as in AirSides
  int4 blocks;   // of 8 cells a side, and how many there are
  int4 room;     // the cell after the last one of the room for water, which begins at 1; in w a bit for each solid that has a mass and floats
  float4 pull;   // what gravity gives in a step; and the length of the step in seconds
  float4 keep;   // the part of its own speed that a particle keeps, how much of what is too full or too empty is put right in a step, the most cells it goes, and the most of a cell that is taken for too much
  uint4 count;   // how many particles are new in this step, over how many places of the list of blocks the passes go, and how many blocks and particles that is in 64s
};
// Counted by the GPU: how many particles there are, how many blocks have some in them or beside them, and how many particles were found in the room.
// And how many balls of spray and foam are new, and the place in their ring for the next one.
constant uint HERE=0, LIVE=1, FOUND=2, BORN=3, NEXT=4;
struct Bend { half4 x,y,z; };                      // how the speed changes along each axis, for each of its three parts
struct Jet { float4 place,way; uint4 which; };     // the middle of its mouth and its radius; its speed; the first of its particles among the new ones, how many, and the number of the first
struct Mover { float4 speed,spin,place; };         // of a solid
struct Load { float4 mass,x,y,z; uint4 which; };   // 1 over the mass, and 1 over the inertia; which solid it is, and the first of its blocks and how many
struct Level { int4 cells,above; int4 how; };      // of a level and of the next coarser one, each with its first place in w; cells of a block on a side or 0 for all, whose turn it is

// A particle in a picture: its place in 2048ths of a cell, 21 bits for each axis, and its speed in m/s. The last bit of the place is set for one that has left the room.
struct Packed { uint2 place; half4 way; };
static inline Packed pack(float3 p,float4 v) {
  uint3 k=uint3(clamp(p,0.f,1023.9995f)*2048.0f);
  return {uint2(k.x|(k.y<<21),(k.y>>11)|(k.z<<10)|(p.x<0 ? 1u<<31 : 0)),half4(v)};
}
static inline bool isGone(Packed q) { return q.place.y>>31; }
static inline float3 placeOf(Packed q) { return float3(uint3(q.place.x&0x1fffff,(q.place.x>>21)|((q.place.y&0x3ff)<<11),(q.place.y>>10)&0x1fffff))*(1.0f/2048.0f); }

// Spray, foam and bubbles.
struct Froth {
  float4 rates;  // how many a particle gives in a step where all is wild, of the air that it catches and of what is torn off it; how long they last in seconds; their mean radius in cells
  float4 cuts;   // from what speed against the water around it a particle catches air, and how much more is wild; the squares of the speeds from which and at which a crest is torn to spray
  float4 wind;   // in cells a step; and how much of its speed against the air a ball with a radius of one cell loses for each cell that it goes
  float4 rise;   // of a bubble, in cells a step; and which step it is
  uint4 count;   // how many balls there is room for, how many may be new in a step, and over how many groups of 64 particles the passes go
};
constant int SPRAY=0, FOAM=1, BUBBLE=2;
struct Bead { float4 place,way; };                 // seconds that are left to it in w, 0 for none; its radius in cells in w, and which kind it is before the point
static inline float radiusOf(Bead b) { return b.way.w-floor(b.way.w); }
// One in a picture: the place as for a particle, the speed in m/s, then two bits for the kind and 14 for the radius in 65536ths of a cell.
static inline uint4 pack(Bead b,float rate) {
  Packed q=pack(b.place.xyz,float4(b.way.xyz*rate,0));
  if(b.place.w<=0) q.place.y|=1u<<31;
  uint x=as_type<ushort>(q.way.x), y=as_type<ushort>(q.way.y), z=as_type<ushort>(q.way.z);
  return uint4(q.place,x|(y<<16),z|(uint(b.way.w)<<30)|(min(uint(radiusOf(b)*65536),16383u)<<16));
}
// What a step tells of them, in whole numbers.
constant uint CAUGHT=0, WILD=1, HITS=2, FAST=3, LARGE=4, KINDS=5, LAID=8;

constant uint WALL=254, NOBODY=255;

static inline int at(int3 c,int4 n) { return c.x+n.x*(c.y+n.y*c.z); }
static inline int3 blockAt(uint b,constant Tank& t) { int k=int(b); return int3(k%t.blocks.x,k/t.blocks.x%t.blocks.y,k/(t.blocks.x*t.blocks.y)); }
static inline uint blockOf(int3 c,constant Tank& t) { int3 b=c/SIDE; return uint(b.x+t.blocks.x*(b.y+t.blocks.y*b.z)); }
static inline float3 goes(Mover m,float3 p) { return m.speed.xyz+cross(m.spin.xyz,p-m.place.xyz); }
static inline uint owner(uint whose,int a) { return (whose>>(8*a))&255; }
// A cell around the room for water.
static inline bool isOut(int3 c,constant Tank& t) { return any(c<1) || any(c>=t.room.xyz); }
static inline bool isIn(float3 p,constant Tank& t) { return all(p>=1) && all(p<float3(t.room.xyz)); }
}
// For every cell of the blocks in the list.
#define TANK constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device const uint* list [[buffer(2)]]
#define CELL uint slot=g.z/8; if(slot>=state[LIVE]) return; uint block=list[slot]; int3 c=blockAt(block,t)*SIDE+int3(int(g.x),int(g.y),int(g.z%8)); int i=at(c,t.cells);
