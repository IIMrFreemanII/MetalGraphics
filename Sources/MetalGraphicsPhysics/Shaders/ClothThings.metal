#include "Cloth.h"
#include "Away.h"
using namespace bodies;
using namespace cloths;
// What cloth has to do with solid bodies. As often as these look for what they touch it is looked up which of them each patch may come near (bodyClothExtent to bodyClothSort). In every small step what
// moves these is lent to the cloth (bodyClothLend), each point finds where it would touch them on its way (bodyClothTouch), and after the fine steps they take back what the cloth did to them
// (bodyClothReturn). How a point is held off and what it pushes back with is in `stepOf` in Cloth.metal.
#define SHEETS constant Sheets& w [[buffer(0)]]
#define TALLY device uint* tally [[buffer(11)]]
#define COUNTS device atomic_uint* tally [[buffer(11)]]
#define TOLD device const uint* tally [[buffer(11)]]
#define CTL device atomic_uint* ctl [[buffer(4)]]
#define ID uint id [[thread_position_in_grid]]

// MARK: which things may come near

// Where a cloth is and how fast its points are, and how fast what is near it: numbers that keep their order as whole ones, the lower ends with their sign turned, for only the greatest is kept.
constant uint SPAN=24;    // from 0 on where, from 6 on how fast, from 12 on how fast what is near
static uint ordered(float f) { uint u=as_type<uint>(f); return (u&0x80000000u)!=0 ? ~u : u|0x80000000u; }
static float numberOf(uint u) { return as_type<float>((u&0x80000000u)!=0 ? u&0x7fffffffu : ~u); }
static float3 numbersOf(device const uint* spans,uint at) { return float3(numberOf(spans[at]),numberOf(spans[at+1]),numberOf(spans[at+2])); }
static void widen(device atomic_uint* spans,uint at,float3 low,float3 high) {
  for(uint k=0;k<3;k++) {
    atomic_fetch_max_explicit(spans+at+k,ordered(-low[k]),RELAXED);
    atomic_fetch_max_explicit(spans+at+3+k,ordered(high[k]),RELAXED);
  }
}
// Where something may come to while things are looked for once. A point gets no slower and no faster than what is there.
struct Room { float3 low,high; };
static float marginOf(constant Sheets& w) { return 2*NEAR+length(w.pull.xyz)*w.step.w*w.step.w; }
static Room fastOf(device const uint* spans,uint cloth,bool all) {
  uint at=SPAN*cloth+6;
  Room v;
  v.low=-numbersOf(spans,at);
  v.high=numbersOf(spans,at+3);
  if(all) { v.low=min(v.low,-numbersOf(spans,at+6)); v.high=max(v.high,numbersOf(spans,at+9)); }
  return v;
}
static Room swept(constant Sheets& w,device const uint* spans,uint cloth,bool all,float3 low,float3 high) {
  Room v=fastOf(spans,cloth,all),r;
  float more=marginOf(w);
  r.low=low+w.step.w*min(float3(0),v.low)-more;
  r.high=high+w.step.w*max(float3(0),v.high)+more;
  return r;
}
static Room roomOfCloth(constant Sheets& w,device const uint* spans,uint cloth,bool all) { return swept(w,spans,cloth,all,-numbersOf(spans,SPAN*cloth),numbersOf(spans,SPAN*cloth+3)); }
// `bounds` has where each body comes to in that time (bodyReach). A plane has no end.
static bool reaches(Room r,uint i,uint n,bool isPlane,device const float4* s,device const float4* bounds) {
  float3 middle=0.5f*(r.low+r.high),half_=0.5f*(r.high-r.low);
  if(isPlane) { float3 up=turn(s[n+i],float3(0,1,0)); return dot(up,middle-s[i].xyz)<=dot(abs(up),half_); }
  return all(abs(bounds[i].xyz-middle)<=bounds[n+i].xyz+half_);
}

