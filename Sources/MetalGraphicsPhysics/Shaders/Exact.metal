#include "Exact.h"
using namespace bodies;
// Where bodies touch things that are met as they are, with holes and hollows: stairs, ground with hills, bowls, cups, rings (docs/Physics.md ▸ Exact shapes).
//
// What has flat faces or a thickness meets each triangle near it by itself, as two bodies meet in Contacts.metal. But a triangle is a part of a surface: at its edges and corners that only
// pushes in ways between those of the triangles that meet there. So what slides over a floor of many triangles does not catch on the edges between them.
//
// What is loose is met by places on its surface and the distances around it: places of either are looked up in the distances of the other. One that is fast is followed on its way until it
// touches, so it does not go through anything either.
//
// One thread alone would take far too long for a crate that lies on twenty thousand small triangles. So each pair is shared out first (bodyShare): into stretches of the tree of what stands, or
// of the bunches of places of what is loose. Each part is worked out by itself (bodyTouchMesh, bodyTouchField), and what they found is put together in their order (bodySettle): the same bits
// every time.

// MARK: triangles

// A triangle in the axes of the first, from its middle.
struct Face {
  float3 v[3],n;     // its corners, and the way that it looks
  float3 out[3];     // away from it beside each edge, from a corner to the next
  float3 side[3];    // how its neighbour looks across that edge
  uint lists[3];     // where edges lead from each corner
  uint open;         // a bit for each edge without a neighbour: there `side` is the same as `out`
  float low;         // where the first begins along n
};
static void cornersAt(thread const Meeting& m,uint t,thread Face& f) {
  device const float4* g=m.b.data;
  uint at=1+2*as_type<uint>(g[0].x)+4*t;
  float3 a=g[at].xyz,x=turn(m.q,g[at+1].xyz-a),y=turn(m.q,g[at+2].xyz-a);
  f.v[0]=m.middle+turn(m.q,a);
  f.v[1]=f.v[0]+x;
  f.v[2]=f.v[0]+y;
  f.n=unit(cross(x,y),float3(0,1,0));
  f.out[0]=normalize(cross(x,f.n));
  f.out[1]=normalize(cross(y-x,f.n));
  f.out[2]=normalize(cross(f.n,y));
}
static void edgesAt(thread const Meeting& m,uint t,thread Face& f) {
  device const float4* g=m.b.data;
  uint at=1+2*as_type<uint>(g[0].x)+4*t;
  uint4 d=as_type<uint4>(g[at+3]);
  f.side[0]=turn(m.q,opened(as_type<uint>(g[at].w)));
  f.side[1]=turn(m.q,opened(as_type<uint>(g[at+1].w)));
  f.side[2]=turn(m.q,opened(as_type<uint>(g[at+2].w)));
  f.lists[0]=d.x; f.lists[1]=d.y; f.lists[2]=d.z;
  f.open=d.w;
}
// The other side of a sheet.
static void turnSides(thread Face& f) { for(uint e=0;e<3;e++) if(!(f.open>>e&1)) f.side[e]=-f.side[e]; }
static void turnOver(thread Face& f) { f.n=-f.n; turnSides(f); }
static void shift(thread Face& f,float3 by) { f.v[0]+=by; f.v[1]+=by; f.v[2]+=by; }
// How much the surface stands out at an edge: the sine of the angle by which it turns away there.
static float standsOut(thread const Face& f,uint e) { return dot(f.side[e],f.out[e]); }
// Whether it pushes along n at an edge: that has to lie between how it looks on both sides.
static bool edgePushes(thread const Face& f,uint e,float3 n,float most) {
  if(dot(n,f.n)>FLAT) return true;
  float2 own=float2(dot(n,f.n),dot(n,f.out[e])),other=float2(dot(f.side[e],f.n),dot(f.side[e],f.out[e]));
  return own.y>-most && turned2(own,other)>-most && (own.x>0 || other.x<0);
}
// And at a corner: no edge may lead on along n.
static bool cornerPushes(thread const Meeting& m,thread const Face& f,uint c,float3 n,float most) {
  float3 l=turn(back(m.q),n);
  uint from=f.lists[c]>>4,count=f.lists[c]&15;
  for(uint k=0;k<count;k++) {
    uint4 ways=as_type<uint4>(m.b.data[from+k]);
    for(uint i=0;i<4;i++) if(dot(opened(ways[i]),l)>most) return false;
  }
  return true;
}
// Whether a place is over it, or as good as.
static bool isOver(thread const Face& f,float3 p) {
  return dot(f.out[0],p-f.v[0])<1e-5f && dot(f.out[1],p-f.v[1])<1e-5f && dot(f.out[2],p-f.v[2])<1e-5f;
}
// Which part of a line from p along d is over it. None when the first is more than the second.
static float2 partOver(thread const Face& f,float3 p,float3 d) {
  float from=0,till=1;
  for(uint e=0;e<3;e++) {
    float x=dot(f.out[e],p-f.v[e])-1e-6f,y=dot(f.out[e],d);
    if(abs(y)<1e-9f) { if(x>0) return float2(1,0); }
    else if(y>0) till=min(till,-x/y);
    else from=max(from,-x/y);
  }
  return float2(from,till);
}
// Whether the first can come near it at all until the end of the tick: whether it begins too far away along the way that the triangle looks, or beside one of its edges.
static bool isNear(thread const Meeting& m,thread Face& f,float more) {
  float3 a=f.n,b=f.out[0],c=f.out[1],d=f.out[2];
  float4 low;
  if(m.a.kind==BOX) low=-float4(dot(abs(a),m.a.size),dot(abs(b),m.a.size),dot(abs(c),m.a.size),dot(abs(d),m.a.size));
  else if(m.a.kind==HULL) {
    low=float4(FAR);
    for(uint i=0;i<m.a.points;i++) { float3 p=corner(m.a,i); low=min(low,float4(dot(a,p),dot(b,p),dot(c,p),dot(d,p))); }
  } else low=-abs(float4(a.y,b.y,c.y,d.y))*(m.a.kind==CAPSULE ? m.a.size.y : 0.0f)-m.a.r;
  f.low=low.x;
  float4 at=float4(dot(a,f.v[0]),dot(b,f.v[0]),dot(c,f.v[1]),dot(d,f.v[2])),closing=-float4(dot(a,m.goes),dot(b,m.goes),dot(c,m.goes),dot(d,m.goes));
  return !any(low-at>more+max(closing,float4(0)));
}
// Where a flat one begins along a way, seen from its middle.
static float begins(thread const Shape& a,float3 n) {
  if(a.kind==BOX) return -dot(abs(n),a.size);
  float least=FAR;
  for(uint i=0;i<a.points;i++) least=min(least,dot(n,corner(a,i)));
  return least-a.r;
}

