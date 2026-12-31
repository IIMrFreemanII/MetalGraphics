#include "Press.h"
using namespace bodies;
// What touches is pushed apart, in all scenes since there are ropes: a colour of rows at a time, and those of the last colour one after another. Scenes from before have kernels of their own (Bodies.metal), so that they stay as they
// were to the last bit.

#define WORLD constant World& w [[buffer(0)]]
#define STATE device float4* s [[buffer(1)]]
#define DIMS device const float4* dims [[buffer(2)]]
#define PASS constant uint4& pass [[buffer(4)]]
#define TOUCHING device Row* rows [[buffer(7)]],device const float4* before [[buffer(9)]],device const uint* sorted [[buffer(10)]],device const uint* bins [[buffer(11)]],device const Arms* arms [[buffer(15)]]
#define ID uint id [[thread_position_in_grid]]

kernel void bodyPressEnds(WORLD,STATE,DIMS,PASS,TOUCHING,ID) {
  if(id<bins[pass.x]) pressAll(w,s,before,dims,dims+w.count.x,rows,arms,sorted[bins[32+pass.x]+id],pass.y);
}
kernel void bodyPressEndsLast(WORLD,STATE,DIMS,PASS,TOUCHING,ID) {
  if(id>0) return;
  for(uint k=0;k<bins[LAST];k++) pressAll(w,s,before,dims,dims+w.count.x,rows,arms,sorted[bins[32+LAST]+k],pass.y);
}
