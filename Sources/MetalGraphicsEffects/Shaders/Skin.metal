#include "Air.h"
// Things that catch fire: `AirSolver` runs these for each `AirBurning`, and docs/Effects.md says what the numbers come from.
//
// A thing has points all over its skin, a few millimetres apart (`BurningSkin`). Under each lie layers of wood, thin ones first. Flames and glowing neighbours heat the first one,
// the heat goes in, water boils away, and wood that is hot enough turns to gas and char. The gas goes into the air, where it burns. Char that air gets to glows and burns away.
//
// What happens in the solid goes on `pace` times as fast as in the air. What a square metre takes in and gives off in a second stays what it is.
namespace air {
constant int LAYERS=8;
// The part of the depth that the first layer has. Each of the others is half as thick again as the one before.
constant float FIRST=0.0203019f;
// Kilograms in a cubic metre of dry wood, and the part of it that turns to char.
constant float WOOD=450, CHAR=0.2f;
// Kilojoules that a kilogram of water takes to boil away, that one of gas takes to come out of the wood, and that one of char gives.
constant float BOILS=2260, BREAKS=400, COALS=32000;
// How many times as long as by itself char lasts: in a bed of coals each lump keeps the others hot and the air away.
constant float LASTS=4;
// What a black surface of 1000 kelvins gives off, in kilowatts for each square metre.
constant float SHINES=56.7f;
constant uint EMBERS=8192, BORN=8;
// Kilojoules that turn a kilogram of cold water to steam. And the most that stays on a square metre of skin, in kilograms, as long as more comes, and what is left once it has run off.
constant float STEAMS=2595, FILM=0.2f, CLINGS=0.05f;
// How much of the water above or beside it gets to skin that none falls on: it runs down and around things.
constant float RUNS=0.1f;
// Kilograms of water in a cubic metre of char that has drunk its fill, and of wood; and how many a square metre drinks in a second.
constant float DRINKS=700, SIPS=60, THIRST=0.15f;

struct Skin { packed_float3 at; float area; packed_float3 out; float depth; uint body; };
// Of each layer: its kelvins, and kilograms in a cubic metre of water and of wood. Then the kilowatts that fall on a square metre, the kilograms of char that have burnt
// off it, the kilograms of gas that it gives in a second, those of water that lie on it, and those that it has drunk.
struct Burnt { float heat[LAYERS],water[LAYERS],wood[LAYERS]; float light,gone,gas,film,drunk; };
// The pace in place.w, and in speed.w how much gas it gives, 1 as smooth wood. `is` has the water for each part of dry wood, kilowatts that fall on a square metre from elsewhere, and how many embers and pops there are, 1 as usual.
struct Body { float4 place,turn,speed,spin,is; };
// What a step finds out about all skin together. One ember of each slot is born, and one place pops: that whose number is the highest.
struct Sparks { atomic_uint born[BORN]; atomic_uint pop,loud,embers,hottest,wood,glowing,gas,spare; };
// Its thousands of kelvins in at.w, 0 without one, and how fast it falls through still air in speed.w. Below 0 that is of a spark, which is heavier: a bit of hot metal or a grain
// that burns.
struct Ember { float4 at,speed; };

// The air has four numbers for each cell beside skin: how much skin there is, how much it glows, and the gas and the warmth that it gives. They are whole numbers, so that it
// does not matter in which order they are added up.
constant float FINE=1e5f, GIVES=1e4f;
static int recordOf(int3 c,device const int* where,constant Step& u) {
  if(any(c<0) || any(c>=u.cells.xyz)) return -1;
  int3 many=u.cells.xyz/BLOCK, b=c/BLOCK, in=c%BLOCK;
  int w=where[b.x+many.x*(b.y+many.y*b.z)];
  return w<0 ? -1 : 4*(w*BLOCK*BLOCK*BLOCK+in.x+BLOCK*(in.y+BLOCK*in.z));
}
// The first free cell over a place of the skin, and how far away it is, in cells. A cell that is covered has no temperature.
static float over(In props,float3 q,float3 out,constant Step& u,thread int3& cell) {
  for(float k=0.5f;k<3;k+=0.5f) {
    cell=int3(floor(q+k*out));
    if(any(cell<0) || any(cell>=u.cells.xyz)) return -1;
    if(props.read(uint3(cell)).w>0) return k;
  }
  return -1;
}
static float chance(uint3 p) { return (float(mixed(p)>>8)+0.5f)*0x1p-24f; }

// A way to look from a place that faces `out`, more often straight away from it than along it.
static float3 around(float3 out,uint3 name) {
  float a=6.2831853f*chance(name), c=1-2*chance(name+uint3(0,0,1)), sine=sqrt(max(1-c*c,0.f));
  return normalize(out*1.0001f+float3(sine*cos(a),c,sine*sin(a)));
}

kernel void startSkin(device const Skin* skin [[buffer(1)]],device Burnt* burnt [[buffer(2)]],device const Body* bodies [[buffer(3)]],constant uint2& which [[buffer(7)]],uint i [[thread_position_in_grid]]) {
  uint k=which.x+i;
  float water=bodies[skin[k].body].is.x*WOOD;
  Burnt b;
  for(int l=0;l<LAYERS;l++) { b.heat[l]=AROUND; b.water[l]=water; b.wood[l]=WOOD; }
  b.light=b.gone=b.gas=b.film=b.drunk=0;
  burnt[k]=b;
}

#define SKIN constant Step& u [[buffer(0)]],device const Skin* skin [[buffer(1)]],device Burnt* burnt [[buffer(2)]],device const Body* bodies [[buffer(3)]],device atomic_int* cells [[buffer(4)]], \
  device const int* where [[buffer(5)]],uint i [[thread_position_in_grid]]
// How much the skin beside each cell glows, for all the rest that sees it.
kernel void glowSkin(In props [[texture(0)]],SKIN) {
  Skin s=skin[i];
  Body b=bodies[s.body];
  int3 cell;
  if(over(props,(b.place.xyz+turned(b.turn,float3(s.at))-u.box.xyz)/u.box.w,turned(b.turn,float3(s.out)),u,cell)<0) return;
  int r=recordOf(cell,where,u);
  if(r<0) return;
  float area=s.area/(u.box.w*u.box.w), t=burnt[i].heat[0]/1000;
  atomic_fetch_add_explicit(&cells[r],int(area*FINE+0.5f),memory_order_relaxed);
  atomic_fetch_add_explicit(&cells[r+1],int(area*t*t*t*t*FINE+0.5f),memory_order_relaxed);
}

// How fast wood comes apart, in parts of what is left for each second (one step of Arrhenius' law).
static float breaks(float kelvins) { return 5.25e7f*exp(-15106/kelvins); }
kernel void burnSkin(In v [[texture(0)]],In smoke [[texture(1)]],In props [[texture(2)]],SKIN,device Sparks& sparks [[buffer(6)]],constant Wet& w [[buffer(7)]],
  device atomic_int* water [[buffer(8)]]) {
  Skin s=skin[i];
  Body b=bodies[s.body];
  Burnt x=burnt[i];
  float dt=u.wind.w, h=u.box.w;
  float3 q=(b.place.xyz+turned(b.turn,float3(s.at))-u.box.xyz)/h, out=turned(b.turn,float3(s.out));
  int3 cell;
  float up=over(props,q,out,u,cell);
  int record=up<0 ? -1 : recordOf(cell,where,u);

  // The air there.
  float gas=AROUND, blows=0, oxygen=0.232f, flames=0;
  if(up>=0) {
    // What is less than 2 cm away counts, however fine the cells are: a flame stands a few millimetres off the skin.
    float sheet=0, many=0;
    float4 is=0;
    gas=0;
    for(int k=0;k<max(1,int(0.02f/h+0.5f)) && k<8;k++) {
      int3 at=int3(floor(q+(up+k)*out));
      if(any(at<0) || any(at>=u.cells.xyz)) break;
      float4 burns=props.read(uint3(at));
      if(burns.w<=0) break;
      sheet+=burns.y*h/0.05f;
      gas+=max(burns.w,AROUND);
      is+=max(smoke.read(uint3(at)),0.f);
      many++;
    }
    gas/=many;
    is/=many;
    // A flame in a cell is hotter than the cell, which has cold air in it too.
    float mean=gas;
    flames=sheet/(0.35f+sheet);
    gas+=flames*max(1900-gas,0.f);
    float full=AIR*AROUND/mean;
    oxygen=clamp((0.232f*max(full-is.z-is.w,0.f)-u.fuel.y*is.w)/full,0.f,0.232f);
    blows=min(length(speed(v,room(u,v),q+(up+0.5f)*out)+u.wind.xyz),10.f);
    // One look around, more often straight up than along the skin. What gas gives off on the way adds up, and at the end there may be other skin that glows. Earth and stones
    // keep little heat, for they lead it badly: they give back most of what falls on them, to all sides, so the look goes on from there.
    float3 way=around(out,uint3(i,u.count.x,1)), p=q+up*out;
    float far=1, sum=0, glow=0, left=1;
    p+=chance(uint3(i,u.count.x,3))*way;
    int3 last=cell;
    for(int k=0, bounces=0;k<48;k++) {
      int3 at=int3(floor(p));
      bool ground=at.y<0 && (u.cells.w&4);
      if(!ground && (any(at<0) || any(at>=u.cells.xyz))) break;
      float w=ground ? 0 : props.read(uint3(at)).w;
      if(w<=0) {
        int r=recordOf(last,where,u);
        int all=r<0 || ground ? 0 : atomic_load_explicit(&cells[r],memory_order_relaxed);
        if(all>0) { glow=left*max(float(atomic_load_explicit(&cells[r+1],memory_order_relaxed))/all-0.00737f,0.f); break; }
        if(++bounces>2) break;
        left*=0.8f;
        way=around(ground ? float3(0,1,0) : -way,uint3(i,u.count.x,16+2*bounces));
        p=float3(last)+0.5f+0.5f*way;
        far=1;
        continue;
      }
      sum+=left*glows(w)*far;
      last=at;
      far=min(1+0.08f*k,3.5f);
      p+=far*way;
    }
    // Kilowatts for each cubic metre of gas of 1000 kelvins, a quarter of which comes through a square metre for each metre that a look goes on average.
    float gives=u.glow.x*1.206f/dt;
    x.light=mix(x.light,0.25f*gives*h*sum+SHINES*glow,1-exp(-dt/0.25f));
  } else x.light*=exp(-dt/0.25f);

  // The water that runs over it, in kilograms for each square metre and second: what the fullest cell within 2.5 cm has goes by at about 1 m/s.
  float comes=0, steams=0;
  if(w.cells.x>0 && up>=0) for(int k=0;k<max(1,int(0.025f/h+0.5f)) && k<8;k++) {
    int r=wetCell(int3(floor(q+(up+k)*out)),w);
    if(r>=0) comes=max(comes,1000*max(float(atomic_load_explicit(&water[r],memory_order_relaxed)),RUNS*atomic_load_explicit(&water[r+2],memory_order_relaxed))/DROPS);
  }

  float thick[LAYERS], away=mix(10+12*sqrt(blows),35+6*sqrt(blows),flames)*1e-3f, pushes=away/1.1f, all=0, was=0, dried=0, broke=0;
  for(int l=0;l<LAYERS;l++) thick[l]=s.depth*FIRST*pow(1.5f,float(l));
  float whole=b.place.w*dt;
  int rounds=clamp(int(ceil(whole/0.26f)),1,16);
  float time=whole/rounds;
  for(int round=0;round<rounds;round++) {
    float coal=-x.gone, holds[LAYERS], leads[LAYERS];
    for(int l=0;l<LAYERS;l++) {
      float t=x.heat[l], wood=x.wood[l], charred=1-wood/WOOD, black=CHAR*(WOOD-wood);
      coal+=black*thick[l];
      holds[l]=thick[l]*(wood*(1.25f+0.0025f*clamp(t-AROUND,0.f,400.f))+max(black,30.f*charred)*1.4f+x.water[l]*4.18f);
      leads[l]=1e-3f*mix(0.15f+0.2f*x.water[l]/1000,0.08f+0.09f*t*t*t*1e-9f,charred);
    }
    // Char burns as fast as air brings oxygen, once it is hot. A flame in front of it leaves none, and ash keeps some away.
    float t=x.heat[0], brings=pushes*oxygen*0.375f*exp(-x.gas/1.2e-3f), can=1.4e-3f*exp(-19000*(1/t-1/780.f));
    float burns=brings*can/max(brings+can,1e-12f)/(1+x.gone/1.5f);
    // Water on it keeps the air away and boils. Where it is hotter than some 600 kelvins a skin of steam lies between them, which leads heat ten times worse.
    x.film=comes>0 ? min(x.film+comes*time,max(x.film,FILM)) : x.film-max(x.film-CLINGS,0.f)*(1-exp(-time));
    burns*=exp(-x.film/0.02f);
    float boils=t>373 ? min(mix(3.f,0.3f,smoothstep(450.f,700.f,t)),x.film*STEAMS/(time*max(t-373,1.f))) : 0;
    burns=min(burns,LASTS*max(coal,0.f)/time);
    x.gone+=burns*time/LASTS;
    // Heat, worked out for all layers together as it is at the end of the time.
    float k=t/1000, dark=mix(0.85f,0.95f,saturate(2-2*x.wood[0]/WOOD));
    float takes=dark*(x.light+b.is.y-SHINES*(k*k*k*k-0.00737f))+away*(gas-t)+COALS*burns-boils*(t-373), less=dark*SHINES*4*k*k*k/1000+away+boils;
    float low[LAYERS], right[LAYERS], up[LAYERS];
    for(int l=0;l<LAYERS;l++) {
      float before=l>0 ? 2/(thick[l-1]/leads[l-1]+thick[l]/leads[l]) : 0, after=l+1<LAYERS ? 2/(thick[l]/leads[l]+thick[l+1]/leads[l+1]) : 0;
      float mid=holds[l]/time+before+after+(l==0 ? less : 0);
      right[l]=holds[l]/time*x.heat[l]+(l==0 ? takes+less*t : 0);
      up[l]=-after;
      low[l]=-before;
      if(l>0) { mid-=low[l]*up[l-1]; right[l]-=low[l]*right[l-1]; }
      up[l]/=mid;
      right[l]/=mid;
    }
    for(int l=LAYERS-1;l>=0;l--) { if(l+1<LAYERS) right[l]-=up[l]*right[l+1]; x.heat[l]=clamp(right[l],250.f,2000.f); }
    float dries=min(boils*max(x.heat[0]-373,0.f)*time/STEAMS,x.film);
    x.film-=dries;
    steams+=dries;
    // Char drinks it, the outer layers first, once it is no hotter than water gets.
    for(int l=0;l<LAYERS && x.film>0;l++) {
      float full=mix(DRINKS,SIPS,x.wood[l]/WOOD);
      if(x.heat[l]<400) {
        float takes=min(min(x.film,max(full-x.water[l],0.f)*thick[l]),THIRST*time);
        x.heat[l]=(x.heat[l]*holds[l]+AROUND*4.18f*takes)/(holds[l]+4.18f*takes);
        holds[l]+=4.18f*takes;
        x.water[l]+=takes/thick[l];
        x.film-=takes;
        x.drunk+=takes;
      }
      if(x.water[l]<0.9f*full) break;
    }
    // Water boils away, and wood comes apart. Both take heat.
    for(int l=0;l<LAYERS;l++) {
      float boils=min(x.water[l],max(x.heat[l]-373,0.f)*holds[l]/thick[l]/BOILS);
      x.water[l]-=boils;
      x.heat[l]-=boils*BOILS*thick[l]/holds[l];
      dried+=boils*thick[l];
      float back=min(boils*thick[l],x.drunk);
      x.drunk-=back;
      steams+=back;
      float left=x.wood[l]*(1-exp(-breaks(x.heat[l])*time)), most=max(x.heat[l]-500,0.f)*holds[l]/thick[l]/(BREAKS*(1-CHAR));
      left=min(left,most);
      x.wood[l]-=left;
      x.heat[l]-=left*(1-CHAR)*BREAKS*thick[l]/holds[l];
      broke+=left*(1-CHAR)*thick[l];
    }
  }
  x.gas=broke/whole;
  burnt[i]=x;
  float t=x.heat[0];
  if(record>=0) {
    float per=s.area*dt/(h*h*h);
    int gives=int(b.speed.w*x.gas*1000*per*GIVES+0.5f), warms=int(clamp(away*(t-gas)*per/1.206f,-1e4f,1e4f)*GIVES);
    if(gives) atomic_fetch_add_explicit(&cells[record+2],gives,memory_order_relaxed);
    if(warms) atomic_fetch_add_explicit(&cells[record+3],warms,memory_order_relaxed);
    int r=steams>0 ? wetCell(cell,w) : -1;
    if(r>=0) atomic_fetch_add_explicit(&water[r+1],int(steams/whole*1000*per/(w.cells.w*w.cells.w*w.cells.w)*GIVES+0.5f),memory_order_relaxed);
  }

  // Bits of char that glow come off, many more where the air goes fast. Where water boils deep inside, it bursts out now and then with a pop.
  float charred=1-x.wood[0]/WOOD, glowing=smoothstep(780.f,950.f,t)*charred;
  if(up>=0) {
    uint name=((mixed(uint3(i,u.count.x,6))>>19)<<19|1u<<18)|i;
    if(chance(uint3(i,u.count.x,4))<b.is.z*140*s.area*dt*glowing*(0.1f+3*blows*blows)) atomic_fetch_max_explicit(&sparks.born[mixed(uint3(i,u.count.x,7))%BORN],name,memory_order_relaxed);
    if(chance(uint3(i,u.count.x,5))<b.is.w*7.5e4f*s.area*dt*(dried+0.05f*broke)/whole) atomic_fetch_max_explicit(&sparks.pop,name,memory_order_relaxed);
  }
  for(int l=0;l<LAYERS;l++) { all+=thick[l]; was+=x.wood[l]/WOOD*thick[l]; }
  uint wood=simd_sum(uint(was/all*s.area*1e7f+0.5f)), hot=simd_sum(t>800 ? uint(s.area*1e7f+0.5f) : 0), given=simd_sum(uint(b.speed.w*x.gas*1000*s.area*1e6f+0.5f)), most=simd_max(uint(t));
  if(simd_is_first()) {
    atomic_fetch_add_explicit(&sparks.wood,wood,memory_order_relaxed);
    atomic_fetch_add_explicit(&sparks.glowing,hot,memory_order_relaxed);
    atomic_fetch_add_explicit(&sparks.gas,given,memory_order_relaxed);
    atomic_fetch_max_explicit(&sparks.hottest,most,memory_order_relaxed);
  }
}

// The sparks of a source in a step: where it is and how large, which way they fly and how far around it, how fast, their size in millimetres, and which of the row they are.
struct Shower { Solid shape; float4 way,how; uint4 which; };
kernel void throwSparks(constant Step& u [[buffer(0)]],constant Shower& s [[buffer(1)]],device Ember* embers [[buffer(4)]],uint i [[thread_position_in_grid]]) {
  uint n=s.which.x+i;
  // They take the places of the embers from the other end.
  uint slot=EMBERS-1-n%EMBERS;
  float r[8];
  for(uint k=0;k<8;k++) r[k]=chance(uint3(n,s.which.y,20+k));
  float c=1-2*r[0], a=6.2831853f*r[1], sine=sqrt(max(1-c*c,0.f));
  float3 any=float3(sine*cos(a),c,sine*sin(a)), at=any*pow(r[2],1/3.f)*s.shape.size.w, out=any;
  // From somewhere in the source. To all sides, each flies on the way from its middle.
  if(outside(s.shape,s.shape.place.xyz+at)>0) at*=0.3f;
  if(length_squared(s.way.xyz)>0) {
    float a=6.2831853f*r[3], d=1-2*r[4], flat=sqrt(max(1-d*d,0.f));
    out=normalize(s.way.xyz+s.way.w*float3(flat*cos(a),d,flat*sin(a))*1.0001f);
  }
  // How fast one falls through still air goes with the root of its size: 7 m/s for steel of 0.6 mm.
  float size=s.how.y*(0.5f+r[5]*r[5]*1.5f);
  embers[slot]={float4(s.shape.place.xyz+at,1.75f+0.35f*r[6]),float4(out*s.how.x*(0.5f+0.5f*(r[7]+r[3])),-9.1f*sqrt(size))};
}
// Its weight lets a spark fly far, and what stops it grows with the square of its speed.
static Ember fly(Ember e,In v,device const Solid* solids,constant Step& u) {
  float dt=u.wind.w, falls=-e.speed.w;
  float3 way=e.speed.xyz, p=e.at.xyz;
  uint many=u.count.z, all=many>=32 ? ~0u : (1u<<many)-1;
  // In steps so short that it does not get through a wall.
  int parts=clamp(int(ceil(length(way)*dt/0.03f)),1,8);
  float part=dt/parts;
  for(int k=0;k<parts;k++) {
    float3 air=speed(v,room(u,v),(p-u.box.xyz)/u.box.w)+u.wind.xyz, to=way-air;
    way=air+to/(1+part*9.81f*length(to)/(falls*falls));
    way.y-=part*9.81f;
    p+=part*way;
    float in=meet(solids,all,p,u).away-0.002f;
    if(in<0) {
      const float d=0.003f;
      float3 out=normalize(float3(meet(solids,all,p+float3(d,0,0),u).away,meet(solids,all,p+float3(0,d,0),u).away,meet(solids,all,p+float3(0,0,d),u).away)-in-0.002f+float3(0,1e-6f,0));
      p-=in*out;
      float hits=dot(way,out);
      if(hits<0) way=0.75f*(way-hits*out)-0.45f*hits*out;
    }
    if((u.cells.w&4) && p.y<u.box.y+0.002f) { p.y=u.box.y+0.002f; way=float3(0.75f*way.x,way.y<-0.3f ? -0.45f*way.y : 0,0.75f*way.z); }
    if(any(p<u.box.xyz) || any(p>u.box.xyz+float3(u.cells.xyz)*u.box.w)) { e.at.w=0; break; }
  }
  // From yellow to dark red, the larger the slower. Then it is seen no more.
  float left=0.6f+(e.at.w-0.6f)*exp(-dt*6/falls);
  e.at=float4(p,e.at.w<=0 || left<0.85f ? 0 : left);
  e.speed.xyz=way;
  return e;
}

// Embers fly with the air as far as their weight lets them, bounce off what they hit, and go out as they cool.
kernel void moveEmbers(In v [[texture(0)]],constant Step& u [[buffer(0)]],device const Skin* skin [[buffer(1)]],device const Solid* solids [[buffer(2)]],device const Body* bodies [[buffer(3)]],
  device Ember* embers [[buffer(4)]],device Sparks& sparks [[buffer(6)]],constant Wet& w [[buffer(7)]],device const int* water [[buffer(8)]],uint i [[thread_position_in_grid]]) {
  Ember e=embers[i];
  float dt=u.wind.w;
  uint slot=(i-2*BORN*u.count.x)%EMBERS;
  if(slot<2*BORN) {
    bool pops=slot>=BORN;
    uint name=atomic_load_explicit(pops ? &sparks.pop : &sparks.born[slot],memory_order_relaxed);
    float loud=0;
    if(pops && name) {
      // Most pops are weak, and a few are loud and throw a whole shower.
      loud=0.12f*pow(chance(uint3(name,u.count.x,8))+0.003f,-0.6f);
      if(slot==BORN) atomic_store_explicit(&sparks.loud,as_type<uint>(loud),memory_order_relaxed);
      if(slot-BORN>=uint(5*loud)) name=0;
    }
    if(name) {
      Skin s=skin[name&0x3ffff];
      Body b=bodies[s.body];
      float3 out=turned(b.turn,float3(s.out)), any=2*float3(chance(uint3(i,u.count.x,9)),chance(uint3(i,u.count.x,10)),chance(uint3(i,u.count.x,11)))-1;
      float size=chance(uint3(i,u.count.x,12));
      e.at=float4(b.place.xyz+turned(b.turn,float3(s.at))+0.004f*out,1.2f+0.2f*chance(uint3(i,u.count.x,13)));
      e.speed=pops ? float4((out+0.7f*any+float3(0,0.4f,0))*(0.8f+min(loud,2.5f)),0.4f+1.8f*size*size) : float4(0.4f*out+0.4f*any+float3(0,0.4f,0),0.35f+1.1f*size*size);
    }
  }
  if(e.at.w>0 && e.speed.w<0) e=fly(e,v,solids,u);
  else if(e.at.w>0) {
    float3 p=e.at.xyz, q=(p-u.box.xyz)/u.box.w;
    if(any(q<0) || any(q>float3(u.cells.xyz))) e.at.w=0;
    else {
      float3 air=speed(v,room(u,v),q)+u.wind.xyz, to=air-float3(0,e.speed.w,0), way=to+(e.speed.xyz-to)*exp(-dt*9.81f/e.speed.w);
      p+=dt*way;
      uint many=u.count.z;
      uint all=many>=32 ? ~0u : (1u<<many)-1;
      float in=meet(solids,all,p,u).away-0.002f;
      if(in<0) {
        const float d=0.003f;
        float3 out=normalize(float3(meet(solids,all,p+float3(d,0,0),u).away,meet(solids,all,p+float3(0,d,0),u).away,meet(solids,all,p+float3(0,0,d),u).away)-in-0.002f+float3(0,1e-6f,0));
        p-=in*out;
        way=(way-1.35f*min(dot(way,out),0.f)*out)*0.75f;
      }
      if((u.cells.w&4) && p.y<u.box.y+0.002f) { p.y=u.box.y+0.002f; way=float3(0.6f*way.x,way.y<-0.3f ? -0.3f*way.y : 0,0.6f*way.z); }
      // The air that it flies through keeps it burning, which gives it about as much heat as it loses at 1150 to 1400 K. So it cools little until its char is used up, the larger
      // the later, and then goes dark at once. One that lies where the air stands still goes dark sooner.
      float left=e.at.w-dt*mix(1.5f,0.18f,smoothstep(0.95f,1.1f,e.at.w))*mix(4.f,1.f,saturate(3*distance(way,air)))/(1.2f+1.6f*e.speed.w);
      e.at=float4(p,left<0.72f ? 0 : left);
      e.speed.xyz=way;
    }
  }
  int drops=e.at.w>0 ? wetCell(int3(floor((e.at.xyz-u.box.xyz)/u.box.w)),w) : -1;
  if(drops>=0 && water[drops]>0.002f*DROPS) e.at.w=0;
  embers[i]=e;
  uint lives=simd_sum(e.at.w>0 ? 1u : 0u);
  if(simd_is_first() && lives) atomic_fetch_add_explicit(&sparks.embers,lives,memory_order_relaxed);
}

// MARK: what a picture shows of them. The shaders of a scene read it in the same way (Volume.h).

// Embers are seen as streaks, as a camera sees them whose shutter is open for so many seconds.
constant float STREAK=0.01f;
constant uint SHOWN=2048, LINKS=6144;
// coal: the middle of all skin that glows, and how far from it that is on average. shine: the light that all of it gives off, times its square metres,
// and in w the square of that light, times them too, which says how large what glows is. many: how many embers
// there are, and how many links. A link is the number of an ember, and in the upper half that of the next link in the same 8 cells, counted from 1.
struct Flying { float4 coal,shine; uint4 many; Ember each[SHOWN]; uint links[LINKS]; };
typedef texture3d<ushort,access::read_write> Heads;

kernel void noEmbers(Heads heads [[texture(0)]],device Flying& out [[buffer(1)]],uint3 g [[thread_position_in_grid]]) {
  heads.write(ushort4(0),g);
  if(all(g==0)) { out.coal=out.shine=0; out.many=0; }
}

// The same as in Volume.h: the light of a black body.
static float3 glowing(float kelvins) {
  float2 rg=exp(float2(15.7784f,16.8297f)-float2(22752.1f,26458)/max(kelvins,300.f));
  float over=max(kelvins-1480,0.f)/1000;
  return float3(rg,rg.x*over*(0.12f+0.251f*over));
}
// For each point its thousands of kelvins, how far its first layer has turned to char, kilograms of char that have burnt off a square metre of it, and the part of all wood under
// it that is gone.
constant float COUNTS=1e8f, SQUARES=1.f/16;
kernel void showSkin(constant Step& u [[buffer(0)]],device const Skin* skin [[buffer(1)]],device const Burnt* burnt [[buffer(2)]],device const Body* bodies [[buffer(3)]],
  device half4* out [[buffer(4)]],device atomic_int* sums [[buffer(5)]],uint i [[thread_position_in_grid]]) {
  Skin s=skin[i];
  Burnt x=burnt[i];
  Body b=bodies[s.body];
  float all=0, was=0;
  for(int l=0;l<LAYERS;l++) { float thick=pow(1.5f,float(l)); all+=thick; was+=x.wood[l]/WOOD*thick; }
  out[i]=half4(rounded(x.heat[0]/1000,8),round(64*(1-x.wood[0]/WOOD))/64,round(64*x.gone)/64,round(64*(1-was/all))/64);
  if(x.heat[0]<800) return;
  float3 light=s.area*glowing(x.heat[0]), size=float3(u.cells.xyz)*u.box.w;
  float3 q=(b.place.xyz+turned(b.turn,float3(s.at))-u.box.xyz)/max3(size.x,size.y,size.z);
  float much=(light.x+light.y+light.z)/3;
  float4 mine[2]={much*float4(q,dot(q,q)),float4(light,SQUARES*much*much/s.area)};
  for(uint k=0;k<8;k++) atomic_fetch_add_explicit(&sums[k],int(mine[k/4][k%4]*COUNTS+0.5f),memory_order_relaxed);
}

// Puts each ember into the list of all groups of 8 cells that its streak goes through, where rays find it.
static void link(device Flying& f,Heads heads,float4 box) {
  int3 ends=int3(heads.get_width(),heads.get_height(),heads.get_depth())-1;
  uint n=0;
  for(uint i=0;i<f.many.x;i++) {
    float3 at=(f.each[i].at.xyz-box.xyz)/box.w, wide=abs(f.each[i].speed.xyz)*(0.5f*STREAK/box.w)+1;
    int3 low=max(int3(floor((at-wide)/8)),int3(0)), high=min(int3(floor((at+wide)/8)),ends);
    for(int z=low.z;z<=high.z;z++) for(int y=low.y;y<=high.y;y++) for(int x=low.x;x<=high.x;x++) {
      if(n==LINKS) break;
      uint3 g=uint3(x,y,z);
      f.links[n]=i|uint(heads.read(g).x)<<16;
      heads.write(ushort4(++n),g);
      heads.fence();
    }
  }
  f.many.y=n;
}
constant uint LANES=256;
kernel void showEmbers(constant Step& u [[buffer(0)]],device Flying& out [[buffer(1)]],device const Ember* embers [[buffer(2)]],Heads heads [[texture(0)]],
  threadgroup uint* counts [[threadgroup(0)]],uint i [[thread_index_in_threadgroup]]) {
  const uint mine=EMBERS/LANES;
  uint n=0, first=0, all=0;
  for(uint k=0;k<mine;k++) if(embers[i*mine+k].at.w>0) n++;
  counts[i]=n;
  threadgroup_barrier(mem_flags::mem_threadgroup);
  for(uint k=0;k<LANES;k++) { if(k<i) first+=counts[k]; all+=counts[k]; }
  for(uint k=0;k<mine;k++) { Ember e=embers[i*mine+k]; if(e.at.w>0 && first<SHOWN) out.each[first++]=e; }
  for(uint k=i;k<SHOWN;k+=LANES) if(k>=all) out.each[k]={float4(0),float4(0)};
  for(uint k=i;k<LINKS;k+=LANES) out.links[k]=0;
  threadgroup_barrier(mem_flags::mem_device);
  if(i) return;
  out.many=uint4(min(all,SHOWN),0,0,0);
  float4 middle=float4(as_type<int4>(out.coal))/COUNTS, light=float4(as_type<int4>(out.shine))/COUNTS;
  float side=u.box.w*float(max3(u.cells.x,u.cells.y,u.cells.z));
  float much=(light.x+light.y+light.z)/3;
  light.w/=SQUARES;
  middle/=max(much,1e-9f);
  out.coal=much>0 ? float4(u.box.xyz+side*middle.xyz,side*sqrt(max(middle.w-dot(middle.xyz,middle.xyz),0.f))) : float4(0);
  out.shine=light;
  link(out,heads,u.box);
}
struct Then { float4 box,later; };  // the lowest corner, and the side of a cell in w; and how many seconds later
kernel void moveShown(constant Then& u [[buffer(0)]],device Flying& out [[buffer(1)]],device const Flying& from [[buffer(2)]],Heads heads [[texture(0)]],uint i [[thread_index_in_threadgroup]]) {
  for(uint k=i;k<SHOWN;k+=LANES) {
    Ember e=from.each[k];
    e.at.xyz+=u.later.x*e.speed.xyz;
    out.each[k]=e;
  }
  for(uint k=i;k<LINKS;k+=LANES) out.links[k]=0;
  threadgroup_barrier(mem_flags::mem_device);
  if(i) return;
  out.coal=from.coal; out.shine=from.shine; out.many=uint4(from.many.x,0,0,0);
  link(out,heads,u.box);
}
}
