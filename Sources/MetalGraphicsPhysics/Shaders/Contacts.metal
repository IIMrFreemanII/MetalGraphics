#include "Bodies.h"
using namespace bodies;
// Where two bodies touch: along which way they come apart soonest, and up to eight points between them, four in a row.
//
// Round things are lines with a thickness (a ball is one without a length), all others are bodies with flat faces. How far two are apart is told by the way along which they are farthest
// apart. Things that are fast are moved along their way first, as far as they can go without touching, until they touch or the tick is over.

struct Shape {
  uint kind;
  float3 p;       // as seen from where the first of both was when the tick began
  float4 q;
  float3 size;
  float r;        // how thick a round one is around its line
  uint points,faces,edges;
  device const float4* data;
};
static Shape shapeOf(uint i,uint n,device const float4* s,device const float4* dims,device const uint4* tags,device const float4* geometry) {
  Shape a;
  a.kind=tags[i].x;
  a.p=s[i].xyz;
  a.q=s[n+i];
  a.size=dims[i].xyz;
  a.r=a.kind==BALL || a.kind==CAPSULE ? a.size.x : 0.0f;
  a.data=geometry+tags[i].y;
  if(a.kind==HULL) { a.points=uint(a.data[0].x); a.faces=uint(a.data[0].y); a.edges=uint(a.data[0].z); }
  else if(a.kind==BOX) { a.points=8; a.faces=6; a.edges=12; }
  else { a.points=a.kind==CAPSULE ? 2 : 1; a.faces=0; a.edges=a.kind==CAPSULE ? 1 : 0; }
  return a;
}
// The corners, faces and edges of a flat one, in its own axes. A box has them in its numbers, any other in a list.
static float3 corner(thread const Shape& a,uint i) {
  if(a.kind==BOX) return a.size*float3(i&1 ? 1.0f : -1.0f,i&2 ? 1.0f : -1.0f,i&4 ? 1.0f : -1.0f);
  if(a.kind==HULL) return a.data[1+i].xyz;
  return float3(0,a.points<2 ? 0.0f : i==0 ? -a.size.y : a.size.y,0);
}
static float4 plane(thread const Shape& a,uint i) {
  if(a.kind==HULL) return a.data[1+a.points+i];
  uint k=i>>1;
  float side=i&1 ? 1.0f : -1.0f;
  return float4(k==0 ? side : 0.0f,k==1 ? side : 0.0f,k==2 ? side : 0.0f,a.size[k]);
}
// Its two ends, and the two faces that meet there.
static uint4 edge(thread const Shape& a,uint i) {
  if(a.kind==HULL) return uint4(a.data[1+a.points+a.faces+i]);
  if(a.kind!=BOX) return uint4(0,1,0,0);
  uint k=i>>2,u=(k+1)%3,v=(k+2)%3,x=i&1,y=i>>1&1,from=(x<<u)|(y<<v);
  return uint4(from,from|(1u<<k),2*u+x,2*v+y);
}
// The corner that is farthest against a way in its own axes.
static uint lowest(thread const Shape& a,float3 l) {
  if(a.kind==BOX) return (l.x<0 ? 1u : 0u)|(l.y<0 ? 2u : 0u)|(l.z<0 ? 4u : 0u);
  uint best=0;
  float least=FAR;
  for(uint i=0;i<a.points;i++) { float x=dot(l,corner(a,i)); if(x<least) { least=x; best=i; } }
  return best;
}
// Where a shape begins along a way.
static float low(thread const Shape& a,float3 m) {
  float3 l=turn(back(a.q),m);
  float c=dot(m,a.p);
  if(a.kind==BOX) return c-dot(abs(l),a.size);
  if(a.kind!=HULL) return c-(a.kind==CAPSULE ? abs(l.y)*a.size.y : 0.0f)-a.r;
  float least=FAR;
  for(uint i=0;i<a.points;i++) least=min(least,dot(l,a.data[1+i].xyz));
  return c+least;
}
// Where two lines, p+su and q+tv, come closest: s and t, from 0 to 1.
static float2 closest(float3 p,float3 u,float3 q,float3 v) {
  float3 r=p-q;
  float a=dot(u,u),e=dot(v,v),f=dot(v,r),c=dot(u,r);
  if(a<1e-14f && e<1e-14f) return float2(0,0);
  if(a<1e-14f) return float2(0,saturate(f/e));
  if(e<1e-14f) return float2(saturate(-c/a),0);
  float b=dot(u,v),d=a*e-b*b,s=d>1e-6f*a*e ? saturate((b*f-c*e)/d) : 0.5f,t=(b*s+f)/e;
  if(t<0) { t=0; s=saturate(-c/a); } else if(t>1) { t=1; s=saturate((b-c)/a); }
  return float2(s,t);
}
static float turned2(float2 a,float2 b) { return a.x*b.y-a.y*b.x; }

