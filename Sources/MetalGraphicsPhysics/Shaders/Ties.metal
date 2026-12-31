#include "Bodies.h"
using namespace bodies;
// What ties have to bear, which hold bodies together by the faces that they share (docs/Physics.md ▸ Ties).
//
// All that hangs together moves as one body, so nothing is strained there. How much each tie bears is worked out beside that: a face is a spring as stiff as it is large, what lies between the
// faces is stiff, and looked for is by how much each body would be shifted and turned by what pushes it and by its own weight. That is done twice, and both together are what it bears. For what
// goes on pushing a tick does some rounds from where the last one got to, so that is found by and by, as exactly as one likes. What comes suddenly begins with nothing in every tick: it spreads by
// a body in a round, is strongest where it hits, and leaves nothing behind. All of this is in the axes that the bodies had at tick 0, for how they lie to each other does not change while they hang
// together.
//
// What a tie bears, in Pa, is what its face pulls with, more of it at an edge where it is bent, and what it is sheared with. Where that is more than it can the processor cuts it, sees what still
// hangs together, and gives the tick again.

#define RELAXED memory_order_relaxed
#define WORLD constant World& w [[buffer(0)]]
#define STATE device const float4* s [[buffer(1)]]
#define DIMS device const float4* dims [[buffer(2)]]
#define KNOTS device const Knot* knots [[buffer(3)]]
#define PASS constant uint4& pass [[buffer(4)]]
#define CTL device atomic_uint* ctl [[buffer(5)]]
#define CUT device const uint* cut [[buffer(12)]]
#define ID uint id [[thread_position_in_grid]]

constant float HIT=4;             // what comes at once lasts for 2 ms, a quarter of a tick, and is as much stronger
constant float STIFFENS=1048576;  // loads are counted in parts of what would tear a body off in a tick, and those of a whole in parts of what it weighs
constant float MOST=134217728;    // the most of that from one push
constant float CRUSHED=10;        // how much more it bears when it is pressed than when it is pulled at
constant float RUBS=0.6f;         // how much more shear it bears for what presses it
constant float ALSO=0.7f;         // a tie gives way when it bears too much, and at least this much of what that bears which bears the most of all that hang together: what is hit hardest gives way first
constant uint EASES=16,TRIES=32;  // when a tick was given so often because of that, all that bears too much gives way at once; and after so often nothing does any more, but a tick later
constant float SOON=1.0f/32;       // what pushes goes on pushing by as much more of it in a tick, and all of it that does not yet comes suddenly
constant float LITTLE=0.001f;     // what comes suddenly is looked at when it is more than this of what would tear a body off
constant float FADES=1.0f/4096;   // what nothing holds as a whole may be anywhere, so it goes back to its own place by this share in a round

// A tied body: its number, where its links begin and how many there are; and the N·s that would tear it off in a tick, with how far it reaches and how large its faces are on an average, in m² and in
// parts of what they are for all.
struct Knot { uint4 code; float4 bears; };
// A tie as one of its two bodies has it: from its middle to that of the face, with the area; the same from the other one, with that one's number among the tied, or NONE for what stands; and how stiff
// the face is against turning: around x, y and z, and around two of them at once (xy, yz, zx) with the number of the tie.
struct Link { float4 own,other,turns,skew; };
// A tie: from the middle of the first body to that of the face, with the area; the same from the second, with the most tension it bears in Pa; its normal out of the first toward the second, with the
// number of the first; how the face spreads about its middle (the integrals of x², y², z²), with the number of the second, or NONE; and those of xy, yz, zx, with by how much more than that it is
// held against turning.
struct Tie { float4 one,two,normal,spread,skew; };

