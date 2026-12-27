#include "Water.h"
using namespace water;
// Water as particles that carry its speed and a grid that keeps it from being squeezed (Zhu and Bridson 2005, "Animating Sand as a Fluid"), which hand the speed to each other with its
// slopes (Jiang and others 2015, "The Affine Particle-In-Cell Method"). Eight particles are a full cell.
//
// What many particles add to one cell is added up in whole numbers, so it comes out the same in whatever order the GPU takes them, and in every cell they lie in the order of their numbers.

// 1 in whole numbers. A cell may hold some hundred particles.
constant float ONE=1048576.0f;
// Particles in a full cell.
constant float FULL=8;

// MARK: which blocks have water, and the order of the particles

// The next number of a row that fills space evenly, for each axis: three steps of the root of x⁴=x+1.
static float3 even(uint n) { return float3(uint3(n*3518319155u,n*2882110345u,n*2360945575u)>>8)*(1.0f/16777216.0f); }

kernel void waterPour(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device float4* places [[buffer(3)]],device float4* ways [[buffer(4)]],
  device Bend* bends [[buffer(5)]],device atomic_uint* marks [[buffer(6)]],constant Jet& j [[buffer(7)]],uint k [[thread_position_in_grid]]) {
  uint i=state[HERE]+j.which.x+k, number=j.which.z+k;
  float3 chance=even(number), along=normalize(j.way.xyz);
  float3 other=abs(along.y)<0.9f ? float3(0,1,0) : float3(1,0,0), x=normalize(cross(other,along)), y=cross(along,x);
  float r=j.place.w*sqrt(chance.x), turn=2*M_PI_F*chance.y;
  float3 p=j.place.xyz+r*(cos(turn)*x+sin(turn)*y)+chance.z*j.way.xyz;
  bool in=isIn(p,t);
  places[i]=float4(in ? p : float3(-1),as_type<float>(number));
  ways[i]=float4(j.way.xyz,0);
  bends[i].x=half4(0); bends[i].y=half4(0); bends[i].z=half4(0);
  if(in) atomic_fetch_or_explicit(&marks[blockOf(int3(p),t)],1u,memory_order_relaxed);
}
kernel void waterMore(constant Tank& t [[buffer(0)]],device uint* state [[buffer(1)]],uint i [[thread_position_in_grid]]) { if(i==0) state[HERE]+=t.count.x; }
kernel void waterMark(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device const float4* places [[buffer(3)]],device atomic_uint* marks [[buffer(6)]],
  uint i [[thread_position_in_grid]]) {
  if(i<state[HERE] && places[i].x>=0) atomic_fetch_or_explicit(&marks[blockOf(int3(places[i].xyz),t)],1u,memory_order_relaxed);
}
// A block is worked out when there is water in it or in one beside it.
kernel void waterSpread(constant Tank& t [[buffer(0)]],device const uint* marks [[buffer(3)]],device uint* live [[buffer(4)]],uint b [[thread_position_in_grid]]) {
  int3 c=blockAt(b,t), low=max(c-1,0), high=min(c+1,t.blocks.xyz-1);
  uint any=0;
  for(int z=low.z;z<=high.z;z++) for(int y=low.y;y<=high.y;y++) for(int x=low.x;x<=high.x;x++) any|=marks[x+t.blocks.x*(y+t.blocks.y*z)];
  live[b]=any;
}
// Where each of a row of numbers begins when they stand for things one after the other: 64 of them are added up, then those sums, then each gets its beginning.
kernel void waterTally(device const uint* each [[buffer(3)]],device uint* sums [[buffer(4)]],constant uint& n [[buffer(5)]],uint i [[thread_position_in_grid]]) {
  uint sum=0;
  for(uint k=64*i;k<min(64*i+64,n);k++) sum+=each[k];
  sums[i]=sum;
}
kernel void waterLine(device uint* state [[buffer(1)]],device uint* sums [[buffer(4)]],constant uint2& n [[buffer(5)]],uint i [[thread_position_in_grid]]) {
  if(i>0) return;
  uint next=0;
  for(uint k=0;k<(n.x+63)/64;k++) { uint sum=sums[k]; sums[k]=next; next+=sum; }
  state[n.y]=next;
}
kernel void waterStarts(device const uint* each [[buffer(3)]],device const uint* sums [[buffer(4)]],constant uint& n [[buffer(5)]],device uint* starts [[buffer(6)]],
  uint i [[thread_position_in_grid]]) {
  uint next=sums[i];
  for(uint k=64*i;k<min(64*i+64,n);k++) { starts[k]=next; next+=each[k]; }
}
kernel void waterList(device const uint* live [[buffer(3)]],device const uint* starts [[buffer(6)]],device uint* list [[buffer(2)]],uint b [[thread_position_in_grid]]) {
  if(live[b]) list[starts[b]]=b;
}
kernel void waterClear(TANK,device int* sums [[buffer(3)]],device uint* counts [[buffer(4)]],device float* shove [[buffer(5)]],uint3 g [[thread_position_in_grid]]) {
  CELL
  for(int k=0;k<8;k++) sums[8*i+k]=0;
  counts[i]=0;
  shove[i]=0;
}
kernel void waterTell(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device const float4* places [[buffer(3)]],device atomic_uint* counts [[buffer(4)]],
  uint i [[thread_position_in_grid]]) {
  if(i<state[HERE] && places[i].x>=0) atomic_fetch_add_explicit(&counts[at(int3(places[i].xyz),t.cells)],1u,memory_order_relaxed);
}
kernel void waterHeap(TANK,device const uint* counts [[buffer(4)]],device uint* heaps [[buffer(5)]],uint slot [[thread_position_in_grid]]) {
  uint sum=0;
  if(slot<state[LIVE]) {
    int3 c=blockAt(list[slot],t)*SIDE;
    for(int z=0;z<SIDE;z++) for(int y=0;y<SIDE;y++) { int i=at(c+int3(0,y,z),t.cells); for(int x=0;x<SIDE;x++) sum+=counts[i+x]; }
  }
  heaps[slot]=sum;
}
kernel void waterFirst(TANK,device uint* counts [[buffer(4)]],device const uint* starts [[buffer(5)]],device uint* firsts [[buffer(6)]],uint slot [[thread_position_in_grid]]) {
  if(slot>=state[LIVE]) return;
  uint next=starts[slot];
  int3 c=blockAt(list[slot],t)*SIDE;
  for(int z=0;z<SIDE;z++) for(int y=0;y<SIDE;y++) {
    int i=at(c+int3(0,y,z),t.cells);
    for(int x=0;x<SIDE;x++) { firsts[i+x]=next; next+=counts[i+x]; counts[i+x]=0; }
  }
}
kernel void waterDrop(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device const float4* places [[buffer(3)]],device atomic_uint* counts [[buffer(4)]],
  device const uint* firsts [[buffer(6)]],device uint* order [[buffer(7)]],uint i [[thread_position_in_grid]]) {
  if(i>=state[HERE] || places[i].x<0) return;
  int c=at(int3(places[i].xyz),t.cells);
  order[firsts[c]+atomic_fetch_add_explicit(&counts[c],1u,memory_order_relaxed)]=i;
}
kernel void waterSettle(TANK,device const float4* places [[buffer(3)]],device const uint* counts [[buffer(4)]],device const uint* firsts [[buffer(6)]],device uint* order [[buffer(7)]],
  uint3 g [[thread_position_in_grid]]) {
  CELL
  uint n=counts[i], first=firsts[i];
  for(uint k=1;k<n;k++) {
    uint one=order[first+k], number=as_type<uint>(places[one].w), to=k;
    while(to>0 && as_type<uint>(places[order[first+to-1]].w)>number) { order[first+to]=order[first+to-1]; to--; }
    order[first+to]=one;
  }
}
kernel void waterGather(device const uint* state [[buffer(1)]],device const float4* places [[buffer(3)]],device const float4* ways [[buffer(4)]],device const Bend* bends [[buffer(5)]],
  device const uint* order [[buffer(7)]],device float4* placesNext [[buffer(8)]],device float4* waysNext [[buffer(9)]],device Bend* bendsNext [[buffer(10)]],
  uint k [[thread_position_in_grid]]) {
  if(k>=state[FOUND]) return;
  uint i=order[k];
  placesNext[k]=places[i];
  waysNext[k]=ways[i];
  bendsNext[k]=bends[i];
}
kernel void waterCount(device uint* state [[buffer(1)]],uint i [[thread_position_in_grid]]) { if(i==0) state[HERE]=state[FOUND]; }

