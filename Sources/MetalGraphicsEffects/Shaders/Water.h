#pragma once
#include "Air.h"
// What the shaders of water share. Places are in cells from the lowest corner of the grid, speeds in cells a step, and pressure is what it changes the speed by from one cell to the next.
// Cells outside of the room for water are part of the grid, one at least on every side, so that every cell with water in it has neighbours.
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
constant uint HERE=0, LIVE=1, FOUND=2;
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

constant uint WALL=254, NOBODY=255;

static inline int at(int3 c,int4 n) { return c.x+n.x*(c.y+n.y*c.z); }
static inline int3 blockAt(uint b,constant Tank& t) { int k=int(b); return int3(k%t.blocks.x,k/t.blocks.x%t.blocks.y,k/(t.blocks.x*t.blocks.y)); }
static inline uint blockOf(int3 c,constant Tank& t) { int3 b=c/SIDE; return uint(b.x+t.blocks.x*(b.y+t.blocks.y*b.z)); }
static inline float3 goes(Mover m,float3 p) { return m.speed.xyz+cross(m.spin.xyz,p-m.place.xyz); }
static inline uint owner(uint whose,int a) { return (whose>>(8*a))&255; }
static inline bool isIn(float3 p,constant Tank& t) { return all(p>=1) && all(p<float3(t.room.xyz)); }
}
// For every cell of the blocks in the list.
#define TANK constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device const uint* list [[buffer(2)]]
#define CELL uint slot=g.z/8; if(slot>=state[LIVE]) return; uint block=list[slot]; int3 c=blockAt(block,t)*SIDE+int3(int(g.x),int(g.y),int(g.z%8)); int i=at(c,t.cells);
