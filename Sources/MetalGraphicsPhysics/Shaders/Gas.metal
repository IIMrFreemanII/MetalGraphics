#include "Cloth.h"
using namespace metal;
using namespace cloths;
// The gas in a closed cloth (ClothGas.swift). All of its pressure, the air's outside too, times the room that it has stays the same. So how large that is has to be known in every fine step: what lies
// between each triangle and a point that stays, added up. It pushes a third of each triangle at each of its corners: this is just how the room grows when a corner moves, so what it takes from the
// cloth by its pressure it gives back, and all its pushes together are nothing.
//
// Threads work in lots of 32, a SIMD group each, that all have triangles of the same cloth.
constant float OUTSIDE=101325;      // how hard the air outside pushes, Pa
constant float RATES=1000;          // how fast it grows is counted in so many units a second
struct Gas { float amount,open,least,slows,unit,per,lift,rise,begins,soft,drag; uint first; };   // `GasInput.Gas`

#define SHEETS constant Sheets& w [[buffer(0)]]
#define NOW device const Fine* now [[buffer(2)]]
#define BEGUN device const State* begun [[buffer(3)]]
#define THREADS device const Thread* threads [[buffer(4)]],device const Side* laid [[buffer(5)]]
#define GASES device const Gas* gases [[buffer(6)]],device const uint4* parts [[buffer(7)]]
#define ID uint id [[thread_position_in_grid]]

// Both sides of a triangle as they are now.
static inline float3 across(Side s,Fine a,Fine b,Fine c,thread float3& e1,thread float3& e2) {
  e1=float3(s.e1)+(float3(b.d)-float3(a.d));
  e2=float3(s.e2)+(float3(c.d)-float3(a.d));
  return cross(e1,e2);
}
kernel void bodyGasStart(device uint* rooms [[buffer(8)]],ID) { rooms[id]=0; }
// How large each is, and how fast it grows, in whole numbers: so it does not matter who is first. The next one to be written begins at 0.
kernel void bodyGasMeasure(SHEETS,NOW,BEGUN,THREADS,GASES,device atomic_uint* rooms [[buffer(8)]],device atomic_uint* later [[buffer(9)]],ID) {
  uint4 part=parts[id>>5];
  uint k=id&31;
  int large=0,grows=0;
  if(k<part.z) {
    Gas g=gases[part.x];
    Thread r=threads[part.y+k];
    Fine a=now[r.who[0]],b=now[r.who[1]],c=now[r.who[2]];
    float3 e1,e2,N=across(laid[part.y+k],a,b,c,e1,e2)*g.per;
    large=int(round(dot(N,seen(begun[g.first],begun[r.who[0]])+float3(a.d))));
    grows=int(round(dot(N,float3(a.v)+float3(b.v)+float3(c.v))/RATES));
  }
  large=simd_sum(large);
  grows=simd_sum(grows);
  if(k!=0) return;
  atomic_fetch_add_explicit(rooms+2*part.x,uint(large),RELAXED);
  atomic_fetch_add_explicit(rooms+2*part.x+1,uint(grows),RELAXED);
  if(part.w!=0) {
    atomic_store_explicit(later+2*part.x,0,RELAXED);
    atomic_store_explicit(later+2*part.x+1,0,RELAXED);
  }
}
// What it does to the corners of each triangle: it lies in the mail behind what the threads of that do.
kernel void bodyGasPush(SHEETS,NOW,BEGUN,THREADS,GASES,device const int* rooms [[buffer(8)]],device packed_float3* mail [[buffer(10)]],ID) {
  uint4 part=parts[id>>5];
  uint k=id&31;
  if(k>=part.z) return;
  Gas g=gases[part.x];
  Thread r=threads[part.y+k];
  Fine a=now[r.who[0]],b=now[r.who[1]],c=now[r.who[2]];
  float3 e1,e2,N=across(laid[part.y+k],a,b,c,e1,e2);
  float p;
  if(g.amount>0) {
    float V=float(rooms[2*part.x])*g.unit,L=max(V,g.least);
    p=g.amount/L*(2-V/L)-OUTSIDE;
  } else p=g.open*exp(-g.soft*(1-saturate((w.pull.w-g.begins)*g.rise)));    // its valve is open
  // What makes it grow slowly, for that goes away as sound; and the air outside, which pushes less the higher it is: so what is lighter than that rises.
  p-=g.slows*float(rooms[2*part.x+1])*g.unit*RATES+g.lift*dot(w.pull.xyz,seen(begun[g.first],begun[r.who[0]])+float3(a.d)+(e1+e2)/3);
  float3 f=N*(p*g.per*g.unit);
  float slow=g.drag*length(N)/6;
  mail[r.mail[0]+1]=packed_float3(f-float3(a.v)*slow);
  mail[r.mail[1]+1]=packed_float3(f-float3(b.v)*slow);
  mail[r.mail[2]+1]=packed_float3(f-float3(c.v)*slow);
}