// A ball or a capsule.
static void roundOnFace(thread const Meeting& m,thread Face& f,thread Touches& all) {
  float r=m.a.r,time=0;
  float3 P=corner(m.a,0),D=-2*P;
  // Along its way as far as it can go without touching, until it touches or the tick is over.
  for(uint k=0;;k++) {
    float gap=FAR;
    float3 n=f.n;
    float2 part=partOver(f,P,D);
    if(part.x<=part.y) gap=dot(f.n,P-f.v[0])+min(part.x*dot(f.n,D),part.y*dot(f.n,D));
    if(gap>0) for(uint e=0;e<3;e++) {
      float3 E=f.v[(e+1)%3]-f.v[e];
      float2 t=closest(P,D,f.v[e],E);
      float3 d=P+D*t.x-f.v[e]-E*t.y;
      float l=length(d);
      if(l<gap) { gap=l; n=unit(d,f.n); }
    }
    gap-=r;
    float closing=-dot(n,m.goes);
    if(gap-max(0.0f,closing)*(1-time)>NEAR+m.swing) return;
    if(gap<=NEAR || closing<=0 || k==7) break;
    float next=time+(gap-0.25f*NEAR)/closing;
    if(next>1) break;
    shift(f,m.goes*(time-next));
    time=next;
  }
  float2 part=partOver(f,P,D);
  if(part.x<=part.y) for(uint k=0;k<m.a.points;k++) {
    float3 x=P+D*(k ? part.y : part.x);
    float h=dot(f.n,x-f.v[0]);
    note(all,m,f.n,x-f.n*(0.5f*(h+r)),h-r-dot(f.n,m.goes)*time,FLAT);
  }
  for(uint e=0;e<3;e++) {
    // Where it goes on flat, or into a hollow, the neighbour does it.
    if(standsOut(f,e)<0.002f) continue;
    float3 E=f.v[(e+1)%3]-f.v[e];
    float2 t=closest(P,D,f.v[e],E);
    float3 y=f.v[e]+E*t.y,d=P+D*t.x-y;
    float l=length(d);
    if(l<1e-6f) continue;
    float3 n=d/l;
    if(t.y<=0 ? !cornerPushes(m,f,e,n,0.005f) : t.y>=1 ? !cornerPushes(m,f,(e+1)%3,n,0.005f) : !edgePushes(f,e,n,0.005f)) continue;
    note(all,m,n,y+n*(0.5f*(l-r)),l-r-dot(n,m.goes)*time,FLAT);
  }
}

