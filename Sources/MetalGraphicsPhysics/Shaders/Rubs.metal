#include "Soft.h"
using namespace bodies;
using namespace cloths;
using namespace softs;
// Where the surface of something filled touches another such surface, itself or a cloth. Which pairs may touch in a small step is looked for as for cloths (`bodyClothNear`). Those that do in a group of fine steps
// are listed here instead of by `bodyClothList`, for they are held apart by another law:
//
// It is known which side is outside. So what got in is pushed out again, and nothing has to be given again in finer steps for it. Whether a point is in a body, and which way is out, says the nearest place of its
// whole surface, and only that: a triangle beside an edge knows nothing of what is above its neighbour. So a point has one contact with a body, however many triangles are near, and it is always as stiff.
//
// A push is as large as they are too near, like that of a spring, and so is what keeps them from sliding: how far they slid is kept from fine step to fine step, from group to group and from tick to tick. By how
// fast they slide alone a point that bears a hundred times its weight would creep by millimetres in a second, and a stack of soft things would lean over and fall. It is kept for a point and a body, so it may slide
// on from one triangle to the next.
//
// What is too near already when it meets, because it began so or because something else is nearest now, is not thrown apart. A spring goes on from how hard it pushed at last, or from nothing: how much nearer they are
// than that they are let be, and it gets less and less.
#define SHEETS constant Sheets& w [[buffer(0)]]
#define FABRICS constant Fabric* fabrics [[buffer(1)]]
#define NOW device const Fine* now [[buffer(2)]]
#define BEGUN device const State* begun [[buffer(3)]]
#define TRIS device const uint4* tris [[buffer(4)]]
#define SIDES_OF device const uint2* edges [[buffer(5)]]
#define NEAR_ONES device const uint2* pairs [[buffer(6)]]
#define GRAINS device const Grain* grains [[buffer(7)]]
#define MADE device const packed_float3* made [[buffer(9)]]
#define TOLD device const uint* tally [[buffer(11)]]
#define OUTS device const float4* outs [[buffer(13)]]
#define ID uint id [[thread_position_in_grid]]

constant float STIFF=0.2f;       // how stiff a contact is, as a share of what a fine step bears
constant float CALMS=0.27f;      // how much of how fast they come nearer, or slide, it takes in a fine step
constant float BEARS=0.4f;       // how much of the one all contacts of a point that is filled may have together
constant float LOSES=1.1f;       // and twice how much of the other
// The same where one of both is a cloth: its threads alone use up most of what a fine step bears. But where its points are made heavier they use less, by half each time, and there may be so many times more of all this.
constant float STIFF_THIN=0.1f, CALMS_THIN=0.15f, BEARS_THIN=0.25f, LOSES_THIN=0.45f;
constant float STIFF_MORE=4, CALMS_MORE=1.8f, BEARS_MORE=4, LOSES_MORE=2;
constant float FOLDED=0.1f;      // shorter than this a mean of ways out says nothing: the surface is folded flat there
constant float THIN=0.4f;        // and how much of it is along the surface, where the threads are
constant float COUNTED=16384;    // what those shares are counted in
constant float SWELLS=0.25f;     // two places of one body do not touch before they are so much nearer than they were made: what is thin is not pushed apart
constant float SHARP=0.94f;      // the square of how much is left of a surface's ways out, taken together around a point, where an edge is so flat that points see to it
constant float WITHIN=0.8f;      // how nearly the way between two edges has to go out of both
constant float FACES=0.3f;       // how nearly a point has to look at a cloth, which has no inside, to touch it
constant float PARTS_BY=0.1f;    // how fast those that are let be too near are pushed apart, m/s
constant float PARTS_THIN=0.5f;  // the same where one is a cloth: that has to come out again before it slides on
constant float JUST=1.5f;        // how many groups' way what meets may have come nearer since it was looked at last

// How much more a point of a cloth bears than one that is as light as it was made: from 0 to 1.
static inline float roomOf(Grain g) { return 1-halved(g.first>>28); }

// MARK: which way it looks

