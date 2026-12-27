#include <metal_stdlib>
using namespace metal;

// Hair that moves. HairKernel.swift does the same in Swift, and says how it works; the tests hold the two together.

/// The most points of a guide.
constant uint MOST = 64;
/// Steps of a tick, and how often each looks for where forces come to nothing.
constant uint STEPS = 4, ROUNDS = 2;
/// The cells of the grid in which hairs feel each other, on each side.
constant uint GRID = 64;
constant float MASS = 1048576.0f, SPEED = 262144.0f;

struct Turn { float4 x, y, z; };
struct Bead { float4 place, way, hold, more; };
struct Field { float4 origin; int4 count; float4 shareOrigin; int4 shareCount; };
/// An obstacle: its own space seen from where hair is at both moments, the other way around, and its numbers.
struct Obstacle { Turn intoA, intoB, outA, outB; Field field; };
struct Numbers { uint guides, points, obstacles, bones, tick, spare; float from, to; float4 gravity, wind, rates, room; };
struct Carry { uint hairs, points, each, obstacles, bones, isHeld, first, spare; Turn into, out; };
// In normal.w how far from its root a hair is tied: `HairSeat` says it.
struct Seat { float4 place, normal; uint4 guides; float4 weights; };
struct Hold { uint a, b, c; float u, v; };

static uint scramble(uint x) { x^=x>>16; x*=0x7feb352du; x^=x>>15; x*=0x846ca68bu; return x^(x>>16); }
static uint scramble(uint x, uint seed) { return scramble(x*0x9e3779b9u+scramble(seed+0x51edu)); }
static float share(uint bits) { return float(bits>>8)*(1.0f/16777216.0f); }
static float3 three(uint bits) { return 2*float3(share(bits),share(scramble(bits+1)),share(scramble(bits+2)))-1; }
static float3 wander(uint key, float x) {
  float whole=floor(x), f=x-whole; uint i=uint(int(whole));
  float3 a=three(scramble(i,key)), b=three(scramble(i+1,key));
  return a+f*f*(3-2*f)*(b-a);
}
static float soft(float x) { float t=saturate(x); return t*t*(3-2*t); }
static float3 unit(float3 v, float3 other) { float l=length(v); return l>1e-12f ? v/l : other; }

static Turn between(Turn a, Turn b, float f) { Turn t; t.x=a.x+f*(b.x-a.x); t.y=a.y+f*(b.y-a.y); t.z=a.z+f*(b.z-a.z); return t; }
static float3 placed(Turn t, float3 p) { float4 q=float4(p,1); return float3(dot(t.x,q),dot(t.y,q),dot(t.z,q)); }
static float3 turned(Turn t, float3 p) { return float3(dot(t.x.xyz,p),dot(t.y.xyz,p),dot(t.z.xyz,p)); }
static float3 sloped(Turn t, float3 v) { return v.x*t.x.xyz+v.y*t.y.xyz+v.z*t.z.xyz; }

/// How a piece lies: along it, and across.
struct Frame { float3 x, y; };
static Frame begin(float3 x) {
  float3 a=abs(x), other = a.x<=a.y && a.x<=a.z ? float3(1,0,0) : a.y<=a.z ? float3(0,1,0) : float3(0,0,1);
  Frame f; f.x=x; f.y=unit(cross(x,other),float3(0,1,0)); return f;
}
static Frame square(float3 x, float3 y) { Frame f; f.x=x; f.y=unit(y-dot(y,x)*x,begin(x).y); return f; }
static Frame along(Frame a, float3 b) { float c=max(1+dot(a.x,b),0.01f); return square(b,a.y-dot(a.y,b)/c*(a.x+b)); }
static float3 world(Frame f, float3 v) { return v.x*f.x+v.y*f.y+v.z*cross(f.x,f.y); }
static Frame start(Bead bead, float3 d, Turn root) { Frame f=begin(bead.way.xyz); return square(unit(d,f.x),turned(root,f.y)); }
/// The shortest turn from one way to another.
static float3x3 turnTo(float3 a, float3 b) {
  float3 s=a+b; float c=1/max(1+dot(a,b),0.01f);
  return float3x3(float3(1,0,0)-c*s.x*s+2*a.x*b, float3(0,1,0)-c*s.y*s+2*a.y*b, float3(0,0,1)-c*s.z*s+2*a.z*b);
}
static float3x3 outer(float3 a, float s) { return float3x3(s*a.x*a,s*a.y*a,s*a.z*a); }
static float3x3 even(float s) { return float3x3(float3(s,0,0),float3(0,s,0),float3(0,0,s)); }
/// Of a matrix that is the same across its corner.
static float3x3 inverse(float3x3 m) {
  float3 a=cross(m[1],m[2]), b=cross(m[2],m[0]), c=cross(m[0],m[1]); float s=1/dot(c,m[2]);
  return float3x3(s*a,s*b,s*c);
}

