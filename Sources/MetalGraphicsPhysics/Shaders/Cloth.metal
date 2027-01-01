#include "Cloth.h"
using namespace bodies;
using namespace cloths;
// Cloth by itself: what its threads and its bending do to its points in a fine step, and where it comes near itself. What the solid bodies have to do with it is in ClothThings.metal.
//
// The kernels of a fine step have one list of buffers for all of them, 0 to 15, so that only what changes is set again.
#define SHEETS constant Sheets& w [[buffer(0)]]
#define FABRICS constant Fabric* fabrics [[buffer(1)]]
#define NOW device const Fine* now [[buffer(2)]]
#define BEGUN device const State* begun [[buffer(3)]]
#define GRAINS device const Grain* grains [[buffer(7)]]
#define TALLY device uint* tally [[buffer(11)]]
#define COUNTS device atomic_uint* tally [[buffer(11)]]
#define SENT device uint* sizes [[buffer(3)]]
#define CTL device atomic_uint* ctl [[buffer(4)]]
#define ID uint id [[thread_position_in_grid]]

// MARK: a tick begins and ends

kernel void bodyClothStart(SHEETS,device Fine* now [[buffer(2)]],device State* begun [[buffer(3)]],device const State* from [[buffer(4)]],device int* had [[buffer(8)]],device uint2* marks [[buffer(10)]],TALLY,ID) {
  if(id<TALLIES) tally[id]=id==GROUP_NOW ? 1 : 0;
  if(id>=w.count.x) return;
  State s=from[id];
  begun[id]=s;
  Fine f;
  f.d=packed_float3(float3(0));
  f.v=s.v;
  now[id]=f;
  uint ever=s.high>>28;    // how heavy it is under its load, from the last tick
  if(int(round(120*w.pull.w))%int(WHILE)==0) ever=(ever&7)-((ever&8)==0 && ever>0 ? 1 : 0);
  marks[id]=uint2(ever<<28,0);
  for(uint k=0;k<5;k++) had[5*id+k]=0;
}
// What a thread was like for a while it takes for its length by and by, in about 0.05 s: so it loses what it swings with, and is as stretchy as it is made when nothing moves.
constant float FOLLOWS=0.15351827f;    // of a tick: 1-exp(-1/(120*0.05))
static float2 pressedOf(constant Fabric& f,float lu,float lv) { return float2(lu<1 ? f.press : 1.0f,lv<1 ? f.press : 1.0f); }
// Gusts go along with the wind: a place that does so always has the same one. Numbers from -1 to 1 at the corners of cubes, and smooth between them.
static float3 gustAt(float3 p) {
  float3 c=floor(p),f=p-c,sum=0;
  f=f*f*(3-2*f);
  uint3 i=uint3(int3(c));
  for(uint k=0;k<8;k++) {
    uint x=k&1,y=k>>1&1,z=k>>2,h=shuffle(i.x+x+shuffle(i.y+y+shuffle(i.z+z+77)));
    sum+=(float3(float(h&1023),float(h>>10&1023),float(h>>20&1023))/511.5f-1)*((x!=0 ? f.x : 1-f.x)*(y!=0 ? f.y : 1-f.y)*(z!=0 ? f.z : 1-f.z));
  }
  return sum;
}
kernel void bodyClothLike(SHEETS,FABRICS,BEGUN,device const Thread* threads [[buffer(4)]],device Side* laid [[buffer(5)]],device const half4* likes [[buffer(6)]],device half4* to [[buffer(8)]],ID) {
  if(id>=w.count.y) return;
  Thread r=threads[id];
  constant Fabric& f=fabrics[r.cloth];
  State a=begun[r.who[0]];
  float3 e1=seen(a,begun[r.who[1]]),e2=seen(a,begun[r.who[2]]);
  float4 k=cutOf(r.cut[0],r.cut[1],f.unit),like=float4(likes[id]);
  float3 Fu=e1*k.x+e2*k.y,Fv=e1*k.z+e2*k.w;
  float lu=length(Fu),lv=length(Fv);
  float2 p=pressedOf(f,lu,lv);
  like.xyz+=(float3((lu-1)*p.x,(lv-1)*p.y,dot(Fu,Fv)/(max(lu,1.0f)*max(lv,1.0f)))-like.xyz)*FOLLOWS;
  Side s;
  s.e1=packed_float3(e1);
  s.e2=packed_float3(e2);
  s.like=half4(like);
  float3 wind=f.wind.xyz;
  if(f.wind.w>0) {
    float3 x=(placeOf(a)+(e1+e2)/3-wind*w.pull.w)*f.billow;
    wind+=f.wind.w*length(wind)*(gustAt(x)+0.5f*gustAt(2*x+17));
  }
  s.air=half4(float4(wind,0));
  laid[id]=s;
  to[id]=s.like;
}
// What a point lies on, for whoever draws the cloth: the way out of that in two numbers of 12 bits, and in the last 8 bits how near it is, from 1 where it is held off to 0 a millimetre before.
static uint liesOn(device const Touch* touches,device const Lent* lent,uint i,float3 d) {
  float3 way=0;
  float most=0;
  for(uint k=0;k<4;k++) {
    Touch t=touches[4*i+k];
    if(t.what==NONE) break;
    device const Lent& b=lent[t.what&0xffff];
    float3 n=float3(t.way);
    float gap=t.gap+dot(n,d-b.went.xyz-swung(b.turned.xyz,float3(t.arm))),near_=1-smoothstep(0.15f*NEAR,0.5f*NEAR,gap);
    way+=n*near_;
    most=max(most,near_);
  }
  if(most<=0 || length(way)<0.01f) return 0;
  way/=abs(way.x)+abs(way.y)+abs(way.z);
  float2 p=way.z>=0 ? way.xy : float2((1-abs(way.y))*(way.x>=0 ? 1.0f : -1.0f),(1-abs(way.x))*(way.y>=0 ? 1.0f : -1.0f));
  return uint(round((0.5f*p.x+0.5f)*4095))|uint(round((0.5f*p.y+0.5f)*4095))<<12|uint(round(most*255))<<24;
}
kernel void bodyClothEnd(SHEETS,NOW,BEGUN,CTL,device State* to [[buffer(5)]],device uint* on [[buffer(6)]],device const Grain* grains [[buffer(7)]],device const uint2* marks [[buffer(10)]],
                         device const Touch* touches [[buffer(13)]],device const Lent* lent [[buffer(14)]],ID) {
  if(id>=w.count.x || isHalted(ctl)) return;
  Fine f=now[id];
  float3 d=float3(f.d),v=float3(f.v);
  State s=begun[id];
  State end=gone(s,d,v);
  end.high|=everOf(marks[id].x)<<28;
  to[id]=end;
  on[id]=grains[id].mass>0 && (marks[id].x&1)!=0 ? liesOn(touches,lent,id,d) : 0;
  // What is lost in steps that are too long for it may not be in shorter ones.
  if(isLost(float4(d,v.x)) || isLost(float4(v,0)) || any(abs(placeOf(s)+d)>=8000.0f)) atomic_fetch_or_explicit(ctl+HALT,w.things.w+1<LEVELS_OF ? TANGLED : LOST,RELAXED);
}

