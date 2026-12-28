#pragma once
#include <metal_stdlib>
#include <metal_raytracing>
#include "HairFibre.h"
using namespace metal;
using namespace metal::raytracing;

// Hair in the path tracer. Each set of hairs is one structure of round Catmull-Rom curves, on an instance with a
// mask of its own: only the rays that ask for hair meet it.
namespace studio {
// Set for a scene with hair, in the path tracer.
constant bool HAIRY [[function_constant(4)]];
// What rays meet: things, hair and falling drops, or things and hair.
constant uint SOLID = 1, FINE = 4, FIRM = 3;
constant uint HAIR_BOUNCES = 32;

// Hair `i` has `stride` points from `i*stride` on: one before its root, those it goes through, one after its tip.
// `melanin.w` is how much hairs differ, `dye.w` the share of grey ones. look: x and y the roughness along and
// around, z the tilt of the scales in radians, w how much the place makes a hair thicker.
struct HairSet { float4x4 place; float4 melanin,dye,look; device const float4* points; uint stride,segments; };

// Where a ray meets a hair. `along`, `side` and `up` are its axes there, with the ray in the plane of the first two
// and `side` towards where it came from. `across` is -1 on one edge and 1 on the other.
struct Strand { float3 p,centre,along,side,up; float radius,across,at; uint set,hair; };

static float3 catmull(float3 a,float3 b,float3 c,float3 d,float t) {
 return b+0.5f*t*(c-a+t*(2*a-5*b+4*c-d+t*(3*(b-c)+d-a)));
}
static float3 catmullWay(float3 a,float3 b,float3 c,float3 d,float t) {
 return 0.5f*(c-a+t*(2*(2*a-5*b+4*c-d)+3*t*(3*(b-c)+d-a)));
}
static Strand strand(device const HairSet* sets,uint set,uint segment,float t,float3 o,float3 d) {
 device const HairSet& h=sets[set];
 Strand s;
 s.set=set; s.hair=segment/h.segments;
 uint part=segment%h.segments;
 device const float4* p=h.points+s.hair*h.stride+part;
 // Worked out from the hair's own point, or its thickness would drown in the distance from the origin.
 float3 a=p[0].xyz-p[1].xyz, c=p[2].xyz-p[1].xyz, e=p[3].xyz-p[1].xyz;
 float3x3 turn=float3x3(h.place[0].xyz,h.place[1].xyz,h.place[2].xyz);
 s.centre=(h.place*float4(p[1].xyz,1)).xyz+turn*catmull(a,0,c,e,t);
 float3 way=turn*catmullWay(a,0,c,e,t);
 if(length_squared(way)<1e-20f) way=turn*c;
 s.along=normalize(way);
 float3 back=-d-s.along*dot(s.along,-d);
 s.side=length_squared(back)>1e-10f ? normalize(back) : normalize(cross(s.along,abs(s.along.y)<0.9f ? float3(0,1,0) : float3(1,0,0)));
 s.up=cross(s.along,s.side);
 s.radius=max(catmull(p[0].w,p[1].w,p[2].w,p[3].w,t).x*h.look.w,1e-7f);
 float off=clamp(dot(o-s.centre,s.up)/s.radius,-1.f,1.f);
 s.across=-off;
 s.p=s.centre+s.radius*(off*s.up+sqrt(1-off*off)*s.side);
 s.at=(float(part)+t)/float(h.segments);
 return s;
}
static float3 inward(Strand s,float3 d) { return float3(dot(d,s.along),dot(d,s.side),dot(d,s.up)); }
static float3 outward(Strand s,float3 d) { return normalize(d.x*s.along+d.y*s.side+d.z*s.up); }
// Where light leaves a hair towards `d`: outside of it, so that it does not meet the same hair at once.
static float3 leaving(Strand s,float3 d) {
 float3 n=d-s.along*dot(s.along,d);
 n=length_squared(n)>1e-10f ? normalize(n) : s.side;
 return s.centre+n*(s.radius+max(2e-6f,1.5e-6f*max3(abs(s.centre.x),abs(s.centre.y),abs(s.centre.z))));
}

static uint hairHash(uint v) { v=(v^61u)^(v>>16u); v*=9u; v^=v>>4u; v*=0x27d4eb2du; return v^(v>>15u); }
static float hairChance(uint v) { return float(hairHash(v)>>8u)*(1.f/16777216.f); }
// The colour of one hair. They differ from one another, and some have none.
static float3 absorbs(device const HairSet& h,uint hair) {
 float a=hairChance(hair*3u+1u), b=hairChance(hair*3u+2u);
 float amount=exp(h.melanin.w*1.2f*(a+b-1));
 if(hairChance(hair*3u+3u)<h.dye.w) amount=0.02f;
 return h.melanin.rgb*amount+h.dye.rgb;
}
static fibre::Fibre fibreOf(device const HairSet* sets,Strand s) {
 device const HairSet& h=sets[s.set];
 return fibre::make(absorbs(h,s.hair),s.across,h.look.x,h.look.y,h.look.z,1.55f);
}

using HairRay = intersector<triangle_data,curve_data,instancing>;
static HairRay hairRay() {
 HairRay q;
 q.assume_geometry_type(geometry_type::triangle|geometry_type::curve);
 q.assume_curve_type(curve_type::round);
 q.assume_curve_basis(curve_basis::catmull_rom);
 q.assume_curve_control_point_count(4);
 return q;
}
// Anything that stands between a point and a light, by its number among `parts`, or ~0.
static uint between(instance_acceleration_structure scene,float3 o,float3 d,float near,float far) {
 if(HAIRY) {
  HairRay q=hairRay();
  q.accept_any_intersection(true);
  auto h=q.intersect(ray(o,d,near,far),scene,FIRM);
  return h.type==intersection_type::none ? ~0u : h.user_instance_id+h.geometry_id;
 }
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle); q.accept_any_intersection(true);
 auto h=q.intersect(ray(o,d,near,far),scene,FIRM);
 return h.type==intersection_type::none ? ~0u : h.user_instance_id+h.geometry_id;
}
// Whether anything stands between a point and a light.
static bool shadowed(instance_acceleration_structure scene,float3 o,float3 d,float near,float far) {
 if(HAIRY) {
  HairRay q=hairRay();
  q.accept_any_intersection(true);
  return q.intersect(ray(o,d,near,far),scene,FIRM).type!=intersection_type::none;
 }
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle); q.accept_any_intersection(true);
 return q.intersect(ray(o,d,near,far),scene,FIRM).type!=intersection_type::none;
}
}