// MARK: hairs that feel each other

kernel void hairClear(device atomic_uint* grid [[buffer(0)]], uint i [[thread_position_in_grid]]) { atomic_store_explicit(grid+i,0u,memory_order_relaxed); }

static uint cellAt(int3 low, uint e) {
  uint3 c=uint3(low+int3(int(e&1),int(e>>1&1),int(e>>2)))&(GRID-1);
  return c.x+GRID*(c.y+GRID*c.z);
}
static float3 sides(float3 f, uint e) { return float3((e&1)!=0 ? f.x : 1-f.x,(e>>1&1)!=0 ? f.y : 1-f.y,(e>>2)!=0 ? f.z : 1-f.z); }

kernel void hairGather(constant Numbers& s [[buffer(0)]], device const float4* state [[buffer(1)]], device const Bead* beads [[buffer(2)]],
                       device atomic_int* grid [[buffer(3)]], uint i [[thread_position_in_grid]]) {
  uint root=i-i%s.points; float3 p=state[2*i].xyz;
  if(i!=root) p+=state[2*root].xyz;
  float3 v=clamp(state[2*i+1].xyz,-20.0f,20.0f), q=p/s.room.x, low=floor(q), f=q-low;
  for(uint e=0;e<8;e++) {
    float3 w=sides(f,e); float a=beads[i].more.x*(w.x*w.y*w.z); uint c=4*cellAt(int3(low),e);
    atomic_fetch_add_explicit(grid+c,int(rint(a*MASS)),memory_order_relaxed);
    for(uint d=0;d<3;d++) atomic_fetch_add_explicit(grid+c+1+d,int(rint(a*v[d]*SPEED)),memory_order_relaxed);
  }
}

struct Feel { float dense; float3 slope, speed; };
static Feel feel(device const int4* grid, float3 p, float cell) {
  float3 q=p/cell, low=floor(q), f=q-low, slope=0, moved=0; float all=0;
  for(uint e=0;e<8;e++) {
    int4 c=grid[cellAt(int3(low),e)]; float3 w=sides(f,e); float m=float(c.x)/MASS, much=w.x*w.y*w.z;
    all+=much*m;
    slope+=m*float3(((e&1)!=0 ? 1 : -1)*w.y*w.z,((e>>1&1)!=0 ? 1 : -1)*w.x*w.z,((e>>2)!=0 ? 1 : -1)*w.x*w.y)/cell;
    moved+=much*float3(c.yzw)/SPEED;
  }
  float room=cell*cell*cell; Feel r;
  r.dense=all/room; r.slope=slope/room; r.speed = all>1e-9f ? moved/all : float3(0);
  return r;
}

// MARK: the body

struct Near { float distance; float3 out, speed; };

static float shareAt(Field b, float3 p, device const float* all) {
  float3 most=float3(b.shareCount.xyz-1), near=clamp((p-b.shareOrigin.xyz)/b.shareOrigin.w,float3(0),most), low=min(floor(near),most-1), f=near-low;
  int y=b.shareCount.x, z=b.shareCount.x*b.shareCount.y, i=b.shareCount.w+int(low.x)+y*int(low.y)+z*int(low.z);
  float4 a=float4(all[i],all[i+y],all[i+z],all[i+y+z]), c=a+f.x*(float4(all[i+1],all[i+y+1],all[i+z+1],all[i+y+z+1])-a);
  float2 d=c.xz+f.y*(c.yw-c.xz);
  return d.x+f.z*(d.y-d.x);
}
/// How far a place is outside, and in xyz the way out. `HairBody.sample` is the same.
static float4 outside(Field b, float3 p, device const float* all) {
  float cell=b.origin.w; float3 at=(p-b.origin.xyz)/cell, most=float3(b.count.xyz-1), near=clamp(at,float3(0),most), low=min(floor(near),most-1), f=near-low;
  int y=b.count.x, z=b.count.x*b.count.y, i=b.count.w+int(low.x)+y*int(low.y)+z*int(low.z);
  float4 a=float4(all[i],all[i+y],all[i+z],all[i+y+z]), across=float4(all[i+1],all[i+y+1],all[i+z+1],all[i+y+z+1])-a, c=a+f.x*across;
  float2 up=c.yw-c.xz, d=c.xz+f.y*up;
  float4 w=float4((1-f.y)*(1-f.z),f.y*(1-f.z),(1-f.y)*f.z,f.y*f.z);
  return float4(float3(dot(across,w),up.x+f.z*(up.y-up.x),d.y-d.x)/cell,d.x+f.z*(d.y-d.x)+cell*distance(at,near));
}
static Near nearOf(float distance, float3 slope, float3 speed) { float steep=max(length(slope),1e-9f); Near r; r.distance=distance/steep; r.out=slope/steep; r.speed=speed; return r; }

