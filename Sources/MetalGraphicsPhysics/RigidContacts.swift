extension RigidWorld {
  static let narrowPhase = """
    #include <metal_stdlib>
    using namespace metal;
    constant float stepTime=1.f/120.f;
    constant float tolerance=0.002f;
    struct Pair {
      uint4 code; // A, B, contact count, graph color
      float4 normal;
      float4 site[4]; // point + target normal velocity
      float4 impulse[4]; // tangential vector and normal magnitude
    };
    struct Shape {
      uint kind;
      float3 p;
      float4 q;
      float r,h;
      device const float4 *data;
      uint vertices,faces,edges;
    };
    float3 rot(float4 q,float3 v){return v+2.f*cross(q.xyz,cross(q.xyz,v)+q.w*v);}
    float4 inv(float4 q){return float4(-q.xyz,q.w);}
    float4 mul(float4 a,float4 b){
      return float4(a.xyz*b.w+b.xyz*a.w+cross(a.xyz,b.xyz),a.w*b.w-dot(a.xyz,b.xyz));
    }
    // A piece of something broken that has hardly moved for so many ticks sleeps, with its mass gone until something wakes
    // it. That it sleeps is kept beside how much it bounces: twice as much as `sleepy` more.
    constant float sleepy=60.f;
    float bounciness(float w){return w<2.f ? w:w-2.f*floor(w*0.5f);}
    float3 axis(uint i){return float3(i==0,i==1,i==2);}
    float3 perp(float3 n){return normalize(cross(n,abs(n.x)<0.8f?axis(0):axis(1)));}
    float3 unit(float3 x){float l=length(x);return l>1e-8f ? x/l:float3(1,0,0);}
    Shape shape(uint i,uint n,device float4* s,device const float4* dims,device const uint4* tags,device const float4* geometry){
      uint k=tags[i].x;
      device const float4* data=geometry+tags[i].y;
      uint3 counts=k>=3 ? uint3(data[0].xyz):uint3(k==2?2:1,k==0?1:0,k==2?1:0);
      Shape a={k,s[i].xyz,s[i+n],dims[i].x,dims[i].y,data,counts.x,counts.y,counts.z};
      return a;
    }
    float3 hullVertex(thread const Shape& a,uint i){
      float3 local=a.kind>=3 ? a.data[1+i].xyz : float3(0,i==0 ? -a.h:a.h,0);
      return a.p+rot(a.q,local);
    }
    float3 face(thread const Shape& a,uint i){return rot(a.q,a.data[1+a.vertices+i].xyz);}
    uint2 edge(thread const Shape& a,uint i){
      return a.kind==2 ? uint2(0,1):uint2(a.data[1+a.vertices+a.faces+i].xy);
    }
    uint2 beside(thread const Shape& a,uint i){return uint2(a.data[1+a.vertices+a.faces+i].zw);}
    float3 direction(thread const Shape& a,uint i){
      if(a.kind==3) return rot(a.q,axis(i));
      uint2 e=edge(a,i);
      return hullVertex(a,e.y)-hullVertex(a,e.x);
    }
    float3 hullEdge(thread const Shape& a,uint i){uint2 e=edge(a,i);return hullVertex(a,e.y)-hullVertex(a,e.x);}
    float3 nearest(float3 p,float3 a,float3 b){
      float3 d=b-a;return a+d*saturate(dot(p-a,d)/max(dot(d,d),1e-16f));
    }
    float2 project(thread const Shape& a,float3 n){
      float3 dir=rot(inv(a.q),n);
      float c=dot(n,a.p);
      if(a.kind<3){float r=a.r+abs(dir.y)*a.h;return float2(c-r,c+r);}
      if(a.kind==3){float r=dot(abs(a.data[1].xyz),abs(dir));return float2(c-r,c+r);}
      float lo=INFINITY,hi=-INFINITY;
      for(uint i=0;i<a.vertices;i++){float v=dot(dir,a.data[1+i].xyz);lo=min(lo,v);hi=max(hi,v);}
      return float2(c+lo,c+hi);
    }
    bool inside(thread const Shape& a,float3 p,float margin){
      float3 v=rot(inv(a.q),p-a.p);
      if(a.kind<3){v.y-=clamp(v.y,-a.h,a.h);return length(v)<=a.r+margin;}
      for(uint i=0;i<a.faces;i++){
        float4 plane=a.data[1+a.vertices+i];
        if(dot(plane.xyz,v)>plane.w+margin)return false;
      }
      return true;
    }
    struct Sweep {
      float gap,enter,exit;
      float3 normal,impact,travel;
      float startGap;
    };
    // Intersect the projected time intervals on separating axes. The entry
    // axis also supplies a speculative contact for a crossing within one tick.
    bool testAxis(thread const Shape& a,thread const Shape& b,float3 dir,thread Sweep& hit){
      float l=length(dir);if(l<1e-8f) return true;
      float3 n=dir/l;
      float2 x=project(a,n),y=project(b,n);
      float f=x.x-y.y,g=y.x-x.y;
      float gap=max(f,g);
      if(gap>hit.gap){hit.gap=gap;hit.normal=f>=g?n:-n;}
      float speed=dot(n,hit.travel);
      if(abs(speed)<1e-9f)return gap<=tolerance;
      float start=(speed<0 ? f:g)/abs(speed);
      float end=-(speed<0 ? g:f)/abs(speed);
      if(start>hit.enter){
        hit.enter=start;hit.impact=speed<0 ? n:-n;hit.startGap=speed<0 ? f:g;
      }
      hit.exit=min(hit.exit,end);
      return hit.enter<=hit.exit || hit.gap<=tolerance;
    }
    bool curvedAxes(thread const Shape& a,thread const Shape& b,bool flip,thread Sweep& hit){
      if(a.kind>=3)return true;
      float3 p=hullVertex(a,0),q=hullVertex(a,a.vertices-1);
      for(uint i=0;i<b.vertices;i++){
        float3 v=hullVertex(b,i),d=nearest(v,p,q)-v;
        if(!testAxis(flip?b:a,flip?a:b,d,hit))return false;
      }
      if(b.kind>=3)for(uint i=0;i<b.edges;i++){
        uint2 e=edge(b,i);float3 x=hullVertex(b,e.x),y=hullVertex(b,e.y);
        for(uint k=0;k<a.vertices;k++){
          float3 v=hullVertex(a,k);
          if(!testAxis(flip?b:a,flip?a:b,v-nearest(v,x,y),hit))return false;
        }
      }
      return true;
    }
    // Whether two edges can be what keeps two shapes apart: their normals, on a ball, cross (Gregorius 2013). All other
    // pairs of edges say no more than these and the faces do.
    bool canPart(thread const Shape& a,uint i,thread const Shape& b,uint j){
      uint2 f=beside(a,i),g=beside(b,j);
      float3 A=face(a,f.x),B=face(a,f.y),C=-face(b,g.x),D=-face(b,g.y);
      float3 x=cross(B,A),y=cross(D,C);
      float cba=dot(C,x),dba=dot(D,x),adc=dot(A,y),bdc=dot(B,y);
      return cba*dba<1e-9f && adc*bdc<1e-9f && cba*bdc>-1e-9f;
    }
    // While the sites are looked for, impulse.w holds how far each is off.
    void addSite(thread Pair& pair,float3 p,float gap,float vn,float bounce,bool spread=false){
      uint k=pair.code.z;
      for(uint j=0;j<k;j++) if(distance_squared(pair.site[j].xyz,p)<1e-9f)return;
      if(k>=4){
        if(!spread)return;
        // Of five, the two closest say the same: the higher one goes.
        float3 at[5];float off[5];
        for(uint j=0;j<4;j++){at[j]=pair.site[j].xyz;off[j]=pair.impulse[j].w;}
        at[4]=p;off[4]=gap;
        float best=INFINITY;uint gone=4;
        for(uint i=0;i<4;i++)for(uint j=i+1;j<5;j++){
          float d=distance_squared(at[i],at[j]);
          if(d<best){best=d;gone=off[i]>off[j]?i:j;}
        }
        if(gone==4)return;
        k=gone;pair.code.z--;
      }
      float bias=gap>0 ? -gap/stepTime:min(3.f,0.18f*max(0.f,-gap-0.0006f)/stepTime);
      if(vn< -0.7f && gap+vn*stepTime<=0)bias=max(bias,-bounce*vn);
      pair.site[k]=float4(p,bias);pair.impulse[k]=float4(0,0,0,gap);pair.code.z++;
    }
    bool manifold(uint i,uint j,thread const Shape& a,thread const Shape& b,thread Pair& pair,
      device float4* s,uint count){
      pair.code=uint4(i,j,0,0);
      bool loose=a.kind==4||b.kind==4,hulls=loose&&a.kind>=3&&b.kind>=3;
      float3 dv=s[2*count+i].xyz-s[2*count+j].xyz;
      float bounce=max(bounciness(s[3*count+i].w),bounciness(s[3*count+j].w));
      float3 n;float gap;
      if(b.kind==0){
        n=rot(b.q,axis(1));gap=project(a,n).x-dot(b.p,n);
        if(gap+min(0.f,dot(n,dv)*stepTime)>tolerance)return false;
      }else{
        Sweep hit;
        hit.gap=-INFINITY;hit.enter=0;hit.exit=1;hit.travel=dv*stepTime;
        if(a.kind==1 && b.kind==1){
          float3 d=a.p-b.p;float radius=a.r+b.r;gap=length(d)-radius;
          n=unit(d);
          if(gap>tolerance){
            float u=dot(d,hit.travel),v=dot(hit.travel,hit.travel),c=dot(d,d)-radius*radius;
            float disc=u*u-c*v;
            if(u>=0 || disc<0)return false;
            float t=c/(-u+sqrt(disc));
            if(t>1)return false;
            n=unit(d+hit.travel*t);gap=dot(d,n)-radius;
          }
        }else{
          for(uint k=0;k<(a.kind==3?3:a.faces);k++)
            if(!testAxis(a,b,a.kind==3 ? direction(a,k):face(a,k),hit))return false;
          for(uint k=0;k<(b.kind==3?3:b.faces);k++)
            if(!testAxis(a,b,b.kind==3 ? direction(b,k):face(b,k),hit))return false;
          if(hulls){
            for(uint k=0;k<a.edges;k++)for(uint l=0;l<b.edges;l++)
              if(canPart(a,k,b,l) && !testAxis(a,b,cross(hullEdge(a,k),hullEdge(b,l)),hit))return false;
          }else for(uint k=0;k<(a.kind==3?3:a.edges);k++)
            for(uint l=0;l<(b.kind==3?3:b.edges);l++)
              if(!testAxis(a,b,cross(direction(a,k),direction(b,l)),hit))return false;
          if(!curvedAxes(a,b,false,hit)||!curvedAxes(b,a,true,hit))return false;
          if(hit.gap>tolerance){
            if(hit.enter<=0 || hit.enter>hit.exit)return false;
            n=hit.impact;gap=hit.startGap;
          }else{n=hit.normal;gap=hit.gap;}
        }
      }
      pair.normal=float4(n,gap);
      float vn=dot(dv,n);
      float low=project(a,n).x;
      float high=b.kind==0 ? dot(n,b.p):project(b,n).y;
      float3 centerA=0,centerB=0;uint na=0,nb=0;
      for(uint k=0;k<a.vertices;k++){
        float3 p=hullVertex(a,k)-n*a.r;
        float h=dot(p,n);
        if(h<low+0.0002f){centerA+=p;na++;}
        if(h-high<=tolerance && (b.kind==0 || inside(b,p,tolerance)))
          addSite(pair,p,h-high,vn,bounce,loose);
      }
      if(b.kind!=0)for(uint k=0;k<b.vertices;k++){
        float3 p=hullVertex(b,k)+n*b.r;
        float h=dot(p,n);
        if(h>high-0.0002f){centerB+=p;nb++;}
        if(low-h<=tolerance && inside(a,p,tolerance))
          addSite(pair,p,low-h,vn,bounce,loose);
      }
      if(pair.code.z==0){
        centerA/=float(max(na,1u));centerB/=float(max(nb,1u));
        float3 point=b.kind==0 || na<nb ? centerA : (nb<na ? centerB:(centerA+centerB)*0.5f);
        addSite(pair,point,gap,vn,bounce);
      }
      for(uint k=0;k<4;k++)pair.impulse[k]=0;
      return true;
    }
    """
}
