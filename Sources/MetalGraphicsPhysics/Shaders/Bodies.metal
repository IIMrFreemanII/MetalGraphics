#include "Bodies.h"
using namespace bodies;
// A tick of solid bodies (docs/Physics.md): what may touch, colours for the pairs that do (their points are found in Contacts.metal), and small steps with soft contacts.
//
// It begins with the bodies as they were (`before`) and the rows of the last tick, and leaves both as they are: what it works out goes into others. So when something is missing, there is
// not enough memory, say, it sets HALT, all that comes after does nothing, and the processor gives the same tick again. Everything adds up to the same bits every time, in whatever order
// the threads run: lists are put in order, and where threads meet they only add whole numbers or take the greatest.
//
// Small steps after Catto, Solver2D (2024), and Macklin and others, Small Steps in Physics Simulation (2019). Colours: of all new rows at a body the one with the highest number takes one.

#define RELAXED memory_order_relaxed
#define WORLD constant World& w [[buffer(0)]]
#define STATE device float4* s [[buffer(1)]]
#define DIMS device const float4* dims [[buffer(2)]]
#define TAGS device const uint4* tags [[buffer(3)]]
#define PASS constant uint4& pass [[buffer(4)]]
#define CTL device atomic_uint* ctl [[buffer(5)]]
#define ID uint id [[thread_position_in_grid]]

// MARK: how it begins

// bids: which colours are taken at each body, and twice the highest number of a row there. given: what pushes each body from outside in this tick, only looked at when anything does: how
// much faster it goes by that, and the N·m·s that turn it.
kernel void bodyStart(WORLD,STATE,CTL,device const float4* before [[buffer(9)]],device float4* given [[buffer(11)]],device atomic_uint* bids [[buffer(13)]],device atomic_uint* hits [[buffer(14)]],ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x;
  for(uint k=0;k<4;k++) s[k*n+id]=before[k*n+id];
  for(uint k=0;k<3;k++) atomic_store_explicit(bids+k*n+id,0,RELAXED);
  // What pushes from outside and how hard groups are hit is one for the whole tick.
  if(w.exact.z>0) return;
  if(id>=w.count.y) atomic_store_explicit(hits+id-w.count.y,0,RELAXED);
  if(w.pushes.x>0) { given[id]=0; given[n+id]=0; }
}
kernel void bodyClear(WORLD,CTL,device atomic_uint* heads [[buffer(9)]],ID) {
  if(isHalted(ctl)) return;
  // In how many parts the tick is done its first look says.
  if(id>0 && id<NUMBERS && (id!=LOOKS || w.exact.z==0)) atomic_store_explicit(ctl+id,0,RELAXED);
  if(id<w.count.w) atomic_store_explicit(heads+id,NONE,RELAXED);
}
// What moves by itself pushes others and is pushed by none. leads: four times four numbers for each: where it is at the end of the tick with its number, how it is turned there, and how fast
// it goes and turns. It takes on its speed before the first small step (0), and after each one it is as far as it has come by then: after the last exactly where it has to be.
kernel void bodyLead(WORLD,STATE,device const float4* leads [[buffer(3)]],PASS,CTL,device const float4* before [[buffer(9)]],ID) {
  if(id>=w.pushes.w || isHalted(ctl)) return;
  uint n=w.count.x,i=as_type<uint>(leads[4*id].w);
  if(pass.x==0) {
    s[2*n+i].xyz=leads[4*id+2].xyz;
    s[3*n+i].xyz=leads[4*id+3].xyz;
  } else if(pass.x+w.exact.z*(w.pushes.z/w.exact.w)<w.pushes.z) {
    s[i].xyz=before[i].xyz+(float(pass.x)*w.pull.w)*leads[4*id+2].xyz;
    s[n+i]=turned(s[n+i],w.pull.w*leads[4*id+3].xyz);
  } else {
    float4 q=leads[4*id+1];
    s[i].xyz=leads[4*id].xyz;
    s[n+i]=dot(q,before[n+i])<0 ? -q : q;
  }
}
// The groups that no longer hold from this tick on: 1 for each of them in `frees`.
kernel void bodyFree(WORLD,STATE,DIMS,CTL,device const uint* frees [[buffer(8)]],ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x,first=w.count.y;
  if(id>=first) { if(frees[id-first]!=0) s[id].w=0; }
  else if(s[id].w<0) {
    uint c=uint(dims[2*n+id].w);
    if(c>=first && frees[c-first]!=0) s[id].w=-s[id].w;
  }
}
// What is another whole from this tick on because ties gave way: three rows for each. One that stands for what hangs together now is put where the one has it that it came off from, and goes on
// as that does; for another only 1 over its mass changes.
kernel void bodyRegroup(WORLD,STATE,CTL,device const float4* moves [[buffer(8)]],device const float4* before [[buffer(9)]],ID) {
  if(id>=w.ties.w || isHalted(ctl)) return;
  uint n=w.count.x,i=as_type<uint>(moves[3*id].w),c=as_type<uint>(moves[3*id+2].y);
  float light=moves[3*id+2].x;
  if(c==NONE) { s[i].w=light; return; }
  float3 r=turn(before[n+c],moves[3*id].xyz),spin=before[3*n+c].xyz;
  s[i]=float4(before[c].xyz+r,light);
  s[n+i]=normalize(times(before[n+c],moves[3*id+1]));
  s[2*n+i]=float4(before[2*n+c].xyz+cross(spin,r),0);
  s[3*n+i]=float4(spin,0);
}
// What pushes bodies in this tick, one for each, of four times four numbers: N·s with the number of the body, N·m·s, and how much faster it goes and turns beside that. What may touch is
// looked for with all of it; the small steps then take equal shares, or what lies there would slide a little in the first of them however well it holds.
kernel void bodyPush(WORLD,STATE,DIMS,CTL,device const float4* pushes [[buffer(8)]],device float4* given [[buffer(11)]],ID) {
  if(id>=w.pushes.x || isHalted(ctl)) return;
  uint n=w.count.x,i=as_type<uint>(pushes[4*id].w);
  if(s[i].w<=0) return;
  float3 v=s[i].w*pushes[4*id].xyz+pushes[4*id+2].xyz,gives=dims[n+i].xyz,t=pushes[4*id+1].xyz;
  if(any(pushes[4*id+3].xyz!=0)) t+=stopping(s[n+i],gives,pushes[4*id+3].xyz);
  given[i]=float4(v,0);
  given[n+i]=float4(t,0);
  s[2*n+i].xyz+=v;
  s[3*n+i].xyz+=turning(s[n+i],gives)*t;
}
static uint hit(float push,float4 group) { return uint(clamp(push/max(group.x*group.y,1e-9f),0.0f,2.0f)*65536); }
// What a group holds hands it on, all in one thread, for several may be of one group.
kernel void bodyPushHeld(WORLD,STATE,DIMS,CTL,device const float4* pushes [[buffer(8)]],device float4* given [[buffer(11)]],device atomic_uint* hits [[buffer(14)]],ID) {
  if(id>0 || isHalted(ctl)) return;
  uint n=w.count.x;
  for(uint k=0;k<w.pushes.x;k++) {
    uint i=as_type<uint>(pushes[4*k].w);
    if(s[i].w>=0) continue;
    uint c=ownerOf(i,n,s,dims);
    float3 v=pushes[4*k].xyz-pushes[4*k+2].xyz/s[i].w,t=pushes[4*k+1].xyz+stopping(s[n+i],dims[n+i].xyz,pushes[4*k+3].xyz)+cross(s[i].xyz-s[c].xyz,v);
    given[c].xyz+=s[c].w*v;
    given[n+c].xyz+=t;
    s[2*n+c].xyz+=s[c].w*v;
    s[3*n+c].xyz+=turning(s[n+c],dims[n+c].xyz)*t;
    if(c>=w.count.y) atomic_fetch_add_explicit(hits+c-w.count.y,hit(length(v),dims[2*n+c]),RELAXED);
  }
}

