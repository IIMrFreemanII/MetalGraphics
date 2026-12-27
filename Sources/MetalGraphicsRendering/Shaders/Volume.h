#pragma once
#include <metal_stdlib>
using namespace metal;

// Smoke that the air carries, as `AirVolume` holds it: a box along the axes of the world, whose cells lie in bricks of 32 a side with one
// more all around. `pages` says which brick a block of the box has, from 1, or 0 for none. `most` says how dense it is at most, for each
// 8 cells and one more around them, which is what lets a ray pass empty air and meet the rest by chance without being wrong.
namespace studio {
// Set for a scene with such smoke.
constant bool AIRY [[function_constant(5)]];
// Set for one with flames in it.
constant bool BURNING [[function_constant(6)]];
// How often light may be thrown about in smoke before a path counts what is left as gone out of it.
constant uint CLOUD_BOUNCES = 256;

// box: its lowest corner, and how many cells a metre has. look: the part of the light that a grain throws back, and how much light a gram
// in a cubic metre takes away on a metre. cells: w is how many lie along a texel of `thin` and `lit`. size: 1 over the bricks' texels.
// `thin` is how much light smoke takes away on a metre, in ever larger texels, and `lit` how bright the light is there on average from all
// sides. Only the viewport has those two.
//
// `fire` holds flames, in bricks of its own whose numbers are the second ones in `pages`: how many grams of soot there are in a cubic metre times how
// many thousand kelvins they have, those grams alone, and how many megawatts burn there. flame: how bright they are shown, how blue where they
// have no soot, in z whether embers fly, and in w whether there may be any flames. The fourth number of `fire` is how rich the gas is, and size.w how much
// flames gather in sheets by it. ember: 1 over the texels of `fire`, and in w how much less hot air bends
// light than cold air, as 1 of the refractive index. `flares` says how their brightness is shared out.
//
// `flying` has the embers, and `heads` for each group of 8 cells the first link of those that come through. `warm` says in w how much lighter hot air is than
// the air around, on average over 4 cells.
struct Ember { float4 at,speed; };  // thousands of kelvins in at.w
// As in Skin.metal of MetalGraphicsEffects. coal: the middle of all skin that glows, and how far from it that is on average. shine: the light of all of it,
// times its square metres, and the square of that light times them. many: how many embers there are. A link has the number of an ember, and in the upper half that of the next link, from 1.
struct Flying { float4 coal,shine; uint4 many; Ember each[2048]; uint links[6144]; };
struct Volume {
 float4 box,look; uint4 cells; float4 size;
 texture3d<float> bricks; texture3d<ushort> pages; texture3d<float> most,thin,lit;
 texture3d<float> fire; device float* flares; texture3d<ushort> heads; device const Flying* flying; texture3d<float> warm; float4 flame,ember;
};
constexpr sampler BRICKS(filter::linear,address::clamp_to_edge);
constexpr sampler AROUND(filter::linear,mip_filter::linear,address::clamp_to_zero);

static float random(thread uint& seed);

// The place in the bricks of what is `p` cells from the lowest corner, or false where there is none.
static bool within(device const Volume& v,float3 p,uint kind,thread float3& at) {
 int3 b=int3(floor(p/32));
 if(any(b<0) || any(b>=int3(v.cells.xyz/32))) return false;
 uint page=v.pages.read(uint3(b))[kind];
 if(!page) return false;
 page--;
 at=34*float3(page%8,page/8%8,page/64)+1+p-32*float3(b);
 return true;
}

// Grams in a cubic metre, `p` cells from the lowest corner.
static float dense(device const Volume& v,float3 p) {
 float3 at;
 return within(v,p,0,at) ? max(v.bricks.sample(BRICKS,at*v.size.xyz,level(0)).x,0.f) : 0;
}

// The light that a body which is black when cold gives off at so many kelvins: red, green and blue of sRGB, in units of 10000 candelas from each square
// metre, as a camera sees it that is set for the light of lamps, of 3200 K. Within 2 % from 1200 to 2200 K of what follows from Planck's law and what an
// eye sees.
static float3 glowing(float kelvins) {
 float2 rg=exp(float2(15.7784f,16.8297f)-float2(22752.1f,26458)/max(kelvins,300.f));
 float over=max(kelvins-1480,0.f)/1000;
 return float3(rg,rg.x*over*(0.12f+0.251f*over));
}
// Square metres of light that a gram of soot takes away.
constant float SOOT=8.7f;
// How much brighter a flame is at a place than on average around it. Flames are sheets, much thinner than a cell. They lie where the gas is equally rich: one where it burns
// with nothing left, and one more for each time that it has four times as much fuel or a fourth. `rich` is 16 for the first, and 0 where nobody said.
static float gathers(float rich,float much) {
 if(!(rich>0)) return 1;
 float x=0.5f+0.5f*cos(M_PI_F*rich);
 return mix(1.f,3.2f*x*x*x,much);
}
// A flame at a place: the light that a metre of it gives off, and how much of what passes it takes away. Its blue is that of a gas flame.
struct Flame { float3 light; float dark; };
static Flame flame(device const Volume& v,float3 p) {
 float3 at;
 if(!within(v,p,1,at)) return {float3(0),0};
 float4 is=v.fire.sample(BRICKS,at*v.ember.xyz,level(0));
 float sheet=gathers(is.w,v.size.w), dark=sheet*max(is.y,0.f)*SOOT;
 return {v.flame.x*(dark*glowing(1000*is.x/max(is.y,1e-6f))+v.flame.y*sheet*max(is.z,0.f)*float3(0.0015f,0.005f,0.02f)),dark};
}
// How much of the light that smoke stops is lost: what its grains only turn aside comes out all the same.
static float swallows(device const Volume& v) { return 1-(v.look.x+v.look.y+v.look.z)/3; }
// How much of its light gets out of something at once, on average, if it takes away `depth` of it on the way through.
static float escapes(float depth) { return depth<1e-3f ? 1-0.5f*depth : (1-exp(-depth))/depth; }

// 1/v, and something large where a part of `v` is nothing: fast maths may take an infinity for anything.
static float3 over(float3 v) { return 1/select(v,select(float3(-1e-7f),float3(1e-7f),v>=0),abs(v)<1e-7f); }

// The way of a ray through the groups of 8 cells. Lengths along the ray are metres.
struct Wade { float3 p,e,next,each; int3 at,way,ends; float t,far; };
static bool wade(thread Wade& w,device const Volume& v,float3 o,float3 d,float far) {
 w.p=(o-v.box.xyz)*v.box.w;
 w.e=d*v.box.w;
 float3 inv=over(w.e);
 float3 a=-w.p*inv, b=(float3(v.cells.xyz)-w.p)*inv, lo=min(a,b), hi=max(a,b);
 w.t=max(max3(lo.x,lo.y,lo.z),0.f);
 w.far=min(far,min3(hi.x,hi.y,hi.z));
 if(!(w.t<w.far)) return false;
 w.ends=int3(v.cells.xyz/8);
 w.at=clamp(int3(floor((w.p+w.e*w.t)/8)),int3(0),w.ends-1);
 w.way=select(int3(-1),int3(1),inv>0);
 w.each=8*abs(inv);
 w.next=(8*float3(w.at+select(int3(0),int3(1),inv>0))-w.p)*inv;
 return true;
}
// Where the ray leaves the group that it is in.
static float leaves(thread const Wade& w) { return min(min3(w.next.x,w.next.y,w.next.z),w.far); }
static bool onward(thread Wade& w) {
 uint axis=w.next.x<w.next.y ? (w.next.x<w.next.z ? 0 : 2) : (w.next.y<w.next.z ? 1 : 2);
 w.t=max(w.t,w.next[axis]);
 w.at[axis]+=w.way[axis];
 w.next[axis]+=w.each[axis];
 return w.t<w.far && w.at[axis]>=0 && w.at[axis]<w.ends[axis];
}

// How long a camera sees the way of an ember, in seconds, and how large one is, in metres.
constant float STREAK=0.01f, GRAIN=0.001f;
// Something as hot as coals is not quite black.
constant float COALS=0.9f;
// The light of the embers that a ray meets in the group of 8 cells that it is in. Each is a streak at least as wide as the ray, which is `width` wide and so
// much more for each metre, and so much darker as it is larger than it should be. It counts in the group where the ray comes nearest to it.
static float3 embers(device const Volume& v,thread const Wade& w,float end,float3 o,float3 d,float width,float spread) {
 float3 light=0;
 uint link=v.heads.read(uint3(w.at)).x;
 for(uint k=0;link && k<256;k++) {
  uint word=v.flying->links[link-1];
  link=word>>16;
  Ember e=v.flying->each[word&0xffff];
  // Where the ray and the way of the ember are nearest to each other.
  float3 way=e.speed.xyz*STREAK, to=e.at.xyz-0.5f*way-o;
  float a=dot(way,way), b=dot(way,d), far=dot(to,d), c=dot(to,way), flat=a-b*b;
  float s=flat>1e-4f*a ? saturate((b*far-c)/flat) : 0.5f, t=far+s*b;
  if(t<w.t || t>=end) continue;
  float wide=max(GRAIN,0.7f*(width+spread*t)), off=length(to+s*way-t*d);
  if(off>=wide) continue;
  // Seen straight along its way it is a ball. All of it together shines as much however fast it goes.
  float length=sqrt(max(flat,0.f)), edge=1-off*off/(wide*wide);
  light+=glowing(1000*e.at.w)*(1.5f*edge*GRAIN*GRAIN/(wide*(8*length/(3*M_PI_F)+wide)));
 }
 return COALS*v.flame.x*light;
}

static float chance(thread uint& seed) { return -log(max(1-random(seed),1e-7f)); }

// Where light that goes along a ray meets a grain, by chance: the volume and the place, or -1 when it gets through. Grains that are not
// there make up for the smoke being thinner than the most of its group, so the steps need no size (delta tracking).
static int meets(device const Volume* volumes,uint count,float3 o,float3 d,float far,thread uint& seed,thread float& where) {
 int found=-1;
 where=far;
 for(uint i=0;i<count;i++) {
  device const Volume& v=volumes[i];
  Wade w;
  if(!wade(w,v,o,d,where)) continue;
  float depth=chance(seed);
  bool met=false;
  do {
   float k=v.most.read(uint3(w.at)).x*v.look.w, end=leaves(w), t=w.t;
   while(k>0 && t<end) {
    if((end-t)*k<=depth) { depth-=(end-t)*k; break; }
    t+=depth/k;
    depth=chance(seed);
    if(random(seed)*k<dense(v,w.p+w.e*t)*v.look.w) { met=true; where=t; break; }
   }
  } while(!met && onward(w));
  if(met) found=int(i);
 }
 return found;
}
// How much light gets through on a way, right on average (ratio tracking).
static float passes(device const Volume* volumes,uint count,float3 o,float3 d,float far,thread uint& seed) {
 float left=1;
 for(uint i=0;i<count;i++) {
  device const Volume& v=volumes[i];
  Wade w;
  if(!wade(w,v,o,d,far)) continue;
  float depth=chance(seed);
  do {
   float k=v.most.read(uint3(w.at)).x*v.look.w, end=leaves(w), t=w.t;
   while(k>0 && t<end) {
    if((end-t)*k<=depth) { depth-=(end-t)*k; break; }
    t+=depth/k;
    depth=chance(seed);
    left*=max(1-dense(v,w.p+w.e*t)*v.look.w/k,0.f);
    if(left<0.1f) { if(random(seed)<0.5f) return 0; left*=2; }
   }
  } while(onward(w));
 }
 return left;
}

// The light of all flames and embers on a ray, and how much of what is behind them they let through. Steps are as long as `stride` cells. Embers are seen only by
// rays that are `wide` wide for each metre, or not at all with 0. With `pdf`, light that
// is also found by picking a flame (see `flare`) counts only as much as this way is the better one to find it; -1 is for a way that is the only one. Not at all
// where a flame is picked more often than `most`.
constant float FLARE=8;
static float picked(device const Volume& v,float3 p);
static float3 flames(device const Volume* volumes,uint count,float3 o,float3 d,float far,float stride,float wide,float pdf,float most,thread uint& seed,thread float& left) {
 float3 light=0;
 left=1;
 for(uint i=0;i<count;i++) {
  device const Volume& v=volumes[i];
  Wade w;
  if(v.flame.w<=0 || !wade(w,v,o,d,far)) continue;
  float cell=1/v.box.w;
  do {
   float room=leaves(w)-w.t;
   if(room<=0) continue;
   if(v.flame.z>0 && wide>0) light+=left*embers(v,w,w.t+room,o,d,0,wide);
   if(v.most.read(uint3(w.at)).y<=0) continue;
   float n=ceil(room/(stride*cell)), step=room/n, by=random(seed);
   for(float k=0;k<n;k++) {
    float t=w.t+(k+by)*step;
    float3 p=w.p+w.e*t;
    Flame f=flame(v,p);
    float much=left*step*escapes(f.dark*step);
    if(pdf>=0) { float side=max(t*t*FLARE*cell,1e-9f), a=pdf/side, b=picked(v,p); much*=b*side>most ? 0 : a/max(a+b,1e-12f); }
    light+=much*f.light;
    left*=exp(-f.dark*step);
   }
  } while(onward(w));
 }
 return light;
}
// How much light flames let through on a way.
static float soots(device const Volume* volumes,uint count,float3 o,float3 d,float far,thread uint& seed) {
 float sum=0;
 for(uint i=0;i<count;i++) {
  device const Volume& v=volumes[i];
  Wade w;
  if(v.flame.w<=0 || !wade(w,v,o,d,far)) continue;
  do {
   float room=leaves(w)-w.t;
   if(room<=0 || v.most.read(uint3(w.at)).y<=0) continue;
   float n=ceil(room*v.box.w/2), step=room/n, by=random(seed);
   for(float k=0;k<n;k++) sum+=step*flame(v,w.p+w.e*(w.t+(k+by)*step)).dark;
  } while(onward(w));
 }
 return exp(-sum);
}

// How the brightness of a volume's flames is shared out: `flares` has first that of all of it and that of all volumes together, then for each block that
// of it and of those before it, then for each group of 8 cells that of it and of those before it in its block. After these come `OUT` numbers for each
// group: the light that it sends out in each direction, and from the fifth on along x, y and z how much light gets through it, how much with its smoke, and
// how much of its own gets out of it, and how much with its smoke. Then `OUT` more: the light that gets out of all flames, and from the fifth on how much
// that is on each of the six ways out, and how much of it gets out of the smoke as well.
constant uint OUT=16;
struct Shares { uint3 blocks; uint many,block,group; };
static Shares sharesOf(device const Volume& v,uint3 g) {
 uint3 n=v.cells.xyz/32, b=g/4, c=g%4;
 return {n,n.x*n.y*n.z,b.x+n.x*(b.y+n.y*b.z),c.x+4*(c.y+4*c.z)};
}
// How likely `flare` picks a place, for each cubic metre there.
static float picked(device const Volume& v,float3 p) {
 int3 g=int3(floor(p/8));
 if(any(g<0) || any(g>=int3(v.cells.xyz/8))) return 0;
 Shares s=sharesOf(v,uint3(g));
 uint k=2+s.many+64*s.block+s.group;
 float side=8/v.box.w, mine=v.flares[k]-(s.group ? v.flares[k-1] : 0.f);
 return mine/max(v.flares[1]*side*side*side,1e-20f);
}
// Picks a place in the flames, more often where they are brighter: the way there, how far it is, how likely it was for each cubic metre, and the light
// that it sends here, less what flames on the way keep. False when there is none.
struct Flare { float3 to,light; float far,chance,room; };
static bool flare(device const Volume* volumes,uint count,float3 from,thread uint& seed,thread Flare& f) {
 uint i=0;
 for(float u=random(seed);i<count;i++) {
  if(volumes[i].flame.w<=0) continue;
  float share=volumes[i].flares[0]/max(volumes[i].flares[1],1e-20f);
  if(u<share) break;
  u-=share;
 }
 if(i==count) return false;
 device const Volume& v=volumes[i];
 Shares s=sharesOf(v,uint3(0));
 uint low=0, high=s.many-1;
 float much=random(seed)*v.flares[0];
 while(low<high) { uint mid=(low+high)/2; if(v.flares[2+mid]>much) high=mid; else low=mid+1; }
 uint block=low, first=2+s.many+64*block;
 much=random(seed)*v.flares[first+63];
 low=0; high=63;
 while(low<high) { uint mid=(low+high)/2; if(v.flares[first+mid]>much) high=mid; else low=mid+1; }
 uint3 b=uint3(block%s.blocks.x,block/s.blocks.x%s.blocks.y,block/(s.blocks.x*s.blocks.y)), c=uint3(low%4,low/4%4,low/16);
 float3 p=float3(32*b+8*c)+8*float3(random(seed),random(seed),random(seed));
 f.chance=picked(v,p);
 Flame here=flame(v,p);
 if(f.chance<=0 || max3(here.light.x,here.light.y,here.light.z)<=0) return false;
 float3 way=v.box.xyz+p/v.box.w-from;
 f.far=max(length(way),1e-4f);
 f.to=way/f.far;
 f.room=FLARE/v.box.w;
 f.light=here.light*soots(volumes,count,from,f.to,f.far,seed)/(f.chance*f.far*f.far);
 return true;
}
// How likely a picked place is for each piece of all sides of size 1.
static float often(thread const Flare& f) { return f.chance*max(f.far*f.far*f.room,1e-9f); }
// How much light from a picked place counts where it could be found by going that way too, with the chance `pdf`: what `flames` leaves out.
static float counts(thread const Flare& f,float pdf) { return f.chance/max(pdf/max(f.far*f.far*f.room,1e-9f)+f.chance,1e-12f); }

// What the viewport sees of smoke on a ray: its light, and how much gets through of what is behind it.
struct Cloud { float3 light; float left; };
static void crosses(device const Volume& v,float3 o,float3 d,float far,float width,float spread,thread Cloud& c) {
 Wade w;
 if(!wade(w,v,o,d,far)) return;
 float3 whole=1/float3(v.cells.xyz);
 do {
  float end=leaves(w), room=end-w.t;
  if(room<=0) continue;
  if(BURNING && v.flame.z>0) c.light+=c.left*embers(v,w,end,o,d,width,spread);
  float2 most=v.most.read(uint3(w.at)).xy;
  bool burns=BURNING && v.flame.w>0 && most.y>0;
  if(most.x<=0 && !burns) continue;
  // A flame can be as thin as a cell.
  float n=ceil(room/max((burns ? 0.5f : 1.f)/v.box.w,width+spread*w.t)), step=room/n;
  for(float i=0.5f;i<n;i++) {
   float3 p=w.p+w.e*(w.t+i*step);
   if(burns) {
    Flame f=flame(v,p);
    float k=most.x>0 ? dense(v,p)*v.look.w : 0;
    float3 light=f.light;
    if(k>0) light+=k*v.look.xyz*v.lit.sample(BRICKS,p*whole,level(0)).xyz;
    c.light+=c.left*step*escapes((k+f.dark)*step)*light;
    c.left*=exp(-(k+f.dark)*step);
    continue;
   }
   float k=dense(v,p)*v.look.w;
   if(k<=0) continue;
   float kept=exp(-k*step);
   c.light+=c.left*(1-kept)*v.look.xyz*v.lit.sample(BRICKS,p*whole,level(0)).xyz;
   c.left*=kept;
  }
  if(c.left<0.002f) { c.left=0; return; }
 } while(onward(w));
}
// All of them, the nearest first.
static Cloud crosses(device const Volume* volumes,uint count,float3 o,float3 d,float far,float width,float spread) {
 Cloud c={float3(0),1};
 uint done=0;
 for(uint k=0;k<count;k++) {
  float nearest=INFINITY;
  uint next=count;
  for(uint i=0;i<count;i++) {
   if(done>>i&1) continue;
   float3 inv=over(d), a=(volumes[i].box.xyz-o)*inv, b=a+float3(volumes[i].cells.xyz)/volumes[i].box.w*inv, lo=min(a,b);
   float t=max3(lo.x,lo.y,lo.z);
   if(next==count || t<nearest) { nearest=t; next=i; }
  }
  done|=1u<<next;
  crosses(volumes[next],o,d,far,width,spread,c);
  if(c.left<=0) break;
 }
 return c;
}
// How much light gets through on a way, as the viewport works it out: in texels as large as its steps. These are even, or with `grows` (how
// many texels the first is) ever longer, for a way that begins in the smoke. How much there is
// of the volume `own` is told apart, in `mine`: the light of flames in smoke of their own gets out in other ways too.
static float veil(device const Volume* volumes,uint count,float3 o,float3 d,float far,float grows,uint own,thread float& mine) {
 float sum=0;
 mine=0;
 for(uint i=0;i<count;i++) {
  device const Volume& v=volumes[i];
  Wade w;
  if(!wade(w,v,o,d,far)) continue;
  float texel=float(v.cells.w)/v.box.w, step=grows>0 ? grows*texel : max(1.5f*texel,(w.far-w.t)/20);
  float3 whole=1/float3(v.cells.xyz);
  float before=sum;
  for(float t=w.t;t<w.far;) {
   // The last step is as much shorter as there is less way left, so that nothing jumps where the number of steps does.
   float part=min(step,w.far-t);
   sum+=part*v.thin.sample(AROUND,(w.p+w.e*(t+0.5f*part))*whole,level(log2(max(step/texel,1.f)))).x;
   t+=part;
   if(grows>0) step*=1.3f;
  }
  if(i==own) { mine=sum-before; sum=before; }
 }
 return exp(-sum);
}
static float veil(device const Volume* volumes,uint count,float3 o,float3 d,float far,float grows=0) {
 float mine;
 return veil(volumes,count,o,d,far,grows,~0u,mine);
}
// How far hot air turns a ray from its way, in radians, on average `where` metres from its start. Light goes a little faster where air is thinner, so it turns
// towards the colder side.
static float3 bends(device const Volume* volumes,uint count,float3 o,float3 d,float far,thread float& where) {
 float3 turn=0;
 float weight=0, sum=0;
 for(uint i=0;i<count;i++) {
  device const Volume& v=volumes[i];
  Wade w;
  if(v.ember.w<=0 || !wade(w,v,o,d,far)) continue;
  float3 whole=1/float3(v.cells.xyz), texel=4*whole;
  float n=ceil((w.far-w.t)*v.box.w/4), step=(w.far-w.t)/n;
  for(float k=0.5f;k<n;k++) {
   float t=w.t+k*step;
   float3 p=(w.p+w.e*t)*whole;
   if(v.warm.sample(AROUND,p,level(0)).w<=0) continue;
   float3 rise;
   for(uint a=0;a<3;a++) { float3 by=0; by[a]=texel[a]; rise[a]=v.warm.sample(AROUND,p+by,level(0)).w-v.warm.sample(AROUND,p-by,level(0)).w; }
   float3 part=-(rise-d*dot(rise,d))*(v.ember.w*step*v.box.w/8);
   float much=length(part);
   turn+=part;
   weight+=much;
   sum+=much*t;
  }
 }
 where=weight>0 ? sum/weight : 0;
 return turn;
}
}