// MARK: a fine step

// How hard what is l apart is pushed, as a way: a spring that is as stiff as its square near the layer, and stiffer the nearer it is.
static float pressed(float l,float layer) { float r=layer/max(l,layer/HARD); return layer*(r-1)+max(0.0f,layer/HARD-l)*(HARD*HARD); }
static void addUp(device atomic_int* sums,uint at,float3 a) {
  int3 q=int3(round(clamp(a,-2.6e8f,2.6e8f)));
  for(uint k=0;k<3;k++) atomic_fetch_add_explicit(sums+at+k,q[k],RELAXED);
}
// From 0 to 1, by the bits of something that is never twice the same.
static float3 chance(float3 of) {
  uint3 b=as_type<uint3>(of);
  uint x=shuffle(b.x^shuffle(b.y^shuffle(b.z+1))),y=shuffle(x+0x9e3779b9u),z=shuffle(y+0x9e3779b9u);
  return float3(uint3(x,y,z)>>8)*(1.0f/16777216);
}
// What a thing is pushed with. One point alone weighs less in a fine step than what is counted in: so it is rounded up as often as it should be on average.
static void shove(device atomic_int* pushes,uint slot,device const Lent& t,float3 arm,float3 J,float each,float3 of) {
  float3 by=chance(of),turns=cross(arm,J);
  int3 q=int3(floor(clamp(J*(t.at.w*each),-2.6e8f,2.6e8f)+by)),r=int3(floor(clamp(turns*(t.light.w*each),-2.6e8f,2.6e8f)+by.yzx));
  for(uint k=0;k<3;k++) {
    if(q[k]!=0) atomic_fetch_add_explicit(pushes+8*slot+k,q[k],RELAXED);
    if(r[k]!=0) atomic_fetch_add_explicit(pushes+8*slot+4+k,r[k],RELAXED);
  }
}
// What a contact does to a point: speed that it takes before it steps, or where something loose holds it a push on that.
static void hand(constant Sheets& w,device const Grain* grains,device atomic_int* had,device const Touch* touches,device const Lent* lent,device atomic_int* pushes,uint i,float3 J,float3 of) {
  float mass=grains[i].mass;
  if(mass>0) { addUp(had,5*i,J*(w.unit.z/mass)); return; }
  if((grains[i].many>>12)==0) return;
  Touch t=touches[4*i];
  uint slot=t.what&0xffff;
  float3 arm=float3(t.arm);
  if(lent[slot].at.w>0) shove(pushes,slot,lent[slot],arm+swung(lent[slot].turned.xyz,arm),J,w.unit.w,of);
}
// Where the cloth meets itself: what four points take before they step.
static void meet(constant Sheets& w,constant Fabric* fabrics,device const Fine* now,device const Grain* grains,device atomic_int* had,device const Touch* touches,device const Lent* lent,device atomic_int* pushes,device const Meet& m) {
  uint4 who=m.who;
  bool areEdges=(who.x&EDGE)!=0;
  who.x&=~EDGE;
  Fine p0=now[who.x],p1=now[who.y],p2=now[who.z],p3=now[who.w];
  float3 g=float3(p0.d),b=float3(m.b)+(float3(p1.d)-g),c=float3(m.c)+(float3(p2.d)-g),d=float3(m.d)+(float3(p3.d)-g);
  float4 by;
  float3 way=apart(areEdges,b,c,d,by);
  float l=length(way),layer=m.layer;
  if(l>=layer || l<1e-9f) return;
  way/=l;
  float3 u=by.x*float3(p0.v)+by.y*float3(p1.v)+by.z*float3(p2.v)+by.w*float3(p3.v);
  float comes=dot(way,u),share=1;
  // Edges side by side: their ends see to it.
  if(areEdges) { float3 W=d-c,N=cross(b,W); float e=dot(N,N)/(0.001f*dot(b,b)*dot(W,W)); if(e<1) share=e*(2-e); }
  float P=share*(m.push*pressed(l,layer)-m.slows*comes);
  if(P<=0) return;
  Grain g0=grains[who.x],g3=grains[who.w];
  float grip=sqrt(fabrics[g0.of>>20].grip*fabrics[g3.of>>20].grip);
  float3 slip=u-way*comes;
  float fast=length(slip);
  float3 J=P*way-slip*(min(share*m.slows*fast,grip*P)/max(fast,1e-12f));
  for(uint k=0;k<4;k++) hand(w,grains,had,touches,lent,pushes,who[k],by[k]*J,u);
}
// Where a solid body holds an edge or a triangle, worked out anew from where both are now: as this goes by how far they are apart alone, it gives back no more than it took. The shares of the points in the
// place, the way out, the arm of the body; how fast it goes seen from there; how far they are apart, how fast that grows, and how much faster 1 N·s makes it, here and at most. The way out is shorter than 1
// over an edge of the body, and how far it is there is measured by it.
//
// `soon` also tells of what does not hold yet, but would if the cloth tilted a little or slid on: when it takes over from another one it has to be as stiff as that at once, or the cloth would sink in, and be
// thrown out by what comes too late.
static uint3 heldBy(device const Held& m) { uint first=m.who.x&~(EDGE|ROUND); return uint3(first,m.who.y,(m.who.x&EDGE)!=0 ? first : m.who.z); }
struct Hold { float3 by,n,arm,rel; float l,comes,light,all; };
static Hold holdOf(bool soon,device const Fine* now,device const Grain* grains,device const Lent* lent,device atomic_int* pushes,device const Held& m) {
  uint4 who=m.who;
  bool isEdge=(who.x&EDGE)!=0,isRound=(who.x&ROUND)!=0;
  who.x&=~(EDGE|ROUND);
  float2 ends=float2(as_type<half2>(who.z));
  if(isEdge) who.z=who.x;
  uint slot=who.w&0xffff;
  device const Lent& t=lent[slot];
  Fine f0=now[who.x],f1=now[who.y],f2=now[who.z];
  float3 mass=float3(grains[who.x].mass,grains[who.y].mass,grains[who.z].mass),weighs=select(float3(0),1/max(mass,float3(1e-30f)),mass>float3(0));
  float3 turns=t.turned.xyz,arm=float3(m.arm),shift=swung(turns,arm),d=float3(f0.d),a=float3(m.at)+(d-(t.went.xyz+shift)),u=float3(m.e1)+(float3(f1.d)-d),v=float3(m.e2);
  arm+=shift;
  Hold h;
  h.by=float3(1,0,0); h.n=0; h.l=FAR;
  if(isEdge) {
    v+=swung(turns,v);
    if(isRound) {
      float2 s=nearestOf(a+v,u,2*v);
      float3 way=a+s.x*u-(2*s.y-1)*v;
      float far=length(way);
      h.by=float3(1-s.x,s.x,0);
      h.n=way/max(far,1e-9f);
      h.l=far-m.till;
      arm+=(2*s.y-1)*v;
    } else {
      // It is nearest where both faces are as far, if it goes down to that place along the one and up again along the other. Beyond its ends, or where it lies flat on one of them, its points see to it.
      // The body's edge ends where another face of the body is as far: the sooner the deeper that is, and the later the farther out. So of the edges that meet in a corner one holds, and where the next takes
      // over it is as far. With ends that stay where the corner is, one went on pushing out what had long passed below it, and it came and went for ever.
      float3 r=float3(m.e3),t_;
      r+=swung(turns,r);
      t_=cross(v,r);
      float a1=dot(v,a),a2=dot(r,a),b1=dot(v,u),b2=dot(r,u);
      if(b1*b2<0) {
        float s=(a2-a1)/(b1-b2),at=dot(t_,a+s*u),w1=b2/(b2-b1),more=soon ? 0.1f : 0.0f,past=more*(m.till-m.from);
        float2 on=past+(a1+s*b1)*length(t_)*ends;
        if(s>=-more && s<=1+more && at>=m.from-on.x && at<=m.till+on.y) {
          s=saturate(s);
          h.by=float3(1-s,s,0);
          h.n=w1*v+(1-w1)*r;
          h.l=a1+s*b1;
          arm+=t_*(at/max(dot(t_,t_),1e-20f));
        }
      } else if(soon && min(b1*b1,b2*b2)<0.01f*dot(u,u)) {
        // It lies on one of the faces, or nearly so.
        float first=max(a1,a2),second=max(a1+b1,a2+b2),s=first<second ? 0.0f : 1.0f,at=dot(t_,a+s*u),past=0.1f*(m.till-m.from);
        if(at>=m.from-past && at<=m.till+past) {
          h.by=float3(1-s,s,0);
          h.n=b1*b1<b2*b2 ? v : r;
          h.l=min(first,second);
        }
      }
    }
    h.all=(weighs.x+weighs.y)/2;
  } else {
    v+=float3(f2.d)-d;
    if(isRound) {
      float3 s=nearestOn(-a,u,v),way=a+s.y*u+s.z*v;
      float far=length(way);
      h.by=s;
      h.n=way/max(far,1e-9f);
      h.l=far-m.till;
    } else {
      float3 N=cross(u,v);
      float square=max(dot(N,N),1e-30f),y=dot(cross(v,a),N)/square,z=dot(cross(a,u),N)/square;
      if(min(min(y,z),1-y-z)>=0) { h.by=float3(1-y-z,y,z); h.n=N/sqrt(square); h.l=dot(h.n,a); }
      else if(dot(N,a)>0) {
        // Beside it, from the nearest place of the triangle on: so it fades as the corner slides out from under it. Over the fold of two triangles both hold the corner; one that let go at once at its side
        // gave the cloth a kick each time. But what is behind the corner already would only be pushed farther in.
        float3 s=nearestOn(-a,u,v),way=a+s.y*u+s.z*v;
        float far=length(way);
        h.by=s;
        h.n=way/max(far,1e-9f);
        h.l=far;
      }
    }
    h.all=(weighs.x+weighs.y+weighs.z)/3;
  }
  h.light=dot(h.by*h.by,weighs);
  h.arm=arm;
  h.rel=h.by.x*float3(f0.v)+h.by.y*float3(f1.v)+h.by.z*float3(f2.v)-t.v.xyz-cross(t.spin.xyz,arm);
  h.comes=dot(h.n,h.rel);
  // So many push it at once: together they do no more to it than one that had all their weight.
  if(t.at.w>0 && h.l<FAR) {
    float own=float(atomic_load_explicit(pushes+8*slot+3,RELAXED)+atomic_load_explicit(pushes+8*slot+7,RELAXED))*lightOf(t,arm,h.n);
    h.light+=own;
    h.all+=own;
  }
  return h;
}
// How much of a push is left where joints hold corners of the edge or the triangle (docs/Physics.md ▸ What hangs on joints). What holds a corner lies right there, and so does the next link of a cord: no push would ever part them,
// and one that tried to would only shake the cord. So the nearer the place is to such corners the less it is pushed, and what is round, as links are, lets go of it: no edge of that would show between its points.
static float leftOf(device const Grain* grains,device const Touch* touches,device const Lent* lent,uint3 who,float3 by) {
  float left=1;
  for(uint k=0;k<3;k++) {
    Grain g=grains[who[k]];
    if(g.mass<=0 && (g.many>>12)!=0 && by[k]>0 && lent[touches[4*who[k]].what&0xffff].twist.w!=0) left-=by[k];
  }
  return max(left,0.0f);
}
// It is pushed out like where the cloth meets itself. But what is far in, for it was so at the start, leaves slowly: the push grows only as long as it does not yet go as fast as it may.
static void press(constant Sheets& w,constant Fabric* fabrics,device const Fine* now,device const Grain* grains,device atomic_int* had,device const Touch* touches,device const Lent* lent,device atomic_int* pushes,device Held& m) {
  if(m.slows<=0) return;
  Hold a=holdOf(false,now,grains,lent,pushes,m);
  uint3 who=heldBy(m);
  float layer=BETWEEN*fabrics[grains[who.x].of>>20].thick,P=0;
  if(a.l<layer && a.light>0) P=min(m.push*pressed(a.l,layer)-m.slows*a.comes,(KEEPS*m.was+TURNS*(OUT-a.comes))/a.light);
  float left=leftOf(grains,touches,lent,who,a.by);
  if(left<1) P*=(m.who.x&ROUND)!=0 ? 0.0f : left;
  if(P<=0) { m.was=0; return; }
  m.was=P*a.light;
  float3 slip=a.rel-a.n*(a.comes/max(dot(a.n,a.n),1e-6f));
  float fast=length(slip);
  float3 J=P*a.n-slip*(min(m.slows*fast,as_type<half2>(m.who.w).y*P)/max(fast,1e-12f));
  for(uint k=0;k<3;k++) if(a.by[k]!=0) hand(w,grains,had,touches,lent,pushes,who[k],a.by[k]*J,a.rel);
  uint slot=m.who.w&0xffff;
  if(lent[slot].at.w>0) shove(pushes,slot,lent[slot],a.arm,-J,w.unit.w,a.rel);
}
// What the threads of a triangle and the air on it do to its corners; behind the triangles, where bodies hold it between its points and where the cloth meets itself.
kernel void bodyClothThreads(SHEETS,FABRICS,NOW,device const Thread* threads [[buffer(4)]],device const Side* laid [[buffer(5)]],device packed_float3* mail [[buffer(6)]],GRAINS,device atomic_int* had [[buffer(8)]],
                             device const uint* tally [[buffer(11)]],device Meet* meets [[buffer(12)]],device const Touch* touches [[buffer(13)]],device const Lent* lent [[buffer(14)]],device atomic_int* pushes [[buffer(15)]],ID) {
  if(id>=w.count.y) {
    uint k=id-w.count.y,held=tally[SHARPS_NOW];
    if(k<held) press(w,fabrics,now,grains,had,touches,lent,pushes,((device Held*)meets)[k]);
    else if(k>=takenBy(held) && k<tally[MEETS_NOW]) meet(w,fabrics,now,grains,had,touches,lent,pushes,meets[k]);
    return;
  }
  Thread r=threads[id];
  Side s=laid[id];
  constant Fabric& f=fabrics[r.cloth];
  Fine a=now[r.who[0]],b=now[r.who[1]],c=now[r.who[2]];
  float3 e1=float3(s.e1)+(float3(b.d)-float3(a.d)),e2=float3(s.e2)+(float3(c.d)-float3(a.d)),v1=float3(b.v)-float3(a.v),v2=float3(c.v)-float3(a.v);
  float4 k=cutOf(r.cut[0],r.cut[1],f.unit),like=float4(s.like);
  float3 Fu=e1*k.x+e2*k.y,Fv=e1*k.z+e2*k.w,Gu=v1*k.x+v2*k.y,Gv=v1*k.z+v2*k.w;
  float lu=length(Fu),lv=length(Fv);
  float3 u=Fu/max(lu,1e-6f),t=Fv/max(lv,1e-6f);
  // How askew it is, both ways not longer than they were: so it never gets stiffer than at rest, however far it is stretched.
  float au=1/max(lu,1.0f),av=1/max(lv,1.0f);
  float3 Su=Fu*au,Sv=Fv*av;
  float askew=dot(Su,Sv);
  float3 Du=au*(Sv-(lu>1 ? askew : 0.0f)*Su),Dv=av*(Su-(lv>1 ? askew : 0.0f)*Sv);
  // Pushed together they give way, without a jump, which would feed them energy; far stretched they yield, so that they are never stiffer across than the fine steps allow for.
  float2 p=pressedOf(f,lu,lv);
  float cu=(lu-1)*p.x,cv=(lv-1)*p.y;
  float su=f.stretch*(min(cu+f.gives*(cu-like.x),f.yields*lu)+p.x*f.ease*dot(u,Gu)),sv=f.stretch*(min(cv+f.gives*(cv-like.y),f.yields*lv)+p.y*f.ease*dot(t,Gv));
  // Pulled wholly askew both threads hold the same way, and together they would be too stiff.
  float both=min(1.0f,1.1f/(1+(1-f.yields)/(1+f.yields)*abs(askew)));
  su*=both;
  sv*=both;
  float sheared=f.shear*(askew+f.gives*(askew-like.z)+f.ease*(dot(Gu,Du)+dot(Gv,Dv)));
  float3 Pu=r.area*(su*u+sheared*Du),Pv=r.area*(sv*t+sheared*Dv),f1=k.x*Pu+k.z*Pv,f2=k.y*Pu+k.w*Pv;
  float3 N=cross(e1,e2);
  float two=length(N);
  float3 n=N/max(two,1e-20f);
  float vn=dot(n,float3(a.v)+(v1+v2)/3-float4(s.air).xyz);
  float3 air=n*(min(f.air*0.5f*two*(abs(vn)+STILL),0.5f*f.weight*r.area/w.step.x)*vn/-3);
  mail[r.mail[0]]=packed_float3(f1+f2+air);
  mail[r.mail[1]]=packed_float3(air-f1);
  mail[r.mail[2]]=packed_float3(air-f2);
}
// What bends it back, kept until the next look; and what that slows it down, given at once: so it slows any swing, however fast it is.
kernel void bodyClothBend(SHEETS,FABRICS,NOW,GRAINS,device float4* bent [[buffer(9)]],device const Bend* bends [[buffer(12)]],ID) {
  if(id>=w.count.x) return;
  float3 d=float3(now[id].d),v=float3(now[id].v),B=bent[3*id].xyz,D=0;
  for(uint row=id;row!=NONE;) {
    Bend b=bends[row];
    for(uint k=0;k<6;k++) { Fine s=now[b.who[k]]; B+=b.by[k]*(float3(s.d)-d); D+=b.by[k]*(float3(s.v)-v); }
    row=b.next;
  }
  bent[3*id+1]=float4(B,0);
  bent[3*id+2]=float4(D*fabrics[grains[id].of>>20].calm,0);
}
static void stepOf(constant Sheets& w,device const Fine* now,device Fine* next,device const packed_float3* mail,device const Grain* grains,device int* had,device const float4* bent,device const uint2* marks,device const uint* tally,
                   device const Touch* touches,device const Lent* lent,device atomic_int* pushes,uint i,bool looked) {
  Grain me=grains[i];
  Fine f=now[i];
  float3 d=float3(f.d),v=float3(f.v),F=-bent[3*i+1].xyz;
  uint2 mark=marks[i];
  uint first=firstOf(me.first),till=first+(me.many&MANY);
  for(uint k=first;k<till;k++) F+=float3(mail[k]);
  // As speed that it takes: what the cloth itself does to it where it meets itself, and what slows down how it bends.
  float3 more=0;
  if(mark.y==tally[GROUP_NOW]) {
    more=float3(float(had[5*i]),float(had[5*i+1]),float(had[5*i+2]))*w.unit.x;
    for(uint k=0;k<5;k++) had[5*i+k]=0;
  }
  float h=w.step.x,one=me.mass>0 ? 1/me.mass : 0.0f;
  if(looked && me.mass!=0) more-=bent[3*i+2].xyz/abs(me.mass);
  if(me.mass<=0) {
    // It is held. What holds it goes its own way or, when it is loose, takes on what pulls here, and leads the point after its own step (`bodyClothPin`).
    if((me.many>>12)==0) { next[i]=f; return; }
    Touch t=touches[4*i];
    uint slot=t.what&0xffff;
    device const Lent& b=lent[slot];
    float3 arm=float3(t.arm);
    if(b.at.w>0) shove(pushes,slot,b,arm+swung(b.turned.xyz,arm),h*F-more*me.mass,w.unit.w,v);
    float3 by=b.turned.xyz+h*b.spin.xyz,went=swung(by,arm);
    f.d=packed_float3(b.went.xyz+h*b.v.xyz+went);
    f.v=packed_float3(b.v.xyz+cross(b.spin.xyz,arm+went));
    next[i]=f;
    return;
  }
  v+=h*(F*one+w.pull.xyz*halved(me.first>>28))+more;
  // Each stops it as soon as it would go through. With several of them what one does can undo what another did: so they are gone over twice.
  if((mark.x&1)!=0) for(uint k=0;k<8;k++) {
    Touch t=touches[4*i+(k&3)];
    if(t.what==NONE) { if((k&3)<2) break; k|=3; continue; }
    uint slot=t.what&0xffff;
    device const Lent& b=lent[slot];
    float3 n=float3(t.way),arm=float3(t.arm),rel=v-b.v.xyz-cross(b.spin.xyz,arm),went=b.went.xyz+swung(b.turned.xyz,arm);
    float gap=t.gap+dot(n,d-went),comes=dot(n,rel),goal=gap>0 ? -gap/h : min(-FIRM*gap/h,OUT);
    if(comes>=goal) continue;
    float light=one;
    // So many points push it at once: together they do no more to it than one that had all their weight.
    if(b.at.w>0) light+=float(atomic_load_explicit(pushes+8*slot+3,RELAXED)+atomic_load_explicit(pushes+8*slot+7,RELAXED))*lightOf(b,arm,n);
    float P=(goal-comes)/light;
    float3 slip=rel-n*comes;
    float fast=length(slip);
    float3 J=P*n-slip*(min(fast/light,as_type<half2>(t.what).y*P)/max(fast,1e-12f));
    v+=J*one;
    if(b.at.w>0) shove(pushes,slot,b,arm,-J,w.unit.w,v);
  }
  f.d=packed_float3(d+h*v);
  f.v=packed_float3(v);
  next[i]=f;
}
#define STEPS SHEETS,NOW,device Fine* next [[buffer(3)]],device const packed_float3* mail [[buffer(6)]],GRAINS,device int* had [[buffer(8)]],device const float4* bent [[buffer(9)]],device const uint2* marks [[buffer(10)]],\
  device const uint* tally [[buffer(11)]],device const Touch* touches [[buffer(13)]],device const Lent* lent [[buffer(14)]],device atomic_int* pushes [[buffer(15)]],ID