// MARK: what may touch

// Bodies lie in cells that are at least as large as the way they sweep in the tick, each in the one where its middle is, on one of 32 levels: a level has cells of twice the side of the one
// below. Each body looks in the cells around it on its own level and on all above that anyone is on. On the last level there is one cell for everything.
static float sideOf(constant World& w,uint level) { return level>=31 ? FAR : w.grid.x*as_type<float>((level+112)<<23); }
static uint levelOf(constant World& w,float size) { return uint(clamp(int(as_type<uint>(size*w.grid.y)>>23)-111,0,31)); }
static int3 cellAt(constant World& w,uint level,float3 p) { return level>=31 ? int3(0) : int3(floor(p*(w.grid.y*as_type<float>((142-level)<<23)))); }
static uint bucket(constant World& w,uint level,int3 at) {
  uint3 v=as_type<uint3>(at)*uint3(73856093u,19349663u,83492791u);
  return shuffle(v.x^v.y^v.z^(level*0x9e3779b9u))&(w.count.w-1);
}
// bounds: the middle of what a body sweeps with its level, or below 0 for what is in no cell; half its sides; and the way it goes.
kernel void bodyReach(WORLD,STATE,DIMS,TAGS,CTL,device float4* bounds [[buffer(8)]],ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x,i=id,kind=tags[i].x;
  if(kind==PLANE || kind==GROUP) { bounds[i]=float4(0,0,0,-1); return; }
  float4 q=s[n+i];
  float3 d=dims[i].xyz,h;
  float reach=dims[n+i].w,dt=w.grid.z;
  if(kind==BALL) h=float3(d.x);
  else if(kind==CAPSULE) h=abs(turn(q,float3(0,d.y,0)))+d.x;
  else h=abs(turn(q,float3(d.x,0,0)))+abs(turn(q,float3(0,d.y,0)))+abs(turn(q,float3(0,0,d.z)));
  uint c=ownerOf(i,n,s,dims);
  float3 move=0;
  if(s[c].w!=0) {
    float3 spin=s[3*n+c].xyz;
    move=(s[2*n+c].xyz+w.pull.xyz*dt+cross(spin,s[i].xyz-s[c].xyz))*dt;
    if(kind!=BALL) h=min(h+length(spin)*reach*dt,float3(reach));
  } else if(w.pushes.w>0) {
    // By itself, and nothing pulls it down.
    float3 spin=s[3*n+c].xyz;
    move=(s[2*n+c].xyz+cross(spin,s[i].xyz-s[c].xyz))*dt;
    if(kind!=BALL) h=min(h+length(spin)*reach*dt,float3(reach));
  }
  h+=NEAR+0.5f*abs(move);
  uint level=levelOf(w,2*max(h.x,max(h.y,h.z)));
  bounds[i]=float4(s[i].xyz+0.5f*move,float(level));
  bounds[n+i]=float4(h,0);
  bounds[2*n+i]=float4(move,0);
  atomic_fetch_or_explicit(ctl+LEVELS,1u<<level,RELAXED);
}
kernel void bodyInsert(WORLD,CTL,device const float4* bounds [[buffer(8)]],device atomic_uint* heads [[buffer(9)]],device uint* next [[buffer(10)]],ID) {
  if(isHalted(ctl) || bounds[id].w<0) return;
  uint level=uint(bounds[id].w);
  next[id]=atomic_exchange_explicit(heads+bucket(w,level,cellAt(w,level,bounds[id].xyz)),id,RELAXED);
}
// lists: the planes, then for each body where its own list begins and after the last where that ends, then those lists: with whom it does not touch.
static bool mayMeet(uint i,uint j,uint n,uint planes,device const float4* s,device const float4* dims,device const uint4* tags,device const uint* lists) {
  uint a=ownerOf(i,n,s,dims),b=ownerOf(j,n,s,dims);
  if(a==b || (s[a].w==0 && s[b].w==0)) return false;
  if(!(tags[i].z&tags[j].w) || !(tags[j].z&tags[i].w)) return false;
  for(uint k=lists[planes+i];k<lists[planes+i+1];k++) if(lists[k]==j) return false;
  return true;
}
// Whether two boxes meet on their ways.
static bool passes(uint i,uint j,uint n,device const float4* bounds) {
  float3 h=bounds[n+i].xyz+bounds[n+j].xyz,d=bounds[j].xyz-bounds[i].xyz;
  if(any(abs(d)>h)) return false;
  float3 a=bounds[2*n+i].xyz,b=bounds[2*n+j].xyz,m=b-a;
  h-=0.5f*(abs(a)+abs(b));
  d-=0.5f*m;
  float from=0,till=1;
  for(uint k=0;k<3;k++) {
    float speed=abs(m[k])<1e-9f ? 1e-9f : m[k],x=(-h[k]-d[k])/speed,y=(h[k]-d[k])/speed;
    from=max(from,min(x,y));
    till=min(till,max(x,y));
  }
  return from<=till;
}
static bool isOver(uint i,uint j,uint n,device const float4* s,device const float4* bounds) {
  float3 N=turn(s[n+j],float3(0,1,0)),move=bounds[2*n+i].xyz,p=bounds[i].xyz-0.5f*move,h=bounds[n+i].xyz-0.5f*abs(move);
  return dot(N,p-s[j].xyz)-dot(abs(N),h)+min(0.0f,dot(N,move))>0;
}
static void sift(device uint4* p,uint at,uint count) {
  uint v=p[at].y;
  while(2*at+1<count) {
    uint k=2*at+1;
    if(k+1<count && p[k+1].y>p[k].y) k++;
    if(p[k].y<=v) break;
    p[at].y=p[k].y;
    at=k;
  }
  p[at].y=v;
}
// Each pair once: the body on the lower level finds the other, on the same level the one with the lower number. All that a body finds lie together, in order.
constant uint FEW=48;
kernel void bodyFind(WORLD,STATE,DIMS,TAGS,CTL,device uint4* pairs [[buffer(6)]],device uint2* spans [[buffer(7)]],device const float4* bounds [[buffer(8)]],
  device const uint* heads [[buffer(9)]],device const uint* next [[buffer(10)]],device const uint* lists [[buffer(11)]],ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x,i=id,planes=w.count.z,found=0,place=0;
  spans[i]=uint2(0,0);
  if(bounds[i].w<0) return;
  uint own=uint(bounds[i].w),some[FEW];
  float3 p=bounds[i].xyz,h=bounds[n+i].xyz;
  // When there are more than a few, it goes around a second time and puts them down.
  for(uint round=0;round<2;round++) {
    found=0;
    for(uint k=0;k<planes;k++) {
      uint j=lists[k];
      if(!mayMeet(i,j,n,planes,s,dims,tags,lists) || isOver(i,j,n,s,bounds)) continue;
      if(round==0 && found<FEW) some[found]=j;
      if(round==1) pairs[place+found]=uint4(i,j,NONE,0);
      found++;
    }
    uint levels=atomic_load_explicit(ctl+LEVELS,RELAXED)>>own<<own;
    while(levels!=0) {
      uint level=ctz(levels);
      levels&=levels-1;
      float3 around=h+0.5f*sideOf(w,level);
      int3 low=cellAt(w,level,p-around),high=cellAt(w,level,p+around);
      for(int z=low.z;z<=high.z;z++) for(int y=low.y;y<=high.y;y++) for(int x=low.x;x<=high.x;x++) {
        int3 at=int3(x,y,z);
        for(uint j=heads[bucket(w,level,at)];j!=NONE;j=next[j]) {
          if((level==own && j<=i) || uint(bounds[j].w)!=level || !passes(i,j,n,bounds)) continue;
          if(any(cellAt(w,level,bounds[j].xyz)!=at) || !mayMeet(i,j,n,planes,s,dims,tags,lists)) continue;
          if(round==0 && found<FEW) some[found]=j;
          if(round==1) pairs[place+found]=uint4(i,j,NONE,0);
          found++;
        }
      }
    }
    if(round==0) {
      if(found==0) return;
      place=atomic_fetch_add_explicit(ctl+PAIRS,found,RELAXED);
      if(place+found>w.room.x) { atomic_fetch_or_explicit(ctl+HALT,MORE_PAIRS,RELAXED); return; }
      spans[i]=uint2(place,found);
      if(found<=FEW) break;
    }
  }
  if(found<=FEW) {
    for(uint k=1;k<found;k++) {
      uint j=some[k],at=k;
      while(at>0 && some[at-1]>j) { some[at]=some[at-1]; at--; }
      some[at]=j;
    }
    for(uint k=0;k<found;k++) pairs[place+k]=uint4(i,some[k],NONE,0);
  } else {
    device uint4* all=pairs+place;
    for(uint k=found/2;k>0;k--) sift(all,k-1,found);
    for(uint k=found-1;k>0;k--) {
      uint j=all[0].y;
      all[0].y=all[k].y;
      all[k].y=j;
      sift(all,0,k);
    }
  }
}

