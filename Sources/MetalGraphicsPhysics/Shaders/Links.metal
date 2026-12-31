#include "Press.h"
using namespace bodies;
// Joints, all that hang together at once (docs/Physics.md ▸ Joints, all at once).
//
// Bodies and joints are the nodes of one system of equations, with six numbers each: how much faster a body goes and turns, and how much harder a joint pushes and twists. A node has its own part of the
// matrix, 36 numbers row by row, six of the right side and six that come out; a link has the 36 between two nodes, a row for each number of the one that goes first (LinkPlan.swift). In every small step this is solved
// twice: with a push that brings a part of what is wrong back, and once more without it after the bodies have gone on.
//
// What touches a body with joints is in the same equations, as springs at its points. The pass over what touches knows nothing of what pulls at a rope: a weight on it would sink in, and what it lies on would
// feel none of what hangs from it.

#define RELAXED memory_order_relaxed
#define WORLD constant World& w [[buffer(0)]]
#define STATE device float4* s [[buffer(1)]]
#define DIMS device const float4* dims [[buffer(2)]]
#define PASS constant uint4& pass [[buffer(4)]]
#define CTL device atomic_uint* ctl [[buffer(5)]]
#define JOINTS device const Joint* joints [[buffer(6)]]
#define NODES device float* nodes [[buffer(7)]]
#define LINKS device float* links [[buffer(9)]]
#define ORDER device const uint4* order [[buffer(10)]]
#define PULLS device float4* pulls [[buffer(12)]]
#define SAID device Said* said [[buffer(13)]]
#define LIGHT device float4* light [[buffer(14)]]
#define ID uint id [[thread_position_in_grid]]

// A joint: its two bodies, its kind, and what all weighs that hangs together with it; where it is on the first, with the number of all that; where on the second, with the most that its motor does; its axis on the first, with the speed of the
// motor; how the first was turned as seen from the second; from where to where it goes, and how far a cone leans; how hard it goes back and how much that slows it, how much a pull stretches it, and which one it
// takes; and its node, its links to the first and the second body, and which of these lead from the body to the joint (1, 2).
struct Joint { float4 who,one,two,axis,rest,ends,gives; uint4 node; };
constant uint SOCKET=0, ROD=1, HINGE=2, FIXED=3, SLIDER=4, CONE=5, SPRING=6;
// What it says in a small step: the first and the last axis of its own frame, with what is on along the way that is free (below) and on which side; where it is from the middles of both bodies, with how far that is from
// them; and what it pushes and twists the first with: all of the last small step once more, and later what its motor could not do.
struct Said { float4 x,z,ra,rb,push,twist; };
constant uint LIMIT=1, MOTOR=2, SIDE=4;
// What is kept of it (`pulls`), four rows a joint: its push along with that of a limit; its twist with what its motor or its spring does; all pushes of the tick with what holds a cone from leaning on; and
// whether it gave way. What lies along the way that is free is a number of its own: as a part of one push that is kept through all turns it would get into ways that nothing holds. Then for each body one row: how
// much loads it.

constant uint NODE=48, LINK=36;   // how many numbers each has
constant uint RIGHT=36, ANSWER=42; // where the right side of a node is, and what comes out
constant uint LINKED=4;           // more links than this, and the threads of a group share them
constant float SCALED=4;          // how much more a body resists turning by what loads it: a pull at the end of a light link would turn it too far for one small step
constant float SHARE=0.2f;        // how much of what is wrong goes in a small step
constant float FAST=3;            // but no faster than this, m/s
constant float YIELDS=1e-5f;      // how far in m a joint gives way under all that hangs on it: joints that hold the same twice over would push against each other for ever
constant float FLOOR=1e-5f;       // and at least this share of how its bodies give way, for floats
constant float DEEPEST=0.002f;    // no deeper than this in m does what pulls at a rope press it into something
constant float GRIPS=0.005f;      // so far has something to slide until friction holds it in full: one that is there at once would brake a rope that slides over a beam

static float3 at3(device const float* m) { return float3(m[0],m[1],m[2]); }
static void put3(device float* m,float3 v) { m[0]=v.x; m[1]=v.y; m[2]=v.z; }
struct Six { float3 v,w; };
static Six six(float3 v,float3 w) { Six x; x.v=v; x.w=w; return x; }
static Six six(device const float* m) { return six(at3(m),at3(m+3)); }
static Six times(device const float* m,Six x) {
  float o[6];
  for(uint p=0;p<6;p++) o[p]=dot(at3(m+6*p),x.v)+dot(at3(m+6*p+3),x.w);
  return six(float3(o[0],o[1],o[2]),float3(o[3],o[4],o[5]));
}
// The same with its rows as columns.
static Six across(device const float* m,Six x) {
  float3 v=x.v.x*at3(m)+x.v.y*at3(m+6)+x.v.z*at3(m+12)+x.w.x*at3(m+18)+x.w.y*at3(m+24)+x.w.z*at3(m+30);
  float3 u=x.v.x*at3(m+3)+x.v.y*at3(m+9)+x.v.z*at3(m+15)+x.w.x*at3(m+21)+x.w.y*at3(m+27)+x.w.z*at3(m+33);
  return six(v,u);
}

// MARK: a tick begins

// What joints did in the last tick is what they begin with. How hard they were pulled at is counted for a whole tick.
kernel void bodyLinkStart(WORLD,CTL,device const float4* before [[buffer(9)]],PULLS,ID) {
  if(isHalted(ctl)) return;
  float4 x=before[id];
  if(id<4*w.links.y && id%4==2 && w.exact.z==0) x=float4(0,0,0,x.w);
  pulls[id]=x;
}
kernel void bodyLinkCalm(CTL,device atomic_uint* worst [[buffer(8)]],ID) { if(!isHalted(ctl)) atomic_store_explicit(worst+id,0u,RELAXED); }
// light: 1 over how hard each body is to turn, for one with joints with what loads it, and how hard it is pulled at in N; for all others below 0, by 1 more than at how many points they are touched. sums: what
// touches a body with joints pushes it with, for each node, two rows: N·s with how much that loads it, and N·m·s.
kernel void bodyLinkClear(WORLD,DIMS,CTL,device float4* sums [[buffer(3)]],LIGHT,ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x;
  if(id<n) light[id]=float4(dims[n+id].xyz,dims[4*n+id].w<0 ? 0.0f : -1.0f);
  if(id<w.links.x) { sums[2*id]=0; sums[2*id+1]=0; }
}

// MARK: what joints do once more