// MARK: from the particles to the grid

struct Eight { int3 low; float3 part; };
// The eight places of a grid around `p`, which has them in the middle of its cells, or for the speed along an axis on their lower sides.
static Eight eight(float3 p,int a) {
  float3 q=p-0.5f;
  if(a<3) q[a]=p[a];
  float3 low=floor(q);
  return {int3(low),q-low};
}
static float weight(float3 part,int k) { return ((k&1) ? part.x : 1-part.x)*((k&2) ? part.y : 1-part.y)*((k&4) ? part.z : 1-part.z); }
static float3 slope(float3 part,int k) {
  float3 w=float3((k&1) ? part.x : 1-part.x,(k&2) ? part.y : 1-part.y,(k&4) ? part.z : 1-part.z);
  return float3((k&1) ? w.y*w.z : -w.y*w.z,(k&2) ? w.x*w.z : -w.x*w.z,(k&4) ? w.x*w.y : -w.x*w.y);
}
static int3 corner(int k) { return int3(k&1,(k>>1)&1,k>>2); }

kernel void waterGive(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device const float4* places [[buffer(3)]],device const float4* ways [[buffer(4)]],
  device const Bend* bends [[buffer(5)]],device atomic_int* sums [[buffer(6)]],uint i [[thread_position_in_grid]]) {
  if(i>=state[HERE]) return;
  float3 p=places[i].xyz, v=ways[i].xyz;
  Bend b=bends[i];
  for(int a=0;a<3;a++) {
    Eight e=eight(p,a);
    float3 bend=float3((a==0 ? b.x : a==1 ? b.y : b.z).xyz);
    float own=v[a]-dot(bend,e.part);
    for(int k=0;k<8;k++) {
      int3 o=corner(k);
      int c=8*at(e.low+o,t.cells);
      float w=weight(e.part,k);
      atomic_fetch_add_explicit(&sums[c+a],int(w*ONE+0.5f),memory_order_relaxed);
      atomic_fetch_add_explicit(&sums[c+3+a],int(floor(w*(own+dot(bend,float3(o)))*ONE+0.5f)),memory_order_relaxed);
    }
  }
  Eight e=eight(p,3);
  for(int k=0;k<8;k++) atomic_fetch_add_explicit(&sums[8*at(e.low+corner(k),t.cells)+6],int(weight(e.part,k)*ONE+0.5f),memory_order_relaxed);
}

// MARK: solid things

// How far each corner of the cells is outside of the next solid, in cells, and which that is.
kernel void waterWalls(TANK,device const Solid* solids [[buffer(3)]],device const uint* touch [[buffer(4)]],device float* away [[buffer(5)]],device uint* nearest [[buffer(6)]],
  uint3 g [[thread_position_in_grid]]) {
  CELL
  float d=8;
  uint who=NOBODY;
  float3 p=t.box.xyz+t.box.w*float3(c);
  for(uint bits=touch[block];bits;bits&=bits-1) {
    uint s=ctz(bits);
    float o=outside(solids[s],p)/t.box.w;
    if(o<d) { d=o; who=s; }
  }
  for(int a=0;a<3;a++) {
    if((t.cells.w>>(2*a))&1) { float o=float(c[a]-1); if(o<d) { d=o; who=WALL; } }
    if((t.cells.w>>(2*a+1))&1) { float o=float(t.room[a]-c[a]); if(o<d) { d=o; who=WALL; } }
  }
  away[i]=max(d,-8.f);
  nearest[i]=who;
}
// How much of a side is open whose corners are so far outside, one after the other around it. Right for a straight edge along the cells, and nearly so for others.
static float openPart(float a,float b,float c,float d) {
  float across=abs(0.5f*(b+c-a-d))+0.f, along=abs(0.5f*(c+d-a-b));
  float part=saturate(0.5f+(0.25f*(a+b+c+d)-1e-3f)/max(max(across,along)+0.4f*min(across,along),1e-4f));
  return part<0.02f ? 0 : part;
}
// The open part of the three lower sides of a cell and the closed part of the cell itself; and to whom what is closed belongs.
kernel void waterOpen(TANK,device const float* away [[buffer(3)]],device const uint* nearest [[buffer(4)]],device float4* open [[buffer(5)]],device uint* whose [[buffer(6)]],
  uint3 g [[thread_position_in_grid]]) {
  CELL
  float d[8];
  uint whom[8];
  float middle=0;
  int least=0;
  for(int k=0;k<8;k++) {
    int3 q=c+corner(k), in=min(q,t.cells.xyz-1);
    int j=at(in,t.cells);
    d[k]=away[j];
    whom[k]=nearest[j];
    // The last corners lie beyond the grid: a cell further than those before them behind a wall that is closed.
    for(int a=0;a<3;a++) if(q[a]>in[a] && ((t.cells.w>>(2*a+1))&1)) { d[k]-=1; whom[k]=WALL; }
    middle+=0.125f*d[k];
    if(d[k]<d[least]) least=k;
  }
  float4 w;
  uint who=0;
  for(int a=0;a<3;a++) {
    int u=1<<((a+1)%3), v=1<<((a+2)%3), k=0;
    w[a]=openPart(d[0],d[u],d[u+v],d[v]);
    if(d[u]<d[k]) k=u;
    if(d[u+v]<d[k]) k=u+v;
    if(d[v]<d[k]) k=v;
    who|=(w[a]<1 ? whom[k] : NOBODY)<<(8*a);
  }
  w.w=saturate(0.5f-middle);
  open[i]=w;
  whose[i]=who|whom[least]<<24;
}

// MARK: speeds and depths of the grid