// MARK: how much comes next

// Groups of 64 threads, but for the pairs without a colour, which one thread takes.
static void send(device uint* sizes,uint k,uint count) { sizes[3*k]=(count+63)/64; sizes[3*k+1]=1; sizes[3*k+2]=1; }
// After the search, and after the points are found. bins: how many rows each colour has, where these begin among those that are put in order, and how many of them are laid down.
kernel void bodySizes(WORLD,PASS,CTL,device uint* bins [[buffer(11)]],device uint* sizes [[buffer(12)]],ID) {
  if(id>0) return;
  bool halted=isHalted(ctl);
  if(pass.x==0) {
    send(sizes,OF_PAIRS,halted ? 0 : atomic_load_explicit(ctl+PAIRS,RELAXED));
    if(halted) for(uint k=1;k<SIZES;k++) send(sizes,k,0);
    return;
  }
  if(pass.x==2) {
    // Where something thin and fast comes near another the tick is given again in parts (bodyShare).
    if(w.exact.z==0 && (atomic_load_explicit(ctl+HALT,RELAXED)&~MORE_PARTS)==0 && max(1u,atomic_load_explicit(ctl+LOOKS,RELAXED))!=w.exact.w) {
      atomic_fetch_or_explicit(ctl+HALT,OTHER_LOOKS,RELAXED);
      halted=true;
    }
    uint parts=halted ? 0 : atomic_load_explicit(ctl+PARTS,RELAXED);
    bool few=parts<=FEW_PARTS;
    send(sizes,OF_PARTS,few ? 64*parts : 0);
    send(sizes,OF_MANY_PARTS,few ? 0 : parts);
    return;
  }
  send(sizes,OF_ROWS,halted ? 0 : atomic_load_explicit(ctl+ROWS,RELAXED));
  send(sizes,OF_FRESH,halted ? 0 : atomic_load_explicit(ctl+FRESH,RELAXED));
  for(uint k=0;k<96;k++) bins[k]=0;
}
kernel void bodyRanges(WORLD,CTL,device uint* bins [[buffer(11)]],device uint* sizes [[buffer(12)]],ID) {
  if(id>0) return;
  uint sum=0,most=0;
  for(uint c=0;c<32;c++) {
    bins[32+c]=sum;
    bins[64+c]=0;
    sum+=bins[c];
    if(bins[c]>0 && c<LAST) most=c+1;
  }
  atomic_store_explicit(ctl+COLOURS,most,RELAXED);
  atomic_store_explicit(ctl+LEFT,bins[LAST],RELAXED);
  if(most>w.room.z) atomic_fetch_or_explicit(ctl+HALT,MORE_COLOURS,RELAXED);
  bool halted=isHalted(ctl),bounces=atomic_load_explicit(ctl+BOUNCES,RELAXED)!=0;
  if(halted) { send(sizes,OF_ROWS,0); send(sizes,OF_FRESH,0); }
  for(uint c=0;c<32;c++) {
    uint count=halted ? 0 : c==LAST ? min(bins[c],1u) : bins[c];
    send(sizes,OF_COLOURS+c,count);
    send(sizes,OF_BOUNCES+c,bounces ? count : 0);
  }
}