// Each triangle tells its corners, where what pulls at these goes otherwise.
kernel void bodySoftFaces(SHEETS,FABRICS,device const Thread* threads [[buffer(4)]],device const Side* laid [[buffer(5)]],device packed_float3* mail [[buffer(6)]],ID) {
  if(id>=w.count.y) return;
  Thread r=threads[id];
  if(fabrics[r.cloth].groups.z==0) return;
  packed_float3 N=packed_float3(cross(float3(laid[id].e1),float3(laid[id].e2)));
  for(uint k=0;k<3;k++) mail[r.mail[k]]=N;
}
// The mean of its triangles' ways out: 1 long where these are one plane, shorter the sharper it is there. And how far the body goes on behind it.
kernel void bodySoftOuts(SHEETS,GRAINS,device const packed_float3* mail [[buffer(9)]],device float4* outs [[buffer(13)]],device const Hung* skin [[buffer(14)]],ID) {
  if(id>=w.soft.w) return;
  Grain me=grains[w.soft.z+id];
  float3 N=0;
  float all=0;
  uint first=firstOf(me.first),till=first+(me.many&MANY);
  for(uint k=first;k<till;k++) { float3 n=float3(mail[k]); N+=n; all+=length(n); }
  outs[id]=float4(N/max(all,1e-20f),skin[id].deep);
}

// MARK: a group of fine steps begins

// With what each point clings, and how hard the springs push now that the last fine step is done. And a cloth's point that something filled lies on so heavily that a fine step would throw it is heavier from the next small step on, as `ready` in Cloth.metal has it.
kernel void bodySoftGather(SHEETS,FABRICS,NOW,GRAINS,device atomic_uint* marks [[buffer(10)]],TOLD,device const Rub* rubs [[buffer(12)]],device atomic_uint* clung [[buffer(14)]],ID) {
  if(id>=tally[RUBS_NOW]) return;
  Rub m=rubs[id];
  uint4 who=m.who;
  who.x&=~ROUND;
  float3 its=float3(m.by);
  float4 by=float4(-(its.x+its.y+its.z),its);
  float far=m.far+dot(float3(m.out),by.x*float3(now[who.x].d)+by.y*float3(now[who.y].d)+by.z*float3(now[who.z].d)+by.w*float3(now[who.w].d)),held=max(-far*m.push/w.step.x,0.0f);
  if(m.of!=NONE) {
    float3 all=float3(m.clings)/w.step.x+held*float3(m.out);
    for(uint k=0;k<3;k++) atomic_store_explicit(clung+m.of+k,as_type<uint>(all[k]),RELAXED);
  } else {
    // For an edge both its ends know that: the next one that it slides on to has one of these too.
    uint slot=4*((grains[m.who.w].of>>20)&3)+3;
    atomic_fetch_max_explicit(clung+CLUNG*(m.who.x&~ROUND)+slot,as_type<uint>(held),RELAXED);
    atomic_fetch_max_explicit(clung+CLUNG*m.who.y+slot,as_type<uint>(held),RELAXED);
  }
  if((m.who.x&ROUND)==0 || m.was<=0) return;
  float light=max(fabrics[grains[who.x].of>>20].light,fabrics[grains[who.w].of>>20].light);
  for(uint k=0;k<4;k++) {
    Grain g=grains[who[k]];
    if(g.mass<=0 || fabrics[g.of>>20].groups.z!=0) continue;
    uint ever=1;
    float mass=g.mass*halved(g.first>>28);
    for(float fast=abs(by[k])*m.was/mass;ever<EVERS && fast>EVER && mass*float(1u<<ever)*light<LOANS;fast/=2) ever++;
    atomic_fetch_or_explicit(marks+2*who[k],1u<<ever,RELAXED);
  }
}

// What is between two parts of surfaces when half of the group is over, as fast as they go now.
//   far    how far the first is from the second, below 0 where it is in it
//   out    the way out of the second
struct Apart { uint4 who; float4 by; float3 o1,o2,o3,out; float far,made; uint one,other; bool areEdges,isIt,isThrough; };

