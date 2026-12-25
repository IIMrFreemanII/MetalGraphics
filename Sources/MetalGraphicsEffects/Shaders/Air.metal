#include <metal_stdlib>
using namespace metal;
// Air that carries smoke: `AirSolver` runs these, and docs/Effects.md says how they go together.
//
// The air is worked out in blocks of 32 cells a side. Its speed lies on the faces of the cells: x of a cell is the speed through its
// low side along x. It is kept without the wind, in m/s, so that a place that is not worked out reads as 0 and means air that goes with
// the wind. Of the smoke of a cell, x is its warmth, y grams of soot in a cubic metre, z of fuel gas, and w of fuel that has burnt.
//
// Warmth is the heat that a cubic metre holds more than the air around, over what a cubic metre of that air takes for each kelvin. Mildly warm
// air is as many kelvins warmer. Hot gas is thin and holds less, so its temperature comes from `hotter`.
namespace air {
constant int BLOCK=32;
typedef texture3d<float,access::sample> In;
typedef texture3d<half,access::write> Out;
typedef texture3d<float,access::read_write> Both;

struct Step {
  float4 box;    // the lowest corner, and the side of a cell in w
  int4 cells;    // of the box, and which of its sides are closed, as in AirSides
  float4 wind;   // and the length of the step in w
  float4 push;   // turbulence in m/s², 1 / its size, swirl, and the time
  float4 keep;   // what is left of heat and of smoke after a step, the speed below which air counts as still, and the same for smoke
  uint4 count;   // of the steps so far, and over how many cells smoke is shown thinner before an open side
  float4 fuel;   // what a gram of it gives: warmth to a cubic metre, grams of oxygen it takes, grams of soot, and megawatts when it burns in a step
  float4 fire;   // how much of the fuel burns in a step in still air, above how many kelvins, what is left of the warmth, and how hot its flame gets at
                 // most, 0 without fire
  float4 glow;   // the warmth that gas of 1000 kelvins radiates in a step, and the grams of glowing soot for each megawatt that burns
};
// `at` is the lowest cell and the place in the pressure. `of` is the place among those with weights or -1, then a bit for each obstacle
// and for each source that is near.
struct Block { int4 at; int4 of; };
struct Solid { float4 place,turn,size,speed,spin; };  // the kind in place.w: 0 ball, 1 box, 2 capsule, 3 cylinder; its reach in size.w
struct Source { Solid shape; float4 gives,burns; };   // soot and warmth of a step where it is full, and how uneven; fuel of a step, and whether it is lit
// For each place in the pressure: its 27 neighbours, itself among them, then where its weights are.
constant uint OPEN=0xffffffff, HELD=1u<<28, PLACE=HELD-1;
struct Near { uint of[27]; int weights; };

constexpr sampler LINEAR(filter::linear,address::clamp_to_zero,coord::normalized);
constexpr sampler NOISE(filter::linear,address::repeat,coord::normalized);

// Where a closed side keeps a place from going beyond the middle of the last cell.
struct Room { float3 low,high,texel; };
static uint3 sizeOf(In t) { return uint3(t.get_width(),t.get_height(),t.get_depth()); }
static Room room(constant Step& u,In t) {
  int s=u.cells.w;
  return {select(float3(-1e6),float3(0.5f),bool3(s&1,s&4,s&16)),select(float3(1e6),float3(u.cells.xyz)-0.5f,bool3(s&2,s&8,s&32)),1/float3(sizeOf(t))};
}
// The speed along one axis at `p`, in cells from the corner of the box.
static float along(In v,Room r,float3 p,int a) {
  float3 q=clamp(p,r.low,r.high);
  q[a]=p[a]+0.5f;
  return v.sample(LINEAR,q*r.texel)[a];
}
static float3 speed(In v,Room r,float3 p) { return float3(along(v,r,p,0),along(v,r,p,1),along(v,r,p,2)); }
// Where the air at `p` was, `time` steps earlier.
static float3 back(In v,Room r,float3 p,float time,constant Step& u) {
  float k=time*u.wind.w/u.box.w;
  float3 there=p-0.5f*k*(speed(v,r,p)+u.wind.xyz);
  return clamp(p-k*(speed(v,r,there)+u.wind.xyz),r.low-0.5f,r.high+0.5f);
}

// The textures keep 11 bits of a number, and a write to one cuts off the rest. That would wear down everything that moves, step by step, and a small
// change would never get through. So a number goes up or down by chance, more often to the nearer side, and comes out right on average. Chance is the
// same each time.
static uint mixed(uint3 p) { uint h=p.x*0x9E3779B1u^p.y*0x85EBCA77u^p.z*0xC2B2AE3Du; h^=h>>15; h*=0x2C1B3C6Du; h^=h>>12; h*=0x297A2D39u; return h^(h>>15); }
static half4 kept(float4 x,int3 at,uint pass,constant Step& u) {
  uint h=mixed(uint3(at)+uint3(0,0,4096*(pass+8*(u.count.x&1023))));
  float4 chance=(float4((uint4(h)>>uint4(0,8,16,24))&255)+0.5f)/256-0.5f;
  // One step of the last of the bits.
  float4 bit=as_type<float4>(as_type<uint4>(x)&0x7f800000u)*0x1p-10f;
  return half4(x+chance*bit);
}

// Kelvins, and grams in a cubic metre, of the air around.
constant float AROUND=293, AIR=1204;
// Hot gas takes more heat for each kelvin: this part more for each kelvin that it is hotter.
constant float MORE=1.3e-4f;
// How many kelvins gas is hotter than the air around, from its warmth.
static float hotter(float x) {
  x=max(x,0.f);
  float b=AROUND-x;
  return 2*x*AROUND/(b+sqrt(b*b+4*AROUND*AROUND*MORE*x));
}
// With fire, `props` has for each cell: how much its gas swells in the step, the megawatts that burn in a cubic metre, how much lighter than the
// air around it is as a part of 1, and its temperature in kelvins.
static float lighterOn(In props,int3 at,int a,constant Step& u) {
  int3 to=at;
  to[a]=max(at[a]-1,0);
  float d=props.read(uint3(at)).z;
  return 0.5f*(d+(at[a]>=u.cells[a] ? 0 : props.read(uint3(to)).z));
}

#define EVERY device const Block* blocks [[buffer(1)]],constant Step& u [[buffer(0)]],uint3 g [[thread_position_in_grid]]
static int3 cellOf(device const Block* blocks,uint3 g) { return blocks[g.z/BLOCK].at.xyz+int3(g.x,g.y,g.z%BLOCK); }

kernel void clear(Out a [[texture(0)]],Out b [[texture(1)]],Out c [[texture(2)]],Out d [[texture(3)]],Out e [[texture(4)]],
  device const Block* blocks [[buffer(1)]],uint3 g [[thread_position_in_grid]]) {
  uint3 at=uint3(cellOf(blocks,g));
  half4 n=0;
  a.write(n,at); b.write(n,at); c.write(n,at); d.write(n,at); e.write(n,at);
}

// How far `p` is outside of a shape, in metres. Below 0 inside.
static float3 turned(float4 q,float3 v) { return v+2*cross(q.xyz,cross(q.xyz,v)+q.w*v); }
static float outside(Solid s,float3 p) {
  float3 q=turned(float4(-s.turn.xyz,s.turn.w),p-s.place.xyz);
  if(s.place.w==0) return length(q)-s.size.x;
  if(s.place.w==1) { float3 d=abs(q)-s.size.xyz; return length(max(d,0.f))+min(max3(d.x,d.y,d.z),0.f); }
  if(s.place.w==2) { q.y-=clamp(q.y,-s.size.y,s.size.y); return length(q)-s.size.x; }
  float2 d=float2(length(q.xz)-s.size.x,abs(q.y)-s.size.y);
  return length(max(d,0.f))+min(max(d.x,d.y),0.f);
}
// How far the nearest obstacle is from a place, and how fast it goes there, seen from the wind.
struct Met { float away; float3 speed; };
static Met meet(device const Solid* solids,uint bits,float3 p,constant Step& u) {
  Met m={INFINITY,0};
  for(;bits;bits&=bits-1) {
    Solid s=solids[ctz(bits)];
    float d=outside(s,p);
    if(d<m.away) m={d,s.speed.xyz+cross(s.spin.xyz,p-s.place.xyz)-u.wind.xyz};
  }
  return m;
}
static float3 placeOf(int3 at,float3 within,constant Step& u) { return u.box.xyz+u.box.w*(float3(at)+within); }
static float3 onSide(int a,float k) { float3 in=0.5f; in[a]=k; return in; }

constant float MIXES=0.1f, BURNS=1.6f, STIRS=43;
// The speed moves along with itself: each cell takes what was where its air comes from. Going forward again from there shows the error of
// that, and half of it is taken off (MacCormack), as long as the result stays within what the cells around that place had. What moves is
// `q`, which has the push of the pressure once more: `letGo` says why.
kernel void carrySpeed(In v [[texture(0)]],In q [[texture(1)]],Out o [[texture(2)]],EVERY) {
  int3 at=cellOf(blocks,g);
  Room r=room(u,v);
  float4 n=0;
  for(int a=0;a<3;a++) {
    float3 p=float3(at)+0.5f;
    p[a]-=0.5f;
    n[a]=along(q,r,back(v,r,p,1,u),a);
  }
  o.write(kept(n,at,0,u),uint3(at));
}
// How much of a cell the eddies that are smaller than it mix with each of its neighbours in a step. How strong they are shows in how much the speed
// changes from cell to cell (Deardorff's model, as fire researchers use it in the Fire Dynamics Simulator). BURNS says how fast they mix fuel with air,
// and STIRS how much they push larger ones.
static float3 inside(In v,int3 at,constant Step& u) {
  at=clamp(at,0,u.cells.xyz-1);
  float3 low=v.read(uint3(at)).xyz, high=low;
  for(int a=0;a<3;a++) { int3 on=at; on[a]++; if(on[a]<u.cells[a]) high[a]=v.read(uint3(on))[a]; else if((u.cells.w>>(2*a+1))&1) high[a]=0; }
  return 0.5f*(low+high);
}
static float mixes(In v,int3 at,constant Step& u) {
  float3 mid=inside(v,at,u), off=0;
  for(int a=0;a<3;a++) {
    int3 d=0;
    d[a]=1;
    off[a]=0.5f*mid[a]-0.25f*(inside(v,at-d,u)[a]+inside(v,at+d,u)[a]);
  }
  return min(MIXES*length(off)*0.7071f*u.wind.w/u.box.w,0.08f);
}
kernel void settleSpeed(In v [[texture(0)]],In q [[texture(1)]],In once [[texture(2)]],Out o [[texture(3)]],device const Solid* solids [[buffer(2)]],EVERY) {
  int3 at=cellOf(blocks,g), most=int3(sizeOf(v))-1;
  Room r=room(u,v);
  float4 n=0;
  float3 was=q.read(uint3(at)).xyz, now=once.read(uint3(at)).xyz;
  for(int a=0;a<3;a++) {
    float3 p=float3(at)+0.5f;
    p[a]-=0.5f;
    float better=now[a]+0.5f*(was[a]-along(once,r,back(v,r,p,-1,u),a));
    float3 there=back(v,r,p,1,u), from=clamp(there,r.low,r.high);
    from[a]=there[a]+0.5f;
    int3 i=int3(floor(from-0.5f));
    float low=INFINITY, high=-INFINITY;
    for(int k=0;k<8;k++) { float x=q.read(uint3(clamp(i+int3(k&1,(k>>1)&1,k>>2),0,most)))[a]; low=min(low,x); high=max(high,x); }
    n[a]=better<low || better>high ? (u.fire.w>0 ? clamp(better,low,high) : now[a]) : better;
  }
  // Nothing mixes into an object.
  uint near=blocks[g.z/BLOCK].of.y;
  if(u.fire.w>0 && !(near && meet(solids,near,placeOf(at,0.5f,u),u).away<0)) n.w=mixes(v,at,u);
  o.write(kept(n,at,1,u),uint3(at));
}

// Smoke and heat go from cell to cell through the faces between them, one direction after the other. What leaves one comes into the next, so none
// is made or lost. Along one direction alone air is squeezed, so each pass also follows how much room the air of a cell takes.
struct Way { int axis, turn, last; };
// The speed through the low and the high sides of a cell, in cells for each step.
static void sides(In v,int3 at,constant Step& u,thread float3& low,thread float3& high) {
  low=v.read(uint3(at)).xyz;
  int c=u.cells.w, open=-1;
  float left=0;
  for(int a=0;a<3;a++) {
    int3 on=at;
    on[a]++;
    high[a]=low[a];
    if(on[a]<u.cells[a]) high[a]=v.read(uint3(on))[a];
    else if((c>>(2*a+1))&1) high[a]=0;
    else open=a;
    left+=low[a]-high[a];
  }
  // Through an open side goes what is left over.
  if(open>=0) high[open]+=left;
  float k=u.wind.w/u.box.w;
  low=(low+u.wind.xyz)*k;
  high=(high+u.wind.xyz)*k;
}
static float4 smokeAt(In s,int3 at,int a,int k,constant Step& u) {
  at[a]+=k;
  return at[a]<0 || at[a]>=u.cells[a] ? 0 : s.read(uint3(at));
}
// How much room the air of a cell takes before a pass, squeezed or stretched by those before it, in cells.
static float roomOf(float3 low,float3 high,constant Way& w) {
  float room=1;
  for(int i=0;i<w.turn;i++) { int k=w.last==0 ? i : 2-i; room=max(room+low[k]-high[k],0.1f); }
  return room;
}
// What comes through the low side of the cell that lies `k` further along, when so much goes through it. `room` is that of the cell itself.
static float4 through(In v,In s,int3 at,int k,float much,float room,constant Way& w,constant Step& u) {
  int a=w.axis, way=much>0 ? -1 : 1, l=much>0 ? k-1 : k;
  float left=min(abs(much),7.9f), sign=much>0 ? 1 : -1;
  float4 x=0;
  for(int i=0;i<10 && left>0;i++,l+=way) {
    int3 there=at;
    there[a]+=l;
    if(there[a]<0 || there[a]>=u.cells[a]) break;
    if(l!=0 && w.turn>0) {
      float3 low, high;
      sides(v,there,u,low,high);
      room=roomOf(low,high,w);
    }
    float4 mid=s.read(uint3(there));
    if(left>=room) { x+=room*mid; left-=room; continue; }
    // Of the last cell a part, and more or less of it as its neighbours say, but never so that there would be a new peak.
    float part=left/room;
    float4 to=smokeAt(s,at,a,l-way,u)-mid, from=mid-smokeAt(s,at,a,l+way,u);
    float4 steep=select(0.f,metal::sign(to)*min(min(2*abs(to),2*abs(from)),0.5f*abs(to+from)),to*from>0);
    x+=left*(mid+0.5f*(1-part)*steep);
    break;
  }
  return sign*x;
}
kernel void carrySmoke(In v [[texture(0)]],In s [[texture(1)]],Out o [[texture(2)]],In eddies [[texture(3)]],constant Way& w [[buffer(7)]],EVERY) {
  int3 at=cellOf(blocks,g);
  float3 low, high;
  sides(v,at,u,low,high);
  int a=w.axis;
  float room=roomOf(low,high,w), after=room+low[a]-high[a];
  float4 x=s.read(uint3(at))*room+through(v,s,at,0,low[a],room,w,u)-through(v,s,at,1,high[a],room,w,u);
  if(u.fire.w>0) {
    // Heat and gas mix twice as fast as speed does.
    float4 mid=s.read(uint3(at));
    float mine=eddies.read(uint3(at)).w;
    for(int k=-1;k<2;k+=2) {
      int3 to=at;
      to[a]+=k;
      if(to[a]>=0 && to[a]<u.cells[a]) x+=2*min(mine,eddies.read(uint3(to)).w)*(s.read(uint3(to))-mid);
    }
  }
  if(w.turn<2) x/=max(after,0.1f);
  else {
    // At an open side as much air may come in as goes out only elsewhere.
    int c=u.cells.w;
    if(any((at==0 && !bool3(c&1,c&4,c&16)) || (at==u.cells.xyz-1 && !bool3(c&2,c&8,c&32)))) x/=max(after,1.f);
    x.xy*=u.keep.xy;
  }
  o.write(kept(x,at,2+w.turn,u),uint3(at));
}

// How much of a source is in the cell at `p`.
static float part(Source f,float3 p,texture3d<float> noise,constant Step& u) {
  float in=saturate(0.5f-outside(f.shape,p)/u.box.w);
  if(in>0 && f.gives.z>0) {
    // Puffs about a third as large as the source, that go by in about a second. What one side gives more, the other gives less, for every
    // shape is the same on both sides of its middle: all of it gives what it should at any time.
    float3 q=(p-f.shape.place.xyz)/f.shape.size.w, slow=u.push.w*float3(0.011f,0.031f,-0.017f), quick=u.push.w*float3(0.05f,0.083f,0.031f);
    float n=noise.sample(NOISE,slow+q*0.09f).x-noise.sample(NOISE,slow-q*0.09f).x+0.5f*(noise.sample(NOISE,q*0.2f-quick).y-noise.sample(NOISE,-q*0.2f-quick).y);
    in*=1+f.gives.z*clamp(2.1f*n,-1.f,1.f);
  }
  return in;
}
// Smoke and heat come in, and what an object covers goes.
kernel void feed(Both s [[texture(0)]],texture3d<float> noise [[texture(1)]],device const Solid* solids [[buffer(2)]],device const Source* sources [[buffer(3)]],EVERY) {
  Block b=blocks[g.z/BLOCK];
  if(b.of.y==0 && b.of.z==0) return;
  int3 at=cellOf(blocks,g);
  float3 p=placeOf(at,0.5f,u);
  float4 x=s.read(uint3(at));
  for(uint bits=b.of.z;bits;bits&=bits-1) {
    Source f=sources[ctz(bits)];
    float in=part(f,p,noise,u);
    if(in>0) x.xy+=in*f.gives.yx;
  }
  if(b.of.y && meet(solids,b.of.y,p,u).away<0) x=0;
  s.write(float4(kept(x,at,5,u)),uint3(at));
}
// How much more light gas of so many kelvins gives off than the air around takes back, over what it would give off at 1000 kelvins.
static float glows(float kelvins) {
  float k=kelvins/1000;
  return max(k*k*k*k-0.0074f,0.f);
}
// The same with fire: fuel comes in too, and burns where it is hot enough and there is oxygen left. It burns as fast as eddies smaller than a cell mix
// it with the air. What burns gives heat, and what gets hotter swells. Gas gives heat off as light too, the more by far the hotter it is.
kernel void burn(Both s [[texture(0)]],texture3d<float> noise [[texture(1)]],Out props [[texture(2)]],In eddies [[texture(3)]],device const Solid* solids [[buffer(2)]],
  device const Source* sources [[buffer(3)]],EVERY) {
  Block b=blocks[g.z/BLOCK];
  int3 at=cellOf(blocks,g);
  float3 p=placeOf(at,0.5f,u);
  float4 x=max(s.read(uint3(at)),0.f), in=0;
  bool lit=false;
  for(uint bits=b.of.z;bits;bits&=bits-1) {
    Source f=sources[ctz(bits)];
    float k=part(f,p,noise,u);
    if(k>0) in+=k*float4(f.gives.yx,f.burns.x,0);
    // It keeps alight what is within two cells.
    lit=lit || (f.burns.y>0 && outside(f.shape,p)<2*u.box.w);
  }
  if(b.of.y && meet(solids,b.of.y,p,u).away<0) { s.write(float4(0),uint3(at)); props.write(half4(0,0,0,AROUND),uint3(at)); return; }
  float was=AROUND+hotter(x.x), thin=was/AROUND, left=x.x*u.fire.z-min(u.glow.x*glows(was),0.3f*x.x);
  float burnt=0;
  if(x.z>0 && (lit || was>u.fire.y)) {
    // The oxygen of the air that is in the cell, less what has burnt with it.
    float oxygen=0.232f*max(AIR/thin-x.z-x.w,0.f)-u.fuel.y*x.w;
    burnt=(1-exp(-max(u.fire.x,BURNS/MIXES*eddies.read(uint3(at)).w)))*clamp(oxygen/u.fuel.y,0.f,x.z);
    // Gas that swelled by more than two fifths in a step would leave its cell with more than there is.
    float most=1.4f*was-AROUND, much=most*(1+MORE*most)/thin-left;
    burnt=min(burnt,max(much,0.f)/u.fuel.x);
  }
  x.x=left+in.x+burnt*u.fuel.x;
  x.y+=in.y+burnt*u.fuel.z;
  x.z+=in.z-burnt;
  x.w+=burnt;
  // As hot as the same gas gets when nothing holds it in.
  float full=x.x*thin, now=AROUND+2*full/(1+sqrt(1+4*MORE*full)), swells=now/was-1;
  // Nothing is hotter than the flame. What a cell has beyond that is gas too much, and goes out.
  if(now>u.fire.w) {
    float top=u.fire.w-AROUND;
    swells=max(swells,0.f)+min(x.x*u.fire.w/(AROUND*top*(1+MORE*top))-1,0.4f);
    now=u.fire.w;
  }
  props.write(half4(float4(swells+in.z/AIR,burnt*u.fuel.w,1-AROUND/now,now)),uint3(at));
  s.write(float4(kept(x,at,5,u)),uint3(at));
}

// How much the air turns, at the low edges of a cell. How much in all in w.
kernel void turns(In v [[texture(0)]],Out o [[texture(1)]],EVERY) {
  int3 at=cellOf(blocks,g), low=max(at-1,0);
  float3 a=v.read(uint3(at)).xyz, x=v.read(uint3(low.x,at.y,at.z)).xyz, y=v.read(uint3(at.x,low.y,at.z)).xyz, z=v.read(uint3(at.x,at.y,low.z)).xyz;
  float3 w=float3(a.z-y.z-a.y+z.y,a.x-z.x-a.z+x.z,a.y-x.y-a.x+y.x)/u.box.w;
  o.write(half4(float4(w,length(w))),uint3(at));
}
// Gravity, the pushes of the turbulence, the strengthened eddies, sources that blow, and objects that drag the air along.
kernel void push(In was [[texture(0)]],In s [[texture(1)]],In w [[texture(2)]],texture3d<float> noise [[texture(3)]],Out o [[texture(4)]],
  In props [[texture(5)]],device const Solid* solids [[buffer(2)]],device const Source* sources [[buffer(3)]],EVERY) {
  int3 at=cellOf(blocks,g);
  Block b=blocks[g.z/BLOCK];
  float dt=u.wind.w;
  float4 old=was.read(uint3(at));
  float3 v=old.xyz;
  if(u.fire.w>0) for(int a=0;a<3;a++) for(int k=-1;k<2;k+=2) {
    int3 to=at;
    to[a]+=k;
    if(to[a]<0 || to[a]>=u.cells[a]) continue;
    float4 x=was.read(uint3(to));
    v+=0.5f*(old.w+x.w)*(x.xyz-old.xyz);
  }
  float4 here=s.read(uint3(at)), under=s.read(uint3(at.x,max(at.y-1,0),at.z));
  float warm=max(0.f,0.5f*(here.x+under.x));
  if(u.fire.w>0) { float d=lighterOn(props,at,1,u); v.y+=dt*9.81f*d/(1-d); }
  else v.y+=dt*9.81f*warm/(293+warm);
  if(u.push.x>0) {
    // Only where there is smoke or heat, for elsewhere nobody would see it.
    float in=saturate(max(warm/20,(here.y+under.y)*10));
    if(in>0) {
      float3 p=placeOf(at,0.5f,u)*u.push.y, n=0;
      float rate=u.push.w*0.35f*u.push.y, f=1, h=1;
      for(int i=0;i<3;i++) { n+=h*noise.sample(NOISE,(p*f-rate*f*float3(0.3f,1.3f,-0.4f)+3*i)/8).xyz; f*=2; h*=0.7f; }
      v+=dt*in*u.push.x*n*2.2f;
    }
  }
  if(u.fire.w>0 && old.w>0) {
    // Eddies that are too small for the cells also stir those that are not, ten cells wide. Most in the thin gas of the flame, which they rise with.
    float eddy=old.w*u.box.w/(MIXES*dt), thin=props.read(uint3(at)).z;
    float3 p=(placeOf(at,0.5f,u)-float3(0,2*u.push.w,0))/(10*u.box.w);
    v+=dt*min(STIRS*eddy*eddy/u.box.w,60.f)*thin*thin*2.2f*(noise.sample(NOISE,p/8).xyz+0.7f*noise.sample(NOISE,(2*p+3)/8).xyz);
  }
  if(u.push.z>0) {
    int3 low=max(at-1,0), high=min(at+1,int3(sizeOf(w))-1);
    float3 to=float3(w.read(uint3(high.x,at.y,at.z)).w-w.read(uint3(low.x,at.y,at.z)).w,w.read(uint3(at.x,high.y,at.z)).w-w.read(uint3(at.x,low.y,at.z)).w,
                     w.read(uint3(at.x,at.y,high.z)).w-w.read(uint3(at.x,at.y,low.z)).w);
    float4 mine=w.read(uint3(at));
    v+=dt*u.push.z*u.box.w*cross(to/(length(to)+1e-3f*mine.w+1e-4f),mine.xyz);
  }
  for(uint bits=b.of.z;bits;bits&=bits-1) {
    Source f=sources[ctz(bits)];
    float most=length(f.shape.speed.xyz);
    if(most<=0) continue;
    float3 way=f.shape.speed.xyz/most;
    for(int a=0;a<3;a++) if(way[a]!=0) {
      float m=saturate(0.5f-outside(f.shape,placeOf(at,onSide(a,0),u))/u.box.w);
      // It gets at least so fast along its way, within about a thirtieth of a second.
      v[a]+=(1-exp(-30*dt))*m*way[a]*max(0.f,most-dot(v+u.wind.xyz,way));
    }
  }
  if(b.of.y) for(int a=0;a<3;a++) {
    Met m=meet(solids,b.of.y,placeOf(at,onSide(a,0),u),u);
    v[a]=mix(v[a],m.speed[a],smoothstep(1.5f,0.f,m.away/u.box.w));
  }
  // No air goes through a closed side.
  int c=u.cells.w;
  v=select(v,float3(0),at==0 && bool3(c&1,c&4,c&16));
  o.write(kept(float4(v,0),at,6,u),uint3(at));
}

// How easily air gets through each face of a cell: its low sides, then its high ones. That is the part of it that is free, and with fire how much
// lighter the gas there is, for the same pressure pushes light gas along faster.
kernel void weigh(In props [[texture(0)]],device const Solid* solids [[buffer(2)]],device half4* weights [[buffer(4)]],EVERY) {
  Block b=blocks[g.z/BLOCK];
  if(b.of.x<0) return;
  int3 at=cellOf(blocks,g);
  float3 low=1, high=1;
  if(b.of.y) {
    for(int a=0;a<3;a++) {
      low[a]=0.5f+meet(solids,b.of.y,placeOf(at,onSide(a,0),u),u).away/u.box.w;
      high[a]=0.5f+meet(solids,b.of.y,placeOf(at,onSide(a,1),u),u).away/u.box.w;
    }
    low=select(saturate(low),float3(0),low<0.05f);
    high=select(saturate(high),float3(0),high<0.05f);
  }
  if(u.fire.w>0) for(int a=0;a<3;a++) {
    int3 on=at;
    on[a]++;
    low[a]/=1-lighterOn(props,at,a,u);
    high[a]/=1-lighterOn(props,on,a,u);
  }
  uint i=2*(uint(b.of.x)*BLOCK*BLOCK*BLOCK+g.x+BLOCK*(g.y+BLOCK*(g.z%BLOCK)));
  weights[i]=half4(half3(low),0);
  weights[i+1]=half4(half3(high),0);
}
kernel void weighCoarse(device const half4* fine [[buffer(4)]],device half4* weights [[buffer(5)]],constant uint& m [[buffer(7)]],uint3 g [[thread_position_in_grid]]) {
  uint n=2*m, block=g.z/m, z=g.z%m;
  float3 low=0, high=0;
  for(uint k=0;k<8;k++) {
    uint3 c=2*uint3(g.xy,z)+uint3(k&1,(k>>1)&1,k>>2);
    uint i=2*(block*n*n*n+c.x+n*(c.y+n*c.z));
    bool3 up=bool3(k&1,k&2,k&4);
    low+=select(float3(fine[i].xyz),float3(0),up);
    high+=select(float3(0),float3(fine[i+1].xyz),up);
  }
  uint i=2*(block*m*m*m+g.x+m*(g.y+m*z));
  weights[i]=half4(half3(low/4),0);
  weights[i+1]=half4(half3(high/4),0);
}

// The pressure. It lies block by block, each with 32 cells a side, and for the coarser ones of the multigrid with 16, 8, 4, 2 and 1.
// Beyond an open side it is what the last cell has, but the other way round, so that it is 0 on the side itself at every size of the cells.
struct Free { float3 low, high; };
static Free freeOf(int place,device const half4* weights,uint local,uint m) {
  if(place<0) return {float3(1),float3(1)};
  uint i=2*(uint(place)*m*m*m+local);
  return {float3(weights[i].xyz),float3(weights[i+1].xyz)};
}
constant int NEXT[3]={1,3,9};
// The pressures around a cell added up, and by how much its own counts.
static float around(device const float* p,device const Near& near,uint slot,int3 c,int m,Free f,thread float& own) {
  int local=c.x+m*(c.y+m*c.z), first=int(slot)*m*m*m;
  int3 to=int3(1,m,m*m);
  float sum=0;
  own=0;
  for(int a=0;a<3;a++) {
    if(c[a]>0) { sum+=f.low[a]*p[first+local-to[a]]; own+=f.low[a]; }
    else {
      uint e=near.of[13-NEXT[a]];
      if(e==OPEN) own+=2*f.low[a];
      else if(e<HELD) { sum+=f.low[a]*p[int(e)*m*m*m+local+(m-1)*to[a]]; own+=f.low[a]; }
    }
    if(c[a]+1<m) { sum+=f.high[a]*p[first+local+to[a]]; own+=f.high[a]; }
    else {
      uint e=near.of[13+NEXT[a]];
      if(e==OPEN) own+=2*f.high[a];
      else if(e<HELD) { sum+=f.high[a]*p[int(e)*m*m*m+local-(m-1)*to[a]]; own+=f.high[a]; }
    }
  }
  return sum;
}
// How much more air comes into a cell than leaves it.
kernel void squeezed(In v [[texture(0)]],In props [[texture(1)]],device const Solid* solids [[buffer(2)]],device const Near* near [[buffer(3)]],device const half4* weights [[buffer(4)]],
  device float* b [[buffer(6)]],EVERY) {
  Block k=blocks[g.z/BLOCK];
  int3 c=int3(g.x,g.y,g.z%BLOCK), at=k.at.xyz+c;
  uint slot=k.at.w;
  float3 low=v.read(uint3(at)).xyz, high;
  uint local=c.x+BLOCK*(c.y+BLOCK*c.z);
  for(int a=0;a<3;a++) {
    uint e=c[a]+1<BLOCK ? 0 : near[slot].of[13+NEXT[a]];
    // The speed through an open high side is kept nowhere, since the cell beyond is not worked out. Just what comes in goes out there.
    if(e==OPEN) { b[slot*BLOCK*BLOCK*BLOCK+local]=0; return; }
    int3 on=at;
    on[a]++;
    high[a]=e>=HELD ? 0 : v.read(uint3(on))[a];
  }
  if(k.of.y) {
    Free f=freeOf(k.of.x,weights,local,BLOCK);
    if(u.fire.w>0) for(int a=0;a<3;a++) {
      int3 on=at;
      on[a]++;
      f.low[a]*=1-lighterOn(props,at,a,u);
      f.high[a]*=1-lighterOn(props,on,a,u);
    }
    for(int a=0;a<3;a++) {
      if(f.low[a]<1) low[a]=mix(meet(solids,k.of.y,placeOf(at,onSide(a,0),u),u).speed[a],low[a],f.low[a]);
      if(f.high[a]<1) high[a]=mix(meet(solids,k.of.y,placeOf(at,onSide(a,1),u),u).speed[a],high[a],f.high[a]);
    }
  }
  float3 d=low-high;
  // Gas that swells needs that much more room.
  float swells=u.fire.w>0 ? props.read(uint3(at)).x*u.box.w/u.wind.w : 0;
  b[slot*BLOCK*BLOCK*BLOCK+local]=d.x+d.y+d.z+swells;
}
struct Level { uint m,turn,count; };
#define LEVEL device const Near* near [[buffer(3)]],device const half4* weights [[buffer(4)]],device const Block* blocks [[buffer(1)]],constant Level& l [[buffer(7)]]
// Every other cell, then the rest, a little further than their neighbours ask for.
kernel void relax(device float* p [[buffer(5)]],device const float* b [[buffer(6)]],LEVEL,uint3 g [[thread_position_in_grid]]) {
  uint m=l.m, slot=blocks[g.z/m].at.w, z=g.z%m;
  int3 c=int3(2*g.x+((g.y+z+l.turn)&1),g.y,z);
  uint local=c.x+m*(c.y+m*c.z), i=slot*m*m*m+local;
  float own, sum=around(p,near[slot],slot,c,m,freeOf(near[slot].weights,weights,local,m),own);
  if(own>0) p[i]+=1.1f*((b[i]+sum)/own-p[i]);
}
// What is still wrong, for the cells twice as large, which start from nothing.
kernel void coarsen(device const float* p [[buffer(5)]],device const float* b [[buffer(6)]],device float* coarse [[buffer(8)]],device float* next [[buffer(9)]],
  LEVEL,uint3 g [[thread_position_in_grid]]) {
  uint m=l.m, n=m/2, slot=blocks[g.z/n].at.w, z=g.z%n;
  float left=0;
  for(uint k=0;k<8;k++) {
    int3 c=2*int3(g.x,g.y,z)+int3(k&1,(k>>1)&1,k>>2);
    uint local=c.x+m*(c.y+m*c.z), i=slot*m*m*m+local;
    float own, sum=around(p,near[slot],slot,c,m,freeOf(near[slot].weights,weights,local,m),own);
    if(own>0) left+=b[i]+sum-own*p[i];
  }
  uint i=slot*n*n*n+g.x+n*(g.y+n*z);
  next[i]=0.5f*left;
  coarse[i]=0;
}
// What the larger cells found out, smoothed over the smaller ones.
kernel void refine(device float* p [[buffer(5)]],device const float* coarse [[buffer(8)]],device const half4* weightsCoarse [[buffer(9)]],LEVEL,uint3 g [[thread_position_in_grid]]) {
  int m=l.m, n=m/2;
  uint slot=blocks[g.z/m].at.w;
  int3 at=int3(g.x,g.y,g.z%m), c=at/2, to=(at&1)*2-1;
  device const Near& around=near[slot];
  uint local=at.x+m*(at.y+m*at.z);
  if(around.weights>=0) { Free f=freeOf(around.weights,weights,local,m); if(all(f.low==0) && all(f.high==0)) return; }
  float mine=coarse[int(slot)*n*n*n+c.x+n*(c.y+n*c.z)], sum=0, whole=0;
  for(int k=0;k<8;k++) {
    int3 step=int3(k&1,(k>>1)&1,k>>2);
    float w=(step.x ? 0.25f : 0.75f)*(step.y ? 0.25f : 0.75f)*(step.z ? 0.25f : 0.75f);
    int3 q=c+step*to, over=select(int3(0),int3(-1),q<0)+select(int3(0),int3(1),q>=n);
    uint e=around.of[13+over.x+3*over.y+9*over.z];
    if(e==OPEN) { sum-=w*mine; whole+=w; continue; }
    // At a closed side the last cell counts once more.
    uint held=e>>28;
    q=select(q-over*n,clamp(q,0,n-1),bool3(held&1,held&2,held&4));
    uint other=e&PLACE, there=q.x+n*(q.y+n*q.z);
    int solid=near[other].weights;
    if(solid>=0) {
      uint i=2*(uint(solid)*n*n*n+there);
      if(all(weightsCoarse[i].xyz==0) && all(weightsCoarse[i+1].xyz==0)) continue;
    }
    sum+=w*coarse[other*n*n*n+there];
    whole+=w;
  }
  if(whole>0) p[slot*m*m*m+local]+=sum/whole;
}
// One cell for each block, solved in one go by a single group.
kernel void bottom(device float* p [[buffer(5)]],device float* b [[buffer(6)]],constant Step& u [[buffer(0)]],LEVEL,uint i [[thread_index_in_threadgroup]],uint many [[threads_per_threadgroup]]) {
  if(i==0 && u.fire.w>0 && (u.cells.w&63)==63) {
    // In a box that is closed all around, gas can only swell where the rest gets squeezed: everywhere alike.
    bool shut=true;
    float sum=0;
    for(uint k=0;k<l.count && shut;k++) {
      uint slot=blocks[k].at.w;
      for(int a=0;a<3;a++) shut=shut && near[slot].of[13-NEXT[a]]!=OPEN && near[slot].of[13+NEXT[a]]!=OPEN;
      sum+=b[slot];
    }
    if(shut) for(uint k=0;k<l.count;k++) b[blocks[k].at.w]-=sum/l.count;
  }
  threadgroup_barrier(mem_flags::mem_device);
  for(uint round=0;round<2*l.turn;round++) {
    for(uint k=i;k<l.count;k+=many) {
      int3 at=blocks[k].at.xyz/BLOCK;
      if(((at.x+at.y+at.z)&1)!=int(round&1)) continue;
      uint slot=blocks[k].at.w;
      float own, sum=around(p,near[slot],slot,int3(0),1,freeOf(near[slot].weights,weights,0,1),own);
      if(own>0) p[slot]+=1.4f*((b[slot]+sum)/own-p[slot]);
    }
    threadgroup_barrier(mem_flags::mem_device);
  }
}
// The pressure pushes the air so that none is squeezed. Inside an object it goes with the object. Eddies would lose much of their force if the push
// always came after the air has moved. So in every second step it is given once more, in advance, to what moves in the next one, which then hardly
// needs any (Narain and others, "A Second-Order Advection-Reflection Solver", 2019).
kernel void letGo(Both v [[texture(0)]],Out next [[texture(1)]],In props [[texture(2)]],device const float* p [[buffer(5)]],device const Solid* solids [[buffer(2)]],device const Near* near [[buffer(3)]],
  device const half4* weights [[buffer(4)]],EVERY) {
  Block k=blocks[g.z/BLOCK];
  int3 c=int3(g.x,g.y,g.z%BLOCK), at=k.at.xyz+c, to=int3(1,BLOCK,BLOCK*BLOCK);
  int slot=k.at.w, all=BLOCK*BLOCK*BLOCK, local=c.x+BLOCK*(c.y+BLOCK*c.z);
  float mine=p[slot*all+local];
  float3 x=v.read(uint3(at)).xyz, given=0;
  Free f=freeOf(k.of.x,weights,local,BLOCK);
  for(int a=0;a<3;a++) {
    float other;
    if(c[a]>0) other=p[slot*all+local-to[a]];
    else {
      uint e=near[slot].of[13-NEXT[a]];
      if(e!=OPEN && e>=HELD) { x[a]=0; continue; }
      other=e==OPEN ? -mine : p[int(e)*all+local+(BLOCK-1)*to[a]];
    }
    if(f.low[a]>0) { given[a]=u.fire.w>0 ? (mine-other)/(1-lighterOn(props,at,a,u)) : mine-other; x[a]-=given[a]; }
    else x[a]=meet(solids,k.of.y,placeOf(at,onSide(a,0),u),u).speed[a];
  }
  v.write(float4(kept(float4(x,0),at,7,u)),uint3(at));
  next.write(kept(float4(x-(u.count.x&1 ? 0.f : 1.f)*given,0),at,7,u),uint3(at));
}

// What a block holds: which neighbours something in it could reach soon, how fast it goes, how dense the smoke is, how hot it is, how high
// something in it burns, and which neighbours that could reach.
struct Holds { atomic_uint air, smoke, fast, dense, hot, flame, fire; };
// Where a flame is seen: the megawatts for each square metre of it that has fuel on one side and air on the other, and how many kelvins it has. How
// thin it is does not show in cells, so in each of them it is spread over the whole of it.
constant float SHEET=0.05f, GLOWS=800;
kernel void measure(In v [[texture(0)]],In s [[texture(1)]],In props [[texture(2)]],device const Near* near [[buffer(3)]],device const half4* weights [[buffer(4)]],
  device Holds* holds [[buffer(5)]],device float4* sums [[buffer(6)]],threadgroup float4* parts [[threadgroup(0)]],EVERY,
  uint3 group [[threadgroup_position_in_grid]],uint simd [[simdgroup_index_in_threadgroup]],
  uint simds [[simdgroups_per_threadgroup]],uint first [[thread_index_in_threadgroup]]) {
  uint index=g.z/BLOCK;
  Block k=blocks[index];
  int3 c=int3(g.x,g.y,g.z%BLOCK), at=k.at.xyz+c;
  float3 low=v.read(uint3(at)).xyz, high;
  float4 x=s.read(uint3(at));
  bool edge=false;
  for(int a=0;a<3;a++) {
    uint e=c[a]+1<BLOCK ? 0 : near[k.at.w].of[13+NEXT[a]];
    int3 on=at;
    on[a]++;
    edge=edge || e==OPEN;
    high[a]=e!=OPEN && e>=HELD ? 0 : v.read(uint3(on))[a];
  }
  Free f=freeOf(k.of.x,weights,c.x+BLOCK*(c.y+BLOCK*c.z),BLOCK);
  float3 d=high-low, mid=0.5f*(low+high);
  bool fire=u.fire.w>0;
  float4 is=fire ? props.read(uint3(at)) : 0;
  float gone=edge ? 0 : fire ? (k.of.y ? 0 : d.x+d.y+d.z-is.x*u.box.w/u.wind.w) : all(f.low==1) && all(f.high==1) ? d.x+d.y+d.z : 0;
  float fast=max3(abs(mid.x),abs(mid.y),abs(mid.z));
  // Something in the outer 12 cells could leave the block before anybody has looked again, which is four steps on. What is faster goes farther.
  float3 far=float3(c)+4*u.wind.w/u.box.w*(mid+u.wind.xyz);
  int3 side=select(int3(0),int3(-1),c<12)+select(int3(0),int3(1),c>=BLOCK-12);
  side=select(select(side,int3(1),far>BLOCK),int3(-1),far<0);
  uint reach=0;
  for(int n=0;n<8;n++) { int3 o=side*int3(n&1,(n>>1)&1,n>>2); reach|=1u<<(13+o.x+3*o.y+9*o.z); }
  bool smoky=x.y>u.keep.w;
  uint air=simd_or(smoky || abs(x.x)>0.5f || x.z>0.05f || fast>u.keep.z ? reach : 0), smoke=simd_or(smoky ? reach : 0), burns=simd_or(is.y*u.box.w>0.02f*SHEET ? reach : 0);
  float quickest=simd_max(fast), densest=simd_max(max(x.y,0.f));
  // Added up in the same order every time, so that the same step gives the same bits.
  float4 part=simd_sum(float4(x.x,x.y,length_squared(mid),gone*gone)), more=fire ? simd_sum(float4(x.z,is.y,glows(is.w),0)) : 0;
  float hottest=fire ? simd_max(is.w) : 0, flame=fire ? simd_max(is.y*u.box.w>SHEET && is.w>GLOWS ? (float(at.y)+1)*u.box.w : 0) : 0;
  if(simd_is_first()) {
    atomic_fetch_or_explicit(&holds[index].air,air,memory_order_relaxed);
    atomic_fetch_or_explicit(&holds[index].smoke,smoke,memory_order_relaxed);
    atomic_fetch_or_explicit(&holds[index].fire,burns,memory_order_relaxed);
    atomic_fetch_max_explicit(&holds[index].fast,as_type<uint>(quickest),memory_order_relaxed);
    atomic_fetch_max_explicit(&holds[index].dense,as_type<uint>(densest),memory_order_relaxed);
    atomic_fetch_max_explicit(&holds[index].hot,as_type<uint>(hottest),memory_order_relaxed);
    atomic_fetch_max_explicit(&holds[index].flame,as_type<uint>(flame),memory_order_relaxed);
    parts[2*simd]=part;
    parts[2*simd+1]=more;
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if(first==0) {
    float4 sum=0, more=0;
    for(uint i=0;i<simds;i++) { sum+=parts[2*i]; more+=parts[2*i+1]; }
    uint i=2*(index*64+group.x+4*(group.y+4*(group.z%4)));
    sums[i]=sum;
    sums[i+1]=more;
  }
}

// How the air is in places between the cells: its temperature, soot and fuel, and its speed with the wind.
struct Place { packed_float3 at; float w; };
struct Sample { float4 is,speed; };
kernel void look(In v [[texture(0)]],In s [[texture(1)]],In props [[texture(2)]],device const Place* places [[buffer(1)]],device Sample* out [[buffer(2)]],
  constant Step& u [[buffer(0)]],uint i [[thread_position_in_grid]]) {
  float3 p=(float3(places[i].at)-u.box.xyz)/u.box.w;
  Sample o={float4(AROUND,0,0,0),float4(u.wind.xyz,0)};
  if(all(p>=0) && all(p<=float3(u.cells.xyz))) {
    o.speed.xyz+=speed(v,room(u,v),p);
    int3 low=int3(floor(p-0.5f));
    float3 f=p-0.5f-float3(low);
    float4 sum=0;
    for(int k=0;k<8;k++) {
      int3 c=int3(k&1,(k>>1)&1,k>>2);
      float3 w=select(1-f,f,bool3(c));
      uint3 at=uint3(clamp(low+c,0,u.cells.xyz-1));
      float4 x=s.read(at);
      sum+=w.x*w.y*w.z*float4(u.fire.w>0 ? max(props.read(at).w,AROUND) : AROUND+hotter(x.x),x.y,x.z,0);
    }
    o.is=sum;
  }
  out[i]=o;
}

// What a renderer gets: bricks of 32 cells a side with one more all around, how dense the smoke is at most in each quarter of a block,
// and for each block the number of its brick.
// `to` is where a brick of smoke goes and `fire` where one of fire does, each with its number in w, or 0 without one.
struct Brick { int4 at; uint4 to,fire; };
// The cell that a place in a brick shows, or false beyond an open end. Smoke lies against a closed side.
static bool shows(thread int3& at,constant Step& u) {
  int c=u.cells.w;
  at=select(at,int3(0),at<0 && bool3(c&1,c&4,c&16));
  at=select(at,u.cells.xyz-1,at>=u.cells.xyz && bool3(c&2,c&8,c&32));
  return all(at>=0) && all(at<u.cells.xyz);
}
static float fades(int3 at,constant Step& u) {
  if(u.count.y==0) return 1;
  int c=u.cells.w;
  float3 low=select((float3(at)+0.5f)/u.count.y,float3(1),bool3(c&1,c&4,c&16)), high=select((float3(u.cells.xyz-at)-0.5f)/u.count.y,float3(1),bool3(c&2,c&8,c&32));
  float3 near=smoothstep(float3(0),float3(1),min(low,high));
  return near.x*near.y*near.z;
}
// So many bits after the first of a number are kept. What a picture leaves out nobody sees, and without it the picture packs well.
static float rounded(float x,uint bits) {
  uint last=1u<<(23-bits);
  return as_type<float>((as_type<uint>(x)+last/2)&~(last-1));
}
kernel void show(In s [[texture(0)]],Out bricks [[texture(1)]],device const Brick* list [[buffer(1)]],constant Step& u [[buffer(0)]],uint3 g [[thread_position_in_grid]]) {
  Brick b=list[g.z/34];
  int3 at=b.at.xyz+int3(g.x,g.y,g.z%34)-1;
  float x=shows(at,u) ? s.read(uint3(at)).y : 0;
  x=max(x*fades(at,u),0.f);
  bricks.write(half4(x<2e-5f ? 0 : rounded(x,6)),b.to.xyz+uint3(g.x,g.y,g.z%34));
}
// What of a flame can be seen: how many grams of soot there are in a cubic metre, times how many thousand kelvins they have, then the grams alone, and
// how many megawatts burn there. Between a flame and the cold air beside it nothing is lukewarm, and that would hardly shine: what is a mean of both, over a mean
// of the grams, is still as hot as the flame.
//
// Soot glows where the flame burns and is gone behind it, so there is as much of it as burns: then it does not matter how many cells a flame is thick.
// Gas needs a while to turn to soot. Where little of it has burnt, at its foot, a flame is blue.
// It burns in a sheet that is much thinner than a cell, and its soot is hotter than the cell, which has cold air in it too.
constant float SOOTY=1620;
kernel void showFire(In s [[texture(0)]],In props [[texture(1)]],Out fire [[texture(2)]],device const Brick* list [[buffer(1)]],constant Step& u [[buffer(0)]],
  uint3 g [[thread_position_in_grid]]) {
  Brick b=list[g.z/34];
  int3 at=b.at.xyz+int3(g.x,g.y,g.z%34)-1;
  float hot=0;
  float2 is=0;
  if(shows(at,u)) {
    float4 x=s.read(uint3(at)), p=props.read(uint3(at));
    float burns=max(p.y,0.f), sheet=burns*u.box.w/SHEET, old=x.w/max(x.w+x.z,1e-6f);
    hot=p.w+0.8f*sheet/(0.5f+sheet)*max(SOOTY-p.w,0.f);
    // What is left of the fuel goes on burning in the smoke, too cool and too little of it to be seen.
    burns*=smoothstep(0.2f,1.f,sheet)*smoothstep(GLOWS-100,GLOWS+200,p.w)*fades(at,u);
    is=burns*float2(u.glow.y*smoothstep(0.1f,0.5f,old)*smoothstep(900.f,1250.f,p.w),1);
  }
  is=float2(rounded(max(is.x,0.f),6),rounded(max(is.y,0.f),6));
  fire.write(half4(half(rounded(hot/1000*is.x,9)),half2(is),0),b.fire.xyz+uint3(g.x,g.y,g.z%34));
}
kernel void showMost(texture3d<float> bricks [[texture(0)]],Out most [[texture(1)]],texture3d<ushort,access::write> pages [[texture(2)]],
  texture3d<float> fire [[texture(3)]],device const Brick* list [[buffer(1)]],uint3 g [[thread_position_in_grid]]) {
  Brick b=list[g.z/4];
  uint3 c=uint3(g.xy,g.z%4);
  float2 x=0;
  if(b.to.w) for(uint k=0;k<10;k++) for(uint j=0;j<10;j++) for(uint i=0;i<10;i++) x.x=max(x.x,bricks.read(b.to.xyz+8*c+uint3(i,j,k)).x);
  if(b.fire.w) for(uint k=0;k<10;k++) for(uint j=0;j<10;j++) for(uint i=0;i<10;i++) x.y=max(x.y,fire.read(b.fire.xyz+8*c+uint3(i,j,k)).z);
  most.write(half4(half2(x),0,0),uint3(b.at.xyz)/8+c);
  if(all(c==0)) pages.write(ushort4(b.to.w,b.fire.w,0,0),uint3(b.at.xyz)/BLOCK);
}
kernel void showNothing(Out most [[texture(1)]],texture3d<ushort,access::write> pages [[texture(2)]],uint3 g [[thread_position_in_grid]]) {
  most.write(half4(0),g);
  if(all(g%4==0)) pages.write(ushort4(0),g/4);
}

// How fast the air goes, on average over 4 cells a side.
kernel void showSpeed(In v [[texture(0)]],Out speeds [[texture(1)]],device const Brick* list [[buffer(1)]],uint3 g [[thread_position_in_grid]]) {
  uint3 to=uint3(list[g.z/8].at.xyz)/4+uint3(g.x,g.y,g.z%8);
  float3 sum=0;
  for(uint k=0;k<64;k++) sum+=v.read(4*to+uint3(k&3,(k>>2)&3,k>>4)).xyz;
  sum/=64;
  speeds.write(half4(half3(sign(sum)*float3(rounded(abs(sum.x),6),rounded(abs(sum.y),6),rounded(abs(sum.z),6))),0),to);
}
kernel void showStill(Out speeds [[texture(0)]],uint3 g [[thread_position_in_grid]]) { speeds.write(half4(0),g); }

// A picture as it is a moment later: everything goes on along the speed that it has.
struct Later {
  float4 cells;  // of the box, and how many cells something goes at 1 m/s
  float4 wind;
};
// What a picture holds at `p`, in cells from the corner of the box. `which` is 0 for smoke and 1 for flames.
static float4 held(In bricks,texture3d<ushort> pages,float3 p,uint which,float4 nothing) {
  int3 blocks=int3(pages.get_width(),pages.get_height(),pages.get_depth());
  // The cell more that bricks have all around says how it is just outside of the box.
  if(any(p<-1) || any(p>float3(BLOCK*blocks)+1)) return nothing;
  int3 at=clamp(int3(floor(p/BLOCK)),int3(0),blocks-1);
  uint page=pages.read(uint3(at))[which];
  if(page==0) return nothing;
  uint i=page-1;
  float3 q=34*float3(i%8,i/8%8,i/64)+1+p-float3(BLOCK*at);
  return bricks.sample(LINEAR,q/float3(sizeOf(bricks)));
}
static float3 whence(uint3 g,device const Brick* list,In speeds,constant Later& u) {
  float3 p=float3(list[g.z/34].at.xyz+int3(g.x,g.y,g.z%34))-0.5f;
  return p-u.cells.w*(speeds.sample(LINEAR,p/u.cells.xyz).xyz+u.wind.xyz);
}
kernel void moveSmoke(In bricks [[texture(0)]],texture3d<ushort> pages [[texture(1)]],In speeds [[texture(2)]],Out out [[texture(3)]],
  constant Later& u [[buffer(0)]],device const Brick* list [[buffer(1)]],uint3 g [[thread_position_in_grid]]) {
  out.write(half4(held(bricks,pages,whence(g,list,speeds,u),0,0).x),list[g.z/34].to.xyz+uint3(g.x,g.y,g.z%34));
}
kernel void moveFire(In bricks [[texture(0)]],texture3d<ushort> pages [[texture(1)]],In speeds [[texture(2)]],Out out [[texture(3)]],
  constant Later& u [[buffer(0)]],device const Brick* list [[buffer(1)]],uint3 g [[thread_position_in_grid]]) {
  out.write(half4(held(bricks,pages,whence(g,list,speeds,u),1,0)),list[g.z/34].fire.xyz+uint3(g.x,g.y,g.z%34));
}

// Three patterns that repeat after 64 cells, each with waves of 8 cells and shorter, around 0.
static float slope(uint3 p,float3 d) { uint h=mixed(p); return dot(d,float3(h&1023,(h>>10)&1023,(h>>20)&1023)/511.5f-1); }
static float waves(float3 p,uint repeats,uint salt) {
  uint3 i=uint3(floor(p));
  float3 f=fract(p), t=f*f*f*(f*(f*6-15)+10);
  float sum=0;
  for(uint k=0;k<8;k++) {
    uint3 o=uint3(k&1,(k>>1)&1,k>>2);
    float3 w=select(1-t,t,bool3(o));
    sum+=w.x*w.y*w.z*slope((i+o)%repeats+salt*uint3(64,128,192),f-float3(o));
  }
  return sum;
}
kernel void makeNoise(Out o [[texture(0)]],uint3 g [[thread_position_in_grid]]) {
  float3 p=(float3(g)+0.5f)/64, x;
  for(uint a=0;a<3;a++) x[a]=waves(p*8,8,a)+0.5f*waves(p*16,16,a+3);
  o.write(half4(float4(x,0)),g);
}
}