// MARK: colours

kernel void bodyBid(WORLD,STATE,PASS,CTL,device const Row* rows [[buffer(7)]],device atomic_uint* bids [[buffer(13)]],device const uint2* fresh [[buffer(14)]],ID) {
  if(id>=atomic_load_explicit(ctl+FRESH,RELAXED)) return;
  uint2 f=fresh[id];
  uint4 code=rows[f.x].code;
  if(colourOf(code.z)!=PALE) return;
  uint a=code.x&0xffff,b=code.x>>16,own=(1+(pass.x&1))*w.count.x;
  if(s[a].w>0) atomic_fetch_max_explicit(bids+own+a,f.y,RELAXED);
  if(s[b].w>0) atomic_fetch_max_explicit(bids+own+b,f.y,RELAXED);
}
kernel void bodyTake(WORLD,STATE,PASS,CTL,device Row* rows [[buffer(7)]],device atomic_uint* bids [[buffer(13)]],device const uint2* fresh [[buffer(14)]],ID) {
  if(id>=atomic_load_explicit(ctl+FRESH,RELAXED)) return;
  uint2 f=fresh[id];
  uint4 code=rows[f.x].code;
  uint a=code.x&0xffff,b=code.x>>16,n=w.count.x,own=(1+(pass.x&1))*n,other=3*n-own;
  bool A=s[a].w>0,B=s[b].w>0;
  if(colourOf(code.z)==PALE && (!A || atomic_load_explicit(bids+own+a,RELAXED)==f.y) && (!B || atomic_load_explicit(bids+own+b,RELAXED)==f.y)) {
    uint taken=(A ? atomic_load_explicit(bids+a,RELAXED) : 0)|(B ? atomic_load_explicit(bids+b,RELAXED) : 0);
    // Without one that is free it no longer stands in the way of others.
    uint c=min(ctz(~taken),LAST);
    rows[f.x].code.z=coloured(code.z,c);
    if(c<LAST) {
      if(A) atomic_fetch_or_explicit(bids+a,1u<<c,RELAXED);
      if(B) atomic_fetch_or_explicit(bids+b,1u<<c,RELAXED);
    }
  }
  // Nothing is bid yet for the round after this one.
  if(A) atomic_store_explicit(bids+other+a,0,RELAXED);
  if(B) atomic_store_explicit(bids+other+b,0,RELAXED);
}
kernel void bodyCount(CTL,device Row* rows [[buffer(7)]],device atomic_uint* bins [[buffer(11)]],ID) {
  if(id>=atomic_load_explicit(ctl+ROWS,RELAXED)) return;
  uint z=rows[id].code.z,c=colourOf(z);
  if(c==BEHIND) return;
  if(c==PALE) { c=LAST; rows[id].code.z=coloured(z,c); }
  atomic_fetch_add_explicit(bins+c,1,RELAXED);
}
kernel void bodySort(CTL,device const Row* rows [[buffer(7)]],device uint* sorted [[buffer(10)]],device atomic_uint* bins [[buffer(11)]],ID) {
  if(id>=atomic_load_explicit(ctl+ROWS,RELAXED)) return;
  uint c=colourOf(rows[id].code.z);
  if(c==BEHIND) return;
  sorted[atomic_load_explicit(bins+32+c,RELAXED)+atomic_fetch_add_explicit(bins+64+c,1,RELAXED)]=id;
}
// Those without a colour in an order that is the same every time, but not that of their numbers: a row of things that lean on each other would always be solved from one end.
static uint rankOf(uint at,device const Row* rows) { return shuffle(rows[at].code.y); }
static void siftRows(device uint* p,device const Row* rows,uint at,uint count) {
  uint x=p[at],v=rankOf(x,rows);
  while(2*at+1<count) {
    uint k=2*at+1;
    if(k+1<count && rankOf(p[k+1],rows)>rankOf(p[k],rows)) k++;
    if(rankOf(p[k],rows)<=v) break;
    p[at]=p[k];
    at=k;
  }
  p[at]=x;
}
kernel void bodyOrder(device const Row* rows [[buffer(7)]],device uint* sorted [[buffer(10)]],device const uint* bins [[buffer(11)]],ID) {
  if(id>0) return;
  uint count=bins[LAST];
  device uint* p=sorted+bins[32+LAST];
  for(uint k=count/2;k>0;k--) siftRows(p,rows,k-1,count);
  for(uint k=count;k>1;k--) {
    uint x=p[0];
    p[0]=p[k-1];
    p[k-1]=x;
    siftRows(p,rows,0,k-1);
  }
}