static Apart betweenThem(constant Sheets& w,constant Fabric* fabrics,device const Fine* now,device const State* begun,device const uint4* tris,device const uint2* edges,device const Grain* grains,device const packed_float3* made,
                         device const float4* outs,uint2 pair) {
  Apart f;
  f.areEdges=(pair.x&EDGE)!=0; f.isIt=false; f.isThrough=false; f.made=0; f.far=0; f.out=0; f.by=0;
  uint4 who=f.areEdges ? uint4(edges[pair.x&~EDGE],edges[pair.y]) : uint4(pair.x,tris[pair.y].xyz);
  f.who=who;
  f.one=grains[who.x].of>>20; f.other=grains[who.w].of>>20;
  bool isFirst=fabrics[f.one].groups.z!=0,isSecond=fabrics[f.other].groups.z!=0;
  if(!isFirst && !isSecond) return f;
  State me=begun[who.x];
  Fine p0=now[who.x],p1=now[who.y],p2=now[who.z],p3=now[who.w];
  float ahead=0.5f*w.step.z;
  f.o1=seen(me,begun[who.y]); f.o2=seen(me,begun[who.z]); f.o3=seen(me,begun[who.w]);
  float3 g=float3(p0.d)+ahead*float3(p0.v),b=f.o1+(float3(p1.d)+ahead*float3(p1.v)-g),c=f.o2+(float3(p2.d)+ahead*float3(p2.v)-g),d=f.o3+(float3(p3.d)+ahead*float3(p3.v)-g);
  float3 way=apart(f.areEdges,b,c,d,f.by),mine=0,its=0;
  float4 by=f.by;
  uint from=w.soft.z;
  if(isFirst) mine=by.x*outs[who.x-from].xyz+(f.areEdges ? by.y*outs[who.y-from].xyz : float3(0));
  if(isSecond) its=-by.z*outs[who.z-from].xyz-by.w*outs[who.w-from].xyz-(f.areEdges ? float3(0) : by.y*outs[who.y-from].xyz);
  float far=length(way);
  if(f.areEdges) {
    // Edges only see to it that they do not pass each other between their ends, and where they are flat not even that: points do.
    float3 N=cross(b,d-c);
    float square=dot(N,N);
    if(min(by.x,by.y)<=0 || max(by.z,by.w)>=0 || square<0.01f*dot(b,b)*dot(d-c,d-c)) return f;
    if((isFirst && dot(mine,mine)>SHARP) || (isSecond && dot(its,its)>SHARP)) return f;
    f.out=N/(dot(N,its-mine)<0 ? -sqrt(square) : sqrt(square));
    if((isFirst && -dot(f.out,mine)<WITHIN*dot(mine,mine)) || (isSecond && dot(f.out,its)<WITHIN*dot(its,its))) return f;
    f.far=dot(f.out,way);
    if(f.far<0 && !(isFirst && isSecond)) {
      // That of the cloth cuts through the other one if it lies between the faces that meet there.
      float3 o=isFirst ? -mine : its;
      uint2 ends=isFirst ? who.xy : who.zw;
      float square=dot(o,o),lies=dot(f.out,o);
      if(lies*lies<square*(1-square) || f.far<-min(outs[ends.x-from].w,outs[ends.y-from].w)) return f;
    }
  } else {
    float3 out=isSecond ? its : -mine;
    if(!isSecond) {
      // A cloth has no inside, but straight behind the point there is the body: a cloth that lies there cuts through it.
      float4 me_=outs[who.x-from];
      float size=length(me_.xyz);
      float3 in=me_.xyz/-max(size,1e-9f),N=cross(c-b,d-b);
      float steep=dot(in,N),square=dot(N,N),s=dot(b,N)/(steep<0 ? min(steep,-1e-30f) : max(steep,1e-30f));
      if(size<FOLDED) return f;
      if(s>=0 && s<=me_.w) {
        float3 at=s*in-b;
        float y=dot(cross(at,d-b),N)/square,z=dot(cross(c-b,at),N)/square;
        if(min(min(y,z),1-y-z)>=-1e-4f) {
          f.isThrough=true;
          f.by=float4(1,y+z-1,-y,-z);
          f.out=N/(steep<0 ? -sqrt(square) : sqrt(square));
          f.far=-s*abs(steep)/sqrt(square);
          f.isIt=true;
          return f;
        }
      }
      if(dot(way,out)<=0) return f;
    }
    if(max(by.y,max(by.z,by.w))<0) {
      float3 N=cross(c-b,d-b);
      f.out=N/max(dot(N,out)<0 ? -length(N) : length(N),-1e30f);
      f.far=dot(f.out,way);
    } else if(far<1e-9f) { f.out=out/max(length(out),1e-9f); f.far=0; }
    else { bool isIn=dot(way,out)<0; f.far=isIn ? -far : far; f.out=way/f.far; }
    if(!isSecond && dot(f.out,out)<FACES*length(out)) return f;
  }
  if(f.one==f.other) {
    // What was made near is always near.
    f.made=length(by.x*float3(made[who.x])+by.y*float3(made[who.y])+by.z*float3(made[who.z])+by.w*float3(made[who.w]));
    if(f.far>0.5f*f.made || f.far<-SWELLS*f.made) return f;
  }
  f.isIt=true;
  return f;
}
// The nearer the more: by the first 20 bits of how far it is, and where triangles share the nearest place one of them. What cuts through comes before all that does not.
static inline uint nearnessOf(float far,uint tri,bool isThrough) { return ((((0x7f000000u-as_type<uint>(clamp(abs(far),1e-9f,1.0f)))>>11)+(isThrough ? 0x40000u : 0u))<<12)|(tri%4093+1); }