struct Frame { float3 x,z,ra,rb,e; float wide,lean; };
// By how its bodies are turned now. Its last axis is the way that is free. What a cone leans about is the first, and it turns about what is half way between the axes of both: so it can lean without turning.
static Frame frameOf(device const Joint& j,uint n,device const float4* s) {
  uint i=uint(j.who.x),k=uint(j.who.y),kind=uint(j.who.z);
  Frame f;
  f.ra=turn(s[n+i],j.one.xyz);
  f.rb=turn(s[n+k],j.two.xyz);
  f.e=(s[i].xyz-s[k].xyz)+(f.ra-f.rb);
  f.z=turn(s[n+i],j.axis.xyz);
  f.wide=1;
  f.lean=0;
  // Both are held where the point of the second is.
  if(kind==SLIDER) f.ra-=f.e;
  if(kind==ROD || kind==SPRING) f.z=unit(f.e,float3(0,1,0));
  float3 c=0;
  if(kind==CONE) {
    float3 to=turn(s[n+k],turn(j.rest,j.axis.xyz)),m=f.z+to;
    c=cross(to,f.z);
    f.lean=atan2(length(c),dot(to,f.z));
    float l=length(m);
    if(l>1e-3f) { f.wide=0.5f*l; f.z=m/l; }
  }
  float side=length(c);
  f.x=side>1e-6f ? c/side : beside(f.z);
  return f;
}
// In which of its six numbers a joint is free but for limits, a motor or a spring.
static uint freeOf(uint kind) { return kind==ROD || kind==SLIDER || kind==SPRING ? 2u : kind==HINGE || kind==CONE ? 5u : 6u; }

kernel void bodyLinkAgain(WORLD,STATE,CTL,JOINTS,PULLS,SAID,ID) {
  if(isHalted(ctl)) return;
  Said a;
  a.x=0; a.z=0; a.ra=0; a.rb=0; a.push=0; a.twist=0;
  if(pulls[4*id+3].x==0) {
    device const Joint& j=joints[id];
    uint kind=uint(j.who.z),way=freeOf(kind);
    Frame f=frameOf(j,w.count.x,s);
    float4 p=pulls[4*id],t=pulls[4*id+1];
    float side=pulls[4*id+2].w,all=p.w+t.w;
    if(way==2) p.xyz=kind==SLIDER ? p.xyz-f.z*dot(f.z,p.xyz) : float3(0);
    if(way==5) t.xyz-=f.z*dot(f.z,t.xyz);
    if(side!=0) t.xyz-=f.x*dot(f.x,t.xyz);
    pulls[4*id]=p;
    pulls[4*id+1]=t;
    a.ra=float4(f.ra,length(j.one.xyz));
    a.rb=float4(f.rb,length(j.two.xyz));
    a.push.xyz=way==2 ? p.xyz+all*f.z : p.xyz;
    a.twist.xyz=(way==5 ? t.xyz+all*f.z : t.xyz)+side*f.x;
  }
  said[id]=a;
}
// All that pushed a body with joints in the last small step once more, by where that is now; `base` has its speed with gravity and what pushes from outside. members: its number, its node, where its joints begin in
// `holds` and how many these are; holds: twice the number of a joint, and 1 more for its second body.
kernel void bodyLinkPull(WORLD,STATE,DIMS,CTL,device const float4* sums [[buffer(3)]],device const float4* base [[buffer(8)]],device const uint4* members [[buffer(10)]],
  device const uint* holds [[buffer(11)]],PULLS,device const Said* said [[buffer(13)]],LIGHT,ID) {
  if(isHalted(ctl)) return;
  uint4 m=members[id];
  uint n=w.count.x,i=m.x;
  float h=w.pull.w,load=sums[2*m.y].w/h,all=0;
  float3 p=sums[2*m.y].xyz,t=sums[2*m.y+1].xyz;
  for(uint k=m.z;k<m.z+m.w;k++) {
    uint x=holds[k];
    device const Said& a=said[x>>1];
    bool second=(x&1)!=0;
    float3 f=second ? -a.push.xyz : a.push.xyz,by=second ? -a.twist.xyz : a.twist.xyz;
    float4 r=second ? a.rb : a.ra;
    float pull=length(f)/h;
    all+=pull;
    load+=r.w*pull;
    p+=f;
    t+=cross(r.xyz,f)+by;
  }
  // What spins keeps on by how hard it is to stop when it gets harder to turn, and no more than that when it gets easier.
  float4 q=s[n+i];
  float was=pulls[4*w.links.y+id].x,more=SCALED*h*h;
  float3 stays=1/dims[n+i].xyz,spin=base[n+i].xyz,now=1/(stays+more*load);
  if(load>was) spin=turn(q,turn(back(q),spin)*(stays+more*was)*now);
  pulls[4*w.links.y+id]=float4(load,0,0,0);
  light[i]=float4(now,all);
  s[2*n+i].xyz=base[i].xyz+s[i].w*p;
  s[3*n+i].xyz=spin+turning(q,now)*t;
}

// MARK: what touches

static bool isLinked(uint i,uint n,device const float4* dims) { return dims[4*n+i].w<0; }
static uint nodeOf(uint i,uint n,device const float4* dims) { return uint(-dims[4*n+i].w)-1; }

// How two bodies went since the tick began.
struct Ways { float3 ma,mb,apart; float4 da,db; Core a,b; };
static Ways waysOf(uint4 code,uint n,device const float4* s,device const float4* before,device const float4* dims) {
  uint i=code.x&0xffff,j=code.x>>16;
  Ways e;
  e.ma=s[i].xyz-before[i].xyz;
  e.mb=s[j].xyz-before[j].xyz;
  e.apart=s[i].xyz-s[j].xyz;
  e.da=between(s[n+i],before[n+i]);
  e.db=between(s[n+j],before[n+j]);
  e.a=coreOf(code.y>>16,i,n,before,dims);
  e.b=coreOf(code.y&0xffff,j,n,before,dims);
  return e;
}
struct Spot { float3 ra,rb; float gap; };
static Spot spotOf(thread const Ways& e,uint goes,float4 a,float3 b,float3 u) {
  Spot x;
  float3 to=moved(e.da,goes==1 ? a.xyz : coreAt(e.a,a.xyz,u)),on=moved(e.db,goes<3 ? b : coreAt(e.b,b,-u));
  x.gap=a.w+dot(u,(e.ma+to)-(e.mb+on));
  x.ra=a.xyz+to;
  x.rb=goes<3 ? e.apart+x.ra : b+on;
  return x;
}
// How stiff what touches a link is, as a share of how the two give way: as everywhere, or as much as it takes to hold what pulls at the link.
static float stiffness(constant World& w,uint z,float pulled,float gives_) {
  float4 soft=z>>28!=0 ? softened(w,z) : w.soft;
  return max(soft.y/soft.z,pulled*w.pull.w/(w.soft.x*DEEPEST)*gives_);
}
// How fast two may come together: into touch, or, when they lie in each other, apart.
static float goalOf(constant World& w,float gap,uint how) {
  return gap>TOUCHED ? -gap/w.pull.w : how==APART ? min(-w.soft.x*min(0.0f,gap+SINK),w.soft.w) : 0.0f;
}
static bool slid(float4 f,float rubs) { return length(f.xyz)>=0.999f*rubs*f.w; }