// MARK: small steps

// Gravity, a share of what pushes from outside, and all that the rows pushed a body with in the last small step once more: `base` is how fast it was before that (1). In the first one of a tick
// they push it themselves, for they are new, and what pushes from outside is there already (0); in the first one after another look only the rows are new (2).
kernel void bodyPull(WORLD,STATE,DIMS,PASS,CTL,device float4* base [[buffer(8)]],device const float4* given [[buffer(13)]],ID) {
  uint n=w.count.x,i=id;
  if(s[i].w<=0 || isHalted(ctl)) return;
  float3 v=s[2*n+i].xyz,spin=s[3*n+i].xyz,more=0,turns=0;
  if(pass.x==1) { more=v-base[i].xyz; turns=spin-base[n+i].xyz; }
  if(w.pushes.x>0) {
    float share=1/float(w.pushes.z);
    if(pass.x==0) share-=1;
    v+=share*given[i].xyz;
    if(any(given[n+i].xyz!=0)) spin+=share*(turning(s[n+i],dims[n+i].xyz)*given[n+i].xyz);
  }
  v+=w.pull.xyz*w.pull.w;
  base[i]=float4(v,0);
  base[n+i]=float4(spin,0);
  s[2*n+i].xyz=v+more;
  s[3*n+i].xyz=spin+turns;
}
// A body that is not even around spins on without a push, but not around the same axis: what stays is how hard it is to stop. By the middle of the step, so that it gets no faster by that.
kernel void bodyDrift(WORLD,STATE,DIMS,CTL,device float4* base [[buffer(8)]],ID) {
  uint n=w.count.x,i=id;
  if(s[i].w<=0 || isHalted(ctl)) return;
  float h=w.pull.w;
  float4 q=s[n+i];
  float3 spin=s[3*n+i].xyz,gives=dims[n+i].xyz;
  s[i].xyz+=h*s[2*n+i].xyz;
  float least=min(gives.x,min(gives.y,gives.z)),most=max(gives.x,max(gives.y,gives.z)),fast=h*length(spin);
  if(most-least<1e-4f*most || fast<1e-5f || fast>0.5f) { s[n+i]=turned(q,h*spin); return; }
  float3 held=turn(q,turn(back(q),spin)/gives);
  float4 half_=turned(q,0.5f*h*spin);
  float3 mean=turning(half_,gives)*held;
  float4 p=turned(q,h*mean);
  float3 then=turning(p,gives)*held;
  s[n+i]=p;
  s[3*n+i].xyz=then;
  base[n+i].xyz+=then-spin;
}