// The speed on the lower sides of a cell. In w a bit for each that is known, and later one more for each that the pressure has worked on.
kernel void waterSpeed(TANK,device int* sums [[buffer(3)]],device const float4* open [[buffer(4)]],device float4* speed [[buffer(5)]],uint3 g [[thread_position_in_grid]]) {
  CELL
  float3 v=0;
  uint known=0;
  for(int a=0;a<3;a++) {
    int mass=sums[8*i+a];
    if(mass>0) {
      v[a]=float(sums[8*i+3+a])/float(mass);
      if(open[i][a]>0) known|=1u<<a;
    }
    // As it came, for the particles to see what has changed.
    sums[8*i+3+a]=as_type<int>(v[a]);
    v[a]+=t.pull[a];
  }
  speed[i]=float4(v,as_type<float>(known));
}
// How deep the middle of a cell is under the surface, in cells, as an even surface would be with as much water around: between -1 and 1. And how full it is. In `over` how much more
// there is around it than fits, in cells: what is solid fills its part, however little that leaves open.
kernel void waterLevel(TANK,device const int* sums [[buffer(3)]],device const float4* open [[buffer(4)]],device const uint* touch [[buffer(5)]],device float2* level [[buffer(6)]],
  device float* over [[buffer(7)]],uint3 g [[thread_position_in_grid]]) {
  CELL
  float full=float(sums[8*i+6])/(FULL*ONE), lost=0;
  if(any(c<=1) || any(c>=t.room.xyz-1) || touch[block]) {
    for(int k=0;k<27;k++) {
      int3 o=int3(k%3,k/3%3,k/9)-1;
      int3 to=c+o;
      if(any(to<0) || any(to>=t.cells.xyz)) continue;
      lost+=open[at(to,t.cells)].w*(o.x ? 0.125f : 0.75f)*(o.y ? 0.125f : 0.75f)*(o.z ? 0.125f : 0.75f);
    }
  }
  over[i]=full+lost-1;
  full/=max(1-lost,0.2f);
  float deep=full>=0.5f ? 1-sqrt(max(2-2*full,0.f)) : sqrt(2*full)-1;
  // A cell that is all but closed says nothing by itself.
  if(open[i].w>=1) deep=-1;
  // Water that is on its way out of the room is in no cell any more, however full things there make it. A cell of the last row has none beside it that its pressure could go to.
  if(isOut(c,t)) deep=min(deep,0.f);
  level[i]=float2(deep,open[i].w>0.75f ? -1 : full);
}
// Those that say nothing take what the deepest open neighbour says. In a corner that may have heard it from another one first. Below 0 how full it is stays where nobody knows.
kernel void waterMend(TANK,device const float4* open [[buffer(4)]],device const float2* level [[buffer(6)]],device float2* mended [[buffer(7)]],uint3 g [[thread_position_in_grid]]) {
  CELL
  float2 l=level[i];
  if(l.y<0 && !isOut(c,t)) {
    int3 n=int3(1,t.cells.x,t.cells.x*t.cells.y);
    l=-1;
    for(int a=0;a<3;a++) {
      if(c[a]>0 && open[i][a]>0 && level[i-n[a]].y>=0) l=float2(max(l.x,level[i-n[a]].x),1);
      if(c[a]+1<t.cells[a] && open[i+n[a]][a]>0 && level[i+n[a]].y>=0) l=float2(max(l.x,level[i+n[a]].x),1);
    }
  }
  mended[i]=l;
}

// MARK: pressure

static bool isWet(float2 level) { return level.x>0; }
// A pocket in something solid of which nobody can tell whether water is in it counts as closed: as air it would draw the water in, however deep it is.
static bool isPocket(float2 level) { return level.y<0; }
// How full a cell is, where something solid is full.
static float fullOf(float2 level) { return level.y<0 ? 1 : level.y; }
// How far the surface is from the middle of a cell under it, on the way to a neighbour over it.
static float toSurface(float under,float over) { return clamp(under/max(under-over,1e-6f),0.1f,1.f); }

// What the pressure of a cell counts by: for its neighbours on the lower sides in xyz, and its own in w. And how much more water comes in than goes out.
//
// Where water runs into water within a step, more of it is in a cell than fits there. What pushes it apart is found in the same way as the pressure, but it only moves the particles and
// does not change their speed (Kugelstadt and others 2019, "Implicit Density Projection for Volume Conserving Liquids").
kernel void waterWeigh(TANK,device const float4* open [[buffer(3)]],device const uint* whose [[buffer(4)]],device const float2* level [[buffer(5)]],device const float4* speed [[buffer(6)]],
  device const Mover* movers [[buffer(7)]],device float4* counts [[buffer(8)]],device float* wrong [[buffer(9)]],device float* press [[buffer(10)]],device float* crowd [[buffer(11)]],device const float* more [[buffer(12)]],uint3 g [[thread_position_in_grid]]) {
  CELL
  press[i]=0;
  crowd[i]=0;
  wrong[i]=0;
  counts[i]=0;
  float2 l=level[i];
  if(!isWet(l)) return;
  int3 n=int3(1,t.cells.x,t.cells.x*t.cells.y);
  float4 to=0;
  float in=0;
  bool within=true;
  for(int a=0;a<3;a++) for(int up=0;up<2;up++) {
    int side=up ? i+n[a] : i, next=up ? i+n[a] : i-n[a];
    float w=open[side][a], flow=0;
    if(w>0) {
      float2 there=level[next];
      if(isPocket(there)) continue;
      if(isWet(there)) { to.w+=w; if(!up) to[a]=w; } else { to.w+=w/toSurface(l.x,there.x); within=false; }
      flow+=w*speed[side][a];
    }
    if(w<1) {
      uint who=owner(whose[side],a);
      if(who<WALL) { float3 p=float3(c)+0.5f; p[a]=float(c[a]+up); flow+=(1-w)*goes(movers[who],p)[a]; }
    }
    in+=up ? -flow : flow;
  }
  counts[i]=to;
  if(to.w<=0) return;
  wrong[i]=in;
  // Under the surface what is too empty takes some, too.
  float over=more[i];
  crowd[i]=t.keep.y*(within ? clamp(over,-0.5f,t.keep.w) : clamp(over,0.f,t.keep.w));
}

#define LEVEL constant Level& l [[buffer(4)]]
// The cell of a level that a thread is for: in the blocks of the list, or in all of a coarse one. Every other one where `along` is 2.
#define THERE int3 c; if(l.how.x>0) { uint slot=g.z/uint(l.how.x); if(slot>=state[LIVE]) return; c=blockAt(list[slot],t)*l.how.x+int3(int(g.x)*along,int(g.y),int(g.z)%l.how.x); } \
  else c=int3(int(g.x)*along,int(g.y),int(g.z)); if(along==2) c.x+=(c.y+c.z+l.how.y)&1; if(any(c>=l.cells.xyz)) return; int i=l.cells.w+at(c,l.cells);