kernel void bodyClothClear(SHEETS,device uint* spans [[buffer(2)]],TALLY,device uint* claimed [[buffer(10)]],device uint* counts [[buffer(12)]],ID) {
  if(id==0) { tally[LENT_NOW]=0; tally[THINGS_NOW]=0; }
  if(id<w.things.x) claimed[id]=0;
  if(id<w.count.z) counts[id]=0;
  if(id<SPAN*w.count.w) spans[id]=ordered(-FAR);
}
// Where each patch is now, and each cloth.
kernel void bodyClothExtent(SHEETS,device const Fine* now [[buffer(1)]],device atomic_uint* spans [[buffer(2)]],device const State* begun [[buffer(3)]],device const uint* corners [[buffer(6)]],device const Grain* grains [[buffer(7)]],
                            device float4* sweeps [[buffer(9)]],ID) {
  if(id>=w.count.z) return;
  float3 low=float3(FAR),high=-low,slow=low,fast=-low;
  for(uint k=0;k<18;k++) {
    uint c=corners[18*id+k];
    if(c==NONE) break;
    float3 x=placeOf(begun[c])+float3(now[c].d),v=float3(now[c].v);
    low=min(low,x); high=max(high,x);
    slow=min(slow,v); fast=max(fast,v);
  }
  uint cloth=grains[corners[18*id]].of>>20;
  sweeps[2*id]=float4(low,0);
  sweeps[2*id+1]=float4(high,float(cloth));
  widen(spans,SPAN*cloth,low,high);
  widen(spans,SPAN*cloth+6,slow,fast);
}
#define THINGS_ device const float4* s [[buffer(3)]],device const float4* dims [[buffer(5)]],device const uint4* tags [[buffer(6)]],device const float4* bounds [[buffer(7)]]
// How fast what is near each cloth goes, wherever on it: that fast the cloth may go too as soon as it is hit.
kernel void bodyClothFast(SHEETS,device const uint* spans [[buffer(1)]],device atomic_uint* to [[buffer(2)]],THINGS_,ID) {
  uint n=w.things.x,i=id;
  if(i>=n || tags[i].x==GROUP) return;
  bool isPlane=tags[i].x==PLANE;
  float3 v=0;
  float spin=0;
  if(!isPlane) { v=bounds[2*n+i].xyz/w.step.w; spin=length(s[3*n+ownerOf(i,n,s,dims)].xyz)*dims[n+i].w; }
  for(uint c=0;c<w.count.w;c++) if(reaches(roomOfCloth(w,spans,c,false),i,n,isPlane,s,bounds)) widen(to,SPAN*c+12,v-spin,v+spin);
}
// The bodies that are near any cloth.
kernel void bodyClothSift(SHEETS,device const uint* spans [[buffer(2)]],THINGS_,device uint* found [[buffer(8)]],COUNTS,ID) {
  uint n=w.things.x,i=id;
  if(i>=n || tags[i].x==GROUP) return;
  bool isPlane=tags[i].x==PLANE;
  for(uint c=0;c<w.count.w;c++) if(reaches(roomOfCloth(w,spans,c,true),i,n,isPlane,s,bounds)) { found[atomic_fetch_add_explicit(tally+THINGS_NOW,1,RELAXED)]=i; return; }
}
kernel void bodyClothRoomOfThings(SHEETS,device uint* sizes [[buffer(3)]],CTL,TOLD,ID) {
  if(id>0) return;
  uint4 to=uint4(isHalted(ctl) ? 0 : (w.count.z*((tally[THINGS_NOW]+31)/32)+255)/256,1,1,0);
  for(uint k=0;k<4;k++) sizes[4*OF_THINGS+k]=to[k];
}
// What moves a body is lent once, however many patches and pins ask for it.
static void claim(device atomic_uint* tally,device atomic_uint* claimed,uint owner) {
  if(atomic_exchange_explicit(claimed+owner,1,RELAXED)==0) atomic_store_explicit(tally+TALLIES+atomic_fetch_add_explicit(tally+LENT_NOW,1,RELAXED),owner,RELAXED);
}
// And those near each patch.
kernel void bodyClothThings(SHEETS,device const Fabric* fabrics [[buffer(1)]],device const uint* spans [[buffer(2)]],THINGS_,device const uint* found [[buffer(8)]],device const float4* sweeps [[buffer(9)]],device atomic_uint* claimed [[buffer(10)]],COUNTS,
                            device atomic_uint* counts [[buffer(12)]],device uint* nears [[buffer(13)]],ID) {
  uint count=w.count.z,n=w.things.x,p=id%count,from=id/count*32,end=min(from+32,atomic_load_explicit(tally+THINGS_NOW,RELAXED));
  if(end<=from) return;
  float4 low=sweeps[2*p],high=sweeps[2*p+1];
  uint cloth=uint(high.w);
  Room r=swept(w,spans,cloth,true,low.xyz,high.xyz);
  uint4 g=fabrics[cloth].groups;
  for(uint k=from;k<end;k++) {
    uint i=found[k];
    if((g.x&tags[i].w)==0 || (tags[i].z&g.y)==0 || !reaches(r,i,n,tags[i].x==PLANE,s,bounds)) continue;
    uint at=atomic_fetch_add_explicit(counts+p,1,RELAXED);
    if(at<w.room.w) nears[w.room.w*p+at]=i;
    claim(tally,claimed,ownerOf(i,n,s,dims));
  }
}
kernel void bodyClothHold(SHEETS,device const Pin* pins [[buffer(1)]],device const float4* s [[buffer(3)]],device const float4* dims [[buffer(5)]],device atomic_uint* claimed [[buffer(10)]],COUNTS,ID) {
  if(id<w.things.y) claim(tally,claimed,ownerOf(pins[id].body,w.things.x,s,dims));
}
// In the order of their numbers, whichever thread found them first; the end is marked. Behind the lists of all patches stands how much farther than its way a point may come in a small step: what pulls
// at it may make it as fast as anything there is.
kernel void bodyClothSort(SHEETS,device const uint* spans [[buffer(2)]],device uint* sizes [[buffer(3)]],CTL,device const float4* sweeps [[buffer(9)]],TOLD,device uint* counts [[buffer(12)]],device uint* nears [[buffer(13)]],ID) {
  if(id==0) { uint4 to=uint4(isHalted(ctl) ? 0 : (tally[LENT_NOW]+63)/64,1,1,0); for(uint k=0;k<4;k++) sizes[4*OF_LENT+k]=to[k]; }
  if(id>=w.count.z) return;
  uint many=counts[id],at=w.room.w*id;
  if(many>w.room.w) {
    if(!isHalted(ctl)) { atomic_fetch_max_explicit(ctl+THINGS,many,RELAXED); atomic_fetch_or_explicit(ctl+HALT,MORE_THINGS,RELAXED); }
    many=0;
  }
  if(many<w.room.w) nears[at+many]=NONE;
  if(many>0) {
    Room fast=fastOf(spans,uint(sweeps[2*id+1].w),true);
    nears[w.room.w*w.count.z+id]=as_type<uint>(0.5f*NEAR+min(w.step.y*distance(fast.low,fast.high),0.05f));
  }
  for(uint k=1;k<many;k++) {
    uint x=nears[at+k],to=k;
    while(to>0 && nears[at+to-1]>x) { nears[at+to]=nears[at+to-1]; to--; }
    nears[at+to]=x;
  }
}