// One row between a body with joints and one without, as `pressAlong` does it but for how stiff it is, and that what slides goes on sliding however hard it is pressed by now.
static void pressOn(constant World& w,device float4* s,device const float4* before,device const float4* dims,device const float4* light,device Row* rows,device const Arms* arms,uint at,uint how) {
  uint4 code=rows[at].code;
  uint n=w.count.x,i=code.x&0xffff,j=code.x>>16,count=pointsOf(code.z),goes=goesOf(code.z);
  float4 N=rows[at].normal;
  float3 u=N.xyz;
  float pulled=light[isLinked(i,n,dims) ? i : j].w,all=0;
  Mover a=moverBy(i,n,s,light),b=moverBy(j,n,s,light);
  Ways e=waysOf(code,n,s,before,dims);
  for(uint round=0;round<MORE_ROUNDS;round++) {
    float most=0,changed=0;
    all=0;
    for(uint k=0;k<count;k++) {
      float4 f=rows[at].push[k];
      Spot x=spotOf(e,goes,arms[at].ra[k],arms[at].rb[k].xyz,u);
      float K=gives(a,b,x.ra,x.rb,u),share=1,keep=0;
      if(how==APART && x.gap<=TOUCHED) { float c=stiffness(w,code.z,pulled,K); share=c/(1+c); keep=1/(1+c); }
      float to=max(0.0f,f.w-share*(dot(u,speedAt(a,b,x.ra,x.rb))-goalOf(w,x.gap,how))/K-keep*f.w),can=N.w*to,had=length(f.xyz);
      push(a,b,x.ra,x.rb,(to-f.w)*u);
      float3 v=speedAt(a,b,x.ra,x.rb),slides=v-u*dot(u,v),from=had>1e-12f && slid(f,N.w) ? f.xyz*(can/had) : f.xyz,rubs=from-slides/gives(a,b,x.ra,x.rb,unit(slides,beside(u)));
      rubs-=u*dot(u,rubs);
      rubs*=min(1.0f,can/max(length(rubs),1e-10f));
      push(a,b,x.ra,x.rb,rubs-f.xyz);
      rows[at].push[k]=float4(rubs,to);
      all+=to;
      most=max(most,max(to,f.w));
      changed=max(changed,max(abs(to-f.w),length(rubs-f.xyz)));
    }
    if(goes>1) {
      float3 was=rows[at].push[3].xyz,spin=a.w-b.w,d=unit(spin,u),t=was-spin/max(dot(d,a.turns*d+b.turns*d),1e-10f);
      t*=min(1.0f,arms[at].ra[3].w*all/max(length(t),1e-10f));
      twist(a,b,t-was);
      rows[at].push[3]=float4(t,0);
    }
    if(round==0 ? changed<=EVEN*most : changed*(a.m+b.m)<=SLOW) break;
  }
  if(how==REST && goes==1 && count>1) {
    float3 spin=a.w-b.w;
    spin-=u*dot(u,spin);
    float3 d=unit(spin,beside(u)),o=cross(u,d);
    float least=FAR,most=-FAR;
    for(uint k=0;k<count;k++) { float x=dot(arms[at].ra[k].xyz,o); least=min(least,x); most=max(most,x); }
    twist(a,b,-min(length(spin)/max(dot(d,a.turns*d+b.turns*d),1e-10f),0.5f*w.spring.z*all*(most-least))*d);
  }
  leave(a,i,n,s);
  leave(b,j,n,s);
}
// What a row pushes a body with joints with, for the next small step.
static void sum(device float4* sums,uint node,float3 r,float3 f,float size,float3 by) {
  sums[2*node]+=float4(f,length(r)*size);
  sums[2*node+1].xyz+=cross(r,f)+by;
}
// What a row pushed with in the last tick once more: a body without joints goes by it at once, and is told at how many points it is touched.
static void pressAgain(constant World& w,device float4* s,device const float4* dims,device float4* sums,device float4* light,device const Row* rows,device const Arms* arms,uint at) {
  uint4 code=rows[at].code;
  uint n=w.count.x,i=code.x&0xffff,j=code.x>>16,count=pointsOf(code.z);
  float3 u=rows[at].normal.xyz,rolls=goesOf(code.z)>1 ? rows[at].push[3].xyz : float3(0);
  bool first=isLinked(i,n,dims),second=isLinked(j,n,dims);
  Mover a=moverBy(i,n,s,light),b=moverBy(j,n,s,light);
  for(uint k=0;k<count;k++) {
    float4 f=rows[at].push[k];
    float3 all=f.xyz+f.w*u,ra=arms[at].ra[k].xyz,rb=arms[at].rb[k].xyz;
    push(a,b,ra,rb,all);
    if(first) sum(sums,nodeOf(i,n,dims),ra,all,length(all),float3(0));
    if(second) sum(sums,nodeOf(j,n,dims),rb,-all,length(all),float3(0));
  }
  twist(a,b,rolls);
  if(first) sums[2*nodeOf(i,n,dims)+1].xyz+=rolls; else { leave(a,i,n,s); if(s[i].w>0) light[i].w-=float(count); }
  if(second) sums[2*nodeOf(j,n,dims)+1].xyz-=rolls; else { leave(b,j,n,s); if(s[j].w>0) light[j].w-=float(count); }
}
static void pressLinked(constant World& w,device float4* s,device const float4* before,device const float4* dims,device float4* sums,device float4* light,device Row* rows,device const Arms* arms,uint at,uint how) {
  uint n=w.count.x,last=at;
  while((rows[last].code.z&GOES_ON)!=0) last++;
  if(how==AGAIN) { for(uint k=at;k<=last;k++) pressAgain(w,s,dims,sums,light,rows,arms,k); return; }
  if(how==BOUNCE || isLinked(rows[at].code.x&0xffff,n,dims)==isLinked(rows[at].code.x>>16,n,dims)) { pressAll(w,s,before,dims,light,rows,arms,at,how); return; }
  for(uint k=at;k<=last;k++) pressOn(w,s,before,dims,light,rows,arms,k,how);
}
#define PRESS WORLD,STATE,DIMS,PASS,device Row* rows [[buffer(7)]],device const float4* before [[buffer(9)]],device const uint* sorted [[buffer(10)]],device const uint* bins [[buffer(11)]],LIGHT,device const Arms* arms [[buffer(15)]]
kernel void bodyLinkPress(PRESS,device float4* sums [[buffer(3)]],ID) {
  if(id<bins[pass.x]) pressLinked(w,s,before,dims,sums,light,rows,arms,sorted[bins[32+pass.x]+id],pass.y);
}
kernel void bodyLinkPressLast(PRESS,device float4* sums [[buffer(3)]],ID) {
  if(id>0) return;
  for(uint k=0;k<bins[LAST];k++) pressLinked(w,s,before,dims,sums,light,rows,arms,sorted[bins[32+LAST]+k],pass.y);
}