// How far a flat one is apart from a triangle: along the way in which the surface can push that says the most, and along any at all.
struct Between { float gap; float3 n; float most; float3 way; };
// `left`: which part of the tick is left. Once a face tells that they do not meet in it, nothing else is looked at.
static Between between(thread const Meeting& m,thread const Face& f,float left) {
  Between r;
  r.n=f.n; r.way=f.n;
  r.gap=f.low-dot(f.n,f.v[0]);
  r.most=r.gap;
  for(uint i=0;i<m.a.faces;i++) {
    float4 l=plane(m.a,i);
    float gap=min(dot(l.xyz,f.v[0]),min(dot(l.xyz,f.v[1]),dot(l.xyz,f.v[2])))-l.w;
    if(gap>r.most) { r.most=gap; r.way=-l.xyz; }
  }
  if(r.most+dot(r.way,m.goes)*left>NEAR+m.swing && r.most>NEAR+m.swing) return r;
  // What the triangle says stands until something else says this much more: else two that say the same would take turns.
  float lead=r.gap+0.0002f;
  if(r.most>lead) for(uint i=0;i<m.a.faces;i++) {
    float4 l=plane(m.a,i);
    float3 h=float3(dot(l.xyz,f.v[0]),dot(l.xyz,f.v[1]),dot(l.xyz,f.v[2]));
    float low=min(h.x,min(h.y,h.z)),gap=low-l.w;
    if(gap<=lead) continue;
    bool can=false;
    for(uint c=0;c<3 && !can;c++) can=h[c]<=low+1e-4f && cornerPushes(m,f,c,-l.xyz,0.05f);
    if(!can) continue;
    lead=gap; r.gap=gap; r.n=-l.xyz;
  }
  // Two edges can only keep both apart when the arcs between the ways that the surfaces look on both sides of them cross on the ball of all ways (Gregorius 2013).
  for(uint e=0;e<3;e++) {
    if(standsOut(f,e)<0.02f) continue;
    float3 E=f.v[(e+1)%3]-f.v[e],C=-f.n,G=-f.side[e],y=cross(G,C);
    for(uint i=0;i<m.a.edges;i++) {
      uint4 g=edge(m.a,i);
      float3 A=plane(m.a,g.z).xyz,B=plane(m.a,g.w).xyz,x=cross(B,A);
      float cba=dot(C,x),gba=dot(G,x),agc=dot(A,y),bgc=dot(B,y);
      if(cba*gba>=0 || agc*bgc>=0 || cba*bgc<=0) continue;
      float3 p=corner(m.a,g.x),u=corner(m.a,g.y)-p,l=cross(u,E);
      float size=length(l);
      if(size<0.005f*length(u)*length(E)) continue;
      l/=size;
      if(dot(l,f.n+f.side[e])<0) l=-l;
      if(dot(l,p-f.v[e])<=lead) continue;
      float gap=begins(m.a,l)-max(dot(l,f.v[0]),max(dot(l,f.v[1]),dot(l,f.v[2])));
      if(gap<=lead) continue;
      lead=gap; r.gap=gap; r.n=l;
      if(gap>r.most) { r.most=gap; r.way=l; }
    }
  }
  return r;
}
// A box or a hull.
static void flatOnFace(thread const Meeting& m,thread Face& f,thread Touches& all) {
  float time=0;
  Between r=between(m,f,1);
  for(uint k=0;k<8 && r.most>NEAR;k++) {
    float closing=-dot(r.way,m.goes);
    if(r.most-closing*(1-time)>NEAR+m.swing) return;
    if(closing<=0) break;
    float next=time+(r.most-0.25f*NEAR)/closing;
    if(next>1) break;
    shift(f,m.goes*(time-next));
    time=next;
    r=between(m,f,1-time);
  }
  float3 n=r.n;
  float moved_=dot(n,m.goes)*time,most=NEAR+m.swing+max(0.0f,-dot(n,m.goes))*(1-time);
  if(r.gap>most) return;
  // What lies deeper than it could have come to in a tick has to lie in the first with that place of the triangle too: a corner beneath a table does not touch what is on top of it.
  // Its corners over the triangle,
  float steep=dot(f.n,n),top=max(dot(n,f.v[0]),max(dot(n,f.v[1]),dot(n,f.v[2])))+most;
  uint low=0;    // a bit for each of its corners that is near enough
  for(uint i=0;i<m.a.points;i++) {
    float3 c=corner(m.a,i);
    if(dot(n,c)>top) continue;
    low|=1u<<i;
    if(steep<=STEEP) continue;
    float h=dot(f.n,c-f.v[0])/steep;
    if(h>most || !isOver(f,c-n*h)) continue;
    if(h<-NEAR && through(m.a,c,n).y<-h-1e-4f) continue;
    note(all,m,n,c-n*(0.5f*h),h-moved_,ALIKE);
  }
  // those of the triangle under it,
  for(uint i=0;i<3;i++) {
    float2 h=through(m.a,f.v[i],n);
    if(h.x<=h.y && h.x<=most && h.y>=-1e-4f) note(all,m,n,f.v[i]+n*(0.5f*h.x),h.x-moved_,ALIKE);
  }
  // and where the edges of both cross.
  float3 c=(f.v[0]+f.v[1]+f.v[2])/3;
  float far=max(distance_squared(c,f.v[0]),max(distance_squared(c,f.v[1]),distance_squared(c,f.v[2])));
  for(uint i=0;i<m.a.edges;i++) {
    uint4 g=edge(m.a,i);
    if(((low>>g.x|low>>g.y)&1)==0) continue;
    if(min(dot(plane(m.a,g.z).xyz,n),dot(plane(m.a,g.w).xyz,n))>-LEVEL) continue;
    float3 p=corner(m.a,g.x),D=corner(m.a,g.y)-p,d0=p-c,flat_=D-n*dot(n,D);
    // How near it comes to the middle of the triangle, seen along n.
    d0-=n*dot(n,d0);
    if(length_squared(d0+flat_*saturate(-dot(d0,flat_)/max(dot(flat_,flat_),1e-20f)))>far) continue;
    for(uint e=0;e<3;e++) {
      float3 E=f.v[(e+1)%3]-f.v[e],over=cross(D,E),d=f.v[e]-p;
      float by=dot(n,over);
      if(by*by<1e-10f*dot(D,D)*dot(E,E)) continue;
      float x=dot(n,cross(d,E))/by,y=dot(n,cross(d,D))/by;
      if(x<0 || x>1 || y<0 || y>1) continue;
      float3 own=p+D*x,other=f.v[e]+E*y;
      float h=dot(n,own-other);
      if(h>most) continue;
      if(h<-NEAR) { float2 in=through(m.a,other,n); if(in.x>in.y || in.x>1e-4f || in.y<0) continue; }
      note(all,m,n,0.5f*(own+other),h-moved_,ALIKE);
    }
  }
}

// MARK: distances