/// The bones of the skin together; far away where none has a share. `now` and `was` say which part of the way between the two moments.
static Near skinAt(device const Obstacle* obstacles, uint bones, device const float* all, float3 p, float now, float was, float h) {
  float sum=0, far=0; float3 slope=0, speed=0;
  for(uint j=0;j<bones;j++) {
    Turn into=between(obstacles[j].intoA,obstacles[j].intoB,now); Field field=obstacles[j].field;
    float3 q=placed(into,p); float w = field.shareCount.w<0 ? 1.0f : shareAt(field,q,all);
    if(!(w>0)) continue;
    float4 near=outside(field,q,all);
    sum+=w; far+=w*near.w; slope+=w*sloped(into,unit(near.xyz,float3(0,1,0)));
    speed+=w*(p-placed(between(obstacles[j].outA,obstacles[j].outB,was),q));
  }
  if(sum>1e-4f) return nearOf(far/sum,slope/sum,speed/(sum*h));
  Near none; none.distance=1e9f; none.out=float3(0,1,0); none.speed=0; return none;
}
static Near besideAt(device const Obstacle* obstacles, uint j, device const float* all, float3 p, float now, float was, float h) {
  Turn into=between(obstacles[j].intoA,obstacles[j].intoB,now); float3 q=placed(into,p); float4 near=outside(obstacles[j].field,q,all);
  return nearOf(near.w,sloped(into,unit(near.xyz,float3(0,1,0))),(p-placed(between(obstacles[j].outA,obstacles[j].outB,was),q))/h);
}

// MARK: a tick

/// What a thread knows of its guide.
struct Chain {
  packed_float3 x[MOST], v[MOST], old[MOST], push[MOST], along[MOST], bent[MOST], held[MOST], want[MOST], still[MOST];
  float3x3 byEnd[MOST], byLast[MOST];
};
static float3 get(thread const packed_float3& p) { return float3(p); }
static void touch(Near hit, float room, float3 speed, float m, float rub, float h, thread float3& force, thread float3x3& A) {
  if(!(hit.distance<room)) return;
  float stiff=4e6f*m; float3 slide=speed-hit.speed;
  rub*=m;
  force+=stiff*(room-hit.distance)*hit.out-rub*(slide-dot(slide,hit.out)*hit.out);
  A=A+outer(hit.out,stiff-rub/h)+even(rub/h);
}

