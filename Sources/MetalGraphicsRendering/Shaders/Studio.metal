#include <metal_stdlib>
#include <metal_raytracing>
#include "Hair.h"
#include "Volume.h"
using namespace metal;
using namespace metal::raytracing;
namespace studio {
struct Vertex { float4 p,n; };
struct Batch { float4 sphere; uint4 span; };
struct SkinInput { Vertex rest; uint4 refs; float4 weight; uint destination; float bulge; };
static Vertex poseVertex(Vertex v, float4x4 m, float bulge) {
  float3x3 r = float3x3(m[0].xyz,m[1].xyz,m[2].xyz);
  v.p.xyz = r*(v.p.xyz+v.n.xyz*(bulge*m[3].w))+m[3].xyz+bulge*float3(m[0].w,m[1].w,m[2].w);
  v.n.xyz = r*v.n.xyz;
  return v;
}
// What is stretched, squeezed and pushed askew, and not only turned: its normal goes by the cofactor of the matrices together. `SkinWeight.squashed` stands in place of how much it bulges.
constant float SQUASHED=-1e9f;
static __attribute__((noinline)) Vertex poseSquashed(SkinInput s, device const float4x4* palette) {
  float4x4 m=float4x4(0);
  for(uint k=0;k<4;k++) if(s.weight[k]>0) {
    float4x4 one=palette[s.refs[k]];
    for(uint c=0;c<4;c++) m[c]+=one[c]*s.weight[k];
  }
  float3 a=m[0].xyz,b=m[1].xyz,c=m[2].xyz,n=s.rest.n.xyz,to=cross(b,c)*n.x+cross(c,a)*n.y+cross(a,b)*n.z;
  return {float4(a*s.rest.p.x+b*s.rest.p.y+c*s.rest.p.z+m[3].xyz,s.rest.p.w),float4(length_squared(to)>1e-20f ? normalize(to) : n,s.rest.n.w)};
}
kernel void poseSkin(uint i [[thread_position_in_grid]], device Vertex* out [[buffer(0)]],
                     device const SkinInput* bind [[buffer(1)]], device const float4x4* palette [[buffer(2)]]) {
  SkinInput s=bind[i];
  if(s.bulge<=SQUASHED) { out[s.destination]=poseSquashed(s,palette); return; }
  float3 p=0,n=0;
  for(uint k=0;k<4;k++) if(s.weight[k]>0){
    Vertex v=poseVertex(s.rest,palette[s.refs[k]],s.bulge);
    p+=s.weight[k]*v.p.xyz;
    n+=s.weight[k]*v.n.xyz;
  }
  out[s.destination]={float4(p,s.rest.p.w),float4(length_squared(n)>1e-10f ? normalize(n):s.rest.n.xyz,s.rest.n.w)};
}
// Actor zero uses poseSkin. All following palettes share its rest binding.
kernel void poseWalkers(uint i [[thread_position_in_grid]], device Vertex* out [[buffer(0)]],
    device const SkinInput* bind [[buffer(1)]],device const float4x4* palette [[buffer(2)]],
    constant uint4& range [[buffer(14)]]) {
  uint actor=1+i/range.y;
  SkinInput s=bind[range.x+i%range.y];
  Vertex v=poseVertex(s.rest,palette[s.refs.x+actor*range.w],0);
  v.n=float4(normalize(v.n.xyz),(float(actor%8)+0.5f)/8.f);
  out[s.destination+actor*range.y]=v;
}
kernel void poseBounds(uint i [[thread_position_in_grid]], device const Vertex* v [[buffer(0)]],
                       device const uint* groups [[buffer(3)]], device const uint* remap [[buffer(5)]],
                       device Batch* batches [[buffer(7)]]) {
  uint index=groups[i]; uint4 span=batches[index].span;
  float3 lo=float3(INFINITY),hi=-lo;
  for(uint j=0;j<span.y;++j){
    float3 p=v[remap[span.x+j]].p.xyz;lo=min(lo,p);hi=max(hi,p);
  }
  batches[index].sphere=float4((hi+lo)*0.5f,length(hi-lo)*0.5f+1e-5f);
}


struct Instance { float4x4 model,normal; float4 color,params,emission; uint4 flags; float4 tint,state; };
struct Light { float4 pk,dir,power,params; };
struct Frame { float4x4 vp; float4 camera; uint4 counts; Light lights[8]; };
// memory: x last slot of the viewport's remembered surface points, y their generation, z this frame's stamp,
// w one more than the quarter of the picture whose mirrored points are next, or 0 without them.
// world: the sky's picture like one of `Maps`, but its top bit says that it is a texture; w how many meshlets are drawn.
// look: x tone curve, y how much a pixel widens per metre, z its width at the camera, w guide samples.
// optical: x exposure, y radius of the aperture, z distance of what is sharp, w for stills how rough polished things are at least for a ray that has left
// something rough, as the square that GGX takes: see `dull`.
// The marks of a vehicle's tyres, as SkidStore keeps them: where the two edges of each lie on its road and
// how much rubber is there, and from the middle of each edge to its end.
struct SkidMark { float4 from,to,edges; };
struct SkidLink { uint mark,next,square; };
struct Trail { float4x4 into; device const SkidMark* marks; device const SkidLink* links; device const uint* heads; uint count,mask; };
// at: how large it is in w. power: what a lamp has too, and in w how far from its middle nothing keeps its light away. up and down: how much of its light gets
// out of its own smoke along x, y and z and against them, and in up.w which volume it is in.
struct Torch { float4 at,power,up,down; };
// How much of its light gets out of its own smoke towards `d`.
static float outOf(Torch t,float3 d) { return dot(d*d,select(t.down.xyz,t.up.xyz,d>0)); }
// How the skin of something that burns is. scale and from: what turns a place on the part into cells of `cubes`, and in scale.w metres of a cell. `cubes` has
// the number of a point for each cell near the skin, from 1. A point has thousands of kelvins, how far the wood there has turned to char, kilograms of char that
// have burnt off a square metre, and the part of the wood that is gone. from.w: how bright it is shown.
struct Charred { float4 scale,from; uint4 count; texture3d<uint> cubes; device const half4* points; };
// How the rays of a still aim at the sun in a picture of the sky: a round patch around it, cut into rings and each ring into parts. `to` is its middle in the
// picture, and in w the square of how far it reaches, on a ball of size 1: an angle this small has no digits left as a cosine. That is 0 with nothing to aim at.
// `rings` has how much of the sun's light is in each ring and those inside of it, and `parts` how much of a ring's in each part and those before it. `most` has how
// often a ray goes to the brightest part of each ring and those inside of it, for each piece of the sky of size 1. That is more, the smaller a sun is.
constant uint RINGS=256, PARTS=32;
struct Aim { float4 to; float rings[RINGS]; float parts[RINGS][PARTS]; float most[RINGS]; };
// What rain leaves (`SceneWetness`). `area` is the corner of its map in x and z, how many cells there are to a metre and how wide one is. `falls` is how many millimetres of water lie on
// what is out in the rain but not on top, the seconds that its rings go by, and millimetres an hour. A cell has the height of the highest thing there and the millimetres of water on it.
struct Rained { float4 area,falls; uint4 size; device const float2* cells; };
// `inverseVP` is seen from the camera, without its place: see `sightline`.
struct Config {
 float4x4 inverseVP; uint4 sampleInfo; float4 optical; uint4 world; float4 sky; float4 look; uint4 memory; float4 screen;
 // x how many trails of marks there are at `trails`, y whether there is something at `rained`.
 uint4 traces; device const Trail* trails; device const Rained* rained;
 device const HairSet* hair;
 // Smoke that the air carries: `clouds.x` boxes of it, and the first pixel and how many of the picture that could show some. `sides` is
 // the light of the sky from each of the eight corners of a cube, and `x`, `y` and `z` of a corner are up for bits 0, 1 and 2.
 device const Volume* volumes; device float4* sides; uint4 clouds,fog;
 // For the viewport, what stands for the light of its flames: `lit.x` balls, one for each fire, for what need not be exact, then `lit.y` smaller ones.
 device Torch* torches; uint4 lit;
 // The things that burn: bits 3 and up of `flags.w` of an object have the number of its own, from 1.
 device const Charred* charred;
 // x where the places of the copies with a turn of their own begin.
 uint4 turned;
 // For a sky with a picture, what `studioGather` and `studioSun` made of it: copies of it without its sun, each more blurred than the one before, and
 // the sun. `heading` is how far the sky is turned, as a cosine and a sine. `aim` is for stills, whose rays only meet the sun by chance without it.
 texturecube<float> dome; device Light* sun; float4 heading; device const Aim* aim;
};
// Set for a scene with a pattern, a coat, a grain or frosted glass. Without it the shaders are the plain ones.
constant bool LAYERED [[function_constant(0)]];
// Set besides for a scene with a surface whose rest is known: where each point was before relief moved it.
constant bool DEEP [[function_constant(1)]];
// Set for a scene with pictures from files, which are textures.
constant bool PICTURED [[function_constant(2)]];
// Set for a scene with cloth, skin or wax.
constant bool SOFT [[function_constant(3)]];
// Set for a scene with copies that each have a turn and a size of their own.
constant bool TURNED [[function_constant(7)]];
// Set for a scene with a picture of the sky.
constant bool SKYLIT [[function_constant(8)]];
// Set for a scene with something that lets light through.
constant bool GLASSY [[function_constant(9)]];
// Such a copy has two entries among the places: its place and its object, then its turn, a quaternion as long as
// the root of its size. Its number has this bit; any other thing that a ray meets is named by its object.
constant uint TURN=0x40000000u;
static uint owner(uint which,device const float4* copies) { return which&TURN ? uint(copies[which&~TURN].w) : which; }
static float3 spun(float4 q,float3 v) { return (q.w*q.w-dot(q.xyz,q.xyz))*v+2*dot(q.xyz,v)*q.xyz+2*q.w*cross(q.xyz,v); }
struct Step { uint4 code; float4 data; };
// rest: x bit 0 the rest is known, bit 1 the triangles were cut for relief, bit 2 they bend; y from a
// point to its rest; z bit 0 whether anything follows the texture coordinates of a picture, bit 1 whether
// the green of `normal` leans up in the picture and not down; w, with bits 1 and 2 of x, the same as y for
// where relief had put the point before the surface bent.
// A map is its first pixel and size in the old atlas or, with w set, the number of its texture.
struct Maps { uint4 color,mr,normal,emission,span,rest; };
struct Picture { texture2d<float> t; };
// Besides the pictures: for each material with bumps, what `studioFades` found out about them.
struct Images { device const half4* raw; device const Picture* files; device const float2* fades; };
struct Rest { packed_float3 p; uint n; };
static uint packNormal(float3 n) {
 n/=abs(n.x)+abs(n.y)+abs(n.z);
 float2 e=n.z>=0 ? n.xy : (1-abs(n.yx))*select(float2(-1),float2(1),n.xy>=0);
 return pack_float_to_snorm2x16(e);
}
static float3 unpackNormal(uint v) {
 float2 e=unpack_snorm2x16_to_float(v);
 float3 n=float3(e,1-abs(e.x)-abs(e.y));
 float t=saturate(-n.z);
 n.xy+=select(float2(t),float2(-t),n.xy>=0);
 return normalize(n);
}
struct Payload { uint2 jobs[32]; };
struct Surface { float4 position [[position]]; float3 p,n; float2 uv; uint object [[flat]]; };
struct Face { uint3 corners [[flat]]; };
struct ShadedSurface {
  float4 position [[position]];
  float3 p,n;
  float2 uv;
  uint object [[flat]];
  uint3 corners [[flat]];
};
// The sides that only cut a face with more corners, one bit each, as in `SceneMesh.inner`.
struct Sides { uint inner [[flat]]; };
struct InspectedSurface {
  float4 position [[position]];
  float3 p,n;
  float2 uv;
  uint object [[flat]];
  uint inner [[flat]];
};
template<typename P> using Mesh = metal::mesh<Surface,P,64,126,topology::triangle>;

// xyz = local translation, w = owning scene object, shared by rasterization and selection.
kernel void generateGrid(uint i [[thread_position_in_grid]], device float4* copies [[buffer(13)]],
                         device const uint4* specs [[buffer(14)]]) {
  uint4 grid = specs[uint(copies[i].w)];
  if (grid.y == 0) return;
  uint localID = i - grid.x;
  float2 offset = (float2(localID % grid.y, localID / grid.y) - (float2(grid.yz)-1)*0.5f) * as_type<float>(grid.w);
  copies[i].xyz = float3(offset.x,0,offset.y);
}

static bool survivesFrustum(uint id, uint2 job, constant Frame& f, device const Instance* objects,
 device const Batch* batches, constant Config& c, device const float4* copies) {
  float4 copy = copies[job.x&~TURN];
  float4 b = batches[job.y].sphere;
  if (job.x&TURN) {
    float4 q = copies[(job.x&~TURN)+1];
    b = float4(spun(q,b.xyz),b.w*dot(q,q));
  }
  b.xyz += copy.xyz;
  float4x4 m = transpose(f.vp * objects[uint(copy.w)].model);
  // `flags.w` marks an object the viewport hides: bit 0. Bit 1 is a road, on which tyres leave marks. Bit 2 is fine drops.
  bool visible = id < c.world.w && (objects[uint(copy.w)].flags.w & 1) == 0;
  if (c.sky.w > 0) {
    float4 planes[] = {m[3]+m[0], m[3]-m[0], m[3]+m[1], m[3]-m[1], m[2], m[3]-m[2]};
    for (uint i=0;i<6;i++)
      visible &= dot(planes[i],float4(b.xyz,1)) >= -b.w * length(planes[i].xyz);
  }
  return visible;
}

[[object]] void studioCull(object_data Payload &out [[payload]], mesh_grid_properties grid,
 uint id [[thread_position_in_grid]], uint lane [[thread_index_in_threadgroup]], constant Frame& f [[buffer(1)]],
 device const Instance* objects [[buffer(2)]], device const Batch* batches [[buffer(7)]],
 device const float4* copies [[buffer(13)]], device const uint2* jobs [[buffer(8)]], constant Config& c [[buffer(9)]]) {
  uint2 job = jobs[min(id,c.world.w-1u)];
  bool visible = survivesFrustum(id,job,f,objects,batches,c,copies);
  uint offset = simd_prefix_exclusive_sum(uint(visible));
  uint count = simd_sum(uint(visible));
  // Preserve the original job index across compaction for stable debug colors.
  if (visible) out.jobs[offset] = f.counts.z == 7 ? uint2(id,job.y) : job;
  if (lane == 0) grid.set_threadgroups_per_grid(uint3(count,1,1));
}

// Standalone instrumentation pipeline. No counter writes in the timed pipeline.
[[object]] void profileCull(object_data Payload &out [[payload]], mesh_grid_properties grid,
 uint id [[thread_position_in_grid]], uint lane [[thread_index_in_threadgroup]], constant Frame& f [[buffer(1)]],
 device const Instance* objects [[buffer(2)]], device const Batch* batches [[buffer(7)]],
 device const float4* copies [[buffer(13)]], device const uint2* jobs [[buffer(8)]], constant Config& c [[buffer(9)]], device uint* emitted [[buffer(12)]]) {
  uint2 job = jobs[min(id,c.world.w-1u)];
  bool visible = survivesFrustum(id,job,f,objects,batches,c,copies);
  if (id < c.world.w) emitted[id] = visible ? batches[job.y].span.w : 0u;
  uint offset = simd_prefix_exclusive_sum(uint(visible));
  uint count = simd_sum(uint(visible));
  // Preserve the original job index across compaction for stable debug colors.
  if (visible) out.jobs[offset] = f.counts.z == 7 ? uint2(id,job.y) : job;
  if (lane == 0) grid.set_threadgroups_per_grid(uint3(count,1,1));
}

static Surface transform(Vertex v, device const Instance &o, constant Frame& f, uint id) {
  float4 w = o.model * float4(v.p.xyz,1);
  return {f.vp*w,w.xyz,(o.normal*float4(v.n.xyz,0)).xyz,float2(v.p.w,v.n.w),id};
}
static void describe(thread Face &out, uint3 corners, uint3 sides) { out = {corners}; }
static void describe(thread Sides &out, uint3 corners, uint3 sides) { out = {sides.x | sides.y<<1 | sides.z<<2}; }
// Bits 0 to 5 of a local index are a slot of the meshlet. Bit 6 says that the side from there is inner.
template<typename P> static void emitMeshlet(Mesh<P> out, const object_data Payload &payload, uint group, uint tid,
 device const Vertex* v, constant Frame& f, device const Instance* objects, device const uint* remap,
 device const uchar* local, device const Batch* batches, device const float4* copies, device const uint2* jobs) {
  uint2 job = payload.jobs[group];
  uint which = f.counts.z == 7 ? jobs[job.x].x : job.x;
  float4 copy = copies[which&~TURN], turn = which&TURN ? copies[(which&~TURN)+1] : 0;
  uint object = uint(copy.w);
  uint4 r = batches[job.y].span;
  if (tid==0) out.set_primitive_count(r.w);
  if (tid<r.y) {
    Vertex point = v[remap[r.x+tid]];
    if (which&TURN) {
      point.p.xyz = spun(turn,point.p.xyz);
      point.n.xyz = spun(turn,point.n.xyz);
    }
    point.p.xyz += copy.xyz;
    out.set_vertex(tid,transform(point,objects[object],f,f.counts.z == 7 ? job.x : which&TURN ? which : object));
  }
  for (uint tri=tid; tri<r.w; tri+=64) {
    uint j=3*tri;
    uint3 side=uint3(local[r.z+j],local[r.z+j+1],local[r.z+j+2]), slot=side&63;
    out.set_index(j,slot.x);
    out.set_index(j+1,slot.y);
    out.set_index(j+2,slot.z);
    P face;
    describe(face,uint3(remap[r.x+slot.x],remap[r.x+slot.y],remap[r.x+slot.z]),side>>6);
    out.set_primitive(tri,face);
  }
}
#define MESHLET_ARGS const object_data Payload &payload [[payload]], \
 uint group [[threadgroup_position_in_grid]], uint tid [[thread_index_in_threadgroup]], device const Vertex* v [[buffer(0)]], \
 constant Frame& f [[buffer(1)]], device const Instance* objects [[buffer(2)]], \
 device const uint* remap [[buffer(5)]], device const uchar* local [[buffer(6)]], \
 device const Batch* batches [[buffer(7)]], device const float4* copies [[buffer(13)]], device const uint2* jobs [[buffer(8)]]
[[mesh]] void studioMesh(Mesh<Face> out, MESHLET_ARGS) {
  emitMeshlet<Face>(out,payload,group,tid,v,f,objects,remap,local,batches,copies,jobs);
}
[[mesh]] void studioInspectionMesh(Mesh<Sides> out, MESHLET_ARGS) {
  emitMeshlet<Sides>(out,payload,group,tid,v,f,objects,remap,local,batches,copies,jobs);
}
vertex Surface studioVertex(uint id [[vertex_id]], uint obj [[instance_id]],
 device const Vertex* v [[buffer(0)]], constant Frame& f [[buffer(1)]],
 device const Instance* objects [[buffer(2)]], device const float4* copies [[buffer(13)]], constant Config& c [[buffer(9)]]) {
 // The copies with a turn come last, two entries each.
 bool turned = obj >= c.turned.x;
 uint at = turned ? c.turned.x+2*(obj-c.turned.x) : obj;
 float4 copy = copies[at];
 Vertex point = v[id];
 if (turned) {
  float4 q = copies[at+1];
  point.p.xyz = spun(q,point.p.xyz);
  point.n.xyz = spun(q,point.n.xyz);
 }
 point.p.xyz += copy.xyz;
 return transform(point,objects[uint(copy.w)],f,turned ? at|TURN : uint(copy.w));
}

static float random(thread uint& seed) {
  seed = seed * 747796405u + 2891336453u;
  uint v = ((seed >> ((seed >> 28u)+4u))^seed)*277803737u;
  return float((v>>22u)^v) * 2.3283064365386963e-10f;
}
static float3 linearRGB(float3 v) {
 return select(pow((v+0.055f)/1.055f,2.4f),v/12.92f,v<=0.04045f);
}
static float3 display(float3 v, float exposure, float tone) {
 v = max(v*exp2(exposure),0.0f);
 if(BURNING && tone>0) {
  // A flame is so bright that a camera sees its colours one by one as full: red first, then green. That is why it looks yellow. Up to there it is the
  // same as without one.
  float low=min3(v.x,v.y,v.z), start=0.76f, room=1-start;
  v-=low<0.08f ? low-6.25f*low*low : 0.04f;
  float peak=max3(v.x,v.y,v.z);
  if(peak>start) {
   v=select(v,1-room*room/(v+room-start),v>start);
   v=mix(v,float3(max3(v.x,v.y,v.z)),1-1/(0.03f*(peak-start)+1));
  }
  v=saturate(v);
 } else if(tone>0) {
  // Khronos PBR Neutral: colours stay as they are up to a bright white; above it the peak is
  // compressed with its hue, and only a very strong light turns white.
  float low=min3(v.x,v.y,v.z);
  v-=low<0.08f ? low-6.25f*low*low : 0.04f;
  float peak=max3(v.x,v.y,v.z), start=0.76f;
  if(peak>start) {
   float room=1-start, top=1-room*room/(peak+room-start);
   v=mix(v*(top/peak),float3(top),1-1/(0.15f*(peak-top)+1));
  }
  v=saturate(v);
 } else v = v/(1+v);
 return select(1.055f*pow(v,1.0f/2.4f)-0.055f,12.92f*v,v<=0.0031308f);
}
static float3 tangent(float3 n) {
 return normalize(cross(abs(n.y)<0.99f ? float3(0,1,0) : float3(1,0,0),n));
}
static float3 sampleDir(float3 n,float cosTheta,float phi) {
 float3 t=tangent(n);
 return n*cosTheta+sqrt(saturate(1-cosTheta*cosTheta))*(cos(phi)*t+sin(phi)*cross(n,t));
}
constexpr sampler REPEAT(filter::linear,mip_filter::linear,address::repeat);
constexpr sampler WRAP(filter::linear,s_address::repeat,t_address::clamp_to_edge);
// Which of a texture's smaller versions has pixels about `texels` of its own wide. A little sharper
// than one to one, since what is shown is averaged again.
static float level_of(float texels) { return log2(max(texels,1e-6f))-0.5f; }
// `texels` is how many pixels of the map lie across the point that is asked for.
static float3 mapRGB(device const Images& pixels, uint4 map,float2 uv,float2 across=0) {
 if (!map.y) return 1.0f;
 if (PICTURED && map.w) return pixels.files[map.x].t.sample(REPEAT,uv,level(level_of(max(across.x*float(map.y),across.y*float(map.z))))).rgb;
 device const half4* raw=pixels.raw;
 float2 p=fract(uv)*float2(map.yz)-0.5f;
 uint2 a=uint2(int2(floor(p))+int2(map.yz))%map.yz, b=(a+1)%map.yz;
 float2 w=fract(p);
 return mix(mix(float3(raw[map.x+a.y*map.y+a.x].rgb),float3(raw[map.x+a.y*map.y+b.x].rgb),w.x),
            mix(float3(raw[map.x+b.y*map.y+a.x].rgb),float3(raw[map.x+b.y*map.y+b.x].rgb),w.x),w.y);
}
// The sky's picture at the side `d`, `turn` of a round further on.
static float3 painted(float3 d,float turn,constant Config& c,device const Images& pixels) {
 // Straight up has no way round, which `atan2` answers with no number at all.
 float2 at=float2(0.5f+atan2(d.z,abs(d.x)<1e-9f ? 1e-9f : d.x)/(2*M_PI_F)+turn,acos(clamp(d.y,-1.f,1.f))/M_PI_F);
 if (PICTURED && c.world.x>>31) return pixels.files[c.world.x&0x7fffffff].t.sample(WRAP,at,level(0)).rgb;
 return mapRGB(pixels,uint4(c.world.xyz,0),at);
}
static float3 env(float3 d, constant Config& c,device const Images& pixels) {
 if (SKYLIT) return c.sky.x*painted(d,c.sky.y,c,pixels);
 return c.sky.x*mix(float3(0.09f,0.1f,0.13f),float3(0.68f,0.79f,1.0f),saturate(d.y*0.5f+0.5f));
}
constexpr sampler DOME(filter::linear,mip_filter::linear);
// A side of the world in the sky's picture, which may be turned, and the other way round.
static float3 inPicture(float3 d,constant Config& c) { return float3(d.x*c.heading.x-d.z*c.heading.y,d.y,d.x*c.heading.y+d.z*c.heading.x); }
static float3 inWorld(float3 d,constant Config& c) { return float3(d.x*c.heading.x+d.z*c.heading.y,d.y,d.z*c.heading.x-d.x*c.heading.y); }
// What a surface of this roughness gathers of the sky's picture, without its sun, when it is seen and faces along `d`. `studioGather` knows which copy
// is for which roughness.
static float3 softened(float3 d,float rough,constant Config& c) {
 return c.sky.x*c.dome.sample(DOME,inPicture(d,c),level(sqrt(40*max(rough,0.1f)-2.79f)-1.1f)).rgb;
}
// How much of its shine a surface takes from those copies, and from the sun as a lamp. The smoothest mirror the picture itself, with the sun in it.
static float softness(float rough) { return saturate((rough-0.035f)/0.065f); }
// The sky's light on a surface that faces `n`, on average from all sides. It comes from two thirds up, and there the plain sky has just the mean light,
// since it grows evenly from below to above.
static float3 skylight(float3 n,constant Config& c,device const Images& pixels) { return SKYLIT ? softened(n,1,c) : env(n*(2/3.f),c,pixels); }
// The sun in a picture of the sky, a lamp without power if there is none: for what does not meet it with rays.
static Light sunlight(constant Config& c) {
 float4 power=c.sun->power;
 return {float4(0),float4(inWorld(c.sun->dir.xyz,c),0),float4(power.xyz,power.w*c.sky.x),float4(c.sun->params.x,0,1,0)};
}
// The lamps, and that sun after them if there is one.
static uint lamps(constant Frame& f,constant Config& c) { return f.counts.x+(SKYLIT && c.sun->power.w>0 ? 1 : 0); }
static Light lamp(uint i,constant Frame& f,constant Config& c) {
 if(SKYLIT && i>=f.counts.x) return sunlight(c);
 return f.lights[i];
}
// What of the light that is `seen` in the sky's picture belongs to its sun: all that is brighter than the sky around it.
static float3 glare(float3 seen,constant Config& c) { return max(seen-c.sky.x*c.sun->pk.xyz,0.f); }
// Where a ring of `Aim` begins, as a part of the square of how far all of them reach. The smaller a ring, the finer: the sun may be as small as a pixel.
static float begins(uint ring) { float x=float(ring)/RINGS; x*=x; return x*x; }
// How likely a ray that aims at the sun goes to such a part, for each piece of the sky of size 1, of which all of it has 4π.
static float likely(device const Aim& a,uint ring,uint part) {
 float mine=a.rings[ring]-(ring ? a.rings[ring-1] : 0.f);
 mine*=a.parts[ring][part]-(part ? a.parts[ring][part-1] : 0.f);
 return mine*float(PARTS)/(M_PI_F*a.to.w*(begins(ring+1)-begins(ring)));
}
// The same for one side of the world.
static float aims(float3 d,constant Config& c) {
 device const Aim& a=*c.aim;
 float3 n=a.to.xyz, off=inPicture(d,c)-n, t=tangent(n);
 float q=dot(off,off)/a.to.w;
 if(q>=1) return 0;
 float turn=atan2(dot(off,cross(n,t)),dot(off,t))/(2*M_PI_F);
 return likely(a,min(uint(sqrt(sqrt(q))*RINGS),RINGS-1),min(uint((turn<0 ? turn+1 : turn)*PARTS),PARTS-1));
}
// A way to that sun, more often to where it is brighter: how likely it was picked, and the light from there in place of that from all of the sun.
struct Beam { float3 to,light; float chance; };
static bool beam(constant Config& c,device const Images& pixels,thread uint& seed,thread Beam& b) {
 device const Aim& a=*c.aim;
 uint ring=0, part=0;
 float u=random(seed);
 for(uint last=RINGS-1;ring<last;) { uint mid=(ring+last)/2; if(a.rings[mid]>u) last=mid; else ring=mid+1; }
 u=random(seed);
 for(uint last=PARTS-1;part<last;) { uint mid=(part+last)/2; if(a.parts[ring][mid]>u) last=mid; else part=mid+1; }
 b.chance=likely(a,ring,part);
 if(b.chance<=0) return false;
 float q=a.to.w*mix(begins(ring),begins(ring+1),random(seed)), turn=2*M_PI_F*(float(part)+random(seed))/PARTS;
 float3 n=a.to.xyz, t=tangent(n);
 b.to=inWorld((1-0.5f*q)*n+sqrt(q*(1-0.25f*q))*(cos(turn)*t+sin(turn)*cross(n,t)),c);
 b.light=glare(env(b.to,c,pixels),c)/b.chance;
 return any(b.light>0);
}
// The last six are set by `dress`: the bumped normal under the coat, the way of the grain, then
// coat, coat roughness, stretch and frost.
// Then cloth: the strength of its glow, how far that spreads and its colour. Then how much light goes
// under the surface and how far each colour gets; -1 is a spot where such light comes out again.
struct Mat { float3 albedo, emission; float rough,metal,trans,ior; float3 n,t; float coat,coatRough,aniso,frost;
 float fuzz,fuzzRough; float3 dye; float sub; float3 reach; };
// The rest is set by `settle`, for a scene with relief: the same point and normal before the surface
// moved, in metres along the part's axes; how far rays start from it, and along what; its triangle's size.
// `turn` takes the rest of a surface that bends to where it is now.
// `gu` and `gv`: how the texture coordinates grow for every metre along the part's axes. `unfold` sets
// them, for a scene with pictures.
struct Hit { float3 p,n; float2 uv; uint id; bool front; float3 q,m,up; float lift,size; float3 gu,gv; float3x3 turn;
 // Which copy it is, and for one with a turn of its own that turn and where it stands. `stand` sets them.
 uint which; float4 spin; float3 home; };
static float2 across(Hit h,float width) { return PICTURED ? float2(length(h.gu),length(h.gv))*width : float2(0); }
// `width` is how much of the surface is averaged, in metres.
static Mat material(device const Instance &o,device const Maps &m,Hit h,float width,device const Images& pixels) {
 float2 uv=h.uv, wide=across(h,width);
 float3 mr=mapRGB(pixels,m.mr,uv,wide);
 return {linearRGB(o.color.rgb)*mapRGB(pixels,m.color,uv,wide),linearRGB(o.emission.rgb)*o.params.y*mapRGB(pixels,m.emission,uv,wide),
 clamp(o.color.a*mr.g,0.035f,1.f),o.params.x*mr.b,o.params.z,o.params.w};
}
static float3 leaning(device const Maps& m,float3 tex) { return m.rest.z&2 ? float3(tex.x,1-tex.y,tex.z) : tex; }
static float3 mappedNormal(float3 n,float3 dp,float3 dq,float2 du,float2 dv,float3 tex) {
 float det = du.x*dv.y-du.y*dv.x;
 if (abs(det)<1e-10f) return n;
 float3 t=(dp*dv.y-dq*du.y)/det;
 t-=n*dot(n,t);
 if(length_squared(t)<1e-12f) return n;
 t=normalize(t);
 float3 b=cross(n,t);
 if(dot(b,(dq*du.x-dp*dv.x)/det)<0) b=-b;
 return normalize(float3x3(t,b,n)*(2*tex-1));
}
// How two numbers that are known at the corners of a triangle grow across it.
static void slopes(float3 e,float3 f,float2 du,float2 dv,thread float3& gu,thread float3& gv) {
 float3 n=cross(e,f);
 float area=length_squared(n);
 if(area<1e-24f) { gu=0; gv=0; return; }
 float3 b=cross(f,n)/area, c=cross(n,e)/area;
 gu=du.x*b+dv.x*c; gv=du.y*b+dv.y*c;
}
static float3 sizes(device const Instance& o) { return float3(length(o.model[0].xyz),length(o.model[1].xyz),length(o.model[2].xyz)); }
static void stand(thread Hit& h,uint which,device const Instance* objects,device const float4* copies) {
 h.which=which;
 if(!TURNED) return;
 float3 at=0;
 h.spin=float4(0,0,0,1);
 if(which&TURN) { uint i=which&~TURN; at=copies[i].xyz; h.spin=copies[i+1]; }
 h.home=(objects[h.id].model*float4(at,1)).xyz;
}
static float3 spun(Hit h,float3 v) { return TURNED ? spun(h.spin,v) : v; }
static float3x3 spun(Hit h,float3x3 m) { return TURNED ? m*float3x3(spun(h.spin,float3(1,0,0)),spun(h.spin,float3(0,1,0)),spun(h.spin,float3(0,0,1))) : m; }
static float3 home(Hit h,device const Instance& o) { return TURNED ? h.home : o.model[3].xyz; }
static float3 sizes(Hit h,device const Instance& o) { return TURNED ? sizes(o)*dot(h.spin,h.spin) : sizes(o); }
static bool same(Hit a,Hit b) { return TURNED ? a.which==b.which : a.id==b.id; }
static void unfold(thread Hit& h,uint3 at,device const Vertex* v,device const Instance* objects,device const Maps* maps,device const Rest* rests) {
 h.gu=0; h.gv=0;
 uint4 rest=maps[h.id].rest;
 if(!(rest.z&1)) return;
 Vertex a=v[at.x], b=v[at.y], c=v[at.z];
 float3 e,f;
 if(DEEP && rest.x) {
  float3 p=rests[at.x+rest.y].p;
  e=float3(rests[at.y+rest.y].p)-p; f=float3(rests[at.z+rest.y].p)-p;
  if((rest.x&6)==4) { float3 scale=sizes(h,objects[h.id]); e*=scale; f*=scale; }
 } else {
  float3 scale=sizes(h,objects[h.id]);
  e=(b.p.xyz-a.p.xyz)*scale; f=(c.p.xyz-a.p.xyz)*scale;
 }
 float2 uv=float2(a.p.w,a.n.w);
 slopes(e,f,float2(b.p.w,b.n.w)-uv,float2(c.p.w,c.n.w)-uv,h.gu,h.gv);
}
static float3 along(float3 e,float3 n) {
 e-=n*dot(n,e);
 return length_squared(e)>1e-16f ? normalize(e) : tangent(n);
}
static void settle(thread Hit& hit,uint3 at,float3 w,float3 d,device const Vertex* v,device const Instance* objects,
 device const Maps* maps,device const Rest* rests) {
 hit.lift=0.0002f; hit.up=0; hit.size=0;
 uint4 rest=maps[hit.id].rest;
 if(!rest.x) return;
 Rest a=rests[at.x+rest.y], b=rests[at.y+rest.y], c=rests[at.z+rest.y];
 hit.q=float3(a.p)*w.x+float3(b.p)*w.y+float3(c.p)*w.z;
 hit.m=normalize(unpackNormal(a.n)*w.x+unpackNormal(b.n)*w.y+unpackNormal(c.n)*w.z);
 device const Instance& o=objects[hit.id];
 if((rest.x&6)==4) {
  // A bent triangle has turned with its normal and with one of its edges.
  float3 scale=sizes(hit,o), n=hit.front ? hit.n : -hit.n;
  hit.q*=scale; hit.m=normalize(hit.m/scale);
  float3 e=along((float3(b.p)-float3(a.p))*scale,hit.m), g=along((o.model*float4(spun(hit,v[at.y].p.xyz-v[at.x].p.xyz),0)).xyz,n);
  hit.turn=float3x3(g,cross(n,g),n)*transpose(float3x3(e,cross(hit.m,e),hit.m));
 }
 if(!(rest.x&2)) return;
 float3x3 turn=spun(hit,float3x3(o.model[0].xyz,o.model[1].xyz,o.model[2].xyz)), way=spun(hit,float3x3(o.normal[0].xyz,o.normal[1].xyz,o.normal[2].xyz));
 Vertex A=v[at.x], B=v[at.y], C=v[at.z];
 float3 e=turn*(B.p.xyz-A.p.xyz), f=turn*(C.p.xyz-A.p.xyz), flat=cross(e,f);
 float3 smooth=normalize(way*(A.n.xyz*w.x+B.n.xyz*w.y+C.n.xyz*w.z));
 if(rest.x&4) {
  // The same for relief, whose triangles are compared as they were after it moved them.
  Rest i=rests[at.x+rest.w], j=rests[at.y+rest.w], k=rests[at.z+rest.w];
  float3 m=normalize(unpackNormal(i.n)*w.x+unpackNormal(j.n)*w.y+unpackNormal(k.n)*w.z);
  float3 before=along(float3(j.p)-float3(i.p),m), after=along(e,smooth);
  hit.turn=float3x3(after,cross(smooth,after),smooth)*transpose(float3x3(before,cross(m,before),m));
 }
 // The triangle says which side is seen: small steep faces have normals that point past the viewer.
 // A sliver without area has no side of its own.
 float longest=max(length_squared(e),length_squared(f));
 bool thin=length(flat)<0.001f*longest;
 hit.size=max(sqrt(length(flat))*1.07f,0.4f*sqrt(longest));
 hit.lift=min(0.0002f,max(0.00001f,hit.size*0.05f));
 flat*=dot(flat,smooth)<0 ? -1 : 1;
 hit.front=dot(thin ? smooth : flat,d)<0;
 float side=hit.front ? 1 : -1;
 hit.n=smooth*side;
 float lean=dot(hit.n,d);
 if(lean>-0.02f) hit.n=normalize(hit.n-d*(lean+0.02f));
 // Rays leave from the smooth surface that the triangles stand for, or its shaded side shows them.
 float3 x=turn*(A.p.xyz*w.x+B.p.xyz*w.y+C.p.xyz*w.z);
 float3 na=normalize(way*A.n.xyz)*side, nb=normalize(way*B.n.xyz)*side, nc=normalize(way*C.n.xyz)*side;
 hit.up=-(w.x*min(0.f,dot(x-turn*A.p.xyz,na))*na+w.y*min(0.f,dot(x-turn*B.p.xyz,nb))*nb+w.z*min(0.f,dot(x-turn*C.p.xyz,nc))*nc);
}
// Where on which triangle a ray ends.
struct Landing { uint id,triangle; float2 bc; float away; uint which; };
// All of a hit but its place. `wide` is how much of a normal map is averaged.
static void meet(thread Hit& hit,Landing at,float3 d,float wide,
 device const Vertex* v,device const Instance* objects,device const uint* indices,device const Maps* maps,device const Images& pixels,device const Rest* rests,device const float4* copies) {
 uint id=at.id, j=maps[id].span.x+3*at.triangle;
 Vertex a=v[indices[j]], b=v[indices[j+1]], c=v[indices[j+2]];
 float2 bc=at.bc;
 float3 w=float3(1-bc.x-bc.y,bc);
 hit.id=id;
 stand(hit,at.which,objects,copies);
 float3 n=normalize((objects[id].normal*float4(spun(hit,a.n.xyz*w.x+b.n.xyz*w.y+c.n.xyz*w.z),0)).xyz);
 float2 u0=float2(a.p.w,a.n.w), du=float2(b.p.w,b.n.w)-u0, dv=float2(c.p.w,c.n.w)-u0;
 float2 uv=u0+bc.x*du+bc.y*dv;
 if(PICTURED) unfold(hit,uint3(indices[j],indices[j+1],indices[j+2]),v,objects,maps,rests);
 if(maps[id].normal.y) {
  float4x4 m=objects[id].model;
  n=mappedNormal(n,(m*float4(spun(hit,b.p.xyz-a.p.xyz),0)).xyz,(m*float4(spun(hit,c.p.xyz-a.p.xyz),0)).xyz,du,dv,leaning(maps[id],mapRGB(pixels,maps[id].normal,uv,across(hit,wide))));
 }
 bool front=dot(n,d)<0;
 hit.n=front?n:-n; hit.uv=uv; hit.front=front;
 if(DEEP) settle(hit,uint3(indices[j],indices[j+1],indices[j+2]),w,d,v,objects,maps,rests);
}
static bool trace(instance_acceleration_structure scene,float3 o,float3 d,thread Hit& hit,thread Landing& at,
 device const Vertex* v,device const Instance* objects,device const uint* indices,device const Maps* maps,device const Images& pixels,device const uint* parts,
 device const Rest* rests,device const float4* copies,float near=0.00015f,float cone=0.001f,uint of=SOLID) {
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle);
 auto h=q.intersect(ray(o,d,near,INFINITY),scene,of);
 if(h.type==intersection_type::none) return false;
 // Parts that move together are one instance with a geometry each.
 uint part=parts[h.user_instance_id+h.geometry_id];
 at={TURNED ? owner(part,copies) : part,h.primitive_id,h.triangle_barycentric_coord,h.distance,part};
 hit.p=o+h.distance*d;
 meet(hit,at,d,cone*h.distance,v,objects,indices,maps,pixels,rests,copies);
 return true;
}
static bool trace(instance_acceleration_structure scene,float3 o,float3 d,thread Hit& hit,
 device const Vertex* v,device const Instance* objects,device const uint* indices,device const Maps* maps,device const Images& pixels,device const uint* parts,
 device const Rest* rests,device const float4* copies,float near=0.00015f,float cone=0.001f,uint of=SOLID) {
 Landing at;
 return trace(scene,o,d,hit,at,v,objects,indices,maps,pixels,parts,rests,copies,near,cone,of);
}
// Glass touches what it stands on, or what lies on it: both have a side in the same place, and it is chance which one a ray meets first, or whether one that starts
// beyond the first starts beyond the other too. So a ray that has been there looks once more, `far` enough from `o` for both sides: one that left the glass `own`
// for anything else, and one that comes back from there for that glass, as if there were a little air between them.
enum Place: uint { ELSEWHERE, WITHIN, LEAVING, UNDER };
struct Edge { float3 o; float far; uint own; Place place; };
static uint number(Hit h) { return TURNED ? h.which : h.id; }
// What is left of light that went `far` through what the object lets it through: `emission.w` has what a metre takes of each colour, see `packed` in SceneGPU.swift.
static float3 absorbed(device const Instance& o,float far) {
 uint k=as_type<uint>(o.emission.w);
 if(!k) return 1;
 uint3 nine=uint3(k&511,(k>>9)&511,(k>>18)&511);
 return exp(-far*select(exp2(float3(nine-1)*(18.f/510)-11),float3(0),nine==0));
}
static Edge edge(Hit h,float3 d,uint own,Place place) {
 float lift=DEEP ? h.lift : 0.0002f;
 return {dot(h.n,d)<0 ? h.p+(DEEP ? h.up : 0)+h.n*lift : h.p-h.n*lift,2*lift/max(0.05f,abs(dot(h.n,d))),own,place};
}
// Finds a side of that glass on a short way, or with `own` not set of anything else. From `within`, glass faces the other way than what touches it.
static bool touches(instance_acceleration_structure scene,Edge e,bool own,bool within,float3 d,thread Hit& hit,thread Landing& at,
 device const Vertex* v,device const Instance* objects,device const uint* indices,device const Maps* maps,device const Images& pixels,device const uint* parts,
 device const Rest* rests,device const float4* copies) {
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle);
 q.set_triangle_cull_mode(within ? triangle_cull_mode::front : triangle_cull_mode::back);
 auto h=q.intersect(ray(e.o,d,0,e.far),scene,SOLID);
 if(h.type==intersection_type::none) return false;
 uint part=parts[h.user_instance_id+h.geometry_id];
 if((part==e.own)!=own) return false;
 at={TURNED ? owner(part,copies) : part,h.primitive_id,h.triangle_barycentric_coord,h.distance,part};
 hit.p=e.o+at.away*d;
 meet(hit,at,d,0.001f*at.away,v,objects,indices,maps,pixels,rests,copies);
 return true;
}
// In glass its own side counts before what lies on it there: `hit` was found first. In a corner of the two it is `hit`.
static void inside(instance_acceleration_structure scene,Edge e,float3 d,thread Hit& hit,thread Landing& at,
 device const Vertex* v,device const Instance* objects,device const uint* indices,device const Maps* maps,device const Images& pixels,device const uint* parts,
 device const Rest* rests,device const float4* copies) {
 if(e.place!=WITHIN || number(hit)==e.own) return;
 e.o=hit.p-0.0002f*d; e.far=0.0004f;
 Hit side;
 Landing there;
 if(touches(scene,e,true,true,d,side,there,v,objects,indices,maps,pixels,parts,rests,copies) && abs(dot(side.n,hit.n))>0.7f) { hit=side; at=there; }
}
// Rays of an orthographic camera start a kilometre off, where a distance is only good to 0.06 mm: what
// starts from the surface would start on either side of it. A ray from a metre away finds the place itself.
static void pinpoint(thread Hit& h,float3 d,instance_acceleration_structure scene) {
 float3 o=h.p-d;
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle);
 auto b=q.intersect(ray(o,d,0.5f,1.5f),scene,SOLID);
 if(b.type!=intersection_type::none) h.p=o+b.distance*d;
}
// The same for a scene with hair: what the ray meets first is `s` where `tuft` is set, or else `hit`.
static bool traceHair(instance_acceleration_structure scene,float3 o,float3 d,thread Hit& hit,thread Strand& s,thread bool& tuft,
 device const Vertex* v,device const Instance* objects,device const uint* indices,device const Maps* maps,device const Images& pixels,device const uint* parts,
 device const Rest* rests,device const float4* copies,device const HairSet* sets,float near) {
 auto h=hairRay().intersect(ray(o,d,near,INFINITY),scene,FIRM);
 tuft=false;
 if(h.type==intersection_type::none) return false;
 uint part=parts[h.user_instance_id+h.geometry_id];
 if(h.type==intersection_type::curve) {
  tuft=true;
  s=strand(sets,part&0x7fffffff,h.primitive_id,h.curve_parameter,o,d);
  hit.p=s.p;
  return true;
 }
 hit.p=o+h.distance*d;
 meet(hit,{TURNED ? owner(part,copies) : part,h.primitive_id,h.triangle_barycentric_coord,h.distance,part},d,0.001f*h.distance,v,objects,indices,maps,pixels,rests,copies);
 return true;
}
// MARK: Patterns. Each is 0...1, in metres on the part, and fades to its average where a pixel is
// too wide to hold it.
static uint3 scramble(uint3 v) {
 v=v*1664525u+1013904223u;
 v.x+=v.y*v.z; v.y+=v.z*v.x; v.z+=v.x*v.y; v^=v>>16u; v.x+=v.y*v.z; v.y+=v.z*v.x; v.z+=v.x*v.y;
 return v;
}
static float3 hash(int3 c) { return float3(scramble(uint3(c))>>8u)*(1.0f/16777216.0f); }
static float wave(float3 p) {
 float3 i=floor(p), f=p-i, u=f*f*f*(f*(f*6-15)+10);
 int3 c=int3(i);
 float x[4];
 for(int k=0;k<4;k++) {
  int3 a=int3(0,k&1,k>>1);
  float3 g=f-float3(a);
  x[k]=mix(dot(hash(c+a)*2-1,g),dot(hash(c+a+int3(1,0,0))*2-1,g-float3(1,0,0)),u.x);
 }
 return mix(mix(x[0],x[1],u.y),mix(x[2],x[3],u.y),u.z);
}
static float fading(float cells) { return saturate(2-4*cells); }
static float noise(float3 p,float scale,float detail,float rough,float width) {
 float sum=0, amount=1, whole=0;
 for(uint i=0;i<uint(detail);i++) {
  whole+=amount;
  float seen=fading(width*scale);
  if(seen>0) sum+=amount*seen*wave(p*scale+float(i)*17.3f);
  amount*=rough; scale*=2;
 }
 return saturate(0.5f+0.85f*sum/whole);
}
static float cells(float3 p,float scale,float randomness,float style,float width) {
 float seen=fading(width*scale*0.7f);
 if(seen<=0) return 0.5f;
 p*=scale;
 float3 i=floor(p), f=p-i;
 float first=9, second=9, value=0;
 for(int k=0;k<27;k++) {
  int3 a=int3(k%3,(k/3)%3,k/9)-1;
  float3 h=hash(int3(i)+a), g=float3(a)+0.5f+(h-0.5f)*randomness-f;
  float d=dot(g,g);
  if(d<first) { second=first; first=d; value=hash(int3(i)+a+31).x; } else second=min(second,d);
 }
 float v=style>1.5f ? value : style>0.5f ? saturate(sqrt(second)-sqrt(first)) : saturate(sqrt(first));
 return mix(0.5f,v,seen);
}
// Straight marks: planes through the part, each cut into lengths, wherever they meet the surface.
static float scratches(float3 p,float3 n,float scale,float density,float thick,float width) {
 float most=0;
 for(int k=0;k<5;k++) {
  float3 a=normalize(hash(int3(k,17,3))-0.5f), b=normalize(cross(a,hash(int3(k,5,11))-0.4f));
  float lean=sqrt(saturate(1-dot(a,n)*dot(a,n)));
  if(lean<0.25f) continue;
  float s=dot(p,a)*scale+0.12f*sin(dot(p,b)*scale*1.7f+float(k)), cell=floor(s);
  float3 h=hash(int3(int(cell),k,91));
  if(h.x>density) continue;
  float away=abs(s-cell-0.15f-0.7f*h.y)/(scale*lean), own=thick*(0.4f+h.z), wide=max(own,width);
  float along=dot(p,b)*scale*0.6f+h.y*37, piece=floor(along);
  float size=hash(int3(int(cell),int(piece),k)).y;
  float here=smoothstep(0.0f,0.12f,0.08f+0.4f*size-abs(along-piece-0.5f));
  most=max(most,(1-smoothstep(0.35f,1.0f,away/wide))*(own/wide)*here*(0.35f+0.65f*size));
 }
 return saturate(most);
}
static float brushed(float3 p,float3 axis,float scale,bool turned,float width) {
 float along=dot(p,axis);
 float3 q=p-axis*along;
 float3 at=turned ? float3(along*scale,length(q)*scale,atan2(dot(q,cross(axis,tangent(axis))),dot(q,tangent(axis)))*6)
                  : q*scale+axis*along*scale*0.008f;
 float fine=fading(width*scale), broad=fading(width*scale*0.23f);
 return saturate(0.5f+(fine>0 ? 0.6f*fine*wave(at) : 0)+(broad>0 ? 0.5f*broad*wave(at*float3(0.23f,0.23f,turned ? 1 : 0.23f)+7.7f) : 0));
}