kernel void bodyClothStep(STEPS) { if(id<w.count.x) stepOf(w,now,next,mail,grains,had,bent,marks,tally,touches,lent,pushes,id,false); }
// The same as soon as it was looked at how it bends.
kernel void bodyClothStepBent(STEPS) { if(id<w.count.x) stepOf(w,now,next,mail,grains,had,bent,marks,tally,touches,lent,pushes,id,true); }

// MARK: a small step begins

// The sides of each triangle as they are now.
kernel void bodyClothLay(SHEETS,BEGUN,device const Thread* threads [[buffer(4)]],device Side* laid [[buffer(5)]],ID) {
  if(id>=w.count.y) return;
  device const Thread& r=threads[id];
  State a=begun[r.who[0]];
  laid[id].e1=packed_float3(seen(a,begun[r.who[1]]));
  laid[id].e2=packed_float3(seen(a,begun[r.who[2]]));
}
// How it is bent as the small step begins.
kernel void bodyClothBent(SHEETS,BEGUN,device float4* bent [[buffer(9)]],device const Bend* bends [[buffer(12)]],ID) {
  if(id>=w.count.x) return;
  State me=begun[id];
  float3 B=0;
  for(uint row=id;row!=NONE;) {
    Bend b=bends[row];
    for(uint k=0;k<6;k++) B+=b.by[k]*seen(me,begun[b.who[k]]);
    row=b.next;
  }
  bent[3*id]=float4(B,0);
  bent[3*id+1]=float4(B,0);
  bent[3*id+2]=float4(0);
}
// Which way each crease of what was not made flat looks: between those of its two triangles. Along it nothing is turned that nothing else turns back, so what is left alone does not begin to spin.
kernel void bodyClothCrease(SHEETS,NOW,BEGUN,device const Crease* creases [[buffer(4)]],device const uint* creased [[buffer(5)]],device float4* between [[buffer(6)]],ID) {
  if(id>=(creased[w.count.x]-creased[0])/4) return;
  uint4 who=creases[id].who;
  State me=begun[who.x];
  float3 g=float3(now[who.x].d),e=seen(me,begun[who.y])+(float3(now[who.y].d)-g),a=seen(me,begun[who.z])+(float3(now[who.z].d)-g),b=seen(me,begun[who.w])+(float3(now[who.w].d)-g);
  float3 n=cross(e,a),m=cross(b,e),way=n/max(length(n),1e-20f)+m/max(length(m),1e-20f);
  float size=length(way);
  between[id]=size>0.01f ? float4(way/size,0) : float4(0);
}
kernel void bodyClothCreased(SHEETS,device const Crease* creases [[buffer(4)]],device const uint* creased [[buffer(5)]],device const float4* between [[buffer(6)]],device float4* bent [[buffer(9)]],ID) {
  if(id>=w.count.x) return;
  float3 B=bent[3*id+1].xyz;
  uint till=creased[id+1];
  for(uint k=creased[id];k<till;k++) { uint c=creased[k]; B-=creases[c>>2].by[c&3]*between[c>>2].xyz; }
  bent[3*id+1]=float4(B,0);
}