// Where the points of a row go along: all scenes but old ones. How that goes is seen once, as it begins: while the points of what comes down take turns its spin swings to and fro, and a push that
// is taken back in another place than it was given would leave it turning.
static void pressAlong(constant World& w,device Row* rows,device const Arms* arms,uint at,uint how,thread Mover& a,thread Mover& b,float3 ma,float3 mb,float4 da,float4 db,float3 apart) {
  uint4 code=rows[at].code;
  uint count=pointsOf(code.z),goes=goesOf(code.z);
  float4 N=rows[at].normal,soft=code.z>>28!=0 ? softened(w,code.z) : w.soft;
  float3 u=N.xyz;
  // It pushes where the point is by the middle of the step: an arm that stays as it was leads what lies on a turntable off along a straight line.
  float h=w.pull.w,ahead=how==APART ? 0.5f*h : 0.0f,all=0;
  float3 spins=goes==1 ? ahead*a.w : float3(0),slips=apart+ahead*(a.v-b.v);
  // Each point moves the others: when that is much it goes over them once more, and when something comes down fast until it is even, or what falls flat would tip to the side of its first corner.
  for(uint round=0;round<MORE_ROUNDS;round++) {
    float most=0,changed=0;
    all=0;
    for(uint k=0;k<count;k++) {
      float4 x=arms[at].ra[k],f=rows[at].push[k];
      float3 ra=x.xyz,rb=arms[at].rb[k].xyz,to_=0,on=0;
      if(goes==1) to_=moved(da,ra);
      if(goes<3) on=moved(db,rb);
      float gap=x.w+dot(u,(ma+to_)-(mb+on)),back_=0,share=1,keep=0;
      ra+=to_;
      ra+=cross(spins,ra);
      if(goes<3) rb=slips+ra;
      if(gap>0) back_=gap/h;
      else if(how==APART) { back_=max(soft.x*min(0.0f,gap+SINK),-soft.w); share=soft.y; keep=soft.z; }
      float to=max(0.0f,f.w-share*(dot(u,speedAt(a,b,ra,rb))+back_)/gives(a,b,ra,rb,u)-keep*f.w);
      push(a,b,ra,rb,(to-f.w)*u);
      // Friction: against the way it slides, but no more than its share of what presses.
      float3 v=speedAt(a,b,ra,rb),slides=v-u*dot(u,v),rubs=f.xyz-slides/gives(a,b,ra,rb,unit(slides,beside(u)));
      rubs-=u*dot(u,rubs);
      rubs*=min(1.0f,N.w*to/max(length(rubs),1e-10f));
      push(a,b,ra,rb,rubs-f.xyz);
      rows[at].push[k]=float4(rubs,to);
      all+=to;
      most=max(most,max(to,f.w));
      changed=max(changed,max(abs(to-f.w),length(rubs-f.xyz)));
    }
    if(goes>1) {
      // It rolls on more than a point, so that holds it back around any axis, by a share of what presses.
      float3 was=rows[at].push[3].xyz,spin=a.w-b.w,d=unit(spin,u),t=was-spin/max(dot(d,a.turns*d+b.turns*d),1e-10f);
      t*=min(1.0f,arms[at].ra[3].w*all/max(length(t),1e-10f));
      twist(a,b,t-was);
      rows[at].push[3]=float4(t,0);
    }
    if(round==0 ? changed<=EVEN*most : changed*(a.m+b.m)<=SLOW) break;
  }
  if(how!=REST) return;
  for(uint k=0;k<count;k++) if(rows[at].push[k].w>0) code.z|=8u<<k;
  if(goes==1 && count>1) {
    // What lies flat loses a little when it rocks, as something round does when it rolls: by a share of what presses, and by half of how wide it lies across the way that it turns.
    float3 spin=a.w-b.w;
    spin-=u*dot(u,spin);
    float3 d=unit(spin,beside(u)),e=cross(u,d);
    float least=FAR,most=-FAR;
    for(uint k=0;k<count;k++) { float x=dot(arms[at].ra[k].xyz,e); least=min(least,x); most=max(most,x); }
    twist(a,b,-min(length(spin)/max(dot(d,a.turns*d+b.turns*d),1e-10f),0.5f*w.spring.z*all*(most-least))*d);
  }
  code.w=as_type<uint>(as_type<float>(code.w)+all);
  rows[at].code=code;
}