// MARK: Patterns laid onto a surface. `at` counts repeats, `per` how many there are to a metre each way.
static float bands(float2 at,float2 per,float angle,float around,float fill,float soft,float width) {
 float2 way=float2(cos(angle),sin(angle));
 // Around an axis only a whole number of bands meets itself again.
 if(around>0) way.x=round(way.x*around)/around;
 float t=at.x*way.x+at.y*way.y, fine=length(per*way)*width;
 float away=abs(fract(t)-0.5f)*2, edge=max(soft*min(fill,1-fill),fine);
 return mix(fill,1-smoothstep(fill-edge,fill+edge,away),fading(fine*0.7f));
}
static float knurl(float2 at,float2 per,float sharp,float width) {
 float fine=(per.x+per.y)*width, seen=fading(fine*0.7f);
 float a=1-abs(fract(at.x+at.y)*2-1), b=1-abs(fract(at.x-at.y)*2-1);
 return mix(0.4f,saturate(min(a,b)/mix(0.45f,1.f,sharp)),seen);
}
// Whether the thread along y lies on top at a crossing.
static float over(int2 c,float style) {
 int k=(c.x+c.y)&3;
 return style>1.5f ? k!=0 : style>0.5f ? k<2 : (k&1)==0;
}
static float weave(float2 at,float2 per,float style,bool threads,float width) {
 float seen=fading(max(per.x,per.y)*width);
 int2 c=int2(floor(at));
 float2 f=at-float2(c)-0.5f;
 float here=over(c,style);
 if(threads) return mix(style>1.5f ? 0.75f : 0.5f,here,seen);
 // Each thread is round, and rises and sinks between a crossing and the next.
 float up=mix(here,over(c+int2(0,f.y>0 ? 1 : -1),style),smoothstep(0.1f,0.9f,abs(f.y)));
 float down=1-mix(here,over(c+int2(f.x>0 ? 1 : -1,0),style),smoothstep(0.1f,0.9f,abs(f.x)));
 float2 round=sqrt(saturate(1-4.2f*f*f));
 return mix(0.6f,max(round.x*(0.45f+0.55f*up),round.y*(0.45f+0.55f*down)),seen);
}
static float flatly(uint kind,float2 at,float2 per,float around,float4 own,float width) {
 switch(kind) {
 case 19: return bands(at,per,own.y*M_PI_F/180,around,own.z,own.w,width);
 case 20: return knurl(at,per,own.y,width);
 default: return weave(at,per,own.y,own.z>0.5f,width);
 }
}
// Right and up on a face that looks along `a`, as someone in front of it sees them.
static float3 upward(float3 a) { return abs(a.y)<0.9f ? normalize(float3(0,1,0)-a*a.y) : normalize(float3(0,0,-1)+a*a.z); }
static float laid(uint kind,uint lay,float3 p,float3 n,float3 axis,float scale,float4 own,float width) {
 if(lay==0) {
  float3 w=abs(n);
  w*=w; w*=w; w*=w; w=max(w/(w.x+w.y+w.z)-0.05f,0.f);
  w/=w.x+w.y+w.z;
  float sum=0;
  for(uint k=0;k<3;k++) if(w[k]>0) {
   float3 a=0;
   a[k]=n[k]<0 ? -1 : 1;
   float3 u=upward(a);
   sum+=w[k]*flatly(kind,float2(dot(p,cross(u,a)),dot(p,u))*scale,scale,0,own,width);
  }
  return sum;
 }
 float3 u=upward(axis), r=cross(u,axis);
 float2 q=float2(dot(p,r),dot(p,u));
 if(lay==1) return flatly(kind,q*scale,scale,0,own,width);
 float turn=atan2(q.y,q.x)/(2*M_PI_F), far=max(length(q),1e-6f), around=own.x;
 float2 per=float2(around/(2*M_PI_F*far),scale);
 // On a disc letters stand on the axis' side and read clockwise as seen from in front.
 float ahead=abs(dot(n,axis));
 if(lay==3) {
  float seen=smoothstep(0.3f,0.6f,ahead);
  return seen<=0 ? 1 : mix(1.f,flatly(kind,float2(dot(n,axis)<0 ? turn : -turn,0)*around+float2(0,far*scale),per,around,own,width),seen);
 }
 // The ends of a knurled or ribbed bar stay plain.
 float seen=1-smoothstep(0.75f,0.95f,ahead);
 return seen<=0 ? 1 : mix(1.f,flatly(kind,float2(turn*around,dot(p,axis)*scale),per,around,own,width),seen);
}

// Where a point lies in the texture coordinates of the mesh, and how they go on around it.
struct Sheet { float3 p; float2 uv; float3 gu,gv; float dense; };
static Sheet sheet(Hit h,float3 p) { return {p,h.uv,h.gu,h.gv,sqrt(length(h.gu)*length(h.gv))}; }
// A picture at one place: `at` counts whole pictures to the right and up, `per` how many there are to a metre.
// A tilt comes back as a way to lean in the part's axes, along `right` and `up`.
static float3 peek(texture2d<float> t,uint role,float2 at,float2 per,float3 right,float3 up,float width) {
 float2 size=float2(t.get_width(),t.get_height());
 float3 c=t.sample(REPEAT,float2(at.x,1-at.y),level(level_of(max(per.x*size.x,per.y*size.y)*width))).rgb;
 if(role==0) return select(1.055f*pow(c,1.0f/2.4f)-0.055f,12.92f*c,c<=0.0031308f);
 if(role==2) { float2 a=c.xy*2-1; return (right*a.x+up*a.y)/sqrt(max(1-dot(a,a),0.04f)); }
 return c;
}
static float3 picture(Step x,Step more,float3 p,float3 n,float width,Sheet s,device const Images& pixels) {
 texture2d<float> t=pixels.files[more.code.x].t;
 uint role=more.code.y, lay=(x.code.w>>4)&7;
 bool once=x.code.w&256;
 float3 axis=x.data.xyz;
 float2 per=x.data.w*float2(1,1/more.data.w);
 float around=more.data.x, a=cos(more.data.y), b=sin(more.data.y), start=more.data.z;
 if(lay==0) {
  float3 w=abs(n), sum=0;
  w*=w; w*=w; w*=w; w=max(w/(w.x+w.y+w.z)-0.05f,0.f);
  w/=w.x+w.y+w.z;
  for(uint k=0;k<3;k++) if(w[k]>0) {
   float3 face=0;
   face[k]=n[k]<0 ? -1 : 1;
   float3 u=upward(face), r=cross(u,face), right=r*a+u*b, up=u*a-r*b;
   float2 at=float2(dot(p,right),dot(p,up))*per+0.5f;
   if(!once || all(at==saturate(at))) sum+=w[k]*peek(t,role,at,per,right,up,width);
  }
  return sum;
 }
 if(lay==4) {
  float2 uv=s.uv+float2(dot(s.gu,p-s.p),dot(s.gv,p-s.p)), at=(float2(uv.x,1-uv.y)-0.5f)*around;
  at=float2(at.x*a+at.y*b,at.y*a-at.x*b)+0.5f;
  if(once && any(at!=saturate(at))) return 0;
  float3 r=length_squared(s.gu)>0 ? normalize(s.gu) : 0, u=length_squared(s.gv)>0 ? -normalize(s.gv) : 0;
  return peek(t,role,at,s.dense*around,r*a+u*b,u*a-r*b,width);
 }
 float3 u=upward(axis), r=cross(u,axis);
 if(lay==1) {
  float3 right=r*a+u*b, up=u*a-r*b;
  float2 at=float2(dot(p,right),dot(p,up))*per+0.5f;
  // A single marking stays on the side it was put on.
  if(once && (dot(n,axis)<=0 || any(at!=saturate(at)))) return 0;
  return peek(t,role,at,per,right,up,width);
 }
 float2 q=float2(dot(p,r),dot(p,u));
 float turn=atan2(q.y,q.x)/(2*M_PI_F), far=max(length(q),1e-6f), ahead=abs(dot(n,axis));
 float3 out=(r*q.x+u*q.y)/far, side=cross(axis,out);
 per.x=around/(2*M_PI_F*far);
 if(lay==3) {
  float seen=smoothstep(0.3f,0.6f,ahead), y=(far-start)*per.y, way=dot(n,axis)<0 ? 1 : -1;
  if(seen<=0 || (once && (y<0 || y>1))) return 0;
  return seen*peek(t,role,float2(way*turn*around,y),per,side*way,out,width);
 }
 float seen=1-smoothstep(0.75f,0.95f,ahead), y=(dot(p,axis)-start)*per.y;
 if(once && (seen<=0 || y<0 || y>1)) return 0;
 return (once ? seen : 1)*peek(t,role,float2(turn*around,y),per,side,axis,width);
}

#define WORLD_PARAMS device const Vertex* v,device const Instance* objects,instance_acceleration_structure scene,device const uint* indices,device const Maps* maps,device const Images& pixels,device const Step* steps,device const uint* parts,device const Rest* rests,device const float4* copies
#define WORLD v,objects,scene,indices,maps,pixels,steps,parts,rests,copies
struct Spot { float3 p,n; Hit hit; float width; uint rays; bool still; Sheet sheet; };
// How closed in a point is: short rays out of it. How near an edge: short rays along the surface
// just below it, which leave a part only where it ends or turns sharply. A viewport frame looks the
// same ways at every pixel, so it has no noise; a still takes new ways with every sample.
static float corners(Spot s,float reach,thread uint& seed,WORLD_PARAMS) {
 float sum=0;
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle);
 for(uint i=0;i<s.rays;i++) {
  float2 u=s.still ? float2((float(i)+0.5f)/float(s.rays),fract(float(i)*0.61803399f)) : float2(random(seed),random(seed));
  auto h=q.intersect(ray(s.hit.p+s.hit.n*0.0002f,sampleDir(s.hit.n,sqrt(1-u.x),2*M_PI_F*u.y),0.0001f,reach),scene,SOLID);
  if(h.type!=intersection_type::none) { float t=h.distance/reach; sum+=1-t*t; }
 }
 return saturate(1.35f*sum/float(s.rays));
}
static float edges(Spot s,float reach,thread uint& seed,WORLD_PARAMS) {
 float3 t=tangent(s.hit.n), b=cross(s.hit.n,t);
 float sum=0, turn=s.still ? 0 : random(seed);
 for(uint i=0;i<s.rays;i++) {
  float a=2*M_PI_F*(float(i)+turn)/float(s.rays);
  Hit h;
  float3 o=s.hit.p-s.hit.n*reach*0.25f, d=cos(a)*t+sin(a)*b;
  if(trace(scene,o,d,h,v,objects,indices,maps,pixels,parts,rests,copies) && !h.front) sum+=saturate(1-distance(o,h.p)/reach);
 }
 return saturate(2.2f*sum/float(s.rays));
}

// A step's source: a register, or one of the constants its rows begin with.
static float3 input(Step x,uint shift,device const Step* rows,thread const float3* r) {
 uint at=(x.code.z>>shift)&0xff;
 return at&0x80 ? rows[at&0x7f].data.xyz : r[at];
}
// The steps that need nothing but the point: patterns and arithmetic. False for any other.
static bool work(Step x,device const Step* code,thread uint& i,device const Step* rows,thread const float3* r,float3 p,float3 n,float width,
 Sheet s,device const Images& pixels,thread float3& y) {
 float4 k=x.data;
 float3 a=0;
 if((x.code.x>=6 && x.code.x<=14) || x.code.x==23) a=input(x,0,rows,r);
 else if(x.code.w&1) a=input(x,0,rows,r);
 else a=p;
 switch(x.code.x) {
 case 1: y=p; break;
 case 2: y=noise(a,k.x,k.y,k.z,width); break;
 case 3: y=cells(a,k.x,k.y,k.z,width); break;
 case 4: y=scratches(a,n,k.x,k.y,k.z,width); break;
 case 5: y=brushed(a,k.xyz,k.w,(x.code.w&2)!=0,width); break;
 case 6: y=a+input(x,8,rows,r); break;
 case 7: y=a-input(x,8,rows,r); break;
 case 8: y=a*input(x,8,rows,r); break;
 case 9: y=mix(a,input(x,8,rows,r),input(x,16,rows,r).x); break;
 case 10: y=pow(max(a,0.0f),input(x,8,rows,r).x); break;
 case 11: y=min(a,input(x,8,rows,r)); break;
 case 12: y=max(a,input(x,8,rows,r)); break;
 case 13: { float t=saturate((a.x-k.x)/(k.y-k.x)); y=t*t*(3-2*t); break; }
 case 19: case 20: case 21: y=laid(x.code.x,x.code.w>>4,a,n,k.xyz,k.w,code[++i].data,width); break;
 case 22: { uint more=++i; if(PICTURED) y=picture(x,code[more],a,n,width,s,pixels); break; }
 case 23: y=dot(a,input(x,8,rows,r)); break;
 case 14: {
  y=code[i+1].data.xyz;
  for(uint j=1;j<x.code.w;j++) {
   float4 c0=code[i+j].data, c1=code[i+j+1].data;
   if(a.x>c0.w) y=mix(c0.xyz,c1.xyz,saturate((a.x-c0.w)/(c1.w-c0.w)));
  }
  i+=x.code.w;
  break;
 }
 default: return false;
 }
 return true;
}
// The height at a point of the part, in metres as its nodes give it, without what is finer than `width`.
static float height(device const Step* rows,uint counts,float3 p,float3 n,float width,Sheet s,device const Images& pixels) {
 uint numbers=counts&0xffff, count=counts>>16;
 float3 r[12];
 device const Step* code=rows+numbers;
 for(uint i=0;i<count;i++) {
  Step x=code[i];
  if(x.code.x==18) return input(x,0,rows,r).x;
  float3 y=0;
  work(x,code,i,rows,r,p,n,width,s,pixels,y);
  r[x.code.y]=y;
 }
 return 0;
}
// Runs one part of a material's program and returns the height it ends in, if it has one.
static float run(device const Step* rows,uint counts,Spot s,thread Mat& m,thread float3& glow,thread float& power,thread float3& tilt,thread uint& seed,WORLD_PARAMS) {
 uint numbers=counts&0xffff, count=counts>>16;
 float3 r[12];
 device const Step* code=rows+numbers;
 for(uint i=0;i<count;i++) {
  Step x=code[i];
  float4 k=x.data;
  float3 y=0;
  if(!work(x,code,i,rows,r,s.p,s.n,s.width,s.sheet,pixels,y)) switch(x.code.x) {
  case 15: y=corners(s,k.x,seed,WORLD); break;
  case 16: y=edges(s,k.x,seed,WORLD); break;
  case 17: y=saturate(dot(s.hit.n,k.xyz)); break;
  case 18: {
   float3 o=input(x,0,rows,r);
   switch(x.code.w) {
   case 0: m.albedo=linearRGB(saturate(o)); break;
   case 1: m.rough=clamp(o.x,0.035f,1.f); break;
   case 2: m.metal=saturate(o.x); break;
   case 3: glow=linearRGB(saturate(o)); break;
   case 4: power=max(o.x,0.f); break;
   case 5: m.trans=saturate(o.x); break;
   case 6: m.ior=clamp(o.x,1.f,3.f); break;
   case 7: m.coat=saturate(o.x); break;
   case 8: m.coatRough=saturate(o.x); break;
   case 9: m.aniso=saturate(o.x); break;
   case 10: m.frost=saturate(o.x); break;
   case 11: tilt=o; break;
   case 12: m.fuzz=saturate(o.x); break;
   case 13: m.fuzzRough=saturate(o.x); break;
   case 14: m.sub=saturate(o.x); break;
   default: return o.x;
   }
   continue;
  }
  default: break;
  }
  r[x.code.y]=y;
 }
 return 0;
}
static float3x3 axes(device const Instance& o) {
 return float3x3(normalize(o.model[0].xyz),normalize(o.model[1].xyz),normalize(o.model[2].xyz));
}
// From the axes in which a part's patterns lie to the world.
static float3x3 axes(Hit h,device const Instance& o,device const Maps* maps) {
 if(DEEP && maps[h.id].rest.x&4) return h.turn;
 if(!TURNED) return axes(o);
 float3x3 m=spun(h,float3x3(o.model[0].xyz,o.model[1].xyz,o.model[2].xyz));
 return float3x3(normalize(m[0]),normalize(m[1]),normalize(m[2]));
}
static void lay(thread Mat& m,Hit h,device const Instance& o,device const Maps* maps,device const Step* rows,float3x3 turn) {
 float3 g=turn*rows[1].data.xyz, t=!(rows[0].code.x&1) ? g : cross(g,DEEP && maps[h.id].rest.x&4 ? turn*h.q : h.p-home(h,o));
 t-=m.n*dot(m.n,t);
 m.t=length_squared(t)>1e-10f ? normalize(t) : tangent(m.n);
}
// What every point of the surface shares: its coat, stretch and frost, and what makes it cloth or skin.
static bool cover(thread Mat& m,Hit h,device const Maps* maps,device const Step* steps) {
 m.n=h.n; m.t=tangent(h.n); m.coat=0; m.coatRough=0.03f; m.aniso=0; m.frost=0;
 if(SOFT) { m.fuzz=0; m.sub=0; }
 uint at=maps[h.id].span.y;
 if(!at) return false;
 float4 k=steps[at].data;
 m.coat=k.x; m.coatRough=k.y; m.aniso=k.z; m.frost=k.w;
 if(SOFT && steps[at].code.y&2) {
  uint4 soft=steps[at+1].code;
  float4 dye=unpack_unorm4x8_to_float(soft.x);
  float2 more=unpack_unorm2x16_to_float(soft.y);
  m.fuzz=dye.w; m.dye=dye.xyz*dye.xyz; m.fuzzRough=more.x;
  m.sub=more.y; m.reach=as_type<float>(soft.z)*unpack_unorm4x8_to_float(soft.w).xyz;
 }
 return true;
}
// Bumps finer than `width` no longer tilt the light, so they roughen it instead. A material knows for
// each width how much slope is lost (its variance one way) and on how much of the surface: noise loses
// a little everywhere, a groove everything at its edges. A still picks for every sample whether the
// spot has lost any, a viewport frame takes the middle.
constant float FINEST=0.00002f;
static float blunt(float rough,device const Step* rows,float width,bool steady,thread uint& seed,device const Images& pixels) {
 uint at=rows[0].code.z;
 if(!at) return rough;
 float x=clamp(log2(width/FINEST),0.f,14.999f);
 uint i=uint(x);
 float2 f=mix(pixels.fades[16*at+i],pixels.fades[16*at+i+1],x-float(i));
 if(f.x<=0) return rough;
 float more=steady ? f.x*f.y : random(seed)<f.y ? f.x/f.y : 0, a=rough*rough;
 return min(1.f,sqrt(sqrt(a*a+2*more)));
}
// A bumped normal that still faces the viewer.
static float3 lean(float3 n,float3 view) {
 float l=dot(n,view);
 return l<0.02f ? normalize(n+view*(0.02f-l)) : n;
}
// The normal of a surface with relief: the slope of its whole height, on the surface before it moved.
// `turn` takes that surface's axes to the world.
static void engrave(thread Mat& m,Hit h,float3 view,device const Step* part,uint counts,float gain,float3 p,float width,float3x3 turn,float3 n,
 float3 tilt,device const Images& pixels) {
 float e=max(width*0.6f,0.00001f);
 float3 t=tangent(n), b=cross(n,t);
 Sheet s=sheet(h,p);
 float level=height(part,counts,p,n,width,s,pixels);
 float2 slope=float2(height(part,counts,p+t*e,n,width,s,pixels),height(part,counts,p+b*e,n,width,s,pixels))-level;
 slope*=gain/e;
 // Walls of a groove are steep, but no wall leans back.
 slope*=min(1.f,8/max(length(slope),1e-6f));
 float3 bumped=turn*normalize(n+tilt-t*slope.x-b*slope.y);
 m.n=dot(turn*n,h.n)<0 ? -bumped : bumped;
 // Relief finer than the triangles only tilts the light. Its pits are darker for it.
 float wide=h.size>0 ? h.size : width*6;
 if(width<wide*0.7f) {
  float deep=(height(part,counts,p,n,wide,s,pixels)-level)*gain;
  m.albedo*=1-0.7f*saturate(deep/(wide*0.5f));
 }
 m.n=lean(m.n,view);
}
// Gives a hit the rest of its material: coat, grain, frost, and what its program says.
static void dress(thread Mat& m,Hit h,float3 view,float width,uint rays,bool still,thread uint& seed,WORLD_PARAMS) {
 if(!cover(m,h,maps,steps)) return;
 uint4 span=maps[h.id].span;
 device const Step* rows=steps+span.y;
 device const Instance& o=objects[h.id];
 float3x3 turn=axes(h,o,maps);
 float3 off=h.p-home(h,o);
 uint rest=DEEP ? maps[h.id].rest.x : 0;
 if(span.z>>16 || span.w>>16) {
  Spot s={off*turn,h.n*turn,h,width/sqrt(max(0.15f,dot(h.n,view))),rays,still};
  if(rest) { s.p=h.q; s.n=h.m; }
  if(PICTURED) s.sheet=sheet(h,s.p);
  float3 glow=linearRGB(o.emission.rgb), color=m.albedo, tilt=0;
  float2 wide=across(h,s.width);
  float power=o.params.y;
  device const Step* part=rows+2;
  if(span.z>>16) {
   run(part,span.z,s,m,glow,power,tilt,seed,WORLD);
   if(any(color!=m.albedo)) m.albedo*=mapRGB(pixels,maps[h.id].color,h.uv,wide);
   m.emission=glow*power*mapRGB(pixels,maps[h.id].emission,h.uv,wide);
   if(PICTURED && any(tilt!=0)) m.n=lean(normalize(h.n+turn*tilt),view);
  }
  if(span.w>>16) {
   part+=(span.z&0xffff)+(span.z>>16);
   if(DEEP && rows[1].data.w>0) {
    engrave(m,h,view,part,span.w,rows[1].data.w,s.p,s.width,rest ? turn : float3x3(1),rest ? h.m : h.n,PICTURED ? (rest ? tilt : turn*tilt) : float3(0),pixels);
    m.rough=blunt(m.rough,rows,s.width,still,seed,pixels);
    lay(m,h,o,maps,rows,turn);
    return;
   }
   float e=max(s.width*0.6f,0.00004f), level[3];
   float3 way[2]={m.t,cross(h.n,m.t)}, p=s.p;
   for(uint i=0;i<3;i++) {
    if(i) s.p=p+way[i-1]*turn*e;
    level[i]=run(part,span.w,s,m,glow,power,tilt,seed,WORLD);
   }
   float2 slope=clamp(float2(level[1]-level[0],level[2]-level[0])/e,-1.5f,1.5f);
   m.n=lean(normalize((PICTURED ? h.n+turn*tilt : h.n)-way[0]*slope.x-way[1]*slope.y),view);
  }
  m.rough=blunt(m.rough,rows,s.width,still,seed,pixels);
 }
 lay(m,h,o,maps,rows,turn);
}

