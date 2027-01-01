#include "Soft.h"
using namespace bodies;
using namespace cloths;
using namespace softs;
// Soft bodies: what their boxes do to their nodes, and how the points of their surface hang on these. How all of it goes together is in Soft.h, and why the boxes are as they are in docs/Physics.md.
//
// `w.soft` has how many nodes and boxes there are, which point of all cloths is the first of these surfaces, and how many they have; `w.things.z` how many nodes bodies hold.
#define SHEETS constant Sheets& w [[buffer(0)]]
#define ID uint id [[thread_position_in_grid]]

// MARK: a tick begins and ends

kernel void bodySoftStart(SHEETS,device Fine* nodes [[buffer(2)]],device State* there [[buffer(3)]],device const State* from [[buffer(4)]],ID) {
  if(id>=w.soft.x) return;
  State s=from[id];
  there[id]=s;
  Fine f;
  f.d=packed_float3(float3(0));
  f.v=s.v;
  nodes[id]=f;
}
// What a box was like for a while, six numbers each.
kernel void bodySoftRecall(SHEETS,device const float* from [[buffer(4)]],device float* kept [[buffer(6)]],ID) {
  if(id>=w.soft.y) return;
  for(uint k=0;k<6;k++) kept[6*id+k]=from[6*id+k];
}
kernel void bodySoftEnd(SHEETS,device const Fine* nodes [[buffer(2)]],device const State* there [[buffer(3)]],device atomic_uint* ctl [[buffer(4)]],device State* to [[buffer(5)]],ID) {
  if(id>=w.soft.x || isHalted(ctl)) return;
  Fine f=nodes[id];
  float3 d=float3(f.d),v=float3(f.v);
  State s=there[id];
  to[id]=gone(s,d,v);
  // What is lost in steps that are too long for it may not be in shorter ones.
  if(isLost(float4(d,v.x)) || isLost(float4(v,0)) || any(abs(placeOf(s)+d)>=8000.0f)) atomic_fetch_or_explicit(ctl+HALT,w.things.w+1<LEVELS_OF ? TANGLED : LOST,RELAXED);
}
kernel void bodySoftKeep(SHEETS,device atomic_uint* ctl [[buffer(4)]],device const float* kept [[buffer(6)]],device float* to [[buffer(5)]],ID) {
  if(id>=w.soft.y || isHalted(ctl)) return;
  for(uint k=0;k<6;k++) to[6*id+k]=kept[6*id+k];
}

// What moves the bodies that hold nodes is lent, as `bodyClothHold` asks for that of its points.
kernel void bodySoftClaim(SHEETS,device const Pin* pins [[buffer(1)]],device const float4* s [[buffer(3)]],device const float4* dims [[buffer(5)]],device atomic_uint* claimed [[buffer(10)]],device atomic_uint* tally [[buffer(11)]],ID) {
  if(id>=w.things.z) return;
  uint owner=ownerOf(pins[id].body,w.things.x,s,dims);
  if(atomic_exchange_explicit(claimed+owner,1,RELAXED)==0) atomic_store_explicit(tally+TALLIES+atomic_fetch_add_explicit(tally+LENT_NOW,1,RELAXED),owner,RELAXED);
}

// MARK: a small step begins