// The pressures around a cell, each as much as it counts.
static float around(device const float* p,device const float4* counts,int3 c,int i,int4 n) {
  float4 own=counts[i];
  float sum=0;
  if(own.x>0) sum+=own.x*p[i-1];
  if(own.y>0) sum+=own.y*p[i-n.x];
  if(own.z>0) sum+=own.z*p[i-n.x*n.y];
  if(c.x+1<n.x) { float k=counts[i+1].x; if(k>0) sum+=k*p[i+1]; }
  if(c.y+1<n.y) { float k=counts[i+n.x].y; if(k>0) sum+=k*p[i+n.x]; }
  if(c.z+1<n.z) { float k=counts[i+n.x*n.y].z; if(k>0) sum+=k*p[i+n.x*n.y]; }
  return sum;
}
// The same for a cell of the next level, which stands for eight: what they count by together, and half of that for the longer way.
kernel void waterJoin(TANK,device float4* counts [[buffer(3)]],LEVEL,device const uint* live [[buffer(5)]],uint3 g [[thread_position_in_grid]]) {
  const int along=1;
  THERE
  float4 sum=0;
  // Where a cell stands for a whole block, only those in the list have been worked out.
  if(l.how.z==0 || live[i-l.cells.w]) for(int k=0;k<8;k++) {
    int3 q=2*c+corner(k);
    if(any(q>=l.above.xyz)) continue;
    float4 one=counts[l.above.w+at(q,l.above)];
    sum.w+=one.w;
    for(int a=0;a<3;a++) { if((k>>a)&1) sum.w-=2*one[a]; else sum[a]+=one[a]; }
  }
  counts[i]=0.5f*sum;
}
// Every other cell from its neighbours, then the rest.
kernel void waterBegin(TANK,device const float4* counts [[buffer(3)]],LEVEL,device float* x [[buffer(5)]],device const float* b [[buffer(6)]],uint3 g [[thread_position_in_grid]]) {
  const int along=1;
  THERE
  float own=counts[i].w;
  x[i]=own>1e-6f && ((c.x+c.y+c.z+l.how.y)&1)==0 ? b[i]/own : 0;
}
kernel void waterRelax(TANK,device const float4* counts [[buffer(3)]],LEVEL,device float* x [[buffer(5)]],device const float* b [[buffer(6)]],uint3 g [[thread_position_in_grid]]) {
  const int along=2;
  THERE
  float own=counts[i].w;
  if(own>1e-6f) x[i]=(b[i]+around(x,counts,c,i,l.cells))/own;
}
// What is still wrong, added up for the cells of the next level.
kernel void waterRest(TANK,device const float4* counts [[buffer(3)]],LEVEL,device const float* x [[buffer(5)]],device float* b [[buffer(6)]],device const uint* live [[buffer(7)]],
  uint3 g [[thread_position_in_grid]]) {
  const int along=1;
  THERE
  float sum=0;
  if(l.how.z==0 || live[i-l.cells.w]) for(int k=0;k<8;k++) {
    int3 q=2*c+corner(k);
    if(any(q>=l.above.xyz)) continue;
    int j=l.above.w+at(q,l.above);
    float own=counts[j].w;
    if(own>1e-6f) sum+=b[j]+around(x,counts,q,j,l.above)-own*x[j];
  }
  b[i]=sum;
}
kernel void waterRefine(TANK,device const float4* counts [[buffer(3)]],LEVEL,device float* x [[buffer(5)]],uint3 g [[thread_position_in_grid]]) {
  const int along=1;
  THERE
  if(counts[i].w>1e-6f) x[i]+=x[l.above.w+at(c/2,l.above)];
}

// Sums over the grid: a thread for each row of a block, then one that adds up their parts.
#define ROW threadgroup float4* parts [[threadgroup(0)]],uint3 g [[thread_position_in_grid]],uint own [[thread_index_in_threadgroup]]
static float4 all64(threadgroup float4* parts) { float4 sum=0; for(int k=0;k<64;k++) sum+=parts[k]; return sum; }