// How near each pair is, and what is nearest to each point.
kernel void bodySoftSeek(SHEETS,FABRICS,NOW,BEGUN,TRIS,SIDES_OF,NEAR_ONES,GRAINS,MADE,device uint* worth [[buffer(10)]],TOLD,OUTS,device atomic_uint* clung [[buffer(14)]],ID) {
  if(id>=tally[PAIRS_NOW]) return;
  uint2 pair=pairs[id];
  Apart f=betweenThem(w,fabrics,now,begun,tris,edges,grains,made,outs,pair);
  uint is=0;
  if(f.isIt) {
    is=f.areEdges ? 1 : nearnessOf(f.far,pair.y,f.isThrough);
    if(!f.areEdges) atomic_fetch_max_explicit(clung+CLUNG*pair.x+NEARNESS+(f.other&3),is,RELAXED);
  }
  worth[id]=is;
}
// Which of them touch now or in this group, and how stiff each is.
kernel void bodySoftList(SHEETS,FABRICS,NOW,BEGUN,TRIS,SIDES_OF,NEAR_ONES,GRAINS,device atomic_int* had [[buffer(8)]],MADE,device const uint* worth [[buffer(10)]],device atomic_uint* tally [[buffer(11)]],
                         device Rub* rubs [[buffer(12)]],OUTS,device const float* clung [[buffer(14)]],ID) {
  if(id>=atomic_load_explicit(tally+PAIRS_NOW,RELAXED)) return;
  uint is=worth[id];
  uint2 pair=pairs[id];
  bool areEdges=(pair.x&EDGE)!=0;
  if(is==0) return;
  uint slot=areEdges ? 0 : (grains[tris[pair.y].z].of>>20)&3,of=areEdges ? NONE : CLUNG*pair.x+4*slot;
  if(!areEdges && as_type<uint>(clung[CLUNG*pair.x+NEARNESS+slot])!=is) return;
  Apart f=betweenThem(w,fabrics,now,begun,tris,edges,grains,made,outs,pair);
  uint4 who=f.who;
  float4 by=f.by;
  Rub m;
  float layer=0.5f*(fabrics[f.one].layer+fabrics[f.other].layer);
  if(f.one==f.other) layer=min(layer,ALONG*f.made);
  if(areEdges) layer*=EDGES;
  Fine p0=now[who.x],p1=now[who.y],p2=now[who.z],p3=now[who.w];
  float3 u=by.x*float3(p0.v)+by.y*float3(p1.v)+by.z*float3(p2.v)+by.w*float3(p3.v),went=by.x*float3(p0.d)+by.y*float3(p1.d)+by.z*float3(p2.d)+by.w*float3(p3.d);
  m.far=dot(f.out,by.y*f.o1+by.z*f.o2+by.w*f.o3)-layer;
  float gap=m.far+dot(f.out,went);
  if(gap+min(0.0f,1.2f*w.step.z*dot(f.out,u))>0.05f*layer) return;
  float4 mass=float4(grains[who.x].mass,grains[who.y].mass,grains[who.z].mass,grains[who.w].mass),light=select(float4(0),1/max(mass,float4(1e-30f)),mass>float4(0));
  // By the weight of each point as much as it has a share in the place. Where all weigh as much it is the same everywhere, and where a heavier one hands over to one that bears nothing yet it does not get soft at once.
  float both=dot(abs(by),light);
  if(both<=0) return;
  uint at=atomic_fetch_add_explicit(tally+RUBS_NEW,1,RELAXED);
  if(at>=w.room.z) return;
  m.who=who;
  m.by=packed_float3(by.yzw);
  m.out=packed_float3(f.out);
  float held;
  if(areEdges) {
    m.clings=packed_float3(float3(0));
    uint place=4*uint(f.other&3)+3;
    held=max(clung[CLUNG*who.x+place],clung[CLUNG*who.y+place]);
  } else {
    // It goes on being pushed the same way, also where the way out is another one now.
    float3 all=float3(clung[of],clung[of+1],clung[of+2]);
    held=dot(f.out,all);
    m.clings=packed_float3((all-held*f.out)*w.step.x);
  }
  // For `bodySoftShare`: how much too near they are, and how hard the spring pushed; or for those that were not near yet, below 0, how much nearer they may just have come by how fast they are.
  m.near=max(-gap,0.0f);
  m.was=held>0 ? held*w.step.x : JUST*w.step.z*min(dot(f.out,u),0.0f)-1e-9f;
  bool isThin=fabrics[f.one].groups.z==0 || fabrics[f.other].groups.z==0;
  float stiff=STIFF,calms=CALMS;
  if(isThin) {
    float4 of_=abs(by)*float4(roomOf(grains[who.x]),roomOf(grains[who.y]),roomOf(grains[who.z]),roomOf(grains[who.w]));
    bool isFirst=fabrics[f.one].groups.z!=0;
    float2 ends=areEdges ? of_.xz+of_.yw : float2(of_.x,of_.y+of_.z+of_.w);
    float more=isFirst ? ends.y : ends.x;
    stiff=STIFF_THIN*mix(1.0f,STIFF_MORE,more);
    calms=CALMS_THIN*mix(1.0f,CALMS_MORE,more);
  }
  if(isThin) m.who.x|=ROUND;
  m.push=stiff/(w.step.x*both);
  m.slows=calms/both;
  m.grip=sqrt(fabrics[f.one].grip*fabrics[f.other].grip);
  m.of=of;
  rubs[at]=m;
  float4 roots=sqrt(light),part=abs(by)*roots*(dot(abs(by),roots)/both);
  for(uint k=0;k<4;k++) {
    atomic_fetch_add_explicit(had+5*who[k]+3,int(round(min(part[k]*stiff,100.0f)*COUNTED)),RELAXED);
    atomic_fetch_add_explicit(had+5*who[k]+4,int(round(min(part[k]*2*calms,100.0f)*COUNTED)),RELAXED);
  }
}
// How many there are is known now, as in `bodyClothRoomOfMeets`, whose room they have.
kernel void bodySoftRoom(SHEETS,device uint* sizes [[buffer(3)]],device atomic_uint* ctl [[buffer(4)]],device uint* tally [[buffer(11)]],ID) {
  if(id>0) return;
  uint many=tally[RUBS_NEW];
  tally[RUBS_NEW]=0;
  if(isHalted(ctl)) many=0;
  else {
    atomic_fetch_max_explicit(ctl+MEETS,many,RELAXED);
    if(many>w.room.z) { atomic_fetch_or_explicit(ctl+HALT,MORE_MEETS,RELAXED); many=0; }
  }
  tally[RUBS_NOW]=many;
  sizes[4*OF_RUBS]=(many+127)/128; sizes[4*OF_RUBS+1]=1; sizes[4*OF_RUBS+2]=1; sizes[4*OF_RUBS+3]=0;
}
// Where so much pushes a point that the fine steps would be too long for it, all of it is softer. Now that it is known how stiff each is, so is how far its spring was pressed, and how much nearer they are let be.
kernel void bodySoftShare(SHEETS,FABRICS,GRAINS,device const int* had [[buffer(8)]],device atomic_uint* marks [[buffer(10)]],TOLD,device Rub* rubs [[buffer(12)]],ID) {
  if(id>=tally[RUBS_NOW]) return;
  Rub m=rubs[id];
  uint4 who=m.who;
  who.x&=~ROUND;
  float push=1,slows=1;
  for(uint k=0;k<4;k++) {
    uint i=who[k];
    atomic_store_explicit(marks+2*i+1,tally[GROUP_NOW],RELAXED);
    bool isFilled=fabrics[grains[i].of>>20].groups.z!=0;
    float more=roomOf(grains[i]);
    push=min(push,(isFilled ? BEARS : BEARS_THIN*mix(1.0f,BEARS_MORE,more))*COUNTED/max(float(had[5*i+3]),1.0f));
    slows=min(slows,(isFilled ? LOSES : LOSES_THIN*mix(1.0f,LOSES_MORE,more))*COUNTED/max(float(had[5*i+4]),1.0f));
  }
  push*=m.push;
  rubs[id].push=push;
  rubs[id].slows=m.slows*slows;
  rubs[id].far=m.far+max(m.near-(m.was<0 ? -m.was : m.was/push)-((m.who.x&ROUND)!=0 ? PARTS_THIN : PARTS_BY)*w.step.z,0.0f);
  rubs[id].was=0;
}
kernel void bodySoftForget(SHEETS,device uint* clung [[buffer(14)]],ID) {
  if(id>=w.count.x) return;
  for(uint k=0;k<CLUNG;k++) clung[CLUNG*id+k]=0;
}