// Buffers: 0 numbers, 1 the state before, 2 the state after, 3 beads, 4 the grid, 5 and 6 the roots at both moments, 7 obstacles, 8 their numbers, 9 the gap.
kernel void hairMove(constant Numbers& s [[buffer(0)]], device const float4* from [[buffer(1)]], device float4* to [[buffer(2)]],
                     device const Bead* allBeads [[buffer(3)]], device const int4* grid [[buffer(4)]], device const Turn* rootsA [[buffer(5)]],
                     device const Turn* rootsB [[buffer(6)]], device const Obstacle* obstacles [[buffer(7)]], device const float* fields [[buffer(8)]],
                     constant float& gap [[buffer(9)]], uint g [[thread_position_in_grid]]) {
  uint n=s.points, first=g*n; float h=s.gravity.w, slow=s.room.z;
  device const Bead* beads=allBeads+first; device const float4* state=from+2*first;
  Chain c; float3 foot=state[0].xyz;
  for(uint k=0;k<n;k++) { c.x[k]=packed_float3(state[2*k].xyz); c.v[k]=packed_float3(state[2*k+1].xyz); }
  c.x[0]=packed_float3(float3(0));
  Turn rootA=rootsA[g], rootB=rootsB[g]; float3 begun=beads[0].place.xyz, next=beads[1].place.xyz-begun;
  for(uint k=2;k<n;k++) {
    Feel near=feel(grid,foot+get(c.x[k]),s.room.x); float usual=max(beads[k].more.z,1e-3f);
    float3 a=-s.room.y*min(max(near.dense/usual-1.05f,0.0f),2.0f)/usual*near.slope; float much=length(a);
    if(much>50) a*=50/much;
    c.push[k]=packed_float3(a); c.along[k]=packed_float3(near.speed);
  }
  float time=float(s.tick)/120; float3 blown=unit(s.wind.xyz,float3(0)), gust=wander(77,1.5f*time-2*dot(foot,blown));
  float3 wind=s.wind.xyz+s.wind.w*length(s.wind.xyz)*float3(gust.x,0.5f*gust.y,gust.z);

  for(uint step=0;step<STEPS;step++) {
    float f0=s.from+(s.to-s.from)*float(step)/float(STEPS), f1=s.from+(s.to-s.from)*float(step+1)/float(STEPS);
    Turn before=between(rootA,rootB,f0), root=between(rootA,rootB,f1);
    {
      Frame frame=start(beads[0],get(c.x[1]),before); float3 last=get(c.x[1])/beads[0].place.w;
      for(uint i=1;i+1<n;i++) {
        float3 e=(get(c.x[i+1])-get(c.x[i]))/beads[i].place.w;
        c.bent[i]=packed_float3(e-turnTo(frame.x,world(frame,beads[i].way.xyz))*last);
        c.held[i]=packed_float3(e-turned(before,beads[i].hold.xyz));
        last=e; frame=along(frame,unit(e,frame.x));
      }
    }
    float3 now=placed(root,begun), back=foot-now;
    foot=now;
    for(uint k=0;k<n;k++) { float3 old=get(c.x[k])+back; c.old[k]=packed_float3(old); if(k>1) c.x[k]=packed_float3(old+h*get(c.v[k])); }
    c.x[1]=packed_float3(turned(root,next));
    for(uint round=0;round<ROUNDS;round++) {
      {
        Frame frame=start(beads[0],get(c.x[1]),root);
        for(uint i=1;i+1<n;i++) { c.want[i]=packed_float3(world(frame,beads[i].way.xyz)); frame=along(frame,unit(get(c.x[i+1])-get(c.x[i]),frame.x)); }
      }
      float3 ahead=beads[0].way.xyz;
      ahead=start(beads[0],get(c.x[1]),root).x;
      float3x3 vv=even(0), vp=vv, pp=vv; float3 jv=0, jp=0;
      for(uint i=n-2;i>0;i--) {
        uint k=i+1; Bead bead=beads[i]; float l=bead.place.w, shorter=beads[i-1].place.w;
        float3 there=get(c.x[k]), here=get(c.x[i]), d=there-here, d0=here-get(c.x[i-1]); float reach=max(length(d),1e-9f); float3 way=d/reach, e=d/l;
        float m=beads[k].more.x, across=m*s.rates.x, less=across-m*s.rates.y, near=m*s.rates.z; float3 old=get(c.old[k]), speed=(there-old)/h, off=speed-wind;
        float3 force=m*(s.gravity.xyz+get(c.push[k]))-(m/(h*h))*(there-(old+h*get(c.v[k])))-across*off+less*dot(way,off)*way-near*(speed-get(c.along[k]));
        float3x3 A=even(m/(h*h)+(across+near)/h)+outer(way,-less/h);
        if(s.bones>0) touch(skinAt(obstacles,s.bones,fields,foot+there,f1,f0,h),beads[k].more.y,speed,m,s.rates.w,h,force,A);
        for(uint j=s.bones;j<s.obstacles;j++) touch(besideAt(obstacles,j,fields,foot+there,f1,f0,h),max(gap,beads[k].more.y),speed,m,s.rates.w,h,force,A);
        float keep=bead.more.w, loose=keep*max(1-l/reach,0.0f), hold=bead.hold.w*(1+slow), b=bead.way.w*(1+slow);
        float3x3 turn=turnTo(i>1 ? unit(d0,ahead) : ahead,get(c.want[i]));
        float3 own=keep*(reach-l)*way+(hold*(e-turned(root,bead.hold.xyz))-bead.hold.w*slow*get(c.held[i]))/l;
        float3 bend=(b*(e-turn*(d0/shorter))-bead.way.w*slow*get(c.bent[i]))/l;
        float3x3 P=A+vv, X=P+vp, Q=X+transpose(vp)+pp+outer(way,keep-loose)+even(loose+hold/(l*l));
        float3 wu=jv-force, wq=wu+jp+own;
        float stiff=b/(l*l); float3x3 D=inverse(Q+even(stiff)), T=turn*(l/shorter); float3 all=D*(bend+wq);
        c.still[i]=packed_float3(-all); c.byEnd[i]=D*transpose(X); c.byLast[i]=D*T*stiff;
        vv=P-X*c.byEnd[i]; vp=X*c.byLast[i]; pp=transpose(T)*(Q*c.byLast[i]); jv=wu-X*all; jp=transpose(T)*(wq-Q*all);
      }
      float3 end=0, change=0;
      for(uint i=1;i+1<n;i++) { change=get(c.still[i])-c.byEnd[i]*end+c.byLast[i]*change; end+=change; c.x[i+1]=packed_float3(get(c.x[i+1])+end); }
    }
    for(uint k=2;k<n;k++) {
      float3 p=get(c.x[k]);
      if(s.bones>0) { Near near=skinAt(obstacles,s.bones,fields,foot+p,f1,f0,h); float room=beads[k].more.y; if(near.distance<room) p+=(room-near.distance)*near.out; }
      for(uint j=s.bones;j<s.obstacles;j++) { Near near=besideAt(obstacles,j,fields,foot+p,f1,f0,h); float room=max(gap,beads[k].more.y); if(near.distance<room) p+=(room-near.distance)*near.out; }
      c.x[k]=packed_float3(p);
    }
    for(uint k=0;k<n;k++) c.v[k]=packed_float3((get(c.x[k])-get(c.old[k]))/h);
  }
  device float4* out=to+2*first;
  for(uint k=0;k<n;k++) { out[2*k]=float4(k==0 ? foot : get(c.x[k]),0); out[2*k+1]=float4(get(c.v[k]),0); }
}