// How a solid with a mass takes part in the balance of a cell: how much its speed and its turning bring into it.
struct Hold { float3 speed,spin; };
static Hold holds(device const float4* open,device const uint* whose,int3 c,int i,int4 n,uint who,float3 middle) {
  Hold h={0,0};
  int3 on=int3(1,n.x,n.x*n.y);
  for(int a=0;a<3;a++) for(int up=0;up<2;up++) {
    int side=up ? i+on[a] : i;
    float s=1-open[side][a];
    if(s<=0 || owner(whose[side],a)!=who) continue;
    float3 r=float3(c)+0.5f-middle, axis=0;
    r[a]=float(c[a]+up)-middle[a];
    axis[a]=up ? -s : s;
    h.speed+=axis;
    h.spin+=cross(r,axis);
  }
  return h;
}
// What the water does to a solid with so much pressure in each cell, for one block beside it. The first time it is only what the pressure is more at its skin than in the middle of the cells.
kernel void waterGrip(constant Tank& t [[buffer(0)]],device const float4* open [[buffer(1)]],device const uint* whose [[buffer(2)]],device const float4* counts [[buffer(3)]],
  device const float* press [[buffer(4)]],device const float* away [[buffer(5)]],device const uint2* pairs [[buffer(6)]],device const Mover* movers [[buffer(7)]],
  device float4* grips [[buffer(8)]],constant uint& first [[buffer(9)]],device const uint* live [[buffer(10)]],ROW) {
  uint pair=g.z/8;
  uint2 what=pairs[pair];
  float3 push=0, turn=0;
  if(live[what.y]) {
    int3 c=blockAt(what.y,t)*SIDE+int3(0,int(g.y),int(g.z%8));
    int3 n=int3(1,t.cells.x,t.cells.x*t.cells.y);
    float3 middle=movers[what.x].place.xyz;
    for(int x=0;x<SIDE;x++,c.x++) {
      int i=at(c,t.cells);
      if(counts[i].w<=0) continue;
      Hold h=holds(open,whose,c,i,t.cells,what.x,middle);
      float p;
      if(first) {
        float d=0;
        float3 way=0;
        for(int k=0;k<8;k++) { float o=away[i+(k&1)*n.x+((k>>1)&1)*n.y+(k>>2)*n.z]; d+=0.125f*o; way+=o*float3((k&1) ? 1 : -1,(k&2) ? 1 : -1,(k&4) ? 1 : -1); }
        float l=length(way);
        p=l>1e-6f ? -d*dot(way/l,t.pull.xyz) : 0;
      } else p=press[i];
      push-=p*h.speed;
      turn-=p*h.spin;
    }
  }
  parts[own]=float4(push,0);
  parts[64+own]=float4(turn,0);
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if(own==0) { grips[2*pair]=all64(parts); grips[2*pair+1]=all64(parts+64); }
}
// What that does to its speed.
kernel void waterHeave(device const Load* loads [[buffer(1)]],device const float4* grips [[buffer(2)]],device Mover* gives [[buffer(3)]],device Mover* movers [[buffer(4)]],
  constant uint& what [[buffer(5)]],uint k [[thread_position_in_grid]]) {
  Load l=loads[k];
  float3 push=0, turn=0;
  for(uint j=l.which.y;j<l.which.y+l.which.z;j++) { push+=grips[2*j].xyz; turn+=grips[2*j+1].xyz; }
  uint s=l.which.x;
  Mover m=movers[s];
  m.speed=float4(l.mass.x*push,0);
  m.spin=float4(dot(l.x.xyz,turn),dot(l.y.xyz,turn),dot(l.z.xyz,turn),0);
  gives[s]=m;
  // From the first time on it goes with that, and at last with all.
  if(what!=1) { movers[s].speed+=m.speed; movers[s].spin+=m.spin; }
}
kernel void waterTurn(TANK,device const float4* counts [[buffer(3)]],device const float* way [[buffer(4)]],device float* turned [[buffer(5)]],device float* sums [[buffer(6)]],
  device const float4* open [[buffer(7)]],device const uint* whose [[buffer(8)]],device const Mover* gives [[buffer(9)]],device const uint* touch [[buffer(10)]],ROW) {
  uint slot=g.z/8;
  float sum=0;
  if(slot<state[LIVE]) {
    uint block=list[slot], floats=touch[block]&uint(t.room.w);
    int3 c=blockAt(block,t)*SIDE+int3(0,int(g.y),int(g.z%8));
    int3 n=int3(1,t.cells.x,t.cells.x*t.cells.y);
    for(int x=0;x<SIDE;x++,c.x++) {
      int i=at(c,t.cells);
      float w=counts[i].w, r=0;
      if(w>0) {
        r=w*way[i]-around(way,counts,c,i,t.cells);
        if(floats) for(int a=0;a<3;a++) for(int up=0;up<2;up++) {
          int side=up ? i+n[a] : i;
          float s=1-open[side][a];
          uint who=owner(whose[side],a);
          if(s<=0 || who>=WALL || !((floats>>who)&1)) continue;
          float3 p=float3(c)+0.5f;
          p[a]=float(c[a]+up);
          float v=s*goes(gives[who],p)[a];
          r-=up ? -v : v;
        }
        sum+=r*way[i];
      }
      turned[i]=r;
    }
  }
  parts[own]=float4(sum,0,0,0);
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if(own==0) sums[slot]=all64(parts).x;
}
kernel void waterDot(TANK,device const float* a [[buffer(3)]],device const float* b [[buffer(4)]],device const float4* counts [[buffer(5)]],device float* sums [[buffer(6)]],ROW) {
  uint slot=g.z/8;
  float sum=0;
  if(slot<state[LIVE]) {
    int i=at(blockAt(list[slot],t)*SIDE+int3(0,int(g.y),int(g.z%8)),t.cells);
    for(int x=0;x<SIDE;x++,i++) if(counts[i].w>0) sum+=a[i]*b[i];
  }
  parts[own]=float4(sum,0,0,0);
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if(own==0) sums[slot]=all64(parts).x;
}
kernel void waterFold(constant Tank& t [[buffer(0)]],device const float* sums [[buffer(6)]],device float* folds [[buffer(7)]],uint i [[thread_position_in_grid]]) {
  float sum=0;
  for(uint k=64*i;k<min(64*i+64,t.count.y);k++) sum+=sums[k];
  folds[i]=sum;
}
// The numbers of the search: what is left, how far to go and how much of the last way to keep.
struct Search { float left,far,last,first; };
kernel void waterSeek(constant Tank& t [[buffer(0)]],device const float* folds [[buffer(7)]],device Search& s [[buffer(8)]],constant uint& what [[buffer(9)]],uint i [[thread_position_in_grid]]) {
  if(i>0) return;
  float sum=0;
  for(uint k=0;k<(t.count.y+63)/64;k++) sum+=folds[k];
  if(what==0) { s.left=sum; s.first=sum; s.last=0; s.far=0; }
  else if(what==1) s.far=sum>1e-20f && s.left>1e-12f*s.first ? s.left/sum : 0;
  else { s.last=s.left>1e-20f && s.far>0 ? sum/s.left : 0; s.left=sum; }
}
kernel void waterStride(TANK,device float* press [[buffer(3)]],device float* wrong [[buffer(4)]],device const float* way [[buffer(5)]],device const float* turned [[buffer(6)]],
  device const float4* counts [[buffer(7)]],device const Search& s [[buffer(8)]],uint3 g [[thread_position_in_grid]]) {
  CELL
  if(counts[i].w<=0) return;
  press[i]+=s.far*way[i];
  wrong[i]-=s.far*turned[i];
}
kernel void waterWay(TANK,device const float* guess [[buffer(3)]],device float* way [[buffer(5)]],device const float4* counts [[buffer(7)]],device const Search& s [[buffer(8)]],
  uint3 g [[thread_position_in_grid]]) {
  CELL
  way[i]=counts[i].w<=0 ? 0 : s.last>0 ? guess[i]+s.last*way[i] : guess[i];
}

// MARK: back to the particles

