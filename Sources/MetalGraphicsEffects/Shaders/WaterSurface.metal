#include "Water.h"
using namespace water;
// The surface of water out of its particles (Zhu and Bridson 2005, "Animating Sand as a Fluid"), as a mesh of triangles by naive surface nets. Nodes are half a cell apart,
// node i at corner + 0.5*cell*i, and places here are in nodes. They are worked out only in blocks of 8 a side that have particles in them or beside them, and everything that
// is kept by node lies in the order of the list of those blocks.
//
// Each particle gives to the eight nodes around it its weight, where it is seen from there, and how far that is squared. These are added up in whole numbers, so they come out
// the same in whatever order the GPU takes the particles, and are then blurred. Where many particles are, the weight says how deep a node is under the surface. Where few are,
// in thin sheets and strands, their middle and how far they spread around it do.

// 1 in whole numbers.
constant float SURFACE_ONE=1048576.0f;
constant uint SURFACE_NONE=0xffffffff;
constant int SURFACE_SIDE=8;
// Numbers kept for a node: weight, three of the middle, how far squared, and the part that is solid.
constant int SURFACE_EACH=6;
// The standard deviation of all that spreads a particle, in nodes, squared: 1 from the blur and 1/6 from giving it to eight nodes.
constant float SURFACE_SPREAD=7.0f/6.0f;
// How far from the middle of a thin crowd of particles its surface is.
constant float SURFACE_SHEET=0.62f;
// A particle with less weight than this around it is a drop.
constant float SURFACE_LONE=0.09f;
// What the GPU counts: blocks in the list and vertices, then quads and drops.
constant uint SURFACE_BLOCKS=0, SURFACE_VERTICES=1;

struct SurfaceGrid {
  float4 box;    // the node 0, and the side of a cell of nodes in w, in metres
  int4 walls;    // the node of the far walls of the room, and which sides are closed, as in AirSides
  int4 blocks;   // of 8 nodes a side, and how many there are
  float4 cut;    // how far the surface goes into what is solid, in metres
  uint4 count;   // particles, the most blocks that may be in the list, and the room for vertices and for quads
};
struct SurfaceVertex { float4 place,normal; };

static inline int3 surfaceBlock(uint b,constant SurfaceGrid& s) { int k=int(b); return int3(k%s.blocks.x,k/s.blocks.x%s.blocks.y,k/(s.blocks.x*s.blocks.y)); }
static inline int surfaceAt(int3 b,constant SurfaceGrid& s) { return b.x+s.blocks.x*(b.y+s.blocks.y*b.z); }
// The place of a node in the arrays, from the block of a slot: `l` goes from -8 to 15.
static inline uint surfaceNode(device const uint* near,uint slot,int3 l) {
  int3 b=(l+SURFACE_SIDE)>>3;
  uint other=near[27*slot+b.x+3*b.y+9*b.z];
  if(other==SURFACE_NONE) return SURFACE_NONE;
  int3 r=l&7;
  return 512*other+r.x+SURFACE_SIDE*(r.y+SURFACE_SIDE*r.z);
}
static inline int3 surfaceCorner(int k) { return int3(k&1,(k>>1)&1,k>>2); }
static inline float surfaceWeight(float3 part,int k) { return ((k&1) ? part.x : 1-part.x)*((k&2) ? part.y : 1-part.y)*((k&4) ? part.z : 1-part.z); }
// How far a node is from the nearest closed side of the room, in nodes; below 0 in the wall.
static inline float surfaceWall(int3 node,constant SurfaceGrid& s) {
  float d=8;
  for(int a=0;a<3;a++) {
    if((s.walls.w>>(2*a))&1) d=min(d,float(node[a]-2));
    if((s.walls.w>>(2*a+1))&1) d=min(d,float(s.walls[a]-node[a]));
  }
  return d;
}

// The particles as they are a moment later. rate: what makes cells of a speed in m/s. None goes farther than the blocks that are looked at.
kernel void surfaceAhead(device const Packed* particles [[buffer(1)]],device Packed* moved [[buffer(2)]],constant float& rate [[buffer(5)]],uint i [[thread_position_in_grid]]) {
  Packed q=particles[i];
  moved[i]=isGone(q) ? q : pack(max(placeOf(q)+clamp(rate*float3(q.way.xyz),-7.9f,7.9f),0.0f),float4(q.way));
}

// MARK: which blocks are worked out