// MARK: a fine step

// What it does to a point: speed that it takes before it steps, or where something loose holds it a push on that, as `hand` in Cloth.metal has it.
static void give(constant Sheets& w,device const Grain* grains,device atomic_int* had,device const Touch* touches,device const Lent* lent,device atomic_int* pushes,uint i,float3 J,float3 of) {
  float mass=grains[i].mass;
  if(mass>0) {
    int3 q=int3(round(clamp(J*(w.unit.z/mass),-2.6e8f,2.6e8f)));
    for(uint k=0;k<3;k++) atomic_fetch_add_explicit(had+5*i+k,q[k],RELAXED);
    return;
  }
  if((grains[i].many>>12)==0) return;
  Touch t=touches[4*i];
  uint slot=t.what&0xffff;
  float3 arm=float3(t.arm);
  if(lent[slot].at.w>0) tell(pushes,slot,lent[slot],arm+swung(lent[slot].turned.xyz,arm),J,w.unit.w,of);
}
// What holds both apart and keeps them from sliding.
kernel void bodySoftRub(SHEETS,NOW,GRAINS,device atomic_int* had [[buffer(8)]],TOLD,device Rub* rubs [[buffer(12)]],device const Touch* touches [[buffer(13)]],device const Lent* lent [[buffer(14)]],device atomic_int* pushes [[buffer(15)]],ID) {
  if(id>=tally[RUBS_NOW]) return;
  Rub m=rubs[id];
  uint4 who=m.who;
  bool isThin=(who.x&ROUND)!=0;
  who.x&=~ROUND;
  Fine p0=now[who.x],p1=now[who.y],p2=now[who.z],p3=now[who.w];
  float3 its=float3(m.by);
  float4 by=float4(-(its.x+its.y+its.z),its);
  float3 n=float3(m.out),went=by.x*float3(p0.d)+by.y*float3(p1.d)+by.z*float3(p2.d)+by.w*float3(p3.d),u=by.x*float3(p0.v)+by.y*float3(p1.v)+by.z*float3(p2.v)+by.w*float3(p3.v),T=float3(m.clings);
  float deep=-(m.far+dot(n,went)),comes=dot(n,u),P=deep>0 ? m.push*deep-m.slows*comes : 0.0f;
  if(P<=0) { if(m.was>0) { rubs[id].clings=packed_float3(float3(0)); rubs[id].was=0; } return; }
  float3 slip=(u-n*comes)*(isThin ? THIN : 1.0f);
  T-=n*dot(n,T)+slip*(m.push*w.step.x);
  float3 Q=T-slip*m.slows;
  float size=length(Q),most=m.grip*P;
  if(size>most) { float k=most/size; Q*=k; T*=k; }
  rubs[id].clings=packed_float3(T);
  rubs[id].was=P;
  float3 J=P*n+Q;
  for(uint k=0;k<4;k++) give(w,grains,had,touches,lent,pushes,who[k],by[k]*J,u);
}

// MARK: from tick to tick

// It is kept in half as many bits.
kernel void bodySoftRemember(SHEETS,device const half4* from [[buffer(4)]],device float* clung [[buffer(14)]],ID) {
  if(id>=w.count.x) return;
  for(uint k=0;k<4;k++) {
    float4 a=float4(from[4*id+k]);
    for(uint j=0;j<4;j++) clung[CLUNG*id+4*k+j]=a[j];
    clung[CLUNG*id+NEARNESS+k]=0;
  }
}
kernel void bodySoftStore(SHEETS,device atomic_uint* ctl [[buffer(3)]],device half4* to [[buffer(4)]],device const float* clung [[buffer(14)]],ID) {
  if(id>=w.count.x || isHalted(ctl)) return;
  for(uint k=0;k<4;k++) {
    float4 a;
    for(uint j=0;j<4;j++) a[j]=clung[CLUNG*id+4*k+j];
    to[4*id+k]=half4(clamp(a,-60000.0f,60000.0f));
  }
}