kernel void waterPush(TANK,device const float4* open [[buffer(3)]],device const float2* level [[buffer(4)]],device const float* press [[buffer(5)]],device float4* speed [[buffer(6)]],
  uint3 g [[thread_position_in_grid]]) {
  CELL
  float4 v=speed[i];
  uint known=as_type<uint>(v.w);
  int3 n=int3(1,t.cells.x,t.cells.x*t.cells.y);
  float2 here=level[i];
  for(int a=0;a<3;a++) {
    if(open[i][a]<=0 || c[a]==0) continue;
    float2 there=level[i-n[a]];
    bool wet=isWet(here), before=isWet(there);
    if(isPocket(here) || isPocket(there)) { v[a]=0; known|=1u<<a; continue; }
    if(wet) v[a]-=before ? press[i]-press[i-n[a]] : press[i]/toSurface(here.x,there.x);
    else if(before) v[a]+=press[i-n[a]]/toSurface(there.x,here.x);
    if(wet || before) known|=9u<<a;
  }
  v.w=as_type<float>(known);
  speed[i]=v;
}
// How far the particles are moved apart. Through what is closed they are not.
kernel void waterApart(TANK,device const float4* open [[buffer(3)]],device const float2* level [[buffer(4)]],device const float* press [[buffer(5)]],device float4* apart [[buffer(7)]],
  uint3 g [[thread_position_in_grid]]) {
  CELL
  float4 v=0;
  int3 n=int3(1,t.cells.x,t.cells.x*t.cells.y);
  float2 here=level[i];
  for(int a=0;a<3;a++) {
    if(open[i][a]<=0 || c[a]==0) continue;
    float2 there=level[i-n[a]];
    bool wet=isWet(here), before=isWet(there);
    if(isPocket(here) || isPocket(there)) continue;
    float far=0;
    if(wet) far=before ? press[i-n[a]]-press[i] : -press[i]/toSurface(here.x,there.x);
    else if(before) far=press[i-n[a]]/toSurface(there.x,here.x);
    v[a]=clamp(far,-1.f,1.f);
  }
  apart[i]=v;
}
// What is not known yet is as the known around it.
kernel void waterReach(TANK,device const float4* speed [[buffer(3)]],device float4* next [[buffer(4)]],uint3 g [[thread_position_in_grid]]) {
  CELL
  float4 v=speed[i];
  uint known=as_type<uint>(v.w);
  if((known&7)!=7) {
    float3 sum=0, many=0;
    for(int a=0;a<3;a++) for(int up=-1;up<2;up+=2) {
      int3 to=c;
      to[a]+=up;
      if(to[a]<0 || to[a]>=t.cells[a]) continue;
      float4 o=speed[at(to,t.cells)];
      uint bits=as_type<uint>(o.w);
      for(int b=0;b<3;b++) if((bits>>b)&1) { sum[b]+=o[b]; many[b]+=1; }
    }
    for(int b=0;b<3;b++) if(!((known>>b)&1) && many[b]>0) { v[b]=sum[b]/many[b]; known|=1u<<b; }
    v.w=as_type<float>(known);
  }
  next[i]=v;
}
// The way out of what is solid, in the middle of cell `c`. The last cells of the grid have no corners beyond it.
static float3 wayOut(device const float* away,int3 c,int4 cells) {
  float3 way=0;
  int i=at(c,cells);
  int3 n=select(int3(1,cells.x,cells.x*cells.y),int3(0),c+1>=cells.xyz);
  for(int k=0;k<8;k++) way+=away[i+(k&1)*n.x+((k>>1)&1)*n.y+(k>>2)*n.z]*float3((k&1) ? 1 : -1,(k&2) ? 1 : -1,(k&4) ? 1 : -1);
  float l=length(way);
  return l>1e-6f ? way/l : float3(0);
}
// Through a closed side water does not go: there it has the speed of the solid along the way out of it, and its own across.
kernel void waterHold(TANK,device const float4* open [[buffer(3)]],device const uint* whose [[buffer(4)]],device const float* away [[buffer(5)]],device const Mover* movers [[buffer(6)]],
  device const float4* speed [[buffer(7)]],device float4* next [[buffer(8)]],uint3 g [[thread_position_in_grid]]) {
  CELL
  float4 v=speed[i];
  uint known=as_type<uint>(v.w);
  for(int a=0;a<3;a++) {
    if(open[i][a]>0 || c[a]==0) continue;
    int3 before=c;
    before[a]-=1;
    uint who=owner(whose[i],a);
    float3 p=float3(c)+0.5f, u=0, out=wayOut(away,c,t.cells)+wayOut(away,before,t.cells);
    p[a]=float(c[a]);
    float3 solid=who<WALL ? goes(movers[who],p) : float3(0);
    float l=length(out);
    if(!((known>>a)&1) || l<1e-3f) { v[a]=solid[a]; known|=1u<<a; continue; }
    out/=l;
    u[a]=v[a];
    for(int b=0;b<3;b++) if(b!=a) {
      // On the four sides across.
      float sum=0, many=0;
      for(int k=0;k<4;k++) {
        int3 to=c;
        if(k&1) to[a]-=1;
        if(k&2) to[b]+=1;
        if(to[b]>=t.cells[b]) continue;
        float4 o=speed[at(to,t.cells)];
        if((as_type<uint>(o.w)>>b)&1) { sum+=o[b]; many+=1; }
      }
      u[b]=many>0 ? sum/many : solid[b];
    }
    v[a]=u[a]-out[a]*dot(out,u-solid);
  }
  v.w=as_type<float>(known);
  next[i]=v;
}

static float along(device const float4* speed,constant Tank& t,float3 p,int a,float other) {
  Eight e=eight(p,a);
  float sum=0, many=0;
  for(int k=0;k<8;k++) {
    // At the end of the room the corner after it may lie beyond the grid. It counts by nothing.
    float4 v=speed[at(min(e.low+corner(k),t.cells.xyz-1),t.cells)];
    if((as_type<uint>(v.w)>>a)&1) { float w=weight(e.part,k); sum+=w*v[a]; many+=w; }
  }
  return many>1e-4f ? sum/many : other;
}
static float3 speedAt(device const float4* speed,constant Tank& t,float3 p,float3 other) {
  p=clamp(p,float3(1),float3(t.room.xyz));
  return float3(along(speed,t,p,0,other.x),along(speed,t,p,1,other.y),along(speed,t,p,2,other.z));
}
static float awayAt(device const float* away,constant Tank& t,float3 p,thread float3& out) {
  int3 low=clamp(int3(floor(p)),int3(0),t.cells.xyz-2);
  float3 part=p-float3(low);
  float sum=0;
  out=0;
  for(int k=0;k<8;k++) { float d=away[at(low+corner(k),t.cells)]; sum+=weight(part,k)*d; out+=slope(part,k)*d; }
  float l=length(out);
  out=l>1e-6f ? out/l : float3(0,1,0);
  return sum;
}
kernel void waterMove(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device float4* places [[buffer(3)]],device float4* ways [[buffer(4)]],
  device Bend* bends [[buffer(5)]],device const float4* speed [[buffer(6)]],device const int* sums [[buffer(7)]],device const float* away [[buffer(8)]],
  device const uint* whose [[buffer(9)]],device const Mover* movers [[buffer(10)]],device atomic_uint* marks [[buffer(11)]],device const float4* apart [[buffer(2)]],
  uint i [[thread_position_in_grid]]) {
  if(i>=state[HERE]) return;
  float3 p=places[i].xyz, own=ways[i].xyz, v=0, shift, against=0;
  Bend bend;
  float turns=0;
  for(int a=0;a<3;a++) {
    Eight e=eight(p,a);
    float sum=0, many=0, was=0, manyWere=0;
    float u[8];
    uint all=0, wet=0;
    for(int k=0;k<8;k++) {
      int c=at(e.low+corner(k),t.cells);
      float4 s=speed[c];
      float w=weight(e.part,k);
      bool known=(as_type<uint>(s.w)>>a)&1;
      u[k]=s[a];
      wet|=((as_type<uint>(s.w)>>(3+a))&1)<<k;
      if(known) {
        all|=1u<<k;
        sum+=w*s[a]; many+=w;
        if(sums[8*c+a]>0) { was+=w*(s[a]-as_type<float>(sums[8*c+3+a])); manyWere+=w; }
      }
    }
    float now=many>1e-4f ? sum/many : own[a]+t.pull[a];
    float3 slopes=0, sure=0;
    for(int k=0;k<8;k++) if((all>>k)&1) { float3 one=slope(e.part,k)*(u[k]-now); slopes+=one; if((wet>>k)&1) sure+=one; }
    float changed=manyWere>1e-4f ? own[a]+was/manyWere : now;
    against[a]=changed-now;
    v[a]=mix(now,changed,t.keep.x);
    half4 b=half4(half3(clamp(slopes,-4.f,4.f)),0);
    turns+=length_squared(sure);
    if(a==0) bend.x=b; else if(a==1) bend.y=b; else bend.z=b;
  }
  // First apart from others where there are too many. Then along the way that the water goes, a cell at a time and not into anything solid, which goes on meanwhile.
  for(int a=0;a<3;a++) {
    Eight e=eight(p,a);
    float far=0;
    for(int k=0;k<8;k++) far+=weight(e.part,k)*apart[at(e.low+corner(k),t.cells)][a];
    shift[a]=far;
  }
  uint who=whose[at(int3(p),t.cells)]>>24;
  float3 rides=who<WALL ? goes(movers[who],p) : float3(0), to=p+shift, out, u=speedAt(speed,t,to,v);
  int n=clamp(int(ceil(length(u))),1,int(t.keep.z));
  for(int k=0;k<n;k++) {
    if(k>0) u=speedAt(speed,t,to,v);
    float part=1/float(n);
    float3 two=speedAt(speed,t,to+0.5f*part*u,v), three=speedAt(speed,t,to+0.75f*part*two,v), go=part*(2*u+3*two+4*three)/9;
    float far=length(go);
    if(far>1) go/=far;
    to+=go;
    float3 rode=rides*float(k+1)*part;
    for(int j=0;j<2;j++) {
      float d=awayAt(away,t,clamp(to-rode,float3(0),float3(t.cells.xyz)-1),out);
      if(d>=0.1f) break;
      to+=(0.1f-d)*out;
      float into=dot(v-rides,out);
      if(into<0) v-=into*out;
    }
  }
  for(int a=0;a<3;a++) {
    if((t.cells.w>>(2*a))&1) to[a]=max(to[a],1.02f);
    if((t.cells.w>>(2*a+1))&1) to[a]=min(to[a],float(t.room[a])-0.02f);
  }
  bool in=isIn(to,t) && all(isfinite(to)) && all(isfinite(v));
  places[i]=float4(in ? to : float3(-1),places[i].w);
  // And how fast the water a cell away goes against it. Over the surface the grid only guesses.
  ways[i]=float4(v,min(sqrt(length_squared(against)+turns),t.keep.z));
  bends[i]=bend;
  if(in) atomic_fetch_or_explicit(&marks[blockOf(int3(to),t)],1u,memory_order_relaxed);
}