kernel void surfaceMark(constant SurfaceGrid& s [[buffer(0)]],device const Packed* particles [[buffer(1)]],device atomic_uint* marks [[buffer(2)]],uint i
  [[thread_position_in_grid]]) {
  Packed q=particles[i];
  if(!isGone(q)) atomic_store_explicit(&marks[surfaceAt(int3(2*placeOf(q))/SURFACE_SIDE,s)],1u,memory_order_relaxed);
}
kernel void surfaceSpread(constant SurfaceGrid& s [[buffer(0)]],device const uint* marks [[buffer(2)]],device uint* live [[buffer(3)]],uint b [[thread_position_in_grid]]) {
  int3 c=surfaceBlock(b,s), low=max(c-1,0), high=min(c+1,s.blocks.xyz-1);
  uint any=0;
  for(int z=low.z;z<=high.z;z++) for(int y=low.y;y<=high.y;y++) for(int x=low.x;x<=high.x;x++) any|=marks[surfaceAt(int3(x,y,z),s)];
  live[b]=any;
}
// Where each of a row of numbers begins when they stand for things one after the other: 64 of them are added up, then those sums, then each gets its beginning.
kernel void surfaceTally(device const uint* each [[buffer(3)]],device uint* sums [[buffer(4)]],constant uint& n [[buffer(5)]],uint i [[thread_position_in_grid]]) {
  uint sum=0;
  for(uint k=64*i;k<min(64*i+64,n);k++) sum+=each[k];
  sums[i]=sum;
}
kernel void surfaceLine(device uint* state [[buffer(1)]],device uint* sums [[buffer(4)]],constant uint& n [[buffer(5)]],constant uint& which [[buffer(6)]],uint i
  [[thread_position_in_grid]]) {
  if(i>0) return;
  uint next=0;
  for(uint k=0;k<(n+63)/64;k++) { uint sum=sums[k]; sums[k]=next; next+=sum; }
  state[which]=next;
}
kernel void surfaceStarts(device const uint* each [[buffer(3)]],device const uint* sums [[buffer(4)]],constant uint& n [[buffer(5)]],device uint* starts [[buffer(6)]],
  uint i [[thread_position_in_grid]]) {
  uint next=sums[i];
  for(uint k=64*i;k<min(64*i+64,n);k++) { starts[k]=next; next+=each[k]; }
}
kernel void surfaceList(constant SurfaceGrid& s [[buffer(0)]],device const uint* live [[buffer(3)]],device const uint* starts [[buffer(6)]],device uint* list [[buffer(2)]],
  device uint* slots [[buffer(7)]],uint b [[thread_position_in_grid]]) {
  bool in=live[b] && starts[b]<s.count.y;
  slots[b]=in ? starts[b] : SURFACE_NONE;
  if(in) list[starts[b]]=b;
}
// The slots of the 27 blocks around each in the list, itself among them.
kernel void surfaceNear(constant SurfaceGrid& s [[buffer(0)]],device const uint* state [[buffer(1)]],device const uint* list [[buffer(2)]],device const uint* slots [[buffer(7)]],
  device uint* near [[buffer(8)]],uint i [[thread_position_in_grid]]) {
  uint slot=i/27, k=i%27;
  if(slot>=state[SURFACE_BLOCKS]) return;
  int3 to=surfaceBlock(list[slot],s)+int3(k%3,k/3%3,k/9)-1;
  near[i]=any(to<0) || any(to>=s.blocks.xyz) ? SURFACE_NONE : slots[surfaceAt(to,s)];
}

// MARK: the numbers at the nodes

