#include "Links.h"
#include "Cloth.h"
using namespace cloths;
using namespace chains;
// Cloth and joints that hold the same (docs/Physics.md ▸ What hangs on joints).
//
// Cloth goes in many fine steps while the bodies go in one small step. A body that is lent to it goes along by what it weighs, and that is right for whatever nothing else holds. But the last link of the string of a
// balloon weighs a gram, and is pulled at with thirty times of that: by itself it would be off by millimetres and turned right round by the end of a small step, its joints would bring it back, and that would pull at the
// balloon as hard again. So the equations of all joints are made ready before the cloth goes on, and in every fine step what it pulls with goes through them: what joints hold gives way to it as all together lets it.
//
// All else (gravity, what the joints hold against, what touches) comes at once when a small step begins, as for bodies without cloth. Spread evenly over it, it would add to every swing: it goes by where things were at the
// beginning. What cloth pulls with comes bit by bit. So that both are even in the middle of a small step, a body is as fast at its ends as with half of what the cloth did before and half of what it does then: what hangs
// still is still, and nothing is added to what swings.
//
// Only what feels the cloth goes that way: all that hangs together with something that holds some of it, or that it touched in the last small step. That is seen anew in every small step; for all others it is as if this was not
// there. `awake` has a 1 for each that does, behind a 1 as long as none does: so it stands for `ctl` where the equations are worked out for the cloth alone, and nothing is done there.
//
// Of each body with joints two rows are kept from one small step to the next: what cloth pushed it with, in N·s, and whether it touched it; and what it twisted it with, in N·m·s. `woven` has the same for the one that goes on,
// for each node, and whether that is awake.

#define RELAXED memory_order_relaxed
#define ID uint id [[thread_position_in_grid]]
#define MEMBERS device const uint4* members [[buffer(10)]]
#define PULLS device float4* pulls [[buffer(12)]]
// Where the two rows of a body are among what is kept of joints: behind four for each joint and one for each body.
static uint keptOf(constant World& all,uint id) { return 4*all.links.y+all.links.z+2*id; }
// What each node hangs together with, and whether it is a body that holds cloth.
constant uint HOLDS=0x80000000u;
static uint wholeOf(uint a) { return a&~HOLDS; }

kernel void bodyLinkSleep(device uint* awake [[buffer(7)]],ID) { awake[id]=id==0 ? 1 : 0; }
// Who wakes up, and the first half: before the equations are worked out.
kernel void bodyLinkLoad(constant World& all [[buffer(0)]],device float4* s [[buffer(1)]],device atomic_uint* ctl [[buffer(5)]],device const uint* wholes [[buffer(6)]],
                         device atomic_uint* awake [[buffer(7)]],device float4* base [[buffer(8)]],MEMBERS,device const float4* pulls [[buffer(12)]],device const float4* light [[buffer(14)]],ID) {
  if(isHalted(ctl)) return;
  uint n=all.count.x,b=members[id].x,at=keptOf(all,id),whole=wholes[members[id].y];
  float3 p=pulls[at].xyz,q=pulls[at+1].xyz;
  if((whole&HOLDS)!=0 || pulls[at].w!=0) {
    atomic_store_explicit(awake+1+wholeOf(whole),1,RELAXED);
    atomic_store_explicit(awake,0,RELAXED);
  }
  if(!any(p!=0) && !any(q!=0)) return;
  float3 v=0.5f*s[b].w*p,spin=0.5f*(turning(s[n+b],light[b].xyz)*q);
  base[b].xyz+=v;
  base[n+b].xyz+=spin;
  s[2*n+b].xyz+=v;
  s[3*n+b].xyz+=spin;
}

kernel void bodyLinkWake(device const uint* wholes [[buffer(6)]],device float4* woven [[buffer(9)]],device const uint* awake [[buffer(12)]],ID) {
  woven[2*id]=float4(0,0,0,awake[1+wholeOf(wholes[id])]!=0 ? 1 : 0);
  woven[2*id+1]=0;
}
// Near the cloth or not, what is awake is lent: it goes on as its joints and all else let it. How fast it begins is kept where others have what pushes them evenly. That the fourth number of `twist` is 1 keeps the kernels of all
// others away from it.
kernel void bodyLinkLend(constant World& all [[buffer(1)]],device const float4* s [[buffer(2)]],device atomic_uint* ctl [[buffer(4)]],device const float4* light [[buffer(7)]],device const uint* wholes [[buffer(6)]],
                         device const float* nodes [[buffer(8)]],MEMBERS,device const uint* awake [[buffer(12)]],device Lent* lent [[buffer(14)]],device int* pushes [[buffer(15)]],ID) {
  if(isHalted(ctl)) return;
  uint n=all.count.x,b=members[id].x,node=members[id].y;
  for(uint k=0;k<8;k++) pushes[8*b+k]=0;
  if(awake[1+wholeOf(wholes[node])]==0) return;
  Six x=six(nodes+NODE*node+ANSWER);
  float3 l=light[b].xyz;
  Lent t;
  t.at=s[b]; t.turn=s[n+b];
  t.v=float4(s[2*n+b].xyz+x.v,0); t.spin=float4(s[3*n+b].xyz+x.w,0);
  t.light=float4(l,t.at.w/clamp(sqrt(t.at.w/max(min(l.x,min(l.y,l.z)),1e-20f)),0.001f,1000.0f));
  t.went=0; t.turned=0;
  t.push=t.v; t.twist=float4(t.spin.xyz,1);
  lent[b]=t;
}