// felt: how the points of a row between a body with joints and one without are in the equations: how fast the other goes there as if nothing held it, with how fast they should come together, and how stiff each
// is along the normal and across.
struct Felt { float4 other[4],along,over; };
// Puts the points of a row into the equations of the body that has joints.
static void gather(constant World& w,device const float4* s,device const float4* before,device const float4* dims,device const float4* light,device const Row* rows,device const Arms* arms,device Felt* felt,
  device float* nodes,uint at,uint how) {
  uint4 code=rows[at].code;
  uint n=w.count.x,i=code.x&0xffff,j=code.x>>16,count=pointsOf(code.z),goes=goesOf(code.z);
  float4 N=rows[at].normal;
  float3 u=N.xyz;
  bool first=isLinked(i,n,dims);
  uint own=first ? i : j,other=first ? j : i;
  float sign=first ? 1.0f : -1.0f,many=-1-light[other].w,h=w.pull.w;
  Mover a=moverBy(i,n,s,light),b=moverBy(j,n,s,light);
  Ways e=waysOf(code,n,s,before,dims);
  Felt x;
  x.along=0;
  x.over=0;
  // All of them together: what a push gives way to at the middle, what of a turn is a push there, and what a turn gives way to; and what they push with by now.
  float3x3 A=float3x3(0.0f),B=float3x3(0.0f),D=float3x3(0.0f);
  float3 p=0,t=0;
  for(uint k=0;k<4;k++) {
    x.other[k]=0;
    if(k>=count) continue;
    float4 f=rows[at].push[k];
    Spot o=spotOf(e,goes,arms[at].ra[k],arms[at].rb[k].xyz,u);
    float3 v=speedAt(a,b,o.ra,o.rb),r=first ? o.ra : o.rb,ro=first ? o.rb : o.ra;
    float fast=dot(u,v),goal=goalOf(w,o.gap,how);
    if(f.w<=0 && fast>=goal) continue;
    float K=gives(a,b,o.ra,o.rb,u),hard=stiffness(w,code.z,light[own].w,K)/K,off=-goal+(how==APART && o.gap<=TOUCHED ? f.w/hard : 0.0f);
    float3x3 turns=first ? b.turns : a.turns;
    float m=many*(first ? b.m : a.m);
    float3 c=cross(ro,u),y=v-u*fast,d=unit(y,beside(u)),co=cross(ro,d);
    // The other one gives way as if nothing else held it, and as if all that touch it pushed at once.
    float kn=1/(1/hard+m+many*dot(c,turns*c)),kt=0;
    if(!slid(f,N.w)) kt=1/(1/min(hard,max(1/gives(a,b,o.ra,o.rb,d),N.w*f.w*h/GRIPS))+m+many*dot(co,turns*co));
    x.other[k]=float4(v-sign*(s[2*n+own].xyz+cross(s[3*n+own].xyz,r)),off);
    x.along[k]=kn;
    x.over[k]=kt;
    float more=kn-kt;
    float3 g=cross(r,u),q=-sign*(kn*(fast+off)*u+kt*y);
    p+=q;
    t+=cross(r,q);
    float rr=dot(r,r);
    for(uint l=0;l<3;l++) {
      float3 axis=float3(l==0,l==1,l==2),turned_=cross(r,axis);
      A[l]+=kt*axis+(more*u[l])*u;
      B[l]+=(more*g[l])*u-kt*turned_;
      D[l]+=kt*(rr*axis-r[l]*r)+(more*g[l])*g;
    }
  }
  felt[at]=x;
  device float* to=nodes+NODE*nodeOf(own,n,dims);
  for(uint l=0;l<3;l++) {
    put3(to+6*l,at3(to+6*l)-A[l]);
    put3(to+6*l+3,at3(to+6*l+3)-float3(B[0][l],B[1][l],B[2][l]));
    put3(to+6*l+18,at3(to+6*l+18)-B[l]);
    put3(to+6*l+21,at3(to+6*l+21)-D[l]);
  }
  put3(to+RIGHT,at3(to+RIGHT)-p);
  put3(to+RIGHT+3,at3(to+RIGHT+3)-t);
}
static bool isBetween(uint4 code,uint n,device const float4* dims) { return isLinked(code.x&0xffff,n,dims)!=isLinked(code.x>>16,n,dims); }
static void gatherAll(constant World& w,device const float4* s,device const float4* before,device const float4* dims,device const float4* light,device const Row* rows,device const Arms* arms,device Felt* felt,
  device float* nodes,uint at,uint how) {
  if(!isBetween(rows[at].code,w.count.x,dims)) return;
  gather(w,s,before,dims,light,rows,arms,felt,nodes,at,how);
  while((rows[at].code.z&GOES_ON)!=0) { at++; gather(w,s,before,dims,light,rows,arms,felt,nodes,at,how); }
}
kernel void bodyLinkGather(PRESS,device Felt* felt [[buffer(3)]],device float* nodes [[buffer(6)]],ID) {
  if(id<bins[pass.x]) gatherAll(w,s,before,dims,light,rows,arms,felt,nodes,sorted[bins[32+pass.x]+id],pass.y);
}
kernel void bodyLinkGatherLast(PRESS,device Felt* felt [[buffer(3)]],device float* nodes [[buffer(6)]],ID) {
  if(id>0) return;
  for(uint k=0;k<bins[LAST];k++) gatherAll(w,s,before,dims,light,rows,arms,felt,nodes,sorted[bins[32+LAST]+k],pass.y);
}

// What the points of a row did while the joints were solved. The other body gets just what the one with joints felt, so that nothing is lost; the row keeps no more than what it can do. After the last one of a small
// step (REST) all that such a body is pushed with is summed up for the next one, where two of them touch too.
static void tell(constant World& w,device float4* s,device float4* base,device const float4* before,device const float4* dims,device const float4* light,device Row* rows,device const Arms* arms,
  device const Felt* felt,device float4* sums,uint at,uint how) {
  uint4 code=rows[at].code;
  uint n=w.count.x,i=code.x&0xffff,j=code.x>>16,count=pointsOf(code.z),goes=goesOf(code.z);
  float4 N=rows[at].normal;
  float3 u=N.xyz,rolls=goes>1 ? rows[at].push[3].xyz : float3(0);
  bool first=isLinked(i,n,dims),between_=first!=isLinked(j,n,dims);
  uint own=first ? i : j,other=first ? j : i;
  float sign=first ? 1.0f : -1.0f,all=0;
  Ways e=waysOf(code,n,s,before,dims);
  float3 p=0,t=0,left=0,turns=0;
  for(uint k=0;k<count;k++) {
    float4 f=rows[at].push[k];
    Spot o=spotOf(e,goes,arms[at].ra[k],arms[at].rb[k].xyz,u);
    float3 r=first ? o.ra : o.rb,ro=first ? o.rb : o.ra;
    float kn=between_ ? felt[at].along[k] : 0.0f,kt=between_ ? felt[at].over[k] : 0.0f;
    if(kn>0) {
      float4 y=felt[at].other[k];
      float3 v=sign*(s[2*n+own].xyz+cross(s[3*n+own].xyz,r))+y.xyz,had=f.xyz;
      float fast=dot(u,v),to=f.w-kn*(fast+y.w);
      float3 slides=v-u*fast;
      float can=N.w*max(0.0f,to),much=length(had);
      // What slides goes on against where it goes. Where that would drive it, it holds on again.
      if(slid(f,N.w)) {
        if(dot(slides,had)>0) f.xyz=had*min(1.0f,0.99f*can/max(much,1e-12f)); else if(much>1e-12f) f.xyz=had*(can/much);
      } else {
        had-=kt*slides;
        f.xyz=had*min(1.0f,can/max(length(had),1e-12f));
      }
      had+=to*u;
      f.w=max(0.0f,to);
      float3 was=rows[at].push[k].xyz+rows[at].push[k].w*u,now=f.xyz+f.w*u;
      p+=had-was;
      t+=cross(ro,had-was);
      left+=had-now;
      turns+=cross(ro,had-now);
      rows[at].push[k]=f;
    }
    if(how!=REST) continue;
    all+=f.w;
    if(f.w>0) code.z|=8u<<k;
    float3 now=f.xyz+f.w*u;
    if(first) sum(sums,nodeOf(i,n,dims),o.ra,now,length(now),float3(0));
    if(!first || !between_) sum(sums,nodeOf(j,n,dims),o.rb,-now,length(now),float3(0));
  }
  if(between_ && s[other].w>0) {
    // `base` takes what the row does not keep, for the next small step gives what is above that once more.
    float3x3 T=turning(s[n+other],light[other].xyz);
    float m=sign*s[other].w;
    s[2*n+other].xyz-=m*p;
    s[3*n+other].xyz-=sign*(T*t);
    base[other].xyz-=m*left;
    base[n+other].xyz-=sign*(T*turns);
  }
  if(how!=REST) return;
  if(first) sums[2*nodeOf(i,n,dims)+1].xyz+=rolls;
  if(!first || !between_) sums[2*nodeOf(j,n,dims)+1].xyz-=rolls;
  if(between_) { code.w=as_type<uint>(as_type<float>(code.w)+all); rows[at].code=code; }
}
static void tellAll(constant World& w,device float4* s,device float4* base,device const float4* before,device const float4* dims,device const float4* light,device Row* rows,device const Arms* arms,
  device const Felt* felt,device float4* sums,uint at,uint how) {
  uint n=w.count.x;
  if(!(how==REST && isLinked(rows[at].code.x&0xffff,n,dims)) && !isBetween(rows[at].code,n,dims)) return;
  uint last=at;
  while((rows[last].code.z&GOES_ON)!=0) last++;
  for(uint k=at;k<=last;k++) tell(w,s,base,before,dims,light,rows,arms,felt,sums,k,how);
}
kernel void bodyLinkTell(PRESS,device const Felt* felt [[buffer(3)]],device float4* sums [[buffer(6)]],device float4* base [[buffer(8)]],ID) {
  if(id<bins[pass.x]) tellAll(w,s,base,before,dims,light,rows,arms,felt,sums,sorted[bins[32+pass.x]+id],pass.y);
}
kernel void bodyLinkTellLast(PRESS,device const Felt* felt [[buffer(3)]],device float4* sums [[buffer(6)]],device float4* base [[buffer(8)]],ID) {
  if(id>0) return;
  for(uint k=0;k<bins[LAST];k++) tellAll(w,s,base,before,dims,light,rows,arms,felt,sums,sorted[bins[32+LAST]+k],pass.y);
}