kernel void surfaceSplat(constant SurfaceGrid& s [[buffer(0)]],device const Packed* particles [[buffer(1)]],device const uint* slots [[buffer(7)]],device const uint* near
  [[buffer(8)]],
  device atomic_int* sums [[buffer(9)]],uint i [[thread_position_in_grid]]) {
  Packed q=particles[i];
  if(isGone(q)) return;
  float3 p=2*placeOf(q);
  int3 low=int3(p), block=low/SURFACE_SIDE;
  uint slot=slots[surfaceAt(block,s)];
  if(slot==SURFACE_NONE) return;
  float3 part=p-float3(low);
  for(int k=0;k<8;k++) {
    int3 o=surfaceCorner(k);
    uint node=surfaceNode(near,slot,low+o-block*SURFACE_SIDE);
    if(node==SURFACE_NONE) continue;
    float w=surfaceWeight(part,k);
    float3 r=part-float3(o);
    device atomic_int* to=sums+5*node;
    atomic_fetch_add_explicit(to,int(w*SURFACE_ONE+0.5f),memory_order_relaxed);
    for(int a=0;a<3;a++) atomic_fetch_add_explicit(to+1+a,int(floor(w*r[a]*SURFACE_ONE+0.5f)),memory_order_relaxed);
    atomic_fetch_add_explicit(to+4,int(w*dot(r,r)*SURFACE_ONE+0.5f),memory_order_relaxed);
  }
}
// The part of the room around each node that is solid. 2 stands for a node so deep in something that no water is there.
kernel void surfaceSolid(constant SurfaceGrid& s [[buffer(0)]],device const uint* state [[buffer(1)]],device const uint* list [[buffer(2)]],device const Solid* solids
  [[buffer(3)]],
  device const uint* touch [[buffer(4)]],device float* solid [[buffer(5)]],uint3 g [[thread_position_in_grid]]) {
  uint slot=g.z/SURFACE_SIDE;
  if(slot>=state[SURFACE_BLOCKS]) return;
  uint block=list[slot];
  int3 node=surfaceBlock(block,s)*SURFACE_SIDE+int3(g.x,g.y,g.z%SURFACE_SIDE);
  float d=surfaceWall(node,s);
  float3 p=s.box.xyz+s.box.w*float3(node);
  for(uint bits=touch[block];bits;bits&=bits-1) d=min(d,outside(solids[ctz(bits)],p)/s.box.w);
  solid[512*slot+g.x+SURFACE_SIDE*(g.y+SURFACE_SIDE*(g.z%SURFACE_SIDE))]=d<-1.5f ? 2.0f : saturate(0.5f-d);
}

// The binomial blur [1 4 6 4 1]/16 along one axis. What a neighbour says about where particles are is said from itself, so it is moved over on the way.
struct SurfaceSum { float w; float3 m; float s,c; };
static inline void surfaceTake(thread SurfaceSum& to,float share,float w,float3 m,float far,float solid,int axis,float step) {
  to.w+=share*w;
  float3 moved=m;
  moved[axis]+=w*step;
  to.m+=share*moved;
  to.s+=share*(far+2*step*m[axis]+w*step*step);
  to.c+=share*solid;
}
static inline void surfacePut(device float* to,SurfaceSum v) { to[0]=v.w; to[1]=v.m.x; to[2]=v.m.y; to[3]=v.m.z; to[4]=v.s; to[5]=v.c; }
static inline float surfaceShare(int k) { return k==0 ? 0.375f : abs(k)==1 ? 0.25f : 0.0625f; }

