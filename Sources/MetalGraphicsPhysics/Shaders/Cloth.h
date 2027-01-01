#pragma once
#include "Bodies.h"
#define RELAXED memory_order_relaxed
// What the shaders of cloth share (Cloth.metal, ClothThings.metal, ClothSharp.metal). Metres, seconds, kilograms.
//
// A cloth is points with a mass and triangles whose threads pull at them. It goes in fine steps, each by the forces alone: some fifty of them lie in a small step of the solid bodies, between what
// pulls at these and what pushes them apart. While they last the bodies near it are lent to it: they go along with it, and what it did to them they take back with them. Where it comes near itself
// is looked for in every small step for patches of up to 16 triangles, then for their points, triangles and edges, and in every group of fine steps for those that touch. What touches is held apart
// by springs that work by where things are alone: so they give back no more than they took. Whether it went through itself all the same is counted when a tick ends (`bodyClothJudge`): such a tick
// is given again in steps that are four times finer, and then sixteen times.
//
// All cloths of a world lie one after the other, their triangles, points and edges numbered patch by patch.
namespace cloths {
using namespace bodies;
constant float CELL=64;             // a coarse place is a multiple of 1/64 m
constant int MIDDLE=0x80000;        // and so many are added to it, to keep it above 0 in 20 bits
constant uint EDGE=0x80000000u;     // in the first number of a pair: both are edges
constant uint ROUND=0x40000000u;    // and in that of a contact with a solid body: that is a ball or a capsule
constant uint MANY=4095;            // how many triangles a point has, in its row; above that 1 more than the number of its pin
constant float FIRM=0.1f;           // how stiff what touches is, as a share of what a fine step bears
constant float TAKES=0.4f;          // how much of how fast it comes nearer a contact takes in a fine step
constant float ROOM=0.6f;           // how much of both all contacts of a point may have together
constant float OUT=0.2f;            // how fast a thing pushes it out at most, m/s
constant float ALONG=0.1f;          // how near two places of a cloth may come: at most a layer, and this share of how far apart they were made
constant float EDGES=0.7f;          // edges are only kept so much of a layer apart: flat layers are held by their points
constant float HARD=2.5f;           // from a layer over so much on a contact gets no stiffer
constant float LEAST=0.0001f;       // what is looked for a little farther than a layer
constant float SOON=0.0005f;        // how far a point goes off its way in a small step while nothing hits it
constant float SLACK=2;             // how many times as far is allowed for
constant float OFF=1e-5f;           // what that is counted in, in the marks of a point
constant float AHEAD=1.2f;          // how much more than a small step is looked ahead
constant float STILL=0.1f;          // however still the air is, it slows as if it went so fast, m/s
constant float KEEPS=0.98f;         // how much of what it pushed with last a thing may push with again
constant float TURNS=0.7f;          // and how much of what is missing until it leaves as fast as OUT comes on top of that
constant float BETWEEN=0.5f;        // bodies are only kept so much of half a thickness off its edges and triangles: flat sides are held by its points
constant float EVER=0.2f;           // what a point carries makes it at most so much faster in a fine step, m/s: under a greater load it is heavier from the next small step on (`bodyClothBegin`)
constant uint EVERS=7;              // a point remembers that something pushed it, then that it has to be 2, 4, … 64 times as heavy: a bit for each, from bit 1 of its mark on
constant float LOANS=0.005f;        // but it never gets heavier by more than this share of the body that pushes it
constant uint WHILE=12;             // after so many ticks it is asked whether it still has to be so heavy
constant float FLAT=1.0472f;        // triangles that hang together and look no farther apart than this (60 degrees) do not meet
constant uint LEVELS_OF=3;          // how often a tick is given at most, each time four times finer

struct Sheets {
  uint4 count;      // points, triangles, patches and cloths
  uint4 room;       // for pairs of patches, for pairs, for contacts, and for the things near one patch
  uint4 things;     // bodies, how many points they hold, and how many nodes; and how often each small step is cut in four
  float4 step;      // how long a fine step is, the small step or the part of one that it is in, a group of them, and how far ahead things are looked for
  float4 unit;      // what is added up in whole numbers is counted in this: how fast a push makes a point, how fast it makes a thing; and 1 over both
  float4 pull;      // gravity, and how many seconds have passed when the tick begins
  uint4 soft;       // of what is filled (Soft.h): its nodes and boxes, the first point of its surfaces, and how many these have
};
struct Fabric {
  float stretch,shear,press,gives;    // N/m along its threads, and askew; how much of that when they are pushed together; how much stiffer they are at first
  float yields,ease,weight,air;       // what a thread pulls at most, as a share of its stiffness and of how long it is; what slows threads down, in seconds; kg/m²; N for each m² and (m/s)²
  float calm,grip,thick,layer;        // what slows bending down, in s² for each look at it; friction; half its thickness; how far its layers stay apart
  float unit,billow,also,light;       // what the numbers of its threads are counted in, 1/m; 1 over how large gusts are, 1/m; and for what is filled how much farther than its layer something is looked for near it, for it may be got into, and 1 over what it weighs, 1/kg
  float4 wind;                        // how fast the air goes, and what share of that comes in gusts
  uint4 groups;                       // its group, and with which it touches; and whether it is filled (Soft.h)
};
// Where a point is, from a coarse place that is kept in 60 bits, and how fast. So it is as exact far from the middle of the scene as near it.
struct State { packed_float3 at; uint low; packed_float3 v; uint high; };
struct Fine { packed_float3 d,v; };                     // how far a point went since the small step began, and how fast it is
struct Grain { float mass; uint of,first,many; };       // its mass, below 0 when it is held; its patch, with its cloth from bit 20 on; where what pulls at it begins, and how much that is. Behind the points a row for each that a body holds, with its number
struct Thread { uint who[3],mail[3],cut[2]; float area; uint cloth; };   // a triangle: its corners, where what they get goes; how they make the way along both threads, four times 16 bits; m²
struct Side { packed_float3 e1,e2; half4 like,air; };   // its sides as the small step begins, how long its threads were for a while, and how fast the air is there
struct Bend { uint next,count,who[6]; float by[6]; };   // what bends a point: the others in it with their shares, in a list of such rows
struct Crease { uint4 who; float4 by; };    // an edge that was not made flat: its ends and the corners across from it, and by how much each is pushed along the way between those of its two triangles, in N
// A point and a triangle or two edges: where the others are, seen from the first; how far they stay apart; kg/s for each m, and kg.
struct Meet { uint4 who; packed_float3 b,c,d; float layer,push,slows; };
// Where a solid body is between the points of a cloth. These stand before the others, in the same room.
//   who    a triangle, its corners so that it looks away from the body, over a corner of that or near the middle of a ball. Or an edge (EDGE), both its ends, across an edge of the body or near the line in the
//          middle of a capsule; and as two halves by how much each end of the body's edge moves on for each metre that the cloth is farther out. What is round has ROUND. Then which lent one, with the
//          friction from bit 16 on.
//   at     where its first corner is as the small step begins, seen from the place on the body.
//   e1…e3  both sides of the triangle; or the edge, and the ways that both faces look that meet in that of the body, or half of the capsule's line.
//   arm    the place on the body, from the middle of what moves it.
//   from, till   where the edge of the body begins and ends, seen from that place along the way across both faces' ways; or nothing and how thick a round one is.
//   was    how fast it made the cloth in the last fine step. Below 0 while it is not counted yet, when anything pushed its points in the last small step.
//   push, slows   kg/s for each m, and kg: 0 until it is counted (`ready`); from then on they only get less.
struct Held { uint4 who; packed_float3 at,e1,e2,e3,arm; float from,till,was,push,slows; };
struct Patch { uint tri,point,edge,counts,near[12]; };  // where its triangles, points and edges begin; how many, 8 bits each, and whether it may be flat; those after it that share a point with it
struct Box { float4 low,high,slow,fast,axis; };         // where a patch is, with how far its points go off their way, and its layer; how fast, with its cloth; the way that it looks, and how far its triangles look from that
struct Touch { packed_float3 way; float gap; packed_float3 arm; uint what; };   // where a point touches a thing: the way out and how far it is; from the middle of the thing; which lent one, and from bit 16 on the friction
// What is lent: where a thing is as the small step begins, with 1 over its mass, and how it is turned; how fast it is and spins; 1 over how hard it is to turn, with 1 over its mass times its size;
// how far it went, with 1 as soon as the cloth did anything to it, and how far it turned since; and what else makes it faster, by how much in a second. There is a row for each body, by its number.
struct Lent { float4 at,turn,v,spin,light,went,turned,push,twist; };
struct Pin { packed_float3 arm; uint body; };           // a point that a body holds: where on it, in its own axes

// What is counted besides `ctl`. How many there are now is what the next kernels go by. Behind all of it are the numbers of the bodies that are lent.
constant uint SIDES_NEW=0, PAIRS_NEW=1, MEETS_NEW=2, GROUP_NOW=3, SIDES_NOW=4, PAIRS_NOW=5, MEETS_NOW=6, CROSSED=7, LENT_NOW=8, THINGS_NOW=9, SHARPS_NEW=10, SHARPS_NOW=11, TALLIES=16;
// Which kernels are sent in sizes that are counted, four numbers each.
constant uint OF_SIDES=0, OF_PAIRED=1, OF_MEETS=2, OF_THREADS=3, OF_THINGS=4, OF_LENT=5, SIZES_OF=6;

static inline int3 coarseOf(uint low,uint high) { return int3(int(low&0xfffffu),int(low>>20|(high&0xffu)<<12),int(high>>8&0xfffffu))-MIDDLE; }
static inline float3 placeOf(State s) { return float3(coarseOf(s.low,s.high))/CELL+float3(s.at); }
// Where another point is, seen from this one.
static inline float3 seen(State me,State other) { return float3(coarseOf(other.low,other.high)-coarseOf(me.low,me.high))/CELL+(float3(other.at)-float3(me.at)); }
// The state of a point that went on by d.
static inline State gone(State s,float3 d,float3 v) {
  float3 p=float3(s.at)+d,shift=round(p*CELL);
  uint3 c=uint3(coarseOf(s.low,s.high)+int3(shift)+MIDDLE);
  s.at=packed_float3(p-shift/CELL);
  s.low=c.x|c.y<<20;
  s.high=c.y>>12|c.z<<8;
  s.v=packed_float3(v);
  return s;
}
static inline float4 cutOf(uint a,uint b,float unit) { return float4(float(int(a<<16)>>16),float(int(a)>>16),float(int(b<<16)>>16),float(int(b)>>16))*unit; }
static inline float offOf(uint mark) { return float(mark>>8&0xfffffu)*OFF; }
// How many contacts between points of the cloth would fit where so many with bodies stand.
static inline uint takenBy(uint held) { return (3*held+1)/2; }
// The greatest of what a point remembers, from 0 for nothing to EVERS, and in bit 3 whether it took half of that since it was last asked (`bodyClothStart`). A point gets heavy at once, but lighter only by
// half in a while, and only if it did not take that much in between: one that changed from one to the other and back while it swings would get faster and faster.
static inline uint everOf(uint mark) {
  uint k=EVERS,was=mark>>28&7;
  while(k>0 && (mark>>k&1)==0) k--;
  return max(k,was)|(k+1>=was ? 8u : mark>>28&8);
}
// By how many powers of 2 it is heavier than it is made: a row of a point has that in the upper 4 bits of `first`.
static inline uint heavyOf(uint ever) { return max(ever&7,1u)-1; }
static inline uint firstOf(uint first) { return first&0xfffffffu; }
static inline float halved(uint times) { return as_type<float>((127-times)<<23); }
// How far an arm goes when its body turned a little.
static inline float3 swung(float3 by,float3 arm) { return cross(by,arm+0.5f*cross(by,arm)); }
// How much faster a thing gets at a place, along n, by 1 N·s there.
static inline float lightOf(device const Lent& t,float3 arm,float3 n) { float3 c=turn(back(t.turn),cross(arm,n)); return t.at.w+dot(c,t.light.xyz*c); }

// The nearest place on a triangle with one corner at 0, as shares of its corners.
static inline float3 nearestOn(float3 p,float3 b,float3 c) {
  float d1=dot(b,p),d2=dot(c,p);
  if(d1<=0 && d2<=0) return float3(1,0,0);
  float d3=dot(b,p-b),d4=dot(c,p-b);
  if(d3>=0 && d4<=d3) return float3(0,1,0);
  float vc=d1*d4-d3*d2;
  if(vc<=0 && d1>=0 && d3<=0) { float t=d1/(d1-d3); return float3(1-t,t,0); }
  float d5=dot(b,p-c),d6=dot(c,p-c);
  if(d6>=0 && d5<=d6) return float3(0,0,1);
  float vb=d5*d2-d1*d6;
  if(vb<=0 && d2>=0 && d6<=0) { float t=d2/(d2-d6); return float3(1-t,0,t); }
  float va=d3*d6-d5*d4;
  if(va<=0 && d4-d3>=0 && d5-d6>=0) { float t=(d4-d3)/((d4-d3)+(d5-d6)); return float3(0,1-t,t); }
  float s=1/(va+vb+vc);
  return float3(va*s,vb*s,vc*s);
}
// Where p+su and q+tv come closest, r=p-q, their ends included.
static inline float2 nearestOf(float3 r,float3 u,float3 v) {
  float a=dot(u,u),e=dot(v,v),f=dot(v,r),c=dot(u,r),b=dot(u,v),d=a*e-b*b,s=d>1e-7f*a*e ? saturate((b*f-c*e)/d) : 0.5f,t=(b*s+f)/e;
  if(t<0) { t=0; s=saturate(-c/a); } else if(t>1) { t=1; s=saturate((b-c)/a); }
  return float2(s,t);
}
// The way from the second to the first where they are nearest, and the shares of the four points in it. The first point is at 0.
static inline float3 apart(bool areEdges,float3 b,float3 c,float3 d,thread float4& by) {
  if(areEdges) { float2 s=nearestOf(-c,b,d-c); by=float4(1-s.x,s.x,s.y-1,-s.y); }
  else { float3 s=nearestOn(-b,c-b,d-b); by=float4(1,-s); }
  return by.y*b+by.z*c+by.w*d;
}
}