// How far two shapes are apart along n, which leads from the second to the first, and what says so.
struct Apart { float gap; float3 n; uint kind,i,j; float3 at; };
constant uint FIRST=0, SECOND=1, EDGES=2, SPOT=3;   // a face of the first, one of the second, an edge of each, or two points that are known
// What a face says stands until something else says this much more: else two that say the same would take turns.
constant float LEAD=0.0002f;

static Apart lines(thread const Shape& a,thread const Shape& b) {
  float3 u=turn(a.q,float3(0,a.kind==CAPSULE ? a.size.y : 0.0f,0)),v=turn(b.q,float3(0,b.kind==CAPSULE ? b.size.y : 0.0f,0));
  float2 t=closest(a.p-u,2*u,b.p-v,2*v);
  float3 x=a.p+u*(2*t.x-1),y=b.p+v*(2*t.y-1),d=x-y;
  Apart r;
  r.n=unit(d,unit(cross(u,v),float3(0,1,0)));
  r.gap=length(d)-a.r-b.r;
  r.kind=SPOT; r.i=0; r.j=0;
  r.at=0.5f*(x-r.n*a.r+y+r.n*b.r);
  return r;
}
// A round one and a flat one, in the axes of the flat one.
static Apart roundOnFlat(thread const Shape& a,thread const Shape& b) {
  float4 to=back(b.q);
  float3 middle=turn(to,a.p-b.p),u=turn(times(to,a.q),float3(0,a.kind==CAPSULE ? a.size.y : 0.0f,0)),P=middle-u,Q=middle+u;
  float most=-FAR,from=0,till=1,farP=-FAR,farQ=-FAR;
  uint face=0,faceP=0,faceQ=0;
  bool through=true;
  for(uint f=0;f<b.faces;f++) {
    float4 m=plane(b,f);
    float x=dot(m.xyz,P)-m.w,y=dot(m.xyz,Q)-m.w,z=min(x,y);
    if(z>most) { most=z; face=f; }
    if(x>farP) { farP=x; faceP=f; }
    if(y>farQ) { farQ=y; faceQ=f; }
    if(x>0 && y>0) through=false;
    else if(x>0) from=max(from,x/(x-y));
    else if(y>0) till=min(till,x/(x-y));
  }
  Apart r;
  r.i=0; r.j=face; r.at=0;
  if(through && from<=till) {
    // Its line goes through the other: out by the face that is nearest.
    r.kind=SECOND;
    r.gap=most-a.r;
    r.n=turn(b.q,plane(b,face).xyz);
    return r;
  }
  float least=FAR;
  float3 n=float3(0,1,0),at=0;
  for(uint k=0;k<a.points;k++) {
    float far=k ? farQ : farP;
    float3 m=plane(b,k ? faceQ : faceP).xyz,x=(k ? Q : P)-m*far;
    if(far<=0 || far>=least) continue;
    bool in=true;
    for(uint f=0;f<b.faces && in;f++) { float4 o=plane(b,f); in=dot(o.xyz,x)-o.w<1e-5f; }
    if(in) { least=far; n=m; at=x; }
  }
  for(uint k=0;k<b.edges;k++) {
    uint4 e=edge(b,k);
    float3 c=corner(b,e.x),v=corner(b,e.y)-c;
    float2 t=closest(P,Q-P,c,v);
    float3 x=c+v*t.y,d=P+(Q-P)*t.x-x;
    float l=length(d);
    if(l<least-1e-6f && l>1e-7f) { least=l; n=d/l; at=x; }
  }
  r.kind=SPOT;
  r.gap=least-a.r;
  r.n=turn(b.q,n);
  r.at=b.p+turn(b.q,at)+r.n*(0.5f*r.gap);
  return r;
}
static Apart flats(thread const Shape& a,thread const Shape& b) {
  Apart r;
  r.gap=-FAR; r.n=float3(0,1,0); r.kind=FIRST; r.i=0; r.j=0; r.at=0;
  float3 d=b.p-a.p;
  // Of the two sides of a box only the one toward the other says something, when that is a box too.
  bool even=a.kind==BOX && b.kind==BOX;
  for(uint f=0;f<a.faces;f++) {
    float4 l=plane(a,f);
    float3 m=turn(a.q,l.xyz);
    if(even && dot(m,d)<0) continue;
    float gap=low(b,m)-dot(m,a.p)-l.w;
    if(gap>r.gap) { r.gap=gap; r.n=-m; r.i=f; }
  }
  float lead=r.gap+LEAD;
  for(uint f=0;f<b.faces;f++) {
    float4 l=plane(b,f);
    float3 m=turn(b.q,l.xyz);
    if(even && dot(m,d)>0) continue;
    float gap=low(a,m)-dot(m,b.p)-l.w;
    if(gap>lead) { lead=gap; r.gap=gap; r.n=m; r.kind=SECOND; r.j=f; }
  }
  lead=r.gap+LEAD;
  if(even) {
    for(uint i=0;i<3;i++) for(uint j=0;j<3;j++) {
      float3 l=cross(turn(a.q,float3(i==0,i==1,i==2)),turn(b.q,float3(j==0,j==1,j==2)));
      float size=length(l);
      if(size<0.005f) continue;
      l/=size;
      if(dot(l,d)<0) l=-l;
      float3 x=turn(back(a.q),l),y=turn(back(b.q),l);
      float gap=dot(l,d)-dot(abs(x),a.size)-dot(abs(y),b.size);
      if(gap<=lead) continue;
      lead=gap;
      r.gap=gap; r.n=-l; r.kind=EDGES;
      // The edges that meet: those through the corners that are farthest that way.
      uint c=lowest(a,-x),e=lowest(b,y);
      r.i=4*i+((c>>(i+1)%3)&1)+2*((c>>(i+2)%3)&1);
      r.j=4*j+((e>>(j+1)%3)&1)+2*((e>>(j+2)%3)&1);
    }
    return r;
  }
  // Two edges can only keep two bodies apart when the arcs between the normals of their faces cross on the ball of all ways (Gregorius 2013). In the axes of the second.
  float4 to=times(back(b.q),a.q);
  float3 middle=turn(back(b.q),a.p-b.p);
  for(uint i=0;i<a.edges;i++) {
    uint4 e=edge(a,i);
    float3 A=turn(to,plane(a,e.z).xyz),B=turn(to,plane(a,e.w).xyz),x=cross(B,A),p=middle+turn(to,corner(a,e.x)),u=middle+turn(to,corner(a,e.y))-p;
    for(uint j=0;j<b.edges;j++) {
      uint4 g=edge(b,j);
      float3 C=-plane(b,g.z).xyz,D=-plane(b,g.w).xyz,y=cross(D,C);
      float cba=dot(C,x),dba=dot(D,x),adc=dot(A,y),bdc=dot(B,y);
      if(cba*dba>=0 || adc*bdc>=0 || cba*bdc<=0) continue;
      float3 q=corner(b,g.x),v=corner(b,g.y)-q,l=cross(u,v);
      float size=length(l);
      if(size<0.005f*length(u)*length(v)) continue;
      l/=size;
      if(dot(l,p-middle)<0) l=-l;
      if(dot(l,q-p)<=lead) continue;
      // Where two arcs only just miss each other rounding can take them for some that cross. So both are asked how far they reach.
      float3 m=turn(b.q,l);
      float gap=low(b,m)+low(a,-m);
      if(gap<=lead) continue;
      lead=gap;
      r.gap=gap; r.n=-m; r.kind=EDGES; r.i=i; r.j=j;
    }
  }
  return r;
}
static Apart apart(thread const Shape& a,thread const Shape& b) {
  if(b.kind==PLANE) {
    Apart r;
    r.n=turn(b.q,float3(0,1,0));
    r.gap=low(a,r.n)-dot(r.n,b.p);
    r.kind=SECOND; r.i=0; r.j=0; r.at=0;
    return r;
  }
  if(b.kind<BOX) return lines(a,b);
  return a.kind<BOX ? roundOnFlat(a,b) : flats(a,b);
}
// The point between two shapes that says how far they are apart, half way between both.
static float3 witness(thread const Shape& a,thread const Shape& b,thread const Apart& r) {
  if(r.kind==SPOT) return r.at;
  if(r.kind==FIRST) return b.p+turn(b.q,corner(b,lowest(b,turn(back(b.q),-r.n))))+r.n*(b.r+0.5f*r.gap);
  if(r.kind==SECOND) return a.p+turn(a.q,corner(a,lowest(a,turn(back(a.q),r.n))))-r.n*(a.r+0.5f*r.gap);
  uint4 e=edge(a,r.i),f=edge(b,r.j);
  float3 p=a.p+turn(a.q,corner(a,e.x)),u=a.p+turn(a.q,corner(a,e.y))-p,q=b.p+turn(b.q,corner(b,f.x)),v=b.p+turn(b.q,corner(b,f.y))-q;
  float2 t=closest(p,u,q,v);
  return 0.5f*(p+u*t.x+q+v*t.y);
}