// MARK: what is lent

// A body as the small step begins: how fast it was when the last one ended, and what else pulls and pushes at it as a steady pull. `light` is 1 over how hard it is to turn.
kernel void bodyClothLend(SHEETS,constant World& all [[buffer(1)]],device const float4* s [[buffer(2)]],device const float4* dims [[buffer(3)]],CTL,device const float4* base [[buffer(5)]],device const float4* given [[buffer(6)]],
                          device const float4* light [[buffer(7)]],TOLD,device Lent* lent [[buffer(14)]],device int* pushes [[buffer(15)]],ID) {
  if(id>=tally[LENT_NOW] || isHalted(ctl)) return;
  uint n=all.count.x,b=tally[TALLIES+id];
  float H=all.pull.w;
  Lent t;
  t.at=s[b]; t.turn=s[n+b];
  t.v=float4(s[2*n+b].xyz,0); t.spin=float4(s[3*n+b].xyz,0);
  t.light=0; t.went=0; t.turned=0; t.push=0; t.twist=0;
  if(t.at.w>0) {
    float3 v=base[b].xyz-H*all.pull.xyz,spin=base[n+b].xyz;
    if(all.pushes.x>0) {
      float share=1/float(all.pushes.z);
      v-=share*given[b].xyz;
      if(any(given[n+b].xyz!=0)) spin-=share*(turning(t.turn,dims[n+b].xyz)*given[n+b].xyz);
    }
    t.push=float4((t.v.xyz-v)/H,0);
    t.twist=float4((t.spin.xyz-spin)/H,0);
    t.v=float4(v,0);
    t.spin=float4(spin,0);
    float3 l=light[b].xyz;
    // The size of a body is how far from its middle its mass lies.
    t.light=float4(l,t.at.w/clamp(sqrt(t.at.w/max(min(l.x,min(l.y,l.z)),1e-20f)),0.001f,1000.0f));
  }
  lent[b]=t;
  for(uint k=0;k<8;k++) pushes[8*b+k]=0;
}
// Where a small step is cut in parts, each begins where the last one ended.
kernel void bodyClothGo(SHEETS,TOLD,device Lent* lent [[buffer(14)]],device int* pushes [[buffer(15)]],ID) {
  if(id>=tally[LENT_NOW]) return;
  uint b=tally[TALLIES+id];
  lent[b].at.xyz+=lent[b].went.xyz;
  lent[b].turn=turned(lent[b].turn,lent[b].turned.xyz);
  lent[b].went.xyz=0;
  lent[b].turned=0;
  pushes[8*b+3]=0;
  pushes[8*b+7]=0;
}
// A fine step of what is lent.
kernel void bodyClothBody(SHEETS,TOLD,device Lent* lent [[buffer(14)]],device int* pushes [[buffer(15)]],ID) {
  if(id>=tally[LENT_NOW]) return;
  uint b=tally[TALLIES+id];
  // What joints hold goes on by these (Weave.metal).
  if(lent[b].twist.w!=0) return;
  float h=w.step.x;
  Lent t=lent[b];
  if(t.at.w>0) {
    int3 a=int3(pushes[8*b],pushes[8*b+1],pushes[8*b+2]),c=int3(pushes[8*b+4],pushes[8*b+5],pushes[8*b+6]);
    if(any(a!=int3(0)) || any(c!=int3(0))) {
      t.v.xyz+=float3(a)*w.unit.y;
      t.spin.xyz+=turn(t.turn,t.light.xyz*turn(back(t.turn),float3(c)*(w.unit.y/t.light.w)));
      t.went.w=1;
      for(uint k=0;k<3;k++) { pushes[8*b+k]=0; pushes[8*b+4+k]=0; }
    }
    t.v.xyz+=h*t.push.xyz;
    t.spin.xyz+=h*t.twist.xyz;
  }
  t.went.xyz+=h*t.v.xyz;
  t.turned.xyz+=h*t.spin.xyz;
  lent[b]=t;
}
// A point that a loose body holds goes where that went.
kernel void bodyClothPin(SHEETS,device Fine* next [[buffer(3)]],device const Grain* grains [[buffer(7)]],device const Touch* touches [[buffer(13)]],device const Lent* lent [[buffer(14)]],ID) {
  if(id>=w.things.y) return;
  uint i=grains[w.count.x+id].of;
  Touch t=touches[4*i];
  Lent b=lent[t.what&0xffff];
  float3 arm=float3(t.arm),went=swung(b.turned.xyz,arm);
  Fine f;
  f.d=packed_float3(b.went.xyz+went);
  f.v=packed_float3(b.v.xyz+cross(b.spin.xyz,arm+went));
  next[i]=f;
}
// What the cloth did to it. It has yet to go on for this small step by how fast it is now: so it is put back by as much. What the cloth did not touch stays as it is.
kernel void bodyClothReturn(SHEETS,constant World& all [[buffer(1)]],device float4* s [[buffer(2)]],CTL,device float4* base [[buffer(5)]],TOLD,device const Lent* lent [[buffer(14)]],ID) {
  if(id>=tally[LENT_NOW] || isHalted(ctl)) return;
  uint n=all.count.x,b=tally[TALLIES+id];
  if(lent[b].twist.w!=0) return;
  Lent t=lent[b];
  if(t.at.w<=0 || t.went.w==0) return;
  float H=all.pull.w;
  float3 v=t.v.xyz,spin=t.spin.xyz;
  base[b].xyz+=v-s[2*n+b].xyz;
  base[n+b].xyz+=spin-s[3*n+b].xyz;
  s[b].xyz=t.at.xyz+(t.went.xyz-H*v);
  s[n+b]=turned(turned(t.turn,t.turned.xyz),-H*spin);
  s[2*n+b].xyz=v;
  s[3*n+b].xyz=spin;
}

