#pragma once
#include "Bodies.h"
// The equations of all joints that are solved at once (Links.metal), for whatever goes through them (Weave.metal).
namespace chains {
using namespace bodies;
constant uint NODE=48, LINK=36;   // how many numbers each has
constant uint RIGHT=36, ANSWER=42; // where the right side of a node is, and what comes out
constant uint LINKED=4;           // more links than this, and the threads of a group share them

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
}