// How far a place is from the surface of something loose, below 0 inside, and the way out: shorter than 1 where places on several sides are equally near.
static float4 inField(device const float4* g,float3 p) {
  float4 o=g[2];
  uint4 n=as_type<uint4>(g[3]);
  uint first=4+as_type<uint>(g[0].x)+as_type<uint>(g[0].y);
  float3 at=(p-o.xyz)/o.w,near=clamp(at,float3(0),float3(float(n.x),float(n.y),float(n.z))-1.0f);
  uint3 low=min(uint3(near),uint3(n.x,n.y,n.z)-2u);
  float3 f=near-float3(low);
  uint i=low.x+n.x*(low.y+n.y*low.z);
  float d[8];
  for(uint k=0;k<4;k++) {
    uint a=i+(k&1 ? n.x : 0)+(k&2 ? n.x*n.y : 0);
    for(uint e=0;e<2;e++) {
      uint two=as_type<uint4>(g[first+((a+e)>>3)])[(a+e)>>1&3];
      d[2*k+e]=float(int((a+e)&1 ? two&0xffff0000u : two<<16)>>16);
    }
  }
  float a=mix(d[0],d[1],f.x),b=mix(d[2],d[3],f.x),c=mix(d[4],d[5],f.x),e=mix(d[6],d[7],f.x),low_=mix(a,b,f.y),high=mix(c,e,f.y),step_=as_type<float>(n.w);
  float3 out=float3(mix(mix(d[1]-d[0],d[3]-d[2],f.y),mix(d[5]-d[4],d[7]-d[6],f.y),f.z),mix(b-a,e-c,f.z),high-low_)*(step_/o.w);
  float beyond=distance(at,near)*o.w,far=mix(low_,high,f.z)*step_;
  if(beyond<=0) return float4(out,far);
  // Beyond the grid: at least this far, for the grid holds all of it.
  return float4((at-near)*(o.w/beyond),sqrt(beyond*beyond+far*far));
}
// The same for all kinds, in their own axes.
static float4 away(thread const Shape& b,float3 p) {
  if(b.kind==FIELD) return inField(b.data,p);
  if(b.kind==PLANE) return float4(0,1,0,p.y);
  if(b.kind==BOX) {
    float3 q=abs(p)-b.size,way=float3(p.x<0 ? -1.0f : 1.0f,p.y<0 ? -1.0f : 1.0f,p.z<0 ? -1.0f : 1.0f),o=max(q,float3(0));
    float l=length(o);
    if(l>0) return float4(way*o/l,l);
    if(q.x>=q.y && q.x>=q.z) return float4(way.x,0,0,q.x);
    return q.y>=q.z ? float4(0,way.y,0,q.y) : float4(0,0,way.z,q.z);
  }
  if(b.kind==HULL) {
    float4 most=float4(0,1,0,-FAR);
    for(uint i=0;i<b.faces;i++) { float4 l=plane(b,i); float x=dot(l.xyz,p)-l.w; if(x>most.w) most=float4(l.xyz,x); }
    return most;
  }
  float half_=b.kind==CAPSULE ? b.size.y : 0.0f;
  float3 d=p-float3(0,clamp(p.y,-half_,half_),0);
  float l=length(d);
  return float4(unit(d,float3(0,1,0)),l-b.r);
}
// A place that goes along `goes` in the tick is followed until it touches b or the tick is over: how far it is there, and in w which part of the tick has passed. All in the axes of b.
static float4 followed(thread const Shape& b,float3 p,float3 goes,float r,thread float& gap) {
  float4 d=away(b,p);
  gap=d.w-r;
  float fast=length(goes),time=0;
  for(uint k=0;k<8 && gap>NEAR && fast>NEAR;k++) {
    // Far from a surface its distances are up to 5% too long.
    time+=(0.94f*gap-0.25f*NEAR)/fast;
    if(time>1) { gap=FAR; break; }
    d=away(b,p+goes*time);
    gap=d.w-r;
  }
  return float4(d.xyz,time);
}
// What a place on the surface of x says about y, whose distances are looked at. `look`: the way that the surface of x looks there, or 0 at its edges. `first`: whether x is the first of both.
static void place(thread const Meeting& m,thread const Shape& y,float4 q,float3 middle,float3 p,float r,float3 look,bool first,thread Touches& all) {
  // From the axes of x into those of y; and how it goes there. What the first does as the second sees it is the other way round for the second.
  float3 at=turn(q,p)+middle,own=first ? p : at,by=m.goes+cross(m.spin,own),goes=first ? turn(q,by) : -by;
  float gap;
  float4 d=followed(y,at,goes,r,gap);
  float size=length(d.xyz);
  if(gap>2*NEAR+m.swing || size<0.6f) return;
  float3 n=d.xyz/size;
  // Two faces that do not look at each other do not touch: an edge of one of them does.
  if(any(look!=0) && dot(turn(q,look),n)>-0.6f) return;
  float before=gap-dot(n,goes)*d.w;
  if(first) { float3 l=turn(back(q),n); note(all,m,l,p-l*(r+0.5f*before),before,ALIKE); }
  else note(all,m,-n,at-n*(0.5f*before),before,ALIKE);
}
// Whether any of a bunch of places on the surface of x, which is loose, can be near y; and all of them.
static bool isNear(thread const Meeting& m,thread const Shape& x,thread const Shape& y,float4 q,float3 middle,uint bunch) {
  float4 c=x.data[4+bunch];
  return away(y,turn(q,c.xyz)+middle).w<=c.w+NEAR+m.swing+length(m.goes);
}
static void shell(thread const Meeting& m,thread const Shape& x,thread const Shape& y,float4 q,float3 middle,uint bunch,bool first,thread Touches& all) {
  uint at=4+as_type<uint>(x.data[0].y)+32*bunch;
  for(uint k=0;k<32;k++) {
    float4 p=x.data[at+k];
    uint l=as_type<uint>(p.w);
    place(m,y,q,middle,p.xyz,0,l==0 ? float3(0) : opened(l),first,all);
  }
}
// The corners and edges of a flat one, or the line of a round one, in the distances of the second.
static void tips(thread const Meeting& m,thread Touches& all) {
  float4 q=back(m.q);
  float3 middle=-turn(q,m.middle);
  float cell=m.b.data[2].w,most=NEAR+m.swing+length(m.goes);
  if(m.a.kind<BOX) {
    uint many=m.a.kind==BALL ? 1 : clamp(int(m.a.size.y/cell),2,16);
    for(uint k=0;k<many;k++) place(m,m.b,q,middle,float3(0,many<2 ? 0.0f : m.a.size.y*(2*float(k)/float(many-1)-1),0),m.a.r,float3(0),true,all);
    return;
  }
  for(uint i=0;i<m.a.edges;i++) {
    uint4 g=edge(m.a,i);
    float3 p=corner(m.a,g.x),D=corner(m.a,g.y)-p;
    float l=length(D);
    if(inField(m.b.data,turn(q,p+0.5f*D)+middle).w>0.5f*l+most) continue;
    uint many=uint(clamp(int(0.5f*l/cell)+2,2,32));
    for(uint k=0;k<many;k++) place(m,m.b,q,middle,p+D*(float(k)/float(many-1)),0,float3(0),true,all);
  }
}

// MARK: trees