// MARK: all hairs along

struct Lie { float3 x, y; };
/// How a guide lies at a point, between the pieces before and after it.
static Lie lieAt(Frame before, Frame after) { Frame f=square(unit(before.x+after.x,after.x),before.y+after.y); Lie l; l.x=f.x; l.y=f.y; return l; }

/// What turned and moved every bead, from the style to where it is.
kernel void hairTurns(constant Carry& s [[buffer(0)]], device const float4* state [[buffer(1)]], device Turn* to [[buffer(2)]], device const Bead* beads [[buffer(3)]],
                      device const Turn* roots [[buffer(4)]], uint g [[thread_position_in_grid]]) {
  uint n=s.each, first=g*n; float3 foot=state[2*first].xyz;
  Frame a=begin(beads[first].way.xyz), b=start(beads[first],state[2*first+2].xyz,roots[g]);
  for(uint k=0;k<n;k++) {
    Frame a0=a, b0=b; float3 rest=beads[first+k].place.xyz, x = k==0 ? float3(0) : state[2*(first+k)].xyz;
    if(k>0 && k+1<n) { a=along(a,unit(beads[first+k+1].place.xyz-rest,a.x)); b=along(b,unit(state[2*(first+k+1)].xyz-x,b.x)); }
    Lie p=lieAt(a0,a), q=lieAt(b0,b); float3 pz=cross(p.x,p.y), qz=cross(q.x,q.y);
    float3 rx=q.x.x*p.x+q.y.x*p.y+qz.x*pz, ry=q.x.y*p.x+q.y.y*p.y+qz.y*pz, rz=q.x.z*p.x+q.y.z*p.y+qz.z*pz, off=foot+x-float3(dot(rx,rest),dot(ry,rest),dot(rz,rest));
    Turn t; t.x=float4(rx,off.x); t.y=float4(ry,off.y); t.z=float4(rz,off.z);
    to[first+k]=t;
  }
}