// `along` is known when this is compiled: whether the points of a row go along with what they are on.
static void press(constant World& w,device float4* s,device const float4* before,device const float4* dims,device Row* rows,device const Arms* arms,uint at,uint how,bool along) {
  uint n=w.count.x;
  uint4 code=rows[at].code;
  uint i=code.x&0xffff,j=code.x>>16,count=pointsOf(code.z),goes=along ? goesOf(code.z) : 0;
  float bounce=bounceOf(code.z,along);
  if(how==BOUNCE && bounce==0) return;
  float4 N=rows[at].normal;
  float3 u=N.xyz;
  Mover a=moverOf(i,n,s,dims),b=moverOf(j,n,s,dims);
  if(how==AGAIN) {
    for(uint k=0;k<count;k++) { float4 f=rows[at].push[k]; push(a,b,arms[at].ra[k].xyz,arms[at].rb[k].xyz,f.xyz+f.w*u); }
    if(goes>1) twist(a,b,rows[at].push[3].xyz);
  } else if(how==BOUNCE) {
    float sum=0;
    for(uint k=0;k<count;k++) {
      float3 ra=arms[at].ra[k].xyz,rb=arms[at].rb[k].xyz;
      float fast=arms[at].rb[k].w,f=rows[at].push[k].w;
      if(!(code.z>>(3+k)&1) || fast>-0.7f) continue;
      float more=max(-f,-(dot(u,speedAt(a,b,ra,rb))+bounce*fast)/gives(a,b,ra,rb,u));
      push(a,b,ra,rb,more*u);
      sum+=more;
    }
    rows[at].code.w=as_type<uint>(as_type<float>(code.w)+sum);
  } else {
    float h=w.pull.w;
    float4 da=between(s[n+i],before[n+i]),db=between(s[n+j],before[n+j]);
    float3 ma=s[i].xyz-before[i].xyz,mb=s[j].xyz-before[j].xyz;
    if(along) { pressAlong(w,rows,arms,at,how,a,b,ma,mb,da,db,s[i].xyz-s[j].xyz); leave(a,i,n,s); leave(b,j,n,s); return; }
    // Each point moves the others: when that is much it goes over them once more, or what comes down on an edge would tip to the side of its first corner.
    for(uint round=0;round<ROUNDS;round++) {
      float most=0,changed=0;
      for(uint k=0;k<count;k++) {
        float4 x=arms[at].ra[k],f=rows[at].push[k];
        float3 ra=x.xyz,rb=arms[at].rb[k].xyz;
        float gap=x.w+dot(u,(ma+turn(da,ra)-ra)-(mb+turn(db,rb)-rb)),back_=0,share=1,keep=0;
        if(gap>0) back_=gap/h;
        else if(how==APART) { back_=max(w.soft.x*min(0.0f,gap+SINK),-w.soft.w); share=w.soft.y; keep=w.soft.z; }
        float to=max(0.0f,f.w-share*(dot(u,speedAt(a,b,ra,rb))+back_)/gives(a,b,ra,rb,u)-keep*f.w);
        push(a,b,ra,rb,(to-f.w)*u);
        // Friction: against the way it slides, but no more than its share of what presses.
        float3 v=speedAt(a,b,ra,rb),slides=v-u*dot(u,v),rubs=f.xyz-slides/gives(a,b,ra,rb,unit(slides,beside(u)));
        rubs-=u*dot(u,rubs);
        rubs*=min(1.0f,N.w*to/max(length(rubs),1e-10f));
        push(a,b,ra,rb,rubs-f.xyz);
        rows[at].push[k]=float4(rubs,to);
        most=max(most,max(to,f.w));
        changed=max(changed,max(abs(to-f.w),length(rubs-f.xyz)));
      }
      if(changed<=EVEN*most) break;
    }
    if(how==REST) {
      float sum=0;
      for(uint k=0;k<count;k++) { float to=rows[at].push[k].w; sum+=to; if(to>0) code.z|=8u<<k; }
      code.w=as_type<uint>(as_type<float>(code.w)+sum);
      rows[at].code=code;
    }
  }
  leave(a,i,n,s);
  leave(b,j,n,s);
}
kernel void bodyPress(WORLD,STATE,DIMS,PASS,device Row* rows [[buffer(7)]],device const float4* before [[buffer(9)]],device const uint* sorted [[buffer(10)]],
  device const uint* bins [[buffer(11)]],device const Arms* arms [[buffer(15)]],ID) {
  if(id<bins[pass.x]) press(w,s,before,dims,rows,arms,sorted[bins[32+pass.x]+id],pass.y,false);
}
kernel void bodyPressLast(WORLD,STATE,DIMS,PASS,device Row* rows [[buffer(7)]],device const float4* before [[buffer(9)]],device const uint* sorted [[buffer(10)]],
  device const uint* bins [[buffer(11)]],device const Arms* arms [[buffer(15)]],ID) {
  if(id>0) return;
  for(uint k=0;k<bins[LAST];k++) press(w,s,before,dims,rows,arms,sorted[bins[32+LAST]+k],pass.y,false);
}
// A row with those that belong to it.
static void pressAll(constant World& w,device float4* s,device const float4* before,device const float4* dims,device Row* rows,device const Arms* arms,uint at,uint how) {
  uint last=at;
  while((rows[last].code.z&GOES_ON)!=0) last++;
  for(uint k=at;k<=last;k++) press(w,s,before,dims,rows,arms,k,how,true);
}
kernel void bodyPressAlong(WORLD,STATE,DIMS,PASS,device Row* rows [[buffer(7)]],device const float4* before [[buffer(9)]],device const uint* sorted [[buffer(10)]],
  device const uint* bins [[buffer(11)]],device const Arms* arms [[buffer(15)]],ID) {
  if(id<bins[pass.x]) pressAll(w,s,before,dims,rows,arms,sorted[bins[32+pass.x]+id],pass.y);
}
kernel void bodyPressAlongLast(WORLD,STATE,DIMS,PASS,device Row* rows [[buffer(7)]],device const float4* before [[buffer(9)]],device const uint* sorted [[buffer(10)]],
  device const uint* bins [[buffer(11)]],device const Arms* arms [[buffer(15)]],ID) {
  if(id>0) return;
  for(uint k=0;k<bins[LAST];k++) pressAll(w,s,before,dims,rows,arms,sorted[bins[32+LAST]+k],pass.y);
}