// What is looked for in a tree: all that is in a box, and not farther than a reach from its middle.
struct Search { float3 low,high,middle; float far; };
static bool isIn(thread const Search& s,float4 low,float4 high) {
  float3 d=max(max(low.xyz-s.middle,s.middle-high.xyz),float3(0));
  return !any(low.xyz>s.high) && !any(high.xyz<s.low) && dot(d,d)<=s.far;
}
// All of the second that the first can meet until the end of the tick.
static Search searchOf(thread const Meeting& m) {
  float4 to=back(m.q);
  float3 middle=-turn(to,m.middle),goes=turn(to,m.goes),half_=float3(m.reachA);
  if(m.a.kind==BALL || m.a.kind==CAPSULE) half_=abs(turn(to,corner(m.a,0)))+m.a.r;
  else if(m.a.kind!=FIELD) half_=abs(turn(to,float3(m.a.size.x,0,0)))+abs(turn(to,float3(0,m.a.size.y,0)))+abs(turn(to,float3(0,0,m.a.size.z)));
  float more=NEAR+m.swing;
  Search s;
  s.low=middle-half_-more+min(float3(0),goes);
  s.high=middle+half_+more+max(float3(0),goes);
  s.middle=middle+0.5f*goes;
  s.far=m.reachA+more+0.5f*length(goes);
  s.far*=s.far;
  return s;
}

// MARK: shares

constant uint LOAD=8;      // how many boxes of a tree, or bunches of places times 2, are one part
constant uint MOST=512;    // the most parts of a pair: with more each gets larger
constant uint FEW=8;       // so many are remembered while they are counted
constant uint MANY=128;    // of a large tree about so many parts are made

// What can be shared out: the boxes of the tree of the second, or the bunches of the first, then those of the second or, when that is all it takes, the corners and edges of the first.
struct Shares { uint all,bunches; bool isTree; };
static Shares sharesOf(thread const Meeting& m) {
  Shares s;
  s.isTree=m.b.kind==MESH;
  s.bunches=m.a.kind==FIELD ? as_type<uint>(m.a.data[0].y) : 0u;
  s.all=s.isTree ? as_type<uint>(m.b.data[0].x) : s.bunches+(m.b.kind==FIELD ? as_type<uint>(m.b.data[0].y) : 0u)+(m.a.kind==FIELD ? 0u : 1u);
  return s;
}
// How much work begins at `at`, where to go on after it, and 0 when there is nothing to do.
static uint loadAt(thread const Meeting& m,thread const Shares& all,thread const Search& s,float4 to,uint at,uint limit,thread uint& next) {
  next=at+1;
  if(all.isTree) {
    float4 a=m.b.data[1+2*at],b=m.b.data[2+2*at];
    uint after=as_type<uint>(a.w);
    if(!isIn(s,a,b)) { next=after; return 0; }
    // A part of the tree that is too large is looked into.
    if(after-at>limit) return 0;
    next=after;
    return after-at;
  }
  if(at<all.bunches) return isNear(m,m.a,m.b,to,-turn(to,m.middle),at) ? 2u : 0u;
  if(m.b.kind==FIELD && at-all.bunches<as_type<uint>(m.b.data[0].y)) return isNear(m,m.b,m.a,m.q,m.middle,at-all.bunches) ? 2u : 0u;
  return limit;
}
kernel void bodyShare(constant World& w [[buffer(0)]],device const float4* s [[buffer(1)]],device const float4* dims [[buffer(2)]],device const uint4* tags [[buffer(3)]],
  device const float4* geometry [[buffer(4)]],device atomic_uint* ctl [[buffer(5)]],device uint4* pairs [[buffer(6)]],device uint4* parts [[buffer(7)]],uint id [[thread_position_in_grid]]) {
  if(id>=atomic_load_explicit(ctl+PAIRS,RELAXED)) return;
  uint i=pairs[id].x,j=pairs[id].y,ki=rankOfKind(tags[i].x),kj=rankOfKind(tags[j].x);
  if(tags[i].x<FIELD && tags[j].x<FIELD) return;
  pairs[id].z=NONE;
  pairs[id].w=NONE;
  bool isOther=kj<ki;
  if(isOther) { uint k=i; i=j; j=k; k=ki; ki=kj; kj=k; }
  Meeting m=meetingOf(i,j,tags[i].x,tags[j].x,w,s,dims);
  shapesOf(m,w.count.x,s,dims,tags,geometry);
  Shares all=sharesOf(m);
  Search search=searchOf(m);
  float4 to=back(m.q);
  uint2 few[FEW];
  uint limit=LOAD,count=0,place=0;
  if(all.isTree) {
    // How many boxes of the tree there may be to go through, by how much of its ground the search covers.
    float3 low=m.b.data[1].xyz,high=m.b.data[2].xyz,part;
    for(uint k=0;k<3;k++) part[k]=high[k]-low[k]>1e-6f ? saturate((min(high[k],search.high[k])-max(low[k],search.low[k]))/(high[k]-low[k])) : 1.0f;
    limit=max(limit,uint(float(all.all)*min(part.x*part.y,min(part.y*part.z,part.z*part.x)))/MANY);
  }
  // Counted first. What does not fit into the few is gone through once more to be written down.
  for(uint round=0;round<9;round++) {
    bool isWritten=round==8;
    uint at=0,load=0,from=0,till=0,next;
    if(!isWritten) count=0;
    uint k=0;
    while(at<all.all) {
      uint l=loadAt(m,all,search,to,at,limit,next);
      if(l>0) {
        if(load>0 && load+l>limit) {
          if(isWritten) parts[place+k]=uint4(id,from,till,0); else if(k<FEW) few[k]=uint2(from,till);
          k++;
          load=0;
        }
        if(load==0) from=at;
        load+=l;
        till=next;
      }
      at=next;
    }
    if(load>0) {
      if(isWritten) parts[place+k]=uint4(id,from,till,0); else if(k<FEW) few[k]=uint2(from,till);
      k++;
    }
    if(isWritten) break;
    count=k;
    if(count==0) return;
    if(count>MOST && round<7) { limit*=4; continue; }
    place=atomic_fetch_add_explicit(ctl+PARTS,count,RELAXED);
    if(place+count>w.exact.x) { atomic_fetch_or_explicit(ctl+HALT,MORE_PARTS,RELAXED); return; }
    pairs[id].z=place;
    pairs[id].w=sharedOf(count,tags[i].x,tags[j].x,isOther);
    if(count<=FEW) {
      for(uint e=0;e<count;e++) parts[place+e]=uint4(id,few[e].x,few[e].y,0);
      break;
    }
    round=7;
  }
}