// Takes on how far each node went. What a body holds is exactly where that has it.
kernel void bodySoftBegin(SHEETS,device const Pin* pins [[buffer(1)]],device Fine* nodes [[buffer(2)]],device State* there [[buffer(3)]],device const float4* s [[buffer(5)]],device const float4* dims [[buffer(6)]],
                          device const Node* rows [[buffer(7)]],device uint4* arms [[buffer(9)]],device const Lent* lent [[buffer(14)]],ID) {
  if(id>=w.soft.x) return;
  Node me=rows[id];
  Fine f=nodes[id];
  if(me.pin>0) {
    Pin p=pins[me.pin-1];
    uint n=w.things.x,i=p.body,o=ownerOf(i,n,s,dims);
    float3 arm=float3(p.arm);
    if(o!=i) arm=dims[2*n+i].xyz+turn(dims[3*n+i],arm);
    Lent b=lent[o];
    arm=turn(b.turn,arm);
    arms[id]=uint4(as_type<uint3>(arm),o);
    State none_;
    none_.at=packed_float3(float3(0)); none_.v=none_.at;
    none_.low=uint(MIDDLE)|uint(MIDDLE)<<20;
    none_.high=uint(MIDDLE)>>12|uint(MIDDLE)<<8;
    f.v=packed_float3(b.v.xyz+cross(b.spin.xyz,arm));
    there[id]=gone(none_,b.at.xyz+arm,float3(f.v));
  } else {
    if(me.mass<=0) f.v=packed_float3(float3(0));
    arms[id]=uint4(0,0,0,NONE);
    there[id]=gone(there[id],float3(f.d),float3(f.v));
  }
  f.d=packed_float3(float3(0));
  nodes[id]=f;
}
// Where the points of the surface are, by the nodes alone: so nothing adds up between them. They have no weight of their own that could get heavier under a load (`bodyClothBegin`).
kernel void bodySoftSkin(SHEETS,device const State* there [[buffer(1)]],device Fine* now [[buffer(2)]],device State* begun [[buffer(3)]],device const Hung* skin [[buffer(4)]],device const Fine* nodes [[buffer(5)]],
                         device Grain* heavy [[buffer(6)]],device const Grain* grains [[buffer(7)]],device uint2* marks [[buffer(10)]],ID) {
  if(id>=w.soft.w) return;
  uint i=w.soft.z+id;
  Hung me=skin[id];
  State o=there[me.who.x];
  float3 d=0,v=0;
  for(uint k=0;k<4;k++) { d+=me.by[k]*seen(o,there[me.who[k]]); v+=me.by[k]*float3(nodes[me.who[k]].v); }
  begun[i]=gone(o,d,v);
  Fine f;
  f.d=packed_float3(float3(0));
  f.v=packed_float3(v);
  now[i]=f;
  heavy[i]=grains[i];
  marks[i].x=0;
}
// How each box is: later only what the nodes went since is added to it, so that it is known as well far from the middle of the scene as near it.
kernel void bodySoftLay(SHEETS,constant Flesh* flesh [[buffer(1)]],device const State* there [[buffer(3)]],device const Cell* cells [[buffer(4)]],device Laid* laid [[buffer(5)]],ID) {
  if(id>=w.soft.y) return;
  Cell c=cells[id];
  float3 cut=flesh[c.body].cut.xyz;
  State o=there[c.who[0]];
  float3 p1=seen(o,there[c.who[1]]),p2=seen(o,there[c.who[2]]),p3=seen(o,there[c.who[3]]),p4=seen(o,there[c.who[4]]),p5=seen(o,there[c.who[5]]),p6=seen(o,there[c.who[6]]),p7=seen(o,there[c.who[7]]);
  float3 a0=p1,a1=p2+p3,a2=p4+p5,a3=p6+p7,b0=p1,b1=p3-p2,b2=p5-p4,b3=p7-p6;
  float3 c0=b0+b1,c1=b2+b3,d0=a1-a0,d1=a3-a2,e0=b1-b0,e1=b3-b2;
  Laid l;
  l.a=packed_float3(cut.x*(c0+c1));
  l.b=packed_float3(cut.y*(d0+d1));
  l.c=packed_float3(cut.z*((a2+a3)-(a0+a1)));
  l.q1=packed_float3(0.125f*(d1-d0));
  l.q2=packed_float3(0.125f*(c1-c0));
  l.q3=packed_float3(0.125f*(e0+e1));
  l.q4=packed_float3(0.125f*(e1-e0));
  laid[id]=l;
}

// MARK: a fine step

