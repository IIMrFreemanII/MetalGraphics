#include "Cloth.h"
#include "Away.h"
using namespace bodies;
using namespace cloths;
// Where edges and corners of solid bodies, and bodies that are smaller than its triangles, come between the points of a cloth: once in a small step, for each edge and each triangle of a patch that has
// something near it. What is found becomes a contact like those of the cloth with itself, by springs: which edge or corner of the body it is stays for the whole small step, how far that is and which way
// it pushes is worked out in every fine step (Cloth.metal, `holdOf`).
//
// An edge of the cloth is held by the wedge of the two faces that meet in an edge of the body, where both are as far from it: so the way out always lies between theirs. The way across both edges would
// be the same in the middle, but where they run nearly side by side it turns over at the slightest tilt, and then it pushes the cloth to the side.
#define ID uint id [[thread_position_in_grid]]

// A body as the points of a cloth see it: its form, how it is turned, where it lies in what moves it, and that.
struct Thing { Shape shape; float4 q; float3 lies,at,v,spin; uint what,owner; };
struct Seen { float3 x,goes; };    // where a point is in its axes, and how far it comes in this small step
static Seen seenBy(thread const Thing& t,State p,float H) {
  float3 arm=(float3(coarseOf(p.low,p.high))/CELL-t.at)+float3(p.at);
  Seen a;
  a.x=turn(back(t.q),arm-t.lies);
  a.goes=turn(back(t.q),(float3(p.v)-t.v-cross(t.spin,arm))*H);
  return a;
}