// MARK: parts

#define PART constant World& w [[buffer(0)]],device const float4* s [[buffer(1)]],device const float4* dims [[buffer(2)]],device const uint4* tags [[buffer(3)]], \
  device const float4* geometry [[buffer(4)]],device atomic_uint* ctl [[buffer(5)]],device const uint4* pairs [[buffer(6)]],device uint4* parts [[buffer(7)]], \
  device Touch* touches [[buffer(8)]],uint id [[thread_position_in_grid]]
static Meeting meetingOf(uint4 pair,constant World& w,device const float4* s,device const float4* dims) {
  bool isOther=(pair.w&OTHER)!=0;
  return meetingOf(isOther ? pair.y : pair.x,isOther ? pair.x : pair.y,pair.w>>16&15,pair.w>>20&15,w,s,dims);
}
// What a part found, in the axes of the body.
static void leaveAll(thread const Touches& all,thread const Meeting& m,constant World& w,device atomic_uint* ctl,device uint4* parts,device Touch* touches,uint id) {
  if(all.count==0) return;
  uint first=atomic_fetch_add_explicit(ctl+TOUCHES,all.count,RELAXED);
  if(first+all.count>w.exact.y) { atomic_fetch_or_explicit(ctl+HALT,MORE_TOUCHES,RELAXED); return; }
  float4 own=m.a.kind==FIELD ? back(m.a.data[1]) : float4(0,0,0,1);
  for(uint g=0;g<all.count;g++) {
    touches[first+g].n=float4(turn(own,all.n[g]),0);
    for(uint k=0;k<TOPS;k++) { float4 x=all.at[g*TOPS+k]; touches[first+g].at[k]=float4(turn(own,x.xyz),x.w); }
  }
  parts[id].w=first<<4|all.count;
}

kernel void bodyTouchMesh(PART) {
  if(id>=atomic_load_explicit(ctl+PARTS,RELAXED)) return;
  uint4 part=parts[id],pair=pairs[part.x];
  if((pair.w>>16&15)==FIELD || (pair.w>>20&15)!=MESH) return;
  Meeting m=meetingOf(pair,w,s,dims);
  shapesOf(m,w.count.x,s,dims,tags,geometry);
  Touches all;
  all.count=0;
  Search search=searchOf(m);
  device const float4* g=m.b.data;
  bool isClosed=as_type<uint>(g[0].z)!=0;
  float more=NEAR+m.swing;
  for(uint at=part.y;at<part.z;) {
    float4 low=g[1+2*at],high=g[2+2*at];
    if(!isIn(search,low,high)) { at=as_type<uint>(low.w); continue; }
    at++;
    uint leaf=as_type<uint>(high.w),t=leaf>>3;
    for(uint k=0;k<(leaf&7);k++) {
      Face f;
      cornersAt(m,t+k,f);
      // The middle of the first is behind it: that touches the other side of a sheet, and nothing of what is closed.
      bool isBehind=dot(f.n,f.v[0])>0;
      if(isBehind && isClosed) continue;
      if(isBehind) f.n=-f.n;
      if(!isNear(m,f,more)) continue;
      edgesAt(m,t+k,f);
      if(isBehind) turnSides(f);
      if(m.a.kind<BOX) roundOnFace(m,f,all); else flatOnFace(m,f,all);
    }
  }
  leaveAll(all,m,w,ctl,parts,touches,id);
}

// Places on the surface of the first, which is loose, against triangles.
static void placesOnFace(thread const Meeting& m,thread const Face& f,uint bunch,bool isClosed,thread Touches& all) {
  uint at=4+as_type<uint>(m.a.data[0].y)+32*bunch;
  float cell=m.a.data[2].w;
  for(uint k=0;k<32;k++) {
    float4 x=m.a.data[at+k];
    uint l=as_type<uint>(x.w);
    float3 p=x.xyz,n=f.n;
    float h=dot(n,p-f.v[0]);
    if(l!=0) {
      float c=dot(opened(l),n);
      if(c>0 && !isClosed) { n=-n; h=-h; c=-c; }
      if(c>-0.6f) continue;
    } else if(!isClosed && dot(inField(m.a.data,p-n*h).xyz,n)>0) { n=-n; h=-h; }
    float3 goes=m.goes+cross(m.spin,p);
    float closing=-dot(n,goes);
    if(h>NEAR+max(0.0f,closing)) continue;
    // Where it comes down on its way.
    float3 there=p-n*h;
    if(h>0) there+=(goes+n*closing)*min(1.0f,h/max(closing,1e-9f));
    if(!isOver(f,there)) continue;
    if(h<-NEAR && (h<-4*cell || inField(m.a.data,there).w>0.5f*cell)) continue;
    note(all,m,n,p-n*(0.5f*h),h,ALIKE);
  }
}
// Corners and edges of a triangle in the distances of the first.
static void faceInField(thread const Meeting& m,thread Face& f,bool isClosed,thread Touches& all) {
  float cell=m.a.data[2].w,most=NEAR+m.swing+length(m.goes);
  float3 c=(f.v[0]+f.v[1]+f.v[2])/3;
  if(inField(m.a.data,c).w>most+max(distance(c,f.v[0]),max(distance(c,f.v[1]),distance(c,f.v[2])))) return;
  for(uint e=0;e<3;e++) {
    float3 v=f.v[e],E=f.v[(e+1)%3]-v;
    bool stands=standsOut(f,e)>0.05f;
    // Only what is near of a long edge.
    float l=length(E),middle=-dot(v,E)/(l*l),reach=(m.reachA+most)/l,from=stands ? max(0.0f,middle-reach) : 0.0f,till=stands ? min(1.0f,middle+reach) : 0.0f;
    if(from>till) continue;
    uint many=stands ? uint(clamp(int((till-from)*l/cell)+2,2,48)) : 1;
    for(uint k=0;k<many;k++) {
      float x=many<2 ? 0.0f : from+(till-from)*float(k)/float(many-1);
      float3 p=v+E*x,goes=m.goes+cross(m.spin,p);
      float gap;
      float4 d=followed(m.a,p,-goes,0,gap);
      float size=length(d.xyz);
      if(gap>2*NEAR+m.swing || size<0.6f) continue;
      float3 n=-d.xyz/size;
      if(!isClosed && dot(n,f.n)<0) turnOver(f);
      if(x<=0 ? !cornerPushes(m,f,e,n,0.3f) : x>=1 ? !cornerPushes(m,f,(e+1)%3,n,0.3f) : !edgePushes(f,e,n,0.3f)) continue;
      float before=gap-dot(n,goes)*d.w;
      note(all,m,n,p+n*(0.5f*before),before,ALIKE);
    }
  }
}