// MARK: spray, foam and bubbles

// Small balls beside the water, after Ihmsen and others 2012, "Unified Spray, Foam and Air Bubbles for Particle-Based Fluids": they come where water is torn or takes air with it, and what
// one is goes by how full the cells around it are. They take nothing from the water and do nothing to it.

// Three even numbers below 1 for three whole ones (Jarzynski and Olano 2020, "Hash Functions for GPU Rendering").
static float3 chance(uint3 v) {
  v=v*1664525u+1013904223u;
  v.x+=v.y*v.z; v.y+=v.z*v.x; v.z+=v.x*v.y;
  v^=v>>16;
  v.x+=v.y*v.z; v.y+=v.z*v.x; v.z+=v.x*v.y;
  return float3(v>>8)*(1.0f/16777216.0f);
}
// How wild it is where a particle is, for air that it takes with it and for what is torn off, both from 0 to 1.
static float2 wild(constant Tank& t,constant Froth& f,device const float2* level,float3 p,float4 way) {
  int3 c=int3(p), n=int3(1,t.cells.x,t.cells.x*t.cells.y);
  int i=at(c,t.cells);
  float v=length_squared(way.xyz), stirred=saturate((way.w-f.cuts.x)/f.cuts.y), fast=saturate((v-f.cuts.z)/(f.cuts.w-f.cuts.z));
  if(stirred<=0 && fast<=0) return 0;
  float own=fullOf(level[i]), sum=own, open=own<0.35f ? 1 : 0;
  float3 slope=0;
  for(int a=0;a<3;a++) for(int up=-1;up<2;up+=2) {
    if(c[a]+up<0 || c[a]+up>=t.cells[a]) continue;
    float one=fullOf(level[i+up*n[a]]);
    sum+=one;
    slope[a]+=float(up)*one;
    if(one<0.35f) open=1;
    else if(open<0.5f && c[a]+2*up>=0 && c[a]+2*up<t.cells[a] && fullOf(level[i+2*up*n[a]])<0.35f) open=0.5f;
  }
  // An even surface has half of the seven cells full. A crest has less, and goes out of the water.
  float crest=saturate((0.42f-sum/7)/0.25f), steep=length(slope);
  float out=steep>0.2f ? saturate(-dot(slope,way.xyz)/(steep*sqrt(max(v,1e-12f)))/0.6f) : 1;
  return float2(stirred*open,crest*fast*out);
}
// How many balls of each kind that makes of a particle.
static uint2 many(float2 rates,float2 wild,float3 chance) { return min(uint2(rates*wild+chance.xy),uint2(4)); }