// Buffers: 0 numbers, 1 the hairs at rest, 2 those now, 3 seats, 4 the turns of all beads, 5 holds, 6 the skin, 7 beads, 8 obstacles, 9 their numbers, 10 how the
// roots of the guides turned, and from `first` on the skin under each: a tied hair goes over from the skin to where its tie is, and only then along with what hangs there.
kernel void hairCarry(constant Carry& s [[buffer(0)]], device const float4* rest [[buffer(1)]], device float4* to [[buffer(2)]], device const Seat* seats [[buffer(3)]],
                      device const Turn* turns [[buffer(4)]], device const Hold* holds [[buffer(5)]], device const packed_float3* skin [[buffer(6)]],
                      device const Bead* beads [[buffer(7)]], device const Obstacle* obstacles [[buffer(8)]], device const float* fields [[buffer(9)]],
                      device const Turn* roots [[buffer(10)]], uint h [[thread_position_in_grid]]) {
  uint n=s.points, each=s.each, j=0; Seat seat=seats[h];
  bool isRod=seat.guides.w>0; uint chain=isRod ? seat.guides.w-1 : seat.guides.x; float tie=seat.normal.w; device const Bead* lead=beads+chain*each;
  device const float4* from=rest+h*(n+2)+1; device float4* out=to+h*(n+2)+1;
  float f=0, x=0; float3 off=0, last=0;
  for(uint k=0;k<n;k++) {
    float4 old=from[k]; float3 p=placed(s.into,old.xyz), q=0;
    if(k>0) x+=distance(p,last);
    last=p;
    if(tie>0 && x<tie) {
      for(uint e=0;e<3;e++) if(seat.weights[e]>0) q+=seat.weights[e]*placed(roots[s.first+seat.guides[e]],p);
      if(k==0 && s.isHeld!=0) { Hold hold=holds[h]; float3 a=skin[hold.a], b=skin[hold.b], c=skin[hold.c]; off=a+hold.u*(b-a)+hold.v*(c-a)-q; }
      q+=off;
      q+=soft(x/tie)*(placed(roots[chain],p)-q);
    } else {
    while(true) {
      float3 a=lead[j].place.xyz, d=lead[j+1].place.xyz-a; float now=dot(p-a,d)/max(dot(d,d),1e-12f);
      if(now>1 && j+2<each) { j++; f=0; continue; }
      f=min(max(max(now,f),0.0f),1.0f);
      break;
    }
    if(isRod) q=placed(between(turns[chain*each+j],turns[chain*each+j+1],f),p);
    else for(uint e=0;e<3;e++) if(seat.weights[e]>0) { uint i=seat.guides[e]*each+j; q+=seat.weights[e]*placed(between(turns[i],turns[i+1],f),p); }
    if(tie==0) {
      if(k==0 && s.isHeld!=0) { Hold hold=holds[h]; float3 a=skin[hold.a], b=skin[hold.b], c=skin[hold.c]; off=a+hold.u*(b-a)+hold.v*(c-a)-q; }
      q+=off;
    }
    }
    if(k>0) {
      float want=min(0.0005f,0.1f*x);
      if(s.bones>0) { Near near=skinAt(obstacles,s.bones,fields,q,1,1,1); if(near.distance<want) q+=(want-near.distance)*near.out; }
      for(uint o=s.bones;o<s.obstacles;o++) { Near near=besideAt(obstacles,o,fields,q,1,1,1); if(near.distance<0.0005f) q+=(0.0005f-near.distance)*near.out; }
    }
    out[k]=float4(placed(s.out,q),old.w);
  }
  to[h*(n+2)]=float4(2*out[0].xyz-out[1].xyz,out[0].w);
  out[n]=float4(2*out[n-1].xyz-out[n-2].xyz,out[n-1].w);
}

/// The corners of the box around 64 hairs.
kernel void hairBounds(constant Carry& s [[buffer(0)]], device const float4* hairs [[buffer(1)]], device float4* to [[buffer(2)]], uint part [[thread_position_in_grid]]) {
  float3 low=INFINITY, high=-INFINITY; uint n=s.points+2, end=min((part+1)*64,s.hairs); bool sound=true;
  for(uint h=part*64;h<end;h++) for(uint k=1;k+1<n;k++) { float3 p=hairs[h*n+k].xyz; sound=sound && all(isfinite(p)); low=min(low,p); high=max(high,p); }
  to[2*part]=float4(low,sound ? 1 : 0); to[2*part+1]=float4(high,0);
}
