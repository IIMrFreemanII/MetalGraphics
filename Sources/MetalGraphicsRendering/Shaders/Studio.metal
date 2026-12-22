#include <metal_stdlib>
#include <metal_raytracing>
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
kernel void poseSkin(uint i [[thread_position_in_grid]], device Vertex* out [[buffer(0)]],
                     device const SkinInput* bind [[buffer(1)]], device const float4x4* palette [[buffer(2)]]) {
  SkinInput s=bind[i];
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


struct Instance { float4x4 model,normal; float4 color,params,emission; uint4 flags; };
struct Light { float4 pk,dir,power,params; };
struct Frame { float4x4 vp; float4 camera; uint4 counts; Light lights[8]; };
struct Config { float4x4 inverseVP; uint4 sampleInfo; float4 optical; uint4 world; float4 sky; };
struct Maps { uint4 color,mr,normal,emission,span; };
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
using Mesh = metal::mesh<Surface,Face,64,126,topology::triangle>;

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
 device const Batch* batches, constant Config& c, float4 copy) {
  float4 b = batches[job.y].sphere;
  b.xyz += copy.xyz;
  float4x4 m = transpose(f.vp * objects[uint(copy.w)].model);
  bool visible = id < c.world.w;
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
  bool visible = survivesFrustum(id,job,f,objects,batches,c,copies[job.x]);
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
  bool visible = survivesFrustum(id,job,f,objects,batches,c,copies[job.x]);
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
[[mesh]] void studioMesh(Mesh out, const object_data Payload &payload [[payload]],
 uint group [[threadgroup_position_in_grid]], uint tid [[thread_index_in_threadgroup]], device const Vertex* v [[buffer(0)]],
 constant Frame& f [[buffer(1)]], device const Instance* objects [[buffer(2)]],
 device const uint* remap [[buffer(5)]], device const uchar* local [[buffer(6)]],
 device const Batch* batches [[buffer(7)]], device const float4* copies [[buffer(13)]], device const uint2* jobs [[buffer(8)]]) {
  uint2 job = payload.jobs[group];
  float4 copy = copies[f.counts.z == 7 ? jobs[job.x].x : job.x];
  uint object = uint(copy.w);
  uint4 r = batches[job.y].span;
  if (tid==0) out.set_primitive_count(r.w);
  if (tid<r.y) {
    Vertex point = v[remap[r.x+tid]];
    point.p.xyz += copy.xyz;
    out.set_vertex(tid,transform(point,objects[object],f,f.counts.z == 7 ? job.x : object));
  }
  for (uint tri=tid; tri<r.w; tri+=64) {
    uint j=3*tri;
    uint a=local[r.z+j], b=local[r.z+j+1], c=local[r.z+j+2];
    out.set_index(j,a);
    out.set_index(j+1,b);
    out.set_index(j+2,c);
    out.set_primitive(tri, Face{uint3(remap[r.x+a],remap[r.x+b],remap[r.x+c])});
  }
}
vertex Surface studioVertex(uint id [[vertex_id]], uint obj [[instance_id]],
 device const Vertex* v [[buffer(0)]], constant Frame& f [[buffer(1)]],
 device const Instance* objects [[buffer(2)]], device const float4* copies [[buffer(13)]]) {
 float4 copy = copies[obj];
 Vertex point = v[id];
 point.p.xyz += copy.xyz;
 return transform(point,objects[uint(copy.w)],f,uint(copy.w));
}

static float random(thread uint& seed) {
  seed = seed * 747796405u + 2891336453u;
  uint v = ((seed >> ((seed >> 28u)+4u))^seed)*277803737u;
  return float((v>>22u)^v) * 2.3283064365386963e-10f;
}
static float3 linearRGB(float3 v) {
 return select(pow((v+0.055f)/1.055f,2.4f),v/12.92f,v<=0.04045f);
}
static float3 display(float3 v, float exposure) {
 v = max(v*exp2(exposure),0.0f);
 v = v/(1+v);
 return select(1.055f*pow(v,1.0f/2.4f)-0.055f,12.92f*v,v<=0.0031308f);
}
static float3 tangent(float3 n) {
 return normalize(cross(abs(n.y)<0.99f ? float3(0,1,0) : float3(1,0,0),n));
}
static float3 sampleDir(float3 n,float cosTheta,float phi) {
 float3 t=tangent(n);
 return n*cosTheta+sqrt(saturate(1-cosTheta*cosTheta))*(cos(phi)*t+sin(phi)*cross(n,t));
}
static float3 mapRGB(device const half4* pixels, uint4 map,float2 uv) {
 if (!map.y) return 1.0f;
 float2 p=fract(uv)*float2(map.yz)-0.5f;
 uint2 a=uint2(int2(floor(p))+int2(map.yz))%map.yz, b=(a+1)%map.yz;
 float2 w=fract(p);
 return mix(mix(float3(pixels[map.x+a.y*map.y+a.x].rgb),float3(pixels[map.x+a.y*map.y+b.x].rgb),w.x),
            mix(float3(pixels[map.x+b.y*map.y+a.x].rgb),float3(pixels[map.x+b.y*map.y+b.x].rgb),w.x),w.y);
}
static float3 env(float3 d, constant Config& c,device const half4* pixels) {
 if (c.world.y) return c.sky.x*mapRGB(pixels,c.world,float2(0.5f+atan2(d.z,d.x)/(2*M_PI_F)+c.sky.y,acos(clamp(d.y,-1.f,1.f))/M_PI_F));
 return c.sky.x*mix(float3(0.09f,0.1f,0.13f),float3(0.68f,0.79f,1.0f),saturate(d.y*0.5f+0.5f));
}
struct Mat { float3 albedo, emission; float rough,metal,trans,ior; };
static Mat material(device const Instance &o,device const Maps &m,float2 uv,device const half4* pixels) {
 float3 mr=mapRGB(pixels,m.mr,uv);
 return {linearRGB(o.color.rgb)*mapRGB(pixels,m.color,uv),linearRGB(o.emission.rgb)*o.params.y*mapRGB(pixels,m.emission,uv),
 clamp(o.color.a*mr.g,0.035f,1.f),o.params.x*mr.b,o.params.z,o.params.w};
}
struct Hit { float3 p,n; float2 uv; uint id; bool front; };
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
static bool trace(instance_acceleration_structure scene,float3 o,float3 d,thread Hit& hit,
 device const Vertex* v,device const Instance* objects,device const uint* indices,device const Maps* maps,device const half4* pixels,device const uint* parts) {
 intersector<triangle_data,instancing> q;
 q.assume_geometry_type(geometry_type::triangle);
 auto h=q.intersect(ray(o,d,0.00015f,INFINITY),scene,0xFF);
 if(h.type==intersection_type::none) return false;
 // Parts that move together are one instance with a geometry each.
 uint id=parts[h.user_instance_id+h.geometry_id];
 uint j=maps[id].span.x+3*h.primitive_id;
 Vertex a=v[indices[j]], b=v[indices[j+1]], c=v[indices[j+2]];
 float2 bc=h.triangle_barycentric_coord;
 float3 w=float3(1-bc.x-bc.y,bc);
 float3 n=normalize((objects[id].normal*float4(a.n.xyz*w.x+b.n.xyz*w.y+c.n.xyz*w.z,0)).xyz);
 float2 u0=float2(a.p.w,a.n.w), du=float2(b.p.w,b.n.w)-u0, dv=float2(c.p.w,c.n.w)-u0;
 float2 uv=u0+bc.x*du+bc.y*dv;
 if(maps[id].normal.y) {
  float4x4 m=objects[id].model;
  n=mappedNormal(n,(m*float4(b.p.xyz-a.p.xyz,0)).xyz,(m*float4(c.p.xyz-a.p.xyz,0)).xyz,du,dv,mapRGB(pixels,maps[id].normal,uv));
 }
 bool front=dot(n,d)<0;
 hit={o+h.distance*d,front?n:-n,uv,id,front};
 return true;
}
static float3 F0(Mat m) { float r=(m.ior-1)/(m.ior+1); return mix(float3(r*r),m.albedo,m.metal); }
static float3 fresnel(float3 f,float cosA) { return f+(1-f)*pow(1-saturate(cosA),5.f); }
static float smith(float x,float a2) { return 2*x/(x+sqrt(a2+(1-a2)*x*x)); }
static float3 bsdf(Mat m,float3 n,float3 v,float3 l,thread float& pdf) {
 float nv=max(dot(n,v),1e-5f),nl=max(dot(n,l),1e-5f);
 float3 h=normalize(v+l);
 float nh=saturate(dot(n,h)),vh=max(dot(v,h),1e-5f);
 float a=m.rough*m.rough,a2=a*a,k=nh*nh*(a2-1)+1;
 float D=a2/(M_PI_F*k*k);
 float3 F=fresnel(F0(m),vh);
 float spec=0.5f+0.5f*m.metal;
 pdf=mix(nl/M_PI_F,D*nh/(4*vh),spec);
 return (1-F)*m.albedo*(1-m.metal)/M_PI_F + F*D*smith(nv,a2)*smith(nl,a2)/(4*nv*nl);
}
// Power heuristic for one explicit area sample and one continuation per bounce.
static float powerWeight(float a, float b) {
 float scale = max(max(a,b),1e-12f);
 a/=scale; b/=scale;
 return a*a/max(a*a+b*b,1e-15f);
}
static float3 intersectLights(constant Frame& f,float3 o,float3 d,float limit,float pdf) {
 float3 radiance=0;
 for (uint i=0;i<f.counts.x;++i) {
  Light l=f.lights[i];
  if(l.pk.w!=3) continue;
  float3 n=l.dir.xyz;
  float cosine=-dot(n,d);
  if(cosine<=0.00001f) continue;
  float t=dot(o-l.pk.xyz,n)/cosine;
  if(t<=0.0001f || (f.counts.y && l.params.z>0 && t>=limit)) continue;
  float3 local=o+t*d-l.pk.xyz, x=tangent(n);
  if(abs(dot(local,x))*2>l.params.x || abs(dot(local,cross(n,x)))*2>l.params.y) continue;
  float area=l.params.x*l.params.y;
  float lightPDF=t*t/(area*cosine);
  float mis=pdf<0 ? 1 : powerWeight(pdf,lightPDF);
  radiance+=mis*linearRGB(l.power.xyz)*l.power.w/(M_PI_F*area);
 }
 return radiance;
}
static float3 direct(instance_acceleration_structure scene,constant Frame& f,Hit hit,Mat m,float3 v,thread uint& seed,bool preview,bool last=false) {
 float3 total=0;
 for(uint i=0;i<f.counts.x;i++) {
  Light l=f.lights[i];
  uint samples=preview && l.pk.w==3 ? 9 : 1;
  for(uint sample=0;sample<samples;sample++) {
  float3 wi=l.dir.xyz, power=linearRGB(l.power.xyz)*l.power.w;
  float dist=INFINITY;
  if(l.pk.w!=0) {
   float3 delta=l.pk.xyz-hit.p;
   if(l.pk.w==3) {
    float3 t=tangent(wi);
    // A low-discrepancy disk-free rectangle pattern avoids rows of identical highlights.
    float2 p=preview ? fract(float2(0.754877666f,0.569840296f)*float(sample)+0.5f)-0.5f : float2(random(seed)-0.5f,random(seed)-0.5f);
    delta+=t*p.x*l.params.x+cross(wi,t)*p.y*l.params.y;
   }
   dist=max(length(delta),0.001f); wi=delta/dist; power/=dist*dist;
   if(l.pk.w==2) power*=smoothstep(l.dir.w,l.params.y,dot(-wi,l.dir.xyz));
   if(l.pk.w==3) power*=saturate(dot(-wi,l.dir.xyz))/M_PI_F;
  }
  float nl=dot(hit.n,wi);
  if(nl<=0 || all(power<=0)) continue;
  if(f.counts.y && l.params.z>0) {
    intersector<triangle_data,instancing> q;
    q.assume_geometry_type(geometry_type::triangle); q.accept_any_intersection(true);
    if(q.intersect(ray(hit.p+hit.n*0.0002f,wi,0.0001f,dist-0.0003f),scene,0xFF).type!=intersection_type::none) continue;
  }
  float pdf;
  Mat eval=m;
  if(preview && l.pk.w==3) {
    // Convolve a wider GGX lobe with the angular size of each area sample.
    float a=m.rough*m.rough;
    float patch=l.params.x*l.params.y/(dist*dist*float(samples));
    eval.rough=min(1.f,sqrt(sqrt(a*a+patch*0.36f)));
  }
  float3 brdf=bsdf(eval,hit.n,v,wi,pdf);
  float mis=1;
  if(!preview && !last && l.pk.w==3) {
    float lightPDF=dist*dist/(l.params.x*l.params.y*max(1e-6f,dot(-wi,l.dir.xyz)));
    mis=powerWeight(lightPDF,pdf*(1-m.trans));
  }
  total+=brdf*power*nl*mis/float(samples);
  }
 }
 return total*(1-m.trans);
}

#define STUDIO_ARGS device const Vertex* v [[buffer(0)]], constant Frame& f [[buffer(1)]], device const Instance* objects [[buffer(2)]], instance_acceleration_structure scene [[buffer(3)]], device const uint* indices [[buffer(4)]], constant Config& c [[buffer(9)]], device const Maps* maps [[buffer(10)]], device const half4* pixels [[buffer(11)]], device const uint* parts [[buffer(15)]]
static float4 shade(Surface s, uint3 corners, device const Vertex* v, constant Frame& f,
 device const Instance* objects, instance_acceleration_structure scene, device const uint* indices,
 constant Config& c, device const Maps* maps, device const half4* pixels, device const uint* parts) {
 uint id=s.object,seed=1;
 float3 view=normalize(f.camera.xyz-s.p),n=normalize(s.n);
 // Derivatives across raster quads vary with primitive ordering. Reconstruct the
 // tangent frame from the same triangle edges and UV deltas as a traced hit.
 if(maps[id].normal.y) {
   Vertex a=v[corners.x], b=v[corners.y], d=v[corners.z];
   float4x4 m=objects[id].model;
   float2 uv=float2(a.p.w,a.n.w);
   n=mappedNormal(n,(m*float4(b.p.xyz-a.p.xyz,0)).xyz,(m*float4(d.p.xyz-a.p.xyz,0)).xyz,
     float2(b.p.w,b.n.w)-uv,float2(d.p.w,d.n.w)-uv,mapRGB(pixels,maps[id].normal,s.uv));
 }
 if(dot(n,view)<0) n=-n;
 Hit hit={s.p,n,s.uv,id,true};
 Mat m=material(objects[id],maps[id],s.uv,pixels);
 uint4 flags=objects[id].flags;
 if(f.counts.z==2) return float4(n*0.5f+0.5f,1);
 if(f.counts.z==4) m={float3(0.6f),float3(0),0.6f,0,0,1.5f};
 if(flags.y && f.counts.w) {
  float2 g=abs(fract(s.p.xz+0.5f)-0.5f)/max(fwidth(s.p.xz),0.0001f);
  m.albedo*=mix(0.75f,1.f,saturate(min(g.x,g.y)));
 }
 float3 col=m.emission+m.albedo;
 if(f.counts.z!=1 && f.counts.z!=3) {
  col=m.emission+direct(scene,f,hit,m,view,seed,true)+env(n,c,pixels)*m.albedo*(1-m.metal)*(1-m.trans);
  float3 d=reflect(-view,n);
  float3 reflected=env(d,c,pixels);
  Hit h;
  if(c.sky.z>0 && trace(scene,s.p+n*0.0002f,d,h,v,objects,indices,maps,pixels,parts)) {
    Mat b=material(objects[h.id],maps[h.id],h.uv,pixels);
    float3 lit=b.emission+direct(scene,f,h,b,-d,seed,true)+b.albedo*env(h.n,c,pixels)*(1-b.metal);
    reflected=mix(lit,reflected,m.rough*m.rough);
  }
  col+=reflected*fresnel(F0(m),dot(n,view));
 }
 return float4(display(col,c.optical.x),1);
}

fragment float4 studioShade(Surface s [[stage_in]], uint tri [[primitive_id]], STUDIO_ARGS) {
 uint j=maps[s.object].span.x+3*tri;
 uint3 corners=uint3(indices[j],indices[j+1],indices[j+2]);
 return shade(s,corners,v,f,objects,scene,indices,c,maps,pixels,parts);
}

fragment float4 studioMeshShade(ShadedSurface s [[stage_in]], STUDIO_ARGS) {
 return shade(Surface{s.position,s.p,s.n,s.uv,s.object},s.corners,v,f,objects,scene,indices,c,maps,pixels,parts);
}

kernel void studioPath(STUDIO_ARGS,device float4* mean [[buffer(12)]],texture2d<float,access::write> output [[texture(0)]],uint2 xy [[thread_position_in_grid]]) {
 uint2 sz=uint2(output.get_width(),output.get_height());
 uint idx=xy.y*sz.x+xy.x;
 uint sample=c.sampleInfo.x;
 uint seed=(idx*2654435761u)^(sample*2246822519u)^c.sampleInfo.z;
 float2 uv=(float2(xy)+float2(random(seed),random(seed)))/float2(sz);
 float4 far=c.inverseVP*float4(2*uv.x-1,1-2*uv.y,1,1);
 float4 near=c.inverseVP*float4(2*uv.x-1,1-2*uv.y,0,1);
 float3 o=near.xyz/near.w, d=normalize(far.xyz/far.w-o);
 if(c.optical.y>0 && c.sampleInfo.w==0) {
   float3 x=normalize(c.inverseVP[0].xyz),y=normalize(c.inverseVP[1].xyz);
   float ang=2*M_PI_F*random(seed), radius=c.optical.y*sqrt(random(seed));
   float3 focus=f.camera.xyz+d*c.optical.z/max(0.001f,abs(dot(d,cross(x,y))));
   o=f.camera.xyz+radius*(cos(ang)*x+sin(ang)*y); d=normalize(focus-o);
 }
 float3 sum=0, weight=1; float previousPDF=-1;
 for(uint bounce=0;bounce<c.sampleInfo.y;bounce++) {
   Hit h;
   bool found=trace(scene,o,d,h,v,objects,indices,maps,pixels,parts);
   if(bounce>0) sum+=weight*intersectLights(f,o,d,found ? length(h.p-o) : INFINITY,previousPDF);
   if(!found) { sum+=weight*env(d,c,pixels); break; }
   Mat m=material(objects[h.id],maps[h.id],h.uv,pixels);
   float3 n=h.n, view=-d;
   sum+=weight*(m.emission+direct(scene,f,h,m,view,seed,false,bounce+1==c.sampleInfo.y));
   if(random(seed)<m.trans) {
     previousPDF=-1;
     float eta=h.front ? 1/m.ior : m.ior;
     float3 r=refract(d,n,eta);
     if(length_squared(r)<0.001f || random(seed)<fresnel(F0(m),dot(n,view)).x) d=reflect(d,n);
     else { d=r; weight*=m.albedo*eta*eta; }
   } else {
     float u=random(seed),phi=2*M_PI_F*random(seed);
     if(random(seed)<0.5f+0.5f*m.metal) {
       float a=m.rough*m.rough;
       float3 hdir=sampleDir(n,sqrt((1-u)/(1+(a*a-1)*u)),phi);
       if(dot(hdir,view)<=0) break;
       d=reflect(-view,hdir);
     } else d=sampleDir(n,sqrt(u),phi);
     if(dot(n,d)<=0) break;
     float pdf;
     float3 brdf=bsdf(m,n,view,d,pdf);
     previousPDF=pdf*(1-m.trans);
     weight*=brdf*dot(n,d)/max(pdf,1e-10f);
   }
   o=h.p+n*(dot(n,d)>0 ? 0.0002f : -0.0002f);
   if(bounce>=3) {
     float p=clamp(max3(weight.x,weight.y,weight.z),0.05f,0.95f);
     if(random(seed)>p) break;
     weight/=p;
   }
 }
 float3 result=sample ? mean[idx].xyz+(sum-mean[idx].xyz)/float(sample+1) : sum;
 mean[idx]=float4(result,1);
 output.write(float4(display(result,c.optical.x),1),xy);
}

// Stable, noise-free guide buffers for stationary refinement. Edits reset temporal history.
kernel void studioGuides(STUDIO_ARGS, device const float4* mean [[buffer(12)]],
 texture2d<float,access::write> radiance [[texture(1)]], texture2d<float,access::write> depth [[texture(2)]],
 texture2d<float,access::write> motion [[texture(3)]], texture2d<float,access::write> diffuse [[texture(4)]],
 texture2d<float,access::write> specular [[texture(5)]], texture2d<float,access::write> normal [[texture(6)]],
 texture2d<float,access::write> roughness [[texture(7)]], uint2 xy [[thread_position_in_grid]]) {
 uint2 size=uint2(radiance.get_width(),radiance.get_height());
 float2 uv=(float2(xy)+0.5f)/float2(size);
 float4 a=c.inverseVP*float4(2*uv.x-1,1-2*uv.y,0,1);
 float4 b=c.inverseVP*float4(2*uv.x-1,1-2*uv.y,1,1);
 float3 o=a.xyz/a.w, d=normalize(b.xyz/b.w-o);
 Hit hit;
 float3 albedo=env(d,c,pixels), gloss=0, n=-d;
 float z=1,rough=1;
 if(trace(scene,o,d,hit,v,objects,indices,maps,pixels,parts)) {
   Mat m=material(objects[hit.id],maps[hit.id],hit.uv,pixels);
   n=hit.n; albedo=m.albedo*(1-m.metal); gloss=F0(m); rough=m.rough;
   float4 p=f.vp*float4(hit.p,1);
   z=saturate(p.z/p.w);
 }
 radiance.write(mean[xy.y*size.x+xy.x],xy);
 depth.write(float4(z),xy); motion.write(float4(0),xy);
 diffuse.write(float4(albedo,1),xy); specular.write(float4(gloss,1),xy);
 normal.write(float4(n,1),xy); roughness.write(float4(rough),xy);
}
kernel void studioResolve(constant Config& c [[buffer(9)]], texture2d<float,access::read> clean [[texture(8)]],
 texture2d<float,access::write> output [[texture(0)]],uint2 xy [[thread_position_in_grid]]) {
 output.write(float4(display(clean.read(xy).rgb,c.optical.x),1),xy);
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

// Barycentric gradients give distance to each actual triangle edge in pixels.
// Transition smoothly to a faint surface tone below pixel-sized triangles.
static float wireCoverage(float3 b) {
  float3 dx = dfdx(b), dy = dfdy(b);
  float3 altitude = rsqrt(max(dx*dx+dy*dy, 1e-12f));
  float3 distance = b*altitude;
  float radius = 1.0f / dot(1.0f/altitude,float3(1));
  float edge = 1-smoothstep(0.05f,1.02f,min3(distance.x,distance.y,distance.z));
  return mix(0.23f,edge,smoothstep(0.22f,1.9f,radius));
}

fragment float4 studioInspect(Surface s [[stage_in]], float3 bary [[barycentric_coord]],
 constant Frame& f [[buffer(1)]], device const Instance* objects [[buffer(2)]], constant Config& c [[buffer(9)]]) {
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
  uint4 flags = objects[s.object].flags;
  float mark = flags.x ? 2 : flags.z ? 3 : 1;
  float ink = f.counts.z==3 ? wireCoverage(bary) : 0;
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
static float inspectionDepth(float4 g) {
  return g.z + (fract(g.w*32)-0.5f) * max(abs(g.z),0.0001f)/1024.0f;
}

// Additive optical density includes both sides of every intersecting surface.
// The nonlinear resolve keeps layered objects visible without draw-order sorting.
fragment float4 studioRadiograph(Surface s [[stage_in]], constant Frame& f [[buffer(1)]],
 device const Instance* objects [[buffer(2)]], constant Config& c [[buffer(9)]]) {
  float depth;
  float3 n = inspectionNormal(s,f,c,depth);
  uint4 flags = objects[s.object].flags;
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
  float4 copy = copies[job.x];
  float4x4 m = matrices[uint(copy.w)];
  m[3] = m * float4(copy.xyz,1);
  Batch batch = batches[job.y];
  float4x4 t = transpose(m);
  float4 planes[] = {t[0]-box.x*t[3], box.z*t[3]-t[0], t[1]-box.y*t[3], box.w*t[3]-t[1], t[2], t[3]-t[2]};
  for (uint i=0; i<6; ++i)
    if (dot(planes[i],float4(batch.sphere.xyz,1)) < -batch.sphere.w*length(planes[i].xyz)) return;

  float depth = 2;
  for (uint j=lane; j<batch.span.w; j+=32) {
    uint base = batch.span.z + 3*j;
    float4 a = m * float4(v[remap[batch.span.x + local[base]]].p.xyz,1);
    float4 b = m * float4(v[remap[batch.span.x + local[base+1]]].p.xyz,1);
    float4 c = m * float4(v[remap[batch.span.x + local[base+2]]].p.xyz,1);
    depth = min(depth,selectionDepth(a,b,c,box));
  }
  depth = simd_min(depth);
  if (simd_is_first() && depth <= 1)
    atomic_fetch_min_explicit(depths+uint(copy.w),as_type<uint>(abs(depth)),memory_order_relaxed);
}
}