// A fine step of all that is awake, by one group of threads that wait for each other. count: how many nodes there are, bodies with joints, and rounds. For the rest see `bodyLinkRounds`.
kernel void bodyLinkWeave(constant Sheets& w [[buffer(0)]],device atomic_uint* awake [[buffer(1)]],device float* nodes [[buffer(2)]],device const float* links [[buffer(3)]],device const uint4* order [[buffer(4)]],
  device const uint* later [[buffer(5)]],device const uint4* takes [[buffer(6)]],device const uint4* targets [[buffer(7)]],device const uint4* rounds [[buffer(8)]],device float4* woven [[buffer(9)]],
  MEMBERS,constant uint4& count [[buffer(11)]],device Lent* lent [[buffer(14)]],device int* pushes [[buffer(15)]],
  uint i [[thread_index_in_threadgroup]],uint many [[threads_per_threadgroup]],uint g [[simdgroup_index_in_threadgroup]],uint groups [[simdgroups_per_threadgroup]]) {
  if(isHalted(awake)) return;
  for(uint k=i;k<count.x;k+=many) { put3(nodes+NODE*k+RIGHT,float3(0)); put3(nodes+NODE*k+RIGHT+3,float3(0)); }
  threadgroup_barrier(mem_flags::mem_device);
  for(uint k=i;k<count.y;k+=many) {
    uint b=members[k].x,node=members[k].y;
    if(woven[2*node].w==0) continue;
    int3 a=int3(pushes[8*b],pushes[8*b+1],pushes[8*b+2]),c=int3(pushes[8*b+4],pushes[8*b+5],pushes[8*b+6]);
    if(all(a==int3(0)) && all(c==int3(0))) continue;
    float3 p=float3(a)*(w.unit.y/lent[b].at.w),q=float3(c)*(w.unit.y/lent[b].light.w);
    woven[2*node].xyz+=p;
    woven[2*node+1].xyz+=q;
    put3(nodes+NODE*node+RIGHT,-p);
    put3(nodes+NODE*node+RIGHT+3,-q);
    for(uint l=0;l<3;l++) { pushes[8*b+l]=0; pushes[8*b+4+l]=0; }
  }
  threadgroup_barrier(mem_flags::mem_device);
  // What goes first leaves its right side to those that it was linked to.
  for(uint r=0;r<count.z;r++) {
    uint4 b=rounds[2*r+1];
    for(uint k=i;k<b.y;k+=many) {
      uint4 t=targets[b.x+k];
      if(woven[2*t.x].w==0) continue;
      Six sum=six(float3(0),float3(0));
      for(uint l=t.y;l<t.y+t.z;l++) {
        device const float* m=nodes+NODE*takes[l].x;
        Six z=across(links+LINK*takes[l].y,times(m,six(m+RIGHT)));
        sum.v+=z.v;
        sum.w+=z.w;
      }
      device float* to=nodes+NODE*t.x+RIGHT;
      put3(to,at3(to)-sum.v);
      put3(to+3,at3(to+3)-sum.w);
    }
    threadgroup_barrier(mem_flags::mem_device);
  }
  uint lane=i%32;
  for(uint r=count.z;r>0;r--) {
    uint4 a=rounds[2*r-2];
    if(a.z<=LINKED) {
      for(uint k=i;k<a.y;k+=many) if(woven[2*(a.x+k)].w!=0) solve(nodes,links,order,later,a.x+k);
      threadgroup_barrier(mem_flags::mem_device);
      continue;
    }
    for(uint first=0;first<6*a.y;first+=groups) {
      uint k=first+g,node=a.x+min(k/6,a.y-1),row=k%6;
      uint4 o=order[node];
      float x=0;
      if(k<6*a.y && woven[2*node].w!=0) for(uint l=o.z+lane;l<o.z+o.w;l+=32) {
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
  float h=w.step.x;
  for(uint k=i;k<count.y;k+=many) {
    uint b=members[k].x,node=members[k].y;
    if(woven[2*node].w==0) continue;
    Six x=six(nodes+NODE*node+ANSWER);
    Lent t=lent[b];
    t.v.xyz+=x.v;
    t.spin.xyz+=x.w;
    t.went.xyz+=h*t.v.xyz;
    t.turned.xyz+=h*t.spin.xyz;
    if(any(x.v!=0) || any(x.w!=0)) t.went.w=1;
    lent[b]=t;
  }
}

// The second half, for its joints to answer. It lies where the cloth left it, less by what it has yet to go in this small step: how fast it was on the whole.
kernel void bodyLinkReturn(constant World& all [[buffer(1)]],device float4* s [[buffer(2)]],device atomic_uint* ctl [[buffer(4)]],device float4* base [[buffer(5)]],device const float4* woven [[buffer(9)]],MEMBERS,PULLS,
                           device const Lent* lent [[buffer(14)]],device const int* pushes [[buffer(15)]],ID) {
  if(isHalted(ctl)) return;
  uint n=all.count.x,b=members[id].x,node=members[id].y,at=keptOf(all,id);
  float3 p=woven[2*node].xyz,q=woven[2*node+1].xyz;
  // How many points, edges and triangles touched it (`bodyClothTouch`, `bodyClothSharp`).
  pulls[at]=float4(p,pushes[8*b+3]+pushes[8*b+7]>0 ? 1 : 0);
  pulls[at+1]=float4(q,0);
  if(woven[2*node].w==0) return;
  Lent t=lent[b];
  if(t.went.w==0) return;
  float h=0.5f*all.pull.w;
  float3 v=0.5f*t.at.w*p,spin=0.5f*(turning(s[n+b],t.light.xyz)*q);
  base[b].xyz+=v;
  base[n+b].xyz+=spin;
  s[2*n+b].xyz+=v;
  s[3*n+b].xyz+=spin;
  s[b].xyz=t.at.xyz+(t.went.xyz-h*(t.push.xyz+t.v.xyz));
  s[n+b]=turned(turned(t.turn,t.turned.xyz),-h*(t.twist.xyz+t.spin.xyz));
}
