#pragma once
#include "Shapes.h"
// What is met as it is, with holes and hollows: how it is kept (ExactShape.swift), and how the places where two touch are gathered. Where they touch is found in Exact.metal.
//
// What stands or moves by itself (MESH) begins with how many boxes and how many triangles it has, and whether its surface is closed; then come two rows for each box of its tree, four for
// each triangle, and the lists of where edges lead from its corners. What is loose (FIELD) begins with how many places on its surface are looked at, in how many bunches of 32; then come how
// its body is turned in it, where its grid begins with the side of a cell, how many places that has with how much a step of a distance is, the bunches, the places, lists of ways for those at
// corners and edges, the distances, and which cells have a sharp edge in them or beside them.
namespace bodies {
constant uint WAYS=8;         // along how many ways a pair can push at most
constant uint TOPS=9;         // the points that are kept for each of them: the deepest, and the farthest in eight directions
constant uint PAST=32;        // how many points of the last tick are looked at
constant float FLAT=0.99999f; // two ways that are this much alike are one for what is round: 0.26 degrees
constant float ALIKE=0.999f;  // and for all others: 2.6 degrees

// A way in 32 bits: on the sides of an octahedron, laid flat.
static inline float3 opened(uint b) {
  float2 a=(float2(float(b&0xffff),float(b>>16))-1.0f)/32767.0f-1.0f;
  float up=1-abs(a.x)-abs(a.y);
  if(up<0) a=float2((1-abs(a.y))*(a.x<0 ? -1.0f : 1.0f),(1-abs(a.x))*(a.y<0 ? -1.0f : 1.0f));
  return normalize(float3(a.x,a.y,up));
}

// Two bodies, seen from the middle of the first and in its axes.
struct Meeting {
  uint i,j,ca,cb;       // the first and the second, and what moves them
  Shape a,b;            // of these only what they are and how thick a round one is, until `shapesOf`
  float4 q,into;        // from the axes of the second into those of the first, and from these into those of the world
  float3 middle;        // that of the second
  float3 goes,spin;     // how far the first goes in the tick, as the second sees it where the first is, and how far it turns
  float3 falls;         // how much faster it falls at the end than the second, m/s
  float3 armA,armB;     // from what moves each to the middle of the first, along the axes of the world
  float reachA,reachB,reach;   // how far they reach from their middles, and the smaller one of both
  float swing,far,dt;          // how far the turning takes any place where they can meet, and how far any goes at all
  float tips;                  // for rods in scenes since there are ropes: how much farther than it goes one end may come once the other has hit
};
// The first is the one with the simpler form, and planes come last.
static inline uint rankOfKind(uint kind) { return kind==PLANE ? 9u : kind; }
static Meeting meetingOf(uint i,uint j,uint ki,uint kj,constant World& w,device const float4* s,device const float4* dims) {
  uint n=w.count.x;
  Meeting m;
  m.i=i; m.j=j;
  m.a.kind=ki; m.b.kind=kj;
  m.a.r=ki<BOX ? dims[i].x : 0.0f;
  m.b.r=kj==BALL || kj==CAPSULE ? dims[j].x : 0.0f;
  m.ca=ownerOf(i,n,s,dims); m.cb=ownerOf(j,n,s,dims);
  m.dt=w.grid.z;
  float3 fall=w.pull.xyz*m.dt,fallA=s[m.ca].w!=0 ? fall : float3(0),fallB=s[m.cb].w!=0 ? fall : float3(0);
  m.armA=s[i].xyz-s[m.ca].xyz;
  m.armB=s[i].xyz-s[m.cb].xyz;
  float3 wa=s[3*n+m.ca].xyz,wb=s[3*n+m.cb].xyz,v=s[2*n+m.ca].xyz+fallA+cross(wa,m.armA)-s[2*n+m.cb].xyz-fallB-cross(wb,m.armB);
  m.reachA=dims[n+i].w; m.reachB=dims[n+j].w;
  m.reach=kj==PLANE ? m.reachA : min(m.reachA,m.reachB);
  // Something small and loose is looked at from its own middle: seen from that of a floor it would go far whenever it turns.
  bool isSmall=kj==FIELD && m.reachB<m.reachA;
  m.swing=ki==BALL ? 0.0f : length(wa-wb)*(isSmall ? m.reachB : m.reachA)*m.dt;
  // A ball keeps the axes of the world: it is known by where it is pushed, however it is turned.
  m.into=ki==BALL ? float4(0,0,0,1) : s[n+i];
  float4 to=back(m.into);
  m.goes=turn(to,v)*m.dt;
  m.spin=turn(to,wa-wb)*m.dt;
  m.falls=turn(to,fallA-fallB);
  m.middle=turn(to,s[j].xyz-s[i].xyz);
  m.q=times(to,s[n+j]);
  m.far=length(isSmall ? m.goes+cross(m.spin,m.middle) : m.goes)+m.swing;
  m.tips=0;
  if(w.grid.w>1 && ki==CAPSULE) {
    m.tips=TIPS*(length(m.goes)+m.swing);
    m.swing+=m.tips;
    m.far+=m.tips;
  }
  return m;
}
// Their forms. The places and the grid of what is loose lie in the axes of the thing, not in those around which it turns evenly: so do then those of the meeting.
static void shapesOf(thread Meeting& m,uint n,device const float4* s,device const float4* dims,device const uint4* tags,device const float4* geometry) {
  m.a=shapeOf(m.i,n,s,dims,tags,geometry);
  m.b=shapeOf(m.j,n,s,dims,tags,geometry);
  if(m.a.kind==FIELD) {
    float4 own=m.a.data[1];
    m.into=times(m.into,back(own));
    m.goes=turn(own,m.goes);
    m.spin=turn(own,m.spin);
    m.falls=turn(own,m.falls);
    m.middle=turn(own,m.middle);
    m.q=times(own,m.q);
  }
  if(m.b.kind==FIELD) m.q=times(m.q,back(m.b.data[1]));
  m.a.p=0; m.a.q=float4(0,0,0,1);
  m.b.p=m.middle; m.b.q=m.q;
}

// A way that the second pushes the first, and the points that lie farthest out: for it is by those that things stand. One that is half way between both, and how far these are apart there when
// the tick begins. The last number of the way is 1 where it is not certain: where the edges of two loose things meet both know the other only by blurred distances.
struct Touch { float4 n,at[TOPS]; };
struct Touches {
  uint count,vague;       // how many ways, and a bit for each that is not certain
  float3 n[WAYS];
  float deep[WAYS];       // FAR while it has no points yet
  float4 best[2*WAYS];    // how far out those lie that are kept for the eight directions
  float4 at[WAYS*TOPS];
};
static inline void none(thread Touches& all) { all.count=0; all.vague=0; }
static inline bool isVague(thread const Touches& all,uint g) { return (all.vague>>g&1)!=0; }
// `same`: how much two ways have to be alike to count as one.
static void put(thread Touches& all,thread const Meeting& m,float3 n,float4 x,float same,bool vague) {
  uint g=0;
  float most=-2;
  for(uint k=0;k<all.count;k++) if(isVague(all,k)==vague) { float d=dot(all.n[k],n); if(d>most) { most=d; g=k; } }
  bool isNew=false;
  if(most<same) {
    isNew=all.count<WAYS;
    if(isNew) g=all.count++;
    else if(most<0.9f) {
      // None is left: one that is not certain gives way, or the one that touches the least.
      uint least=WAYS;
      for(uint k=0;k<WAYS;k++) if(isVague(all,k) && (least==WAYS || all.deep[k]>all.deep[least])) least=k;
      if(least==WAYS && !vague) { least=0; for(uint k=1;k<WAYS;k++) if(all.deep[k]>all.deep[least]) least=k; }
      if(least==WAYS || (isVague(all,least)==vague && all.deep[least]<=x.w)) return;
      g=least;
      isNew=true;
    }
  }
  if(isNew) { all.n[g]=n; all.vague=vague ? all.vague|1u<<g : all.vague&~(1u<<g); }
  else isNew=all.deep[g]==FAR;
  float3 own=all.n[g],t=beside(own),u=cross(own,t);
  float a=dot(x.xyz,t),b=dot(x.xyz,u);
  // What touches counts before what is only near, and what comes to touch soon before what does later: that has to lie farther out by up to half the size of the first.
  float less=saturate(x.w/max(NEAR,-dot(n,m.goes+cross(m.spin,x.xyz))))*0.5f*m.reach;
  float4 v=float4(a,0.70710678f*(a+b),b,0.70710678f*(b-a)),one=v-less,two=-v-less;
  uint from=g*TOPS;
  if(isNew) {
    all.deep[g]=x.w;
    all.best[2*g]=one; all.best[2*g+1]=two;
    for(uint k=0;k<TOPS;k++) all.at[from+k]=x;
    return;
  }
  if(x.w<all.deep[g]) { all.deep[g]=x.w; all.at[from]=x; }
  float4 had=all.best[2*g];
  if(any(one>had+1e-6f)) {
    for(uint k=0;k<4;k++) if(one[k]>had[k]+1e-6f) { had[k]=one[k]; all.at[from+1+k]=x; }
    all.best[2*g]=had;
  }
  had=all.best[2*g+1];
  if(any(two>had+1e-6f)) {
    for(uint k=0;k<4;k++) if(two[k]>had[k]+1e-6f) { had[k]=two[k]; all.at[from+5+k]=x; }
    all.best[2*g+1]=had;
  }
}
// Only what touches, or will within this tick.
static void note(thread Touches& all,thread const Meeting& m,float3 n,float3 at,float gap,float same,bool vague) {
  if(gap>NEAR+max(0.0f,-dot(n,m.goes+cross(m.spin,at)))) { if(m.tips==0 || gap>NEAR+m.swing-dot(n,m.goes)) return; }
  put(all,m,n,float4(at,gap),same,vague);
}
// Whether a point that is not certain says no more than those that are: when it lies in the plane of one of those ways, among its points or beside them.
static bool isKnown(thread const Touches& all,float3 n,float4 x,float cell,float apart) {
  for(uint g=0;g<all.count;g++) {
    if(isVague(all,g) || dot(all.n[g],n)<0.5f || x.w<all.deep[g]-0.35f*cell) continue;
    float3 own=all.n[g],t=beside(own),u=cross(own,t);
    if(abs(dot(own,x.xyz-all.at[g*TOPS].xyz))>1.5f*cell) continue;
    float a=dot(x.xyz,t),b=dot(x.xyz,u),more=max(3*cell,1.5f*apart);
    float4 v=float4(a,0.70710678f*(a+b),b,0.70710678f*(b-a));
    if(!any(v>all.best[2*g]+more) && !any(-v>all.best[2*g+1]+more)) return true;
  }
  return false;
}

// Which points of a way count, four bits for each: `first` of them span the most, and the others up to `count` are the farthest from those: something that lies on five corners tips when one
// is left out. `before`: which of the nine were there a tick ago. Of two that are as good they stay.
static uint picked(thread const Touches& all,uint g,uint before,bool isRound,thread uint& first,thread uint& count) {
  float3 t=beside(all.n[g]),u=cross(all.n[g],t);
  float3 at[TOPS];
  float good[TOPS];
  uint own[TOPS],many=0;
  for(uint k=0;k<TOPS;k++) {
    float4 x=all.at[g*TOPS+k];
    float3 p=float3(dot(x.xyz,t),dot(x.xyz,u),x.w);
    uint i=0;
    while(i<many && distance_squared(at[i].xy,p.xy)>=1e-8f) i++;
    if(i<many) continue;
    at[many]=p;
    good[many]=before>>k&1 ? 1.2f : 1.0f;
    own[many]=k;
    many++;
  }
  uint most=isRound ? 2 : 4,some[8],picks=0;
  count=0;
  if(many<=most) { for(uint k=0;k<many;k++) some[count++]=k; first=count; }
  else {
    uint best=0;
    for(uint k=1;k<many;k++) if(at[k].z-0.5f*NEAR*(good[k]-1)<at[best].z-0.5f*NEAR*(good[best]-1)) best=k;
    some[count++]=best;
    float2 p=at[best].xy;
    float x=-1;
    for(uint k=0;k<many;k++) { float y=distance_squared(at[k].xy,p)*good[k]; if(y>x) { x=y; best=k; } }
    some[count++]=best;
    if(!isRound) {
      float2 q=at[best].xy;
      x=-1;
      for(uint k=0;k<many;k++) { float y=abs(turned2(q-p,at[k].xy-p))*good[k]; if(y>x) { x=y; best=k; } }
      some[count++]=best;
      float2 o=at[best].xy;
      float way=turned2(q-p,o-p)<0 ? -1.0f : 1.0f;
      // How far beyond the nearest edge of the three, by the area that it adds.
      x=1e-9f;
      uint fourth=TOPS;
      for(uint k=0;k<many;k++) {
        float2 c=at[k].xy;
        float y=-min(min(way*turned2(q-p,c-p),way*turned2(o-q,c-q)),way*turned2(p-o,c-o))*good[k];
        if(y>x) { x=y; fourth=k; }
      }
      if(fourth<TOPS) some[count++]=fourth;
    }
    first=count;
    if(!isRound) for(uint r=0;r<4;r++) {
      x=1e-8f;
      uint next=TOPS;
      for(uint k=0;k<many;k++) {
        float y=FAR;
        for(uint i=0;i<count;i++) y=min(y,distance_squared(at[k].xy,at[some[i]].xy));
        y*=good[k]*(at[k].z<=0 ? 4.0f : 1.0f);
        if(y>x) { x=y; next=k; }
      }
      if(next==TOPS) break;
      some[count++]=next;
    }
  }
  for(uint k=0;k<count;k++) picks|=own[some[k]]<<4*k;
  return picks;
}

// Where a point of such a pair lies on the surfaces of both bodies, with 21 bits for each number: halves would not tell places apart on a floor.
struct Places { uint2 a[4],b[4]; };
static inline uint2 stored(float3 p,float reach) {
  float3 x=clamp(p*(0.475f/reach)+0.5f,float3(0),float3(1))*2097151.0f+0.5f;
  uint a=uint(x.x),b=uint(x.y),c=uint(x.z);
  return uint2(a|b<<21,b>>11|c<<10);
}
static inline float3 placeOf(uint2 k,float reach) {
  return (float3(float(k.x&0x1fffff),float(k.x>>21|(k.y&0x3ff)<<11),float(k.y>>10))/2097151.0f-0.5f)*(reach/0.475f);
}

// While a pair is shared out among threads its last two numbers say where its parts begin, and how many there are with what both are: the first kind, the second kind, and whether the second
// body of the pair is the first here. The highest bit is only set then.
constant uint SHARED=1u<<31, OTHER=1u<<24, COUNT=0xffff;
static inline uint sharedOf(uint count,uint ki,uint kj,bool isOther) { return SHARED|count|ki<<16|kj<<20|(isOther ? OTHER : 0u); }
static inline bool isShared(uint w) { return w!=NONE && (w&SHARED)!=0; }
}