// Along x, from the whole numbers and the solid parts.
kernel void surfaceBlurFirst(constant SurfaceGrid& s [[buffer(0)]],device const uint* state [[buffer(1)]],device const uint* list [[buffer(2)]],device const float* solid
  [[buffer(5)]],
  device const uint* near [[buffer(8)]],device const int* sums [[buffer(9)]],device float* to [[buffer(10)]],uint3 g [[thread_position_in_grid]]) {
  uint slot=g.z/SURFACE_SIDE;
  if(slot>=state[SURFACE_BLOCKS]) return;
  int3 l=int3(g.x,g.y,g.z%SURFACE_SIDE), node=surfaceBlock(list[slot],s)*SURFACE_SIDE+l;
  SurfaceSum v={0,0,0,0};
  for(int k=-2;k<=2;k++) {
    int3 o=int3(k,0,0);
    uint j=surfaceNode(near,slot,l+o);
    if(j==SURFACE_NONE) { v.c+=surfaceShare(k)*saturate(0.5f-surfaceWall(node+o,s)); continue; }
    device const int* from=sums+5*j;
    surfaceTake(v,surfaceShare(k),float(from[0])/SURFACE_ONE,float3(int3(from[1],from[2],from[3]))/SURFACE_ONE,float(from[4])/SURFACE_ONE,min(solid[j],1.0f),0,float(k));
  }
  surfacePut(to+SURFACE_EACH*(512*slot+l.x+SURFACE_SIDE*(l.y+SURFACE_SIDE*l.z)),v);
}
kernel void surfaceBlur(constant SurfaceGrid& s [[buffer(0)]],device const uint* state [[buffer(1)]],device const uint* list [[buffer(2)]],constant uint& axis [[buffer(6)]],
  device const uint* near [[buffer(8)]],device const float* from [[buffer(9)]],device float* to [[buffer(10)]],uint3 g [[thread_position_in_grid]]) {
  uint slot=g.z/SURFACE_SIDE;
  if(slot>=state[SURFACE_BLOCKS]) return;
  int3 l=int3(g.x,g.y,g.z%SURFACE_SIDE), node=surfaceBlock(list[slot],s)*SURFACE_SIDE+l;
  SurfaceSum v={0,0,0,0};
  for(int k=-2;k<=2;k++) {
    int3 o=0;
    o[axis]=k;
    uint j=surfaceNode(near,slot,l+o);
    if(j==SURFACE_NONE) { v.c+=surfaceShare(k)*saturate(0.5f-surfaceWall(node+o,s)); continue; }
    device const float* at=from+SURFACE_EACH*j;
    surfaceTake(v,surfaceShare(k),at[0],float3(at[1],at[2],at[3]),at[4],at[5],int(axis),float(k));
  }
  surfacePut(to+SURFACE_EACH*(512*slot+l.x+SURFACE_SIDE*(l.y+SURFACE_SIDE*l.z)),v);
}
// About how far a node is under the surface, in nodes, between -2 and 2.
kernel void surfaceValue(device const uint* state [[buffer(1)]],device const float* solid [[buffer(5)]],device const float* from [[buffer(9)]],device float* value [[buffer(10)]],
  uint i [[thread_position_in_grid]]) {
  if(i>=512*state[SURFACE_BLOCKS]) return;
  device const float* at=from+SURFACE_EACH*i;
  float w=at[0];
  bool deep=solid[i]>1.5f;
  float full=deep ? 0 : w/max(1-at[5],0.25f);
  float v=(full-0.5f)*sqrt(SURFACE_SPREAD*2*M_PI_F);
  if(!deep && w>0.06f) {
    float3 middle=float3(at[1],at[2],at[3])/w;
    float spread=at[4]/w-dot(middle,middle);
    float r=SURFACE_SHEET*saturate((2.85f*SURFACE_SPREAD-spread)/(0.4f*SURFACE_SPREAD))*smoothstep(0.06f,0.12f,w);
    if(r>0) v=max(v,r-length(middle));
  }
  value[i]=clamp(v,-2.0f,2.0f);
}

// MARK: the mesh

static inline float surfaceValueAt(device const float* value,device const uint* near,uint slot,int3 l) {
  uint node=surfaceNode(near,slot,l);
  return node==SURFACE_NONE ? -2 : value[node];
}
// A bit for each corner of the cube that is in the water.
static inline uint surfaceInside(device const float* value,device const uint* near,uint slot,int3 l,thread float* v) {
  uint in=0;
  for(int k=0;k<8;k++) { v[k]=surfaceValueAt(value,near,slot,l+surfaceCorner(k)); if(v[k]>0) in|=1u<<k; }
  return in;
}
// The four cubes around the edge from a node along an axis, against the clock as seen from where it goes. False when one of them is in no block of the list.
static inline bool surfaceAround(device const uint* near,uint slot,int3 l,int a,thread uint* cubes) {
  int3 b=0, c=0;
  b[(a+1)%3]=1;
  c[(a+2)%3]=1;
  cubes[0]=surfaceNode(near,slot,l-b-c);
  cubes[1]=surfaceNode(near,slot,l-c);
  cubes[2]=surfaceNode(near,slot,l);
  cubes[3]=surfaceNode(near,slot,l-b);
  return cubes[0]!=SURFACE_NONE && cubes[1]!=SURFACE_NONE && cubes[2]!=SURFACE_NONE && cubes[3]!=SURFACE_NONE;
}
#define SURFACE_ROW uint slot=row/64; int3 l=int3(0,int(row%8),int(row/8%8));

// How many vertices and quads each row of 8 nodes of the list makes.
kernel void surfaceCount(device const uint* state [[buffer(1)]],device const float* value [[buffer(5)]],device const uint* near [[buffer(8)]],device uint* vertices [[buffer(9)]],
  device uint* quads [[buffer(10)]],uint row [[thread_position_in_grid]]) {
  SURFACE_ROW
  uint points=0, faces=0;
  if(slot<state[SURFACE_BLOCKS]) for(;l.x<SURFACE_SIDE;l.x++) {
    float v[8];
    uint in=surfaceInside(value,near,slot,l,v);
    if(in!=0 && in!=255) points++;
    for(int a=0;a<3;a++) {
      uint cubes[4];
      if(((in&1)!=((in>>(1<<a))&1)) && surfaceAround(near,slot,l,a,cubes)) faces++;
    }
  }
  vertices[row]=points;
  quads[row]=faces;
}