// MARK: What bumps lose. For every material with bumps, their slopes are taken at the same points of
// one of its surfaces, at 16 widths that double from FINEST on.
struct FadeJob { device float2* out; uint object,count,row,spare; };
// The tilt that a normal map gives, without the rest of its part of the program.
static float3 slant(device const Step* rows,uint counts,float3 p,float3 n,float width,Sheet s,device const Images& pixels) {
 uint numbers=counts&0xffff, count=counts>>16;
 float3 r[12];
 device const Step* code=rows+numbers;
 for(uint i=0;i<count;i++) {
  Step x=code[i];
  if(x.code.x==18) { if(x.code.w==11) return input(x,0,rows,r); continue; }
  float3 y=0;
  if(!work(x,code,i,rows,r,p,n,width,s,pixels,y) && x.code.x==17) y=saturate(dot(n,x.data.xyz));
  r[x.code.y]=y;
 }
 return 0;
}
static float2 slope(device const Step* rows,uint4 span,float3 p,float3 n,float width,Sheet s,device const Images& pixels) {
 float3 t=tangent(n), b=cross(n,t);
 device const Step* part=rows+2;
 float2 sum=0;
 if(span.z>>16 && rows[0].code.w) { float3 x=slant(part,span.z,p,n,width,s,pixels); sum=-float2(dot(x,t),dot(x,b)); }
 if(span.w>>16) {
  part+=(span.z&0xffff)+(span.z>>16);
  float gain=rows[1].data.w, e=max(width*0.6f,gain>0 ? 0.00001f : 0.00004f);
  float2 k=(float2(height(part,span.w,p+t*e,n,width,s,pixels),height(part,span.w,p+b*e,n,width,s,pixels))-height(part,span.w,p,n,width,s,pixels))/e;
  sum+=gain>0 ? k*gain*min(1.f,8/max(length(k*gain),1e-6f)) : clamp(k,-1.5f,1.5f);
 }
 return sum;
}
kernel void studioFades(device const Vertex* v [[buffer(0)]],device const Instance* objects [[buffer(2)]],device const uint* indices [[buffer(4)]],
 device const Maps* maps [[buffer(10)]],device const Images& pixels [[buffer(11)]],constant FadeJob* jobs [[buffer(12)]],device const Step* steps [[buffer(14)]],
 device const Rest* rests [[buffer(16)]],uint2 group [[threadgroup_position_in_grid]],uint lane [[thread_index_in_threadgroup]]) {
 threadgroup float4 sums[128];
 FadeJob job=jobs[group.y];
 uint4 span=maps[job.object].span, rest=maps[job.object].rest;
 device const Step* rows=steps+job.row;
 device const Instance& o=objects[job.object];
 float3 scale=sizes(o);
 float width=FINEST*exp2(float(group.x));
 uint seed=lane*2654435761u+1;
 float4 sum=0;
 for(uint i=0;i<16;i++) {
  // Of a few triangles the larger ones are likelier, as they show more of the surface.
  float all=0;
  uint3 at=0;
  for(uint j=0;j<8;j++) {
   uint k=span.x+3*min(uint(random(seed)*float(job.count)),job.count-1);
   uint3 one=uint3(indices[k],indices[k+1],indices[k+2]);
   float3 a=v[one.x].p.xyz*scale;
   float area=length(cross(v[one.y].p.xyz*scale-a,v[one.z].p.xyz*scale-a));
   all+=area;
   if(random(seed)*all<=area) at=one;
  }
  float x=sqrt(random(seed)), y=random(seed);
  float3 w=float3(1-x,x*(1-y),x*y), p, n;
  Vertex a=v[at.x], b=v[at.y], c=v[at.z];
  if(rest.x) {
   Rest ra=rests[at.x+rest.y], rb=rests[at.y+rest.y], rc=rests[at.z+rest.y];
   p=float3(ra.p)*w.x+float3(rb.p)*w.y+float3(rc.p)*w.z;
   n=normalize(unpackNormal(ra.n)*w.x+unpackNormal(rb.n)*w.y+unpackNormal(rc.n)*w.z);
   if((rest.x&6)==4) { p*=scale; n=normalize(n/scale); }
  } else {
   p=(a.p.xyz*w.x+b.p.xyz*w.y+c.p.xyz*w.z)*scale;
   n=normalize((a.n.xyz*w.x+b.n.xyz*w.y+c.n.xyz*w.z)/scale);
  }
  Hit h;
  h.id=job.object;
  h.uv=float2(a.p.w,a.n.w)*w.x+float2(b.p.w,b.n.w)*w.y+float2(c.p.w,c.n.w)*w.z;
  unfold(h,at,v,objects,maps,rests);
  Sheet s=sheet(h,p);
  float2 whole=slope(rows,span,p,n,FINEST,s,pixels), left=slope(rows,span,p,n,width,s,pixels);
  float gone=length_squared(whole-left);
  sum+=float4(length_squared(whole),length_squared(left),gone,gone*gone);
 }
 sums[lane]=sum;
 threadgroup_barrier(mem_flags::mem_threadgroup);
 if(lane) return;
 sum=0;
 for(uint i=0;i<128;i++) sum+=sums[i]/2048.f;
 // The loss is even when its size varies as chance has it, which is what a square of 2 stands for.
 float lost=max(0.f,sum.x-sum.y)*0.5f, share=clamp(2*sum.z*sum.z/max(sum.w,1e-20f),0.02f,1.f);
 job.out[group.x]=float2(lost>1e-7f ? lost : 0,share);
}

// MARK: Remembered points. Patterns and wear are the same for a spot of a part in every frame, so
// the viewport works each out once, for a cell about a pixel wide on the part, and keeps it while
// the camera and the part move. An entry is three words and a tag: 28 bits of its key and the frame
// that last wanted it. A frame claims a slot at most once, by its tag, and never one it needs itself.
static uint2 cell(uint id,float3 p,float3 n,float width,uint generation) {
 float size=exp2(round(log2(max(width,1e-7f))));
 // Moved off the surface, so that a flat face does not lie on the border of two cells.
 uint3 h=scramble(uint3(int3(floor(p/size+n*0.31f))));
 h=scramble(h^uint3(id,as_type<uint>(size),generation));
 return uint2(h.x,(h.y|16u)&~15u);
}
constant uint PROBES=8;
static bool recall(device const uint4* memory,uint4 where,uint2 key,thread uint3& found) {
 for(uint i=0;i<PROBES;i++) {
  uint4 e=memory[(key.x+i)&where.x];
  if((e.w&~15u)==key.y) { found=e.xyz; return true; }
 }
 return false;
}
static bool recall(device const atomic_uint* memory,uint4 where,uint2 key,thread uint3& found) {
 for(uint i=0;i<PROBES;i++) {
  device const atomic_uint* e=memory+4*((key.x+i)&where.x);
  if((atomic_load_explicit(e+3,memory_order_relaxed)&~15u)!=key.y) continue;
  for(uint j=0;j<3;j++) found[j]=atomic_load_explicit(e+j,memory_order_relaxed);
  return true;
 }
 return false;
}
// The slot to fill, or -1 when another thread has the point or there is no room.
static int claim(device atomic_uint* memory,uint4 where,uint2 key) {
 uint mine=key.y|where.z;
 for(uint i=0;i<PROBES;i++) {
  device atomic_uint* tag=memory+4*((key.x+i)&where.x)+3;
  uint old=atomic_load_explicit(tag,memory_order_relaxed);
  if((old&~15u)==key.y) { if(old!=mine) atomic_store_explicit(tag,mine,memory_order_relaxed); return -1; }
 }
 // What a mirror shows is wanted every fourth frame only, so a point goes after four, or sooner when
 // there is no other room.
 for(uint least=4;least;least=least==4 ? 1 : 0) for(uint i=0;i<PROBES;i++) {
  uint slot=(key.x+i)&where.x;
  device atomic_uint* tag=memory+4*slot+3;
  uint old=atomic_load_explicit(tag,memory_order_relaxed);
  while(old==0 || (where.z+15-(old&15u))%15>=least)
   if(atomic_compare_exchange_weak_explicit(tag,&old,mine,memory_order_relaxed,memory_order_relaxed)) return int(slot);
  if(old==mine) return -1;
 }
 return -1;
}
static void remember(device atomic_uint* memory,int slot,uint3 v) {
 for(uint i=0;i<3;i++) atomic_store_explicit(memory+4*slot+i,v[i],memory_order_relaxed);
}
// Set a second entry of a point apart, and one that is only good enough for a reflection.
constant uint2 MORE=uint2(0x5bd1e995u,0x9e3779b0u), MIRRORED=uint2(0x2c1b3c6du,0x297a2d30u);
static uint3 pack(Mat m,Hit h,float3x3 turn) {
 return uint3(pack_float_to_unorm4x8(float4(sqrt(saturate(m.albedo)),m.rough)),
  pack_float_to_unorm4x8(float4(m.metal,m.coat,m.coatRough,m.frost)),
  pack_float_to_snorm4x8(float4(clamp((m.n-h.n)*turn,-1.f,1.f),m.trans)));
}
static void unpack(thread Mat& m,Hit h,float3x3 turn,uint3 e) {
 float4 a=unpack_unorm4x8_to_float(e.x), b=unpack_unorm4x8_to_float(e.y), d=unpack_snorm4x8_to_float(e.z);
 m.albedo=a.xyz*a.xyz; m.rough=max(a.w,0.035f);
 m.metal=b.x; m.coat=b.y; m.coatRough=b.z; m.frost=b.w;
 m.n=normalize(h.n+turn*d.xyz);
 m.trans=saturate(d.w);
}
// A hit in the viewport. A spot that was not found keeps the material's average.
static void glance(thread Mat& m,Hit h,float3 view,float width,uint blur,uint2 salt,constant Config& c,device const Instance* objects,
 device const Maps* maps,device const Step* steps,device const uint4* memory) {
 if(!cover(m,h,maps,steps)) return;
 uint4 span=maps[h.id].span;
 device const Step* rows=steps+span.y;
 device const Instance& o=objects[h.id];
 float3x3 turn=axes(h,o,maps);
 if(span.z>>16 || span.w>>16) {
  float3 at=(h.p-home(h,o))*turn, side=h.n*turn;
  if(DEEP && maps[h.id].rest.x) { at=h.q; side=h.m; }
  uint era=c.memory.y+blur+(rows[0].code.x>>1);
  uint2 key=cell(TURNED ? h.which : h.id,at,side,width,era)^salt;
  uint3 e;
  bool known=recall(memory,c.memory,key,e);
  if(!known) {
   // A point that is found in two ways differs by a hair, more along the surface the flatter it is
   // seen. Near a border that means the next cell.
   float lean=dot(h.n,view);
   float3 u=(view-h.n*lean)*turn;
   u=length_squared(u)>1e-8f ? normalize(u) : tangent(side);
   float3 w=cross(side,u)*width*0.02f;
   u*=width*0.02f/max(0.05f,lean);
   for(uint i=0;!known && i<4;i++) {
    key=cell(TURNED ? h.which : h.id,at+(i&1 ? u : -u)+(i&2 ? w : -w),side,width,era)^salt;
    known=recall(memory,c.memory,key,e);
   }
  }
  if(known) {
   unpack(m,h,turn,e);
   if(rows[0].code.y&1 && recall(memory,c.memory,key^MORE,e)) {
    float4 glow=unpack_unorm4x8_to_float(e.x), rest=unpack_unorm4x8_to_float(e.z);
    m.emission=glow.xyz*as_type<float>(e.y);
    m.ior=1+2*rest.x; m.aniso=rest.y;
    if(SOFT) { m.fuzz=glow.w; m.fuzzRough=rest.z; m.sub=rest.w; }
   }
  }
 }
 lay(m,h,o,maps,rows,turn);
}
static float speck(int i) { uint h=uint(i)*2654435761u; h^=h>>15; h*=2246822519u; return float((h^(h>>13))&0xffff)/65535.f; }
// The rubber that tyres have left at a point of the road, in J/m², up to where it is black: all marks that lie over it together. `width` is what a pixel covers.
constant float BLACK=12000;
static float rubber(float3 p,float width,constant Config& c) {
 float sum=0;
 for(uint k=0;k<c.traces.x;k++) {
  device const Trail& t=c.trails[k];
  float3 q=(t.into*float4(p,1)).xyz;
  int2 at=int2(floor(q.xz*8));
  uint square=(uint(at.x)&0xffff)|(uint(at.y)<<16), h=square*2654435761u;
  h^=h>>15; h*=2246822519u;
  float soft=clamp(width,0.012f,0.06f);
  for(uint i=t.heads[h&t.mask];i!=~0u && sum<BLACK;) {
   SkidLink l=t.links[i];
   i=l.next;
   if(l.square!=square || l.mark>=t.count) continue;
   SkidMark m=t.marks[l.mark];
   // How far the point is past the first edge and before the second: neighbours share an edge, so that no point is in both or in neither.
   float2 a=q.xz-m.from.xz, b=q.xz-m.to.xz, ea=m.edges.xy, eb=m.edges.zw;
   float past=ea.x*a.y-ea.y*a.x, before=eb.y*b.x-eb.x*b.y;
   float2 way=m.to.xz-m.from.xz;
   if(ea.x*way.y-ea.y*way.x<0) { past=-past; before=-before; }
   if(past<0 || before<=0) continue;
   past*=rsqrt(dot(ea,ea)); before*=rsqrt(dot(eb,eb));
   float along=past/(past+before);
   float2 e=mix(ea,eb,along), off=q.xz-mix(m.from.xz,m.to.xz,along);
   float ends=length(e), side=dot(off,e)/ends, x=abs(side);
   if(x>ends+soft) continue;
   float over=saturate((min(x+soft*0.5f,ends)-max(x-soft*0.5f,-ends))/soft);
   // Stones that stand out take more of it: streaks a centimetre wide, along the way it slid.
   float row=side*110+37, streak=mix(speck(int(floor(row))),speck(int(floor(row))+1),smoothstep(0.f,1.f,fract(row)));
   streak=mix(0.35f+1.3f*streak,1.f,saturate(width*60-0.2f));
   if(abs(q.y-mix(m.from.y,m.to.y,along))<0.03f) sum+=over*streak*mix(m.from.w,m.to.w,along);
  }
 }
 return min(sum,BLACK);
}
// Wood that burns turns brown and then to char, which cracks into small squares. It glows where it is hot, more in the cracks, and where it has burnt a while
// ash lies on it.
static void burnt(thread Mat& m,float3 p,float width,device const Instance& o,device const Charred& b) {
 // `normal` is the other way round and upside down, so this leads back from the world.
 float3 on=float3(dot(o.normal[0],float4(p,1)),dot(o.normal[1],float4(p,1)),dot(o.normal[2],float4(p,1)));
 float3 at=on*b.scale.xyz-b.from.xyz-0.5f, f=fract(at), q=at*b.scale.w;
 int3 low=int3(floor(at));
 float4 is=0;
 float sum=0;
 for(int k=0;k<8;k++) {
  int3 a=int3(k&1,(k>>1)&1,k>>2), g=low+a;
  if(any(g<0) || any(g>=int3(b.count.xyz))) continue;
  uint point=b.cubes.read(uint3(g)).x;
  float3 near=select(1-f,f,bool3(a));
  float part=near.x*near.y*near.z;
  if(!point || part<=0) continue;
  is+=part*float4(b.points[point-1]);
  sum+=part;
 }
 if(sum<=0) return;
 is/=sum;
 float brown=saturate(4*is.y), black=smoothstep(0.15f,0.75f,is.y);
 if(brown>0) {
  // Cracks a centimetre apart, with finer ones between them.
  float rough=noise(q,55,3,0.6f,width), split=cells(q+0.004f*(rough-0.5f),85,0.75f,1,width), fine=cells(q,240,0.9f,1,width);
  float face=smoothstep(0.02f,0.3f,split)*mix(0.75f,1.f,smoothstep(0.02f,0.35f,fine));
  float ash=black*saturate(3.5f*is.z-0.35f+0.9f*(rough-0.5f))*(0.35f+0.65f*face);
  m.albedo=mix(m.albedo*mix(float3(1),float3(0.42f,0.27f,0.17f),brown),float3(0.028f,0.026f,0.025f)*(0.25f+0.75f*face),black);
  m.albedo=mix(m.albedo,float3(0.42f,0.4f,0.38f)*(0.7f+0.3f*face),ash);
  m.metal*=1-black; m.rough=mix(m.rough,0.72f,black);
  if(LAYERED) { m.coat*=1-black; m.aniso*=1-black; }
  if(is.x>0.7f) {
   // Air gets into the cracks, and they lose less heat. On the whole it gives off as much as if it were as hot all over.
   float hot=1000*is.x+90*(1.03f-face)+110*(rough-0.5f);
   m.emission+=COALS*b.from.w*glowing(hot)*(1-0.55f*ash);
  }
 }
}
// What a machine's state lays over a material: the marks of tyres, a colour, water, and light; and fire. It comes last, for it changes while the material stays.
static void stain(thread Mat& m,float3 p,float width,float own,device const Instance& o,constant Config& c) {
 if(BURNING && o.flags.w>>3) burnt(m,p,own,o,c.charred[(o.flags.w>>3)-1]);
 float4 tint=o.tint, state=o.state;
 if((o.flags.w&2) && c.traces.x) {
  float black=(1-exp(-rubber(p,width,c)/3000))/(1-exp(-BLACK/3000));
  m.albedo=mix(m.albedo,float3(0.022f),0.94f*black); m.rough=mix(m.rough,0.62f,black);
 }
 if(tint.w>0) {
  m.albedo=mix(m.albedo,linearRGB(tint.rgb),tint.w); m.metal*=1-tint.w; m.rough=mix(m.rough,0.6f,tint.w);
  if(LAYERED) { m.coat*=1-tint.w; m.aniso*=1-tint.w; }
 }
 if(state.w>0) {
  // The film throws light back into the stone, so that less comes out. Once it covers the grain it is a mirror.
  float wet=1-exp(-state.w/0.42f), film=saturate(state.w/1.5f);
  m.albedo*=1-0.55f*wet*(1-m.metal);
  if(LAYERED) { m.coat=max(m.coat,wet); m.coatRough=mix(0.3f,0.04f,film); m.rough=mix(m.rough,m.rough*0.7f,wet); }
  else m.rough=mix(m.rough,mix(0.35f,0.08f,film),wet);
 }
 m.emission+=state.rgb;
}
static uint strewn(int x,int y,int z) {
 uint h=uint(x)*0x9E3779B1u^uint(y)*0x85EBCA77u^uint(z)*0xC2B2AE3Du;
 h^=h>>15; h*=0x2C1B3C6Du; h^=h>>12; h*=0x297A2D39u;
 return h^(h>>15);
}
// How the rings that drops make tilt still water. Each square of 7 cm has those of two drops at a time, for 0.4 seconds each, which run at 23 cm a second.
static float2 rings(float2 p,float seconds,float rate) {
 float2 q=p/0.07f, tilt=0, cell=floor(q);
 float often=min(rate/20,1.f);
 for(int k=0;k<18;k++) {
  int x=int(cell.x)+k%3-1, z=int(cell.y)+k/3%3-1, which=k/9;
  float run=seconds/0.4f+float(strewn(x,z,which)&0xffff)/65536, turn=floor(run), age=run-turn;
  uint h=strewn(x,z,2+which+2*int(turn));
  if(float(h>>24)/256>=often) continue;
  float2 off=(q-float2(x,z)-float2(h&0xfff,(h>>12)&0xfff)/4096)*0.07f;
  float far=length(off), at=(far-0.092f*age)/0.006f;
  if(abs(at)>3) continue;
  tilt+=off/max(far,1e-4f)*(cos(2.2f*at)*exp(-0.5f*at*at)*(1-age)*(1-age)*(0.1f+0.3f*float(h>>28)/16));
 }
 return tilt;
}
// Rain on whatever is under the open sky. Water fills the grain of what it lies on, which gets darker and shines, and where it is deep it is a mirror with rings. `width` is what a pixel
// covers, `film` how many millimetres of water are taken care of already, and `d` where the look at it goes.
static void rained(thread Mat& m,thread Hit& h,float3 d,float width,float film,constant Config& c) {
 if(m.trans>0.5f || h.n.y<-0.3f) return;
 device const Rained& r=*c.rained;
 // A wall gets wet if there is no roof over the place just before it.
 float2 at=(h.p.xz-r.area.xy)*r.area.z+h.n.xz-0.5f, low=floor(at), t=at-low;
 float open=0, deep=0, lies=0;
 for(int k=0;k<4;k++) {
  int2 cell=int2(low)+int2(k&1,k>>1);
  float part=((k&1) ? t.x : 1-t.x)*((k>>1) ? t.y : 1-t.y);
  if(any(cell<0) || any(cell>=int2(r.size.xy))) { open+=part; continue; }
  float2 is=r.cells[cell.x+int(r.size.x)*cell.y];
  if(h.p.y<is.x-0.03f) continue;
  open+=part;
  if(h.n.y>0.7f && h.p.y<is.x+0.05f) { deep+=part*is.y; lies+=part; }
 }
 if(open<=0) return;
 deep=lies>0 ? deep/lies : r.falls.x*mix(0.3f,1.f,saturate(h.n.y));
 deep*=smoothstep(0.1f,0.9f,open);
 float wet=1-exp(-deep/0.2f), full=smoothstep(0.4f,1.6f,deep), rough=mix(min(m.rough,0.45f),0.03f,full);
 // What has a smooth skin takes no water in, so that it gets no darker.
 float drinks=smoothstep(0.25f,0.6f,m.rough)*(1-m.metal);
 if(LAYERED) drinks*=1-m.coat;
 m.albedo*=1-0.55f*max(wet-(1-exp(-film/0.42f)),0.f)*drinks;
 // The rings that are too small to be seen make it duller.
 float waves=smoothstep(0.8f,2.5f,deep)*step(0.7f,h.n.y), seen=saturate(1.5f-width/0.008f);
 if(waves>0) {
  if(seen>0) {
   // Seen from the side, the far slope of a wave hides behind the near one.
   float2 tilt=waves*seen*saturate(2*abs(dot(h.n,d)))*rings(h.p.xz,r.falls.y,r.falls.z);
   h.n=normalize(h.n-float3(tilt.x,0,tilt.y));
  }
  rough=sqrt(sqrt(rough*rough*rough*rough+0.004f*waves*(1-seen)*min(r.falls.z/20,1.f)));
 }
 if(LAYERED) {
  m.coatRough=m.coat>0 ? min(m.coatRough,mix(1.f,rough,wet)) : rough;
  m.coat=max(m.coat,wet);
  m.rough=mix(m.rough,m.rough*0.7f,wet);
 } else m.rough=min(m.rough,mix(m.rough,rough,wet));
}
static float3 F0(Mat m) { float r=(m.ior-1)/(m.ior+1); return mix(float3(r*r),m.albedo,m.metal); }
static float3 fresnel(float3 f,float cosA) { return f+(1-f)*pow(1-saturate(cosA),5.f); }
static float smith(float x,float a2) { return 2*x/(x+sqrt(a2+(1-a2)*x*x)); }
// How much a surface shines in the same light from all around, as rays find it: how far that is from `fresnel`'s F0*(1-q)+q, the
// first number times F0 and the second times q. A row for each roughness from 0 to 1, along it the root of the cosine at the viewer.
constant float2 SHINE[30]={
 {0.000,1.000},{0.000,1.000},{0.000,1.000},{0.000,1.000},{0.000,1.000},
 {0.382,0.493},{0.079,0.732},{-0.022,0.996},{0.005,1.060},{-0.002,1.359},
 {0.778,0.215},{0.392,0.274},{-0.042,0.472},{-0.053,0.978},{-0.014,2.800},
 {0.836,0.091},{0.509,0.108},{-0.057,0.183},{-0.208,0.436},{-0.162,2.800},
 {0.787,0.040},{0.442,0.045},{-0.148,0.071},{-0.404,0.161},{-0.453,1.730},
 {0.661,0.019},{0.309,0.020},{-0.308,0.030},{-0.605,0.053},{-0.699,0.791}};
// `fresnel` for light from all around: the rougher a surface, the less of it comes back, above all at a flat angle.
static float3 sheen(float3 f0,float rough,float cosA) {
 float x=min(sqrt(saturate(cosA))*4,3.999f), y=min(rough*5,4.999f), q=pow(1-saturate(cosA),5.f);
 uint i=uint(x)+5*uint(y);
 x=fract(x); y=fract(y);
 float2 s=mix(mix(SHINE[i],SHINE[i+1],x),mix(SHINE[i+5],SHINE[i+6],x),y);
 return f0*(1-q+s.x)+q*s.y;
}
static float3 sheen(Mat m,float cosA) { return sheen(F0(m),m.rough,cosA); }
// What frost adds to the light that a pane sends back, as the rays of a still find it. Much of what it turns aside cannot leave by the far side, and comes
// out by either. A row for each frost from 0 to 1, closer together where there is little of it, along it the cosine at the viewer raised to 0.7.
constant float FROST[49]={
 0.000,0.000,0.000,0.000,0.000,0.000,0.000,
 -0.066,0.132,0.038,0.000,0.001,-0.000,-0.000,
 -0.148,0.121,0.211,0.081,0.021,0.003,0.002,
 -0.323,-0.006,0.214,0.216,0.088,0.013,0.004,
 -0.477,-0.124,0.159,0.256,0.197,0.083,0.026,
 -0.630,-0.245,0.103,0.263,0.265,0.196,0.103,
 -0.672,-0.327,0.031,0.225,0.258,0.233,0.196};
// How much of the light from all around a pane sends back, by both of its sides and however often it goes to and fro between them. The rest comes through.
static float returned(Mat m,float cosA) {
 float x=saturate(cosA), f0=F0(m).x, near=fresnel(float3(f0),x).x, far=fresnel(float3(f0),sqrt(1-(1-x*x)/(m.ior*m.ior))).x;
 float all=near+(1-near)*far/(1+far);
 if(LAYERED && m.frost>0) {
  float y=min(12*m.frost/(1+m.frost),5.999f);
  x=min(6*pow(x,0.7f),5.999f);
  uint i=uint(x)+7*uint(y);
  x=fract(x);
  all+=mix(mix(FROST[i],FROST[i+1],x),mix(FROST[i+7],FROST[i+8],x),fract(y));
 }
 return saturate(all);
}
// Glass mirrors as its frost lets it, however rough the rest of the surface is.
static float polish(Mat m) { return LAYERED ? mix(m.rough,m.frost,m.trans) : GLASSY ? m.rough*(1-m.trans) : m.rough; }
// Where light from all around goes that a surface sends to a viewer at `v`: how much of it is its shine and that of its coat, what is left of what it
// scatters, and of what comes through it. `n` is the smooth normal, which the coat has. Glass that is `filled` has no far side there: something stands in it.
struct Portions { float3 shine,through; float coat,dull; };
static Portions portions(Mat m,float3 n,float3 v,bool filled=false) {
 float cosA=dot(LAYERED ? m.n : n,v);
 Portions s={sheen(F0(m),polish(m),cosA),0,0,1};
 if(LAYERED && m.coat>0) {
  // What lies under a coat gets what the coat leaves of the light on the way in, and shows what it leaves on the way out. What a smooth surface mirrors
  // goes in as flat as it comes out, and what a rough one does from all around.
  float out=fresnel(float3(0.04f),dot(n,v)).x;
  s.coat=m.coat*sheen(float3(0.04f),m.coatRough,dot(n,v)).x;
  s.dull=(1-m.coat*out)*(1-0.086f*m.coat);
  s.shine*=(1-m.coat*out)*(1-m.coat*mix(out,0.1f,smoothstep(0.1f,0.6f,m.rough)));
 }
 if(GLASSY && m.trans>0) {
  // Its colour is in what went through one side at least, and so out by another.
  float3 tint=m.albedo*m.albedo;
  float near=sheen(F0(m),polish(m),cosA).x;
  // Light that goes from facet to facet comes back as well.
  if(LAYERED) near*=1+m.frost*m.frost*(0.13f+0.35f*(1-cosA));
  float all=filled ? near : max(returned(m,cosA),near);
  s.shine=mix(s.shine,near+(all-near)*tint,m.trans);
  s.through=(1-all)*m.trans*tint;
  s.coat*=1-m.trans; s.dull*=1-m.trans;
 }
 return s;
}
// Where the light that it sends back comes from on average: `d` is where a mirror would show, and a rough surface gathers from all around `n`.
static float3 lean(float3 d,float3 n,float rough) {
 float up=dot(d,n), along=1-rough*rough;
 return d*along+n*(mix(up,0.62f,(1-along)*(3-2*rough))-up*along);
}
// The sky's light that a surface sends to a viewer at `v` as its shine, on average over where that comes from. `d` is where a mirror would show.
static float3 gathered(float3 d,float3 v,float3 n,float rough,float3 f0,constant Config& c,device const Images& pixels) {
 // The plain sky has just the mean light at the mean side.
 if(!SKYLIT) return env(lean(d,n,rough),c,pixels);
 float soft=softness(rough);
 if(soft<=0) return env(d,c,pixels);
 // The flatter it is seen, the more a shine is drawn out towards the viewer and away. So a copy is as blurred as the shine is across, and three
 // places in it, each a third of the light, lie along the way that it is long. Seen from above they are one.
 float a=rough*rough, nv=max(dot(n,v),0.001f);
 float3 t=v-n*nv, sum=0, all=0;
 float slant=length(t), most=0.25f*a*slant, across=min(nv+most,1.f), along=a*sqrt(1-across*across);
 t=slant>0.0001f ? t/slant : tangent(n);
 for(int k=-1;k<=1;k++) {
  float3 h=normalize(n+t*(0.894f*float(k)*along));
  float vh=dot(v,h);
  if(vh<=0.001f) continue;
  float3 l=2*vh*h-v;
  float wide=a*min(vh+most,1.f), nl=dot(n,l);
  if(nl<=0) {
   // Its middle lies in the ground, but not all of it.
   if(-nl>2*wide) continue;
   l=normalize(l+n*(0.02f-nl)); nl=dot(n,l);
  }
  float3 part=fresnel(f0,vh)*(smith(nl,a*a)*vh/dot(n,h));
  wide=sqrt(wide);
  sum+=part*softened(mix(l,normalize(lean(l,n,wide)),0.25f),wide,c); all+=part;
 }
 sum/=max(all,1e-6f);
 return soft<1 ? mix(env(d,c,pixels),sum,soft) : sum;
}
// What a surface scatters of the sky's light around `n`: all that its shine leaves.
static float3 scattered(Mat m,float3 n,constant Config& c,device const Images& pixels) {
 return m.albedo*(1-m.metal)*(1-F0(m))*skylight(n,c,pixels);
}
// How far a ray goes that hits nothing: no infinity, which fast maths may take for anything.
constant float NOTHING=1e6;
// What was shown, as `display` got it, as far as that can be told.
static float3 undisplay(float3 v,float exposure,float tone) {
 v=linearRGB(v);
 if(tone>0) {
  float peak=max3(v.x,v.y,v.z), start=0.76f, room=1-start;
  if(BURNING) v=select(v,room*room/(1-min(v,0.99f))+start-room,v>start);
  else if(peak>start) v*=(room*room/(1-min(peak,0.99f))+start-room)/peak;
  float low=min3(v.x,v.y,v.z);
  v+=low<0.04f ? 0.4f*sqrt(max(low,0.f))-low : 0.04f;
 } else v=v/max(1-v,0.01f);
 return v*exp2(-exposure);
}
// Smoke over what the viewport shows already.
static float3 behind(Cloud a,float3 shown,constant Config& c) {
 return a.left>0.9995f && !(BURNING && any(a.light>0)) ? shown : display(a.light+a.left*undisplay(shown,c.optical.x,c.look.x),c.optical.x,c.look.x);
}
// Whether a surface mirrors enough for the patterns in its reflection to be seen. How much of what is
// `away` metres off runs together in it, as a power of two of FINEST.
static bool mirrors(Mat m,float3 n,float3 view) {
 float3 s=sheen(m,dot(m.n,view));
 float coat=m.coat*fresnel(float3(0.04f),dot(n,view)).x;
 return max3(s.x,s.y,s.z)*(1-m.rough*m.rough)*(1-coat)+coat*(1-m.coatRough*m.coatRough)>0.05f;
}
static uint blurred(Mat m,float width,float away) {
 float rough=m.coat>0 ? m.coatRough : m.rough;
 return uint(max(1.f,round(log2((width+0.5f*rough*rough*away)/FINEST))));
}
// How many times as much a surface shines that mirrors a round lamp with a width as if all of its light came from its middle. The slopes that GGX has are
// points on a ball seen from its top, and a round patch of them is a round patch of that ball, so the mean over one has a formula. `k` is what GGX has
// squared under its line, and `wide` the square of half the lamp's radius.
static float disc(float k,float3 n,float3 v,float3 l,float3 h,float a2,float wide) {
 float nh=max(dot(n,h),0.001f), vh=max(dot(v,h),0.001f), size=nh*nh*a2;
 // Aslant the slopes that mirror the lamp are no circle: they reach further to the sides than towards the viewer, which shows best from there.
 float3 across=cross(v,l);
 float side=dot(n,across);
 side*=side/(max(length_squared(across),1e-9f)*size);
 k/=size; wide/=size*nh;
 float q=k-wide*k/(max(k-1-side,0.f)+vh*(vh*side+1)), s=sqrt(q*q+4*wide/vh);
 return 2*k*k/(s*(s+q));
}
// `sun` is for a lamp that is part of a picture of the sky: how much of the surface's own shine is asked for, of its coat's, and in z the square of half
// the lamp's radius as an angle.
static float3 bsdf(Mat m,float3 n,float3 v,float3 l,thread float& pdf,float3 sun=float3(1,1,0)) {
 float nv=max(dot(n,v),1e-5f),nl=max(dot(n,l),1e-5f);
 float3 h=normalize(v+l);
 float nh=saturate(dot(n,h)),vh=max(dot(v,h),1e-5f);
 float a=m.rough*m.rough,a2=a*a,k=nh*nh*(a2-1)+1;
 float D=a2/(M_PI_F*k*k);
 if(sun.z>0) D*=disc(k,n,v,l,h,a2,sun.z);
 float3 F=fresnel(F0(m),vh);
 float spec=0.5f+0.5f*m.metal;
 pdf=mix(nl/M_PI_F,D*nh/(4*vh),spec);
 return (1-F)*m.albedo*(1-m.metal)/M_PI_F + sun.x*F*D*smith(nv,a2)*smith(nl,a2)/(4*nv*nl);
}
// The sky's light behind frosted glass, where a clear one would show it along `d`. `n` faces the viewer.
static float3 frostedSky(float3 d,float3 n,float frost,constant Config& c,device const Images& pixels) {
 if(!SKYLIT) return env(lean(d,-n,frost),c,pixels);
 // Going in and out by a rough side turns light about a third as far as such a side does that mirrors it.
 float rough=max(0.6f*frost,0.035f), soft=softness(rough);
 float3 sky=mix(env(d,c,pixels),softened(d,rough,c),soft);
 Mat pane={float3(1),float3(0),rough,1,0,1.5f};
 Light l=sunlight(c);
 float3 to=reflect(l.dir.xyz,n);
 float nl=dot(n,to), pdf;
 if(nl>0) sky+=linearRGB(l.power.xyz)*l.power.w*nl*bsdf(pane,n,-d,to,pdf,float3(soft,1,l.params.x));
 return sky;
}
// All of the sky's light that a surface sends to a viewer at `v`, for one that is seen in a mirror or through glass.
static float3 skylit(Mat m,float3 n,float3 v,constant Config& c,device const Images& pixels) {
 float3 on=LAYERED ? m.n : n;
 Portions s=portions(m,n,v);
 float3 sum=scattered(m,on,c,pixels)*s.dull+gathered(reflect(-v,on),v,on,polish(m),F0(m),c,pixels)*s.shine;
 if(LAYERED && m.coat>0) sum+=gathered(reflect(-v,n),v,n,m.coatRough,float3(0.04f),c,pixels)*s.coat;
 if(GLASSY && m.trans>0) sum+=(LAYERED && m.frost>0 ? frostedSky(-v,on,m.frost,c,pixels) : env(-v,c,pixels))*s.through;
 return sum;
}
// Roughness along the grain and across it.
static float2 stretch(Mat m) {
 float a=m.rough*m.rough, k=sqrt(1-0.92f*m.aniso);
 return float2(max(a*k,0.0008f),min(a/k,1.f));
}
static float coatChance(Mat m,float3 n,float3 v) { return m.coat>0 ? m.coat*max(0.3f,fresnel(float3(0.04f),dot(n,v)).x) : 0; }
// How much light the fibres of cloth send back in all: a row for each roughness from 0.1 to 1, along it
// the root of the cosine at the viewer.
constant float FIBRES[64]={
 3.952,2.677,1.143,0.297,0.036,0.001,0.000,0.000,
 1.797,1.475,0.980,0.547,0.243,0.076,0.012,0.000,
 1.213,1.055,0.798,0.545,0.330,0.166,0.059,0.006,
 0.953,0.852,0.685,0.513,0.356,0.219,0.109,0.028,
 0.812,0.737,0.613,0.484,0.362,0.249,0.148,0.060,
 0.727,0.666,0.566,0.462,0.361,0.266,0.177,0.092,
 0.672,0.620,0.534,0.445,0.359,0.277,0.198,0.119,
 0.634,0.588,0.511,0.432,0.356,0.284,0.213,0.141};