kernel void waterBear(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],constant Froth& f [[buffer(2)]],device const float4* places [[buffer(3)]],
  device const float4* ways [[buffer(4)]],device const float2* level [[buffer(5)]],device uint* births [[buffer(6)]],device atomic_uint* told [[buffer(7)]],uint g [[thread_position_in_grid]]) {
  uint sum=0;
  float caught=0, fast=0;
  for(uint i=64*g;i<min(64*g+64,state[HERE]);i++) {
    float2 w=wild(t,f,level,places[i].xyz,ways[i]);
    if(w.x+w.y<=0) continue;
    uint2 n=many(f.rates.xy,w,chance(uint3(as_type<uint>(places[i].w),as_type<uint>(f.rise.w),0)));
    sum+=n.x+n.y;
    caught+=w.x;
    fast+=w.x*ways[i].w;
  }
  births[g]=sum;
  if(caught>0) {
    atomic_fetch_add_explicit(&told[CAUGHT],uint(caught*1024+0.5f),memory_order_relaxed);
    atomic_fetch_add_explicit(&told[WILD],uint(fast*256+0.5f),memory_order_relaxed);
  }
}
// Into a ring, over the oldest. Where there are too many, every second or third is left out, or as many as it takes.
kernel void waterLay(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],constant Froth& f [[buffer(2)]],device const float4* places [[buffer(3)]],
  device const float4* ways [[buffer(4)]],device const float2* level [[buffer(5)]],device const uint* starts [[buffer(6)]],device Bead* beads [[buffer(7)]],uint g [[thread_position_in_grid]]) {
  uint each=max((state[BORN]+f.count.y-1)/f.count.y,1u), k=starts[g];
  for(uint i=64*g;i<min(64*g+64,state[HERE]);i++) {
    float2 w=wild(t,f,level,places[i].xyz,ways[i]);
    if(w.x+w.y<=0) continue;
    uint number=as_type<uint>(places[i].w), step=as_type<uint>(f.rise.w);
    uint2 n=many(f.rates.xy,w,chance(uint3(number,step,0)));
    for(uint j=0;j<n.x+n.y;j++,k++) {
      if(k%each) continue;
      float3 one=chance(uint3(number,step,1+2*j)), other=chance(uint3(number,step,2+2*j)), way=ways[i].xyz;
      if(j>=n.x) way=way*(0.8f+0.4f*other.x)+0.3f*length(way)*(chance(uint3(number,step,64+j))-0.5f);
      float3 p=places[i].xyz+one-0.5f;
      Bead b;
      b.place=float4(p,isIn(p,t) ? f.rates.z*(0.5f+other.y) : 0);
      b.way=float4(way,float(j<n.x ? FOAM : SPRAY)+min(f.rates.w*(0.5f+other.z),0.24f));
      beads[(state[NEXT]+k/each)%f.count.x]=b;
    }
  }
}
kernel void waterNext(device uint* state [[buffer(1)]],constant Froth& f [[buffer(2)]],device atomic_uint* told [[buffer(7)]],uint i [[thread_position_in_grid]]) {
  if(i>0) return;
  uint each=max((state[BORN]+f.count.y-1)/f.count.y,1u), laid=(state[BORN]+each-1)/each;
  // Nothing is left of them without water.
  state[NEXT]=state[HERE]>0 ? (state[NEXT]+laid)%f.count.x : 0;
  atomic_fetch_add_explicit(&told[LAID],laid,memory_order_relaxed);
}
// How full it is around a place, and in yzw how fast the water goes there, where there is any.
static float4 waterAt(constant Tank& t,device const uint* live,device const float2* level,device const float4* speed,float3 p,float3 other) {
  float4 out=float4(0,other);
  for(int a=0;a<4;a++) {
    Eight e=eight(p,a);
    float sum=0, many=0;
    for(int k=0;k<8;k++) {
      int3 c=e.low+corner(k);
      if(any(c<0) || any(c>=t.cells.xyz) || !live[blockOf(c,t)]) continue;
      int i=at(c,t.cells);
      float w=weight(e.part,k);
      if(a==3) sum+=w*min(fullOf(level[i]),1.f);
      else { float4 v=speed[i]; if((as_type<uint>(v.w)>>a)&1) { sum+=w*v[a]; many+=w; } }
    }
    if(a==3) out.x=sum; else if(many>1e-4f) out[a+1]=sum/many;
  }
  return out;
}
kernel void waterDrift(constant Tank& t [[buffer(0)]],device const uint* live [[buffer(1)]],constant Froth& f [[buffer(2)]],device const Solid* solids [[buffer(3)]],
  device const uint* touch [[buffer(4)]],device const float2* level [[buffer(5)]],device const float4* speed [[buffer(6)]],device atomic_uint* told [[buffer(7)]],device Bead* beads [[buffer(8)]],
  device const uint* state [[buffer(9)]],uint i [[thread_position_in_grid]]) {
  Bead b=beads[i];
  if(b.place.w<=0) return;
  if(state[HERE]==0) { beads[i].place.w=0; return; }
  float3 p=b.place.xyz, v=b.way.xyz;
  float r=radiusOf(b), h=t.box.w;
  int was=int(b.way.w);
  float4 water=waterAt(t,live,level,speed,p,v);
  float full=water.x;
  // What flies has to get a little deeper to be caught than what floats to get off.
  int kind=full<(was==SPRAY ? 0.3f : 0.1f) ? SPRAY : full>0.85f ? BUBBLE : FOAM;
  float struck=0;
  if(kind==SPRAY) {
    // The air holds it back by the square of its speed, taken where the step ends.
    float3 against=v-f.wind.xyz;
    v=f.wind.xyz+against/(1+f.wind.w*length(against)/r)+t.pull.xyz;
    b.place.w-=0.25f*t.pull.w;
  } else {
    if(was==SPRAY) {
      float fast=length(v-water.yzw);
      if(fast>f.cuts.x) { struck=fast; b.place.w*=0.25f; }
    }
    v=water.yzw;
    if(kind==BUBBLE) { v+=f.rise.xyz; b.place.w-=0.25f*t.pull.w; }
    else {
      // It lies on the water.
      float up=length(f.rise.xyz);
      if(up>0) v+=f.rise.xyz/up*0.2f*(full-0.5f);
      b.place.w-=t.pull.w;
    }
  }
  float far=length(v);
  if(far>t.keep.z) v*=t.keep.z/far;
  p+=v;
  bool gone=!all(isfinite(p));
  if(!gone) {
    for(int a=0;a<3;a++) for(int up=0;up<2;up++) {
      float side=up ? float(t.room[a])-r : 1+r;
      if(up ? p[a]<=side : p[a]>=side) continue;
      if(!((t.cells.w>>(2*a+up))&1)) { if(up ? p[a]>=float(t.room[a]) : p[a]<1) gone=true; continue; }
      p[a]=side;
      if(kind==SPRAY) { struck=length(v); gone=true; }
    }
    if(!gone) for(uint bits=touch[blockOf(int3(p),t)];bits;bits&=bits-1) {
      uint s=ctz(bits);
      float3 q=t.box.xyz+h*p;
      float d=outside(solids[s],q)/h-r;
      if(d>=0) continue;
      if(kind==SPRAY) { struck=length(v); gone=true; break; }
      float e=0.05f*h;
      float3 out=float3(outside(solids[s],q+float3(e,0,0)),outside(solids[s],q+float3(0,e,0)),outside(solids[s],q+float3(0,0,e)))/h-r-d;
      float l=length(out);
      if(l>1e-6f) p-=d*out/l;
    }
    if(!isIn(p,t)) gone=true;
  }
  if(struck>0) {
    atomic_fetch_add_explicit(&told[HITS],1u,memory_order_relaxed);
    atomic_fetch_add_explicit(&told[FAST],uint(min(struck,8.f)*1024+0.5f),memory_order_relaxed);
    atomic_fetch_add_explicit(&told[LARGE],uint(r*4096+0.5f),memory_order_relaxed);
  }
  if(gone) b.place.w=0;
  if(b.place.w>0) atomic_fetch_add_explicit(&told[KINDS+kind],1u,memory_order_relaxed); else b.place.w=0;
  b.place.xyz=gone ? float3(2) : p;
  b.way=float4(v,float(kind)+r);
  beads[i]=b;
}
kernel void waterBeads(constant float& rate [[buffer(0)]],device const Bead* beads [[buffer(1)]],device uint4* picture [[buffer(2)]],uint i [[thread_position_in_grid]]) {
  picture[i]=pack(beads[i],rate);
}

// MARK: what the processor is told

// Of 256 particles: the squares of their speeds, how high they are, how many, and the square of the fastest.
kernel void waterNote(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device const float4* places [[buffer(3)]],device const float4* ways [[buffer(4)]],
  device float4* notes [[buffer(5)]],uint i [[thread_position_in_grid]]) {
  float4 sum=0;
  for(uint k=256*i;k<min(256*i+256,state[HERE]);k++) if(places[k].x>=0) {
    float v=length_squared(ways[k].xyz);
    sum+=float4(v,places[k].y-1,1,0);
    sum.w=max(sum.w,v);
  }
  notes[i]=sum;
}
kernel void waterReport(constant Tank& t [[buffer(0)]],device const uint* state [[buffer(1)]],device const uint* marks [[buffer(3)]],device uint* bits [[buffer(4)]],
  device const Search& s [[buffer(5)]],device uint* report [[buffer(6)]],uint i [[thread_position_in_grid]]) {
  uint all=0;
  for(uint k=0;k<32;k++) if(32*i+k<uint(t.blocks.w) && marks[32*i+k]) all|=1u<<k;
  bits[i]=all;
  if(i==0) { report[0]=state[HERE]; report[1]=state[LIVE]; report[2]=as_type<uint>(s.first); report[3]=as_type<uint>(s.left); report[4]=state[NEXT]; }
}
kernel void waterPicture(constant float& rate [[buffer(0)]],device const float4* places [[buffer(1)]],device const float4* ways [[buffer(2)]],device Packed* picture [[buffer(3)]],
  uint i [[thread_position_in_grid]]) { picture[i]=pack(places[i].xyz,float4(ways[i].xyz*rate,0)); }