// MARK: the equations

// The node of a body: how hard it is to push and to turn, below 0. Before the last solve of a small step what was summed up for it is used up.
kernel void bodyLinkNode(WORLD,STATE,PASS,CTL,device float4* sums [[buffer(3)]],NODES,device const uint4* members [[buffer(10)]],LIGHT,ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x,i=members[id].x,node=members[id].y;
  if(pass.y==REST) { sums[2*node]=0; sums[2*node+1]=0; }
  float3x3 heavy=turning(s[n+i],1/light[i].xyz);
  device float* to=nodes+NODE*node;
  float m=-1/s[i].w;
  for(uint l=0;l<3;l++) {
    put3(to+6*l,m*float3(l==0,l==1,l==2));
    put3(to+6*l+3,float3(0));
    put3(to+6*l+18,float3(0));
    put3(to+6*l+21,-heavy[l]);
  }
  put3(to+RIGHT,float3(0));
  put3(to+RIGHT+3,float3(0));
}

// What a joint says in its own frame: which of its six rows are on, how much each gives way to its push, and what its speed has to change by.
struct Says { uint on; float more[6],given[6]; };
static void says(thread Says& a,uint i,float more,float given) { a.on|=1u<<i; a.more[i]=more; a.given[i]=given; }
// What is held.
static void hold(thread Says& a,uint i,float speed,float wrong,float pushes,float more,float h,bool mends) {
  says(a,i,more,-(speed+(mends ? clamp(SHARE/h*wrong,-FAST,FAST)+more*pushes : 0.0f)));
}
// What goes back like a spring, by where it is at the end of the small step.
static void goBack(thread Says& a,uint i,float speed,float wrong,float pushes,float2 stiff,float h) {
  if(stiff.x==0 && stiff.y==0) return;
  float more=1/max(h*(h*stiff.x+stiff.y),1e-12f);
  says(a,i,more,-(speed+more*pushes+stiff.x*h*more*wrong));
}
// A limit that is `gap` away on the side of `sign`: on while it pushes, or when it would be passed.
static bool stops(thread Says& a,uint i,float speed,float gap,float sign,float pushes,float more,float h,bool mends) {
  if(gap>0.1f*FAR || !(pushes!=0 || speed*sign>max(0.0f,gap)/h)) return false;
  says(a,i,more,sign*(gap>0 ? gap/h : mends ? max(-FAST,SHARE/h*gap) : 0.0f)-speed-(mends ? more*pushes : 0.0f));
  return true;
}
// The way that is free but for its limits, a motor, or a spring to where it began. `low` and `high`: how far it may still go. drives: the most that its motor does, how fast that wants to be, and how hard it goes back
// without one. full: 1 for a motor that does all it can, 2 when that was cut off just now. A push of 1 changes the speed by `gives` at most.
static uint free_(thread Says& a,uint i,float speed,float low,float high,float more,float wrong,float limit,float motor,float4 drives,uint full,float gives_,float h,bool mends,thread float& sign) {
  if(low+high<=0) { hold(a,i,speed,0.5f*(low-high),motor,more,h,mends); return 0; }
  sign=high<low ? 1.0f : -1.0f;
  if(stops(a,i,speed,min(low,high),sign,limit,more,h,mends)) return LIMIT;
  if(drives.x<=0) { goBack(a,i,speed,wrong,motor,drives.zw,h); return 0; }
  // One that does all it can is left alone until it goes too fast. Whether it does shows only when everything else holds: in the last solve of a small step, and not when it was cut off in the first.
  if(full!=0 && (mends || full==2 || (speed-drives.y)*motor<=0)) return 0;
  // It asks for no more than it could do at best: what is cut off of it is then small, and with it what the others hold against in vain.
  float can=drives.x*h,most=gives_+more;
  says(a,i,more,clamp(drives.y-speed-(mends ? more*motor : 0.0f),most*(-can-motor),most*(can-motor)));
  return MOTOR;
}
// What the rows of a joint say about the speed and the spin of a body at `r`: a row for each of its six numbers, or a column where the link leads from the body to the joint.
static void join(device float* m,bool turned_,uint on,float3 x,float3 y,float3 z,float3 r,float sign) {
  float3 rows[3],arms[3],turns[3];
  for(uint i=0;i<3;i++) {
    float3 f=sign*(i==0 ? x : i==1 ? y : z);
    rows[i]=on>>i&1 ? f : float3(0);
    arms[i]=on>>i&1 ? cross(r,f) : float3(0);
    turns[i]=on>>(3+i)&1 ? f : float3(0);
  }
  for(uint i=0;i<3;i++) {
    if(turned_) {
      put3(m+6*i,float3(rows[0][i],rows[1][i],rows[2][i]));
      put3(m+6*i+3,float3(0));
      put3(m+6*i+18,float3(arms[0][i],arms[1][i],arms[2][i]));
      put3(m+6*i+21,float3(turns[0][i],turns[1][i],turns[2][i]));
    } else {
      put3(m+6*i,rows[i]);
      put3(m+6*i+3,arms[i]);
      put3(m+6*i+18,float3(0));
      put3(m+6*i+21,turns[i]);
    }
  }
}
kernel void bodyLinkSay(WORLD,STATE,PASS,CTL,JOINTS,NODES,LINKS,device const float4* pulls [[buffer(12)]],SAID,LIGHT,ID) {
  if(isHalted(ctl)) return;
  device const Joint& j=joints[id];
  uint n=w.count.x,i=uint(j.who.x),k=uint(j.who.y),kind=uint(j.who.z);
  Says a;
  a.on=0;
  for(uint c=0;c<6;c++) { a.more[c]=1; a.given[c]=0; }
  float h=w.pull.w,sign=1;
  bool mends=pass.y==APART;
  uint flags=0;
  Frame f=frameOf(j,n,s);
  float3 y=cross(f.z,f.x);
  if(pulls[4*id+3].x==0) {
    float4 p=pulls[4*id],t=pulls[4*id+1],qa=s[n+i],qb=times(s[n+k],j.rest);
    float side=pulls[4*id+2].w,all=p.w+t.w,gives_=0,turns=0;
    // How it gives way to a push at its point and to a twist, at most.
    for(uint c=0;c<2;c++) {
      uint o=c==0 ? i : k;
      if(s[o].w<=0) continue;
      float3x3 m=turning(s[n+o],light[o].xyz);
      float most=max(m[0][0],max(m[1][1],m[2][2]));
      float3 r=c==0 ? f.ra : f.rb;
      gives_+=s[o].w+dot(r,r)*most;
      turns+=most;
    }
    float3 along=float3(dot(f.x,p.xyz),dot(y,p.xyz),dot(f.z,p.xyz)),about=float3(dot(f.x,t.xyz),dot(y,t.xyz),dot(f.z,t.xyz));
    if(freeOf(kind)==2) along.z=all;
    if(freeOf(kind)==5) about.z=all;
    if(side!=0) about.x=side;
    // So soft that all that hangs on it moves it by YIELDS, or what it holds when that is more.
    float least=j.who.w*9.81f*h,ratio=turns/gives_,yields=SHARE*YIELDS/h;
    float moves=max(yields/max(length(along),least),max(FLOOR*gives_,SHARE*j.gives.z/(h*h))),leans=max(yields*ratio/max(length(about)*sqrt(ratio),least),FLOOR*turns);
    float3 v=s[2*n+i].xyz+cross(s[3*n+i].xyz,f.ra)-s[2*n+k].xyz-cross(s[3*n+k].xyz,f.rb),spin=s[3*n+i].xyz-s[3*n+k].xyz;
    float3 u=float3(dot(f.x,v),dot(y,v),dot(f.z,v)),o=float3(dot(f.x,spin),dot(y,spin),dot(f.z,spin)),e=float3(dot(f.x,f.e),dot(y,f.e),dot(f.z,f.e));
    // How it is turned beside how it was.
    float4 q=times(back(qb),qa);
    if(q.w<0) q=-q;
    float3 off=turn(qa,2*q.xyz),lean=float3(dot(f.x,off),dot(y,off),dot(f.z,off));
    float angle=2*atan2(dot(q.xyz,j.axis.xyz),q.w);
    float4 drives=float4(j.two.w,j.axis.w,j.gives.xy);
    uint full=uint(pulls[4*id+3].y);
    if(full!=0 && !mends && (any(said[id].push.xyz!=0) || any(said[id].twist.xyz!=0))) full=2;
    for(uint c=0;c<(kind==ROD || kind==SPRING ? 0u : kind==SLIDER ? 2u : 3u);c++) hold(a,c,u[c],e[c],along[c],moves,h,mends);
    if(kind==SLIDER || kind==ROD) flags=free_(a,2,u.z,e.z-j.ends.x,j.ends.y-e.z,moves,kind==SLIDER ? e.z : 0.0f,p.w,t.w,drives,full,gives_,h,mends,sign);
    if(kind==SPRING) goBack(a,2,u.z,e.z-j.ends.y,along.z,j.gives.xy,h);
    if(kind==FIXED || kind==SLIDER) for(uint c=0;c<3;c++) hold(a,3+c,o[c],lean[c],about[c],leans,h,mends);
    if(kind==SOCKET) for(uint c=0;c<3;c++) goBack(a,3+c,o[c],lean[c],about[c],j.gives.xy,h);
    if(kind==HINGE) {
      float3 d=cross(turn(qb,j.axis.xyz),turn(qa,j.axis.xyz));
      hold(a,3,o.x,dot(f.x,d),about.x,leans,h,mends);
      hold(a,4,o.y,dot(y,d),about.y,leans,h,mends);
      flags=free_(a,5,o.z,angle-j.ends.x,j.ends.y-angle,leans,angle,p.w,t.w,drives,full,turns,h,mends,sign);
    }
    if(kind==CONE) {
      if(stops(a,3,o.x,j.ends.z-f.lean,1,side,leans,h,mends)) flags|=SIDE; else goBack(a,3,o.x,lean.x,about.x,j.gives.xy,h);
      goBack(a,4,o.y,lean.y,about.y,j.gives.xy,h);
      flags|=free_(a,5,o.z,(angle-j.ends.x)*f.wide,(j.ends.y-angle)*f.wide,leans,lean.z,p.w,t.w,drives,full,turns,h,mends,sign);
    }
  }
  device float* to=nodes+NODE*j.node.x;
  for(uint r=0;r<6;r++) {
    for(uint c=0;c<6;c++) to[6*r+c]=r==c ? a.more[r] : 0.0f;
    to[RIGHT+r]=a.given[r];
  }
  if(j.node.y!=NONE) join(links+LINK*j.node.y,(j.node.w&1)!=0,a.on,f.x,y,f.z,f.ra,1);
  if(j.node.z!=NONE) join(links+LINK*j.node.z,(j.node.w&2)!=0,a.on,f.x,y,f.z,f.rb,-1);
  said[id].x=float4(f.x,float(flags));
  said[id].z=float4(f.z,sign);
  said[id].ra.xyz=f.ra;
  said[id].rb.xyz=f.rb;
  said[id].push=0;
  said[id].twist=0;
}