// The way out of a solid, by how far is outside of it around a place.
static inline float3 surfaceOut(Solid o,float3 p,float e) {
  float3 g=float3(outside(o,p+float3(e,0,0))-outside(o,p-float3(e,0,0)),outside(o,p+float3(0,e,0))-outside(o,p-float3(0,e,0)),outside(o,p+float3(0,0,e))-outside(o,p-float3(0,0,
    e)));
  float n=length(g);
  return n>0 ? g/n : float3(0,1,0);
}
kernel void surfaceVertices(constant SurfaceGrid& s [[buffer(0)]],device const uint* state [[buffer(1)]],device const uint* list [[buffer(2)]],device const Solid* solids
  [[buffer(3)]],
  device const uint* touch [[buffer(4)]],device const float* value [[buffer(5)]],device const uint* starts [[buffer(6)]],device uint* vertexOf [[buffer(7)]],device const uint*
    near [[buffer(8)]],
  device SurfaceVertex* vertices [[buffer(9)]],uint row [[thread_position_in_grid]]) {
  SURFACE_ROW
  if(slot>=state[SURFACE_BLOCKS]) return;
  uint block=list[slot], next=starts[row];
  int3 first=surfaceBlock(block,s)*SURFACE_SIDE;
  for(;l.x<SURFACE_SIDE;l.x++) {
    float v[8];
    uint in=surfaceInside(value,near,slot,l,v);
    if(in==0 || in==255) continue;
    uint index=next++;
    vertexOf[512*slot+l.x+SURFACE_SIDE*(l.y+SURFACE_SIDE*l.z)]=index;
    if(index>=s.count.z) continue;
    // The middle of where the surface crosses the edges of the cube.
    float3 p=0;
    float crossings=0;
    for(int a=0;a<3;a++) for(int k=0;k<8;k++) {
      int other=k|(1<<a);
      if(other==k || ((in>>k)&1)==((in>>other)&1)) continue;
      float3 at=float3(surfaceCorner(k));
      at[a]=v[k]/(v[k]-v[other]);
      p+=at;
      crossings++;
    }
    p/=crossings;
    // One step onto the surface itself.
    float f=0;
    float3 slope=0;
    for(int k=0;k<8;k++) {
      int3 o=surfaceCorner(k);
      float3 w=select(1-p,p,o==1), d=select(float3(-1),float3(1),o==1);
      f+=v[k]*w.x*w.y*w.z;
      slope+=v[k]*d*float3(w.y*w.z,w.x*w.z,w.x*w.y);
    }
    float steep=dot(slope,slope);
    if(steep>1e-12f) {
      float3 step=f*slope/steep;
      float n=length(step);
      if(n>0.5f) step*=0.5f/n;
      p=clamp(p-step,-0.25f,1.25f);
    }
    // Out of the water is where the numbers fall.
    float3 share=saturate(p), normal=0;
    for(int k=0;k<8;k++) {
      int3 o=surfaceCorner(k), at=l+o;
      float3 d=float3(surfaceValueAt(value,near,slot,at+int3(1,0,0))-surfaceValueAt(value,near,slot,at-int3(1,0,0)),
                      surfaceValueAt(value,near,slot,at+int3(0,1,0))-surfaceValueAt(value,near,slot,at-int3(0,1,0)),
                      surfaceValueAt(value,near,slot,at+int3(0,0,1))-surfaceValueAt(value,near,slot,at-int3(0,0,1)));
      normal-=surfaceWeight(share,k)*d;
    }
    float n=length(normal);
    normal=n>1e-6f ? normal/n : float3(0,1,0);
    // What is solid cuts the water. Twice, for corners.
    float3 place=s.box.xyz+s.box.w*(float3(first+l)+p);
    float overlap=s.cut.x;
    for(int time=0;time<2;time++) {
      for(uint bits=touch[block];bits;bits&=bits-1) {
        Solid o=solids[ctz(bits)];
        float d=outside(o,place);
        if(d>=-overlap) continue;
        float3 way=surfaceOut(o,place,0.05f*s.box.w);
        place+=way*(-overlap-d);
        normal=-way;
      }
      for(int a=0;a<3;a++) for(int up=0;up<2;up++) {
        if(!((s.walls.w>>(2*a+up))&1)) continue;
        float wall=s.box[a]+s.box.w*float(up ? s.walls[a] : 2), limit=up ? wall+overlap : wall-overlap;
        if(up ? place[a]<=limit : place[a]>=limit) continue;
        place[a]=limit;
        normal=0;
        normal[a]=up ? 1.0f : -1.0f;
      }
    }
    vertices[index].place=float4(place,0);
    vertices[index].normal=float4(normal,0);
  }
}
kernel void surfaceTriangles(constant SurfaceGrid& s [[buffer(0)]],device const uint* state [[buffer(1)]],device const float* value [[buffer(5)]],device const uint* starts
  [[buffer(6)]],
  device const uint* vertexOf [[buffer(7)]],device const uint* near [[buffer(8)]],device const SurfaceVertex* vertices [[buffer(9)]],device uint* indices [[buffer(10)]],
  uint row [[thread_position_in_grid]]) {
  SURFACE_ROW
  // Without all vertices it is all done again.
  if(slot>=state[SURFACE_BLOCKS] || state[SURFACE_VERTICES]>s.count.z) return;
  uint next=starts[row];
  for(;l.x<SURFACE_SIDE;l.x++) {
    bool in=surfaceValueAt(value,near,slot,l)>0;
    for(int a=0;a<3;a++) {
      int3 to=l;
      to[a]++;
      uint cubes[4];
      if((surfaceValueAt(value,near,slot,to)>0)==in || !surfaceAround(near,slot,l,a,cubes)) continue;
      uint index=next++;
      if(index>=s.count.w) continue;
      uint q[4];
      for(int k=0;k<4;k++) q[k]=vertexOf[cubes[in ? k : 3-k]];
      float3 one=vertices[q[0]].place.xyz-vertices[q[2]].place.xyz, other=vertices[q[1]].place.xyz-vertices[q[3]].place.xyz;
      uint from=dot(one,one)<=dot(other,other) ? 0 : 1;
      device uint* out=indices+6*index;
      out[0]=q[from]; out[1]=q[from+1]; out[2]=q[from+2];
      out[3]=q[from]; out[4]=q[from+2]; out[5]=q[(from+3)%4];
    }
  }
}

