#pragma once
#include <metal_stdlib>
using namespace metal;
// What the shaders of solid bodies share. Metres, seconds, kilograms.
//
// A body is four rows of four numbers, and each row lies together for all bodies: its place with 1 over its mass, its turn, its speed with its friction, its spin with its bounce. What
// stands has 0 there for its mass, and so has what moves by itself. What a group or ties hold together has its own 1 over the mass below 0 and moves with the body that stands for all of it,
// its owner; where ties lead to something that stands or moves by itself that is the owner.
//
// The numbers that never change (`dims`) are four rows too: its size (radius and half the length, or half the sides) with 1 over its mass; 1 over how hard it is to turn around its own
// axes, with the farthest it reaches from its middle; where it lies in its owner, with the owner's number; how it is turned in it; and how hard it rolls, with the side of a cell of its grid,
// how far places on its surface are apart when it is met by those, and 1 more than its number among those that are tied, or 1 less than minus the node of one with joints that are solved
// at once (Links.metal). For an owner the third has how hard a hit it takes in m/s and what the group weighs. What ties hold (Ties.metal) also has there how its owner was turned at tick 0, in the fourth, and what loads on it are counted in, in the third and the first.
namespace bodies {
constant uint PLANE=0, BALL=1, CAPSULE=2, BOX=3, HULL=4, GROUP=5;
constant uint FIELD=6, MESH=7;    // as they are, with holes and hollows: what is loose by how far places are from its surface, what stands or moves by itself by its triangles
constant float NEAR=0.002f;       // what is this close touches
constant float SINK=0.0002f;      // how far things that rest lie in each other: so they do not lose touch
constant float TIPS=0.5f;         // how much faster one end of a rod that falls flat comes down once the other has hit, as a share of how fast that did
constant float FAR=1e30f;
constant uint NONE=0xffffffffu;
constant uint LAST=31;            // the colour of the pairs that found none, which one thread solves
constant uint PALE=63;            // no colour yet
constant uint BEHIND=62;          // a row that is solved together with the one before it
constant uint ROUNDS=2;           // how often a row goes over its points in a small step at most
constant float EVEN=0.1f;         // the second time only when a push changed by more than this share of the strongest
constant uint MORE_ROUNDS=16;     // how often at most where the points go along: from the third time on only while that
constant float SLOW=0.05f;        // still changes speeds by more than this, m/s

struct World {
  uint4 count;    // bodies, the first that stands for a group, planes, places in the table of cells (a power of two)
  uint4 room;     // for pairs and for rows; how many colours are sent; how many joints there are
  float4 pull;    // gravity in m/s², and the length of a small step in seconds
  float4 soft;    // how much of an overlap goes in a second, the shares of the mass and of the last push; how fast things are pushed apart at most
  float4 loose;   // the same for joints
  float4 grid;    // the side of a cell of the middle size, 1 over it, how many seconds what touches is looked for at once, and 0 when the points of a row stay where they were when it began
  uint4 pushes;   // how many bodies are pushed in this tick, which tick of its piece this is, how many small steps it has, and how many bodies move by themselves
  uint4 exact;    // room for the parts that pairs with holes and hollows are shared out in, and for what these find; which part of the tick this is, each with a look of its own at what touches, of how many
  float4 spring;  // what `soft` is made of when more than four points push the same way (`softened`): how far its spring turns in a small step, twice its damping; and what flat things lose by rocking
  uint4 ties;     // how many bodies are tied, how many ties there are, 256 times the number of this tick with how often it was given before because ties gave way in it, and how many bodies it begins with in another place or with others
  uint4 links;    // when all joints are solved at once (Links.metal): how many nodes there are, joints, and bodies with joints
};
// What is counted in a tick. All but the first begins at 0 every time.
constant uint HALT=0;             // why nothing goes on: then the bodies and the rows that the tick began with are as they were
constant uint PAIRS=1, ROWS=2, FRESH=3, DEEP=4, POINTS=5, KNOWN=6, SUNK=7, LEVELS=8, LEFT=9, COLOURS=10, ERROR=11, BOUNCES=12, PARTS=13, TOUCHES=14, LOOKS=15, TIGHT=16, SUDDEN=17, SIDES=18, NEARS=19, MEETS=20, THINGS=21, TANGLES=22, NUMBERS=24;
constant uint MORE_PAIRS=1, MORE_ROWS=2, MORE_COLOURS=4, BREAKS=8, LOST=16, MORE_PARTS=32, MORE_TOUCHES=64, OTHER_LOOKS=128, SNAPS=256, MORE_SIDES=512, MORE_NEARS=1024, MORE_MEETS=2048, MORE_THINGS=4096, TANGLED=8192;
// How a row or a joint is solved: what pushed before once more, with a push out of each other, without it, and what bounces.
constant uint REST=0, AGAIN=1, APART=2, BOUNCE=3;
// Which kernels are sent in sizes that are counted: for all pairs, all rows, the new rows, each colour, a second time for what bounces, and the parts of pairs that are shared out: when there are
// few each gets a group of its own, for the threads of a group wait for each other.
constant uint OF_PAIRS=0, OF_ROWS=1, OF_FRESH=2, OF_COLOURS=3, OF_BOUNCES=35, OF_PARTS=67, OF_MANY_PARTS=68, SIZES=69;
constant uint FEW_PARTS=8192;

// Two bodies that touch, in up to four points. Those that touch in more have a second row, and where something with hollows is touched from several sides there is one for each way that it
// pushes: these lie one behind the other, and are solved together. The next tick begins with it.
struct Row {
  uint4 code;     // the two that move, 16 bits each; the two that touch, the other way round in a second row; see below; and all pushes of the tick along the normal, in N·s
  float4 normal;  // from the second to the first, and the friction
  float4 push[4]; // along the surface, and along the normal, of one small step. What holds a round one back from rolling is the last: that has two points at most
};
// The third number of its code: how many points, which of them pushed in this tick, whether the row after it belongs to it, its colour, how its points go along, and how much it bounces in
// 65535ths. Where the points of a row go along these are 4095ths, and the last four bits have how much stiffer all points that push the same way would be than four.
static inline uint pointsOf(uint z) { return z&7; }
constant uint GOES_ON=128;
// Between two that ties held there is a little room when those gave way, as if their edges had crumbled: that share of how thin the thinner one is. Without it a piece that sits askew in its old
// place would push those around it apart for ever, with many times what it weighs.
constant float CRUMBLES=0.03f;
static inline float roomOf(uint i,uint j,uint n,device const float4* dims) {
  if(!(dims[4*n+i].w>0 && dims[4*n+j].w>0)) return 0;
  float3 a=dims[i].xyz,b=dims[j].xyz;
  float x=a.z>0 ? min(a.x,min(a.y,a.z)) : a.x,y=b.z>0 ? min(b.x,min(b.y,b.z)) : b.x;
  return min(CRUMBLES*min(x,y),NEAR);
}
// Whether a row of the last tick, with these two that moved, still has its colour. Where ties gave way others move now, and something that stood for one of them may have several rows of one colour.
static inline bool isOwn(constant World& w,uint movers,uint a,uint b) { return w.ties.x==0 || movers==(a|b<<16) || movers==(b|a<<16); }
// 0: they stay as they were when the tick began. 1: they go with the first. 2: with the middle of the first, which is round. 3: both are round.
static inline uint goesOf(uint z) { return z>>14&3; }
static inline uint colourOf(uint z) { return z>>8&63; }
static inline uint coloured(uint z,uint c) { return (z&0xffffc0ffu)|c<<8; }
static inline float bounceOf(uint z,bool along) { return along ? float(z>>16&4095)/4095 : float(z>>16)/65535; }
static inline uint bounced(float bounce,bool along,float many) {
  if(!along) return uint(saturate(bounce)*65535)<<16;
  // In thirds of a doubling: 5, 6 and 8 points are one, two and three.
  return (uint(saturate(bounce)*4095)|uint(clamp(3*log2(0.25f*many)+0.5f,0.0f,15.0f))<<12)<<16;
}
// The points of a pair are springs side by side: eight of them are twice as stiff as four, but a small step takes no more speed away with them. Beyond four that gives back more than is taken,
// and a stack on eight points sways for ever. So however many push the same way, they are as stiff as four.
static inline float4 softened(constant World& w,uint z) {
  float turns=w.spring.x*exp(-0.11552453f*float(z>>28)),a=w.spring.y+turns,b=turns*a,c=1/(1+b);
  return float4(turns/(a*w.pull.w),b*c,c,w.soft.w);
}
// Where its points are, for this tick alone.
struct Arms {
  float4 ra[4];   // from the middle of the first to the point, and how far apart they were there when the tick began. For a round one the last has how hard it rolls, in metres
  float4 rb[4];   // the same from the second, and how fast they came apart there when they met
};
// Where the points of a row lie in both bodies, in parts of how far these reach: by that they are known again a tick later.
struct Marks { half4 a[4],b[4]; };

static inline float3 turn(float4 q,float3 v) { return v+2*cross(q.xyz,cross(q.xyz,v)+q.w*v); }
// How far a turn moves a point.
static inline float3 moved(float4 q,float3 v) { return 2*cross(q.xyz,cross(q.xyz,v)+q.w*v); }
static inline float4 back(float4 q) { return float4(-q.xyz,q.w); }
static inline float4 times(float4 a,float4 b) { return float4(a.xyz*b.w+b.xyz*a.w+cross(a.xyz,b.xyz),a.w*b.w-dot(a.xyz,b.xyz)); }
// The turn that leads from q to p, by the shorter way.
static inline float4 between(float4 p,float4 q) { float4 d=times(p,back(q)); return d.w<0 ? -d : d; }
static inline float4 turned(float4 q,float3 by) { return normalize(q+0.5f*times(float4(by,0),q)); }
static inline float3 unit(float3 v,float3 other) { float l=length(v); return l>1e-7f ? v/l : other; }
static inline float3 beside(float3 n) { return normalize(cross(n,abs(n.x)<0.8f ? float3(1,0,0) : float3(0,1,0))); }
// 1 over how hard a body is to turn, around the axes of the world.
static inline float3x3 turning(float4 q,float3 d) {
  float3 x=turn(q,float3(1,0,0)), y=turn(q,float3(0,1,0)), z=turn(q,float3(0,0,1));
  float3 u=x*d.x, v=y*d.y, w=z*d.z;
  return float3x3(u*x.x+v*y.x+w*z.x,u*x.y+v*y.y+w*z.y,u*x.z+v*y.z+w*z.z);
}
// The N·m·s that make a body turn so much faster.
static inline float3 stopping(float4 q,float3 gives,float3 spin) { return turn(q,turn(back(q),spin)/gives); }
static inline uint ownerOf(uint i,uint n,device const float4* s,device const float4* dims) { return s[i].w<0 ? uint(dims[2*n+i].w) : i; }
// One to one on 32 bits, and 0 only for 0.
static inline uint shuffle(uint x) { x^=x>>16; x*=0x7feb352du; x^=x>>15; x*=0x846ca68bu; return x^(x>>16); }
// By their bits: the compiler takes it that no number is endless.
static inline bool isLost(float4 v) { return any((as_type<uint4>(v)&0x7f800000u)==0x7f800000u); }
static inline bool isHalted(device atomic_uint* ctl) { return atomic_load_explicit(ctl+HALT,memory_order_relaxed)!=0; }

// A body while it is pushed.
struct Mover { float3 v,w; float m; float3x3 turns; };
static inline Mover moverBy(uint i,uint n,device const float4* s,device const float4* light) {
  Mover b;
  b.v=s[2*n+i].xyz; b.w=s[3*n+i].xyz; b.m=s[i].w;
  if(b.m>0) b.turns=turning(s[n+i],light[i].xyz); else b.turns=float3x3(0.0f);
  return b;
}
static inline Mover moverOf(uint i,uint n,device const float4* s,device const float4* dims) { return moverBy(i,n,s,dims+n); }
static inline void leave(thread const Mover& b,uint i,uint n,device float4* s) { if(b.m>0) { s[2*n+i].xyz=b.v; s[3*n+i].xyz=b.w; } }
// A body goes on for a small step; `light` is 1 over how hard it is to turn around its own axes. One that is not even around spins on without a push, but not around the same axis: what stays is how
// hard it is to stop. By the middle of the step, so that it gets no faster by that. `base` is how fast it would be without what pushes it.
static inline void drift(uint i,uint n,float h,float3 light,device float4* s,device float4* base) {
  float4 q=s[n+i];
  float3 spin=s[3*n+i].xyz;
  s[i].xyz+=h*s[2*n+i].xyz;
  float least=min(light.x,min(light.y,light.z)),most=max(light.x,max(light.y,light.z)),fast=h*length(spin);
  if(most-least<1e-4f*most || fast<1e-5f || fast>0.5f) { s[n+i]=turned(q,h*spin); return; }
  float3 held=turn(q,turn(back(q),spin)/light);
  float4 half_=turned(q,0.5f*h*spin);
  float3 mean=turning(half_,light)*held;
  float4 p=turned(q,h*mean);
  float3 then=turning(p,light)*held;
  s[n+i]=p;
  s[3*n+i].xyz=then;
  base[n+i].xyz+=then-spin;
}
static inline void push(thread Mover& a,thread Mover& b,float3 ra,float3 rb,float3 f) {
  a.v+=a.m*f; a.w+=a.turns*cross(ra,f);
  b.v-=b.m*f; b.w-=b.turns*cross(rb,f);
}
static inline void twist(thread Mover& a,thread Mover& b,float3 t) { a.w+=a.turns*t; b.w-=b.turns*t; }
static inline float3 speedAt(thread const Mover& a,thread const Mover& b,float3 ra,float3 rb) { return a.v+cross(a.w,ra)-b.v-cross(b.w,rb); }
// How much faster they go apart at a point, along d, by a push of 1 N·s there.
static inline float gives(thread const Mover& a,thread const Mover& b,float3 ra,float3 rb,float3 d) {
  float3 x=cross(ra,d),y=cross(rb,d);
  return max(a.m+b.m+dot(x,a.turns*x)+dot(y,b.turns*y),1e-10f);
}
}