static float fibres(float cosA,float rough) {
 float x=min(sqrt(saturate(cosA))*7,6.999f), y=clamp((rough-0.1f)/0.9f*7,0.f,6.999f);
 uint i=uint(x)+8*uint(y);
 x=fract(x); y=fract(y);
 return mix(mix(FIBRES[i],FIBRES[i+1],x),mix(FIBRES[i+8],FIBRES[i+9],x),y);
}
// The surface under its coat, times the cosine at the light. `n` is the smooth normal the coat has. In a
// still the light that goes under it is left to `wander`; for the viewport it only loses sight of bumps.
static float3 layered(Mat m,float3 n,float3 v,float3 l,bool still,thread float& pdf,float3 sun=float3(1,1,0)) {
 float3 h=normalize(v+l), flow=0;
 float vh=max(dot(v,h),1e-5f), nl=dot(m.n,l), nv=max(dot(m.n,v),1e-4f), base=0;
 if(SOFT && m.sub<0) { pdf=max(nl,0.f)/M_PI_F; return pdf; }
 if(nl>0) {
  float2 a=stretch(m), a2=a*a;
  float3 b=cross(m.n,m.t);
  float nh=saturate(dot(m.n,h));
  float2 th=float2(dot(m.t,h),dot(b,h)), tv=float2(dot(m.t,v),dot(b,v)), tl=float2(dot(m.t,l),dot(b,l));
  float k=dot(th*th,1/a2)+nh*nh;
  float D=1/(M_PI_F*a.x*a.y*k*k);
  if(sun.z>0) D*=disc(k*a.x*a.y,m.n,v,l,h,a.x*a.y,sun.z);
  float G=2*nv/(nv+sqrt(dot(tv*tv,a2)+nv*nv))*2*nl/(nl+sqrt(dot(tl*tl,a2)+nl*nl));
  float3 F=fresnel(F0(m),vh);
  flow=(1-F)*m.albedo*(1-m.metal)*(SOFT && !still ? mix(nl,max(dot(n,l),0.f),m.sub) : nl)/M_PI_F;
  if(SOFT && still) flow*=1-m.sub;
  flow+=sun.x*F*D*G/(4*nv);
  base=mix(nl/M_PI_F,D*nh/(4*vh),0.5f+0.5f*m.metal);
  if(SOFT && m.fuzz>0) {
   // Fibres stand up from the cloth and glow at a flat angle; what they take does not reach below.
   float rough=max(m.fuzzRough,0.1f), power=1/(rough*rough), seen=fibres(nv,rough);
   float glow=(2+power)*pow(max(1-nh*nh,0.f),0.5f*power)/(8*M_PI_F*(nl+nv-nl*nv)*max(1.f,seen));
   flow*=1-m.fuzz*max3(m.dye.x,m.dye.y,m.dye.z)*min(1.f,max(seen,fibres(nl,rough)));
   flow+=m.dye*m.fuzz*glow*nl;
   base=mix(base,0.5f/M_PI_F,0.5f*m.fuzz);
  }
 }
 pdf=base;
 if(m.coat>0) {
  float cv=max(dot(n,v),1e-4f), cl=max(dot(n,l),1e-4f), nh=saturate(dot(n,h));
  float a=max(m.coatRough*m.coatRough,0.0012f), a2=a*a, k=nh*nh*(a2-1)+1, D=a2/(M_PI_F*k*k);
  if(sun.z>0) D*=disc(k,n,v,l,h,a2,sun.z);
  float3 f0=float3(0.04f);
  float chance=coatChance(m,n,v);
  flow*=(1-m.coat*fresnel(f0,cv).x)*(1-m.coat*fresnel(f0,cl).x);
  flow+=sun.y*m.coat*fresnel(f0,vh).x*D*smith(cv,a2)*smith(cl,a2)/(4*cv);
  pdf=mix(base,D*nh/(4*vh),chance);
 }
 return flow;
}
// A facet of frosted glass as seen from `v`, which lies below the surface for light on its way up from another one.
static float3 visibleNormal(float3 n,float3 v,float a,float u,float phi) {
 float3 t=tangent(n), b=cross(n,t), w=normalize(float3(a*dot(v,t),a*dot(v,b),dot(v,n)));
 float z=(1-u)*(1+w.z)-w.z, s=sqrt(saturate(1-z*z));
 float3 c=float3(s*cos(phi),s*sin(phi),z)+w;
 return normalize(t*(a*c.x)+b*(a*c.y)+n*max(c.z,1e-5f));
}
// Frosted glass turns light at one facet after another, until it gets away from them: none is lost between them (Heitz and others 2016). `d` is the way
// it goes, `n` faces where it comes from and `eta` is for going in there. Says whether it ends up on the other side.
static bool frosted(thread float3& d,float3 n,Mat m,float a,float eta,thread uint& seed) {
 bool through=false;
 // How much of the facets lies below the light.
 float level=1;
 for(uint i=0;i<24;i++) {
  float3 up=through ? -n : n;
  float z=dot(d,up), slope=sqrt(1+a*a*(1-z*z)/max(z*z,1e-9f)), u=max(random(seed),1e-7f);
  if(z>0) {
   float hidden=0.5f*(slope-1);
   if(u<=pow(level,hidden)) return through;
   level=min(level/pow(u,1/hidden),1.f);
  } else level*=pow(u,2/(slope+1));
  u=random(seed);
  float3 facet=visibleNormal(up,-d,a,u,2*M_PI_F*random(seed)), r=refract(d,facet,through ? 1/eta : eta);
  if(length_squared(r)<0.001f || random(seed)<fresnel(F0(m),-dot(facet,d)).x) d=reflect(d,facet);
  else { d=r; through=!through; level=1-level; }
 }
 float3 up=through ? -n : n;
 if(dot(d,up)<0) d=reflect(d,up);
 return through;
}
// Power heuristic for one explicit area sample and one continuation per bounce.
static float powerWeight(float a, float b) {
 float scale = max(max(a,b),1e-12f);
 a/=scale; b/=scale;
 return a*a/max(a*a+b*b,1e-15f);
}
// `fog` is where smoke ends the way, which hides also the lights that cast no shadow. What is aimed at more often than `most` is left to that alone.
static float3 intersectLights(constant Frame& f,float3 o,float3 d,float limit,float pdf,float most,float fog=0) {
 float3 radiance=0;
 for (uint i=0;i<f.counts.x;++i) {
  Light l=f.lights[i];
  if(l.pk.w!=3) continue;
  float3 n=l.dir.xyz;
  float cosine=-dot(n,d);
  if(cosine<=0.00001f) continue;
  float t=dot(o-l.pk.xyz,n)/cosine;
  if(t<=0.0001f || (f.counts.y && l.params.z>0 && t>=limit)) continue;
  if(AIRY && t>=fog) continue;
  float3 local=o+t*d-l.pk.xyz, x=tangent(n);
  if(abs(dot(local,x))*2>l.params.x || abs(dot(local,cross(n,x)))*2>l.params.y) continue;
  float area=l.params.x*l.params.y;
  float lightPDF=t*t/(area*cosine);
  float mis=pdf<0 ? 1 : lightPDF>most ? 0 : powerWeight(pdf,lightPDF);
  radiance+=mis*linearRGB(l.power.xyz)*l.power.w/(M_PI_F*area);
 }
 return radiance;
}
// The sky with a sun in it, for a ray of a still that went there as likely as `pdf`, or -1 for one that alone stands for what it finds. The others share the
// sun with those that aim at it: each finds it where that is the better way, or it is left to them `alone`.
static float3 beyond(float3 d,float pdf,bool alone,constant Config& c,device const Images& pixels) {
 float3 seen=env(d,c,pixels);
 float chance=pdf<0 ? 0 : aims(d,c);
 return chance>0 ? seen-(alone ? 1 : 1-powerWeight(pdf,chance))*glare(seen,c) : seen;
}
// The same for a ray that alone stands for the light from all sides alike. Each has its share of the sun, or one in a hundred thousand would have all of it.
static float3 allround(float3 d,constant Config& c,device const Images& pixels,thread uint& seed) {
 float3 seen=env(d,c,pixels);
 if(aims(d,c)>0) seen-=glare(seen,c);
 Beam b;
 return beam(c,pixels,seed,b) ? seen+b.light*(0.25f/M_PI_F) : seen;
}
// MARK: Glints, the light that polished things and clear glass throw onto others. A ray that left something rough meets a small lamp or the sun in them once in
// 100,000 tries, and then it brings all of that light to one pixel. So it only aims at such a lamp there, for which the polished thing is a little rough too: the light
// that it throws is as much as it was, and soft instead of made of dots. The camera sees it as it is, itself and in mirrors. How rough it is shrinks with the samples of
// a picture, by the sixth root, so that noise and softness go down together, and more and more lamps count as wide: many samples come close to how it is without this.

// How often a point of a lamp may be aimed at, for each piece of all sides of size 1, for the lamp to count as wide: then a ray that meets it by chance brings no more
// than an eighth of what it gives to a matt surface itself. Of wide lamps polished things throw the light as they are.
static float often(constant Config& c) { return float(c.sampleInfo.x+1)*0.04f; }
// Which lamps to take for a surface.
constant uint ALL=0, WIDE=1, SMALL=2;
// Whether a surface is smoother than `blur`, and what makes it that rough.
static bool finer(thread const Mat& m,float blur) { float least=sqrt(blur); return m.rough<least || (LAYERED && m.coat>0 && m.coatRough<least); }
static void dull(thread Mat& m,float blur) {
 float least=sqrt(blur);
 m.rough=max(m.rough,least);
 if(LAYERED) m.coatRough=max(m.coatRough,least);
}
// How rough polished things are at least for a way that goes on from something as rough as `a`. It blurs what is seen in it, so there they can be softer, and a mirror
// shows them as they are.
static float blurred(float blur,float a,constant Config& c) { return max(blur,min(c.optical.w,2*a-0.005f)); }
// A way through clear glass, since it left something else: where it went from there and how likely, how wide the sun is for it, on a ball of size 1, and whether it
// is bent for sure. `chance` is -1 for a way from the camera, which meets the sun as it is.
struct Pass { float3 to; float chance,wide; bool bent; };
// How much of a way that glass has turned by this much counts as straight: all of it for a pane, which bends light back as it leaves.
static float straight(float3 turn,constant Config& c) { return saturate(1-dot(turn,turn)/(4*c.optical.w*c.optical.w)); }
// Whether glass scatters light or has a pattern, which `clears` does not look at.
static bool cloudy(float frost,uint id,device const Maps* maps) { return LAYERED && (frost*frost>0.0005f || maps[id].span.z>>16); }
// How much light comes straight to `o` from the side `d`, through nothing but clear glass. `side` as in `studioPath`.
static float3 clears(float3 o,float3 d,float near,Edge side,constant Config& c,WORLD_PARAMS) {
 uint one=between(scene,o,d,near,INFINITY);
 if(one==~0u && side.place==ELSEWHERE) return 1;
 // Whatever is not of glass blocks it, no matter what comes first.
 if(one!=~0u) {
  one=parts[one];
  if(one>>31 || objects[TURNED ? owner(one,copies) : one].params.z<=0) return 0;
 }
 float3 left=1, way=d;
 for(uint i=0;i<16;i++) {
  Hit h;
  Strand s;
  Landing at;
  bool tuft=false;
  bool touching=side.place>WITHIN && touches(scene,side,side.place==UNDER,false,way,h,at,v,objects,indices,maps,pixels,parts,rests,copies);
  bool found=touching || (HAIRY ? traceHair(scene,o,way,h,s,tuft,v,objects,indices,maps,pixels,parts,rests,copies,c.hair,near)
                                : trace(scene,o,way,h,v,objects,indices,maps,pixels,parts,rests,copies,near));
  if(!found) return left*straight(way-d,c);
  if(tuft) return 0;
  inside(scene,side,way,h,at,v,objects,indices,maps,pixels,parts,rests,copies);
  Mat m=material(objects[h.id],maps[h.id],h,0,pixels);
  if(m.trans<=0) return 0;
  if(!h.front) left*=absorbed(objects[h.id],distance(o,h.p));
  if(LAYERED) cover(m,h,maps,steps);
  float eta=h.front ? 1/m.ior : m.ior;
  float3 r=refract(way,h.n,eta);
  if(cloudy(m.frost,h.id,maps) || length_squared(r)<0.001f) return 0;
  left*=m.trans*(1-fresnel(F0(m),-dot(h.n,way)).x)*m.albedo*eta*eta;
  way=r;
  o=h.p-h.n*(DEEP ? h.lift : 0.0002f);
  side=edge(h,way,number(h),h.front ? WITHIN : LEAVING);
  near=h.front ? 0 : DEEP ? h.lift*0.75f : 0.00015f;
 }
 return 0;
}
// The sky for a ray that comes out of clear glass. What went straight through is also found by aiming. What glass has bent or mirrored is only found by this ray, and
// for one that left something rough the sun is a soft disc that gives as much light. `alone` as in `beyond`.
static float3 behind(float3 d,Pass g,bool alone,constant Config& c,device const Images& pixels) {
 float3 seen=env(d,c,pixels), sun=0;
 float chance=aims(d,c), part=g.bent ? 0 : straight(d-g.to,c);
 if(chance>0) { sun=glare(seen,c); seen+=(alone ? 0 : part*powerWeight(g.chance,chance))*sun-sun; }
 float size=g.wide*g.wide;
 if(size>c.aim->to.w) {
  Light l=sunlight(c);
  float3 off=d-l.dir.xyz;
  sun=linearRGB(l.power.xyz)*(l.power.w*2*max(1-dot(off,off)/size,0.f)/(M_PI_F*size));
 }
 return seen+(1-part)*sun;
}
// How often light goes on when it meets a grain under the surface, for a surface that looks `albedo` from
// outside (Chiang, Kutz and Burley 2016).
static float3 kept(float3 albedo) { float3 a=min(albedo,0.995f); return 1-exp(a*(-5.09406f+a*(2.61188f-4.31805f*a))); }
// Skin and wax in the viewport: a light on the far side shows by how thick the part is towards it. The
// far side is lit as flatly as this one is turned away, which is so for a slab and for a ball.
static float3 through(instance_acceleration_structure scene,constant Frame& f,Hit hit,Mat m,float3 wi,float3 power,float dist,bool shadows) {
 float most=max3(m.reach.x,m.reach.y,m.reach.z);
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle);
 auto h=q.intersect(ray(hit.p-hit.n*0.00002f,wi,0,min(dist,most*8)),scene,SOLID);
 if(h.type==intersection_type::none) return 0;
 // How much a slab lets through where light spreads like heat. `free` is the way from one turn to the next.
 float3 free=sqrt(3*(1-kept(m.albedo)));
 float3 left=min(sinh(1.71f*free)/sinh(min(h.distance/m.reach+1.42f*free,20.f)),0.8f);
 if(shadows) {
  q.accept_any_intersection(true);
  if(q.intersect(ray(hit.p-hit.n*0.00002f,wi,h.distance+0.0002f,dist-0.0003f),scene,SOLID).type!=intersection_type::none) return 0;
 }
 return left*power*(m.sub*(1-m.metal)*saturate(-dot(hit.n,wi))/M_PI_F);
}
// Which of the balls that stand for flames are seen from a drawn point, a bit for each, and ASKED. The four pixels of a triangle that lie together work side by side
// and share their rays: each asks for every fourth ball, and tells the others. Goes before all other work on the pixel, which those beside the triangle need not do.
constant uint ASKED=1u<<31;
static uint openTo(instance_acceleration_structure scene,Hit hit,constant Config& c,uint2 pixel) {
 float3 from=hit.p+hit.n*0.0002f;
 uint open=0;
 for(uint i=pixel.x%2+2*(pixel.y%2);i<c.lit.y;i+=4) {
  Torch t=c.torches[c.lit.x+i];
  float3 way=t.at.xyz-hit.p;
  float dist=max(length(way),0.001f);
  if(all(t.power.xyz<=0) || dot(hit.n,way)<=0) continue;
  if(dist<=t.power.w || !shadowed(scene,from,way/dist,0.0001f,dist-0.0003f-t.power.w)) open|=1u<<i;
 }
 return quad_or(open)|ASKED;
}
// The light of flames on a surface. The path tracer picks one place in them, and the viewport takes what stands for them, all of it or `roughly`. `open` is
// from `openTo`, or 0, and `take` as for `shed`.
static float3 byFire(instance_acceleration_structure scene,constant Frame& f,Hit hit,Mat m,float3 v,constant Config& c,thread uint& seed,bool preview,bool last,bool roughly,
 uint open,uint take) {
 float3 total=0, from=DEEP ? hit.p+hit.up+hit.n*hit.lift : hit.p+hit.n*0.0002f;
 float near=DEEP ? hit.lift*0.5f : 0.0001f, pdf;
 if(!preview) {
  Flare e;
  if(!flare(c.volumes,c.clouds.x,hit.p,seed,e) || dot(hit.n,e.to)<=0 || (take && (take==SMALL)!=(last || often(e)>often(c))) || shadowed(scene,from,e.to,near,e.far-0.0003f)) return 0;
  float3 flow=LAYERED ? layered(m,hit.n,v,e.to,true,pdf) : bsdf(m,hit.n,v,e.to,pdf)*dot(hit.n,e.to);
  return flow*e.light*passes(c.volumes,c.clouds.x,hit.p,e.to,e.far,seed)*(last || take==SMALL ? 1 : counts(e,pdf*(1-m.trans)));
 }
 float unseen=0.0005f*exp2(-c.optical.x);
 uint asked=~0u, each=max(1u,c.lit.y/max(1u,c.lit.x));
 float fog=1, own=1;
 for(uint i=roughly ? 0 : c.lit.x, end=roughly ? c.lit.x : c.lit.x+c.lit.y;i<end;i++) {
  Torch t=c.torches[i];
  if(all(t.power.xyz<=0)) continue;
  float3 way=t.at.xyz-hit.p;
  float square=dot(way,way), size=t.at.w*t.at.w, dist=max(sqrt(square),0.001f), nl=dot(hit.n,way/dist);
  float3 wi=way/dist, power=t.power.xyz/sqrt(square*square+size*size);
  if(SOFT && m.sub>0 && nl<0) total+=through(scene,f,hit,m,wi,power,dist,true);
  // Under a two-thousandth of white is not seen, and need not be asked for either.
  if(nl<=0 || max3(power.x,power.y,power.z)*nl<unseen) continue;
  if(open&ASKED ? !(open>>(i-c.lit.x)&1) : dist>t.power.w && shadowed(scene,from,wi,near,dist-0.0003f-t.power.w)) continue;
  // The smoke on the way to the middle of a fire stands for that on the way to all of it. A ball of fire full of soot shines from its outside, where hardly
  // any of its own smoke is in the way.
  uint fire=roughly ? i : (i-c.lit.x)/each;
  if(fire!=asked) {
   float3 to=c.torches[fire].at.xyz-hit.p;
   float far=max(length(to),0.001f);
   fog=veil(c.volumes,c.clouds.x,hit.p,to/far,far,0,uint(t.up.w),own);
   own=exp(-own*swallows(c.volumes[uint(t.up.w)]));
   asked=fire;
  }
  power*=fog*max(own,outOf(t,-wi));
  Mat eval=m;
  float a=m.rough*m.rough, patch=M_PI_F*size/max(square,size);
  eval.rough=min(1.f,sqrt(sqrt(a*a+patch*0.36f)));
  if(LAYERED) { float k=m.coatRough*m.coatRough; eval.coatRough=min(1.f,sqrt(sqrt(k*k+patch*0.36f))); }
  total+=power*(LAYERED ? layered(eval,hit.n,v,wi,false,pdf) : bsdf(eval,hit.n,v,wi,pdf)*nl);
 }
 return total;
}
// As much of the light on a way to the sun in the sky's picture as something at `p` sends on: `flow` of what comes from there, and it sends its own rays there
// as likely as `pdf`. One that meets nothing of the thing itself starts at `from`, and its first hit is no nearer than `near`.
static float3 comes(Beam b,float3 flow,float pdf,float3 p,float3 from,float near,Edge under,constant Config& c,thread uint& seed,WORLD_PARAMS) {
 flow*=powerWeight(b.chance,pdf)*b.light;
 if(max3(flow.x,flow.y,flow.z)<1e-7f) return 0;
 if(GLASSY && c.optical.w>0) flow*=clears(from,b.to,near,under,c,WORLD);
 else if(shadowed(scene,from,b.to,near,INFINITY)) return 0;
 if(AIRY) flow*=passes(c.volumes,c.clouds.x,p,b.to,NOTHING,seed);
 if(BURNING) flow*=soots(c.volumes,c.clouds.x,p,b.to,NOTHING,seed);
 return flow;
}
// The light of that sun on a surface, on a hair and on a grain of smoke, for stills with a sky that has one. Not for the last hit of a path, from which no ray
// goes on to the sky either. `alone` when only this finds it.
static float3 bySun(Hit hit,Mat m,float3 view,bool alone,Edge under,constant Config& c,thread uint& seed,WORLD_PARAMS) {
 Beam b;
 if(m.trans>=1 || !beam(c,pixels,seed,b) || dot(hit.n,b.to)<=0) return 0;
 float pdf;
 float3 flow=LAYERED ? layered(m,hit.n,view,b.to,true,pdf) : bsdf(m,hit.n,view,b.to,pdf)*dot(hit.n,b.to);
 return comes(b,flow*(1-m.trans),alone ? 0 : pdf*(1-m.trans),hit.p,DEEP ? hit.p+hit.up+hit.n*hit.lift : hit.p+hit.n*0.0002f,DEEP ? hit.lift*0.5f : 0.0001f,under.place==UNDER ? edge(hit,b.to,under.own,UNDER) : under,c,seed,WORLD);
}
static float3 bySun(Strand s,fibre::Fibre f,fibre::Way w,float3 wo,constant Config& c,thread uint& seed,WORLD_PARAMS) {
 Beam b;
 if(!beam(c,pixels,seed,b)) return 0;
 float pdf;
 float3 flow=fibre::evaluate(f,w,wo,inward(s,b.to),pdf);
 return comes(b,flow,pdf,s.p,leaving(s,b.to),0,{0,0,0,ELSEWHERE},c,seed,WORLD);
}
static float3 bySun(float3 p,constant Config& c,thread uint& seed,WORLD_PARAMS) {
 Beam b;
 return beam(c,pixels,seed,b) ? comes(b,0.25f/M_PI_F,0.25f/M_PI_F,p,p,0,{0,0,0,ELSEWHERE},c,seed,WORLD) : 0;
}
// How many sides of glass the viewport looks through: two for a pane or a ball, four for a tumbler.
constant uint GLASS_SIDES=8;
// What tells glass from other things in the way of a lamp.
// `looks` is how many places of a lamp with a size are asked for, from the one of number `first` on.
struct Things { device const Vertex* v; device const Instance* objects; device const uint* indices; device const Maps* maps; device const uint* parts; device const float4* copies; uint looks,first; };
// How much of a lamp's light comes through all that is in its way: none if one of them is no glass. It goes straight on, which is right for panes and tumblers. What a ball
// or a prism bends goes elsewhere, and leaves a shadow: the more, the less the ways that its sides face make up for each other.
// `known` is what the last way through glass has let through, or -1. With `look` not set it stands for this one too. Only the viewport asks, which traces no hair.
static float3 admitted(instance_acceleration_structure scene,float3 o,float3 d,float near,float far,Things w,bool look,thread float3& known) {
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle);
 float3 left=1, bent=0;
 float last=0;
 uint sides=0;
 for(;sides<GLASS_SIDES;sides++) {
  auto h=q.intersect(ray(o,d,near,far),scene,SOLID);
  if(h.type==intersection_type::none) break;
  uint part=w.parts[h.user_instance_id+h.geometry_id], id=TURNED ? owner(part,w.copies) : part;
  device const Instance& thing=w.objects[id];
  if(thing.params.z<=0.01f) { if(sides) known=0; return 0; }
  if(!look && known.x>=0) return known;
  uint j=w.maps[id].span.x+3*h.primitive_id;
  float2 at=h.triangle_barycentric_coord;
  float3 n=w.v[w.indices[j]].n.xyz*(1-at.x-at.y)+w.v[w.indices[j+1]].n.xyz*at.x+w.v[w.indices[j+2]].n.xyz*at.y;
  if(TURNED && part&TURN) n=spun(w.copies[(part&~TURN)+1],n);
  n=normalize((thing.normal*float4(n,0)).xyz);
  Mat pane={linearRGB(thing.color.rgb),float3(0),0.035f,0,thing.params.z,thing.params.w};
  left*=pane.trans*pane.albedo*sqrt(1-returned(pane,abs(dot(n,d))));
  if(dot(n,d)>0) left*=absorbed(thing,h.distance-last);
  last=h.distance;
  bent+=n;
  near=h.distance+0.0002f;
 }
 if(!sides) return 1;
 // In the glass itself there is only one side in the way, and light from everywhere behind it.
 return known=sides&1 ? left : left*saturate(1-0.5f*length_squared(bent));
}
// Adds the light of one lamp. `sun` is set for the one in a picture of the sky. With `take`, of a still only those lamps that are
// small or wide from here (see `often`): only this finds the small ones then, and all of them at the last hit.
static void shed(thread float3& total,Light l,bool sun,instance_acceleration_structure scene,constant Frame& f,Hit hit,Mat m,float3 v,constant Config& c,thread uint& seed,bool preview,
 bool last,uint take,Things w) {
  uint samples=!preview || l.pk.w!=3 ? 1 : GLASSY && w.v ? w.looks : 9;
  float fog=-1;
  float3 known=-1;
  for(uint sample=0;sample<samples;sample++) {
  float3 wi=l.dir.xyz, power=linearRGB(l.power.xyz)*l.power.w;
  float dist=INFINITY;
  if(l.pk.w!=0) {
   float3 delta=l.pk.xyz-hit.p;
   if(l.pk.w==3) {
    float3 t=tangent(wi);
    // A low-discrepancy disk-free rectangle pattern avoids rows of identical highlights.
    float2 p=preview ? fract(float2(0.754877666f,0.569840296f)*float(GLASSY && w.v ? w.first+sample : sample)+0.5f)-0.5f : float2(random(seed)-0.5f,random(seed)-0.5f);
    delta+=t*p.x*l.params.x+cross(wi,t)*p.y*l.params.y;
   }
   dist=max(length(delta),0.001f); wi=delta/dist; power/=dist*dist;
   if(l.pk.w==2) power*=smoothstep(l.dir.w,l.params.y,dot(-wi,l.dir.xyz));
   if(l.pk.w==3) power*=saturate(dot(-wi,l.dir.xyz))/M_PI_F;
  }
  float nl=dot(hit.n,wi);
  if(SOFT && preview && m.sub>0 && nl<0 && !sample) total+=through(scene,f,hit,m,wi,power,dist,f.counts.y && l.params.z>0);
  if(nl<=0 || all(power<=0)) continue;
  if(take && (take==SMALL)!=(last || l.pk.w!=3 || dist*dist>often(c)*l.params.x*l.params.y*dot(-wi,l.dir.xyz))) continue;
  if(f.counts.y && l.params.z>0) {
    float3 from=DEEP ? hit.p+hit.up+hit.n*hit.lift : hit.p+hit.n*0.0002f;
    float near=DEEP ? hit.lift*0.5f : 0.0001f;
    // The rays of a still find the sun in a picture of the sky, and a lamp with a size, behind glass as well.
    if(GLASSY && w.v && (sun || l.pk.w==3)) {
     // Every third way to a lamp goes on through the glass, for the next two as well.
     power*=admitted(scene,from,wi,near,dist-0.0003f,w,sample%3==0,known);
     if(all(power<=0)) continue;
    } else if(shadowed(scene,from,wi,near,dist-0.0003f)) continue;
  }
  if(AIRY) {
   // For the viewport, the way to the middle of a large light stands for all of its samples.
   if(!preview) power*=passes(c.volumes,c.clouds.x,hit.p,wi,min(dist,NOTHING),seed);
   else { if(fog<0) fog=veil(c.volumes,c.clouds.x,hit.p,wi,min(dist,NOTHING)); power*=fog; }
  }
  float pdf;
  Mat eval=m;
  if(preview && l.pk.w==3) {
    // Convolve a wider GGX lobe with the angular size of each area sample.
    float a=polish(m);
    a*=a;
    float patch=l.params.x*l.params.y/(dist*dist*float(samples));
    eval.rough=min(1.f,sqrt(sqrt(a*a+patch*0.36f)));
    if(LAYERED) { float k=m.coatRough*m.coatRough; eval.coatRough=min(1.f,sqrt(sqrt(k*k+patch*0.36f))); }
  }
  float3 shine=float3(1,1,0);
  if(GLASSY && preview && l.pk.w==3) {
   eval.albedo*=1-m.trans;
   shine.x=1-m.trans*(1-softness(polish(m)));
  }
  if(sun) {
   // Glass does not scatter it, and mirrors it as its frost lets it. What has no roughness at all has no formula either.
   eval.albedo*=1-m.trans;
   eval.rough=max(polish(m),0.035f);
   // What is smooth mirrors it with the rest of the picture.
   shine=float3(softness(eval.rough),LAYERED ? softness(m.coatRough) : 1,l.params.x);
  }
  float3 brdf=LAYERED ? layered(eval,hit.n,v,wi,!preview,pdf,shine) : bsdf(eval,hit.n,v,wi,pdf,shine);
  float mis=1;
  if(!preview && !last && take!=SMALL && l.pk.w==3) {
    float lightPDF=dist*dist/(l.params.x*l.params.y*max(1e-6f,dot(-wi,l.dir.xyz)));
    mis=powerWeight(lightPDF,pdf*(1-m.trans));
  }
  // `layered` has the cosine in it.
  total+=LAYERED ? brdf*power*mis/float(samples) : brdf*power*nl*mis/float(samples);
  }
}
static float3 direct(instance_acceleration_structure scene,constant Frame& f,Hit hit,Mat m,float3 v,constant Config& c,thread uint& seed,bool preview,bool last=false,bool roughly=false,
 uint open=0,Things w={},uint take=ALL) {
 float3 total=BURNING && (!GLASSY || m.trans<1) ? byFire(scene,f,hit,m,v,c,seed,preview,last,roughly,open,take) : 0;
 // The rays of a still find a lamp with a size in glass. In the viewport clear glass mirrors it with the rest of the picture, and frost blurs it.
 float3 blurred=0;
 bool dull=softness(polish(m))>0;
 for(uint i=0;i<f.counts.x;i++) {
  bool sized=GLASSY && preview && f.lights[i].pk.w==3;
  if(!GLASSY || m.trans<1 || (sized && dull)) shed(sized ? blurred : total,f.lights[i],false,scene,f,hit,m,v,c,seed,preview,last,take,w);
 }
 total=total*(1-m.trans)+blurred;
 // For a still that is `bySun`. Glass shows no lamps, but this one belongs to the sky that it mirrors.
 if(SKYLIT && preview && c.sun->power.w>0 && (!GLASSY || m.trans<1 || dull)) shed(total,sunlight(c),true,scene,f,hit,m,v,c,seed,true,last,ALL,w);
 return total;
}