// MARK: the points

// Places across the normal, half way along it between both, and how far these are apart there.
struct Spots { float4 at[24]; uint count; float most; };   // none that are farther apart than that
static void add(thread Spots& all,float2 at,float first,float second) {
  float gap=first-second;
  if(gap>all.most) return;
  uint k=0;
  while(k<all.count && distance_squared(all.at[k].xy,at)>=1e-8f) k++;
  if(k<all.count ? gap>=all.at[k].w : k==24) return;
  all.at[k]=float4(at,0.5f*(first+second),gap);
  if(k==all.count) all.count++;
}
constant float STEEP=0.1f;    // a face that looks less than this along the normal is where a body ends, and none to lie on
constant float LEVEL=0.02f;   // one that looks at least this much along it can be one of those that touch
// How far along n a flat one begins and ends, seen from a point in its own axes. Where it is not at all the first is more than the second.
static float2 through(thread const Shape& a,float3 p,float3 n) {
  float from=-FAR,till=FAR;
  for(uint f=0;f<a.faces;f++) {
    float4 m=plane(a,f);
    float left=m.w-dot(m.xyz,p),along=dot(m.xyz,n);
    if(abs(along)<STEEP) { if(left<-1e-5f-1e-6f*abs(m.w)) return float2(FAR,-FAR); }
    else if(along>0) till=min(till,left/along);
    else from=max(from,left/along);
  }
  return float2(from,till);
}
// Where two bodies lie on each other: at the corners of either that are over the other, and where their edges cross, as seen along the normal, which leads from the second to the first. All
// corners and edges count that are near enough, not only those of one face: what is nearly flat has several faces, and one that lies on some of them would tip from one to the next.
static void meet(thread const Shape& a,thread const Shape& b,float3 N,float3 t,float3 u,thread Spots& all) {
  // In the axes of the second.
  float4 to=back(b.q),q=times(to,a.q);
  float3 n=turn(to,N),x=turn(to,t),y=turn(to,u),m=turn(back(q),n),middle=turn(to,a.p-b.p)-n*a.r;
  float2 at=float2(dot(b.p,t),dot(b.p,u));
  float base=dot(b.p,N),top=-low(b,-N)-base+all.most,bottom=low(a,N)-base-all.most;
  uint seen=0;
  for(uint i=0;i<a.edges;i++) {
    uint4 e=edge(a,i);
    if(a.faces>0 && min(dot(plane(a,e.z).xyz,m),dot(plane(a,e.w).xyz,m))>-LEVEL) continue;
    float3 p=middle+turn(q,corner(a,e.x)),d=middle+turn(q,corner(a,e.y))-p;
    float height=dot(p,n),more=dot(d,n);
    if(height+min(0.0f,more)>top) continue;
    for(uint k=0;k<2;k++) {
      uint c=k ? e.y : e.x;
      float z=k ? height+more : height;
      if(z>top || (seen>>c&1)) continue;
      seen|=1u<<c;
      float3 v=k ? p+d : p;
      float2 h=through(b,v,n);
      if(h.x<=h.y) add(all,at+float2(dot(v,x),dot(v,y)),base+z,base+z+h.y);
    }
    for(uint j=0;j<b.edges;j++) {
      uint4 g=edge(b,j);
      float3 o=corner(b,g.x),w=corner(b,g.y)-o;
      float under=dot(o,n),rise=dot(w,n);
      if(under+max(0.0f,rise)<bottom) continue;
      float3 over=cross(d,w),r=o-p;
      float by=dot(n,over);
      if(by*by<1e-10f*dot(d,d)*dot(w,w)) continue;
      float s=dot(n,cross(r,w))/by,f=dot(n,cross(r,d))/by;
      if(s<0 || s>1 || f<0 || f>1 || max(dot(plane(b,g.z).xyz,n),dot(plane(b,g.w).xyz,n))<LEVEL) continue;
      float3 v=p+d*s;
      add(all,at+float2(dot(v,x),dot(v,y)),base+height+more*s,base+under+rise*f);
    }
  }
  if(a.faces==0) return;
  seen=0;
  for(uint j=0;j<b.edges;j++) {
    uint4 g=edge(b,j);
    if(max(dot(plane(b,g.z).xyz,n),dot(plane(b,g.w).xyz,n))<LEVEL) continue;
    for(uint k=0;k<2;k++) {
      uint c=k ? g.y : g.x;
      if(seen>>c&1) continue;
      seen|=1u<<c;
      float3 v=corner(b,c);
      float z=dot(v,n);
      if(z<bottom) continue;
      float2 h=through(a,turn(back(q),v-middle),m);
      if(h.x<=h.y) add(all,at+float2(dot(v,x),dot(v,y)),base+z+h.x,base+z);
    }
  }
}