// A small symmetric matrix as L D L': 1 over each number of D, and what is below the diagonal of 1 over L, at 10, 20 and 21. A number that rounding made too small to divide by is kept away from 0. There is no loop
// in it: with one, and with small arrays in it, a thread took twelve times as long.
struct Low { float3 d,l; };
static Low lowOf(float3 a,float3 b) {
  Low x;
  float p=max(a.x,1e-30f),l=b.x/p,o=b.y/p,q=max(a.y-l*b.x,max(a.y*1e-7f,1e-30f)),t=b.z-o*b.x,u=t/q,r=max(a.z-o*b.y-u*t,max(a.z*1e-7f,1e-30f));
  x.d=1/float3(p,q,r);
  x.l=float3(-l,l*u-o,-u);
  return x;
}
static float3 lower(Low m,float3 v) { return float3(v.x,v.y+m.l.x*v.x,v.z+m.l.y*v.x+m.l.z*v.y); }
static float3 upper(Low m,float3 v) { return float3(v.x+m.l.x*v.y+m.l.y*v.z,v.y+m.l.z*v.z,v.z); }
static float3x3 whole(Low m) {
  float a=m.l.x*m.d.y+m.l.y*m.l.z*m.d.z,b=m.l.y*m.d.z,c=m.l.z*m.d.z;
  return float3x3(float3(m.d.x+m.l.x*m.l.x*m.d.y+m.l.y*b,a,b),float3(a,m.d.y+m.l.z*c,c),float3(b,c,m.d.z));
}
// 1 over the matrix of a node, in its place. That of a body is below 0.
static void invert(device float* m,float sign) {
  float3 b0=sign*at3(m+18),b1=sign*at3(m+24),b2=sign*at3(m+30);
  Low a=lowOf(sign*float3(m[0],m[7],m[14]),sign*float3(m[6],m[12],m[13]));
  float3 y0=lower(a,b0),y1=lower(a,b1),y2=lower(a,b2),z0=y0*a.d,z1=y1*a.d,z2=y2*a.d;
  Low d=lowOf(sign*float3(m[21],m[28],m[35])-float3(dot(y0,z0),dot(y1,z1),dot(y2,z2)),sign*float3(m[27],m[33],m[34])-float3(dot(y1,z0),dot(y2,z0),dot(y2,z1)));
  float3x3 x=float3x3(upper(a,z0),upper(a,z1),upper(a,z2)),s=whole(d),q=x*s,p=whole(a)+q*transpose(x);
  for(uint r=0;r<3;r++) {
    put3(m+6*r,sign*p[r]);
    put3(m+6*r+3,-sign*float3(q[0][r],q[1][r],q[2][r]));
    put3(m+6*r+18,-sign*q[r]);
    put3(m+6*r+21,sign*s[r]);
  }
}
// What those that go in a round leave to the nodes they were linked to, and to the links between these. targets: which node or link, the first of its `takes`, how many these are, and 1 when nothing was there before;
// takes: the node that goes, and its links to the row and to the column. A node takes its numbers from seven threads, one for each column and one for the right side, a link from six. `first`: the first target of the
// round, `own`: how many of them are nodes.
static void reduce(device float* nodes,device const uint4* takes,device float* links,device const uint4* targets,uint first,uint own,uint id) {
  bool isNode=id<7*own;
  uint x=isNode ? id : id-7*own,c=isNode ? x%7 : x%6;
  uint4 t=targets[first+(isNode ? x/7 : own+x/6)];
  Six all=six(float3(0),float3(0));
  for(uint k=t.y;k<t.y+t.z;k++) {
    uint4 g=takes[k];
    device const float* m=nodes+NODE*g.x;
    device const float* a=links+LINK*g.z;
    Six y=c==6 ? six(m+RIGHT) : six(float3(a[c],a[6+c],a[12+c]),float3(a[18+c],a[24+c],a[30+c]));
    Six z=across(links+LINK*g.y,times(m,y));
    all.v+=z.v;
    all.w+=z.w;
  }
  if(c==6) {
    device float* to=nodes+NODE*t.x+RIGHT;
    put3(to,at3(to)-all.v);
    put3(to+3,at3(to+3)-all.w);
    return;
  }
  device float* to=(isNode ? nodes+NODE*t.x : links+LINK*t.x)+c;
  for(uint r=0;r<6;r++) { float v=r<3 ? all.v[r] : all.w[r-3]; to[6*r]=t.w!=0 ? -v : to[6*r]-v; }
}
// order: the number of the body or joint of each node, 1 for a body, where its links begin and how many these are; later: the node at the other end of each link. What goes last is known first.
static void solve(device float* nodes,device const float* links,device const uint4* order,device const uint* later,uint node) {
  device float* m=nodes+NODE*node;
  uint4 o=order[node];
  Six x=six(m+RIGHT);
  for(uint k=o.z;k<o.z+o.w;k++) {
    Six y=times(links+LINK*k,six(nodes+NODE*later[k]+ANSWER));
    x.v-=y.v;
    x.w-=y.w;
  }
  x=times(m,x);
  put3(m+ANSWER,x.v);
  put3(m+ANSWER+3,x.w);
}
// Rounds with many nodes have a kernel for each of their parts. pass: the first node of the round, or the first target and how many of them are nodes.
kernel void bodyLinkInvert(PASS,CTL,NODES,ORDER,ID) {
  if(!isHalted(ctl)) invert(nodes+NODE*(pass.x+id),order[pass.x+id].y!=0 ? -1.0f : 1.0f);
}
kernel void bodyLinkReduce(PASS,CTL,NODES,device const uint4* takes [[buffer(8)]],LINKS,device const uint4* targets [[buffer(15)]],ID) {
  if(!isHalted(ctl)) reduce(nodes,takes,links,targets,pass.x,pass.y,id);
}
kernel void bodyLinkSolve(PASS,CTL,NODES,LINKS,ORDER,device const uint* later [[buffer(11)]],ID) {
  if(!isHalted(ctl)) solve(nodes,links,order,later,pass.x+id);
}
// All others are done by one group of threads, which wait for each other. pass: the first of these rounds, the one after the last, and down to which it goes back. rounds: for each its first node, how many nodes, and the
// most links that one of these has; then its first target, how many of the targets are nodes, and how many targets.
kernel void bodyLinkRounds(PASS,CTL,NODES,device const uint4* takes [[buffer(8)]],LINKS,ORDER,device const uint* later [[buffer(11)]],device const uint4* rounds [[buffer(13)]],device const uint4* targets [[buffer(15)]],
  uint i [[thread_index_in_threadgroup]],uint many [[threads_per_threadgroup]],uint g [[simdgroup_index_in_threadgroup]],uint groups [[simdgroups_per_threadgroup]]) {
  if(isHalted(ctl)) return;
  for(uint r=pass.x;r<pass.y;r++) {
    uint4 a=rounds[2*r],b=rounds[2*r+1];
    for(uint k=i;k<a.y;k+=many) invert(nodes+NODE*(a.x+k),order[a.x+k].y!=0 ? -1.0f : 1.0f);
    threadgroup_barrier(mem_flags::mem_device);
    uint all=7*b.y+6*(b.z-b.y);
    for(uint k=i;k<all;k+=many) reduce(nodes,takes,links,targets,b.x,b.y,k);
    threadgroup_barrier(mem_flags::mem_device);
  }
  uint lane=i%32;
  for(uint r=pass.y;r>pass.z;r--) {
    uint4 a=rounds[2*r-2];
    if(a.z<=LINKED) {
      for(uint k=i;k<a.y;k+=many) solve(nodes,links,order,later,a.x+k);
      threadgroup_barrier(mem_flags::mem_device);
      continue;
    }
    // With many links: a number of a node for each 32 threads, a link for each of them. All threads go through this equally often, as they have to where NVIDIA's GPUs add up.
    for(uint first=0;first<6*a.y;first+=groups) {
      uint k=first+g,node=a.x+min(k/6,a.y-1),row=k%6;
      uint4 o=order[node];
      float x=0;
      if(k<6*a.y) for(uint l=o.z+lane;l<o.z+o.w;l+=32) {
        device const float* y=nodes+NODE*later[l]+ANSWER;
        device const float* m=links+LINK*l+6*row;
        x+=dot(at3(m),at3(y))+dot(at3(m+3),at3(y+3));
      }
      x=simd_sum(x);
      if(lane==0 && k<6*a.y) nodes[NODE*node+RIGHT+row]-=x;
    }
    threadgroup_barrier(mem_flags::mem_device);
    for(uint k=i;k<6*a.y;k+=many) {
      device float* m=nodes+NODE*(a.x+k/6);
      uint row=k%6;
      m[ANSWER+row]=dot(at3(m+6*row),at3(m+RIGHT))+dot(at3(m+6*row+3),at3(m+RIGHT+3));
    }
    threadgroup_barrier(mem_flags::mem_device);
  }
}