// Light straight from the lamps onto a hair, as much of it as goes on to where the ray came from.
static float3 directHair(instance_acceleration_structure scene,constant Frame& f,Strand s,fibre::Fibre b,fibre::Way w,float3 wo,constant Config& c,thread uint& seed,bool last) {
 float3 total=0;
 for(uint i=0;i<f.counts.x;i++) {
  Light l=f.lights[i];
  float3 wi=l.dir.xyz, power=linearRGB(l.power.xyz)*l.power.w;
  float dist=INFINITY;
  if(l.pk.w!=0) {
   float3 delta=l.pk.xyz-s.p;
   if(l.pk.w==3) {
    float3 t=tangent(wi);
    float2 p=float2(random(seed)-0.5f,random(seed)-0.5f);
    delta+=t*p.x*l.params.x+cross(wi,t)*p.y*l.params.y;
   }
   dist=max(length(delta),0.001f); wi=delta/dist; power/=dist*dist;
   if(l.pk.w==2) power*=smoothstep(l.dir.w,l.params.y,dot(-wi,l.dir.xyz));
   if(l.pk.w==3) power*=saturate(dot(-wi,l.dir.xyz))/M_PI_F;
  }
  if(all(power<=0)) continue;
  float pdf;
  float3 flow=fibre::evaluate(b,w,wo,inward(s,wi),pdf);
  if(l.pk.w==3 && !last) power*=powerWeight(dist*dist/(l.params.x*l.params.y*max(1e-6f,dot(-wi,l.dir.xyz))),pdf);
  flow*=power;
  if(max3(flow.x,flow.y,flow.z)<1e-7f) continue;
  if(f.counts.y && l.params.z>0 && shadowed(scene,leaving(s,wi),wi,0,dist-0.0003f)) continue;
  if(AIRY) flow*=passes(c.volumes,c.clouds.x,s.p,wi,min(dist,NOTHING),seed);
  total+=flow;
 }
 Flare e;
 if(BURNING && flare(c.volumes,c.clouds.x,s.p,seed,e)) {
  float pdf;
  float3 flow=e.light*fibre::evaluate(b,w,wo,inward(s,e.to),pdf);
  if(max3(flow.x,flow.y,flow.z)>1e-7f && !shadowed(scene,leaving(s,e.to),e.to,0,e.far-0.0003f))
   total+=flow*passes(c.volumes,c.clouds.x,s.p,e.to,e.far,seed)*(last ? 1 : counts(e,pdf));
 }
 return total;
}
// Light straight from the lamps onto a grain of smoke, which throws it to all sides alike.
static float3 directCloud(instance_acceleration_structure scene,constant Frame& f,float3 p,constant Config& c,thread uint& seed,bool last) {
 float3 total=0;
 for(uint i=0;i<f.counts.x;i++) {
  Light l=f.lights[i];
  float3 wi=l.dir.xyz, power=linearRGB(l.power.xyz)*l.power.w;
  float dist=NOTHING;
  if(l.pk.w!=0) {
   float3 delta=l.pk.xyz-p;
   if(l.pk.w==3) {
    float3 t=tangent(wi);
    float2 at=float2(random(seed)-0.5f,random(seed)-0.5f);
    delta+=t*at.x*l.params.x+cross(wi,t)*at.y*l.params.y;
   }
   dist=max(length(delta),0.001f); wi=delta/dist; power/=dist*dist;
   if(l.pk.w==2) power*=smoothstep(l.dir.w,l.params.y,dot(-wi,l.dir.xyz));
   if(l.pk.w==3) power*=saturate(dot(-wi,l.dir.xyz))/M_PI_F;
  }
  if(all(power<=0)) continue;
  if(l.pk.w==3 && !last) power*=powerWeight(dist*dist/(l.params.x*l.params.y*max(1e-6f,dot(-wi,l.dir.xyz))),0.25f/M_PI_F);
  if(f.counts.y && l.params.z>0 && shadowed(scene,p,wi,0,dist-0.0003f)) continue;
  total+=power*(0.25f/M_PI_F)*passes(c.volumes,c.clouds.x,p,wi,dist,seed);
 }
 Flare e;
 if(BURNING && flare(c.volumes,c.clouds.x,p,seed,e) && !shadowed(scene,p,e.to,0,e.far-0.0003f))
  total+=e.light*(0.25f/M_PI_F)*passes(c.volumes,c.clouds.x,p,e.to,e.far,seed)*(last ? 1 : counts(e,0.25f/M_PI_F));
 return total;
}

#define STUDIO_ARGS device const Vertex* v [[buffer(0)]], constant Frame& f [[buffer(1)]], device const Instance* objects [[buffer(2)]], instance_acceleration_structure scene [[buffer(3)]], device const uint* indices [[buffer(4)]], constant Config& c [[buffer(9)]], device const Maps* maps [[buffer(10)]], device const Images& pixels [[buffer(11)]], device const Step* steps [[buffer(14)]], device const uint* parts [[buffer(15)]], device const Rest* rests [[buffer(16)]], device const float4* copies [[buffer(13)]]
#define SHADE_PARAMS device const Vertex* v, constant Frame& f,\
 device const Instance* objects, instance_acceleration_structure scene, device const uint* indices,\
 constant Config& c, device const Maps* maps, device const Images& pixels, device const Step* steps, device const uint* parts, device const Rest* rests,device const float4* copies, device const uint4* memory
#define SHADE v,f,objects,scene,indices,c,maps,pixels,steps,parts,rests,copies,memory
static float4 light(Hit hit,float3 view,float2 fine,uint2 square,uint open,SHADE_PARAMS);
// A ray on its way through glass.
struct Refracted { float3 o,d; float near; Edge edge; };
// Takes it through a side, or back in where all of it is mirrored.
static void pass(thread Refracted& r,Hit h,float ior) {
 float3 on=refract(r.d,h.n,h.front ? 1/ior : ior);
 bool back=length_squared(on)<0.001f;
 r.d=back ? reflect(r.d,h.n) : on;
 r.o=DEEP ? (back ? h.p+h.up+h.n*h.lift : h.p-h.n*h.lift) : h.p+h.n*(back ? 0.0002f : -0.0002f);
 r.edge=edge(h,r.d,number(h),back || h.front ? WITHIN : LEAVING);
 // What stands in the glass may be as near to the side as that.
 r.near=r.edge.place==WITHIN ? 0 : DEEP ? h.lift*0.75f : 0.00015f;
}
// Finds what it meets next, or if it is `close` only what touches the glass where it leaves. Else `hit` stays as it is.
static bool next(Refracted r,bool close,thread Hit& hit,thread Landing& at,WORLD_PARAMS) {
 if(r.edge.place==LEAVING && touches(scene,r.edge,false,false,r.d,hit,at,v,objects,indices,maps,pixels,parts,rests,copies)) return true;
 if(close || !trace(scene,r.o,r.d,hit,at,v,objects,indices,maps,pixels,parts,rests,copies,r.near)) return false;
 inside(scene,r.edge,r.d,hit,at,v,objects,indices,maps,pixels,parts,rests,copies);
 return true;
}
// Frost spreads light, for the viewport where it leaves the glass. Each pixel follows so many ways, others than the 15 pixels around it that make a block of four
// by four. `studioBlend` takes the mean of them. They are the same in every frame, so nothing flickers.
constant uint FROST_WAYS=4;
// Which pixel of two by two it is, and which two by two of the block.
static uint2 square(uint2 p) { return uint2(p.x%2+2*(p.y%2),p.x/2%2+2*(p.y/2%2)); }
// How far to the side it goes for each step ahead: half of it less than twice as far. In and out by a rough side turns light about a third as far as such a side
// does that mirrors it.
static float spread(float frost) { return LAYERED && frost>0.04f ? 0.36f*frost*frost : 0; }
// The same for what frosted glass sends back. Most of that was in the glass, and comes out of it less in order than light that its near side mirrors.
// Strong frost sends it more to where the glass faces than to where a mirror would, by so much of the way.
static float strewn(float frost) { float turned=frost*frost*frost*frost; return frost*sqrt(frost)*(1-0.66f*turned); }
// One of `ways` for each pixel that go that `far` to the side of `mid`, and stay on the side of `n`.
static float3 aside(float3 mid,float3 n,float far,uint way,uint ways,uint2 square) {
 // The golden angle spreads those of a square evenly around the middle.
 float i=4*way+square.x, u=(i+(float(square.y)+0.5f)/4)/float(4*ways), turn=2.39996f*i+1.59f*float(square.y);
 float tilt=2*atan(far*sqrt(u/(1-u)));
 float3 t=tangent(mid), l=mid*cos(tilt)+(t*cos(turn)+cross(mid,t)*sin(turn))*sin(tilt);
 return normalize(l+n*max(0.f,max(-2*dot(l,n),0.02f-dot(l,n))));
}
// The ray through a point of the picture, (0,0) to (1,1) from its top left. The camera's place is
// added last: in the matrix it is divided by the near plane's distance, a millimetre or so, and a
// few hundred metres from the origin that costs the ray several pixels.
static void sightline(float2 uv,constant Frame& f,constant Config& c,thread float3& o,thread float3& d) {
 float4 far=c.inverseVP*float4(2*uv.x-1,1-2*uv.y,1,1), near=c.inverseVP*float4(2*uv.x-1,1-2*uv.y,0,1);
 o=near.xyz/near.w;
 d=normalize(far.xyz/far.w-o);
 o+=f.camera.xyz;
}
static float4 shade(Surface s, uint3 corners, SHADE_PARAMS) {
 uint id=TURNED ? owner(s.object,copies) : s.object;
 float3 view=normalize(f.camera.xyz-s.p),n=normalize(s.n);
 Hit hit={s.p,n,s.uv,id,true};
 stand(hit,s.object,objects,copies);
 if(PICTURED) unfold(hit,corners,v,objects,maps,rests);
 // Derivatives across raster quads vary with primitive ordering. Reconstruct the
 // tangent frame from the same triangle edges and UV deltas as a traced hit.
 if(maps[id].normal.y) {
   Vertex a=v[corners.x], b=v[corners.y], d=v[corners.z];
   float4x4 m=objects[id].model;
   float2 uv=float2(a.p.w,a.n.w);
   n=mappedNormal(n,(m*float4(spun(hit,b.p.xyz-a.p.xyz),0)).xyz,(m*float4(spun(hit,d.p.xyz-a.p.xyz),0)).xyz,
     float2(b.p.w,b.n.w)-uv,float2(d.p.w,d.n.w)-uv,
     leaning(maps[id],mapRGB(pixels,maps[id].normal,s.uv,across(hit,c.look.y*distance(f.camera.xyz,s.p)+c.look.z))));
 }
 if(dot(n,view)<0) { n=-n; if(GLASSY) hit.front=false; }
 hit.n=n;
 if(LAYERED && c.memory.x) {
  // Drawn corners lie on a grid, which moves a point by up to 1/256 of a pixel: as much as a whole
  // row of cells on a flat floor. `studioRemember` found it by this ray.
  float2 at=s.position.xy/c.screen.xy;
  float3 o,d,a=v[corners.x].p.xyz;
  sightline(at,f,c,o,d);
  float4x4 m=objects[id].model;
  float3 g=cross((m*float4(spun(hit,v[corners.y].p.xyz-a),0)).xyz,(m*float4(spun(hit,v[corners.z].p.xyz-a),0)).xyz);
  float down=dot(d,g);
  if(abs(down)>1e-6f*length(g)) hit.p=o+d*(dot(s.p-o,g)/down);
  view=normalize(f.camera.xyz-hit.p);
 }
 float2 fine=objects[id].flags.y && f.counts.w ? max(fwidth(s.p.xz),0.0001f) : 1;
 return light(hit,view,fine,square(uint2(s.position.xy)),BURNING ? openTo(scene,hit,c,uint2(s.position.xy)) : 0,SHADE);
}
// Goes on through a side of glass. `shown` gets what the glass shows itself, and `left` is what it leaves of the rest.
static void onward(thread Refracted& r,Hit b,Mat k,thread float3& shown,thread float3& left,constant Config& c,device const Images& pixels) {
 // What is only partly glass is seen itself, though not in the light of lamps, and through it the rest.
 float through=k.trans;
 if(through<0.99f) {
  k.trans=0;
  shown+=left*(1-through)*(k.emission+skylit(k,b.n,-r.d,c,pixels));
 }
 left*=through;
 k.trans=1;
 if(b.front) {
  Portions s=portions(k,b.n,-r.d);
  shown+=left*s.shine*gathered(reflect(r.d,b.n),-r.d,b.n,polish(k),F0(k),c,pixels);
  left*=s.through;
 }
 pass(r,b,k.ior);
}
// What a surface mirrors for the viewport. A coat gets it sharp, and the surface below reuses it, blurred. `far` is how far the first thing along `d` is, and
// `spreads` how far frost spreads what is behind that.
struct Mirrored { float3 blurred,sharp,d; float far,spreads; };
// Puts in the light that a ray found, as sharp as the surface `m` shows it.
static void shows(thread Mirrored& s,float3 lit,Mat m,bool frosty) {
 float mirror=polish(m);
 s.blurred=LAYERED && frosty ? lit : mix(lit,s.blurred,mirror*mirror);
 if(LAYERED) s.sharp=mix(lit,s.sharp,m.coatRough*m.coatRough);
}
// One reflection is traced, if it is `worth` that. `first` is not set for what stands behind glass, and `frosty` for glass whose frost spreads it.
static Mirrored mirrored(Hit hit,Mat m,float3 view,float width,float worth,bool first,bool frosty,uint2 square,Things things,SHADE_PARAMS) {
 uint seed=1;
 float3 n=hit.n, d=reflect(-view,LAYERED && m.coat<=0 ? m.n : n);
 float mirror=polish(m);
 Mirrored s={gathered(d,view,LAYERED ? m.n : n,mirror,F0(m),c,pixels),0,d,NOTHING,0};
 if(LAYERED && m.coat>0) s.sharp=gathered(d,view,n,m.coatRough,float3(0.04f),c,pixels);
 // The four pixels find the light of other ways, and of other places of a lamp.
 if(LAYERED && frosty) {
  d=aside(normalize(mix(d,n,m.frost*m.frost*m.frost*m.frost)),n,strewn(m.frost),0,1,square);
  things.looks=2; things.first=2*square.x;
 }
 if(c.sky.z<=0 || worth<=0.03f) return s;
 Hit h;
 Mat b;
 // Through glass it shows what stands behind that, by one way: `shown` is what the glass shows itself, and `left` what it leaves of the rest.
 float3 shown=0, left=1;
 Refracted r;
 r.o=DEEP ? hit.p+hit.up+n*hit.lift : hit.p+n*0.0002f; r.d=d; r.near=DEEP ? hit.lift*0.75f : 0.00015f;
 for(uint side=0;;side++) {
  if(!trace(scene,r.o,r.d,h,v,objects,indices,maps,pixels,parts,rests,copies,r.near)) {
   if(GLASSY && side) shows(s,shown+left*env(r.d,c,pixels),m,frosty);
   return s;
  }
  if(!side) s.far=distance(hit.p,h.p);
  if(GLASSY && !h.front) left*=absorbed(objects[h.id],distance(r.o,h.p));
  b=material(objects[h.id],maps[h.id],h,width+c.look.y*s.far,pixels);
  if(!GLASSY || !first || b.trans<0.5f || side==GLASS_SIDES) break;
  if(LAYERED) cover(b,h,maps,steps);
  onward(r,h,b,shown,left,c,pixels);
  if(LAYERED && b.frost>0.04f && r.edge.place==LEAVING) {
   r.d=aside(normalize(lean(r.d,-h.n,b.frost)),-h.n,spread(b.frost),0,1,square);
   s.spreads=spread(b.frost)*NOTHING;
  }
 }
 d=r.d;
 // In a dull reflection a part shows its average without its patterns.
 float wide=2*(width+c.look.y*s.far);
 if(LAYERED && first && c.memory.w && mirrors(m,n,view)) glance(b,h,-d,wide,blurred(m,wide,s.far),MIRRORED,c,objects,maps,steps,memory);
 else if(LAYERED && cover(b,h,maps,steps)) lay(b,h,objects[h.id],maps,steps+maps[h.id].span.y,axes(h,objects[h.id],maps));
 stain(b,h.p,wide*0.5f,wide*0.5f,objects[h.id],c);
 if(c.traces.y) rained(b,h,d,wide*0.5f,objects[h.id].state.w,c);
 // And its shine is as wide as that reflection is dull: a matt road shows no glints of the rims above it.
 float dull=LAYERED && m.coat>0 ? m.coatRough : mirror;
 dull*=dull*dull*dull;
 b.rough=min(1.f,sqrt(sqrt(b.rough*b.rough*b.rough*b.rough+dull)));
 if(LAYERED) b.coatRough=min(1.f,sqrt(sqrt(b.coatRough*b.coatRough*b.coatRough*b.coatRough+dull)));
 float3 lit=b.emission+direct(scene,f,h,b,-d,c,seed,true,false,worth<0.1f,0,things)+(LAYERED || (GLASSY && b.trans>0) ? skylit(b,h.n,-d,c,pixels) : scattered(b,h.n,c,pixels));
 if(GLASSY && first) lit=shown+left*lit;
 if(BURNING || !first) lit=mix(s.blurred,lit,saturate(worth/0.03f-1));
 shows(s,lit,m,frosty);
 return s;
}
// What is left of the light of the sky once it gets to something in tinted glass or water, and of light that the thing sends out and the near side mirrors back to it.
// Beyond a side that it goes in by, light keeps to a cone, where its mean way is 1.2 times as long as the straight one. What the side mirrors goes flatter: 3 times.
static void deep(instance_acceleration_structure scene,Hit h,device const Instance& glass,thread float3& kept,thread float3& again) {
 if(!as_type<uint>(glass.emission.w)) return;
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle);
 auto up=q.intersect(ray(h.p+h.n*0.0002f,h.n.y>-0.2f ? float3(0,1,0) : h.n,0.0002f,NOTHING),scene,SOLID);
 float far=up.type==intersection_type::none ? 0 : up.distance;
 kept=absorbed(glass,1.2f*far); again=absorbed(glass,6*far);
}
// What the viewport shows of a point: `fine` is how much of the floor's grid a pixel covers. The last number is less than 1 where the pixel shows only some of the
// ways that light takes through frost: 0.5 where it needs the mean of those around it in full.
static float4 light(Hit hit,float3 view,float2 fine,uint2 square,uint open,SHADE_PARAMS) {
 uint id=hit.id,seed=1;
 float3 n=hit.n;
 float width=c.look.y*distance(f.camera.xyz,hit.p)+c.look.z;
 Mat m=material(objects[id],maps[id],hit,width/max(0.15f,abs(dot(hit.n,view))),pixels);
 if(LAYERED) glance(m,hit,view,width,0,0,c,objects,maps,steps,memory);
 stain(m,hit.p,width,width,objects[id],c);
 if(c.traces.y) { rained(m,hit,view,width,objects[id].state.w,c); n=hit.n; }
 uint4 flags=objects[id].flags;
 if(f.counts.z==2) return float4((LAYERED ? m.n : n)*0.5f+0.5f,1);
 if(f.counts.z==4) { m={float3(0.6f),float3(0),0.6f,0,0,1.5f}; m.n=n; m.t=tangent(n); }
 if(flags.y && f.counts.w) {
  float2 g=abs(fract(hit.p.xz+0.5f)-0.5f)/fine;
  m.albedo*=mix(0.75f,1.f,saturate(min(g.x,g.y)));
 }
 float3 col=m.emission+m.albedo;
 // How far frost spreads what the glass shows.
 float spreads=0;
 if(f.counts.z!=1 && f.counts.z!=3) {
  float3 bumped=LAYERED ? m.n : n;
  Things things={v,objects,indices,maps,parts,copies,9,0};
  col=m.emission+direct(scene,f,hit,m,view,c,seed,true,false,false,open,things);
  float3 around=skylight(SOFT ? normalize(mix(bumped,n,m.sub)) : bumped,c,pixels), diffuse=m.albedo*(1-m.metal)*(1-F0(m));
  // The fibres of cloth in the light from all around, and what they leave for the rest.
  float under=1;
  if(SOFT && m.fuzz>0) {
   float glow=m.fuzz*min(1.f,fibres(dot(bumped,view),max(m.fuzzRough,0.1f)));
   under=1-glow*max3(m.dye.x,m.dye.y,m.dye.z);
   diffuse=diffuse*under+m.dye*glow;
  }
  Portions shows=portions(m,n,view);
  col+=around*diffuse*shows.dull;
  // Beside a fire a reflection asks for its light once more. Rough soil, bark and stone show next to nothing of it, at a slant too: theirs is left out, and one ball
  // stands for a whole fire in one that shows a little.
  float mirror=polish(m), worth=1;
  if(BURNING && m.coat<=0) {
   float3 kept=(1-mirror*mirror)*sheen(F0(m),mirror,dot(n,view));
   worth=max3(kept.x,kept.y,kept.z);
  }
  // Glass mirrors little where it is not seen flat, and soft shadows in that need no more looks at a lamp than three, which lie well around its middle.
  if(GLASSY && m.trans>0.5f && max3(shows.shine.x,shows.shine.y,shows.shine.z)<0.15f) { things.looks=3; things.first=3; }
  bool frosty=GLASSY && LAYERED && m.trans>0.5f && m.frost>0.04f;
  Mirrored there=mirrored(hit,m,view,width,worth,true,frosty,square,things,SHADE);
  // The surface hides what the side of a bump would mirror from below it.
  float clear=1;
  if(LAYERED && m.coat<=0) {
   float w=2*mirror*mirror+0.02f;
   clear=min(1.f,smoothstep(-w,w,dot(n,there.d))/max(smoothstep(-w,w,dot(m.n,there.d)),0.001f));
  }
  // The rays of a still find a lamp with a size in glass, though glass has no light of it.
  if(GLASSY && m.trans>0.01f) there.blurred+=intersectLights(f,hit.p,there.d,there.far,-1,2*NOTHING)*(1-softness(mirror))*m.trans;
  spreads=max(frosty ? strewn(m.frost)*there.far : 0,there.spreads);
  col+=there.blurred*shows.shine*(clear*under)+there.sharp*shows.coat;
  if(GLASSY && m.trans>0.01f) {
   // What stands behind the glass, by the way that light takes through it: from side to side, bent at each, to the first thing that is no glass. A side that
   // it goes in by also stands for the one that it leaves by. With frost, one way goes as far as that and several go on from there.
   float blur=spread(m.frost), past=0, wide=0;
   bool leaving=false, split=false, filled=true;
   frosty=blur>0;
   float3 seen=0, sky=0, dim=1, leaves=0, tint=1;
   Refracted r, out;
   r.d=-view;
   pass(r,hit,m.ior);
   for(uint way=0;way<=FROST_WAYS;way++) {
    float3 shown=0, left=1;
    float away=0;
    if(LAYERED && way) {
     r=out;
     r.d=aside(normalize(lean(out.d,leaves,m.frost)),leaves,blur,way-1,FROST_WAYS,square);
     r.edge.place=ELSEWHERE;
     left=dim; away=past;
    }
    Hit b;
    Mat k;
    bool ends=false;
    for(uint side=0;side<GLASS_SIDES;side++) {
     Landing at;
     bool within=r.edge.place==WITHIN;
     bool found=next(r,LAYERED && leaving,b,at,WORLD);
     if(within && found) {
      float3 kept=absorbed(objects[TURNED ? owner(r.edge.own,copies) : r.edge.own],distance(r.o,b.p));
      left*=kept;
      if(!side && !way) tint=kept;
     }
     if(LAYERED && leaving) {
      if(!found) { split=true; break; }
      // What the glass stands on is as sharp behind it as it is, by one way.
      frosty=leaving=false;
     }
     if(!split) shown+=left*intersectLights(f,r.o,r.d,found ? distance(r.o,b.p) : NOTHING,-1,2*NOTHING);
     // A single sheet has no far side either.
     if(!found) { filled=filled && !side; break; }
     away+=distance(r.o,b.p);
     k=m;
     if(same(b,hit)) { if(LAYERED) { k.n=b.n; k.t=tangent(b.n); } }
     else {
      float broad=width+c.look.y*away+(split ? blur*(away-past) : 0);
      k=material(objects[b.id],maps[b.id],b,broad,pixels);
      ends=k.trans<=0.01f;
      if(LAYERED && ends && c.memory.w) glance(k,b,-r.d,2*broad,0,MIRRORED,c,objects,maps,steps,memory);
      else if(LAYERED && cover(k,b,maps,steps)) lay(k,b,objects[b.id],maps,steps+maps[b.id].span.y,axes(b,objects[b.id],maps));
      stain(k,b.p,width,width,objects[b.id],c);
      if(c.traces.y) rained(k,b,r.d,width,objects[b.id].state.w,c);
     }
     if(ends) break;
     onward(r,b,k,shown,left,c,pixels);
     filled=filled && r.edge.place!=LEAVING && side+1<GLASS_SIDES;
     leaving=frosty && !split && r.edge.place==LEAVING;
    }
    if(!way) sky=(LAYERED && m.frost>0 ? frostedSky(r.d,m.n,m.frost,c,pixels) : env(r.d,c,pixels))/(filled ? m.ior*m.ior : 1);
    if(LAYERED && split && !way) {
     leaving=false;
     out=r; leaves=-b.n; dim=left; past=away;
     // A lamp with a size glows in it, as wide as the frost spreads its light: as if this side mirrored it. The four pixels ask for other places of it.
     b.n=leaves;
     things.looks=2; things.first=2*square.x;
     Mat pane={float3(1),float3(0),max(0.6f*m.frost,0.035f),1,0,1.5f};
     pane.n=leaves; pane.t=tangent(leaves);
     for(uint i=0;i<f.counts.x;i++) if(f.lights[i].pk.w==3) shed(shown,f.lights[i],false,scene,f,b,pane,reflect(-r.d,leaves),c,seed,true,false,ALL,things);
     seen+=shown*left;
     continue;
    }
    // Lit here and not on the way: pixels are worked out many at a time, and theirs end after different sides.
    if(ends) {
     k.trans=0;
     // Much of what a rough thing sends out within the glass is mirrored by the near side, and scattered again.
     float out=(0.91f+0.14f*(1.5f-m.ior))/(m.ior*m.ior);
     float3 kept=1, again=1;
     if(filled && r.edge.place==WITHIN) deep(scene,b,objects[TURNED ? owner(r.edge.own,copies) : r.edge.own],kept,again);
     if(filled) k.albedo*=mix(out/(1-(1-out)*again*k.albedo),float3(1),k.metal);
     Portions s=portions(k,b.n,-r.d);
     if(filled) s.shine*=mix(1.f,out,softness(k.rough)*(1-k.metal));
     // Chrome in there mirrors what stands around it too. A floor shows so little of that that it goes without.
     float3 mirrors=s.shine*(1-k.rough*k.rough)+s.coat;
     Mirrored within=mirrored(b,k,-r.d,width+c.look.y*away,split ? 0 : 0.5f*max3(mirrors.x,mirrors.y,mirrors.z),false,false,square,things,SHADE);
     things.looks=split ? 1 : 9; things.first=split ? 4*(way-1)+square.x : 0;
     shown+=left*(k.emission+direct(scene,f,b,k,-r.d,c,seed,true,false,false,0,things)+kept*scattered(k,LAYERED ? k.n : b.n,c,pixels)*s.dull+within.blurred*s.shine+within.sharp*s.coat);
     left=0;
    }
    float across=blur*(ends ? away-past : NOTHING);
    // What is so near that no pixel shows its blur needs only one way.
    if(!split || across<0.5f*width) { seen+=(shown+left*sky)*(split ? float(FROST_WAYS+1-way)/float(FROST_WAYS) : 1); break; }
    seen+=(shown+left*sky)/float(FROST_WAYS);
    wide+=across/float(FROST_WAYS);
   }
   spreads=max(spreads,wide);
   if(filled) {
    Portions less=portions(m,n,view,true);
    col+=there.blurred*(less.shine-shows.shine)*(clear*under);
    shows.through=less.through;
   }
   // What the far side mirrors has gone through the glass twice.
   else if(any(tint<1)) col+=there.blurred*(portions(m,n,view,true).shine-shows.shine)*((1-tint*tint)*clear*under);
   col+=seen*shows.through;
  }
 }
 // Blurs that no pixel shows need no mean.
 return float4(display(col,c.optical.x,c.look.x),LAYERED && GLASSY ? 1-0.5f*saturate(0.5f*spreads/width-0.5f) : 1);
}
// Leaves no trace of which pixel of frosted glass followed which ways. Each takes the mean of a window in which every pixel of the block of four by four counts
// as much, whichever pixel the window lies around. `shown` is a copy of what `picture` holds.
kernel void studioBlend(constant Config& c [[buffer(9)]],texture2d<float,access::write> picture [[texture(0)]],texture2d<float,access::read> shown [[texture(1)]],
 uint2 at [[thread_position_in_grid]]) {
 float4 own=shown.read(at), sum=0;
 if(own.w>0.998f) return;
 int2 size=int2(shown.get_width(),shown.get_height());
 for(int y=-2;y<=2;y++) for(int x=-2;x<=2;x++) {
  int2 p=int2(at)+int2(x,y);
  if(any(p<0) || any(p>=size)) continue;
  float4 one=shown.read(uint2(p));
  if(one.w<=0.998f) sum+=(abs(x)==2 ? 0.5f : 1)*(abs(y)==2 ? 0.5f : 1)*float4(undisplay(one.xyz,c.optical.x,c.look.x),1);
 }
 float3 mean=mix(undisplay(own.xyz,c.optical.x,c.look.x),sum.xyz/sum.w,2*(1-own.w));
 picture.write(float4(display(mean,c.optical.x,c.look.x),1),at);
}

// How a ball bends light: on its way out as much as on its way in.
static float3 bent(float3 d,float3 n,float ior) {
 float3 in=refract(d,n,1/ior);
 return normalize(2*dot(in,d)*in-d);
}
// The next falling drop on a way, or false. `near` is how far that has been followed. A drop is met where light goes in.
static bool droplet(instance_acceleration_structure scene,float3 o,float3 d,float far,thread float& near,thread Hit& h,device const Vertex* v,device const Instance* objects,device const uint* indices,
 device const Maps* maps,device const Images& pixels,device const uint* parts,device const Rest* rests,device const float4* copies) {
 for(uint i=0;i<16;i++) {
  if(!trace(scene,o,d,h,v,objects,indices,maps,pixels,parts,rests,copies,near,0.001f,FINE)) return false;
  float at=distance(o,h.p);
  if(at>=far) return false;
  near=at+0.0001f;
  if(h.front) return true;
 }
 return false;
}
constant uint DROPS=4;
// Puts the drops before what a pixel of the viewport shows. Each lets through what does not go by it: that is followed to the first thing behind.
static float3 falling(float3 shown,float3 o,float3 d,float far,uint2 square,SHADE_PARAMS) {
 float near=0.0002f, left=1;
 float3 sum=0;
 for(uint i=0;i<DROPS;i++) {
  Hit h;
  if(!droplet(scene,o,d,far,near,h,v,objects,indices,maps,pixels,parts,rests,copies)) break;
  float width=c.look.y*near+c.look.z;
  Mat m=material(objects[h.id],maps[h.id],h,width,pixels);
  float3 on=bent(d,h.n,m.ior);
  float back=fresnel(F0(m),-dot(d,h.n)).x;
  Things things={v,objects,indices,maps,parts,copies,3,3};
  m.n=h.n; m.t=tangent(h.n);
  Mirrored before=mirrored(h,m,-d,width,1,true,false,square,things,SHADE);
  float3 col=back*(before.far<NOTHING ? before.blurred : env(reflect(d,h.n),c,pixels));
  // As a mirror would have to stand for light to go there.
  h.n=normalize(on-d+0.0001f*tangent(d)); m.n=h.n; m.t=tangent(h.n);
  Mirrored behind=mirrored(h,m,-d,width,1,true,false,square,things,SHADE);
  col+=(1-back)*((behind.far<NOTHING ? behind.blurred : env(on,c,pixels))+intersectLights(f,h.p,on,behind.far,-1,2*NOTHING));
  sum+=left*saturate(h.uv.x)*col;
  left*=1-saturate(h.uv.x);
 }
 return sum+left*shown;
}

// MARK: Relief. A surface with relief is cut into triangles of an even size and each point moves by
// the height there. The CPU plans the cuts (Relief.swift); these place the points and join them up.
struct Seed { float4 p,n,d,m; };
struct Cut { uint4 corners,counts; };
struct Piece { uint4 at,span; };
struct Patch { uint4 at,faces; };
struct Crease { float4 a,b,ma,mb,ua,ub,ca,cb; };
struct Near { uint crease; packed_float3 more; };
struct Relief { uint4 base,more; float4 scale,height,band; uint4 program,bend; };
struct Bend { uint4 joints[2]; float4 shares[2]; float4 way; };
struct Spread { float3 p,n,d; float size; float2 uv; float dense; };
#define RELIEF_ARGS constant Relief& c [[buffer(1)]], device const Cut* cuts [[buffer(3)]], device const Piece* pieces [[buffer(9)]], device const Patch* patches [[buffer(10)]]

