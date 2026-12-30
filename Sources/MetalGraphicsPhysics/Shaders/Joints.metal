#include "Bodies.h"
using namespace bodies;
// Joints between bodies, one after the other: those of a colour share no body, so they are solved side by side. As contacts they are soft: a part of what is wrong goes in each small step.
//
// A joint is six rows of four numbers: its two bodies, its kind and whether they touch; where it is on the first, with its length; where on the second, with the greatest push of its motor;
// its axis on the first, with the motor's speed; how the first was turned as seen from the second; and its limits. What it pushed with in the last small step: three numbers for the point
// with that of the motor or limit, and three for the turning.

constant uint POINT=0, DISTANCE=1, HINGE=2, SLIDER=4;   // and 3, what is fixed

static void twist(thread Mover& a,thread Mover& b,float3 t) { a.w+=a.turns*t; b.w-=b.turns*t; }
// 1 over a matrix that is the same across.
static float3x3 inverseOf(float3x3 m) {
  float3 x=cross(m[1],m[2]),y=cross(m[2],m[0]),z=cross(m[0],m[1]);
  return float3x3(x,y,z)*(1/max(dot(m[0],x),1e-24f));
}
static float3 answer(thread const Mover& a,thread const Mover& b,float3 ra,float3 rb,float3 f) {
  return f*(a.m+b.m)+cross(a.turns*cross(ra,f),ra)+cross(b.turns*cross(rb,f),rb);
}
// What a joint pushed turns with the bodies, so it is given once more in every small step (AGAIN) where they are by then, and is no part of what `bodyPull` repeats. Else a pendulum would
// swing higher every time.
static void settle(thread const Mover& b,float3 v,float3 spin,uint i,uint n,device float4* s,device float4* base) {
  if(b.m<=0) return;
  leave(b,i,n,s);
  base[i].xyz+=b.v-v;
  base[n+i].xyz+=b.w-spin;
}
// How much is wrong by now, in metres and radians.
static float joint(constant World& w,device float4* s,device const float4* dims,device const float4* j,device float4* base,device float4* pulls,uint how) {
  uint n=w.count.x,i=uint(j[0].x),k=uint(j[0].y),kind=uint(j[0].z);
  float h=w.pull.w,rate=how==APART ? w.loose.x : 0.0f,share=how==APART ? w.loose.y : 1.0f,keep=how==APART ? w.loose.z : 0.0f,most=w.loose.w;
  float4 qa=s[n+i],qb=s[n+k];
  float3 ra=turn(qa,j[1].xyz),rb=turn(qb,j[2].xyz),d=(s[i].xyz-s[k].xyz)+(ra-rb),z=turn(qa,j[3].xyz),x=beside(z),y=cross(z,x);
  Mover a=moverOf(i,n,s,dims),b=moverOf(k,n,s,dims);
  float3 va=a.v,wa=a.w,vb=b.v,wb=b.w,f=pulls[0].xyz,t=pulls[1].xyz;
  float motor=pulls[0].w,wrong=0;
  if(kind==DISTANCE) {
    float3 u=unit(d,float3(0,1,0));
    float e=length(d)-j[1].w;
    if(how==AGAIN) push(a,b,ra,rb,f.x*u);
    else {
      float more=-share*(dot(u,speedAt(a,b,ra,rb))+clamp(rate*e,-most,most))/gives(a,b,ra,rb,u)-keep*f.x;
      push(a,b,ra,rb,more*u);
      f.x+=more;
    }
    wrong=abs(e);
  } else {
    // How the first is turned beside how it should be, and around the axis.
    float4 off=between(qa,times(qb,j[4]));
    float3 lean=2*off.xyz;
    if(kind==HINGE) {
      float4 about=float4(z*dot(off.xyz,z),off.w);
      if(length(about)>1e-7f) lean=2*times(back(normalize(about)),off).xyz;
      lean-=z*dot(z,lean);
    }
    float now=kind==HINGE ? 2*atan2(dot(off.xyz,z),off.w) : kind==SLIDER ? dot(d,z) : 0.0f;
    float beyond=kind==HINGE || kind==SLIDER ? now-clamp(now,j[5].x,j[5].y) : 0.0f,cap=j[2].w*h;
    float low=beyond<0 ? 0.0f : beyond>0 ? -FAR : -cap,high=beyond>0 ? 0.0f : beyond<0 ? FAR : cap;
    motor=clamp(motor,low,high);
    wrong=max(kind==SLIDER ? max(abs(dot(d,x)),abs(dot(d,y))) : length(d),max(kind==POINT ? 0.0f : length(lean),abs(beyond)));
    if(how==AGAIN) {
      if(kind==SLIDER) push(a,b,ra,rb,f.x*x+f.y*y+motor*z); else push(a,b,ra,rb,f);
      if(kind==HINGE) t-=z*dot(z,t);
      if(kind!=POINT) twist(a,b,t);
      if(kind==HINGE) twist(a,b,motor*z);
    } else if(kind==SLIDER) {
      float3 more=-share*(inverseOf(a.turns+b.turns)*(a.w-b.w+clamp(rate*lean,-most,most)))-keep*t;
      twist(a,b,more);
      t+=more;
      for(uint c=0;c<2;c++) {
        float3 u=c==0 ? x : y;
        float one=-share*(dot(u,speedAt(a,b,ra,rb))+clamp(rate*dot(d,u),-most,most))/gives(a,b,ra,rb,u)-keep*f[c];
        push(a,b,ra,rb,one*u);
        f[c]+=one;
      }
      float goal=beyond==0 ? j[3].w : -clamp(rate*beyond,-most,most);
      float to=clamp(motor+(goal-dot(z,speedAt(a,b,ra,rb)))/gives(a,b,ra,rb,z),low,high);
      push(a,b,ra,rb,(to-motor)*z);
      motor=to;
    } else {
      float3x3 at;
      for(uint c=0;c<3;c++) at[c]=answer(a,b,ra,rb,float3(c==0,c==1,c==2));
      at=inverseOf(at);
      float3 more=-share*(at*(speedAt(a,b,ra,rb)+clamp(rate*d,-most,most)))-keep*f;
      push(a,b,ra,rb,more);
      f+=more;
      if(kind!=POINT) {
        // To turn them against each other would move the point: so the point holds against it at once, and all of it is solved in one go.
        float3x3 moves,turns=a.turns+b.turns;
        for(uint c=0;c<3;c++) moves[c]=cross(a.turns[c],ra)+cross(b.turns[c],rb);
        float3x3 left=turns-transpose(moves)*(at*moves);
        float3 goal=-share*(a.w-b.w+clamp(rate*lean,-most,most)),turnsBy;
        if(kind==HINGE) {
          float xx=dot(x,left*x),xy=dot(x,left*y),yy=dot(y,left*y),gx=dot(x,goal),gy=dot(y,goal);
          turnsBy=((yy*gx-xy*gy)*x+(xx*gy-xy*gx)*y)/max(xx*yy-xy*xy,1e-20f)-keep*(t-z*dot(z,t));
        } else turnsBy=inverseOf(left)*goal-keep*t;
        float3 holds=-(at*(moves*turnsBy));
        twist(a,b,turnsBy);
        push(a,b,ra,rb,holds);
        t+=turnsBy;
        f+=holds;
        if(kind==HINGE) {
          float3 along=moves*z,against=-(at*along);
          float gain=max(dot(z,turns*z)+dot(along,against),1e-9f),aim=beyond==0 ? j[3].w : -clamp(rate*beyond,-most,most);
          float to=clamp(motor+(aim-dot(z,a.w-b.w))/gain,low,high),more_=to-motor;
          twist(a,b,more_*z);
          push(a,b,ra,rb,more_*against);
          f+=more_*against;
          motor=to;
        }
      }
    }
  }
  settle(a,va,wa,i,n,s,base);
  settle(b,vb,wb,k,n,s,base);
  pulls[0]=float4(f,motor);
  pulls[1]=float4(t,0);
  return wrong;
}

kernel void bodyJointStart(constant World& w [[buffer(0)]],device atomic_uint* ctl [[buffer(5)]],device const float4* before [[buffer(9)]],device float4* pulls [[buffer(12)]],
  uint id [[thread_position_in_grid]]) {
  if(!isHalted(ctl)) pulls[id]=before[id];
}
// pass: the first joint of this colour, how it is solved, and whether to tell what is wrong.
kernel void bodyJoint(constant World& w [[buffer(0)]],device float4* s [[buffer(1)]],device const float4* dims [[buffer(2)]],constant uint4& pass [[buffer(4)]],
  device atomic_uint* ctl [[buffer(5)]],device const float4* joints [[buffer(6)]],device float4* base [[buffer(8)]],device float4* pulls [[buffer(12)]],uint id [[thread_position_in_grid]]) {
  if(isHalted(ctl)) return;
  uint k=pass.x+id;
  float wrong=joint(w,s,dims,joints+6*k,base,pulls+2*k,pass.y);
  if(pass.z!=0 && wrong>0) atomic_fetch_max_explicit(ctl+ERROR,as_type<uint>(wrong),memory_order_relaxed);
}