// A matrix that is the same across, by its diagonal and what is beside it (xy, yz, zx).
static float3 across(float3 d,float3 o,float3 v) { return d*v+float3(o.x*v.y+o.z*v.z,o.x*v.x+o.y*v.z,o.z*v.x+o.y*v.y); }
static float3 solved(float3 d,float3 o,float3 v) {
  float3 a=float3(d.y*d.z-o.y*o.y,d.x*d.z-o.z*o.z,d.x*d.y-o.x*o.x),b=float3(o.z*o.y-o.x*d.z,o.x*o.z-o.y*d.x,o.x*o.y-o.z*d.y);
  return across(a,b,v)/max(d.x*a.x+o.x*b.x+o.z*b.z,1e-20f);
}
static uint knotOf(uint i,uint n,device const float4* s,device const float4* dims) { return s[i].w<0 ? uint(dims[4*n+i].w) : 0; }

// MARK: what pushes

// loads: for each tied body the N·s and N·m·s that push it in this tick, six whole numbers for what would go on as it does at the end of it and six for what came at once; then ten for where that holds
// it which it lies on (`lies`). Behind them for each place of a whole twelve like the first, twelve for what it lies on, and ten for where.
//
// Where a free whole lies on something, how much of it lies where is a matter of chance, for what is stiff can lie on many places in many ways. So only all of that together is taken as it was found.
// How hard each place goes on pushing follows from how all is strained, as if there were a face there that is tied to what is below; and what comes suddenly is shared out evenly.
constant uint EACH=22,WHOLE=34;
constant float LIES_BY=0.0005f;   // what is closer than this in m to something below lies on it, whether or not that pushed in this tick
static void add(device atomic_int* loads,uint at,float3 f,float3 t,float unit,float reach) {
  float3 a=clamp(f*(STIFFENS/unit),-MOST,MOST),b=clamp(t*(STIFFENS/(unit*reach)),-MOST,MOST);
  atomic_fetch_add_explicit(loads+at,int(a.x),RELAXED);
  atomic_fetch_add_explicit(loads+at+1,int(a.y),RELAXED);
  atomic_fetch_add_explicit(loads+at+2,int(a.z),RELAXED);
  atomic_fetch_add_explicit(loads+at+3,int(b.x),RELAXED);
  atomic_fetch_add_explicit(loads+at+4,int(b.y),RELAXED);
  atomic_fetch_add_explicit(loads+at+5,int(b.z),RELAXED);
}
static float3 told(device atomic_int* loads,uint at) {
  return float3(float(atomic_load_explicit(loads+at,RELAXED)),float(atomic_load_explicit(loads+at+1,RELAXED)),float(atomic_load_explicit(loads+at+2,RELAXED)));
}
// What holds something from below: how large the faces are together, their sum with where they are, and how they hold it against turning.
struct Below { float all; float3 at,turns,skew; };
static void lies(device atomic_int* loads,uint at,Below b,float unit) {
  atomic_fetch_add_explicit(loads+at,int(round(b.all*unit)),RELAXED);
  atomic_fetch_add_explicit(loads+at+1,int(round(b.at.x*unit)),RELAXED);
  atomic_fetch_add_explicit(loads+at+2,int(round(b.at.y*unit)),RELAXED);
  atomic_fetch_add_explicit(loads+at+3,int(round(b.at.z*unit)),RELAXED);
  atomic_fetch_add_explicit(loads+at+4,int(round(b.turns.x*unit)),RELAXED);
  atomic_fetch_add_explicit(loads+at+5,int(round(b.turns.y*unit)),RELAXED);
  atomic_fetch_add_explicit(loads+at+6,int(round(b.turns.z*unit)),RELAXED);
  atomic_fetch_add_explicit(loads+at+7,int(round(b.skew.x*unit)),RELAXED);
  atomic_fetch_add_explicit(loads+at+8,int(round(b.skew.y*unit)),RELAXED);
  atomic_fetch_add_explicit(loads+at+9,int(round(b.skew.z*unit)),RELAXED);
}
static Below below(device atomic_int* loads,uint at,float unit) {
  Below b;
  b.all=float(atomic_load_explicit(loads+at,RELAXED))/unit;
  b.at=told(loads,at+1)/unit; b.turns=told(loads,at+4)/unit; b.skew=told(loads,at+7)/unit;
  return b;
}
// The same around another place, from where that one is at `x`.
static Below around(Below b,float3 x) {
  Below a;
  a.all=b.all;
  a.at=b.at+b.all*x;
  a.turns=b.turns+2*(float3(dot(x,b.at))-x*b.at)+b.all*(float3(dot(x,x))-x*x);
  a.skew=b.skew-float3(x.x*b.at.y+x.y*b.at.x,x.y*b.at.z+x.z*b.at.y,x.z*b.at.x+x.x*b.at.z)-b.all*float3(x.x*x.y,x.y*x.z,x.z*x.x);
  return a;
}
static Below scaled(Below b,float faces,float size) { b.all*=faces; b.at*=faces*size; b.turns*=faces*size*size; b.skew*=faces*size*size; return b; }
kernel void bodyTieClear(CTL,device int* loads [[buffer(14)]],ID) {
  if(!isHalted(ctl)) loads[id]=0;
}
// What touches: all that pushed in the tick, or in a part of it.
kernel void bodyTieLoad(WORLD,STATE,DIMS,KNOTS,CTL,device const Row* rows [[buffer(7)]],device atomic_int* loads [[buffer(14)]],device const Arms* arms [[buffer(15)]],ID) {
  if(isHalted(ctl) || id>=atomic_load_explicit(ctl+ROWS,RELAXED)) return;
  uint4 code=rows[id].code;
  uint n=w.count.x,a=code.x&0xffff,b=code.x>>16,i=code.y>>16,j=code.y&0xffff,count=pointsOf(code.z);
  float all=as_type<float>(code.w),last=0,some=0,near=0;
  if(all<=0 && s[a].w!=0 && s[b].w!=0) return;
  if(ownerOf(i,n,s,dims)!=a) { uint k=i; i=j; j=k; }
  uint p=knotOf(i,n,s,dims),q=knotOf(j,n,s,dims);
  if(p==0 && q==0) return;
  // Where it pushes: the middle of its points by what each pushed with last, or of those that pushed at all.
  float3 ra=0,rb=0,sa=0,sb=0,rubs=0;
  for(uint k=0;k<count;k++) {
    float4 f=rows[id].push[k];
    float3 x=arms[id].ra[k].xyz,y=arms[id].rb[k].xyz;
    last+=f.w; rubs+=f.xyz; ra+=f.w*x; rb+=f.w*y;
    if((code.z>>(3+k)&1)!=0) { some+=1; sa+=x; sb+=y; }
    if((code.z>>(3+k)&1)!=0 || arms[id].ra[k].w<LIES_BY) near+=1;
  }
  some=max(some,1.0f);
  if(last>0) { ra/=last; rb/=last; } else { ra=sa/some; rb=sb/some; }
  // What the last small step pushed with it would have pushed with in all of them, had it only lain there. The rest came at once.
  float stays=min(all,float(w.pushes.z/w.exact.w)*last),comes=HIT*(all-stays);
  float3 N=rows[id].normal.xyz,way=N+(last>0 ? 1/last : 0.0f)*rubs;
  for(uint side=0;side<2;side++) {
    uint knot=side==0 ? p : q,c=side==0 ? a : b,other=side==0 ? b : a,own=side==0 ? i : j;
    if(knot==0) continue;
    float3 r=side==0 ? ra : rb,f=side==0 ? way : -way,middle=turn(s[n+c],dims[2*n+own].xyz);
    float unit=knots[knot-1].bears.x,reach=knots[knot-1].bears.y,down=length(w.pull.xyz);
    uint at=EACH*(knot-1);
    // What pushes a free whole from below and is not much lighter carries it.
    if(c<w.count.y || s[other].w>2*s[c].w || dot(side==0 ? N : -N,w.pull.xyz)>=-0.5f*down || near==0) {
      if(all<=0) continue;
      float3 t=cross(r-middle,f);
      add(loads,at,stays*f,stays*t,unit,reach);
      add(loads,at+6,comes*f,comes*t,unit,reach);
      continue;
    }
    if(all>0) {
      uint whole=EACH*w.ties.x+WHOLE*(c-w.count.y)+12;
      add(loads,whole,stays*f,stays*cross(r,f),dims[2*n+c].z,dims[c].x);
      add(loads,whole+6,comes*f,comes*cross(r,f),dims[2*n+c].z,dims[c].x);
    }
    float4 rest=times(dims[3*n+c],back(s[n+c]));
    for(uint k=0;k<count;k++) if((code.z>>(3+k)&1)!=0 || arms[id].ra[k].w<LIES_BY) {
      Below one;
      one.all=1/near; one.at=0; one.turns=0; one.skew=0;
      lies(loads,at+12,around(one,clamp(turn(rest,(side==0 ? arms[id].ra[k].xyz : arms[id].rb[k].xyz)-middle)/reach,-4.0f,4.0f)),STIFFENS);
    }
  }
}
// What pushes from outside (bodyPush). A push in N·s comes at once, as an explosion does; what makes a body so much faster goes on, as water does.
kernel void bodyTiePush(WORLD,STATE,DIMS,KNOTS,CTL,device const float4* pushes [[buffer(8)]],device atomic_int* loads [[buffer(14)]],ID) {
  if(id>=w.pushes.x || isHalted(ctl)) return;
  uint n=w.count.x,i=as_type<uint>(pushes[4*id].w),k=knotOf(i,n,s,dims);
  if(k==0) return;
  add(loads,EACH*(k-1),-pushes[4*id+2].xyz/s[i].w,stopping(s[n+i],dims[n+i].xyz,pushes[4*id+3].xyz),knots[k-1].bears.x,knots[k-1].bears.y);
  add(loads,EACH*(k-1)+6,HIT*pushes[4*id].xyz,HIT*pushes[4*id+1].xyz,knots[k-1].bears.x,knots[k-1].bears.y);
}
// What pushes a whole that nothing holds: all that pushes what is in it. And where it lies on something, in parts of how far it reaches.
kernel void bodyTieSum(WORLD,STATE,DIMS,KNOTS,CTL,device atomic_int* loads [[buffer(14)]],ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x,i=knots[id].code.x,c=ownerOf(i,n,s,dims);
  if(c==i || c<w.count.y) return;
  float unit=knots[id].bears.x/STIFFENS,reach=knots[id].bears.y,size=dims[c].x;
  uint whole=EACH*w.ties.x+WHOLE*(c-w.count.y);
  float3 r=s[i].xyz-s[c].xyz;
  for(uint part=0;part<2;part++) {
    float3 f=told(loads,EACH*id+6*part)*unit,t=told(loads,EACH*id+6*part+3)*(unit*reach);
    if(any(f!=0) || any(t!=0)) add(loads,whole+6*part,f,cross(r,f)+t,dims[2*n+c].z,size);
  }
  Below b=below(loads,EACH*id+12,STIFFENS);
  if(b.all>0) lies(loads,whole+24,around(scaled(b,knots[id].bears.w,reach/size),turn(dims[3*n+c],dims[2*n+i].xyz)/size),dims[c].y);
}
// forces: what strains each body, in N and N·m around the axes of tick 0: two rows for each by what goes on pushing it, and two by what a free whole lies on; from both the next tick goes on.
// Then two for each by what comes suddenly. On one that is held by what stands that is all that pushes it, with its weight. A free whole goes and turns ever faster by what pushes
// it, so there it is what is left of that when each body has got what it needs for this. What pushes for long goes on pushing by and by, and what is gone goes in the same way: until then it comes
// suddenly.
// held: three rows for each: how large the faces are together by which it lies on something, in m², with where they are on an average, and how they hold it against turning.
kernel void bodyTieForce(WORLD,STATE,DIMS,KNOTS,CTL,PASS,device float4* held [[buffer(8)]],device const float4* was [[buffer(10)]],device float4* forces [[buffer(11)]],
  device atomic_uint* peaks [[buffer(13)]],device atomic_int* loads [[buffer(14)]],ID) {
  if(isHalted(ctl)) return;
  uint n=w.count.x,i=knots[id].code.x,c=ownerOf(i,n,s,dims),lying=2*(w.ties.x+id),comes=2*(2*w.ties.x+id);
  atomic_store_explicit(peaks+c,0,RELAXED);
  for(uint k=0;k<3;k++) held[3*id+k]=0;
  if(c==i) {
    forces[2*id]=float4(0,0,0,1); forces[lying]=0; forces[comes]=float4(0,0,0,1);
    forces[2*id+1]=0; forces[lying+1]=0; forces[comes+1]=0;
    return;
  }
  float bears=knots[id].bears.x,reach=knots[id].bears.y,unit=bears/STIFFENS,m=-1/s[i].w,dt=w.pull.w*float(w.pushes.z),holds=1;
  float4 rest=times(dims[3*n+c],back(s[n+c]));
  // Before the first tick all of it goes on already (pass.x).
  float soon=pass.x!=0 ? 1.0f : SOON;
  // By what goes on, by what comes at once, and by what it lies on: as much of that as goes on.
  float3 f[3],t[3];
  for(uint part=0;part<2;part++) {
    f[part]=turn(rest,told(loads,EACH*id+6*part)*unit);
    t[part]=turn(rest,told(loads,EACH*id+6*part+3)*(unit*reach));
  }
  f[2]=0; t[2]=0;
  Below b=below(loads,EACH*id+12,STIFFENS);
  if(c<w.count.y) f[0]+=turn(rest,(m*dt)*w.pull.xyz);
  else {
    holds=1-FADES;
    uint whole=EACH*w.ties.x+WHOLE*(c-w.count.y);
    // What has only lain there since the beginning has done so for long.
    if(length(told(loads,whole))+length(told(loads,whole+6))<0.01f*length(told(loads,whole+12))) soon=max(soon,1/float(max(w.ties.z>>8,1u)));
    float size=dims[c].x,push=dims[2*n+c].z/STIFFENS;
    float3 r=s[i].xyz-s[c].xyz,spin=s[3*n+c].xyz,gives=dims[n+c].xyz,own=dims[n+i].xyz;
    for(uint part=0;part<2;part++) {
      float goes=part==0 ? dt : 0.0f;
      float3 F=(told(loads,whole+6*part)+told(loads,whole+12+6*part))*push,T=(told(loads,whole+6*part+3)+told(loads,whole+6*part+15))*(push*size);
      float3 faster=F*s[c].w,turns=turning(s[n+c],gives)*(T-goes*cross(spin,stopping(s[n+c],gives,spin)));
      f[part]-=turn(rest,m*(faster+cross(turns,r)+goes*cross(spin,cross(spin,r))));
      t[part]-=turn(rest,stopping(s[n+i],own,turns)+goes*cross(spin,stopping(s[n+i],own,spin)));
    }
    if(b.all>0) {
      // All the places where it lies on something would let it through by so much, and turn it, if they were as stiff as they are large.
      Below all=below(loads,whole+24,dims[c].y),mine=scaled(b,knots[id].bears.w,reach/size);
      float3 x=turn(dims[3*n+c],dims[2*n+i].xyz)/size,mean=all.at/all.all;
      float3 stiff=all.turns-all.all*(float3(dot(mean,mean))-mean*mean)+1e-4f*all.all,skew=all.skew+all.all*float3(mean.x*mean.y,mean.y*mean.z,mean.z*mean.x);
      for(uint part=0;part<2;part++) {
        float3 F=turn(rest,told(loads,whole+12+6*part)*push),T=turn(rest,told(loads,whole+15+6*part)*push);
        float3 o=solved(stiff,skew,T-cross(mean,F)),u=F/all.all-cross(o,mean)+cross(o,x);
        F=mine.all*u+cross(o,mine.at);
        T=size*(cross(mine.at,u)+across(mine.turns,mine.skew,o));
        f[2-part]+=F; t[2-part]+=T;
      }
    }
  }
  float3 F=was[2*id].xyz,T=was[2*id+1].xyz,G=was[lying].xyz,H=was[lying+1].xyz;
  for(uint k=0;k<3;k++) { f[k]/=dt; t[k]/=dt; }
  F+=soon*(f[0]-F); T+=soon*(t[0]-T);
  G+=soon*(f[2]-G); H+=soon*(t[2]-H);
  float3 f1=f[1]+(f[0]-F)+(f[2]-G),t1=t[1]+(t[0]-T)+(t[2]-H);
  if(max(length(f1),length(t1)/reach)*dt>LITTLE*bears) atomic_store_explicit(ctl+SUDDEN,1,RELAXED);
  forces[2*id]=float4(F,holds); forces[2*id+1]=float4(T,0);
  forces[lying]=float4(G,0); forces[lying+1]=float4(H,0);
  forces[comes]=float4(f1,1); forces[comes+1]=float4(t1,0);
  if(b.all<=0) return;
  b=scaled(b,knots[id].bears.z,reach);
  held[3*id]=float4(b.at,b.all);
  held[3*id+1]=float4(b.turns,0);
  held[3*id+2]=float4(b.skew,0);
}