// How many pieces a row has. Rows go from corner A, which is row 0, to side BC.
static uint rowWidth(uint row,uint4 counts) { uint rows=max(counts.x,counts.y); return (counts.z*row+rows-1)/rows; }
static bool before(float3 a,float3 b) { return a.x!=b.x ? a.x<b.x : a.y!=b.y ? a.y<b.y : a.z<b.z; }
// Point k of a side cut into n. Every triangle that has the side gets the same point to the last bit.
static Spread onSide(Seed a,Seed b,uint k,uint n) {
 if(before(b.p.xyz,a.p.xyz)) { Seed c=a; a=b; b=c; k=n-k; }
 float t=float(k)/float(n);
 float4 p=mix(a.p,b.p,t), m=mix(a.n,b.n,t), d=mix(a.d,b.d,t);
 float dense=mix(a.m.w,b.m.w,t);
 if(k==0) { p=a.p; d=a.d; m=a.n; dense=a.m.w; }
 if(k==n) { p=b.p; d=b.d; m=b.n; dense=b.m.w; }
 return {p.xyz,normalize(m.xyz),normalize(d.xyz),d.w,float2(p.w,m.w),dense};
}
static Spread between(Spread a,Spread b,float t) {
 return {mix(a.p,b.p,t),normalize(mix(a.n,b.n,t)),normalize(mix(a.d,b.d,t)),mix(a.size,b.size,t),mix(a.uv,b.uv,t),mix(a.dense,b.dense,t)};
}
static Spread spread(Cut cut,device const Seed* seeds,uint row,uint column) {
 Seed a=seeds[cut.corners.x], b=seeds[cut.corners.y], c=seeds[cut.corners.z];
 uint4 n=cut.counts;
 uint rows=max(n.x,n.y), width=rowWidth(row,n);
 uint kb=(2*row*n.x+rows)/(2*rows), kc=(2*row*n.y+rows)/(2*rows);
 bool last=row==rows, left=column==0;
 if(last || left || column==width) {
  // One call for all three sides: compiled twice, the same sum may round in two ways.
  Seed from=last ? b : a, to=last || !left ? c : b;
  return onSide(from,to,last ? column : left ? kb : kc,last ? n.z : left ? n.x : n.y);
 }
 return between(onSide(a,b,kb,n.x),onSide(a,c,kc,n.y),float(column)/float(width));
}

// Where `spread` puts a point between the corners of its triangle, for numbers that belong to them.
struct Share { float3 parts; uint from,to; float t; bool side; };
static Share share(Cut cut,device const Seed* seeds,uint row,uint column) {
 uint4 n=cut.counts;
 uint rows=max(n.x,n.y), width=rowWidth(row,n), kb=(2*row*n.x+rows)/(2*rows), kc=(2*row*n.y+rows)/(2*rows);
 bool last=row==rows, left=column==0;
 if(last || left || column==width) {
  // The same to the last bit for every triangle that has the side, as in `onSide`.
  uint a=last ? 1 : 0, b=last || !left ? 2 : 1, k=last ? column : left ? kb : kc, count=last ? n.z : left ? n.x : n.y;
  if(before(seeds[cut.corners[b]].p.xyz,seeds[cut.corners[a]].p.xyz)) { uint c=a; a=b; b=c; k=count-k; }
  if(k==count) { a=b; k=0; }
  return {0,a,b,float(k)/float(count),true};
 }
 float b=float(kb)/float(n.x), c=float(kc)/float(n.y), t=float(column)/float(width);
 return {float3((1-t)*(1-b)+t*(1-c),(1-t)*b,t*c),0,0,0,false};
}
static float among(Share s,float3 corners) { return s.side ? mix(corners[s.from],corners[s.to],s.t) : dot(s.parts,corners); }

// The height of a place on a seam: half of what each of its two sides has there.
static float both(device const Step* rows,uint counts,float3 p,float3 n,float width,float4 uv,float dense,device const Images& pixels) {
 return 0.5f*(height(rows,counts,p,n,width,Sheet{p,uv.xy,0,0,dense},pixels)+height(rows,counts,p,n,width,Sheet{p,uv.zw,0,0,dense},pixels));
}
// The one height that both sides of a seam take where they meet, `along` it from end to end. Where
// several seams end, all of them come to the same.
static float seam(device const Step* rows,uint counts,Crease e,float along,float grow,float band,float width,float dense,device const Images& pixels) {
 float3 a=e.a.xyz*grow, b=e.b.xyz*grow;
 if(along<=0) return both(rows,counts,a,normalize(e.ma.xyz),width,e.ca,dense,pixels);
 if(along>=1) return both(rows,counts,b,normalize(e.mb.xyz),width,e.cb,dense,pixels);
 float level=both(rows,counts,mix(a,b,along),normalize(mix(e.ma.xyz,e.mb.xyz,along)),width,mix(e.ua,e.ub,along),dense,pixels);
 float whole=distance(e.a.xyz,e.b.xyz), da=along*whole/band, db=(1-along)*whole/band;
 if(da<1) level+=(1-da)*(both(rows,counts,a,normalize(e.ma.xyz),width,e.ca,dense,pixels)-both(rows,counts,a,normalize(e.ma.xyz),width,e.ua,dense,pixels));
 if(db<1) level+=(1-db)*(both(rows,counts,b,normalize(e.mb.xyz),width,e.cb,dense,pixels)-both(rows,counts,b,normalize(e.mb.xyz),width,e.ub,dense,pixels));
 return level;
}

// Which piece of its patch a point belongs to, and its row and column there.
static Piece locate(device const Piece* pieces,device const Cut* cuts,Patch patch,uint id,thread uint& row,thread uint& column) {
 uint at=patch.at.x;
 while(at+1<patch.at.x+patch.at.y && pieces[at+1].at.y<=id) at++;
 Piece piece=pieces[at];
 uint4 counts=cuts[piece.at.x].counts;
 row=piece.span.x; column=id-piece.at.y;
 for(;;row++) {
  uint width=rowWidth(row,counts), first=min(piece.span.z,width), count=min(piece.span.w,width)-first+1;
  if(column<count) { column+=first; break; }
  column-=count;
 }
 return piece;
}

kernel void reliefPoints(RELIEF_ARGS, device const Images& pixels [[buffer(13)]], device Vertex* v [[buffer(0)]], device Rest* rests [[buffer(16)]], device const Seed* seeds [[buffer(2)]],
 device const Crease* creases [[buffer(11)]], device const Near* nearby [[buffer(12)]], device const Step* steps [[buffer(14)]],
 uint group [[threadgroup_position_in_grid]], uint id [[thread_index_in_threadgroup]]) {
 Patch patch=patches[c.more.z+group];
 if(id>=patch.at.w) return;
 uint row, column;
 Cut cut=cuts[locate(pieces,cuts,patch,id,row,column).at.x];
 Spread s=spread(cut,seeds,row,column);
 // Beside a sharp edge the two sides close up, so that neither sticks out past the other.
 // Sideways it goes with the edge itself: by its own height it would fold over its neighbours.
 float3 way=s.d, aside=0, border=0;
 float nearest=c.band.x, along=0; uint which=~0u;
 Share here=share(cut,seeds,row,column);
 for(uint i=0;i<cut.counts.w;i++) {
  Near near=nearby[cut.corners.w+i];
  Crease e=creases[near.crease];
  float3 side=e.b.xyz-e.a.xyz;
  float t=saturate(dot(s.p-e.a.xyz,side)/dot(side,side)), away=distance(s.p,e.a.xyz+side*t);
  // Farther over the surface than through the air: across a gap or a fold.
  if(away<nearest && any(float3(near.more)!=0)) away+=among(here,near.more);
  if(away<nearest) { nearest=away; along=t; which=near.crease; }
 }
 if(which!=~0u) {
  Crease e=creases[which];
  float3 mitre=along<=0 ? e.ma.xyz : along>=1 ? e.mb.xyz : mix(e.ma.xyz,e.mb.xyz,along);
  if(nearest<2e-6f) way=mitre;
  else {
   aside=(mitre-way)*(1-nearest/c.band.x);
   border=mix(e.a.xyz,e.b.xyz,along);
  }
 }
 float grow=c.scale.w, size=s.size*grow;
 float3 p=s.p*grow, facing=normalize(way+aside);
 device const Step* rows=steps+c.more.w;
 uint counts=c.program.x;
 Sheet flat={p,s.uv,0,0,s.dense/grow};
 if(c.program.y) {
  Seed A=seeds[cut.corners.x], B=seeds[cut.corners.y], C=seeds[cut.corners.z];
  float2 uv=float2(A.p.w,A.n.w);
  slopes((B.p.xyz-A.p.xyz)*grow,(C.p.xyz-A.p.xyz)*grow,float2(B.p.w,B.n.w)-uv,float2(C.p.w,C.n.w)-uv,flat.gu,flat.gv);
 }
 float level=height(rows,counts,p,facing,size,flat,pixels), meeting=0;
 if(c.program.y && which!=~0u) {
  // Texture coordinates jump at a seam, and the heights with them. Both sides go to one height there.
  Crease e=creases[which];
  meeting=seam(rows,counts,e,along,grow,c.band.x,size,flat.dense,pixels);
  // The coordinates of this side come from the seam: read across the triangle, they would differ a
  // little in the next one, which has the same point.
  float3 at=mix(e.a.xyz,e.b.xyz,along)*grow;
  float4 uv=mix(e.ua,e.ub,along);
  Sheet own={at,distance(s.uv,uv.xy)<=distance(s.uv,uv.zw) ? uv.xy : uv.zw,0,0,flat.dense};
  level=nearest<2e-6f ? meeting : level+(1-nearest/c.band.x)*(meeting-height(rows,counts,at,facing,size,own,pixels));
 }
 float rise=clamp((level-c.height.y)*c.height.x,-c.height.z,0.f)+c.height.w;
 float3 to=p+way*rise;
 if(any(aside!=0)) {
  float edge=c.program.y ? meeting : height(rows,counts,border*grow,facing,size,flat,pixels);
  to+=aside*(clamp((edge-c.height.y)*c.height.x,-c.height.z,0.f)+c.height.w);
 }
 // The slope of what these triangles can show: the smooth normal of the surface they make.
 float3 t=tangent(s.n), b=cross(s.n,t);
 float e=size*0.7f;
 float2 slope=float2(height(rows,counts,p+t*e,facing,size,flat,pixels),height(rows,counts,p+b*e,facing,size,flat,pixels))-height(rows,counts,p,facing,size,flat,pixels);
 slope*=c.height.x/e;
 slope*=min(1.f,4/max(length(slope),1e-6f));
 float3 n=normalize(s.n-t*slope.x-b*slope.y);
 uint slot=patch.at.z+id;
 v[c.base.x+slot]={float4(to/c.scale.xyz,s.uv.x),float4(normalize(n*c.scale.xyz),s.uv.y)};
 rests[c.base.y+slot]={packed_float3(p),packNormal(s.n)};
 if(c.bend.y) rests[c.bend.x+slot]={packed_float3(to),packNormal(n)};
}

// MARK: Relief on a surface that bends. First what takes each seed along, then the points between them.
kernel void reliefBends(constant Relief& c [[buffer(1)]], device float4x4* frames [[buffer(11)]], device const Bend* bends [[buffer(12)]],
 device const float4x4* palette [[buffer(14)]], uint id [[thread_position_in_grid]]) {
 Bend b=bends[c.bend.z+id];
 float4x4 all=float4x4(0);
 for(uint k=0;k<8;k++) {
  float share=b.shares[k/4][k%4];
  if(share<=0) continue;
  float4x4 m=palette[b.joints[k/4][k%4]];
  // What `poseVertex` does along the normal belongs to the shift.
  float3 shift=m[3].xyz+float3x3(m[0].xyz,m[1].xyz,m[2].xyz)*(b.way.xyz*(b.way.w*m[3].w))+b.way.w*float3(m[0].w,m[1].w,m[2].w);
  all+=share*float4x4(float4(m[0].xyz,0),float4(m[1].xyz,0),float4(m[2].xyz,0),float4(shift,1));
 }
 frames[c.bend.z+id]=all;
}
static void carry(float4x4 m,float3 p,float3 n,thread float3& to,thread float3& way) {
 to=m[0].xyz*p.x+m[1].xyz*p.y+m[2].xyz*p.z+m[3].xyz;
 way=m[0].xyz*n.x+m[1].xyz*n.y+m[2].xyz*n.z;
}
kernel void reliefPose(RELIEF_ARGS, device Vertex* v [[buffer(0)]], device const Rest* rests [[buffer(16)]], device const Seed* seeds [[buffer(2)]],
 device const float4x4* frames [[buffer(11)]], uint group [[threadgroup_position_in_grid]], uint id [[thread_index_in_threadgroup]]) {
 Patch patch=patches[c.more.z+group];
 if(id>=patch.at.w) return;
 uint row, column, slot=patch.at.z+id;
 Cut cut=cuts[locate(pieces,cuts,patch,id,row,column).at.x];
 Rest still=rests[c.bend.x+slot];
 float3 p=float3(still.p)/c.scale.xyz, n=unpackNormal(still.n)*c.scale.xyz, to[3], way[3], at, facing;
 for(uint k=0;k<3;k++) carry(frames[cut.corners[k]],p,n,to[k],way[k]);
 // Triangles that share a side take it from the same two seeds, in the same order.
 Share here=share(cut,seeds,row,column);
 if(here.side) { at=mix(to[here.from],to[here.to],here.t); facing=mix(way[here.from],way[here.to],here.t); }
 else { at=to[0]*here.parts.x+to[1]*here.parts.y+to[2]*here.parts.z; facing=way[0]*here.parts.x+way[1]*here.parts.y+way[2]*here.parts.z; }
 Vertex old=v[c.base.x+slot];
 v[c.base.x+slot]={float4(at,old.p.w),float4(length_squared(facing)>1e-10f ? normalize(facing) : normalize(n),old.n.w)};
}

kernel void reliefFaces(RELIEF_ARGS, device const Vertex* v [[buffer(0)]], device uint* indices [[buffer(4)]], device uint* remap [[buffer(5)]],
 device uchar* local [[buffer(6)]], device Batch* batches [[buffer(7)]], uint id [[thread_position_in_grid]]) {
 uint number=c.more.z+id;
 Patch patch=patches[number];
 uint first=c.base.x+patch.at.z, map=c.base.w+patch.at.z, face=patch.faces.x;
 uint corners=c.more.x+3*face;
 float3 low=float3(INFINITY), high=-low;
 for(uint i=0;i<patch.at.w;i++) {
  float3 p=v[first+i].p.xyz;
  low=min(low,p); high=max(high,p);
  remap[map+i]=first+i;
 }
 batches[c.more.y+number]={float4((high+low)*0.5f,length(high-low)*0.5f+1e-5f),uint4(map,patch.at.w,corners,patch.faces.y)};
 for(uint k=0;k<patch.at.y;k++) {
  Piece piece=pieces[patch.at.x+k];
  uint4 counts=cuts[piece.at.x].counts, span=piece.span;
  uint upper=piece.at.y, wide=rowWidth(span.x,counts);
  for(uint row=span.x;row<span.y;row++) {
   uint next=rowWidth(row+1,counts), from=min(span.z,wide), below=min(span.z,next);
   uint lower=upper+min(span.w,wide)-from+1;
   for(uint j=span.z;j<span.w;j++) {
    uint3 faces[2]={uint3(lower+j-below,lower+j+1-below,upper+min(j,wide)-from),uint3(upper+j-from,lower+j+1-below,upper+j+1-from)};
    for(uint i=0;i<2;i++) if(j<(i ? wide : next)) {
     // Metal's builder takes triangles in pairs. One without area takes its neighbour with it and leaves
     // a hole that rays pass, unless its corners are one and the same point.
     float3 p0=v[first+faces[i].x].p.xyz, p1=v[first+faces[i].y].p.xyz, p2=v[first+faces[i].z].p.xyz;
     if(all(p0==p1) || all(p1==p2) || all(p2==p0)) faces[i]=uint3(faces[i].x);
     for(uint q=0;q<3;q++) { local[corners++]=uchar(faces[i][q]); indices[c.base.z+3*face+q]=first+faces[i][q]; }
     face++;
    }
   }
   upper=lower; wide=next;
  }
 }
}

fragment float4 studioShade(Surface s [[stage_in]], uint tri [[primitive_id]], STUDIO_ARGS, device const uint4* memory [[buffer(12)]]) {
 uint j=maps[TURNED ? owner(s.object,copies) : s.object].span.x+3*tri;
 uint3 corners=uint3(indices[j],indices[j+1],indices[j+2]);
 return shade(s,corners,v,f,objects,scene,indices,c,maps,pixels,steps,parts,rests,copies,memory);
}

fragment float4 studioMeshShade(ShadedSurface s [[stage_in]], STUDIO_ARGS, device const uint4* memory [[buffer(12)]]) {
 return shade(Surface{s.position,s.p,s.n,s.uv,s.object},s.corners,v,f,objects,scene,indices,c,maps,pixels,steps,parts,rests,copies,memory);
}

// The viewport of a scene with very many copies. Their triangles are about as small as a pixel too, and here a ray finds the one that shows. What
// is drawn over the scene needs its depth.
struct Sight { float4 color [[color(0)]]; float depth [[depth(any)]]; };
struct Whole { float4 position [[position]]; };
vertex Whole studioWhole(uint id [[vertex_id]]) { return {float4(id==1 ? 3 : -1,id==2 ? 3 : -1,0,1)}; }
constant float3 BACKDROP=float3(0.115f,0.14f,0.18f);
static float4 veiled(float4 shown,float3 o,float3 d,float far,uint2 square,SHADE_PARAMS) {
 return !GLASSY || !c.traces.z ? shown : float4(display(falling(undisplay(shown.xyz,c.optical.x,c.look.x),o,d,far,square,SHADE),c.optical.x,c.look.x),shown.w);
}
fragment Sight studioSight(Whole at [[stage_in]],STUDIO_ARGS,device const uint4* memory [[buffer(12)]]) {
 float3 o,d;
 sightline(at.position.xy/c.screen.xy,f,c,o,d);
 Hit h;
 uint2 square=studio::square(uint2(at.position.xy));
 if(!trace(scene,o,d,h,v,objects,indices,maps,pixels,parts,rests,copies)) {
  if(!c.traces.z) discard_fragment();
  return {veiled(float4(BACKDROP,1),o,d,NOTHING,square,v,f,objects,scene,indices,c,maps,pixels,steps,parts,rests,copies,memory),1};
 }
 float3 view=normalize(f.camera.xyz-h.p);
 float width=c.look.y*distance(f.camera.xyz,h.p)+c.look.z;
 float4 clip=f.vp*float4(h.p,1);
 float4 shown=light(h,view,max(width/max(0.05f,abs(dot(h.n,view))),0.0001f),square,0,v,f,objects,scene,indices,c,maps,pixels,steps,parts,rests,copies,memory);
 return {veiled(shown,o,d,distance(o,h.p),square,v,f,objects,scene,indices,c,maps,pixels,steps,parts,rests,copies,memory),saturate(clip.z/clip.w)};
}

// The viewport of a scene with relief. Its triangles are about as small as a pixel, and drawing them
// would shade every pixel several times. A ray finds the one point that shows.
// Puts the triangles of water among those of the scene. from: the number of its first point there, and of its first corner.
kernel void pourPoints(device Vertex* v [[buffer(0)]],constant uint4& from [[buffer(1)]],device const Vertex* points [[buffer(2)]],uint i [[thread_position_in_grid]]) { v[from.x+i]=points[i]; }
kernel void pourFaces(constant uint4& from [[buffer(1)]],device const uint* corners [[buffer(3)]],device uint* indices [[buffer(4)]],uint i [[thread_position_in_grid]]) {
 indices[from.y+i]=from.x+corners[i];
}

kernel void studioView(STUDIO_ARGS,device const uint4* memory [[buffer(12)]],texture2d<float,access::write> output [[texture(0)]],uint2 xy [[thread_position_in_grid]]) {
 float3 o,d;
 sightline((float2(xy)+0.5f)/float2(output.get_width(),output.get_height()),f,c,o,d);
 Hit h;
 bool found=trace(scene,o,d,h,v,objects,indices,maps,pixels,parts,rests,copies);
 if(BURNING && c.lit.z) {
  float where;
  float3 turn=bends(c.volumes,c.clouds.x,o,d,found ? distance(o,h.p) : NOTHING,where);
  if(any(turn!=0)) {
   float3 on=normalize(d+turn);
   o+=where*(d-on); d=on;
   found=trace(scene,o,d,h,v,objects,indices,maps,pixels,parts,rests,copies);
  }
 }
 if(!found) {
  float3 none=veiled(float4(BACKDROP,1),o,d,NOTHING,square(xy),v,f,objects,scene,indices,c,maps,pixels,steps,parts,rests,copies,memory).xyz;
  if(AIRY) none=behind(crosses(c.volumes,c.clouds.x,o,d,NOTHING,c.look.z,c.look.y),none,c);
  output.write(float4(none,1),xy);
  return;
 }
 if(c.sampleInfo.w) pinpoint(h,d,scene);
 float3 view=normalize(f.camera.xyz-h.p);
 float width=c.look.y*distance(f.camera.xyz,h.p)+c.look.z;
 float4 shown=light(h,view,max(width/max(0.05f,abs(dot(h.n,view))),0.0001f),square(xy),0,v,f,objects,scene,indices,c,maps,pixels,steps,parts,rests,copies,memory);
 shown=veiled(shown,o,d,distance(o,h.p),square(xy),v,f,objects,scene,indices,c,maps,pixels,steps,parts,rests,copies,memory);
 if(AIRY) shown.xyz=behind(crosses(c.volumes,c.clouds.x,o,d,distance(o,h.p),c.look.z,c.look.y),shown.xyz,c);
 output.write(shown,xy);
}

// MARK: A picture of the sky, made ready once for what gathers light from more than one side: see `Skylight`.

// How many texels a side of the cube has.
constant uint DOMED=256;
// The way to a point of one of its sides, each from -1 to 1.
static float3 sideways(float2 p,uint side) {
 switch(side) {
  case 0: return float3(1,-p.y,-p.x);
  case 1: return float3(-1,-p.y,p.x);
  case 2: return float3(p.x,1,p.y);
  case 3: return float3(p.x,-1,-p.y);
  case 4: return float3(p.x,-p.y,1);
  default: return float3(-p.x,-p.y,-1);
 }
}
// How much of the sky lies there, for one of a side's `2x2`.
static float share(float3 way) { float s=dot(way,way); return 1/(s*sqrt(s)); }
static float brightness(float3 v) { return dot(v,float3(0.2126f,0.7152f,0.0722f)); }
// The average of the picture in each texel. No pixel of it is missed, however small: it may be the sun.
kernel void studioPaint(constant Config& c [[buffer(9)]],device const Images& pixels [[buffer(11)]],texture2d_array<float,access::write> out [[texture(0)]],
 uint3 at [[thread_position_in_grid]]) {
 // Texels are largest in the middle of a side.
 uint many=clamp(uint(1.28f*float(c.world.y)/float(4*DOMED))+1,2u,32u);
 float3 sum=0;
 float all=0;
 for(uint j=0;j<many;j++) for(uint i=0;i<many;i++) {
  float3 way=sideways(2*(float2(at.xy)+(float2(i,j)+0.5f)/float(many))/float(DOMED)-1,at.z);
  float part=share(way);
  // The most that half floats hold.
  sum+=part*clamp(painted(normalize(way),0,c,pixels),0.f,65504.f); all+=part;
 }
 out.write(float4(sum/all,1),at.xy,at.z);
}
// The brightest texel of each row, how bright and which one, and the light of them all.
kernel void studioBrightest(texture2d_array<float,access::read> dome [[texture(0)]],device float4* rows [[buffer(17)]],uint i [[thread_position_in_grid]]) {
 float4 row=0;
 for(uint x=0;x<DOMED;x++) {
  uint2 at=uint2(x,i%DOMED);
  float v=brightness(dome.read(at,i/DOMED).rgb);
  row.z+=v*share(sideways(2*(float2(at)+0.5f)/float(DOMED)-1,i/DOMED));
  if(v>row.x) row.xy=float2(v,x);
 }
 rows[i]=row;
}
// How far what belongs to a sun may be from its middle, as an angle, and the square of that on a ball of size 1.
constant float REACH=0.1f;
static float around() { float far=2*sin(0.5f*REACH); return far*far; }
// What is so small and bright that it lights like a lamp and casts shadows: all that stands out from the sky around it, six degrees from the brightest
// place. `pk.xyz` has how bright the sky is there, which is left in the copies, `dir.w` the cosine of how far it reaches, and `params.x` the square of
// half its radius. `pk.w` is 1 where stills aim at it, which may be too faint for a lamp.
kernel void studioSun(constant Config& c [[buffer(9)]],texturecube<float> dome [[texture(0)]],device const float4* rows [[buffer(17)]]) {
 const float reach=REACH;
 float4 best=0;
 float all=0;
 for(uint i=0;i<6*DOMED;i++) {
  all+=rows[i].z;
  if(rows[i].x>best.x) best=float4(rows[i].xy,i,0);
 }
 all*=4/float(DOMED*DOMED);
 uint row=uint(best.z);
 float3 way=normalize(sideways(2*(float2(best.y,row%DOMED)+0.5f)/float(DOMED)-1,row/DOMED)), light=0, edge=0;
 float wide=0;
 for(uint turn=0;turn<3;turn++) {
  float3 t=tangent(way), b=cross(way,t), mean=0;
  edge=0; light=0; wide=0;
  for(uint i=0;i<64;i++) {
   float a=2*M_PI_F*(i+0.5f)/64;
   edge+=dome.sample(DOME,cos(1.1f*reach)*way+sin(1.1f*reach)*(cos(a)*t+sin(a)*b),level(0)).rgb/64;
  }
  float heavy=0;
  for(uint j=0;j<40;j++) {
   float off=reach*(j+0.5f)/40, part=sin(off)*(reach/40)*(2*M_PI_F/48);
   for(uint i=0;i<48;i++) {
    float a=2*M_PI_F*(i+0.5f*(j&1))/48;
    float3 d=cos(off)*way+sin(off)*(cos(a)*t+sin(a)*b), more=part*max(dome.sample(DOME,d,level(0)).rgb-edge,0.f);
    float w=brightness(more);
    light+=more; mean+=w*d; heavy+=w; wide+=w*off*off;
   }
  }
  if(heavy<=0) break;
  wide/=heavy;
  // The last time around where it really is.
  if(turn<2) way=normalize(mean);
 }
 // The smaller it is, the fewer rays meet it by chance, and the more each of them brings. A matt surface would have more grain from that than from the rest of
 // the sky.
 float grainy=brightness(light)>0.5f*0.25f*all*sqrt(2*wide) ? 1 : 0;
 // Below a thirtieth of the light on a surface that turns to it, it is no lamp.
 float power=max3(light.x,light.y,light.z);
 if(brightness(light)<0.03f*0.25f*all || power<=0) { *c.sun={float4(edge,grainy),float4(way,2),float4(0),float4(0)}; return; }
 float3 colour=light/power;
 colour=select(1.055f*pow(colour,1/2.4f)-0.055f,12.92f*colour,colour<=0.0031308f);
 // The light of a disc is half the square of its radius away from its middle, squared, on average.
 *c.sun={float4(edge,grainy),float4(way,cos(reach)),float4(colour,power),float4(0.5f*wide,0,1,0)};
}
// For stills: how bright that is in each part of a ring around the sun, in the picture itself and not in the cube, where a small sun is wider. Then the shares
// of the rings, which needs all of them.
kernel void studioRing(constant Config& c [[buffer(9)]],device const Images& pixels [[buffer(11)]],device Aim& aim [[buffer(17)]],uint ring [[thread_position_in_grid]]) {
 Light sun=*c.sun;
 float3 n=sun.dir.xyz, t=tangent(n), b=cross(n,t);
 float all=0, most=0, low=begins(ring), size=begins(ring+1)-low;
 for(uint i=0;i<PARTS;i++) {
  float bright=0;
  for(uint k=0;k<8 && sun.pk.w>0;k++) {
   float q=around()*(low+size*(float(k/4)+0.5f)/2), a=2*M_PI_F*(float(i)+(float(k%4)+0.5f)/4)/PARTS;
   float3 d=(1-0.5f*q)*n+sqrt(q*(1-0.25f*q))*(cos(a)*t+sin(a)*b);
   bright+=brightness(max(clamp(painted(d,0,c,pixels),0.f,65504.f)-sun.pk.xyz,0.f));
  }
  all+=bright; most=max(most,bright);
  aim.parts[ring][i]=all;
 }
 for(uint i=0;i<PARTS;i++) aim.parts[ring][i]/=max(all,1e-20f);
 aim.rings[ring]=all*size;
 aim.most[ring]=most*PARTS/(M_PI_F*around());
}
kernel void studioRings(constant Config& c [[buffer(9)]],device Aim& aim [[buffer(17)]]) {
 float all=0, most=0;
 for(uint i=0;i<RINGS;i++) { all+=aim.rings[i]; aim.rings[i]=all; most=max(most,aim.most[i]); aim.most[i]=most; }
 for(uint i=0;i<RINGS;i++) { aim.rings[i]/=max(all,1e-20f); aim.most[i]/=max(all,1e-20f); }
 aim.to=float4(c.sun->dir.xyz,all>0 ? around() : 0);
}
// Takes the sun out.
kernel void studioCover(constant Config& c [[buffer(9)]],texture2d_array<float,access::read_write> dome [[texture(0)]],uint3 at [[thread_position_in_grid]]) {
 Light l=*c.sun;
 if(dot(normalize(sideways(2*(float2(at.xy)+0.5f)/float(DOMED)-1,at.z)),l.dir.xyz)<l.dir.w) return;
 dome.write(float4(min(dome.read(at.xy,at.z).rgb,l.pk.xyz),1),at.xy,at.z);
}
// One copy: what a surface gathers that is seen and faces along each side. `which` has the number of the copy, which says how rough that surface is, and
// how many places are asked. The last is as rough as can be, and that is also what a surface scatters.
kernel void studioGather(constant uint2& which [[buffer(17)]],texturecube<float> dome [[texture(0)]],texture2d_array<float,access::write> out [[texture(1)]],
 uint3 at [[thread_position_in_grid]]) {
 float number=which.x, rough=0.1f+number*(0.055f+0.025f*number), a2=rough*rough*rough*rough, many=which.y;
 float3 n=normalize(sideways(2*(float2(at.xy)+0.5f)/float(DOMED>>which.x)-1,at.z)), t=tangent(n), b=cross(n,t), sum=0;
 float all=0;
 for(uint i=0;i<which.y;i++) {
  float u=(i+0.5f)/many, square=(1-u)/(1+(a2-1)*u), nl=2*square-1, a=2.3999632f*i;
  if(nl<=0) continue;
  // Each place stands for as much of the sky as is as likely as it, and a texel of a smaller version of the cube is as large.
  float k=square*(a2-1)+1, wide=4*M_PI_F*k*k/(a2*many);
  float3 l=nl*n+2*sqrt(square*(1-square))*(cos(a)*t+sin(a)*b);
  sum+=nl*dome.sample(DOME,l,level(0.5f*log2(max(wide*float(6*DOMED*DOMED)/(4*M_PI_F),1.f))+0.5f)).rgb; all+=nl;
 }
 out.write(float4(sum/all,1),at.xy,at.z);
}

// MARK: Smoke that the air carries, in the viewport. Before a picture shows it, these work out how bright the light is in each part of it, on
// average from all sides: once for all pixels, and again only when the smoke, the lights or the things around it have changed.
//
// J = S + w (what J sends from elsewhere). S is the light that comes straight from the lamps, the sky and the things around, and w how much of it
// a grain throws on. Light comes from the eight corners of a cube, which also a flat side of the smoke gets right, in
// steps and texels that grow with the way as a cone does. The largest texels are solved first.
// Every smaller size takes what is further away from those, and what stays in its own texel is solved exactly, so that one pass is enough however
// dense the smoke is. In even light all of it is exact: white smoke does not show at all.

