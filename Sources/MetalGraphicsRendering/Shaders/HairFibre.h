#pragma once
#include <metal_stdlib>
using namespace metal;

// Light and a single hair (Chiang, Bitterli, Tappan and Burley 2016), in the form pbrt-v4 publishes. A hair is a
// rough cylinder of glass with colour in it. Light is thrown back by its surface (p = 0), passes through it (1), is
// thrown back once inside (2), or leaves later (3). Each of the four spreads along the hair by `along` and, but for
// the last, around it by `around`.
//
// Directions are those of a hair whose x axis goes from the root to the tip. `across` is where the ray meets it, from
// -1 on one edge to 1 on the other. The results have the cosine in them that others multiply by.
namespace fibre {
struct Fibre {
  float3 absorb;
  float across, bend;
  float4 along;
  float around;
  // The sine and cosine of the tilt of the scales, of twice and of four times that.
  float3 sine, cosine;
};
struct Lobes { float3 a[4]; };

static float sq(float v) { return v*v; }
static float root(float v) { return sqrt(max(v,0.f)); }

static Fibre make(float3 absorb,float across,float roughness,float roughnessAround,float tilt,float bend) {
  Fibre f;
  f.absorb=absorb; f.across=clamp(across,-1.f,1.f); f.bend=bend;
  float m=roughness, n=roughnessAround;
  float v=sq(0.726f*m+0.812f*m*m+3.7f*pow(m,20.f));
  f.along=float4(v,0.25f*v,4*v,4*v);
  f.around=0.626657069f*(0.265f*n+1.194f*n*n+5.372f*pow(n,22.f));
  f.sine.x=sin(tilt); f.cosine.x=root(1-sq(f.sine.x));
  f.sine.y=2*f.cosine.x*f.sine.x; f.cosine.y=sq(f.cosine.x)-sq(f.sine.x);
  f.sine.z=2*f.cosine.y*f.sine.y; f.cosine.z=sq(f.cosine.y)-sq(f.sine.y);
  return f;
}

static float bessel(float x) {
  float sum=0, power=1, low=1;
  for(int i=0;i<10;i++) { sum+=power/low; power*=0.25f*x*x; low*=float((i+1)*(i+1)); }
  return sum;
}
static float logBessel(float x) {
  return x>12 ? x+0.5f*(-1.83787706f-log(x)+1/(8*x)) : log(bessel(x));
}
static float lengthwise(float sinIn,float cosIn,float sinOut,float cosOut,float v) {
  float a=cosIn*cosOut/v, b=sinIn*sinOut/v;
  return v<=0.1f ? exp(logBessel(a)-b-1/v+0.69314718f+log(1/(2*v))) : exp(-b)*bessel(a)/(sinh(1/v)*2*v);
}
static float logistic(float x,float s) { float e=exp(-abs(x)/s); return e/(s*sq(1+e)); }
static float logisticSum(float x,float s) { return 1/(1+exp(-x/s)); }
// The middle of a lobe around the hair, seen from where the light came.
static float middle(int p,float out,float in) { return 2*p*in-2*out+p*M_PI_F; }
static float sideways(float phi,int p,float s,float out,float in) {
  float d=phi-middle(p,out,in);
  d-=2*M_PI_F*round(d/(2*M_PI_F));
  return logistic(d,s)/(logisticSum(M_PI_F,s)-logisticSum(-M_PI_F,s));
}
// Light on glass, unpolarised, from outside.
static float mirrored(float c,float bend) {
  c=saturate(c);
  float t=root(1-(1-c*c)/(bend*bend));
  float a=(bend*c-t)/(bend*c+t), b=(c-bend*t)/(c+bend*t);
  return 0.5f*(a*a+b*b);
}
struct Way { float sinOut,cosOut,out,in; Lobes lobes; float4 chance; };
// What does not depend on where the light goes.
static Way enter(Fibre f,float3 wo) {
  Way w;
  w.sinOut=wo.x; w.cosOut=root(1-sq(wo.x)); w.out=asin(f.across);
  float cosInside=root(1-sq(w.sinOut/f.bend));
  float bent=root(sq(f.bend)-sq(w.sinOut))/max(w.cosOut,1e-6f);
  float s=clamp(f.across/bent,-1.f,1.f);
  w.in=asin(s);
  float3 left=exp(-f.absorb*(2*root(1-s*s)/cosInside));
  float r=mirrored(w.cosOut*root(1-sq(f.across)),f.bend);
  w.lobes.a[0]=r;
  w.lobes.a[1]=sq(1-r)*left;
  w.lobes.a[2]=w.lobes.a[1]*left*r;
  w.lobes.a[3]=w.lobes.a[2]*left*r/max(1-left*r,1e-6f);
  float4 grey;
  for(int p=0;p<4;p++) grey[p]=dot(w.lobes.a[p],float3(1.f/3));
  w.chance=grey/max(grey.x+grey.y+grey.z+grey.w,1e-12f);
  return w;
}
// The scales lean each lobe a little: towards the root for the first, away from it for the next.
static float2 leaning(Fibre f,Way w,int p) {
  if(p==0) return float2(w.sinOut*f.cosine.y-w.cosOut*f.sine.y,abs(w.cosOut*f.cosine.y+w.sinOut*f.sine.y));
  if(p==1) return float2(w.sinOut*f.cosine.x+w.cosOut*f.sine.x,abs(w.cosOut*f.cosine.x-w.sinOut*f.sine.x));
  if(p==2) return float2(w.sinOut*f.cosine.z+w.cosOut*f.sine.z,abs(w.cosOut*f.cosine.z-w.sinOut*f.sine.z));
  return float2(w.sinOut,w.cosOut);
}
// Where a direction points around the fibre. Straight along it that is anywhere, and atan2(0,0) is not a number here.
static float around(float3 v) { return abs(v.y)+abs(v.z)>0 ? atan2(v.z,v.y) : 0.f; }
// How much of the light from `wi` goes to `wo`, and how likely `scatter` is to pick it.
static float3 evaluate(Fibre f,Way w,float3 wo,float3 wi,thread float& pdf) {
  float sinIn=wi.x, cosIn=root(1-sq(wi.x)), phi=around(wi)-around(wo);
  float3 sum=0;
  pdf=0;
  for(int p=0;p<4;p++) {
    float2 o=leaning(f,w,p);
    float g=lengthwise(sinIn,cosIn,o.x,o.y,f.along[p])*(p<3 ? sideways(phi,p,f.around,w.out,w.in) : 0.159154943f);
    sum+=g*w.lobes.a[p];
    pdf+=g*w.chance[p];
  }
  return sum;
}
static float3 scatter(Fibre f,Way w,float3 wo,float pick,float2 u) {
  int p=0;
  while(p<3 && pick>=w.chance[p]) { pick-=w.chance[p]; p++; }
  pick=clamp(pick/max(w.chance[p],1e-9f),0.f,0.9999999f);
  float2 o=leaning(f,w,p);
  float v=f.along[p];
  float c=1+v*log(max(u.x,1e-5f)+(1-u.x)*exp(-2/v)), s=root(1-c*c);
  float sinIn=clamp(-c*o.x+s*cos(2*M_PI_F*u.y)*o.y,-1.f,1.f), cosIn=root(1-sinIn*sinIn);
  float turn;
  if(p<3) {
    float low=logisticSum(-M_PI_F,f.around), share=logisticSum(M_PI_F,f.around)-low;
    turn=middle(p,w.out,w.in)+clamp(-f.around*log(1/max(pick*share+low,1e-20f)-1),-M_PI_F,M_PI_F);
  } else turn=2*M_PI_F*pick;
  float phi=around(wo)+turn;
  return float3(sinIn,cosIn*cos(phi),cosIn*sin(phi));
}
}