// MARK: how it is strained

// strain: four rows of four numbers for each tied body: by how much it is shifted, in metres times how stiff a face of a square metre is, and turned, and by how much that was in the last round.
// Each goes toward where the others would have it, by a share (pass.y) of that way, and once more by a share (pass.x) of the way that it went in the last round, for that finds what many bodies in a
// row bear much sooner. pass.z: 0 for what goes on pushing, 1 for what comes suddenly, 2 for that in its first round, when nothing is strained by it yet.
kernel void bodyTieRound(KNOTS,PASS,CTL,device const Link* links [[buffer(6)]],device const float4* held [[buffer(8)]],device const float4* from [[buffer(9)]],device float4* into [[buffer(10)]],device const float4* forces [[buffer(11)]],CUT,ID) {
  if(isHalted(ctl) || (pass.z>0 && atomic_load_explicit(ctl+SUDDEN,RELAXED)==0)) return;
  Knot k=knots[id];
  bool goes=pass.z<2;
  float3 u=goes ? from[4*id].xyz : float3(0),o=goes ? from[4*id+1].xyz : float3(0),f=forces[2*id].xyz,t=forces[2*id+1].xyz,mean=0,d=0,e=0;
  float area=0;
  for(uint q=k.code.y;q<k.code.y+k.code.z;q++) {
    Link l=links[q];
    if(cut[as_type<uint>(l.skew.w)]!=0) continue;
    uint j=as_type<uint>(l.other.w);
    float3 r=l.own.xyz,U=0,O=0;
    if(j!=NONE && goes) { U=from[4*j].xyz; O=from[4*j+1].xyz; }
    float A=l.own.w;
    float3 pull=A*(U+cross(O,l.other.xyz)-u-cross(o,r));
    f+=pull;
    t+=cross(r,pull)+across(l.turns.xyz,l.skew.xyz,O-o);
    area+=A;
    mean+=A*r;
    d+=A*(float3(dot(r,r))-r*r)+l.turns.xyz;
    e+=l.skew.xyz-A*float3(r.x*r.y,r.y*r.z,r.z*r.x);
  }
  // What a free whole lies on holds it as a face would. What comes suddenly is shared out already.
  float A=held[3*id].w;
  if(pass.z==0 && A>0) {
    float3 S=held[3*id].xyz,D=held[3*id+1].xyz,E=held[3*id+2].xyz;
    f-=A*u+cross(o,S);
    t-=cross(S,u)+across(D,E,o);
    area+=A; mean+=S; d+=D; e+=E;
  }
  if(area<=0) { for(uint q=0;q<4;q++) into[4*id+q]=0; return; }
  mean/=area;
  d-=area*(float3(dot(mean,mean))-mean*mean);
  e+=area*float3(mean.x*mean.y,mean.y*mean.z,mean.z*mean.x);
  // In parts of its own size, so that a small one stays as exact as a large one.
  float size=1/(area*k.bears.y*k.bears.y),again=as_type<float>(pass.x),far=as_type<float>(pass.y),holds=forces[2*id].w;
  float3 spin=solved(d*size,e*size,(t-cross(mean,f))*size),shift=far*(f/area-cross(spin,mean));
  spin*=far;
  if(goes) {
    shift+=again*from[4*id+2].xyz;
    spin+=again*from[4*id+3].xyz;
  }
  into[4*id]=float4(holds*(u+shift),0);
  into[4*id+1]=float4(holds*(o+spin),0);
  into[4*id+2]=float4(shift,0);
  into[4*id+3]=float4(spin,0);
}