// Up to four places on a body that hold it, in its axes: a corner or the middle of what is round, or a place on an edge of the body, with the ways that both its faces look and where it begins and ends,
// or a capsule's line; the way out, and how far it is. None counts that is farther than `reach`, and what is only beside the cloth yet comes last.
//
// The cloth is looked at where it gets if it goes on as it does, but it may come elsewhere: what swings turns back within a small step. `off` is how far its points may be from there, and what would touch
// then counts too. Without that a contact came and went from one small step to the next, and the cloth sank in and was thrown out again for ever.
struct Holds { float3 to[4],one[4],two[4]; float2 runs[4],ends[4]; float4 out[4]; float rank[4]; uint count; float most,reach,off; };
static void add(thread Holds& all,float3 to,float3 one,float3 two,float2 runs,float2 ends,float3 n,float far,bool isBeside) {
  float rank=isBeside ? far+all.reach : far;
  if(far>=all.reach || rank>=all.most) return;
  uint k=all.count;
  if(k<4) all.count++;
  else { k=0; for(uint i=1;i<4;i++) if(all.rank[i]>all.rank[k]) k=i; }
  all.to[k]=to; all.one[k]=one; all.two[k]=two; all.runs[k]=runs; all.ends[k]=ends; all.out[k]=float4(n,far); all.rank[k]=rank;
  if(all.count==4) all.most=max(max(all.rank[0],all.rank[1]),max(all.rank[2],all.rank[3]));
}
// Where the edge from p along e crosses that from a along E, seen along the way that is across both: at which share of each, and that way. A little beyond their ends counts too, for what comes over them in
// this small step. False where they do not cross.
struct Cross { float s,q,over; float3 N; bool isBeside; };
static bool crosses(float3 p,float3 e,float3 a,float3 E,float layer,float off,thread Cross& c) {
  float3 N=cross(e,E),r=p-a;
  float own=dot(e,e),square=dot(N,N),size=dot(E,E);
  if(square<1e-6f*own*size) return false;
  c.s=-dot(cross(r,E),N)/square;
  c.q=-dot(cross(r,e),N)/square;
  c.over=min(layer*rsqrt(size),0.1f);
  c.N=N*rsqrt(square);
  c.isBeside=c.s<-0.1f || c.s>1.1f || c.q<-c.over || c.q>1+c.over;
  float2 more=min(off*float2(rsqrt(own),rsqrt(size)),0.5f);
  return c.s>=-0.1f-more.x && c.s<=1.1f+more.x && c.q>=-c.over-more.y && c.q<=1+c.over+more.y;
}
// How thick a box or a hull is behind a place on its corner or edge, against a way that leads out there, or nearly so: the faces that meet there do not count.
static float behind(thread const Shape& b,float3 at,float3 way) {
  float most=FAR;
  for(uint i=0;i<b.faces;i++) {
    float4 f=plane(b,i);
    float gap=f.w-dot(f.xyz,at),fast=-dot(f.xyz,way);
    if(gap>2e-5f && fast>1e-4f) most=min(most,gap/fast);
  }
  return most;
}
// Whether a way across E leads out between the faces that look along n1 and n2, or nearly so: `side` leads out beside the first of them.
static bool isBetween(float3 N,float3 n1,float3 n2,float3 side,float most) {
  float2 own=float2(dot(N,n1),dot(N,side)),other=float2(dot(n2,n1),dot(n2,side));
  return own.y>=-most && turned2(own,other)>=-most;
}
// The edge of the body, whose second face comes after the first as one turns to the left around E, holds the cloth's edge there. Of a wedge that is sharper than a right angle only the part counts that the
// way out leads to: the shallow way between its faces would say little about how far it is. `first` and `last` lead from its ends to where all faces that meet there are a metre farther out: by how much its
// ends move with that.
static void onEdge(float3 a,float3 E,float3 n1,float3 n2,float3 first,float3 last,thread const Cross& c,float far,thread Holds& all) {
  float3 e=E*rsqrt(dot(E,E)),l=cross(e,c.N),one=n1,two=n2;
  if(dot(n1,n2)<-0.01f) {
    if(dot(n1,c.N)<0.7071f) one=0.7071f*(c.N-l);
    if(dot(n2,c.N)<0.7071f) two=0.7071f*(c.N+l);
  }
  float q=saturate(c.q),runs=dot(cross(one,two),E);
  add(all,a+q*E,one,two,float2(-q*runs,(1-q)*runs),clamp(float2(-dot(first,e),dot(last,e)),-4.0f,4.0f),c.N,far,c.isBeside);
}
// The same for a corner of a box or a hull: by the faces that meet there, all of them as well as may be when they are more than three.
static float3 outAt(thread const Shape& b,float3 at) {
  if(b.kind==BOX) return float3(at.x<0 ? -1.0f : 1.0f,at.y<0 ? -1.0f : 1.0f,at.z<0 ? -1.0f : 1.0f);
  float3 sum=0,x=0,y=0,z=0;
  for(uint i=0;i<b.faces;i++) {
    float4 f=plane(b,i);
    if(f.w-dot(f.xyz,at)>2e-5f) continue;
    sum+=f.xyz; x+=f.x*f.xyz; y+=f.y*f.xyz; z+=f.z*f.xyz;
  }
  x.x+=1e-3f; y.y+=1e-3f; z.z+=1e-3f;
  float3 k=cross(y,z);
  return float3(dot(k,sum),dot(cross(z,x),sum),dot(cross(x,y),sum))/dot(x,k);
}
// The edge of the cloth from p along e. Its ends came there by `came` and `came`+`more`.
static void along(thread const Shape& b,float3 p,float3 e,float3 came,float3 more,float layer,thread Holds& all) {
  if(b.kind==BALL) return;
  if(b.kind==CAPSULE) {
    float3 line=float3(0,b.size.y,0);
    float2 s=closest(p,e,-line,2*line);
    float3 way=p+s.x*e-(2*s.y-1)*line;
    float far=length(way);
    add(all,float3(0),line,float3(0),float2(0,b.r),float2(0),way/max(far,1e-9f),far-b.r,false);
    return;
  }
  Cross c;
  // How far it may tilt, as a sine.
  float long_=length(e),deep=0.25f*long_,tilt=min(0.05f+all.off/long_,0.5f);
  if(b.kind!=MESH) {
    for(uint i=0;i<b.edges;i++) {
      uint4 k=edge(b,i);
      float3 a=corner(b,k.x),E=corner(b,k.y)-a;
      if(!crosses(p,e,a,E,layer,all.off,c)) continue;
      float3 n1=plane(b,k.z).xyz,n2=plane(b,k.w).xyz;
      if(dot(cross(n1,n2),E)<0) { float3 other=n1; n1=n2; n2=other; }
      if(dot(c.N,n1+n2)<0) c.N=-c.N;
      float far=dot(c.N,p-a);
      if(far>=all.reach || far<-deep || !isBetween(c.N,n1,n2,cross(E,n1)*rsqrt(dot(E,E)),tilt)) continue;
      // What is behind it may be on the other side of something thin.
      if(far<0 && -far>behind(b,a+saturate(c.q)*E,c.N)) continue;
      onEdge(a,E,n1,n2,outAt(b,a),outAt(b,a+E),c,far,all);
    }
    return;
  }
  device const float4* g=b.data;
  uint boxes=as_type<uint>(g[0].x);
  float wide=max(all.reach,deep);
  float3 low=min(p,p+e)-wide,high=max(p,p+e)+wide;
  for(uint k=0;k<boxes;) {
    float4 l=g[1+2*k],h=g[2+2*k];
    if(any(l.xyz>high) || any(h.xyz<low)) { k=as_type<uint>(l.w); continue; }
    k++;
    uint leaf=as_type<uint>(h.w),count=leaf&7;
    for(uint i=0;i<count;i++) {
      uint t=1+2*boxes+4*((leaf>>3)+i);
      uint4 lists=as_type<uint4>(g[t+3]);
      if((lists.w>>6&7)==0) continue;
      for(uint j=0;j<3;j++) {
        if((lists.w>>(6+j)&1)==0) continue;
        uint o=j==2 ? 0 : j+1;
        float4 A=g[t+j];
        float3 a=A.xyz,E=g[t+o].xyz-a;
        if(!crosses(p,e,a,E,layer,all.off,c)) continue;
        float far=dot(c.N,p-a);
        if(abs(far)>wide) continue;
        float3 n1=cross(E,g[t+(o==2 ? 0 : o+1)].xyz-a),n2=opened(as_type<uint>(A.w));
        n1*=rsqrt(dot(n1,n1));
        float3 side=cross(E,n1)*rsqrt(dot(E,E));
        bool ends=lists.w>>j&1;
        // Seen from behind, a sheet stands out where it is hollow from the front. At its own edge it is met from all around.
        if(ends) n2=-n1; else if(dot(n2,side)<0) { n1=-n1; n2=-n2; side=-side; }
        if(dot(c.N,ends ? side : n1+n2)<0) { c.N=-c.N; far=-far; }
        if(far>=all.reach) continue;
        float4 first=g[(lists[j]>>4)-1],last=g[(lists[o]>>4)-1];
        if(far<0 && -2*far>min(first.w,last.w) && far-dot(c.N,came+c.s*more)<0) continue;
        if(ends ? dot(c.N,side)<-tilt : !isBetween(c.N,n1,n2,side,tilt)) continue;
        onEdge(a,E,n1,n2,first.xyz,last.xyz,c,far,all);
      }
    }
  }
}
// The shares of the second and third corner in a place, seen from the first, and how far it is beside the triangle, as a share of that.
constant float BESIDE=0.1f;
static float3 sharesOf(float3 p,float3 u,float3 v,float3 N,float square) {
  float2 by=float2(dot(cross(p,v),N),dot(cross(u,p),N))/square;
  return float3(by,max(0.0f,max(-min(by.x,by.y),by.x+by.y-1)));
}
// The triangle at a with the sides u and v over what stands out of the body. Its corners came there by `came`, and so much more.
static void over(thread const Shape& b,float3 a,float3 u,float3 v,float3 came,float3 second,float3 third,float layer,thread Holds& all) {
  if(b.r>0) {
    // The middle of a ball, or of either end of a capsule.
    for(uint i=0;i<b.points;i++) {
      float3 c=corner(b,i),s=nearestOn(c-a,u,v),way=a+s.y*u+s.z*v-c;
      float far=length(way);
      add(all,c,float3(0),float3(0),float2(0,b.r),float2(0),way/max(far,1e-9f),far-b.r,false);
    }
    return;
  }
  float3 N=cross(u,v);
  float square=dot(N,N),longest=sqrt(max(dot(u,u),max(dot(v,v),distance_squared(u,v)))),reach=all.reach,deep=0.25f*longest;
  if(square<1e-10f*longest*longest*longest*longest) return;
  float high_=sqrt(square)/longest,tilt=min(0.05f+all.off/high_,0.5f),beside=min(BESIDE+(layer+all.off)/high_,0.5f);
  float3 n=N*rsqrt(square);
  if(b.kind!=MESH) {
    // Each corner that lies the farthest out along its way, or nearly so.
    for(uint i=0;i<b.points;i++) {
      float3 c=corner(b,i);
      float d=dot(n,a-c);
      if(abs(d)>max(reach,deep)) continue;
      float3 by=sharesOf(c-a,u,v,N,square);
      if(by.z>beside) continue;
      bool isUp=true,isDown=true;
      for(uint k=0;k<b.points && (isUp || isDown);k++) {
        float3 way=corner(b,k)-c;
        float up=dot(n,way),most=max(layer,tilt*length(way));
        if(up>most) isUp=false;
        if(-up>most) isDown=false;
      }
      for(uint side=0;side<2;side++) {
        float far=side==0 ? d : -d;
        if(!(side==0 ? isUp : isDown) || far>reach || far<-deep) continue;
        float3 m=side==0 ? n : -n;
        if(far<0 && -far>behind(b,c,m)) continue;
        add(all,c,m,m,float2(0),float2(0),m,far,by.z>0);
      }
    }
    return;
  }
  // Only what lies along the way that the triangle looks can touch it.
  device const float4* g=b.data;
  uint boxes=as_type<uint>(g[0].x);
  bool isClosed=as_type<uint>(g[0].z)!=0;
  float wide=max(reach,deep);
  float3 more=abs(n)*wide+0.15f*longest,low=min(a,min(a+u,a+v))-more,high=max(a,max(a+u,a+v))+more;
  for(uint k=0;k<boxes;) {
    float4 l=g[1+2*k],h=g[2+2*k];
    if(any(l.xyz>high) || any(h.xyz<low)) { k=as_type<uint>(l.w); continue; }
    k++;
    uint leaf=as_type<uint>(h.w),count=leaf&7;
    for(uint i=0;i<count;i++) {
      uint t=1+2*boxes+4*((leaf>>3)+i);
      uint4 lists=as_type<uint4>(g[t+3]);
      if((lists.w>>3&7)==0) continue;
      for(uint j=0;j<3;j++) {
        if((lists.w>>(3+j)&1)==0) continue;
        float3 c=g[t+j].xyz;
        float d=dot(n,a-c);
        if(abs(d)>wide) continue;
        float3 by=sharesOf(c-a,u,v,N,square);
        if(by.z>beside) continue;
        uint first=lists[j]>>4,rows=lists[j]&15;
        float4 looks=g[first-1];
        float most=clamp(layer*rsqrt(min(distance_squared(c,g[t+(j+1)%3].xyz),distance_squared(c,g[t+(j+2)%3].xyz))),tilt,0.5f);
        // Something closed is met from where it looks, a sheet from the side from which the triangle comes.
        float comes=dot(n,came+by.x*second+by.y*third);
        bool isUp=isClosed ? dot(looks.xyz,n)>=0 : d-comes>=0;
        for(uint side=0;side<(isClosed ? 1u : 2u);side++) {
          float3 m=isUp==(side==0) ? n : -n;
          float far=dot(m,a-c);
          if(far>=reach || (-2*far>looks.w && far-(isUp==(side==0) ? comes : -comes)<0)) continue;
          bool holds=true;
          for(uint q=0;q<rows && holds;q++) {
            uint4 ways=as_type<uint4>(g[first+q]);
            holds=dot(opened(ways.x),m)<=most && dot(opened(ways.y),m)<=most && dot(opened(ways.z),m)<=most && dot(opened(ways.w),m)<=most;
          }
          if(!holds) continue;
          add(all,c,m,m,float2(0),float2(0),m,far,by.z>0);
          break;
        }
      }
    }
  }
}