// MARK: drops

// Whether a particle has too little around it for a surface.
static inline bool surfaceIsDrop(Packed q,constant SurfaceGrid& s,device const uint* slots,device const uint* near,device const float* from) {
  if(isGone(q)) return false;
  float3 p=2*placeOf(q);
  int3 low=int3(p), block=low/SURFACE_SIDE;
  uint slot=slots[surfaceAt(block,s)];
  if(slot==SURFACE_NONE) return false;
  float3 part=p-float3(low);
  float w=0;
  for(int k=0;k<8;k++) {
    uint node=surfaceNode(near,slot,low+surfaceCorner(k)-block*SURFACE_SIDE);
    if(node!=SURFACE_NONE) w+=surfaceWeight(part,k)*from[SURFACE_EACH*node];
  }
  return w<SURFACE_LONE;
}
kernel void surfaceDropTally(constant SurfaceGrid& s [[buffer(0)]],device const Packed* particles [[buffer(1)]],device uint* sums [[buffer(4)]],device const uint* slots
  [[buffer(7)]],
  device const uint* near [[buffer(8)]],device const float* from [[buffer(9)]],uint i [[thread_position_in_grid]]) {
  uint sum=0;
  for(uint k=64*i;k<min(64*i+64,s.count.x);k++) sum+=surfaceIsDrop(particles[k],s,slots,near,from);
  sums[i]=sum;
}
kernel void surfaceDropWrite(constant SurfaceGrid& s [[buffer(0)]],device const Packed* particles [[buffer(1)]],device const uint* sums [[buffer(4)]],device const uint* slots
  [[buffer(7)]],
  device const uint* near [[buffer(8)]],device const float* from [[buffer(9)]],device float4* drops [[buffer(10)]],uint i [[thread_position_in_grid]]) {
  uint next=sums[i];
  for(uint k=64*i;k<min(64*i+64,s.count.x);k++) if(surfaceIsDrop(particles[k],s,slots,near,from)) drops[next++]=float4(s.box.xyz+2*s.box.w*placeOf(particles[k]),0);
}