// MARK: what gives way

// bears: how much of what it can each tie bears. peaks: the most of that in a whole, and in all that something holds that stands, by the number of the body that they go with.
kernel void bodyTieStress(WORLD,STATE,DIMS,KNOTS,CTL,device const Tie* ties [[buffer(6)]],device const float4* strain [[buffer(9)]],device const float4* sudden [[buffer(10)]],
  device float* bears [[buffer(11)]],CUT,device atomic_uint* peaks [[buffer(13)]],ID) {
  bears[id]=0;
  if(isHalted(ctl) || cut[id]!=0) return;
  Tie t=ties[id];
  uint a=as_type<uint>(t.normal.w),b=as_type<uint>(t.spread.w);
  bool both=atomic_load_explicit(ctl+SUDDEN,RELAXED)!=0;
  float3 N=t.normal.xyz,U=0,O=0,u=strain[4*a].xyz,o=strain[4*a+1].xyz;
  if(b!=NONE) { U=strain[4*b].xyz; O=strain[4*b+1].xyz; }
  if(both) {
    u+=sudden[4*a].xyz; o+=sudden[4*a+1].xyz;
    if(b!=NONE) { U+=sudden[4*b].xyz; O+=sudden[4*b+1].xyz; }
  }
  float3 d=U+cross(O,t.two.xyz)-u-cross(o,t.one.xyz),v=O-o;
  float pull=dot(d,N),A=t.one.w,all=t.spread.x+t.spread.y+t.spread.z,size=1/max(all,1e-20f);
  // What turns it is borne by the face alone, however stiff it was taken to be.
  float3 stiff=(float3(all)-t.spread.xyz)*size,skew=-t.skew.xyz*size;
  v+=(t.skew.w*size)*solved(stiff,skew,v);
  float3 e=cross(N,v);
  float edge=sqrt(max(3*dot(e,across(t.spread.xyz,t.skew.xyz,e))/A,0.0f)),shear=length(d-pull*N)+abs(dot(v,N))*sqrt(1.5f*all/A);
  float most=t.two.w,share=max((edge+pull)/most,max((edge-pull)/(CRUSHED*most),shear/(most+RUBS*max(-pull,0.0f))));
  if(!(share>0)) return;
  bears[id]=share;
  uint bits=as_type<uint>(share);
  atomic_fetch_max_explicit(peaks+ownerOf(knots[a].code.x,w.count.x,s,dims),bits,RELAXED);
  atomic_fetch_max_explicit(ctl+TIGHT,bits,RELAXED);
}
// snaps: for the processor, a bit for each tie that gives way. In a tick that was halted before this nothing bears anything.
kernel void bodyTieSnap(WORLD,STATE,DIMS,KNOTS,CTL,device const Tie* ties [[buffer(6)]],device atomic_uint* snaps [[buffer(8)]],device const float* bears [[buffer(11)]],device const uint* peaks [[buffer(13)]],ID) {
  uint tries=w.ties.z&255;
  if(tries>=TRIES || bears[id]<1) return;
  uint c=ownerOf(knots[as_type<uint>(ties[id].normal.w)].code.x,w.count.x,s,dims);
  if(bears[id]<ALSO*max(1-float(tries)/float(EASES),0.0f)*as_type<float>(peaks[c])) return;
  atomic_fetch_or_explicit(snaps+id/32,1u<<(id%32),RELAXED);
  atomic_fetch_or_explicit(ctl+HALT,SNAPS,RELAXED);
}