// MARK: where a point touches them

// Takes on how far each point went. What a body holds is exactly where that has it.
//
// A corner of something heavy may lie on a single point that weighs next to nothing. In a fine step its load would make that faster by metres in a second, and what holds it could not be stiff enough: it would
// sink in by millimetres and tremble there. So a point that carries much is as heavy as it takes to hold that, and stays so for a while: it only moves more slowly for it, its weight stays what it is.
kernel void bodyClothBegin(SHEETS,device const Pin* pins [[buffer(1)]],device Fine* now [[buffer(2)]],device State* begun [[buffer(3)]],device const float4* s [[buffer(5)]],device const float4* dims [[buffer(6)]],device const Grain* grains [[buffer(7)]],
                           device Grain* heavy [[buffer(9)]],device uint2* marks [[buffer(10)]],device Touch* touches [[buffer(13)]],device const Lent* lent [[buffer(14)]],ID) {
  if(id>=w.count.x+w.things.y) return;
  Grain g=grains[id];
  if(id>=w.count.x) { heavy[id]=g; return; }
  uint ever=everOf(marks[id].x);
  marks[id].x=ever<<1&14|ever<<28;
  if(g.mass>0) { uint times=heavyOf(ever); g.mass/=halved(times); g.first|=times<<28; }
  heavy[id]=g;
  State me=begun[id];
  Fine f=now[id];
  uint pin=g.many>>12;
  if(pin>0) {
    Pin p=pins[pin-1];
    uint n=w.things.x,i=p.body,o=ownerOf(i,n,s,dims);
    float3 arm=float3(p.arm);
    if(o!=i) arm=dims[2*n+i].xyz+turn(dims[3*n+i],arm);
    Lent b=lent[o];
    arm=turn(b.turn,arm);
    Touch t;
    t.way=packed_float3(float3(0)); t.gap=0; t.arm=packed_float3(arm); t.what=o;
    touches[4*id]=t;
    State none_;
    none_.at=packed_float3(float3(0)); none_.v=none_.at;
    none_.low=uint(MIDDLE)|uint(MIDDLE)<<20;
    none_.high=uint(MIDDLE)>>12|uint(MIDDLE)<<8;
    f.v=packed_float3(b.v.xyz+cross(b.spin.xyz,arm));
    begun[id]=gone(none_,b.at.xyz+arm,float3(f.v));
  } else begun[id]=gone(me,float3(f.d),float3(f.v));
  f.d=packed_float3(float3(0));
  now[id]=f;
}

