#pragma once
#include "Bodies.h"
using namespace bodies;
// How two bodies that touch are pushed apart in a small step: one row, or all that belong together. `light` is 1 over how hard each body is to turn around its own axes.

// What turns of the arm to where something round is touched: the way to the middle of its curve. The rest stays as it was, so a ball can roll, and the end of a rod goes with the rod. `at` is where the thing is in what it
// belongs to, `along` half of the line that a capsule is round about.
struct Core { float3 at,along; float r,half_; };
constant float TOUCHED=1e-6f; // nearer than this it touches: by the last bits of a number alone one end of what lies would be held where it is while the other settles; all scenes since there are ropes
static Core coreOf(uint i,uint owner,uint n,device const float4* before,device const float4* dims) {
  Core c;
  c.at=before[i].xyz-before[owner].xyz;
  c.r=dims[i].x;
  c.half_=dims[i].y;
  c.along=c.half_>0 ? turn(before[n+i],float3(0,1,0)) : float3(0);
  return c;
}
// u: from what touches it towards it.
static float3 coreAt(thread const Core& c,float3 arm,float3 u) { return c.at+c.along*clamp(dot(arm-c.at+c.r*u,c.along),-c.half_,c.half_); }

// The points of a row go along with what they are on, and the ends of what is round too. How that goes is seen once, as it begins: while the points of what comes down take turns its spin swings to and
// fro, and a push that is taken back in another place than it was given would leave it turning. What is flat and what is round each have a text of their own: with both in one, flat things took a third longer.
//
// It pushes where the point is by the middle of the step: an arm that stays as it was leads what lies on a turntable off along a straight line. Each point moves the others: when that is much it goes over them once
// more, and when something comes down fast until it is even, or what falls flat would tip to the side of its first corner.
static void pressFlat(constant World& w,device Row* rows,device const Arms* arms,uint at,uint how,thread Mover& a,thread Mover& b,float3 ma,float3 mb,float4 da,float4 db,float3 apart) {
  uint4 code=rows[at].code;
  uint count=pointsOf(code.z);
  float4 N=rows[at].normal,soft=code.z>>28!=0 ? softened(w,code.z) : w.soft;
  float3 u=N.xyz;
  float h=w.pull.w,ahead=how==APART ? 0.5f*h : 0.0f,all=0;
  float3 spins=ahead*a.w,slips=apart+ahead*(a.v-b.v);
  for(uint round=0;round<MORE_ROUNDS;round++) {
    float most=0,changed=0;
    all=0;
    for(uint k=0;k<count;k++) {
      float4 x=arms[at].ra[k],f=rows[at].push[k];
      float3 ra=x.xyz,rb=arms[at].rb[k].xyz,to_=moved(da,ra),on=moved(db,rb);
      float gap=x.w+dot(u,(ma+to_)-(mb+on)),back_=0,share=1,keep=0;
      ra+=to_;
      ra+=cross(spins,ra);
      rb=slips+ra;
      if(gap>TOUCHED) back_=gap/h;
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
    if(round==0 ? changed<=EVEN*most : changed*(a.m+b.m)<=SLOW) break;
  }
  if(how!=REST) return;
  for(uint k=0;k<count;k++) if(rows[at].push[k].w>0) code.z|=8u<<k;
  if(count>1) {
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
static void pressRound(constant World& w,device const float4* before,device const float4* dims,device Row* rows,device const Arms* arms,uint at,uint how,thread Mover& a,thread Mover& b,float3 ma,float3 mb,float4 da,float4 db,
  float3 apart) {
  uint4 code=rows[at].code;
  uint count=pointsOf(code.z),goes=goesOf(code.z);
  float4 N=rows[at].normal,soft=code.z>>28!=0 ? softened(w,code.z) : w.soft;
  float3 u=N.xyz;
  float h=w.pull.w,ahead=how==APART ? 0.5f*h : 0.0f,all=0;
  float3 spins=ahead*a.w,slips=apart+ahead*(a.v-b.v),spinsB=goes>2 ? ahead*b.w : float3(0);
  Core ca=coreOf(code.y>>16,code.x&0xffff,w.count.x,before,dims),cb;
  if(goes>2) cb=coreOf(code.y&0xffff,code.x>>16,w.count.x,before,dims);
  for(uint round=0;round<MORE_ROUNDS;round++) {
    float most=0,changed=0;
    all=0;
    for(uint k=0;k<count;k++) {
      float4 x=arms[at].ra[k],f=rows[at].push[k];
      float3 ra=x.xyz,rb=arms[at].rb[k].xyz,coreA=coreAt(ca,ra,u),coreB=goes>2 ? coreAt(cb,rb,-u) : rb,to_=moved(da,coreA),on=moved(db,coreB);
      float gap=x.w+dot(u,(ma+to_)-(mb+on)),back_=0,share=1,keep=0;
      ra+=to_;
      ra+=cross(spins,coreA+to_);
      if(goes<3) rb=slips+ra; else rb+=on+cross(spinsB,coreB+on);
      if(gap>TOUCHED) back_=gap/h;
      else if(how==APART) { back_=max(soft.x*min(0.0f,gap+SINK),-soft.w); share=soft.y; keep=soft.z; }
      float to=max(0.0f,f.w-share*(dot(u,speedAt(a,b,ra,rb))+back_)/gives(a,b,ra,rb,u)-keep*f.w);
      push(a,b,ra,rb,(to-f.w)*u);
      float3 v=speedAt(a,b,ra,rb),slides=v-u*dot(u,v),rubs=f.xyz-slides/gives(a,b,ra,rb,unit(slides,beside(u)));
      rubs-=u*dot(u,rubs);
      rubs*=min(1.0f,N.w*to/max(length(rubs),1e-10f));
      push(a,b,ra,rb,rubs-f.xyz);
      rows[at].push[k]=float4(rubs,to);
      all+=to;
      most=max(most,max(to,f.w));
      changed=max(changed,max(abs(to-f.w),length(rubs-f.xyz)));
    }
    // It rolls on more than a point, so that holds it back around any axis, by a share of what presses.
    float3 was=rows[at].push[3].xyz,spin=a.w-b.w,d=unit(spin,u),t=was-spin/max(dot(d,a.turns*d+b.turns*d),1e-10f);
    t*=min(1.0f,arms[at].ra[3].w*all/max(length(t),1e-10f));
    twist(a,b,t-was);
    rows[at].push[3]=float4(t,0);
    if(round==0 ? changed<=EVEN*most : changed*(a.m+b.m)<=SLOW) break;
  }
  if(how!=REST) return;
  for(uint k=0;k<count;k++) if(rows[at].push[k].w>0) code.z|=8u<<k;
  code.w=as_type<uint>(as_type<float>(code.w)+all);
  rows[at].code=code;
}
static void press(constant World& w,device float4* s,device const float4* before,device const float4* dims,device const float4* light,device Row* rows,device const Arms* arms,uint at,uint how) {
  uint n=w.count.x;
  uint4 code=rows[at].code;
  uint i=code.x&0xffff,j=code.x>>16,count=pointsOf(code.z);
  float bounce=bounceOf(code.z,true);
  if(how==BOUNCE && bounce==0) return;
  float3 u=rows[at].normal.xyz;
  Mover a=moverBy(i,n,s,light),b=moverBy(j,n,s,light);
  if(how==AGAIN) {
    for(uint k=0;k<count;k++) { float4 f=rows[at].push[k]; push(a,b,arms[at].ra[k].xyz,arms[at].rb[k].xyz,f.xyz+f.w*u); }
    if(goesOf(code.z)>1) twist(a,b,rows[at].push[3].xyz);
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
    float3 ma=s[i].xyz-before[i].xyz,mb=s[j].xyz-before[j].xyz,apart=s[i].xyz-s[j].xyz;
    float4 da=between(s[n+i],before[n+i]),db=between(s[n+j],before[n+j]);
    if(goesOf(code.z)>1) pressRound(w,before,dims,rows,arms,at,how,a,b,ma,mb,da,db,apart); else pressFlat(w,rows,arms,at,how,a,b,ma,mb,da,db,apart);
  }
  leave(a,i,n,s);
  leave(b,j,n,s);
}
// A row with those that belong to it.
static void pressAll(constant World& w,device float4* s,device const float4* before,device const float4* dims,device const float4* light,device Row* rows,device const Arms* arms,uint at,uint how) {
  uint last=at;
  while((rows[last].code.z&GOES_ON)!=0) last++;
  for(uint k=at;k<=last;k++) press(w,s,before,dims,light,rows,arms,k,how);
}