// What a box does to its nodes. F, whose columns are A, B and C, says how it is stretched, and four patterns how it is bent and twisted in itself.
//
// Per m³ it holds mu(|F|²-√3|cof F|)+K/2(det F-1)²·4/(1+|cof F|²): the first is nothing for a box that is only turned and made larger or smaller, the second for one as large as it was made. Unlike in other
// such laws neither gets stiffer than so much, whatever shape the box has got into: so a fine step can be as long for one that is crushed flat or turned inside out as for one at rest. It needs no turning of its
// own, and gives back what it took.
//
// It is stiffer at first: a second spring pulls it back to what it was like for a while, and forgets that by and by. So it loses what it swings with, and bears as much as it is made to when nothing moves.
kernel void bodySoftCell(SHEETS,constant Flesh* flesh [[buffer(1)]],device const Fine* nodes [[buffer(2)]],device const Cell* cells [[buffer(4)]],device const Laid* laid [[buffer(5)]],device float* kept [[buffer(6)]],
                         device packed_float3* mail [[buffer(8)]],ID) {
  if(id>=w.soft.y) return;
  Cell c=cells[id];
  constant Flesh& m=flesh[c.body];
  float3 cut=m.cut.xyz,edge=m.edge.xyz;
  Laid l=laid[id];
  float3 p0=float3(nodes[c.who[0]].d),p1=float3(nodes[c.who[1]].d),p2=float3(nodes[c.who[2]].d),p3=float3(nodes[c.who[3]].d);
  float3 p4=float3(nodes[c.who[4]].d),p5=float3(nodes[c.who[5]].d),p6=float3(nodes[c.who[6]].d),p7=float3(nodes[c.who[7]].d);
  float3 a0=p0+p1,a1=p2+p3,a2=p4+p5,a3=p6+p7,b0=p1-p0,b1=p3-p2,b2=p5-p4,b3=p7-p6;
  float3 c0=b0+b1,c1=b2+b3,d0=a1-a0,d1=a3-a2,e0=b1-b0,e1=b3-b2;
  float3 A=float3(l.a)+cut.x*(c0+c1),B=float3(l.b)+cut.y*(d0+d1),C=float3(l.c)+cut.z*((a2+a3)-(a0+a1));
  float3 q1=float3(l.q1)+0.125f*(d1-d0),q2=float3(l.q2)+0.125f*(c1-c0),q3=float3(l.q3)+0.125f*(e0+e1),q4=float3(l.q4)+0.125f*(e1-e0);
  float AA=dot(A,A),BB=dot(B,B),CC=dot(C,C),AB=dot(A,B),BC=dot(B,C),CA=dot(C,A);
  float3 N1=cross(B,C),N2=cross(C,A),N3=cross(A,B);
  // Its shape, and its size.
  float mu=m.law.x,flat_=dot(N1,N1)+dot(N2,N2)+dot(N3,N3),off=dot(A,N1)-1,k=4/(flat_+1),t=m.law.y*k*off,u=-(mu*sqrt(3/(flat_+1e-6f))+t*off/(flat_+1));
  float3 P1=A*(2*mu)+(A*(BB+CC)-B*AB-C*CA)*u+N1*t,P2=B*(2*mu)+(B*(CC+AA)-A*AB-C*BC)*u+N2*t,P3=C*(2*mu)+(C*(AA+BB)-A*CA-B*BC)*u+N3*t;
  // What follows is counted by how large it is, 1 at rest: so that does not get stiffer either.
  float n=4/(1+AA+BB+CC),more=0;
  device float* was=kept+6*id;
  float3 Y=float3(AA,BB,CC)*n-float3(was[0],was[1],was[2]),Z=float3(BC,CA,AB)*n-float3(was[3],was[4],was[5]);
  for(uint i=0;i<3;i++) { was[i]+=Y[i]*m.law.w; was[3+i]+=Z[i]*m.law.w; }
  float z=m.law.z*n;
  more-=z*n/4*(Y.x*AA+Y.y*BB+Y.z*CC+2*(Z.x*BC+Z.y*CA+Z.z*AB));
  P1+=(A*Y.x+B*Z.z+C*Z.y)*z;
  P2+=(A*Z.z+B*Y.y+C*Z.x)*z;
  P3+=(A*Z.y+B*Z.x+C*Y.z)*z;
  // How it is bent and twisted, seen along its own edges.
  float x2=dot(q2,A)*edge.x,x3=dot(q3,A)*edge.x,y1=dot(q1,B)*edge.y,y3=dot(q3,B)*edge.y,z1=dot(q1,C)*edge.z,z2=dot(q2,C)*edge.z,x1=dot(q1,A),y2=dot(q2,B),z3=dot(q3,C);
  float E=m.inner.x*n,O=m.inner.y*n,G=m.inner.z*n;
  float X3=E*x3+O*z1,Z1=E*z1+O*x3,X2=E*x2+O*y1,Y1=E*y1+O*x2,Y3=E*y3+O*z2,Z2=E*z2+O*y3,X1=G*x1,Y2=G*y2,Z3=G*z3;
  more-=0.25f*n*(X3*x3+Z1*z1+X2*x2+Y1*y1+Y3*y3+Z2*z2+X1*x1+Y2*y2+Z3*z3);
  X2*=edge.x; X3*=edge.x; Y1*=edge.y; Y3*=edge.y; Z1*=edge.z; Z2*=edge.z;
  P1+=q1*X1+q2*X2+q3*X3+A*more;
  P2+=q1*Y1+q2*Y2+q3*Y3+B*more;
  P3+=q1*Z1+q2*Z2+q3*Z3+C*more;
  float size=m.cut.w*c.fill,part=0.125f*size;
  float3 f1=P1*(size*cut.x),f2=P2*(size*cut.y),f3=P3*(size*cut.z);
  float3 g1=(A*X1+B*Y1+C*Z1)*part,g2=(A*X2+B*Y2+C*Z2)*part,g3=(A*X3+B*Y3+C*Z3)*part,g4=q4*(m.inner.w*size);
  // To the corners: what all of them get alike along y and z, and what goes the other way along x.
  float3 h0=f2+f3,h1=f2-f3,i0=g3+g2,i1=g3-g2,j0=f1+g4,j1=f1-g4;
  // y and z both up: h0+g1, j0+i0; y up alone: h1-g1, j1+i1; z up alone: -h1-g1, j1-i1; none: g1-h0, j0-i0
  float3 s3=h0+g1,s1=h1-g1,s2=-h1-g1,s0=g1-h0,r3=j0+i0,r1=j1+i1,r2=j1-i1,r0=j0-i0;
  mail[c.mail[0]]=packed_float3(r0-s0);
  mail[c.mail[1]]=packed_float3(-(s0+r0));
  mail[c.mail[2]]=packed_float3(r1-s1);
  mail[c.mail[3]]=packed_float3(-(s1+r1));
  mail[c.mail[4]]=packed_float3(r2-s2);
  mail[c.mail[5]]=packed_float3(-(s2+r2));
  mail[c.mail[6]]=packed_float3(r3-s3);
  mail[c.mail[7]]=packed_float3(-(s3+r3));
}
// The surface goes along with the nodes.
kernel void bodySoftFollow(SHEETS,device Fine* now [[buffer(2)]],device const Hung* skin [[buffer(4)]],device const Fine* nodes [[buffer(5)]],ID) {
  if(id>=w.soft.w) return;
  Hung me=skin[id];
  float3 d=0,v=0;
  for(uint k=0;k<4;k++) { Fine s=nodes[me.who[k]]; d+=me.by[k]*float3(s.d); v+=me.by[k]*float3(s.v); }
  Fine f;
  f.d=packed_float3(d);
  f.v=packed_float3(v);
  now[w.soft.z+id]=f;
}
// What a node that is held passes on to what holds it, if that is loose.
static void passOn(constant Sheets& w,device const uint4* arms,device const Lent* lent,device atomic_int* pushes,uint i,float3 J,float3 of) {
  uint4 a=arms[i];
  if(a.w==NONE || lent[a.w].at.w<=0) return;
  float3 arm=as_type<float3>(a.xyz);
  tell(pushes,a.w,lent[a.w],arm+swung(lent[a.w].turned.xyz,arm),J,w.unit.w,of);
}
// How fast each node would go by its boxes and by what pulls at all alike.
kernel void bodySoftFree(SHEETS,device Fine* nodes [[buffer(2)]],device const Node* rows [[buffer(7)]],device const packed_float3* mail [[buffer(8)]],device const uint4* arms [[buffer(9)]],device const Lent* lent [[buffer(14)]],
                         device atomic_int* pushes [[buffer(15)]],ID) {
  if(id>=w.soft.x) return;
  Node me=rows[id];
  float3 F=0;
  uint till=me.first+me.many;
  for(uint k=me.first;k<till;k++) F+=float3(mail[k]);
  if(me.mass>0) nodes[id].v=packed_float3(float3(nodes[id].v)+w.step.x*(F/me.mass+w.pull.xyz));
  else passOn(w,arms,lent,pushes,id,w.step.x*F,F);
}
// What each point of the surface takes in this fine step, in N·s, so that it does not go through what it touches, as `stepOf` in Cloth.metal has it: with it what touches between the points gave it, and the air.
kernel void bodySoftHold(SHEETS,device const Fine* now [[buffer(2)]],device const Hung* skin [[buffer(4)]],device const Fine* nodes [[buffer(5)]],device const packed_float3* airs [[buffer(6)]],device int* had [[buffer(8)]],
                         device const uint4* arms [[buffer(9)]],device const uint2* marks [[buffer(10)]],device const uint* tally [[buffer(11)]],device float4* takes [[buffer(12)]],device const Touch* touches [[buffer(13)]],
                         device const Lent* lent [[buffer(14)]],device atomic_int* pushes [[buffer(15)]],ID) {
  if(id>=w.soft.w) return;
  uint i=w.soft.z+id;
  Hung me=skin[id];
  if(me.mass<=0) { takes[id]=float4(0); return; }
  float h=w.step.x,one=1/me.mass;
  float3 d=float3(now[i].d),v=0,all=0;
  for(uint k=0;k<4;k++) v+=me.by[k]*float3(nodes[me.who[k]].v);
  uint2 mark=marks[i];
  if(mark.y==tally[GROUP_NOW]) {
    all=float3(float(had[5*i]),float(had[5*i+1]),float(had[5*i+2]))*(w.unit.x*me.mass);
    for(uint k=0;k<5;k++) had[5*i+k]=0;
  }
  for(uint k=me.first;k<me.first+me.many;k++) all+=h*float3(airs[k]);
  v+=all*one;
  if((mark.x&1)!=0) for(uint k=0;k<8;k++) {
    Touch t=touches[4*i+(k&3)];
    if(t.what==NONE) { if((k&3)<2) break; k|=3; continue; }
    uint slot=t.what&0xffff;
    device const Lent& b=lent[slot];
    float3 n=float3(t.way),arm=float3(t.arm),rel=v-b.v.xyz-cross(b.spin.xyz,arm),went=b.went.xyz+swung(b.turned.xyz,arm);
    float gap=t.gap+dot(n,d-went),comes=dot(n,rel),goal=gap>0 ? -gap/h : min(-FIRM*gap/h,OUT);
    if(comes>=goal) continue;
    float light=one;
    if(b.at.w>0) light+=float(atomic_load_explicit(pushes+8*slot+3,RELAXED)+atomic_load_explicit(pushes+8*slot+7,RELAXED))*lightOf(b,arm,n);
    float P=(goal-comes)/light;
    float3 slip=rel-n*comes;
    float fast=length(slip);
    float3 J=P*n-slip*(min(fast/light,as_type<half2>(t.what).y*P)/max(fast,1e-12f));
    v+=J*one;
    all+=J;
    if(b.at.w>0) tell(pushes,slot,b,arm,-J,w.unit.w,v);
  }
  takes[id]=float4(all,0);
  for(uint k=0;k<4;k++) if(me.by[k]>0) passOn(w,arms,lent,pushes,me.who[k],me.by[k]*all,v);
}
// How fast each node is with that, and where it goes. What is held goes with what holds it: when that is loose it is led once more after its own step (`bodySoftPin`).
kernel void bodySoftNode(SHEETS,device Fine* nodes [[buffer(2)]],device const Node* rows [[buffer(7)]],device const uint4* arms [[buffer(9)]],device const float4* takes [[buffer(10)]],device const Carry* carries [[buffer(11)]],
                         device const Lent* lent [[buffer(14)]],ID) {
  if(id>=w.soft.x) return;
  Node me=rows[id];
  Fine f=nodes[id];
  if(me.mass<=0) {
    uint4 a=arms[id];
    if(a.w==NONE) return;
    Lent b=lent[a.w];
    float3 arm=as_type<float3>(a.xyz),by=b.turned.xyz+w.step.x*b.spin.xyz,went=swung(by,arm);
    f.d=packed_float3(b.went.xyz+w.step.x*b.v.xyz+went);
    f.v=packed_float3(b.v.xyz+cross(b.spin.xyz,arm+went));
    nodes[id]=f;
    return;
  }
  float3 J=0;
  for(uint k=me.from;k<me.till;k++) { Carry c=carries[k]; J+=c.by*takes[c.point].xyz; }
  float3 v=float3(f.v)+J/me.mass;
  f.d=packed_float3(float3(f.d)+w.step.x*v);
  f.v=packed_float3(v);
  nodes[id]=f;
}
kernel void bodySoftPin(SHEETS,device Fine* nodes [[buffer(2)]],device const uint4* arms [[buffer(9)]],device const uint* held [[buffer(13)]],device const Lent* lent [[buffer(14)]],ID) {
  if(id>=w.things.z) return;
  uint i=held[id];
  uint4 a=arms[i];
  Lent b=lent[a.w];
  float3 arm=as_type<float3>(a.xyz),went=swung(b.turned.xyz,arm);
  Fine f;
  f.d=packed_float3(b.went.xyz+went);
  f.v=packed_float3(b.v.xyz+cross(b.spin.xyz,arm+went));
  nodes[i]=f;
}