// The ways out of a thing at a point that comes along its way, in the axes of the thing: how far it is from it along each as the small step begins, and where on the thing it comes to.
struct Ways { float4 out[4]; float3 to[4]; uint count; };
static void add(thread Ways& all,float3 n,float gap,float3 to) {
  uint k=0;
  while(k<all.count && dot(all.out[k].xyz,n)<0.99f) k++;
  if(k<all.count) { if(gap>=all.out[k].w) return; }
  else if(k<4) all.count++;
  else { k=0; for(uint i=1;i<4;i++) if(all.out[i].w>all.out[k].w) k=i; if(gap>=all.out[k].w) return; }
  all.out[k]=float4(n,gap);
  all.to[k]=to;
}
// What has distances. It goes on by them until it touches: then a fast point does not go through either. One that passes by is held off from where it is nearest.
static void byDistance(thread const Shape& b,float3 p,float3 goes,float r,float more,thread Ways& all) {
  float4 d=away(b,p);
  float gap=d.w-r,fast=length(goes),time=0,at=0;
  if(gap>1.1f*fast+more) return;
  float4 best=float4(d.xyz,gap);
  for(uint k=0;k<10 && gap>0.0001f && fast>1e-6f;k++) {
    // Far from a surface its distances are up to 5% too long.
    time+=max(0.94f*gap,0.0002f)/fast;
    bool isEnd=time>=1;
    if(isEnd) time=1;
    d=away(b,p+goes*time);
    gap=d.w-r;
    if(gap<best.w) { best=float4(d.xyz,gap); at=time; }
    if(isEnd) break;
  }
  if(best.w>more) return;
  float3 n=best.xyz;
  add(all,n,best.w-dot(n,goes)*at,p+goes*at-n*(best.w+r));
}
// What is met as it is, by its triangles. An edge or a corner only pushes in ways between those of the triangles that meet there: so what slides over many of them does not catch on the edges between them.
static void byTriangles(device const float4* g,float3 p,float3 goes,float r,float more,thread Ways& all) {
  uint boxes=as_type<uint>(g[0].x);
  bool isClosed=as_type<uint>(g[0].z)!=0;
  float wide=r+max(more,0.005f);
  float3 low=min(p,p+goes)-wide,high=max(p,p+goes)+wide;
  float nearest=FAR,deep=FAR;    // how near the nearest is from outside; and that of those that it is behind
  float3 out=0,there=0;
  for(uint at=0;at<boxes;) {
    float4 l=g[1+2*at],h=g[2+2*at];
    if(any(l.xyz>high) || any(h.xyz<low)) { at=as_type<uint>(l.w); continue; }
    at++;
    uint leaf=as_type<uint>(h.w),count=leaf&7;
    for(uint k=0;k<count;k++) {
      uint t=1+2*boxes+4*((leaf>>3)+k);
      float3 a=g[t].xyz,u=g[t+1].xyz-a,v=g[t+2].xyz-a,N=cross(u,v);
      float size=length(N);
      if(size<1e-14f) continue;
      float3 looks=N/size,n=looks;
      float from=dot(n,p-a);
      bool isBehind=from<0;
      if(isBehind) {
        if(isClosed) {
          float3 s=nearestOn(p-a,u,v),c=a+s.y*u+s.z*v;
          if(-from<min(deep,wide) && distance(p-n*from,c)<1e-5f) { deep=-from; out=n; there=c; }
          continue;
        }
        n=-n; from=-from;
      }
      float comes=-dot(n,goes),time=from>r && comes>0 ? min((from-r)/comes,1.0f) : 0.0f;
      float3 q=p+goes*time,s=nearestOn(q-a,u,v),c=a+s.y*u+s.z*v,way=q-c;
      float far=length(way);
      if(far-r>more) continue;
      nearest=min(nearest,far);
      way=far>1e-7f ? way/far : n;
      if(dot(way,n)>0.9999f) { add(all,n,from-r,c); continue; }
      // Beside it: which edge or corner is it?
      uint zeros=(s.x<=0 ? 1u : 0u)+(s.y<=0 ? 1u : 0u)+(s.z<=0 ? 1u : 0u);
      if(zeros==0) { add(all,n,from-r,c); continue; }
      uint4 more_=as_type<uint4>(g[t+3]);
      if(zeros==1) {
        uint e=s.z<=0 ? 0 : s.x<=0 ? 1 : 2;
        float3 E=e==0 ? u : e==1 ? v-u : -v,side=normalize(cross(E,looks)),next=opened(as_type<uint>(g[t+e].w));
        if(isBehind && !(more_.w>>e&1)) next=-next;
        if(dot(next,side)<0.002f) continue;
        float2 own=float2(dot(way,n),dot(way,side)),other=float2(dot(next,n),dot(next,side));
        if(own.y<=-0.005f || turned2(own,other)<=-0.005f || (own.x<=0 && other.x>=0)) continue;
      } else {
        uint list=more_[s.x>0 ? 0 : s.y>0 ? 1 : 2],first=list>>4,rows=list&15;
        bool leads=false;
        for(uint i=0;i<rows && !leads;i++) { uint4 ways=as_type<uint4>(g[first+i]); for(uint j=0;j<4;j++) if(dot(opened(ways[j]),way)>0.005f) leads=true; }
        if(leads) continue;
      }
      add(all,way,dot(way,p-c)-r,c);
    }
  }
  // It is in it: out by the nearest side.
  if(deep<nearest) add(all,out,-deep-r,there);
}
// Where a point would touch things in this small step: up to four planes that hold it off, the nearest.
kernel void bodyClothTouch(SHEETS,constant Fabric* fabrics [[buffer(1)]],device const State* begun [[buffer(3)]],device const float4* s [[buffer(4)]],device const float4* dims [[buffer(5)]],device const uint4* tags [[buffer(6)]],
                           device const Grain* grains [[buffer(7)]],device const float4* geometry [[buffer(8)]],device uint2* marks [[buffer(10)]],device const uint* nears [[buffer(12)]],device Touch* touches [[buffer(13)]],
                           device const Lent* lent [[buffer(14)]],device atomic_int* pushes [[buffer(15)]],ID) {
  if(id>=w.count.x) return;
  Grain g=grains[id];
  // Where a body holds its edges and triangles between the points is known already.
  float off=max(SOON,offOf(marks[id].x));
  uint found=0;
  if(g.mass>0) {
    uint n=w.things.x,p=g.of&0xfffffu,cloth=g.of>>20;
    State me=begun[id];
    float3 v=float3(me.v),place=float3(coarseOf(me.low,me.high))/CELL;
    float H=w.step.y,thick=fabrics[cloth].thick,grip=fabrics[cloth].grip;
    float more=as_type<float>(nears[w.room.w*w.count.z+p]);
    Touch made[4];
    float till[4];
    for(uint k=0;k<w.room.w;k++) {
      uint i=nears[w.room.w*p+k];
      if(i==NONE) break;
      uint o=ownerOf(i,n,s,dims);
      Lent b=lent[o];
      float3 arm=(place-b.at.xyz)+float3(me.at),lies=0;    // from the middle of what moves it, and where it lies in that
      float4 q=b.turn;
      if(o!=i) { lies=turn(q,dims[2*n+i].xyz); q=times(q,dims[3*n+i]); }
      Shape shape=shapeOf(i,n,s,dims,tags,geometry);
      float3 comes=(v-b.v.xyz-cross(b.spin.xyz,arm))*H,at=turn(back(q),arm-lies),goes=turn(back(q),comes);
      Ways all;
      all.count=0;
      if(shape.kind==MESH) byTriangles(shape.data,at,goes,thick,more,all); else byDistance(shape,at,goes,thick,more,all);
      bool touches_=false;
      for(uint a=0;a<all.count;a++) {
        float3 way=turn(q,all.out[a].xyz);
        float gap=all.out[a].w,nears_=max(0.0f,-dot(way,comes)),end=gap-nears_;
        if(end<0.5f*NEAR) { touches_=true; off=max(off,SOON+1.5f*nears_); }
        uint to=found;
        if(found<4) found++;
        else { to=0; for(uint j=1;j<4;j++) if(till[j]>till[to]) to=j; if(end>=till[to]) continue; }
        till[to]=end;
        made[to].way=packed_float3(way);
        made[to].gap=gap;
        made[to].arm=packed_float3(lies+turn(q,all.to[a]));
        made[to].what=o|as_type<uint>(half2(float2(0,sqrt(grip*s[2*n+i].w))));
      }
      if(touches_ && b.at.w>0) atomic_fetch_add_explicit(pushes+8*o+3,1,RELAXED);
    }
    for(uint k=0;k<found;k++) touches[4*id+k]=made[k];
    for(uint k=found;k<4;k++) touches[4*id+k].what=NONE;
  }
  marks[id].x=(found>0 ? 1u : 0u)|uint(ceil(min(off,1.0f)/OFF))<<8|(marks[id].x&0xf0000000u);
}