// MARK: what may meet in this small step

// Where each patch is, how fast its points are, and which way it looks.
kernel void bodyClothBoxes(SHEETS,FABRICS,BEGUN,device const Patch* patches [[buffer(4)]],device const Side* laid [[buffer(5)]],device const uint* corners [[buffer(6)]],GRAINS,device Box* boxes [[buffer(9)]],device const uint2* marks [[buffer(10)]],ID) {
  if(id>=w.count.z) return;
  Patch p=patches[id];
  float3 low=float3(FAR),high=-low,slow=low,fast=-low,axis=0;
  float off=0,least=1;
  for(uint k=0;k<18;k++) {
    uint c=corners[18*id+k];
    if(c==NONE) break;
    State s=begun[c];
    float3 x=placeOf(s),v=float3(s.v);
    low=min(low,x); high=max(high,x);
    slow=min(slow,v); fast=max(fast,v);
    off=max(off,offOf(marks[c].x));
  }
  uint many=p.counts&0xff,cloth=grains[corners[18*id]].of>>20;   // it may have no point of its own
  for(uint k=0;k<many;k++) { Side s=laid[p.tri+k]; float3 N=cross(float3(s.e1),float3(s.e2)); axis+=N/max(length(N),1e-20f); }
  axis/=max(length(axis),1e-9f);
  for(uint k=0;k<many;k++) { Side s=laid[p.tri+k]; float3 N=cross(float3(s.e1),float3(s.e2)); least=min(least,dot(axis,N)/max(length(N),1e-20f)); }
  Box b;
  b.low=float4(low,off);
  b.high=float4(high,fabrics[cloth].layer+fabrics[cloth].also);
  b.slow=float4(slow,float(cloth));
  b.fast=float4(fast,0);
  b.axis=float4(axis,(p.counts>>24)!=0 && least>0.5f ? atan2(sqrt(max(0.0f,1-least*least)),least) : 9.0f);
  boxes[id]=b;
}
// Which patches may touch: in this small step, or, when a tick ends, as they are now.
static void pairUp(constant Sheets& w,constant Fabric* fabrics,device const Patch* patches,device const Box* boxes,device atomic_uint* tally,device uint2* sides,uint id,bool isNow) {
  uint count=w.count.z,p=id%count,from=id/count*32,end=min(from+32,count);
  if(end<=p) return;
  Box a=boxes[p];
  uint own=uint(a.slow.w);
  float ahead=isNow ? 0.0f : AHEAD*w.step.y;
  for(uint q=max(from,p);q<end;q++) {
    float4 l=boxes[q].low,h=boxes[q].high,s=boxes[q].slow;
    float far=isNow ? 0.0f : 0.55f*(a.high.w+h.w)+LEAST+SLACK*(a.low.w+l.w);
    float3 low=a.low.xyz-far,high=a.high.xyz+far;
    if(any(l.xyz-high>ahead*max(float3(0),a.fast.xyz-s.xyz)) || any(low-h.xyz>ahead*max(float3(0),boxes[q].fast.xyz-a.slow.xyz))) continue;
    uint other=uint(s.w);
    // What got into something filled finds out of it again (Rubs.metal): a tick is not given again for it.
    if(isNow && (fabrics[own].groups.z|fabrics[other].groups.z)!=0) continue;
    if(p==q) { if(2*a.axis.w<=FLAT) continue; }
    else if(own!=other) {
      uint4 g=fabrics[own].groups,k=fabrics[other].groups;
      if((g.x&k.y)==0 || (k.x&g.y)==0) continue;
    } else {
      float4 axis=boxes[q].axis;
      float left=FLAT-a.axis.w-axis.w;
      if(left>0 && dot(axis.xyz,a.axis.xyz)>=cos(left)) {
        bool isBeside=false;
        for(uint k=0;k<12 && !isBeside;k++) { uint o=patches[p].near[k]; if(o==NONE) break; isBeside=o==q; }
        if(isBeside) continue;
      }
    }
    uint k=atomic_fetch_add_explicit(tally+SIDES_NEW,1,RELAXED);
    if(k<w.room.x) sides[k]=uint2(p,q);
  }
}
#define UP SHEETS,FABRICS,device const Patch* patches [[buffer(4)]],device uint2* sides [[buffer(6)]],device const Box* boxes [[buffer(9)]],COUNTS,ID
kernel void bodyClothPairs(UP) { pairUp(w,fabrics,patches,boxes,tally,sides,id,false); }
kernel void bodyClothClose(UP) { pairUp(w,fabrics,patches,boxes,tally,sides,id,true); }