// MARK: what comes of it

kernel void bodyLinkApply(WORLD,PASS,CTL,JOINTS,device const float* nodes [[buffer(7)]],PULLS,SAID,ID) {
  if(isHalted(ctl) || pulls[4*id+3].x!=0) return;
  device const Joint& j=joints[id];
  Six a=six(nodes+NODE*j.node.x+ANSWER);
  uint way=freeOf(uint(j.who.z)),flags=uint(said[id].x.w);
  float3 x=said[id].x.xyz,z=said[id].z.xyz,y=cross(z,x);
  float4 p=pulls[4*id],t=pulls[4*id+1],sum=pulls[4*id+2];
  float cut=0;
  if(way<6) {
    float more=way==2 ? a.v.z : a.w.z,can=(flags&MOTOR)!=0 ? j.two.w*w.pull.w : FAR,was=p.w+t.w;
    if((flags&LIMIT)!=0) p.w=said[id].z.w>0 ? min(0.0f,p.w+more) : max(0.0f,p.w+more);
    else {
      p.w=0;
      if((flags&MOTOR)!=0) pulls[4*id+3].y=abs(t.w+more)>can ? 1.0f : 0.0f;
      t.w=clamp(t.w+more,-can,can);
    }
    if((flags&MOTOR)!=0) cut=p.w+t.w-was-more;
    if(way==2) a.v.z=0; else a.w.z=0;
  }
  if((flags&SIDE)!=0) { sum.w=min(0.0f,sum.w+a.w.x); a.w.x=0; } else sum.w=0;
  p.xyz+=a.v.x*x+a.v.y*y+a.v.z*z;
  t.xyz+=a.w.x*x+a.w.y*y+a.w.z*z;
  if(pass.y==REST) sum.xyz+=way==2 ? p.xyz+(p.w+t.w)*z : p.xyz;
  pulls[4*id]=p;
  pulls[4*id+1]=t;
  pulls[4*id+2]=sum;
  // What a motor could not do its bodies felt all the same: that is given back (bodyLinkOwed).
  if(cut!=0) { if(way==2) said[id].push.xyz+=cut*z; else said[id].twist.xyz+=cut*z; }
}
kernel void bodyLinkTake(WORLD,STATE,CTL,device const float* nodes [[buffer(7)]],device const uint4* members [[buffer(10)]],ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x,i=members[id].x;
  Six a=six(nodes+NODE*members[id].y+ANSWER);
  s[2*n+i].xyz+=a.v;
  s[3*n+i].xyz+=a.w;
}
kernel void bodyLinkOwed(WORLD,STATE,CTL,device const uint4* members [[buffer(10)]],device const uint* holds [[buffer(11)]],device const Said* said [[buffer(13)]],LIGHT,ID) {
  if(isHalted(ctl)) return;
  uint4 m=members[id];
  uint n=w.count.x,i=m.x;
  float3 p=0,t=0;
  for(uint k=m.z;k<m.z+m.w;k++) {
    device const Said& a=said[holds[k]>>1];
    bool second=(holds[k]&1)!=0;
    float3 f=second ? -a.push.xyz : a.push.xyz;
    p+=f;
    t+=cross(second ? a.rb.xyz : a.ra.xyz,f)+(second ? -a.twist.xyz : a.twist.xyz);
  }
  s[2*n+i].xyz+=s[i].w*p;
  s[3*n+i].xyz+=turning(s[n+i],light[i].xyz)*t;
}
kernel void bodyLinkDrift(WORLD,STATE,CTL,device float4* base [[buffer(8)]],LIGHT,ID) {
  if(s[id].w<=0 || isHalted(ctl)) return;
  drift(id,w.count.x,w.pull.w,light[id].xyz,s,base);
}
// By how much more than it bears a joint was pulled at in a tick, with its number behind: 0 when it bears it. The first 14 bits stand for up to 65,536 times as much.
static uint overOf(constant World& w,device const Joint& j,device const float4* pulls,uint id) {
  if(j.gives.w<=0 || pulls[4*id+3].x!=0) return 0;
  float over=length(pulls[4*id+2].xyz)/(j.gives.w*w.pull.w*float(w.pushes.z));
  return over>1 ? (min((as_type<uint>(over)-0x3f800000)>>13,0x3fffu)<<18)+id+1 : 0u;
}
// How much is wrong with a joint at the end of a tick, in metres and radians, and which of all that hang together is pulled at hardest by what it bears.
kernel void bodyLinkEnd(WORLD,STATE,CTL,JOINTS,device atomic_uint* worst [[buffer(8)]],PULLS,ID) {
  if(isHalted(ctl) || pulls[4*id+3].x!=0) return;
  device const Joint& j=joints[id];
  uint n=w.count.x,kind=uint(j.who.z);
  Frame f=frameOf(j,n,s);
  float4 qa=s[n+uint(j.who.x)],qb=times(s[n+uint(j.who.y)],j.rest),q=times(back(qb),qa);
  if(q.w<0) q=-q;
  float along=dot(f.e,f.z),angle=2*atan2(dot(q.xyz,j.axis.xyz),q.w),wrong=0;
  if(kind==SLIDER) wrong=max(length(f.e-along*f.z),2*length(q.xyz)); else if(kind!=ROD && kind!=SPRING) wrong=length(f.e);
  if(kind==ROD || kind==SLIDER) wrong=max(wrong,max(j.ends.x-along,along-j.ends.y));
  if(kind==FIXED) wrong=max(wrong,2*length(q.xyz));
  if(kind==HINGE) wrong=max(wrong,length(cross(turn(qb,j.axis.xyz),turn(qa,j.axis.xyz))));
  if(kind==HINGE || kind==CONE) wrong=max(wrong,max(j.ends.x-angle,angle-j.ends.y));
  if(kind==CONE) wrong=max(wrong,f.lean-j.ends.z);
  if(wrong>0) atomic_fetch_max_explicit(ctl+ERROR,as_type<uint>(wrong),RELAXED);
  uint over=overOf(w,j,pulls,id);
  if(over!=0) atomic_fetch_max_explicit(worst+uint(j.one.w),over,RELAXED);
}
// That one gives way, and no other in the same tick: once it has, the others may bear what is left. All joints of a rope are pulled at alike, and it would come apart at every one of them. torn: for the processor,
// the number of that tick.
kernel void bodyLinkSnap(WORLD,CTL,JOINTS,device uint* torn [[buffer(7)]],device atomic_uint* worst [[buffer(8)]],PULLS,ID) {
  if(isHalted(ctl)) return;
  uint over=overOf(w,joints[id],pulls,id);
  if(over==0 || over!=atomic_load_explicit(worst+uint(joints[id].one.w),RELAXED)) return;
  for(uint c=0;c<3;c++) pulls[4*id+c]=0;
  pulls[4*id+3]=float4(1,0,0,0);
  torn[id]=w.ties.z>>8;
}