kernel void bodyTouchField(PART) {
  if(id>=atomic_load_explicit(ctl+PARTS,RELAXED)) return;
  uint4 part=parts[id],pair=pairs[part.x];
  if((pair.w>>16&15)!=FIELD && (pair.w>>20&15)!=FIELD) return;
  Meeting m=meetingOf(pair,w,s,dims);
  shapesOf(m,w.count.x,s,dims,tags,geometry);
  Touches all;
  all.count=0;
  Shares shares=sharesOf(m);
  if(shares.isTree) {
    Search search=searchOf(m);
    device const float4* g=m.b.data;
    bool isClosed=as_type<uint>(g[0].z)!=0;
    float more=NEAR+m.swing;
    for(uint at=part.y;at<part.z;) {
      float4 low=g[1+2*at],high=g[2+2*at];
      if(!isIn(search,low,high)) { at=as_type<uint>(low.w); continue; }
      at++;
      uint leaf=as_type<uint>(high.w),t=leaf>>3;
      for(uint k=0;k<(leaf&7);k++) {
        Face f;
        cornersAt(m,t+k,f);
        float most=more+abs(dot(f.n,m.goes)),slides=length(m.goes);
        if(abs(dot(f.n,f.v[0]))>m.reachA+most) continue;
        edgesAt(m,t+k,f);
        for(uint b=0;b<shares.bunches;b++) {
          float4 c=m.a.data[4+b];
          float h=dot(f.n,c.xyz-f.v[0]);
          if(h>c.w+most || h<-c.w-most) continue;
          float beside_=max(dot(f.out[0],c.xyz-f.v[0]),max(dot(f.out[1],c.xyz-f.v[1]),dot(f.out[2],c.xyz-f.v[2])));
          if(beside_>c.w+more+slides) continue;
          placesOnFace(m,f,b,isClosed,all);
        }
        faceInField(m,f,isClosed,all);
      }
    }
  } else {
    float4 to=back(m.q);
    float3 middle=-turn(to,m.middle);
    for(uint at=part.y;at<part.z;at++) {
      uint b=at-shares.bunches;
      if(at<shares.bunches) { if(isNear(m,m.a,m.b,to,middle,at)) shell(m,m.a,m.b,to,middle,at,true,all); }
      else if(m.b.kind==FIELD && b<as_type<uint>(m.b.data[0].y)) { if(isNear(m,m.b,m.a,m.q,m.middle,b)) shell(m,m.b,m.a,m.q,m.middle,b,false,all); }
      else tips(m,all);
    }
  }
  leaveAll(all,m,w,ctl,parts,touches,id);
}

// MARK: rows