// How many there are is known now: the next kernels are sent for so many. Where there is no room for all of them the tick is given again.
static uint counted(constant Sheets& w,device atomic_uint* ctl,device uint* tally,uint from,uint to,uint room,uint most,uint halt) {
  uint many=tally[from];
  tally[from]=0;
  if(isHalted(ctl)) { tally[to]=0; return 0; }
  atomic_fetch_max_explicit(ctl+most,many,RELAXED);
  if(many>room) { atomic_fetch_or_explicit(ctl+HALT,halt,RELAXED); many=0; }
  tally[to]=many;
  return many;
}
static void send(device uint* sizes,uint which,uint groups) { sizes[4*which]=groups; sizes[4*which+1]=1; sizes[4*which+2]=1; sizes[4*which+3]=0; }
kernel void bodyClothRoomOfSides(SHEETS,SENT,CTL,TALLY,ID) {
  if(id==0) send(sizes,OF_SIDES,counted(w,ctl,tally,SIDES_NEW,SIDES_NOW,w.room.x,SIDES,MORE_SIDES));
}
kernel void bodyClothRoomOfPairs(SHEETS,SENT,CTL,TALLY,ID) {
  if(id>0) return;
  // Those with bodies have their place before those of the cloth with itself.
  uint held=tally[SHARPS_NEW],taken=takenBy(held);
  tally[SHARPS_NEW]=taken;
  if(counted(w,ctl,tally,SHARPS_NEW,SHARPS_NOW,w.room.z,MEETS,MORE_MEETS)<taken) held=0;
  tally[SHARPS_NOW]=held;
  send(sizes,OF_PAIRED,(counted(w,ctl,tally,PAIRS_NEW,PAIRS_NOW,w.room.y,NEARS,MORE_NEARS)+held+127)/128);
}
kernel void bodyClothRoomOfMeets(SHEETS,SENT,CTL,TALLY,ID) {
  if(id>0) return;
  tally[MEETS_NEW]+=takenBy(tally[SHARPS_NOW]);
  uint many=counted(w,ctl,tally,MEETS_NEW,MEETS_NOW,w.room.z,MEETS,MORE_MEETS);
  tally[GROUP_NOW]+=1;
  send(sizes,OF_MEETS,(many+127)/128);
  send(sizes,OF_THREADS,isHalted(ctl) ? 0 : (w.count.y+many+255)/256);
}
// The points and triangles, and the edges, of two patches that may come near each other in this small step. A group of 32 threads for each two of them: first each works out where some triangles and
// edges are, then each looks at them for one point of either and one edge.
kernel void bodyClothNear(SHEETS,BEGUN,device const Patch* patches [[buffer(4)]],device const uint2* edges [[buffer(5)]],device const uint2* sides [[buffer(6)]],device const Box* boxes [[buffer(9)]],device const uint2* marks [[buffer(10)]],COUNTS,
                          device uint2* pairs [[buffer(12)]],device const uint4* tris [[buffer(13)]],threadgroup float4* there [[threadgroup(0)]],uint group [[threadgroup_position_in_grid]],uint e [[thread_index_in_threadgroup]]) {
  uint2 both=sides[group];
  Patch p=patches[both.x],q=patches[both.y];
  bool isOne=both.x==both.y;
  State O=begun[tris[p.tri].x];
  float ahead=AHEAD*w.step.y,need=0.55f*(boxes[both.x].high.w+boxes[both.y].high.w)+LEAST,far=need+SLACK*(boxes[both.x].low.w+boxes[both.y].low.w);
  uint2 nt=uint2(p.counts&0xff,q.counts&0xff),np=uint2(p.counts>>8&0xff,q.counts>>8&0xff),ne=uint2(p.counts>>16&0xff,q.counts>>16&0xff);
  // Middle and size, speed and how much that differs among its corners.
  uint half_=e&15;
  bool isOther=e<16;
  if(half_<(isOther ? nt.y : nt.x)) {
    uint4 c=tris[(isOther ? q.tri : p.tri)+half_];
    State A=begun[c.x],B=begun[c.y],C=begun[c.z];
    float3 a=seen(O,A),b=seen(O,B),d=seen(O,C),m=(a+b+d)/3,v=(float3(A.v)+float3(B.v)+float3(C.v))/3;
    there[2*e]=float4(m,max(distance(a,m),max(distance(b,m),distance(d,m))));
    there[2*e+1]=float4(v,max(distance(float3(A.v),v),max(distance(float3(B.v),v),distance(float3(C.v),v))));
  }
  if(e<ne.y) {
    uint2 f=edges[q.edge+e];
    State A=begun[f.x],B=begun[f.y];
    float3 a=seen(O,A),b=seen(O,B),v=(float3(A.v)+float3(B.v))/2;
    there[64+2*e]=float4((a+b)/2,distance(a,b)/2);
    there[65+2*e]=float4(v,distance(float3(A.v),v));
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  for(uint side=0;side<(isOne ? 1u : 2u);side++) {   // points of the first against triangles of the second, and the other way round
    if(e>=(side==0 ? np.x : np.y)) continue;
    uint i=(side==0 ? p.point : q.point)+e,count=side==0 ? nt.y : nt.x,first=side==0 ? q.tri : p.tri;
    State me=begun[i];
    float3 x=seen(O,me),v=float3(me.v);
    for(uint k=0;k<count;k++) {
      float4 m=there[2*(16*side+k)],u=there[2*(16*side+k)+1];
      float reach=m.w+far+ahead*(distance(v,u.xyz)+u.w);
      if(distance_squared(m.xyz,x)>reach*reach) continue;
      uint3 c=tris[first+k].xyz;
      if(any(c==uint3(i))) continue;
      State A=begun[c.x],B=begun[c.y],C=begun[c.z];
      float3 a=seen(me,A),b=seen(me,B),d=seen(me,C),s=nearestOn(-a,b-a,d-a);
      float l=length(s.x*a+s.y*b+s.z*d)-need-ahead*max(distance(v,float3(A.v)),max(distance(v,float3(B.v)),distance(v,float3(C.v))));
      if(l>SLACK*(offOf(marks[i].x)+max(offOf(marks[c.x].x),max(offOf(marks[c.y].x),offOf(marks[c.z].x))))) continue;
      uint at=atomic_fetch_add_explicit(tally+PAIRS_NEW,1,RELAXED);
      if(at<w.room.y) pairs[at]=uint2(i,first+k);
    }
  }
  if(e<ne.x) {
    uint2 a=edges[p.edge+e];
    State I=begun[a.x],J=begun[a.y];
    float3 i=seen(O,I),j=seen(O,J),x=(i+j)/2,v=(float3(I.v)+float3(J.v))/2,U=seen(I,J);
    float r=distance(i,j)/2,spread=distance(float3(I.v),v);
    for(uint k=isOne ? e+1 : 0;k<ne.y;k++) {
      float4 m=there[64+2*k],u=there[65+2*k];
      float reach=r+m.w+far+ahead*(distance(v,u.xyz)+u.w+spread);
      if(distance_squared(m.xyz,x)>reach*reach) continue;
      uint2 b=edges[q.edge+k];
      if(any(a==b) || any(a==b.yx)) continue;
      State K=begun[b.x],L=begun[b.y];
      float3 o=seen(I,K),W=seen(K,L);
      float2 s=nearestOf(-o,U,W);
      float fast=max(max(distance(float3(I.v),float3(K.v)),distance(float3(I.v),float3(L.v))),max(distance(float3(J.v),float3(K.v)),distance(float3(J.v),float3(L.v)))),l=length(s.x*U-(o+s.y*W))-need-ahead*fast;
      if(l>SLACK*(max(offOf(marks[a.x].x),offOf(marks[a.y].x))+max(offOf(marks[b.x].x),offOf(marks[b.y].x)))) continue;
      uint at=atomic_fetch_add_explicit(tally+PAIRS_NEW,1,RELAXED);
      if(at<w.room.y) pairs[at]=uint2((p.edge+e)|EDGE,q.edge+k);
    }
  }
}

// MARK: a group of fine steps

constant float SHARES=16384;    // what shares are counted in
constant float LIES=0.05f;       // what is so much of a layer farther from a body than that is taken as if it touched
static void shareOut(device atomic_int* had,uint i,float a,float stiff,float slows) {
  atomic_fetch_add_explicit(had+5*i+3,int(round(min(a*stiff,100.0f)*SHARES)),RELAXED);
  atomic_fetch_add_explicit(had+5*i+4,int(round(min(a*slows,100.0f)*SHARES)),RELAXED);
}
// How stiff a contact with a body is in this group, if it touches in it: by the weight of the points alone and not by where between them it is, for that changes while they touch. The points remember how much
// it made them carry, for the next small step (`bodyClothBegin`). What something loose holds at all its points touches nothing: it is not seen here how light that is, and it touches what it meets by itself.
static void ready(constant Sheets& w,constant Fabric* fabrics,device const Fine* now,device const Grain* grains,device atomic_int* had,device atomic_uint* marks,device const Touch* touches,device const Lent* lent,device atomic_int* pushes,device Held& m) {
  Hold a=holdOf(true,now,grains,lent,pushes,m);
  uint3 who=heldBy(m);
  float layer=BETWEEN*fabrics[grains[who.x].of>>20].thick;
  // As hard as its points were pushed in the last small step it may push at once. That is not told on, or it would never be forgotten.
  if(m.was<0) {
    float most=FAR;
    for(uint k=0;k<3;k++) { float mass=grains[who[k]].mass; if(mass>0 && a.by[k]>0) most=min(most,EVER*mass/a.by[k]); }
    m.was=most<FAR ? most*a.light : EVER;
  } else if(m.was>1e-4f && a.light>0) for(uint k=0;k<3;k++) {
    Grain g=grains[who[k]];
    if(g.mass<=0 || a.by[k]<=0) continue;
    uint ever=1;
    float mass=g.mass*halved(g.first>>28),one=lent[m.who.w&0xffff].at.w;
    for(float fast=a.by[k]*m.was/(a.light*mass);ever<EVERS && fast>EVER && mass*float(1u<<ever)*one<LOANS;fast/=2) ever++;
    atomic_fetch_or_explicit(marks+2*who[k],1u<<ever,RELAXED);
  }
  float2 has=1;
  if(m.slows>0) has=min(float2(m.push*w.step.x/FIRM,m.slows/TAKES)*a.all,1.0f);
  else {
    bool isFree=false,isLoose=false;
    for(uint k=0;k<3;k++) {
      Grain g=grains[who[k]];
      if(g.mass>0) isFree=true; else if((g.many>>12)>0 && lent[touches[4*who[k]].what&0xffff].at.w>0) isLoose=true;
    }
    if(!isFree && isLoose) return;
    if(a.light<=0 || a.l-layer-1.2f*w.step.y*length(a.rel)>LIES*layer) return;
    m.push=FIRM/(w.step.x*a.all);
    m.slows=TAKES/a.all;
  }
  float r=clamp(layer/max(a.l,1e-9f),1.0f,HARD);
  for(uint k=0;k<3;k++) { float mass=grains[who[k]].mass; if(mass>0) shareOut(had,who[k],a.by[k]/mass,has.x*FIRM*r*r/a.all,has.y*2*TAKES/a.all); }
}
// Which of the pairs touch now or in this group of fine steps, and how stiff each is.
kernel void bodyClothList(SHEETS,FABRICS,NOW,BEGUN,device const uint4* tris [[buffer(4)]],device const uint2* edges [[buffer(5)]],device const uint2* pairs [[buffer(6)]],GRAINS,device atomic_int* had [[buffer(8)]],device const packed_float3* rest [[buffer(9)]],
                          device atomic_uint* marks [[buffer(10)]],COUNTS,device Meet* meets [[buffer(12)]],device const Touch* touches [[buffer(13)]],device const Lent* lent [[buffer(14)]],device atomic_int* pushes [[buffer(15)]],ID) {
  uint both_=atomic_load_explicit(tally+PAIRS_NOW,RELAXED),held=atomic_load_explicit(tally+SHARPS_NOW,RELAXED);
  if(id>=both_) { if(id-both_<held) ready(w,fabrics,now,grains,had,marks,touches,lent,pushes,((device Held*)meets)[id-both_]); return; }
  uint2 pair=pairs[id];
  bool areEdges=(pair.x&EDGE)!=0;
  uint4 who=areEdges ? uint4(edges[pair.x&~EDGE],edges[pair.y]) : uint4(pair.x,tris[pair.y].xyz);
  if((fabrics[grains[who.x].of>>20].groups.z|fabrics[grains[who.w].of>>20].groups.z)!=0) return;   // Rubs.metal has these
  State me=begun[who.x];
  float3 g=float3(now[who.x].d),o[4],x[4],v[4];
  float light[4];
  uint cloth[4];
  for(uint c=0;c<4;c++) {
    Fine f=now[who[c]];
    Grain a=grains[who[c]];
    o[c]=seen(me,begun[who[c]]);
    x[c]=o[c]+(float3(f.d)-g);
    v[c]=float3(f.v);
    light[c]=a.mass>0 ? 1/a.mass : 0.0f;
    cloth[c]=a.of>>20;
  }
  float4 by;
  float3 way=apart(areEdges,x[1],x[2],x[3],by);
  float l=length(way),layer=0.5f*(fabrics[cloth[0]].layer+fabrics[cloth[3]].layer);
  if(cloth[0]==cloth[3]) layer=min(layer,ALONG*length(by.x*float3(rest[who.x])+by.y*float3(rest[who.y])+by.z*float3(rest[who.z])+by.w*float3(rest[who.w])));
  if(areEdges) layer*=EDGES;
  if(l-layer+min(0.0f,1.2f*w.step.z*dot(way,by.x*v[0]+by.y*v[1]+by.z*v[2]+by.w*v[3])/max(l,1e-9f))>0.05f*layer) return;
  float both=areEdges ? (light[0]+light[1]+light[2]+light[3])/2 : light[0]+(light[1]+light[2]+light[3])/3;
  if(both<=0) return;
  uint at=takenBy(held)+atomic_fetch_add_explicit(tally+MEETS_NEW,1,RELAXED);
  if(at>=w.room.z) return;
  Meet m;
  m.who=who;
  if(areEdges) m.who.x|=EDGE;
  m.b=packed_float3(o[1]); m.c=packed_float3(o[2]); m.d=packed_float3(o[3]);
  m.layer=layer;
  m.push=FIRM/(w.step.x*both);
  m.slows=TAKES/both;
  meets[at]=m;
  float r=clamp(layer/max(l,1e-9f),1.0f,HARD),stiff=FIRM*r*r/both,slows=2*TAKES/both;
  for(uint c=0;c<4;c++) shareOut(had,who[c],abs(by[c])*light[c],stiff,slows);
}
// Where so much pushes a point that the fine steps would be too long for it, all of it is softer.
kernel void bodyClothShare(SHEETS,device const int* had [[buffer(8)]],device atomic_uint* marks [[buffer(10)]],device const uint* tally [[buffer(11)]],device Meet* meets [[buffer(12)]],ID) {
  uint held=tally[SHARPS_NOW];
  bool isBody=id<held;
  if(id>=tally[MEETS_NOW] || (!isBody && id<takenBy(held))) return;
  device Held* bodies_=(device Held*)meets;
  if(isBody && bodies_[id].slows<=0) return;
  uint4 who=isBody ? uint4(heldBy(bodies_[id]),0) : meets[id].who;
  who.x&=~(EDGE|ROUND);
  float push=1,slows=1;
  for(uint c=0;c<(isBody ? 3u : 4u);c++) {
    atomic_store_explicit(marks+2*who[c]+1,tally[GROUP_NOW],RELAXED);
    push=min(push,ROOM*SHARES/max(float(had[5*who[c]+3]),1.0f));
    slows=min(slows,ROOM*SHARES/max(float(had[5*who[c]+4]),1.0f));
  }
  if(isBody) { bodies_[id].push*=push; bodies_[id].slows*=slows; } else { meets[id].push*=push; meets[id].slows*=slows; }
}

// MARK: whether it went through itself

// How often the edges of one patch go through the triangles of another, for each two of them whose boxes touch as the tick ends: 32 threads for each, and each looks at one edge of either.
kernel void bodyClothCross(SHEETS,BEGUN,device const Patch* patches [[buffer(4)]],device const uint2* edges [[buffer(5)]],device const uint2* sides [[buffer(6)]],COUNTS,device const uint4* tris [[buffer(13)]],threadgroup float4* there [[threadgroup(0)]],
                           uint group [[threadgroup_position_in_grid]],uint e [[thread_index_in_threadgroup]]) {
  uint2 both=sides[group];
  Patch p=patches[both.x],q=patches[both.y];
  State O=begun[tris[p.tri].x];
  uint2 nt=uint2(p.counts&0xff,q.counts&0xff),ne=uint2(p.counts>>16&0xff,q.counts>>16&0xff);
  if((e&15)<(e<16 ? nt.y : nt.x)) {
    uint3 c=tris[(e<16 ? q.tri : p.tri)+(e&15)].xyz;
    for(uint k=0;k<3;k++) there[3*e+k]=float4(seen(O,begun[c[k]]),float(c[k]));
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  uint found=0;
  for(uint side=0;side<(both.x==both.y ? 1u : 2u);side++) {   // edges of the first through triangles of the second, and the other way round
    if(e>=(side==0 ? ne.x : ne.y)) continue;
    uint2 f=edges[(side==0 ? p.edge : q.edge)+e];
    float3 a=seen(O,begun[f.x]),d=seen(O,begun[f.y])-a;
    float2 own=float2(f);
    for(uint k=0;k<(side==0 ? nt.y : nt.x);k++) {
      float4 A=there[3*(16*side+k)],B=there[3*(16*side+k)+1],C=there[3*(16*side+k)+2];
      if(any(own==A.ww) || any(own==B.ww) || any(own==C.ww)) continue;
      float3 u=B.xyz-A.xyz,v=C.xyz-A.xyz,h=cross(d,v),s=a-A.xyz;
      float by=dot(u,h);
      if(by*by<=1e-12f*dot(u,u)*dot(v,v)*dot(d,d)) continue;
      float y=dot(s,h)/by;
      float3 r=cross(s,u);
      float z=dot(d,r)/by,t=dot(v,r)/by;
      if(y>=0 && z>=0 && y+z<=1 && t>0 && t<1) found++;
    }
  }
  if(found>0) atomic_fetch_add_explicit(tally+CROSSED,found,RELAXED);
}
// A tick in which it went through itself more often than when it began is given again in finer steps. Where these do not help it is taken as it is, and for a while no other tick is given again.
kernel void bodyClothJudge(SHEETS,CTL,device const uint4* from [[buffer(5)]],device uint4* to [[buffer(6)]],TALLY,ID) {
  if(id>0 || isHalted(ctl)) return;
  uint many=tally[CROSSED];
  uint4 old=from[0];    // how often it did, for how many ticks more that is taken as it is, and whether that was counted at all
  bool isWorse=old.z!=0 && many>old.x+old.x/4+(old.x>0 ? 8 : 0);
  atomic_store_explicit(ctl+TANGLES,many,RELAXED);
  if(isWorse && old.y==0 && w.things.w+1<LEVELS_OF) { atomic_fetch_or_explicit(ctl+HALT,TANGLED,RELAXED); return; }
  to[0]=uint4(many,isWorse && old.y==0 ? 60 : max(old.y,1u)-1,1,0);
}