// MARK: how it ends

// What a group holds goes where that has it.
kernel void bodyEnd(WORLD,STATE,DIMS,CTL,ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x,i=id;
  if(s[i].w<0) {
    uint c=ownerOf(i,n,s,dims);
    float3 r=turn(s[n+c],dims[2*n+i].xyz);
    s[i].xyz=s[c].xyz+r;
    s[n+i]=normalize(times(s[n+c],dims[3*n+i]));
    s[2*n+i].xyz=s[2*n+c].xyz+cross(s[3*n+c].xyz,r);
    s[3*n+i].xyz=s[3*n+c].xyz;
  }
  if(isLost(s[i]) || isLost(s[n+i]) || isLost(s[2*n+i]) || isLost(s[3*n+i]) || any(abs(s[i].xyz)>=1e6f)) atomic_fetch_or_explicit(ctl+HALT,LOST,RELAXED);
}
// How hard what a group holds was hit in the tick, in parts of what it takes.
kernel void bodyHits(WORLD,DIMS,CTL,device const Row* rows [[buffer(7)]],device atomic_uint* hits [[buffer(14)]],ID) {
  if(id>=atomic_load_explicit(ctl+ROWS,RELAXED)) return;
  uint4 code=rows[id].code;
  uint n=w.count.x,a=code.x&0xffff,b=code.x>>16;
  if(a>=w.count.y) atomic_fetch_add_explicit(hits+a-w.count.y,hit(as_type<float>(code.w),dims[2*n+a]),RELAXED);
  if(b>=w.count.y) atomic_fetch_add_explicit(hits+b-w.count.y,hit(as_type<float>(code.w),dims[2*n+b]),RELAXED);
}
// broken: for the processor, the groups that no longer hold. It frees what they held and gives the tick again.
kernel void bodyBreak(WORLD,STATE,CTL,device uint* broken [[buffer(8)]],device const uint* hits [[buffer(14)]],ID) {
  uint c=w.count.y+id;
  if(c>=w.count.x || s[c].w<=0 || (atomic_load_explicit(ctl+HALT,RELAXED)&~(BREAKS|SNAPS))!=0 || hits[id]<=65536) return;
  broken[id]=1;
  atomic_fetch_or_explicit(ctl+HALT,BREAKS,RELAXED);
}
kernel void bodyRecord(WORLD,CTL,device uint* records [[buffer(8)]],ID) {
  if(id<NUMBERS) records[NUMBERS*w.pushes.y+id]=atomic_load_explicit(ctl+id,RELAXED);
}