// How much light smoke takes away on a metre, on average over `cells.w` cells a side.
kernel void studioThin(device const Volume& air [[buffer(19)]],texture3d<float,access::write> out [[texture(0)]],uint3 g [[thread_position_in_grid]]) {
 int side=int(air.cells.w/2);
 float sum=0;
 // The middle of 8 cells is their average.
 for(int k=0;k<side;k++) for(int j=0;j<side;j++) for(int i=0;i<side;i++) sum+=dense(air,float3(g*air.cells.w)+2*float3(i,j,k)+1);
 out.write(float4(sum/float(side*side*side)*air.look.w),g);
}
// The next size of texels.
kernel void studioThinner(texture3d<float,access::read> from [[texture(0)]],texture3d<float,access::write> out [[texture(1)]],uint3 g [[thread_position_in_grid]]) {
 uint3 last=uint3(from.get_width(),from.get_height(),from.get_depth())-1;
 float4 sum=0;
 for(uint k=0;k<8;k++) sum+=from.read(min(2*g+uint3(k&1,(k>>1)&1,k>>2),last));
 out.write(sum/8,g);
}
constant uint CORNERS=8;
static float3 corner(uint i) { return (float3(i&1,(i>>1)&1,i>>2)*2-1)*0.57735027f; }
// The light of the sky from the eighth of all directions around each corner.
kernel void studioSides(constant Config& c [[buffer(9)]],device const Images& pixels [[buffer(11)]],uint i [[thread_position_in_grid]]) {
 float3 sum=0;
 for(uint k=0;k<256;k++) {
  // Even over a sphere, folded into the eighth.
  float z=(k+0.5f)/256, r=sqrt(1-z*z), a=2.3999632f*k;
  float3 d=abs(float3(r*cos(a),r*sin(a),z))*sign(corner(i));
  // Something small and bright in a picture may lie between two of them.
  sum+=SKYLIT ? softened(d,0.3f,c) : env(d,c,pixels);
 }
 c.sides[i]=float4(sum/256,1);
}
// Larger texels weigh the light by the smoke in it. This much more keeps it known where there is none.
constant float WISP=1e-4f;
// How far a cone goes in one step, and in which texels it does.
constant float WIDTH=0.35f, GROWS=1.6f;
struct Cone { float s,part,far; };
static bool widen(thread Cone& c,float texel,thread float& mid,thread float& part,thread float& size) {
 if(c.s>=c.far) return false;
 part=min(c.part,c.far-c.s); mid=c.s+0.5f*part;
 size=log2(max(WIDTH*mid/texel,1.f));
 c.s+=part; c.part*=GROWS;
 return true;
}
static float edge(device const Volume& air,float3 at,float3 d) {
 return max(length(max(float3(air.cells.xyz)/air.box.w-at,at)*abs(d)),1e-3f);
}
kernel void studioFirst(STUDIO_ARGS,device const Volume& air [[buffer(19)]],texture3d<float,access::write> out [[texture(0)]],uint3 g [[thread_position_in_grid]]) {
 float texel=float(air.cells.w)/air.box.w;
 float3 whole=1/(float3(air.cells.xyz)/air.box.w), at=(float3(g)+0.5f)*texel, p=air.box.xyz+at;
 // Also around the smoke, for what lies between two texels.
 if(air.thin.sample(AROUND,at*whole,level(1.5f)).x<=0) { out.write(float4(0),g); return; }
 float own=air.thin.read(g).x, gone=escapes(own*texel);
 float3 sum=0;
 float open=0;
 uint seed=1;
 for(uint i=0;i<CORNERS;i++) {
  float3 d=corner(i), light=c.sides[i].xyz;
  Cone cone={0.5f*texel,texel,edge(air,at,d)};
  Hit h;
  if(trace(scene,p,d,h,v,objects,indices,maps,pixels,parts,rests,copies)) {
   Mat m=material(objects[h.id],maps[h.id],h,texel,pixels);
   light=m.emission+direct(scene,f,h,m,-d,c,seed,true,false,true)+scattered(m,h.n,c,pixels);
   cone.far=min(cone.far,distance(p,h.p));
  }
  float depth=0,mid,part,size;
  while(widen(cone,texel,mid,part,size)) depth+=part*air.thin.sample(AROUND,(at+d*mid)*whole,level(size)).x;
  open+=exp(-depth)/CORNERS;
  sum+=light*exp(-depth)/CORNERS;
 }
 for(uint i=0;i<lamps(f,c);i++) {
  Light l=lamp(i,f,c);
  float3 wi=l.dir.xyz, power=linearRGB(l.power.xyz)*l.power.w;
  float dist=NOTHING;
  if(l.pk.w!=0) {
   float3 delta=l.pk.xyz-p;
   dist=max(length(delta),0.5f*texel); wi=delta/dist; power/=dist*dist;
   if(l.pk.w==2) power*=smoothstep(l.dir.w,l.params.y,dot(-wi,l.dir.xyz));
   if(l.pk.w==3) power*=saturate(dot(-wi,l.dir.xyz))/M_PI_F;
  }
  if(all(power<=0) || (f.counts.y && l.params.z>0 && shadowed(scene,p,wi,0,dist-0.0003f))) continue;
  sum+=power*(0.25f/M_PI_F)*veil(c.volumes,c.clouds.x,p+0.5f*texel*wi,wi,max(dist-0.5f*texel,0.f),0.5f);
 }
 if(BURNING) for(uint i=0;i<c.lit.x;i++) {
  Torch t=c.torches[i];
  float3 way=t.at.xyz-p;
  float square=max(dot(way,way),1e-6f), size=t.at.w*t.at.w, dist=sqrt(square);
  if(all(t.power.xyz<=0) || (dist>t.power.w && shadowed(scene,p,way/dist,0,dist-0.0003f-t.power.w))) continue;
  sum+=t.power.xyz/sqrt(square*square+size*size)*(0.25f/M_PI_F)*veil(c.volumes,c.clouds.x,p+0.5f*texel*way/dist,way/dist,max(dist-0.5f*texel,0.f),0.5f);
 }
 out.write(gone*float4(sum,open)*(own+WISP),g);
}
// J of one size of texels, from S of that size and J of the larger ones, or with `last` J itself, from all of them. What comes from the sky
// and the things around leaves the rest of a texel's surroundings to the smoke. Each size sees a different rest, larger ones too little of what
// is thin beside what is dense, so it is set right by the share that the smallest texels found: else light would be lost with each size.
kernel void studioAgain(device const Volume& air [[buffer(19)]],constant uint2& which [[buffer(17)]],texture3d<float> first [[texture(0)]],
 texture3d<float> larger [[texture(1)]],texture3d<float,access::write> out [[texture(2)]],uint3 g [[thread_position_in_grid]]) {
 uint size=which.x;
 bool last=which.y&1, alone=which.y&2;
 float texel=float(air.cells.w<<size)/air.box.w;
 float3 whole=1/(float3(air.cells.xyz)/air.box.w), at=(float3(g)+0.5f)*texel;
 float own=air.thin.read(g,size).x;
 if(last ? air.thin.sample(AROUND,at*whole,level(1.5f)).x<=0 : own<=0) { out.write(float4(0),g); return; }
 float gone=escapes(own*texel);
 float3 sum=0;
 float open=alone ? 1 : 0;
 if(!alone) for(uint i=0;i<CORNERS;i++) {
  float3 d=corner(i);
  Cone cone={0.5f*texel,texel,edge(air,at,d)};
  float left=1,mid,part,wide;
  while(left>0.001f && widen(cone,texel,mid,part,wide)) {
   float3 there=(at+d*mid)*whole;
   float on=exp(-part*air.thin.sample(AROUND,there,level(size+wide)).x);
   // `larger` begins at its first size, or at the next.
   if(!last) wide=max(wide-1,0.f);
   sum+=left*(1-on)*larger.sample(AROUND,there,level(wide)).xyz/(air.thin.sample(AROUND,there,level(size+wide+(last ? 0 : 1))).x+WISP);
   left*=on;
  }
  open+=left/CORNERS;
 }
 float4 straight=first.read(g,size)/(own+WISP);
 float3 w=air.look.xyz*(saturate(1-straight.w)/max(1-gone*open,1e-4f));
 float3 light=(straight.xyz+w*gone*sum/CORNERS)/max(1-w*(1-gone),1e-4f);
 out.write(float4(last ? light : light*(own+WISP),1),g);
}
// MARK: The light of flames. `Volume.h` says what `flares` holds.
kernel void studioFlares(device const Volume& air [[buffer(19)]],threadgroup float* parts [[threadgroup(0)]],uint3 g [[thread_position_in_grid]],
 uint i [[thread_index_in_threadgroup]]) {
 float3 sum=0;
 float side=8/air.box.w, smoky=air.look.w*swallows(air);
 // Flames and smoke have edges, so light finds its way past what fills only a part of a group: it goes through in 16 columns along each axis.
 float light[3][16], dark[3][16], thick[3][16];
 for(uint a=0;a<3;a++) for(uint k=0;k<16;k++) { light[a][k]=0; dark[a][k]=0; thick[a][k]=0; }
 // Somewhere in each cell, always the same place: what is hotter shines so much more that the average of their heat would be too dark.
 uint seed=((g.x*73856093)^(g.y*19349663)^(g.z*83492791))|1;
 float2 most=air.most.read(g).xy;
 if(any(most>0)) for(uint k=0;k<512;k++) {
  uint3 at=uint3(k&7,(k>>3)&7,k>>6), n2=at/2;
  float3 p=float3(8*g+at)+float3(random(seed),random(seed),random(seed));
  Flame f={float3(0),0};
  if(most.y>0) f=flame(air,p);
  float smoke=most.x>0 ? dense(air,p)*smoky : 0;
  sum+=f.light/512;
  uint3 column=n2.yxx+4*n2.zzy;
  for(uint a=0;a<3;a++) {
   uint n=column[a];
   light[a][n]+=f.light.x+f.light.y+f.light.z;
   dark[a][n]+=f.dark*side/32;
   thick[a][n]+=(f.dark+smoke)*side/32;
  }
 }
 Shares s=sharesOf(air,g);
 sum*=side*side*side;
 device float* mine=air.flares+2+65*s.many+OUT*(64*s.block+i);
 for(uint k=0;k<3;k++) mine[k]=sum[k];
 for(uint a=0;a<3;a++) {
  float clear=0, dim=0, all=0, out=0, less=0;
  for(uint k=0;k<16;k++) {
   clear+=exp(-dark[a][k])/16; dim+=exp(-thick[a][k])/16;
   all+=light[a][k]; out+=light[a][k]*escapes(dark[a][k]); less+=light[a][k]*escapes(thick[a][k]);
  }
  mine[4+a]=clear; mine[7+a]=dim; mine[10+a]=all>0 ? out/all : 0; mine[13+a]=all>0 ? less/all : 0;
 }
 parts[i]=(sum.x+sum.y+sum.z)/3;
 threadgroup_barrier(mem_flags::mem_threadgroup);
 if(i) return;
 float all=0;
 for(uint k=0;k<64;k++) { all+=parts[k]; air.flares[2+s.many+64*s.block+k]=all; }
 air.flares[2+s.block]=all;
}
// Only once every block has its own.
kernel void studioReckon(constant Config& c [[buffer(9)]],uint i [[thread_position_in_grid]]) {
 float whole=0;
 for(uint k=0;k<c.clouds.x;k++) {
  device const Volume& v=c.volumes[k];
  if(v.flame.w<=0) continue;
  uint many=sharesOf(v,uint3(0)).many;
  float sum=0;
  for(uint b=0;b<many;b++) { sum+=v.flares[2+b]; v.flares[2+b]=sum; }
  v.flares[0]=sum;
  whole+=sum;
 }
 for(uint k=0;k<c.clouds.x;k++) if(c.volumes[k].flame.w>0) c.volumes[k].flares[1]=whole;
}
// What gets out of the flames of each group, on average over six ways out, and how much of it goes each of these ways, without their smoke and with it.
kernel void studioEscapes(device const Volume& air [[buffer(19)]],uint3 g [[thread_position_in_grid]]) {
 Shares s=sharesOf(air,g);
 uint whole=2+65*s.many;
 device const float* mine=air.flares+whole+OUT*(64*s.block+s.group);
 device float* out=air.flares+whole+OUT*(64*s.many+64*s.block+s.group);
 for(uint k=0;k<OUT;k++) out[k]=0;
 if(air.flares[2+s.block]<=(s.block ? air.flares[1+s.block] : 0.f)) return;
 float sum=0, light=(mine[0]+mine[1]+mine[2])/3;
 int3 ends=int3(air.cells.xyz/8);
 for(uint k=0;k<6;k++) {
  uint a=k/2;
  int3 at=int3(g), way=0;
  way[a]=k&1 ? 1 : -1;
  float clear=mine[10+a], dim=mine[13+a];
  for(uint n=0;n<24 && clear>1e-6f;n++) {
   at+=way;
   if(any(at<0) || any(at>=ends)) break;
   Shares there=sharesOf(air,uint3(at));
   device const float* next=air.flares+whole+OUT*(64*there.block+there.group);
   clear*=next[4+a]; dim*=next[7+a];
  }
  sum+=clear/6;
  out[4+k]=light*clear;
  out[10+k]=light*dim;
 }
 for(uint k=0;k<3;k++) out[k]=mine[k]*sum;
}
// How much of a ball of flames among things that burn is open to all sides, as a part of its radius.
constant float AMONG=0.8f;
// A few balls that stand for the flames: a grid of nodes over where most of the light comes from. Each group gives to the nodes around it, by how near
// they are, so that the balls move and flicker without jumps. which: the ball for all of it, the first of the others, how many they are, and whether
// there is one more for the coals.
kernel void studioTorches(constant Config& c [[buffer(9)]],constant uint4& which [[buffer(17)]],device const Volume& air [[buffer(19)]],
 uint i [[thread_position_in_grid]]) {
 uint many=which.z;
 int3 n=many>=16 ? int3(2,4,2) : many>=8 ? int3(2) : many>=4 ? int3(1,4,1) : int3(1,2,1);
 Shares s=sharesOf(air,uint3(0));
 device const float* out=air.flares+2+(65+64*OUT)*s.many;
 float side=8/air.box.w, weight=0;
 float3 middle=0, wide=0, light=0, power[16], at[16];
 // The last is for all of it.
 float share[16], spread[16], clears[17][6], dims[17][6];
 for(uint k=0;k<16;k++) { power[k]=0; at[k]=0; share[k]=0; spread[k]=0; }
 for(uint k=0;k<17;k++) for(uint w=0;w<6;w++) { clears[k][w]=0; dims[k][w]=0; }
 for(uint pass=0;pass<2;pass++) {
  float before=0;
  for(uint b=0;b<s.many;b++) {
   float sum=air.flares[2+b];
   bool dark=sum<=before;
   before=sum;
   if(dark) continue;
   uint3 block=uint3(b%s.blocks.x,b/s.blocks.x%s.blocks.y,b/(s.blocks.x*s.blocks.y));
   for(uint k=0;k<64;k++) {
    device const float* gets=out+OUT*(64*b+k);
    float3 l=float3(gets[0],gets[1],gets[2]);
    float much=(l.x+l.y+l.z)/3;
    if(much<=0) continue;
    float3 p=(float3(4*block+uint3(k%4,k/4%4,k/16))+0.5f)*side;
    if(!pass) {
     weight+=much; middle+=much*p; wide+=much*p*p; light+=l;
     for(uint w=0;w<6;w++) { clears[16][w]+=gets[4+w]; dims[16][w]+=gets[10+w]; }
     continue;
    }
    float3 u=select(clamp((p-middle)/wide+0.5f*float3(n-1),float3(0),float3(n-1)),float3(0),n==1);
    int3 low=min(int3(u),n-1);
    for(uint e=0;e<8;e++) {
     int3 o=int3(e&1,(e>>1)&1,e>>2), node=low+o;
     float3 near=select(1-(u-float3(low)),u-float3(low),bool3(o));
     float part=near.x*near.y*near.z;
     if(part<=0 || any(node>=n)) continue;
     int j=node.x+n.x*(node.y+n.y*node.z);
     power[j]+=part*l; at[j]+=part*much*p; share[j]+=part*much; spread[j]+=part*much*dot(p,p);
     for(uint w=0;w<6;w++) { clears[j][w]+=part*gets[4+w]; dims[j][w]+=part*gets[10+w]; }
    }
   }
  }
  if(!pass) {
   if(weight<=0) break;
   middle/=weight;
   wide=sqrt(max(wide/weight-middle*middle,side*side/12));
  }
 }
 // The ways out go against x, along it, then y and z.
 float4 up[17], down[17];
 for(uint k=0;k<17;k++) {
  for(uint a=0;a<3;a++) { down[k][a]=dims[k][2*a]/max(clears[k][2*a],1e-20f); up[k][a]=dims[k][2*a+1]/max(clears[k][2*a+1],1e-20f); }
  up[k].w=float(&air-c.volumes); down[k].w=0;
 }
 // A ball that is as bright everywhere is 1.29 times as large as its light is far from its middle on average.
 float size=1.29f*length(wide), clear=0;
 if(which.w) {
  // A body that glows sends to each side what a fourth of its skin does. Coals stand in each other's light: no more comes out than through a ball around them.
  // They lie within what burns, which would keep their light in if a ray had to reach their middle.
  float3 shine=0, mid=0;
  float around=0;
  if(air.flame.z>0) {
   float4 sum=air.flying->shine;
   around=1.29f*air.flying->coal.w;
   // As if so many square metres glowed all alike.
   float even=(sum.x+sum.y+sum.z)*(sum.x+sum.y+sum.z)/(9*max(sum.w,1e-12f));
   shine=sum.xyz*(air.flame.x*COALS*0.25f*min(1.f,4*M_PI_F*around*around/max(even,1e-6f)));
   mid=air.flying->coal.xyz-air.box.xyz;
   clear=AMONG*size;
  }
  c.torches[which.y+many]={float4(air.box.xyz+mid,max(around,0.03f)),float4(shine,1.6f*around),float4(0,0,0,up[16].w),float4(0)};
  float mine=(shine.x+shine.y+shine.z)/3, all=mine+weight;
  if(mine>0) {
   float part=mine/all;
   clear=mix(AMONG*size,1.6f*around,part);
   middle=weight>0 ? mix(middle,mid,part) : mid;
   size=mix(size,max(around,0.03f),part);
   light+=shine;
   up[16].xyz*=1-part; down[16]*=1-part;
  }
 }
 c.torches[which.x]={float4(air.box.xyz+middle,size),float4(light,clear),up[16],down[16]};
 for(uint k=0;k<many;k++) {
  float3 p=at[k]/max(share[k],1e-20f);
  // Flames between logs come out around them, though their middle may be inside one.
  float ball=1.29f*sqrt(max(spread[k]/max(share[k],1e-20f)-dot(p,p),side*side/12));
  c.torches[which.y+k]={float4(air.box.xyz+p,ball),float4(power[k],which.w && air.flame.z>0 ? AMONG*ball : 0),up[k],down[k]};
 }
}
// How far hot air turns what is seen through it, for each 4 by 4 pixels, and how far away it is in w.
kernel void studioBends(constant Frame& f [[buffer(1)]],constant Config& c [[buffer(9)]],texture2d<float,access::write> out [[texture(2)]],uint2 at [[thread_position_in_grid]]) {
 float3 o,d;
 sightline((float2(4*at+c.fog.xy)+2)/c.screen.xy,f,c,o,d);
 float where;
 float3 turn=bends(c.volumes,c.clouds.x,o,d,NOTHING,where);
 out.write(float4(1000*turn,where),at);
}
// Smoke over a viewport that is drawn, in front of what the depth says. With c.fog.w's top bit, `copy` has what was drawn, for hot air to bend.
kernel void studioAir(constant Frame& f [[buffer(1)]],constant Config& c [[buffer(9)]],texture2d<float,access::read_write> shown [[texture(0)]],
 texture2d<float,access::read> depth [[texture(1)]],texture2d<float> turns [[texture(2)]],texture2d<float> copy [[texture(3)]],uint2 at [[thread_position_in_grid]]) {
 uint2 xy=at+c.fog.xy;
 float2 uv=(float2(xy)+0.5f)/c.screen.xy;
 float3 o,d;
 sightline(uv,f,c,o,d);
 float z=depth.read(xy).x, far=NOTHING;
 if(z<1) {
  float4 p=c.inverseVP*float4(2*uv.x-1,1-2*uv.y,z,1);
  far=dot(p.xyz/p.w-(o-f.camera.xyz),d);
 }
 float3 behindIt=0;
 bool bent=false;
 if(BURNING && c.lit.z) {
  constexpr sampler SOFTLY(filter::linear,address::clamp_to_edge);
  float4 turn=turns.sample(SOFTLY,float2(at)/(4*float2(turns.get_width(),turns.get_height()))+0.5f/(4*float2(turns.get_width(),turns.get_height())),level(0));
  float seen=min(far,1e4f);
  if(turn.w<seen && any(turn.xyz!=0)) {
   float4 q=f.vp*float4(o+d*seen+turn.xyz*(0.001f*(seen-turn.w)),1);
   float2 to=(q.xy/q.w*float2(0.5f,-0.5f)+0.5f)*c.screen.xy, by=to-(float2(xy)+0.5f);
   if(q.w>0 && dot(by,by)>0.0025f) {
    uint2 there=uint2(clamp(to,float2(0),c.screen.xy-1));
    float zed=depth.read(there).x, near=NOTHING;
    if(zed<1) { float4 p=c.inverseVP*float4(2*to.x/c.screen.x-1,1-2*to.y/c.screen.y,zed,1); near=dot(p.xyz/p.w-(o-f.camera.xyz),d); }
    // What stands before the heat is not bent, and does not show where it is not.
    if(near>turn.w) { behindIt=copy.sample(SOFTLY,to/c.screen.xy,level(0)).xyz; bent=true; }
   }
  }
 }
 Cloud a=crosses(c.volumes,c.clouds.x,o,d,far,c.look.z,c.look.y);
 if(bent) { shown.write(float4(behind(a,behindIt,c),1),xy); return; }
 if(a.left<0.9995f || (BURNING && any(a.light>0))) shown.write(float4(behind(a,shown.read(xy).xyz,c),1),xy);
}

// The key of a point as `glance` will ask for it. `blur` is 0, or from `blurred`.
static uint2 name(Hit h,float width,uint blur,uint2 salt,constant Config& c,device const Instance* objects,device const Maps* maps,device const Step* steps) {
 float3x3 turn=axes(h,objects[h.id],maps);
 float3 place=(h.p-home(h,objects[h.id]))*turn, side=h.n*turn;
 if(DEEP && maps[h.id].rest.x) { place=h.q; side=h.m; }
 return cell(TURNED ? h.which : h.id,place,side,width,c.memory.y+blur+(steps[maps[h.id].span.y].code.x>>1))^salt;
}
// A lamp or a stretched surface has a second entry beside the first.
static bool doubled(Hit h,device const Maps* maps,device const Step* steps) { return steps[maps[h.id].span.y].code.y&1; }
static bool patterned(Hit h,device const Maps* maps) { return maps[h.id].span.z>>16 || maps[h.id].span.w>>16; }
// The slots of a point that still has to be worked out, or 0. They are kept, as a point that is found once
// more differs by a hair, and with it perhaps the slot: the place asked for first in 23 bits, then for each
// of the two entries how far on it is, from 1.
static uint wanted(uint2 key,bool two,constant Config& c,device atomic_uint* memory) {
 uint first=key.x&c.memory.x, slots=0;
 int one=claim(memory,c.memory,key);
 if(one>=0) slots=(((uint(one)-first)&c.memory.x)+1)<<23;
 if(two) {
  int other=claim(memory,c.memory,key^MORE);
  if(other>=0) slots|=(((uint(other)-(key.x^MORE.x))&c.memory.x)+1)<<27;
 }
 return slots ? slots|first : 0;
}
// Works out a point for its slots.
static void learn(Hit h,float3 view,float width,uint blur,uint rays,uint slots,constant Config& c,device atomic_uint* memory,WORLD_PARAMS) {
 device const Instance& at=objects[h.id];
 Mat m=material(at,maps[h.id],h,width,pixels);
 uint seed=1, first=slots&0x7fffff, one=(slots>>23)&15, two=(slots>>27)&15;
 dress(m,h,view,blur ? FINEST*exp2(float(blur)) : width,rays,true,seed,WORLD);
 if(one) remember(memory,(first+one-1)&c.memory.x,pack(m,h,axes(h,at,maps)));
 if(two) {
  float power=max3(m.emission.x,m.emission.y,m.emission.z);
  remember(memory,((first^MORE.x)+two-1)&c.memory.x,
   uint3(pack_float_to_unorm4x8(float4(m.emission/max(power,1e-6f),SOFT ? m.fuzz : 0)),as_type<uint>(power),
    pack_float_to_unorm4x8(float4((m.ior-1)*0.5f,m.aniso,SOFT ? m.fuzzRough : 0,SOFT ? m.sub : 0))));
 }
}
// What a pixel of the viewport sees.
static bool sight(uint2 xy,thread float3& d,thread Hit& h,thread Landing& at,constant Frame& f,constant Config& c,WORLD_PARAMS) {
 float3 o;
 sightline((float2(xy)+0.5f)/c.screen.xy,f,c,o,d);
 return trace(scene,o,d,h,at,v,objects,indices,maps,pixels,parts,rests,copies);
}
// A frame first finds the points it will show that are not known. Where they are many, the threads that
// found them work them out at once. Where they are few and scattered, each would keep a whole group
// waiting, so they go on a list and are worked out after it.
// `count` and `rest` are the arguments of the second dispatch.
constant uint MANY=12;
struct News { atomic_uint count; uint rest[5], turn, none; };
struct New { uint slots,id,triangle,way; float2 bc; float width,away; uint which,none; };
static void note(uint slots,Hit h,Landing at,float3 d,float width,uint blur,bool mirrored,constant Config& c,device atomic_uint* memory,
 device News& news,device New* list,WORLD_PARAMS) {
 uint before=simd_prefix_exclusive_sum(uint(slots!=0)), all=simd_sum(uint(slots!=0)), from=0;
 if(all==0) return;
 if(all>=MANY) {
  if(slots) learn(h,-d,width,blur,mirrored ? 4 : 12,slots,c,memory,WORLD);
  return;
 }
 if(simd_is_first()) from=atomic_fetch_add_explicit(&news.count,all,memory_order_relaxed);
 from=simd_broadcast_first(from);
 if(slots) list[from+before]={slots,at.id|blur<<24|uint(mirrored)<<31,at.triangle,packNormal(d),at.bc,width,at.away,at.which,0};
}
kernel void studioLearn(STUDIO_ARGS,device atomic_uint* memory [[buffer(12)]],device const New* list [[buffer(18)]],uint i [[thread_position_in_grid]]) {
 New n=list[i];
 Landing at={n.id&0xffffff,n.triangle,n.bc,n.away,n.which};
 float3 d=unpackNormal(n.way);
 Hit h;
 meet(h,at,d,0.001f*n.away,v,objects,indices,maps,pixels,rests,copies);
 uint j=maps[at.id].span.x+3*at.triangle;
 float3 a=v[indices[j]].p.xyz;
 a+=at.bc.x*(v[indices[j+1]].p.xyz-a)+at.bc.y*(v[indices[j+2]].p.xyz-a);
 h.p=TURNED && at.which&TURN ? h.home+(objects[at.id].model*float4(spun(h,a),0)).xyz : (objects[at.id].model*float4(a,1)).xyz;
 learn(h,-d,n.width,(n.id>>24)&0x7f,n.id>>31 ? 4 : 12,n.slots,c,memory,WORLD);
}
kernel void studioRemember(STUDIO_ARGS,device atomic_uint* memory [[buffer(12)]],device News& news [[buffer(17)]],device New* list [[buffer(18)]],uint2 xy [[thread_position_in_grid]]) {
 float3 d;
 Hit h;
 Landing at;
 uint slots=0;
 float width=0;
 if(sight(xy,d,h,at,f,c,WORLD) && patterned(h,maps)) {
  width=c.look.y*distance(f.camera.xyz,h.p)+c.look.z;
  slots=wanted(name(h,width,0,0,c,objects,maps,steps),doubled(h,maps,steps),c,memory);
 }
 note(slots,h,at,d,width,0,false,c,memory,news,list,WORLD);
}
// Then the points that those mirror or let through. They are kept in cells of two pixels by two, so
// one pixel of four asks, each frame another one.
kernel void studioMirror(STUDIO_ARGS,device atomic_uint* memory [[buffer(12)]],device News& news [[buffer(17)]],device New* list [[buffer(18)]],uint2 xy [[thread_position_in_grid]]) {
 float3 d;
 Hit h,b;
 Landing at;
 uint turn=c.memory.w-1+news.turn;
 bool any=sight(2*xy+uint2(turn&1,(turn>>1)&1),d,h,at,f,c,WORLD);
 float width=0;
 Mat m;
 if(any) {
  width=c.look.y*distance(f.camera.xyz,h.p)+c.look.z;
  m=material(objects[h.id],maps[h.id],h,width,pixels);
  if(cover(m,h,maps,steps)) {
   uint3 e;
   if(!patterned(h,maps)) lay(m,h,objects[h.id],maps,steps+maps[h.id].span.y,axes(h,objects[h.id],maps));
   else if(recall(memory,c.memory,name(h,width,0,0,c,objects,maps,steps),e)) unpack(m,h,axes(h,objects[h.id],maps),e);
  }
 }
 uint slots=0, blur=0;
 float wide=0;
 float3 r=d;
 if(any && c.sky.z>0 && mirrors(m,h.n,-d)) {
  r=reflect(d,m.coat<=0 ? m.n : h.n);
  if(trace(scene,DEEP ? h.p+h.up+h.n*h.lift : h.p+h.n*0.0002f,r,b,at,v,objects,indices,maps,pixels,parts,rests,copies,DEEP ? h.lift*0.75f : 0.00015f) && patterned(b,maps)) {
   float away=distance(h.p,b.p);
   wide=2*(width+c.look.y*away);
   blur=blurred(m,wide,away);
   slots=wanted(name(b,wide,blur,MIRRORED,c,objects,maps,steps),doubled(b,maps,steps),c,memory);
  }
 }
 note(slots,b,at,r,wide,blur,true,c,memory,news,list,WORLD);
 slots=0;
 if(GLASSY && any && m.trans>0.01f) {
  // By the way that `light` takes through it. What frost blurs is wanted as wide as that.
  float away=0, past=0, blur=0;
  Refracted r;
  r.d=d;
  pass(r,h,m.ior);
  for(uint side=0;side<GLASS_SIDES && next(r,false,b,at,WORLD);side++) {
   away+=distance(r.o,b.p);
   if(!same(b,h) && objects[b.id].params.z<=0.01f) {
    wide=2*(width+c.look.y*away+blur*(away-past));
    if(patterned(b,maps)) slots=wanted(name(b,wide,0,MIRRORED,c,objects,maps,steps),doubled(b,maps,steps),c,memory);
    break;
   }
   pass(r,b,same(b,h) ? m.ior : objects[b.id].params.w);
   if(blur<=0 && r.edge.place==LEAVING) { past=away; blur=spread(m.frost); }
  }
  d=r.d;
 }
 note(slots,b,at,d,wide,0,true,c,memory,news,list,WORLD);
}

// Light that went under the surface of `h` and comes out of the same part elsewhere, where `h` is then.
// It wanders from one tiny grain to the next, so that each colour gets as far as `reach` before it is lost.
static bool wander(thread Hit& h,Mat m,thread float3& weight,thread uint& seed,WORLD_PARAMS) {
 float3 on=kept(m.albedo), dense=1/(max(m.reach,1e-6f)*sqrt(3*(1-on)));
 float gap=max(0.00001f,0.000002f*max3(abs(h.p.x),abs(h.p.y),abs(h.p.z)));
 float u=random(seed);
 float3 o=h.p-h.n*gap, d=sampleDir(-h.n,sqrt(u),2*M_PI_F*random(seed)), w=1;
 uint id=TURNED ? h.which : h.id;
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle);
 for(uint i=0;i<128;i++) {
  // Each colour would go another way; one of them leads and all are weighed by how likely it was.
  float3 pick=w/(w.x+w.y+w.z);
  float r=random(seed), lead=r<pick.x ? dense.x : r<pick.x+pick.y ? dense.y : dense.z;
  float far=-log(max(1-random(seed),1e-7f))/lead;
  auto b=q.intersect(ray(o,d,0,far),scene,SOLID);
  if(b.type!=intersection_type::none) {
   if(parts[b.user_instance_id+b.geometry_id]!=id) return false;
   float3 left=exp(-dense*b.distance);
   weight*=w*left/dot(pick,left);
   // Seen from outside, as any other hit is.
   return trace(scene,o+d*(b.distance+2*gap),-d,h,v,objects,indices,maps,pixels,parts,rests,copies,0) && (TURNED ? h.which : h.id)==id && h.front;
  }
  float3 left=dense*exp(-dense*far);
  w*=on*left/dot(pick,left);
  o+=d*far;
  float z=2*random(seed)-1, phi=2*M_PI_F*random(seed), s=sqrt(saturate(1-z*z));
  d=float3(s*cos(phi),s*sin(phi),z);
  if(i>7) {
   float p=min(1.f,max3(w.x,w.y,w.z));
   if(random(seed)>p) return false;
   w/=p;
  }
 }
 return false;
}

