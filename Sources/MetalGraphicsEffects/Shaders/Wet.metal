#include "Water.h"
// Where water is in the air of a fire. What it does there is in `burn` of Air.metal and in Skin.metal.
namespace air {
// Each particle is shared out among the eight cells around it, in whole numbers, so that it does not matter in which order they are added up.
kernel void wetAir(constant Step& u [[buffer(0)]],device const water::Packed* drops [[buffer(1)]],constant Wet& w [[buffer(7)]],device atomic_int* wet [[buffer(8)]],uint i [[thread_position_in_grid]]) {
  water::Packed d=drops[i];
  if(water::isGone(d)) return;
  float3 q=((w.box.xyz-u.box.xyz+w.box.w*water::placeOf(d))/u.box.w-float3(w.low.xyz))/float(w.cells.w)-0.5f;
  int3 c=int3(floor(q));
  float3 f=q-float3(c);
  for(int k=0;k<8;k++) {
    int3 o=int3(k&1,(k>>1)&1,k>>2), to=c+o;
    if(any(to<0) || any(to>=w.cells.xyz)) continue;
    float part=(o.x ? f.x : 1-f.x)*(o.y ? f.y : 1-f.y)*(o.z ? f.z : 1-f.z);
    atomic_fetch_add_explicit(&wet[4*(to.x+w.cells.x*(to.y+w.cells.y*to.z))],int(part*w.each.x*DROPS+0.5f),memory_order_relaxed);
  }
}
// The most water within 5 cm to the sides and 10 above, one axis after the other: `way.x` is the axis, `way.y` the number to read and `way.z` the one to write.
kernel void runWet(constant Wet& w [[buffer(7)]],device int* wet [[buffer(8)]],constant int4& way [[buffer(9)]],uint3 g [[thread_position_in_grid]]) {
  int3 c=int3(g);
  int4 stride=int4(4,4*w.cells.x,4*w.cells.x*w.cells.y,0);
  int at=c.x*stride.x+c.y*stride.y+c.z*stride.z, most=0, side=clamp(int(w.each.y+0.5f),1,8), low=way.x==1 ? 0 : -side, high=way.x==1 ? 2*side : side;
  for(int k=max(low,-c[way.x]);k<=min(high,w.cells[way.x]-1-c[way.x]);k++) most=max(most,wet[at+k*stride[way.x]+way.y]);
  wet[at+way.z]=most;
}
}
