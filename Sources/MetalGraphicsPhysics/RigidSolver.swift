extension RigidWorld {
  static let solver = """
    struct System {
      device float4 *s;
      device const float4 *dims;
      uint n;
      device const uint4* tags;
      device const float4* geometry;
      // Who moves when this is pushed: what is held together moves as one.
      uint owner(uint i) const {return s[i].w<0 ? uint(dims[2*n+i].w):i;}
      // Puts what is held where its owner has it, or only gives it its speed.
      void follow(uint i,bool place) const {
        uint c=owner(i);float3 r=rot(s[n+c],dims[2*n+i].xyz);
        if(place){s[i].xyz=s[c].xyz+r;s[n+i]=normalize(mul(s[n+c],dims[3*n+i]));}
        s[2*n+i].xyz=s[2*n+c].xyz+cross(s[3*n+c].xyz,r);s[3*n+i].xyz=s[3*n+c].xyz;
      }
      float3 inertia(uint i,float3 x) const {
        if(s[i].w==0)return 0;
        float4 q=s[n+i];
        return rot(q,dims[n+i].xyz*rot(inv(q),x));
      }
      void kick(uint i,float3 arm,float3 impulse,bool spin=false) const {
        if(s[i].w==0)return;
        if(!spin)s[i+2*n].xyz+=s[i].w*impulse;
        s[i+3*n].xyz+=inertia(i,spin?impulse:cross(arm,impulse));
      }
    };
    struct Constraint {
      System sys;
      uint a,b;
      float3 ra,rb;
      bool spin;
      void apply(float3 f) const {
        sys.kick(a,ra,f,spin);sys.kick(b,rb,-f,spin);
      }
      float3 speed(uint i,float3 r) const {
        float3 w=sys.s[i+3*sys.n].xyz;
        return spin?w:sys.s[i+2*sys.n].xyz+cross(w,r);
      }
      float3 dv() const {return speed(a,ra)-speed(b,rb);}
      float weight(float3 d) const {
        float3 x=spin?d:cross(ra,d),y=spin?d:cross(rb,d);
        float m=spin?0:sys.s[a].w+sys.s[b].w;
        return m+dot(x,sys.inertia(a,x))+dot(y,sys.inertia(b,y));
      }
      float3 shear(float3 n,float3 v,float3 accum,float limit) const {
        float3 t=v-n*dot(n,v);
        float3 trial=accum-t/max(weight(unit(t)),1e-10f);
        trial-=n*dot(trial,n);
        trial*=min(1.f,limit/max(length(trial),1e-10f));
        apply(trial-accum);
        return trial;
      }
      float solve(float3 dir,float target,float accum,float lo,float hi) const {
        float f=clamp(accum+(target-dot(dir,dv()))/max(weight(dir),1e-10f),lo,hi);
        apply((f-accum)*dir);return f;
      }
    };
    void contact(System sys,device Pair& row,bool warm){
      device float4* s=sys.s;
      uint a=row.code.x,b=row.code.y;
      float3 n=row.normal.xyz;
      float friction=sqrt(s[a+sys.n*2].w*s[b+sys.n*2].w);
      a=sys.owner(a);b=sys.owner(b);
      for(uint k=0;k<row.code.z;k++){
        float4 f=row.impulse[k],p=row.site[k];
        Constraint c={sys,a,b,p.xyz-s[a].xyz,p.xyz-s[b].xyz,false};
        if(warm){c.apply(f.xyz+f.w*n);continue;}
        f.w=c.solve(n,p.w,f.w,0,INFINITY);
        float3 trial=c.shear(n,c.dv(),f.xyz,friction*f.w);
        row.impulse[k]=float4(trial,f.w);
      }
    }
    float drive(thread const Constraint& c,float3 axis,float error,float target,float prev,float low,float high,bool warm){
      if(warm){c.apply(axis*prev);return prev;}
      return c.solve(axis,target-clamp(error*0.22f/stepTime,-15.f,15.f),prev,low,high);
    }
    // Invert the anchor response once per visit. A torque about an
    // offset pivot needs a simultaneous reaction at the anchor, especially
    // for a light pendulum with very small inertia about its own centre.
    float3 response(thread const Constraint& c,float3 f){
      return f*(c.sys.s[c.a].w+c.sys.s[c.b].w)
        +cross(c.sys.inertia(c.a,cross(c.ra,f)),c.ra)
        +cross(c.sys.inertia(c.b,cross(c.rb,f)),c.rb);
    }
    float3x3 pointMass(thread const Constraint& c){
      float3 x=response(c,axis(0)),y=response(c,axis(1)),z=response(c,axis(2));
      float det=dot(x,cross(y,z));
      return float3x3(cross(y,z),cross(z,x),cross(x,y))*(1.f/max(det,1e-24f));
    }
    void torque(Constraint c,float3x3 mass,float3 u,float target,float lo,float hi,
                device float* cache,uint k,bool warm){
      float prev=clamp(cache[k],lo,hi);
      c.spin=true;
      if(warm){c.apply(u*prev);cache[k]=prev;return;}
      float3 coupling=cross(c.sys.inertia(c.a,u),c.ra)+cross(c.sys.inertia(c.b,u),c.rb);
      float3 force=-(mass*coupling);
      float denom=c.weight(u)+dot(coupling,force);
      float value=clamp(prev+(target-dot(c.dv(),u))/max(denom,1e-9f),lo,hi);
      float change=value-prev;
      cache[k]=value;
      c.apply(change*u);
      c.spin=false;
      c.apply(change*force);
      for(uint j=0;j<3;j++)cache[j]+=change*force[j];
    }
    float joint(System sys,device const float4* j,device float* cache,bool warm){
      if(warm)for(uint k=0;k<7;k++)cache[k]*=0.75f;
      uint a=uint(j[0].x),b=uint(j[0].y),kind=uint(j[0].z);
      float4 qa=sys.s[sys.n+a],qb=sys.s[sys.n+b];
      float3 ra=rot(qa,j[1].xyz),rb=rot(qb,j[2].xyz);
      Constraint c={sys,a,b,ra,rb,false};
      float3 d=sys.s[a].xyz+ra-sys.s[b].xyz-rb;
      if(kind==1){
        float e=length(d)-j[1].w;
        cache[0]=drive(c,unit(d),e,0,cache[0],-INFINITY,INFINITY,warm);
        return abs(e);
      }
      float3 z=rot(qa,j[3].xyz),x=perp(z),y=cross(z,x);
      float err=0;
      float3x3 mass=float3x3(0.f);
      if(kind!=4){
        err=length(d);
        if(!warm)mass=pointMass(c);
        float3 f=warm?float3(cache[0],cache[1],cache[2]):mass*(-clamp(d*0.22f/stepTime,-15.f,15.f)-c.dv());
        c.apply(f);
        if(!warm)for(uint k=0;k<3;k++)cache[k]+=f[k];
      }else for(uint k=0;k<2;k++){
        float3 u=kind==4?(k==0?x:y):axis(k);
        float e=dot(d,u);
        err=max(err,abs(e));
        cache[k]=drive(c,u,e,0,cache[k],-INFINITY,INFINITY,warm);
      }
      if(kind==0)return err;
      float4 delta=mul(qa,inv(mul(qb,j[4])));
      if(delta.w<0)delta=-delta;
      c.spin=true;
      // Solve the coupled angular block in one visit. Scalar world-axis
      // updates converge poorly on slender bodies with high inertia ratios.
      float3 angular=2*delta.xyz;
      if(kind==2) {
        float4 twist=float4(z*dot(delta.xyz,z),delta.w);
        if(length(twist)>1e-7f)angular=2*mul(inv(normalize(twist)),delta).xyz;
        angular-=z*dot(z,angular);
      }
      err=max(err,length(angular));
      if(kind==4){
        for(uint k=0;k<3;k++)cache[3+k]=drive(c,axis(k),angular[k],0,cache[3+k],-INFINITY,INFINITY,warm);
      }else if(warm){
        float3 f=float3(cache[3],cache[4],cache[5]);
        if(kind==2)f-=z*dot(z,f);
        c.apply(f);
        for(uint k=0;k<3;k++)cache[3+k]=f[k];
      }else{
        float3x3 coupling,inverseI;
        for(uint k=0;k<3;k++){
          float3 ia=sys.inertia(a,axis(k)),ib=sys.inertia(b,axis(k));
          coupling[k]=cross(ia,ra)+cross(ib,rb);
          inverseI[k]=ia+ib;
        }
        float3x3 schur=inverseI-transpose(coupling)*mass*coupling;
        float3 rhs=-clamp(angular*0.22f/stepTime,-15.f,15.f)-c.dv();
        float3 f;
        if(kind==2){
          float xx=dot(x,schur*x),xy=dot(x,schur*y),yy=dot(y,schur*y);
          float dx=dot(x,rhs),dy=dot(y,rhs);
          f=((yy*dx-xy*dy)*x+(xx*dy-xy*dx)*y)/max(xx*yy-xy*xy,1e-20f);
        }else{
          float3 r=cross(schur[1],schur[2]),t=cross(schur[2],schur[0]),u=cross(schur[0],schur[1]);
          f=float3(dot(r,rhs),dot(t,rhs),dot(u,rhs))/max(dot(r,schur[0]),1e-24f);
        }
        float3 reaction=-(mass*(coupling*f));
        c.apply(f);c.spin=false;c.apply(reaction);
        for(uint k=0;k<3;k++){cache[k]+=reaction[k];cache[3+k]+=f[k];}
      }
      if(kind==3)return err;
      c.spin=kind==2;
      float v=c.spin?2*atan2(dot(delta.xyz,z),delta.w):dot(d,z);
      float e=v-clamp(v,j[5].x,j[5].y),cap=j[2].w*stepTime;
      float lo=e<0?0:(e>0?-INFINITY:-cap),hi=e>0?0:(e<0?INFINITY:cap);
      if(kind==2)torque(c,mass,z,e==0?j[3].w:-clamp(e*0.22f/stepTime,-15.f,15.f),lo,hi,cache,6,warm);
      else cache[6]=drive(c,z,e,e==0?j[3].w:0,clamp(cache[6],lo,hi),lo,hi,warm);
      return max(err,abs(e));
    }
    """
}