// How many sides of glass light goes through, or comes back from, in a still. Little of it is in there for longer, in the walls of a tumbler; that goes straight on
// from there, through whatever glass is left, and none is lost.
constant uint GLASS_BOUNCES=16;
kernel void studioPath(STUDIO_ARGS,device float4* mean [[buffer(12)]],constant uint2& from [[buffer(17)]],texture2d<float,access::write> output [[texture(0)]],uint2 at [[thread_position_in_grid]]) {
 uint2 xy=from+at, sz=uint2(output.get_width(),output.get_height());
 uint idx=xy.y*sz.x+xy.x;
 uint sample=c.sampleInfo.x;
 uint seed=(idx*2654435761u)^(sample*2246822519u)^c.sampleInfo.z;
 float2 uv=(float2(xy)+float2(random(seed),random(seed)))/float2(sz);
 float3 o,d;
 sightline(uv,f,c,o,d);
 if(c.optical.y>0 && c.sampleInfo.w==0) {
   float3 x=normalize(c.inverseVP[0].xyz),y=normalize(c.inverseVP[1].xyz);
   float ang=2*M_PI_F*random(seed), radius=c.optical.y*sqrt(random(seed));
   float3 focus=f.camera.xyz+d*c.optical.z/max(0.001f,abs(dot(d,cross(x,y))));
   o=f.camera.xyz+radius*(cos(ang)*x+sin(ang)*y); d=normalize(focus-o);
 }
 float3 sum=0, weight=1; float previousPDF=-1;
 float width=c.look.z, spread=c.look.y, least=0.00015f;
 uint tufts=0, clouds=0, panes=0;
 Edge side={0,0,0,ELSEWHERE};
 const bool sunny=SKYLIT && c.aim && c.aim->to.w>0, panels=GLASSY && sunny && c.optical.w>0, tiny=sunny && c.aim->most[RINGS-1]>often(c);
 // How rough the way was so far, 0 while it only met what mirrors or lets through as glass does, and whether it left something smoother than that last.
 float blur=0;
 bool glint=false;
 Pass pass={0,-1,0,true};
 // A falling drop is met as often as it is there while the shutter is open.
 if(GLASSY && c.traces.z) {
  Hit first, h;
  float near=0.0002f, far=trace(scene,o,d,first,v,objects,indices,maps,pixels,parts,rests,copies) ? distance(o,first.p) : NOTHING;
  while(droplet(scene,o,d,far,near,h,v,objects,indices,maps,pixels,parts,rests,copies)) {
   if(random(seed)>=h.uv.x) continue;
   Mat m=material(objects[h.id],maps[h.id],h,width,pixels);
   d=random(seed)<fresnel(F0(m),-dot(d,h.n)).x ? reflect(d,h.n) : bent(d,h.n,m.ior);
   o=h.p; panes=1;
   break;
  }
 }
 for(uint bounce=0;bounce<c.sampleInfo.y;bounce++) {
   Hit h;
   Strand s;
   Landing at;
   bool tuft=false;
   bool touching=GLASSY && side.place>WITHIN && touches(scene,side,side.place==UNDER,false,d,h,at,v,objects,indices,maps,pixels,parts,rests,copies);
   float near=GLASSY && side.place==WITHIN ? 0 : DEEP || HAIRY ? least : 0.00015f;
   bool found=touching || (HAIRY ? traceHair(scene,o,d,h,s,tuft,v,objects,indices,maps,pixels,parts,rests,copies,c.hair,near)
                                 : trace(scene,o,d,h,v,objects,indices,maps,pixels,parts,rests,copies,near));
   if(GLASSY && found && !tuft) {
     inside(scene,side,d,h,at,v,objects,indices,maps,pixels,parts,rests,copies);
     // Either it started in there, or it comes from something in there to the side that it leaves by.
     if(side.place==WITHIN || !h.front) weight*=absorbed(objects[side.place!=WITHIN ? h.id : TURNED ? owner(side.own,copies) : side.own],distance(o,h.p));
   }
   // What the light meets here lies on the glass that it has left, or is that glass again.
   Place before=touching ? side.place : ELSEWHERE;
   side.place=ELSEWHERE;
   if(c.sampleInfo.w && bounce+panes==0 && found && !tuft) pinpoint(h,d,scene);
   if(BURNING && bounce+tufts+clouds+panes==0) {
     // Hot air bends what is seen through it. The rays are as good as straight, so one turn stands for all.
     float where;
     float3 turn=bends(c.volumes,c.clouds.x,o,d,found ? distance(o,h.p) : NOTHING,where);
     if(any(turn!=0)) {
       float3 on=normalize(d+turn);
       o+=where*(d-on); d=on;
       found=HAIRY ? traceHair(scene,o,d,h,s,tuft,v,objects,indices,maps,pixels,parts,rests,copies,c.hair,least)
                   : trace(scene,o,d,h,v,objects,indices,maps,pixels,parts,rests,copies,DEEP ? least : 0.00015f);
       if(c.sampleInfo.w && found && !tuft) pinpoint(h,d,scene);
     }
   }
   // Where a grain of smoke stops the light before it gets there.
   float stop=NOTHING;
   int cloud=AIRY ? meets(c.volumes,c.clouds.x,o,d,found ? distance(o,h.p) : NOTHING,seed,stop) : -1;
   if(BURNING) {
     float left;
     sum+=weight*flames(c.volumes,c.clouds.x,o,d,min(stop,found ? distance(o,h.p) : NOTHING),bounce+tufts+clouds+panes>0 ? 2 : 1,previousPDF<0 || (previousPDF>2 && !glint) ? c.look.y : 0,previousPDF,glint ? often(c) : 1e20f,seed,left);
     weight*=left;
   }
   if(HAIRY || AIRY ? bounce+tufts+clouds+panes>0 : bounce+panes>0) sum+=weight*intersectLights(f,o,d,found ? length(h.p-o) : INFINITY,previousPDF,glint ? often(c) : 1e20f,cloud<0 ? 2*NOTHING : stop);
   if(AIRY && cloud>=0) {
     // Light is thrown about many times in white smoke, so these are not counted with the other bounces either.
     clouds++;
     o+=d*stop;
     weight*=c.volumes[cloud].look.xyz;
     bool enough=clouds>=CLOUD_BOUNCES;
     sum+=weight*directCloud(scene,f,o,c,seed,enough);
     if(sunny && !enough) sum+=weight*bySun(o,c,seed,WORLD);
     float turn=1-2*random(seed);
     d=sampleDir(d,turn,2*M_PI_F*random(seed));
     if(enough) { sum+=weight*(sunny ? allround(d,c,pixels,seed) : env(d,c,pixels)); break; }
     previousPDF=0.25f/M_PI_F;
     blur=c.optical.w; glint=false;
     least=0;
     if(LAYERED || PICTURED) { width+=c.look.y*stop; spread=max(spread,0.4f); }
     if(clouds>4) {
       float p=min(max3(weight.x,weight.y,weight.z),1.f);
       if(random(seed)>=p) break;
       weight/=p;
     }
     bounce--;
     continue;
   }
   if(!found) {
     sum+=weight*(!sunny ? env(d,c,pixels) : panels && previousPDF<0 && pass.chance>=0 ? behind(d,pass,glint && tiny,c,pixels) : beyond(d,previousPDF,glint && tiny,c,pixels));
     break;
   }
   if(HAIRY && tuft) {
     // Light goes through many hairs before it is lost, so they are not counted with the other bounces.
     tufts++;
     fibre::Fibre b=fibreOf(c.hair,s);
     float3 wo=inward(s,-d);
     fibre::Way w=fibre::enter(b,wo);
     sum+=weight*directHair(scene,f,s,b,w,wo,c,seed,tufts==HAIR_BOUNCES);
     if(tufts>=HAIR_BOUNCES) break;
     if(sunny) sum+=weight*bySun(s,b,w,wo,c,seed,WORLD);
     float pick=random(seed), u=random(seed);
     float3 wi=fibre::scatter(b,w,wo,pick,float2(u,random(seed)));
     float pdf;
     float3 flow=fibre::evaluate(b,w,wo,wi,pdf);
     if(!(pdf>1e-9f)) break;
     weight*=flow/pdf;
     previousPDF=pdf;
     blur=c.optical.w; glint=false;
     d=outward(s,wi);
     o=leaving(s,d);
     least=0;
     if(LAYERED || PICTURED) { width+=c.look.y*distance(o,h.p); spread=max(spread,0.4f); }
     if(tufts>6) {
       float p=min(max3(weight.x,weight.y,weight.z),1.f);
       if(random(seed)>=p) break;
       weight/=p;
     }
     bounce--;
     continue;
   }
   if(LAYERED || PICTURED || BURNING || any(c.traces.xy!=0)) width+=spread*distance(o,h.p);
   Mat m=material(objects[h.id],maps[h.id],h,width,pixels);
   float3 n=h.n, view=-d;
   bool dived=false, glass=false, through=false;
   if(LAYERED) {
     dress(m,h,view,width,bounce ? 1 : 3,false,seed,v,objects,scene,indices,maps,pixels,steps,parts,rests,copies);
     // Later bounces take skin and wax for a plain colour, and so does the inside of an open mesh.
     if(SOFT && (bounce>2 || !h.front)) m.sub=0;
   }
   stain(m,h.p,max(width,0.012f),width,objects[h.id],c);
   if(c.traces.y) { rained(m,h,d,width,objects[h.id].state.w,c); n=h.n; }
   // Something that touches the glass above it starts below that.
   Edge under=side;
   if(before==LEAVING) under.place=UNDER;
   const bool polished=m.trans<1 && finer(m,blur);
   Mat lit=m;
   float3 shines=m.emission;
   for(uint take=polished ? WIDE : ALL;;take=SMALL) {
     shines+=direct(scene,f,h,lit,view,c,seed,false,bounce+1==c.sampleInfo.y,false,0,{},take);
     if(take!=WIDE) break;
     dull(lit,blur);
   }
   sum+=weight*shines;
   if(sunny && bounce+1<c.sampleInfo.y) {
     if(!tiny) lit=m;
     sum+=weight*bySun(h,lit,view,polished && tiny,under,c,seed,WORLD);
   }
   if(LAYERED) {
     float a=m.rough*m.rough;
     if(random(seed)<m.trans && GLASSY) {
       if(panels && previousPDF>=0) pass={d,previousPDF,tiny ? 2*blur : 0,false};
       previousPDF=-1;
       float eta=h.front ? 1/m.ior : m.ior, frost=m.frost*m.frost;
       glass=true;
       if(panes>=GLASS_BOUNCES) { through=true; eta=1; }
       else if(frost>0.0005f) {
         through=frosted(d,m.n,m,frost,eta,seed);
         // What leaves the side of a bump may still go into the surface.
         if((dot(d,n)>0)==through) d=reflect(d,n);
         spread=max(spread,frost*0.5f); blur=blurred(blur,frost*0.25f,c);
       } else {
         float3 r=refract(d,n,eta);
         through=length_squared(r)>=0.001f && random(seed)>=fresnel(F0(m),dot(n,view)).x;
         d=through ? r : reflect(d,n);
       }
       if(!through || cloudy(m.frost,h.id,maps)) pass.bent=true;
       if(through) weight*=m.albedo*eta*eta;
     } else {
       if(SOFT && m.sub>0) {
         float dive=0.6f*m.sub*(1-m.metal);
         if(random(seed)<dive) {
           float nv=max(dot(n,view),0.f), above=m.fuzz>0 ? m.fuzz*max3(m.dye.x,m.dye.y,m.dye.z)*min(1.f,fibres(nv,max(m.fuzzRough,0.1f))) : 0;
           weight*=(1-fresnel(F0(m),nv))*((1-m.coat*fresnel(float3(0.04f),nv).x)*(1-above)*m.sub*(1-m.metal)/dive);
           if(!wander(h,m,weight,seed,WORLD)) break;
           n=h.n; m.n=n; m.sub=-1; m.trans=0; m.emission=0;
           sum+=weight*direct(scene,f,h,m,n,c,seed,false,bounce+1==c.sampleInfo.y);
           if(sunny && bounce+1<c.sampleInfo.y) sum+=weight*bySun(h,m,n,false,{0,0,0,ELSEWHERE},c,seed,WORLD);
           float u=random(seed);
           d=sampleDir(n,sqrt(u),2*M_PI_F*random(seed));
           previousPDF=max(dot(n,d),1e-5f)/M_PI_F;
           spread=max(spread,0.4f); blur=c.optical.w; glint=false;
           dived=true;
         } else weight/=1-dive;
       }
       if(!dived) {
       float u=random(seed), phi=2*M_PI_F*random(seed);
       if(random(seed)<coatChance(m,n,view)) {
         float k=m.coatRough*m.coatRough;
         d=reflect(-view,sampleDir(n,sqrt((1-u)/(1+(k*k-1)*u)),phi));
         spread=max(spread,k*0.5f); blur=blurred(blur,k,c);
       } else if(SOFT && m.fuzz>0 && random(seed)<0.5f*m.fuzz) {
         d=sampleDir(m.n,u,phi); spread=max(spread,0.4f); blur=c.optical.w;
       } else if(random(seed)<0.5f+0.5f*m.metal) {
         float2 s=stretch(m)*sqrt(u/max(1e-7f,1-u));
         d=reflect(-view,normalize(m.n+s.x*cos(phi)*m.t+s.y*sin(phi)*cross(m.n,m.t)));
         spread=max(spread,a*0.5f); blur=blurred(blur,a,c);
       } else { d=sampleDir(m.n,sqrt(u),phi); spread=max(spread,0.4f); blur=c.optical.w; }
       if(dot(n,d)<=0) break;
       float pdf;
       float3 flow=layered(m,n,view,d,true,pdf);
       if(pdf<=1e-10f) break;
       previousPDF=pdf*(1-m.trans);
       weight*=flow/pdf;
       glint=polished;
       }
     }
   } else if(random(seed)<m.trans && GLASSY) {
     if(panels && previousPDF>=0) pass={d,previousPDF,tiny ? 2*blur : 0,false};
     previousPDF=-1;
     float eta=h.front && panes<GLASS_BOUNCES ? 1/m.ior : panes<GLASS_BOUNCES ? m.ior : 1;
     float3 r=refract(d,n,eta);
     glass=true;
     through=panes>=GLASS_BOUNCES || (length_squared(r)>=0.001f && random(seed)>=fresnel(F0(m),dot(n,view)).x);
     if(through) { d=r; weight*=m.albedo*eta*eta; } else { d=reflect(d,n); pass.bent=true; }
   } else {
     float u=random(seed),phi=2*M_PI_F*random(seed);
     if(random(seed)<0.5f+0.5f*m.metal) {
       float a=m.rough*m.rough;
       float3 hdir=sampleDir(n,sqrt((1-u)/(1+(a*a-1)*u)),phi);
       if(dot(hdir,view)<=0) break;
       d=reflect(-view,hdir);
       blur=blurred(blur,a,c);
     } else { d=sampleDir(n,sqrt(u),phi); blur=c.optical.w; }
     if(dot(n,d)<=0) break;
     float pdf;
     float3 brdf=bsdf(m,n,view,d,pdf);
     previousPDF=pdf*(1-m.trans);
     weight*=brdf*dot(n,d)/max(pdf,1e-10f);
     glint=polished;
   }
   if(DEEP) {
     least=h.lift*0.75f;
     o=dot(n,d)>0 ? h.p+h.up+n*h.lift : h.p-n*h.lift;
   } else {
     o=h.p+n*(dot(n,d)>0 ? 0.0002f : -0.0002f);
     if(HAIRY || AIRY) least=0.00015f;
   }
   // On its way back from there it meets that glass again.
   if(GLASSY && before==LEAVING && !dived && dot(n,d)>0) side=edge(h,d,side.own,UNDER);
   if(glass) {
     // Light goes to and fro in glass many times before it is out, so its sides are not counted with the other bounces either.
     panes++;
     // In the glass light is squeezed together, and weighs less by as much.
     float dense=h.front==through && panes<=GLASS_BOUNCES ? m.ior*m.ior : 1;
     if(panes==GLASS_BOUNCES) { weight*=dense; dense=1; }
     if(panes>=2*GLASS_BOUNCES) break;
     // Only what goes in or stays in has a side of its own ahead. What goes out may touch something else, and so does what comes from there and is sent back.
     if(h.front==through) side=edge(h,d,number(h),WITHIN);
     else if(through || before==UNDER) side=edge(h,d,number(h),LEAVING);
     if(panes>6) {
       float p=min(max3(weight.x,weight.y,weight.z)*dense,1.f);
       if(random(seed)>=p) break;
       weight/=p;
     }
     bounce--;
     continue;
   }
   if(bounce>=3) {
     float p=clamp(max3(weight.x,weight.y,weight.z),0.05f,0.95f);
     if(random(seed)>p) break;
     weight/=p;
   }
 }
 float3 result=sample ? mean[idx].xyz+(sum-mean[idx].xyz)/float(sample+1) : sum;
 mean[idx]=float4(result,1);
 output.write(float4(display(result,c.optical.x,c.look.x),1),xy);
}

// Guide buffers for the denoiser. They are averaged over the same places within a pixel as the
// picture, so an edge is as soft in one as in the other: guides from pixel centres left it jagged.
// Behind clear glass they show what is seen through it.
kernel void studioGuides(STUDIO_ARGS, device const float4* mean [[buffer(12)]],
 texture2d<float,access::write> radiance [[texture(1)]], texture2d<float,access::read_write> depth [[texture(2)]],
 texture2d<float,access::write> motion [[texture(3)]], texture2d<float,access::read_write> diffuse [[texture(4)]],
 texture2d<float,access::read_write> specular [[texture(5)]], texture2d<float,access::read_write> normal [[texture(6)]],
 texture2d<float,access::read_write> roughness [[texture(7)]], uint2 xy [[thread_position_in_grid]]) {
 uint2 size=uint2(radiance.get_width(),radiance.get_height());
 uint idx=xy.y*size.x+xy.x;
 uint seed=(idx*2654435761u)^(c.sampleInfo.x*2246822519u)^c.sampleInfo.z;
 float2 uv=(float2(xy)+float2(random(seed),random(seed)))/float2(size);
 float3 o,d;
 sightline(uv,f,c,o,d);
 float3 albedo=0, gloss=0, n=-d, tint=1, hot=0;
 float z=1,rough=1,width=c.look.z,dim=1;
 for(uint through=0;through<6;through++) {
   Hit hit;
   Strand s;
   bool tuft=false;
   bool found=HAIRY ? traceHair(scene,o,d,hit,s,tuft,v,objects,indices,maps,pixels,parts,rests,copies,c.hair,0.00015f)
                    : trace(scene,o,d,hit,v,objects,indices,maps,pixels,parts,rests,copies);
   if(BURNING && !through) {
     float where;
     float3 turn=bends(c.volumes,c.clouds.x,o,d,found ? distance(o,hit.p) : NOTHING,where);
     if(any(turn!=0)) {
       float3 on=normalize(d+turn);
       o+=where*(d-on); d=on;
       found=HAIRY ? traceHair(scene,o,d,hit,s,tuft,v,objects,indices,maps,pixels,parts,rests,copies,c.hair,0.00015f)
                    : trace(scene,o,d,hit,v,objects,indices,maps,pixels,parts,rests,copies);
     }
     hot=flames(c.volumes,c.clouds.x,o,d,found ? distance(o,hit.p) : NOTHING,2,c.look.y,-1,0,seed,dim);
   }
   if(AIRY) {
     float stop;
     int cloud=meets(c.volumes,c.clouds.x,o,d,found ? distance(o,hit.p) : NOTHING,seed,stop);
     if(cloud>=0) {
       if(!through) { float4 p=f.vp*float4(o+d*stop,1); z=saturate(p.z/p.w); }
       n=-d; albedo=tint*c.volumes[cloud].look.xyz; gloss=0; rough=1;
       break;
     }
   }
   if(!found) { albedo=tint*env(d,c,pixels); break; }
   if(HAIRY && tuft) {
     if(!through) { float4 p=f.vp*float4(hit.p,1); z=saturate(p.z/p.w); }
     n=s.side; albedo=tint*exp(-2.5f*sqrt(absorbs(c.hair[s.set],s.hair))); gloss=tint*0.05f; rough=0.45f;
     break;
   }
   if(LAYERED || PICTURED || BURNING || any(c.traces.xy!=0)) width+=c.look.y*distance(o,hit.p);
   Mat m=material(objects[hit.id],maps[hit.id],hit,width,pixels);
   if(LAYERED) {
     dress(m,hit,-d,width,2,false,seed,v,objects,scene,indices,maps,pixels,steps,parts,rests,copies);
   }
   stain(m,hit.p,max(width,0.012f),width,objects[hit.id],c);
   if(c.traces.y) rained(m,hit,d,width,objects[hit.id].state.w,c);
   if(!through) { float4 p=f.vp*float4(hit.p,1); z=saturate(p.z/p.w); }
   n=LAYERED ? m.n : hit.n; albedo=tint*m.albedo*(1-m.metal); gloss=tint*F0(m); rough=m.rough;
   if(SOFT && m.fuzz>0) {
     float glow=m.fuzz*min(1.f,fibres(dot(n,-d),max(m.fuzzRough,0.1f)));
     albedo=albedo*(1-glow*max3(m.dye.x,m.dye.y,m.dye.z))+tint*m.dye*glow;
   }
   if(m.trans<0.5f || (LAYERED && m.frost>0.15f)) break;
   float3 r=refract(d,hit.n,hit.front ? 1/m.ior : m.ior);
   if(length_squared(r)<0.001f) break;
   d=r; tint*=m.albedo; o=hit.p-hit.n*0.0002f;
 }
 // A flame has no surface. What it looks like stands for its colour, so that it stays as sharp as it is.
 if(BURNING) { albedo=albedo*dim+hot/(1+hot); gloss*=dim; }
 float share=1/(c.look.w+1);
 bool more=c.look.w>0;
 radiance.write(mean[idx],xy); motion.write(float4(0),xy);
 depth.write(float4(more ? mix(depth.read(xy).x,z,share) : z),xy);
 diffuse.write(float4(more ? mix(diffuse.read(xy).xyz,albedo,share) : albedo,1),xy);
 specular.write(float4(more ? mix(specular.read(xy).xyz,gloss,share) : gloss,1),xy);
 normal.write(float4(more ? mix(normal.read(xy).xyz,n,share) : n,1),xy);
 roughness.write(float4(more ? mix(roughness.read(xy).x,rough,share) : rough),xy);
}
kernel void studioResolve(constant Config& c [[buffer(9)]], texture2d<float,access::read> clean [[texture(8)]],
 texture2d<float,access::write> output [[texture(0)]],uint2 xy [[thread_position_in_grid]]) {
 output.write(float4(display(clean.read(xy).rgb,c.optical.x,c.look.x),1),xy);
}
}

namespace studio {
// Inspection passes consume geometry only. Use a camera-relative basis so lighting
// stays fixed on the screen while the artist orbits, including at the poles.
static float3 inspectionNormal(Surface s, constant Frame &f, constant Config &c, thread float &depth) {
  float4x4 rows = transpose(f.vp);
  float3 x = normalize(rows[0].xyz), y = normalize(rows[1].xyz), z = cross(x,y);
  float3 eye = f.camera.xyz - s.p;
  depth = dot(z,eye) / c.optical.z;
  float3 v = c.sampleInfo.w ? z : normalize(eye);
  x = normalize(cross(y,v));
  float3 n = normalize(s.n);
  n = dot(n,v)<0 ? -n : n;
  return float3(dot(n,x),dot(n,cross(v,x)),saturate(dot(n,v)));
}

static float inspectionGrid(float2 p) {
  float2 width = max(fwidth(p), 1e-5f);
  float2 dist = abs(fract(p + 0.5f)-0.5f) / width;
  float2 line = (1-smoothstep(0.15f,1.05f,dist)) * (1-smoothstep(0.15f,0.5f,width));
  return max(line.x,line.y);
}

// Barycentric gradients give distance to each side of the face in pixels, leaving out the inner
// ones that cut it into triangles. Transition smoothly to a faint surface tone below pixel-sized faces.
static float wireCoverage(float3 b, uint inner) {
  // Each weight belongs to the corner across from its side.
  float3 side = float3(!(inner & 2),!(inner & 4),!(inner & 1));
  float3 dx = dfdx(b), dy = dfdy(b);
  float3 altitude = rsqrt(max(dx*dx+dy*dy, 1e-12f));
  float3 distance = b*altitude + (1-side)*1e6f;
  float radius = 1.0f / max(dot(1.0f/altitude,side),1e-6f);
  float edge = 1-smoothstep(0.05f,1.02f,min3(distance.x,distance.y,distance.z));
  return mix(0.23f,edge,smoothstep(0.22f,1.9f,radius));
}

static float4 inspect(Surface s, float3 bary, uint inner, constant Frame& f, device const Instance* objects, constant Config& c, device const float4* copies) {
  float depth;
  float3 n = inspectionNormal(s,f,c,depth);
  // The flat varying carries the unculled job ID in Meshlets mode. Split it
  // into exactly representable half-float integers, reserving zero for sky.
  // Derivatives stay inside each triangle. Use the two fundamental forms
  // in world space so the signed estimates are independent of UV scale.
  if (f.counts.z==8) {
    float phase = 24.f*dot(reflect(float3(0,0,-1),n),float3(.3846154f,.9230769f,0));
    float width = clamp(.55f*fwidth(phase),.035f,3.15f);
    float ink = mix(smoothstep(-width,width,sin(phase)),.5f,smoothstep(1.5f,3.15f,width));
    return float4(mix(float3(.033f,.05f,.072f),float3(.97f,.96f,.91f),ink),1);
  }
  if (f.counts.z==9 || f.counts.z==10) {
    float3 x=dfdx(s.p), y=dfdy(s.p);
    float3 normal=normalize(s.n), nx=dfdx(normal), ny=dfdy(normal);
    float E=dot(x,x), F=dot(x,y), G=dot(y,y);
    float L=dot(x,nx), M=.5f*(dot(x,ny)+dot(y,nx)), N=dot(y,ny);
    float D=max(E*G-F*F,1.e-25f);
    float h=(L*G-2*M*F+N*E)/ (2*D), k=(L*N-M*M)/D;
    float value=f.counts.z==9 ? h/12.f : k/144.f;
    float a=isfinite(value) ? .63661977f*atan(value) : 0;
    float3 extreme=a>0?float3(.93f,.29f,.052f):float3(.008f,.57f,.65f);
    return float4(mix(float3(.95f,.93f,.86f),extreme,abs(a))*(.76f+.24f*n.z),1);
  }
  if (f.counts.z==7) return float4(n.xy,float(s.object & 2047u),float((s.object >> 11)+1));
  uint4 flags = objects[owner(s.object,copies)].flags;
  float mark = flags.x ? 2 : flags.z ? 3 : 1;
  float ink = f.counts.z==3 ? wireCoverage(bary,inner) : 0;
  if (flags.y) {
    if (f.counts.w) ink = max(ink,inspectionGrid(s.p.xz));
    if (mark == 1) mark = 4;
  }
  // Preserve subpixel depth for the cavity pass. Store the half rounding error
  // in the fractional part of each coverage bin instead of doubling G-buffer size.
  float z = float(half(depth));
  float residual = (depth-z)*1024.0f / max(abs(z),0.0001f);
  float detail = clamp(residual+0.5f, 0.0625f, 0.9375f);
  return float4(n.xy,z,mark + (round(ink*31)+detail)/32);
}
fragment float4 studioInspect(Surface s [[stage_in]], float3 bary [[barycentric_coord]],
 constant Frame& f [[buffer(1)]], device const Instance* objects [[buffer(2)]], constant Config& c [[buffer(9)]], device const float4* copies [[buffer(13)]]) {
  return inspect(s,bary,0,f,objects,c,copies);
}
fragment float4 studioMeshInspect(InspectedSurface s [[stage_in]], float3 bary [[barycentric_coord]],
 constant Frame& f [[buffer(1)]], device const Instance* objects [[buffer(2)]], constant Config& c [[buffer(9)]], device const float4* copies [[buffer(13)]]) {
  return inspect({s.position,s.p,s.n,s.uv,s.object},bary,s.inner,f,objects,c,copies);
}
static float inspectionDepth(float4 g) {
  return g.z + (fract(g.w*32)-0.5f) * max(abs(g.z),0.0001f)/1024.0f;
}

// Additive optical density includes both sides of every intersecting surface.
// The nonlinear resolve keeps layered objects visible without draw-order sorting.
fragment float4 studioRadiograph(Surface s [[stage_in]], constant Frame& f [[buffer(1)]],
 device const Instance* objects [[buffer(2)]], constant Config& c [[buffer(9)]], device const float4* copies [[buffer(13)]]) {
  float depth;
  float3 n = inspectionNormal(s,f,c,depth);
  uint4 flags = objects[owner(s.object,copies)].flags;
  float rim = powr(1-n.z, 3.0f);
  float density = (0.068f + 0.86f*rim) * exp2(-0.65f*max(0.0f,depth));
  if (flags.y) density *= f.counts.w ? 0.14f + inspectionGrid(s.p.xz) : 0.14f;
  float3 dye = mix(float3(0.18f,0.82f,1.75f),float3(0.66f,1.5f,2.1f),rim);
  if (flags.x) dye = float3(2.05f,0.92f,0.30f);
  else if (flags.z) dye = float3(0.4f,1.95f,1.45f);
  return float4(dye*density,density);
}

static float3 sculptLight(float3 n) {
  float key = saturate(0.19f + 0.81f*dot(n,float3(-0.45f,0.73f,0.515f)));
  float fill = saturate(dot(n,float3(0.87f,0.28f,0.40f)));
  float kick = powr(saturate(dot(n,float3(0.83f,0.54f,0.14f))),5.0f);
  float sheen = powr(saturate(dot(n,float3(-0.31f,0.50f,0.808f))),22.0f);
  float bounce = saturate(-n.y);
  return float3(0.22f,0.245f,0.295f) + key*float3(0.57f,0.55f,0.51f)
    + fill*float3(0.13f,0.15f,0.19f) + kick*float3(0.30f,0.32f,0.35f)
    + sheen*0.125f + bounce*float3(0.14f,0.12f,0.105f) + 0.105f*powr(1-n.z,3.0f);
}

kernel void studioInspectResolve(constant Frame& f [[buffer(1)]], constant Config& c [[buffer(9)]],
 texture2d<float,access::read> surface [[texture(1)]], texture2d<float,access::write> output [[texture(0)]],
 uint2 xy [[thread_position_in_grid]]) {
  int2 size = int2(output.get_width(), output.get_height());
  float2 uv = (float2(xy)+0.5f)/float2(size);
  float2 q = uv-float2(0.5f,0.32f);
  float halo = saturate(1.0f-1.9f*dot(q,q));
  bool wire = f.counts.z==3;
  float3 bg = f.counts.z==5 ? mix(float3(0.115f,0.129f,0.16f),float3(0.25f,0.278f,0.32f),halo)
                            : mix(float3(0.034f,0.048f,0.077f),float3(0.083f,0.11f,0.155f),halo);
  float4 g = surface.read(xy);
  if (g.w==0) { output.write(float4(bg,1),xy); return; }
  if (f.counts.z>=8 && f.counts.z<=10) { output.write(g,xy); return; }
  if (f.counts.z==6) {
    float3 col = 1.0f - (1.0f-bg)*exp(-g.xyz*1.45f);
    output.write(float4(col,1),xy);
    return;
  }
  float3 n = float3(g.xy,sqrt(saturate(1-dot(g.xy,g.xy))));
  if (f.counts.z==7) {
    uint id = uint(g.z) + ((uint(g.w)-1u)<<11);
    // Golden-ratio hue spacing separates consecutive batches in the source mesh.
    float hue = float((id*2654435769u) >> 8) / 16777216.0f;
    float3 stops = abs(fract(hue+float3(0,2.0f/3,1.0f/3))*6-3);
    float3 pigment = mix(float3(0.26f,0.28f,0.35f),float3(1,0.94f,1),saturate(stops-1));
    // One side of each seam only. Keep tiny projected meshlets legible.
    float2 left = surface.read(uint2(max(int2(xy)-int2(1,0),0))).zw;
    float2 up = surface.read(uint2(max(int2(xy)-int2(0,1),0))).zw;
    float seam = float(any(g.zw!=left) || any(g.zw!=up));
    float3 col = pigment * (0.25f + 0.88f*sculptLight(n)) * (1-0.42f*seam);
    output.write(float4(col,1),xy);
    return;
  }
  uint tag = uint(g.w);
  float ink = floor(fract(g.w)*32)/31;
  float depth = inspectionDepth(g);
  // Sample in camera space at two scales. Reject distant depth layers and
  // compensate for the projected pixel footprint on perspective surfaces.
  float unit = (c.sampleInfo.w ? 1.0f : max(0.0001f,depth))*0.828427f / float(size.y);
  // Compare the normal derivative on opposite sides of the pixel.
  // Ignore separated depth layers, which otherwise resemble a crease.
  if(f.counts.z==11) {
    float first=0, second=0;
    for(int axis=0;axis<2;axis++) {
      int2 step=axis==0?int2(1,0):int2(0,1);
      float4 l=surface.read(uint2(max(int2(xy)-step,0)));
      float4 r=surface.read(uint2(min(int2(xy)+step,size-1)));
      if(min(l.w,r.w)==0 || max(abs(inspectionDepth(l)-depth),abs(inspectionDepth(r)-depth))*n.z>unit*4) continue;
      float3 nl=float3(l.xy,sqrt(saturate(1-dot(l.xy,l.xy))));
      float3 nr=float3(r.xy,sqrt(saturate(1-dot(r.xy,r.xy))));
      first=max(first,max(distance(nl,n),distance(nr,n)));
      second=max(second,length(nl+nr-2*n));
    }
    float3 dye=mix(sculptLight(n)*.65f,float3(1,.68f,.14f),smoothstep(.008f,.08f,second));
    output.write(float4(mix(dye,float3(.94f,.12f,.10f),smoothstep(.18f,.5f,first)),1),xy);
    return;
  }
  float occlusion = 0, ridge = 0, boundary = 0;
  constexpr int2 taps[12] = { int2(1,0),int2(0,1),int2(-1,0),int2(0,-1),
    int2(3,3),int2(-3,3),int2(-3,-3),int2(3,-3),
    int2(11,4),int2(-4,11),int2(-11,-4),int2(4,-11) };
  for (uint i=0; i<12; ++i) {
    int2 d = taps[i];
    float4 other = surface.read(uint2(clamp(int2(xy)+d, int2(0),size-1)));
    float dz = (depth-inspectionDepth(other))/unit;
    // A grazing plane can recede by many pixel footprints per neighbor.
    // Test separation along the normal to avoid outlining an entire horizon.
    if (i<4 && (uint(other.w)!=tag || dz*n.z < -5)) boundary = 1;
    if (other.w==0) continue;
    float3 delta = float3(d.x,-d.y,dz);
    float cosine = dot(n,normalize(delta));
    occlusion += saturate(cosine-0.12f) * (1-smoothstep(9.0f,46.0f,abs(dz)));
    if(i<8) ridge += max(0.0f,dot(n.xy-other.xy,normalize(delta.xy))*-1.0f);
  }
  float ao = exp(-0.168f*occlusion);
  float3 light = sculptLight(n);
  float3 accent = tag==2 ? float3(1,0.57f,0.18f) : float3(0.23f,0.78f,1);
  float3 col;
  if(wire) {
    float3 line = tag==4 ? float3(0.28f,0.39f,0.50f) : tag==1 ? float3(0.66f,0.87f,1.0f) : accent;
    float3 base = float3(0.115f,0.14f,0.18f) + (light-0.62f)*0.11f;
    col = mix(base,line*(0.33f+light*0.88f),max(ink,0.72f*boundary))*ao;
  } else {
    col = (light + min(0.15f,0.045f*ridge))*ao*(1-ink*0.19f);
    if(tag==4) col *= 0.68f;
    else if(tag!=1) col = mix(col,accent,0.075f+0.88f*boundary);
  }
  output.write(float4(col,1),xy);
}
}

namespace studio {
// Intersect with all six planes before perspective division. This also catches a
// triangle crossing the box when none of its vertices project inside it.
static float selectionDepth(float4 a, float4 b, float4 c, float4 box) {
  float4 planes[] = {float4(1,0,0,-box.x), float4(-1,0,0,box.z),
                     float4(0,1,0,-box.y), float4(0,-1,0,box.w),
                     float4(0,0,1,0), float4(0,0,-1,1)};
  uint mask = 0;
  for (uint i=0; i<6; ++i) {
    float3 d = float3(dot(a,planes[i]),dot(b,planes[i]),dot(c,planes[i]));
    if (all(d < 0)) return 2;
    if (any(d < 0)) mask |= 1u << i;
  }
  if (!mask) return min(a.z/a.w, min(b.z/b.w, c.z/c.w));

  // Clipping a convex polygon adds at most one vertex per plane.
  float4 poly[9] = {a,b,c}, clipped[9];
  uint count = 3;
  for (uint i=0; i<6; ++i) {
    if (!(mask & (1u << i))) continue;
    uint n = 0;
    float4 prev = poly[count-1];
    float d = dot(prev,planes[i]);
    for (uint j=0; j<count; ++j) {
      float4 curr = poly[j];
      float e = dot(curr,planes[i]);
      if ((d < 0 && e > 0) || (d > 0 && e < 0))
        clipped[n++] = mix(prev,curr,d/(d-e));
      if (e >= 0) clipped[n++] = curr;
      prev = curr;
      d = e;
    }
    if (!n) return 2;
    count = n;
    for (uint j=0; j<n; ++j) poly[j] = clipped[j];
  }
  float depth = 2;
  for (uint j=0; j<count; ++j)
    if (poly[j].w > 0) depth = min(depth,saturate(poly[j].z/poly[j].w));
  return depth;
}

kernel void selectThrough(uint group [[threadgroup_position_in_grid]], uint lane [[thread_index_in_threadgroup]],
 device const Vertex* v [[buffer(0)]], device const float4x4* matrices [[buffer(1)]],
 constant float4& box [[buffer(2)]], device atomic_uint* depths [[buffer(3)]],
 device const uint* remap [[buffer(5)]], device const uchar* local [[buffer(6)]],
 device const Batch* batches [[buffer(7)]],
 device const float4* copies [[buffer(13)]], device const uint2* jobs [[buffer(8)]]) {
  uint2 job = jobs[group];
  float4 copy = copies[job.x&~TURN];
  float4x4 m = matrices[uint(copy.w)], own = m;
  if (job.x&TURN) {
    float4 q = copies[(job.x&~TURN)+1];
    for (uint i=0; i<3; ++i) { float3 e = 0; e[i] = 1; own[i] = m * float4(spun(q,e),0); }
  }
  own[3] = m * float4(copy.xyz,1);
  m = own;
  Batch batch = batches[job.y];
  float4x4 t = transpose(m);
  float4 planes[] = {t[0]-box.x*t[3], box.z*t[3]-t[0], t[1]-box.y*t[3], box.w*t[3]-t[1], t[2], t[3]-t[2]};
  for (uint i=0; i<6; ++i)
    if (dot(planes[i],float4(batch.sphere.xyz,1)) < -batch.sphere.w*length(planes[i].xyz)) return;

  float depth = 2;
  for (uint j=lane; j<batch.span.w; j+=32) {
    uint base = batch.span.z + 3*j;
    float4 a = m * float4(v[remap[batch.span.x + (local[base]&63)]].p.xyz,1);
    float4 b = m * float4(v[remap[batch.span.x + (local[base+1]&63)]].p.xyz,1);
    float4 c = m * float4(v[remap[batch.span.x + (local[base+2]&63)]].p.xyz,1);
    depth = min(depth,selectionDepth(a,b,c,box));
  }
  depth = simd_min(depth);
  if (simd_is_first() && depth <= 1)
    atomic_fetch_min_explicit(depths+uint(copy.w),as_type<uint>(abs(depth)),memory_order_relaxed);
}
}