#define RELAXED memory_order_relaxed
// The rows that a body had with `other` in the last tick: its pairs lie in the order of their numbers.
static uint2 sought(device const uint2* spans,device const uint4* pairs,uint i,uint other) {
  uint from=spans[i].x,till=from+spans[i].y,end=till;
  while(from<till) { uint k=(from+till)>>1; if(pairs[k].y<other) from=k+1; else till=k; }
  return from<end && pairs[from].y==other ? pairs[from].zw : uint2(NONE);
}
constant uint MANY=8;

kernel void bodyMeet(constant World& w [[buffer(0)]],device const float4* s [[buffer(1)]],device const float4* dims [[buffer(2)]],device const uint4* tags [[buffer(3)]],
  device const float4* geometry [[buffer(4)]],device atomic_uint* ctl [[buffer(5)]],device uint4* pairs [[buffer(6)]],device Row* rows [[buffer(7)]],device Marks* marks [[buffer(8)]],
  device const uint2* oldSpans [[buffer(9)]],device const uint4* oldPairs [[buffer(10)]],device const Row* oldRows [[buffer(11)]],device const Marks* oldMarks [[buffer(12)]],
  device atomic_uint* used [[buffer(13)]],device uint2* fresh [[buffer(14)]],device Arms* arms [[buffer(15)]],uint id [[thread_position_in_grid]]) {
  if(id>=atomic_load_explicit(ctl+PAIRS,RELAXED)) return;
  uint n=w.count.x,i=pairs[id].x,j=pairs[id].y;
  pairs[id].z=NONE;
  pairs[id].w=NONE;
  // The rounder one is the first, and of two alike the lower: so it is the same every tick.
  uint ki=tags[i].x==PLANE ? 9u : tags[i].x,kj=tags[j].x==PLANE ? 9u : tags[j].x;
  if(kj<ki || (kj==ki && j<i)) { uint k=i; i=j; j=k; }
  float3 origin=s[i].xyz;
  Shape a=shapeOf(i,n,s,dims,tags,geometry),b=shapeOf(j,n,s,dims,tags,geometry);
  a.p=0;
  b.p-=origin;
  // Who moves, and how: what a group holds goes with it.
  uint ca=ownerOf(i,n,s,dims),cb=ownerOf(j,n,s,dims);
  float dt=w.grid.z;
  float3 va=s[2*n+ca].xyz,wa=s[3*n+ca].xyz,vb=s[2*n+cb].xyz,wb=s[3*n+cb].xyz,armA=s[i].xyz-s[ca].xyz,armB=s[j].xyz-s[cb].xyz;
  float3 fall=w.pull.xyz*dt,fallA=s[ca].w!=0 ? fall : float3(0),fallB=s[cb].w!=0 ? fall : float3(0);
  if(s[ca].w!=0) va+=fall;
  if(s[cb].w!=0) vb+=fall;
  float3 travel=(va+cross(wa,armA)-vb-cross(wb,armB))*dt;
  float reachA=dims[n+i].w,reachB=dims[n+j].w;
  float swing=((a.kind==BALL ? 0.0f : length(wa)*reachA)+(b.kind==BALL || b.kind==PLANE ? 0.0f : length(wb)*reachB))*dt;

  Apart r=apart(a,b);
  float time=0;
  for(uint k=0;k<8 && r.gap>NEAR;k++) {
    float closing=-dot(r.n,travel);
    if(r.gap-closing*(1-time)>NEAR+swing) return;
    if(closing<=0) break;
    float next=time+(r.gap-0.25f*NEAR)/closing;
    if(next>1) break;
    time=next;
    a.p=travel*time;
    r=apart(a,b);
  }
  if(r.gap>NEAR+swing) return;

  float3 N=r.n,t=beside(N),u=cross(N,t);
  float moved=dot(N,travel)*time;
  Spots all;
  all.count=0;
  all.most=NEAR+swing+max(0.0f,-dot(N,travel))*(1-time);
  if(b.kind==PLANE) {
    float z=dot(N,b.p);
    if(a.kind!=BALL) for(uint k=0;k<a.points;k++) {
      float3 x=a.p+turn(a.q,corner(a,k))-N*a.r;
      add(all,float2(dot(x,t),dot(x,u)),dot(x,N),z);
    }
  } else if(a.kind==CAPSULE && b.kind==CAPSULE) {
    // Beside each other: where both begin and end.
    float3 x=turn(a.q,float3(0,1,0)),y=turn(b.q,float3(0,1,0));
    if(abs(dot(x,y))>0.98f) {
      float middle=dot(x,b.p-a.p),half_=abs(dot(x,y))*b.size.y,from=max(-a.size.y,middle-half_),till=min(a.size.y,middle+half_);
      if(from<till) for(uint k=0;k<2;k++) {
        float3 p=a.p+x*(k ? till : from),q=b.p+y*clamp(dot(p-b.p,y),-b.size.y,b.size.y);
        p-=N*a.r; q+=N*b.r;
        add(all,float2(dot(p,t),dot(p,u)),dot(p,N),dot(q,N));
      }
    }
  } else if(b.kind>=BOX && a.kind!=BALL) meet(a,b,N,t,u,all);
  // Only what touches now, or will within this tick.
  float least=FAR;
  uint many=0;
  for(uint k=0;k<all.count;k++) {
    float4 x=all.at[k];
    float3 p=t*x.x+u*x.y+N*x.z;
    float closing=-dot(N,va+cross(wa,p-a.p+armA)-vb-cross(wb,p-b.p+armB))*dt;
    least=min(least,x.w);
    if(x.w-moved<=NEAR+max(0.0f,closing)) all.at[many++]=x;
  }
  all.count=many;
  if(many==0 || least>r.gap+0.5f*NEAR) {
    float3 p=witness(a,b,r);
    float closing=-dot(N,va+cross(wa,p-a.p+armA)-vb-cross(wb,p-b.p+armB))*dt;
    if(r.gap-moved<=NEAR+max(0.0f,closing)) {
      if(all.count==24) all.count--;
      all.at[all.count]=float4(dot(p,t),dot(p,u),dot(p,N),r.gap);
      all.count++;
    }
  }
  if(all.count==0) return;

  // What touched a tick ago.
  uint2 past=sought(oldSpans,oldPairs,pairs[id].x,pairs[id].y);
  if(past.x==NONE) past=sought(oldSpans,oldPairs,pairs[id].y,pairs[id].x);
  uint colours[2]={PALE,PALE},known=0,from[MANY];
  float3 pastA[MANY],pastB[MANY];
  float reach=b.kind==PLANE ? reachA : min(reachA,reachB),apartAt=(0.15f*reach)*(0.15f*reach);
  for(uint r=0;r<2;r++) {
    uint at=r==0 ? past.x : past.y;
    if(at==NONE) continue;
    uint z=oldRows[at].code.z;
    if(colourOf(z)<LAST) colours[r]=colourOf(z);
    if(dot(oldRows[at].normal.xyz,N)<=0.9f) continue;
    for(uint k=0;k<pointsOf(z);k++) {
      pastA[known]=float3(oldMarks[at].a[k].xyz)*reachA;
      pastB[known]=float3(oldMarks[at].b[k].xyz)*reachB;
      from[known]=4*at+k;
      known++;
    }
  }
  // Of more than four the first row gets those that span the most, and of two that span the same the one that was there before. The second gets what is farthest from all those: something
  // that lies on five corners tips when one is left out.
  float4 to=back(a.q),into=back(b.q);
  uint goes=w.grid.w==0 ? 0 : a.kind>=BOX ? 1 : b.kind==BALL || b.kind==CAPSULE ? 3 : 2;
  uint chosen[MANY],count=min(all.count,MANY),first=min(count,4u);
  for(uint k=0;k<MANY;k++) chosen[k]=k;
  if(all.count>(goes>1 ? 2u : 4u)) {
    uint before=0;
    for(uint k=0;k<all.count;k++) {
      float3 p=t*all.at[k].x+u*all.at[k].y+N*all.at[k].z,x=turn(to,p-a.p),y=turn(into,p-b.p);
      for(uint m=0;m<known;m++) if(distance_squared(x,pastA[m])<0.05f*apartAt || (b.kind!=PLANE && distance_squared(y,pastB[m])<0.05f*apartAt)) before|=1u<<k;
    }
    float best=-FAR;
    for(uint k=0;k<all.count;k++) { float x=-all.at[k].w+(before>>k&1 ? 0.1f*NEAR : 0.0f); if(x>best) { best=x; chosen[0]=k; } }
    float2 p=all.at[chosen[0]].xy;
    best=-FAR;
    for(uint k=0;k<all.count;k++) { float x=distance_squared(all.at[k].xy,p)*(before>>k&1 ? 1.2f : 1.0f); if(x>best) { best=x; chosen[1]=k; } }
    float2 q=all.at[chosen[1]].xy;
    // A round one lies along a line.
    if(goes>1) first=count=2;
    else {
    best=-FAR;
    for(uint k=0;k<all.count;k++) { float x=abs(turned2(q-p,all.at[k].xy-p))*(before>>k&1 ? 1.2f : 1.0f); if(x>best) { best=x; chosen[2]=k; } }
    float2 o=all.at[chosen[2]].xy;
    float way=turned2(q-p,o-p)<0 ? -1.0f : 1.0f;
    best=1e-9f;
    first=3;
    for(uint k=0;k<all.count;k++) {
      float2 c=all.at[k].xy;
      // How far beyond the nearest edge of the three, by the area that it adds.
      float x=-min(min(way*turned2(q-p,c-p),way*turned2(o-q,c-q)),way*turned2(p-o,c-o))*(before>>k&1 ? 1.2f : 1.0f);
      if(x>best) { best=x; chosen[3]=k; first=4; }
    }
    // What touches comes before what is only near.
    count=first;
    for(uint r=first;r<min(all.count,first+4);r++) {
      best=1e-8f;
      uint next=MANY;
      for(uint k=0;k<all.count;k++) {
        float x=FAR;
        for(uint m=0;m<count;m++) x=min(x,distance_squared(all.at[k].xy,all.at[chosen[m]].xy));
        x*=(before>>k&1 ? 1.2f : 1.0f)*(all.at[k].w<=0 ? 4.0f : 1.0f);
        if(x>best) { best=x; chosen[count]=k; next=k; }
      }
      if(next==MANY) break;
      count++;
    }
    }
  }

  uint lines=count>first ? 2 : 1,place=atomic_fetch_add_explicit(ctl+ROWS,lines,RELAXED);
  if(place+lines>w.room.y) { atomic_fetch_or_explicit(ctl+HALT,MORE_ROWS,RELAXED); return; }
  uint taken=0,sunk=0,seen=0;
  float deepest=0,bounce=max(s[3*n+i].w,s[3*n+j].w);
  bool bounces=false;
  for(uint k=0;k<count;k++) {
    uint row=k<first ? place : place+1,at=k<first ? k : k-first;
    float4 x=all.at[chosen[k]];
    float3 p=t*x.x+u*x.y+N*x.z,ra=p-a.p,rb=p-b.p;
    // How fast they come apart when they meet: until then gravity has not pulled for all of the tick.
    float gap=x.w-moved,fast=dot(N,va+cross(wa,ra+armA)-vb-cross(wb,rb+armB)-(1-time)*(fallA-fallB));
    float3 inA=turn(to,ra),inB=turn(into,rb);
    // The only point of a round one stays the same while it rolls.
    float best=apartAt;
    uint which=MANY;
    for(uint m=0;m<known;m++) if(!(taken>>m&1)) {
      float d=distance_squared(inA,pastA[m]);
      if(b.kind!=PLANE) d=min(d,distance_squared(inB,pastB[m]));
      if(d<best || (known==1 && count==1 && a.kind<BOX)) { best=d; which=m; }
    }
    float4 push=0;
    if(which<MANY) {
      taken|=1u<<which;
      seen++;
      push=oldRows[from[which]>>2].push[from[which]&3];
      push.xyz-=N*dot(N,push.xyz);
    }
    arms[row].ra[at]=float4(ra+armA,gap);
    arms[row].rb[at]=float4(rb+armB,fast);
    rows[row].push[at]=push;
    marks[row].a[at]=half4(float4(inA/reachA,0));
    marks[row].b[at]=half4(float4(b.kind==PLANE ? float3(0) : inB/reachB,0));
    deepest=max(deepest,-gap);
    if(gap<-NEAR) sunk++;
    if(bounce>0 && fast<-0.7f) bounces=true;
  }
  if(goes>1) {
    arms[place].ra[3].w=max(dims[4*n+i].x,dims[4*n+j].x)*(goes>2 ? a.r*b.r/(a.r+b.r) : a.r);
    rows[place].push[3]=past.x!=NONE && goesOf(oldRows[past.x].code.z)>1 ? oldRows[past.x].push[3] : float4(0);
  }
  for(uint r=0;r<lines;r++) {
    // The number of a row is its own, whichever thread makes it.
    uint row=place+r,colour=colours[r],number=r==0 ? i<<16|j : j<<16|i;
    if(colour==PALE) {
      uint k=atomic_fetch_add_explicit(ctl+FRESH,1,RELAXED);
      fresh[k]=uint2(row,shuffle(number));
    } else {
      if(s[ca].w>0) atomic_fetch_or_explicit(used+ca,1u<<colour,RELAXED);
      if(s[cb].w>0) atomic_fetch_or_explicit(used+cb,1u<<colour,RELAXED);
    }
    rows[row].code=uint4(ca|cb<<16,number,(r==0 ? first : count-first)|colour<<8|goes<<14|uint(saturate(bounce)*65535)<<16,0);
    rows[row].normal=float4(N,sqrt(s[2*n+i].w*s[2*n+j].w));
  }
  pairs[id].z=place;
  if(lines>1) pairs[id].w=place+1;
  // Its bits only grow with it above 0: those of -0 are more than any.
  if(deepest>0) atomic_fetch_max_explicit(ctl+DEEP,as_type<uint>(deepest),RELAXED);
  atomic_fetch_add_explicit(ctl+POINTS,count,RELAXED);
  atomic_fetch_add_explicit(ctl+KNOWN,seen,RELAXED);
  if(sunk>0) atomic_fetch_add_explicit(ctl+SUNK,sunk,RELAXED);
  if(bounces) atomic_fetch_or_explicit(ctl+BOUNCES,1,RELAXED);
}