// What a point remembers of the last small step (`bodyClothBegin`). Its other bits may change meanwhile, these do not.
static uint lastOf(device atomic_uint* marks,uint i) { return atomic_load_explicit(marks+2*i,RELAXED)>>1&7; }
kernel void bodyClothSharp(constant Sheets& w [[buffer(0)]],constant Fabric* fabrics [[buffer(1)]],device const Patch* patches [[buffer(2)]],device const State* begun [[buffer(3)]],device const float4* s [[buffer(4)]],device const float4* dims [[buffer(5)]],
                           device const uint4* tags [[buffer(6)]],device const uint2* edges [[buffer(7)]],device const float4* geometry [[buffer(8)]],device Meet* meets [[buffer(9)]],device atomic_uint* marks [[buffer(10)]],
                           device atomic_uint* tally [[buffer(11)]],device const uint* nears [[buffer(12)]],device const uint4* tris [[buffer(13)]],device const Lent* lent [[buffer(14)]],device atomic_int* pushes [[buffer(15)]],ID) {
  uint p=id>>5,e=id&31;
  if(p>=w.count.z || nears[w.room.w*p]==NONE) return;
  Patch own=patches[p];
  uint nt=own.counts&0xff,ne=own.counts>>16&0xff,n=w.things.x,cloth=tris[own.tri].w;
  device Held* helds=(device Held*)meets;
  float H=w.step.y,thick=fabrics[cloth].thick,strays=as_type<float>(nears[w.room.w*w.count.z+p]),reach=thick+strays;
  for(uint part=0;part<2;part++) {
    // First an edge, then a triangle.
    if(e>=(part==0 ? ne : nt)) continue;
    uint3 who=part==0 ? uint3(edges[own.edge+e],0) : tris[own.tri+e].xyz;
    if(part==0) who.z=who.x;
    State A=begun[who.x],B=begun[who.y],C=begun[who.z];
    float3 U=seen(A,B),V=seen(A,C);
    float longest=sqrt(max(dot(U,U),max(dot(V,V),distance_squared(U,V))));
    // Whether anything pushed its points in the last small step.
    bool isPushed=(lastOf(marks,who.x)|lastOf(marks,who.y)|lastOf(marks,who.z))!=0;
    for(uint k=0;k<w.room.w;k++) {
      uint i=nears[w.room.w*p+k];
      if(i==NONE) break;
      if(tags[i].x==PLANE) continue;
      Thing t;
      t.shape=shapeOf(i,n,s,dims,tags,geometry);
      // So little it stands out between the points of the cloth where it is that round.
      if(t.shape.r>0 && longest*longest<4*t.shape.r*thick) continue;
      t.owner=ownerOf(i,n,s,dims);
      Lent b=lent[t.owner];
      t.at=b.at.xyz; t.v=b.v.xyz; t.spin=b.spin.xyz; t.q=b.turn; t.lies=0;
      t.what=t.owner|as_type<uint>(half2(float2(0,sqrt(fabrics[cloth].grip*s[2*n+i].w))));
      if(t.owner!=i) { t.lies=turn(t.q,dims[2*n+i].xyz); t.q=times(t.q,dims[3*n+i]); }
      Seen a=seenBy(t,A,H),c=seenBy(t,B,H),d=seenBy(t,C,H);
      // Something fast is looked for more than once on its way, or it would be found on the far side.
      float3 half_=dims[i].xyz;
      float thin=t.shape.r>0 ? t.shape.r : t.shape.kind==MESH ? 0.02f : min(half_.x,min(half_.y,half_.z)),layer=BETWEEN*thick,fast=max(length(a.goes),max(length(c.goes),length(d.goes)));
      uint rounds=uint(clamp(ceil(fast/max(0.5f*thin,1e-4f)),1.0f,4.0f));
      Holds all;
      all.count=0;
      all.most=2*reach;
      all.reach=reach;
      all.off=strays+fast;
      float time=1;
      for(uint r=1;r<=rounds && all.count==0;r++) {
        time=float(r)/float(rounds);
        float3 x=a.x+time*a.goes,u=c.x+time*c.goes-x,v=d.x+time*d.goes-x;
        if(part==0) along(t.shape,x,u,time*a.goes,time*(c.goes-a.goes),layer,all); else over(t.shape,x,u,v,time*a.goes,time*(c.goes-a.goes),time*(d.goes-a.goes),layer,all);
      }
      for(uint h=0;h<all.count;h++) {
        uint at=atomic_fetch_add_explicit(tally+SHARPS_NEW,1,RELAXED);
        if(takenBy(at+1)>w.room.z) return;
        bool isRound=t.shape.r>0,flips=part==1 && !isRound && dot(all.one[h],turn(back(t.q),cross(U,V)))<0;
        Held row;
        row.arm=packed_float3(t.lies+turn(t.q,all.to[h]));
        row.who=uint4(who.x|(part==0 ? EDGE : 0u)|(isRound ? ROUND : 0u),flips ? who.z : who.y,part==0 ? as_type<uint>(half2(all.ends[h])) : flips ? who.y : who.z,t.what);
        row.at=packed_float3((float3(coarseOf(A.low,A.high))/CELL-t.at)+(float3(A.at)-float3(row.arm)));
        row.e1=packed_float3(flips ? V : U);
        row.e2=packed_float3(part==0 ? turn(t.q,all.one[h]) : flips ? U : V);
        row.e3=packed_float3(turn(t.q,all.two[h]));
        row.from=all.runs[h].x; row.till=all.runs[h].y;
        row.push=0; row.slows=0;
        row.was=isPushed ? -EVER : 0.0f;
        helds[at]=row;
        float nears_=max(0.0f,max(-dot(all.out[h].xyz,a.goes),max(-dot(all.out[h].xyz,c.goes),-dot(all.out[h].xyz,d.goes))));
        if(all.out[h].w-layer<0.5f*NEAR) {
          if(b.at.w>0) atomic_fetch_add_explicit(pushes+8*t.owner+7,1,RELAXED);
          uint off=uint(ceil(min(SOON+1.5f*nears_,1.0f)/OFF))<<8;
          for(uint q=0;q<3;q++) atomic_fetch_max_explicit(marks+2*who[q],off|(atomic_load_explicit(marks+2*who[q],RELAXED)&0xf00000ffu),RELAXED);
        }
      }
    }
  }
}