// The rows of a pair, one behind the other: they have one colour, and begin with the pushes that they had a tick ago.
kernel void bodySettle(constant World& w [[buffer(0)]],device const float4* s [[buffer(1)]],device const float4* dims [[buffer(2)]],device const uint4* parts [[buffer(3)]],
  device const Touch* touches [[buffer(4)]],device atomic_uint* ctl [[buffer(5)]],device uint4* pairs [[buffer(6)]],device Row* rows [[buffer(7)]],device Marks* marks [[buffer(8)]],
  device const uint2* oldSpans [[buffer(9)]],device const uint4* oldPairs [[buffer(10)]],device const Row* oldRows [[buffer(11)]],device const Marks* oldMarks [[buffer(12)]],
  device atomic_uint* used [[buffer(13)]],device uint2* fresh [[buffer(14)]],device Arms* arms [[buffer(15)]],uint id [[thread_position_in_grid]]) {
  if(id>=atomic_load_explicit(ctl+PAIRS,RELAXED)) return;
  uint4 pair=pairs[id];
  if(!isShared(pair.w) || isHalted(ctl)) return;
  pairs[id].z=NONE;
  pairs[id].w=NONE;
  Meeting m=meetingOf(pair,w,s,dims);
  bool isRound=m.a.kind<BOX;
  Touches all;
  all.count=0;
  for(uint p=pair.z;p<pair.z+(pair.w&COUNT);p++) {
    uint found=parts[p].w;
    for(uint g=0;g<(found&15);g++) {
      device const Touch& t=touches[(found>>4)+g];
      float4 last=float4(FAR);
      for(uint k=0;k<TOPS;k++) {
        float4 x=t.at[k];
        if(k>0 && !any(x!=last)) continue;
        put(all,m.reachA,t.n.xyz,x,isRound ? FLAT : ALIKE);
        last=x;
      }
    }
  }
  if(all.count==0) return;
  uint n=w.count.x,colour=PALE,known=0,from[PAST];
  float3 pastAt[PAST],pastN[PAST];
  float4 to=back(m.into),second=back(m.q);
  // The second may reach so far that halves do not tell its places apart: then those in the first have to do, as they do for a plane.
  bool both=m.b.kind!=PLANE && m.reachB<50*m.reachA;
  uint2 past=sought(oldSpans,oldPairs,pair.x,pair.y);
  if(past.x==NONE) past=sought(oldSpans,oldPairs,pair.y,pair.x);
  if(past.x!=NONE) for(uint at=past.x;;at++) {
    uint z=oldRows[at].code.z;
    if(at==past.x && colourOf(z)<LAST) colour=colourOf(z);
    float3 N=turn(to,oldRows[at].normal.xyz);
    for(uint k=0;k<pointsOf(z) && known<PAST;k++) {
      pastAt[known]=float3(oldMarks[at].a[k].xyz)*m.reachA;
      pastN[known]=N;
      from[known]=4*at+k;
      known++;
    }
    if((z&GOES_ON)==0 || known==PAST) break;
  }
  float near=(0.15f*m.reachA)*(0.15f*m.reachA);
  uint picks[WAYS],firsts[WAYS],counts[WAYS],lines=0,points=0;
  for(uint g=0;g<all.count;g++) {
    uint before=0;
    if(!isRound) for(uint k=0;k<TOPS;k++) for(uint i=0;i<known;i++)
      if(dot(pastN[i],all.n[g])>0.9f && distance_squared(pastAt[i],all.at[g*TOPS+k].xyz)<0.05f*near) before|=1u<<k;
    uint first=0,count=0;
    picks[g]=picked(all,g,before,isRound,first,count);
    firsts[g]=first; counts[g]=count;
    lines+=count>first ? 2 : 1;
    points+=count;
  }
  uint place=atomic_fetch_add_explicit(ctl+ROWS,lines,RELAXED);
  if(place+lines>w.room.y) { atomic_fetch_or_explicit(ctl+HALT,MORE_ROWS,RELAXED); return; }

  uint taken=0,sunk=0,seen=0,row=place,goes=isRound ? 2 : 1;
  float deepest=0,bounce=max(s[3*n+m.i].w,s[3*n+m.j].w),rubs=sqrt(s[2*n+m.i].w*s[2*n+m.j].w);
  bool bounces=false;
  for(uint g=0;g<all.count;g++) {
    float3 l=all.n[g],N=turn(m.into,l);
    uint at=0,end=firsts[g];
    float4 rolls=0;
    while(at<counts[g]) {
      uint begin=at;
      for(;at<end;at++) {
        float4 x=all.at[g*TOPS+(picks[g]>>4*at&15)];
        // How fast they come apart when they meet. What only falls has fallen for a part of the tick by then: for as much of it as it needs to get there.
        float closing=-dot(l,m.goes+cross(m.spin,x.xyz)),part=x.w>0 ? min(1.0f,x.w/max(closing,1e-9f)) : 0.0f,fast=-closing/m.dt-(1-part)*dot(l,m.falls);
        float best=near;
        uint which=PAST;
        for(uint i=0;i<known;i++) if(!(taken>>i&1) && dot(pastN[i],l)>0.9f) {
          // The point of a ball stays beneath its middle while it rolls: it is known by the way that it is pushed.
          float d=m.a.kind==BALL ? near*(1-dot(pastN[i],l)) : distance_squared(pastAt[i],x.xyz);
          if(d<best) { best=d; which=i; }
        }
        float4 push=0;
        if(which<PAST) {
          taken|=1u<<which;
          seen++;
          uint had=from[which]>>2;
          push=oldRows[had].push[from[which]&3];
          push.xyz-=N*dot(N,push.xyz);
          if(isRound && at==begin) rolls=oldRows[had].push[3];
        }
        float3 ra=turn(m.into,x.xyz);
        uint k=at-begin;
        arms[row].ra[k]=float4(ra+m.armA,x.w);
        arms[row].rb[k]=float4(ra+m.armB,fast);
        rows[row].push[k]=push;
        marks[row].a[k]=half4(float4(x.xyz/m.reachA,0));
        marks[row].b[k]=half4(float4(both ? turn(second,x.xyz-m.middle)/m.reachB : float3(0),0));
        deepest=max(deepest,-x.w);
        if(x.w<-NEAR) sunk++;
        if(bounce>0 && fast<-0.7f) bounces=true;
      }
      if(isRound) {
        arms[row].ra[3].w=max(dims[4*n+m.i].x,dims[4*n+m.j].x)*m.a.r;
        rows[row].push[3]=rolls;
      }
      bool isLast=row+1==place+lines;
      rows[row].code=uint4(m.ca|m.cb<<16,m.i<<16|m.j,(at-begin)|(isLast ? 0u : GOES_ON)|(row==place ? colour : BEHIND)<<8|goes<<14|uint(saturate(bounce)*65535)<<16,0);
      rows[row].normal=float4(N,rubs);
      row++;
      end=counts[g];
    }
  }
  if(colour==PALE) {
    uint k=atomic_fetch_add_explicit(ctl+FRESH,1,RELAXED);
    fresh[k]=uint2(place,shuffle(m.i<<16|m.j));
  } else {
    if(s[m.ca].w>0) atomic_fetch_or_explicit(used+m.ca,1u<<colour,RELAXED);
    if(s[m.cb].w>0) atomic_fetch_or_explicit(used+m.cb,1u<<colour,RELAXED);
  }
  pairs[id].z=place;
  if(deepest>0) atomic_fetch_max_explicit(ctl+DEEP,as_type<uint>(deepest),RELAXED);
  atomic_fetch_add_explicit(ctl+POINTS,points,RELAXED);
  atomic_fetch_add_explicit(ctl+KNOWN,seen,RELAXED);
  if(sunk>0) atomic_fetch_add_explicit(ctl+SUNK,sunk,RELAXED);
  if(bounces) atomic_fetch_or_explicit(ctl+BOUNCES,1,RELAXED);
}
