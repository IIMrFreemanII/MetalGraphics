extension RigidWorld {
  // One workgroup owns the grid and constraint graph. A barrier separates
  // every color. High-valence spill constraints run serially on lane zero.
  static let kernel = """
    #define SYNC threadgroup_barrier(mem_flags::mem_device | mem_flags::mem_threadgroup)
    #define RELAXED memory_order_relaxed
    // The same order is used for prediction and all impulse iterations.
    // Drives that share a body are in distinct batches, with a serial
    // overflow batch for rows of degree 32 or greater.
    void scheduled(System sys,device const float4* plan,device DriveResult* samples,
                   device float4* pads,uint count,uint colors,uint lane,uint width,uint t,bool initial){
      for(uint col=0;col<colors;col++){
        uint stride=col==31?1:width;
        for(uint i=col==31 && lane!=0?count:lane;i<count;i+=stride){
          if(plan[4*i].w==col)servo(sys,plan,samples,pads,count,i,t,initial);
        }
        SYNC;
      }
    }
    uint bucket(int3 p,uint n){
      uint3 v=as_type<uint3>(p)*uint3(73856093u,19349663u,83492791u);
      return (v.x^v.y^v.z)%(2*n);
    }
    kernel void evaluate(device uint* ctl [[buffer(0)]],device float4* history [[buffer(1)]],
     device const float4* dims [[buffer(2)]],device const uint4* tags [[buffer(3)]],
     device const float4* geometry [[buffer(4)]],device const float4* joints [[buffer(5)]],
     device const float4* events [[buffer(6)]],device atomic_uint* heads [[buffer(7)]],
     device uint* scratch [[buffer(8)]],device Pair* pairs [[buffer(9)]],
     device uint2* work [[buffer(10)]],device float* impulses [[buffer(11)]],
     device float4* stats [[buffer(12)]],device float4* bounds [[buffer(13)]],device const uint* offsets [[buffer(14)]],
     device const float4* plan [[buffer(15)]],device DriveResult* samples [[buffer(16)]],
     device float4* pads [[buffer(17)]],
     uint lane [[thread_index_in_threadgroup]],uint width [[threads_per_threadgroup]]){
      threadgroup atomic_uint required,travel;
      threadgroup uint total,colors,begin,again,bonds;
      if(lane==0){begin=ctl[0];again=0;bonds=ctl[15];}
      SYNC;
      uint n=ctl[3],cap=ctl[4],nj=ctl[5],nd=ctl[12],batches=ctl[13];
      float3 gravity=as_type<float3>(uint3(ctl[9],ctl[10],ctl[11]));
      for(uint t=begin;t<min(ctl[2],begin+16);t++){
        if(ctl[1]!=0)return;
        device float4* s=history+4*n*(t+1);
        System sys={s,dims,n,tags,geometry};
        device uint* used=scratch+n;
        device uint* counts=scratch+n*(2+(t&1));
        device uint* oldCounts=scratch+n*(3-(t&1));
        device Pair* rows=pairs+n*cap*(t&1);
        device Pair* old=pairs+n*cap*(1-(t&1));
        if(lane==0){atomic_store_explicit(&required,0,RELAXED);atomic_store_explicit(&travel,0,RELAXED);}
        for(uint i=lane;i<=2*n;i+=width)atomic_store_explicit(heads+i,n,RELAXED);
        for(uint i=lane;i<4*n;i+=width)s[i]=history[t*4*n+i];
        SYNC;
        for(uint i=lane;i<n;i+=width){
          used[i]=0;counts[i]=0;
          if(s[i].w>0){
            s[2*n+i].xyz+=gravity*stepTime;
            for(uint k=offsets[t];k<offsets[t+1];k++)if(events[2*k].w==i)
              sys.kick(i,events[2*k+1].xyz,events[2*k].xyz);
          }
        }
        if(bonds>0){
          SYNC;
          if(lane==0)for(uint k=offsets[t];k<offsets[t+1];k++){
            uint i=uint(events[2*k].w);
            if(s[i].w<0){uint c=sys.owner(i);sys.kick(c,s[i].xyz+events[2*k+1].xyz-s[c].xyz,events[2*k].xyz);}
          }
          SYNC;
          for(uint i=lane;i<n;i+=width)if(s[i].w<0)sys.follow(i,false);
        }
        if(nd>0){
          SYNC;
          // Include drive motion in the swept contacts for this tick.
          scheduled(sys,plan,samples,pads,nd,batches,lane,width,t+1,true);
        }
        for(uint i=lane;i<n;i+=width){
          float3 p=s[i].xyz,move=s[i+2*n].xyz*stepTime;
          bounds[i]=float4(p+move*0.5f,0);
          bounds[n+i]=float4(abs(move)*0.5f+dims[i].z+tolerance,0);
          atomic_fetch_max_explicit(&travel,as_type<uint>(length(move)),RELAXED);
        }
        SYNC;
        float cell=as_type<float>(ctl[8])+2*(as_type<float>(atomic_load_explicit(&travel,RELAXED))+tolerance);
        for(uint i=lane;i<n;i+=width){
          if(tags[i].x==5)continue;
          uint h=tags[i].x==0?2*n:bucket(int3(floor(s[i].xyz/cell)),n);
          scratch[i]=atomic_exchange_explicit(heads+h,i,RELAXED);
        }
        SYNC;
        // Who may touch whom, then every pair on its own: shared out evenly, however many one body has.
        for(uint i=lane;i<n;i+=width){
          if(s[i].w==0 || tags[i].x==5)continue;
          uint own=sys.owner(i);
          uint found=0;
          int3 origin=int3(floor(s[i].xyz/cell));
          device Pair* list=rows+i*cap;
          for(int offset=0;offset<28;offset++){
            int3 key=origin+int3(offset%3,offset/3%3,offset/9)-1;
            uint h=offset==27?2*n:bucket(key,n);
            for(uint j=atomic_load_explicit(heads+h,RELAXED);j<n;j=scratch[j]){
              if((j<=i && s[j].w!=0)||(own!=i && sys.owner(j)==own)||!(tags[i].z&tags[j].w)||!(tags[j].z&tags[i].w))continue;
              if(offset!=27 && (any(int3(floor(s[j].xyz/cell))!=key) ||
                 any(abs(bounds[i].xyz-bounds[j].xyz)>bounds[n+i].xyz+bounds[n+j].xyz)))continue;
              bool skip=false;
              for(uint k=0;k<nj;k++){
                float4 link=joints[6*k];
                if(link.w==0 && ((link.x==i && link.y==j)||(link.y==i && link.x==j))){skip=true;break;}
              }
              if(skip)continue;
              uint idx=found++;
              if(idx>=cap)continue;
              while(idx && list[idx-1].code.y>j){list[idx].code.y=list[idx-1].code.y;idx--;}
              list[idx].code.y=j;
            }
          }
          counts[i]=found;
          atomic_fetch_max_explicit(&required,found,RELAXED);
        }
        SYNC;
        if(atomic_load_explicit(&required,RELAXED)<=cap){
          if(lane==0){
            total=0;
            for(uint i=0;i<n;i++)for(uint k=0;k<counts[i];k++)work[total++]=uint2(i,k);
          }
          SYNC;
          for(uint k=lane;k<total;k+=width){
            uint i=work[k].x;
            device Pair& place=rows[i*cap+work[k].y];
            uint j=place.code.y;
            Shape a=shape(i,n,s,dims,tags,geometry),b=shape(j,n,s,dims,tags,geometry);
            Pair row={};
            if(!manifold(i,j,a,b,row,s,n)){place.code.z=0;continue;}
            // Match each old site at most once, even near a changing feature.
            for(uint k=0;k<oldCounts[i];k++){
              device Pair& prev=old[i*cap+k];
              if(prev.code.y!=j || dot(prev.normal.xyz,row.normal.xyz)<0.95f)continue;
              uint taken=0;
              for(uint l=0;l<row.code.z;l++){
                float best=0.0025f;uint which=4;
                for(uint m=0;m<prev.code.z;m++)if(!(taken&(1u<<m))){
                  float dist=distance_squared(row.site[l].xyz,prev.site[m].xyz);
                  if(dist<best){best=dist;which=m;}
                }
                if(which<4){row.impulse[l]=prev.impulse[which];taken|=1u<<which;}
              }
              break;
            }
            place=row;
          }
          SYNC;
          for(uint i=lane;i<n;i+=width){
            uint kept=0;
            for(uint k=0;k<counts[i];k++)if(rows[i*cap+k].code.z>0){
              if(kept!=k)rows[i*cap+kept]=rows[i*cap+k];
              kept++;
            }
            counts[i]=kept;
          }
        }
        SYNC;
        uint needed=atomic_load_explicit(&required,RELAXED);
        if(needed>cap){if(lane==0)ctl[1]=needed;return;}
        if(bonds>0){
          // What sleeps wakes before this tick when something fast touches it.
          if(lane==0){
            again=0;
            for(uint i=0;i<n;i++)for(uint k=0;k<counts[i];k++){
              uint j=rows[i*cap+k].code.y;
              if(s[j].w!=0 || s[3*n+j].w<2*sleepy || length(s[2*n+i].xyz)<0.2f)continue;
              again=1;history[4*n*t+j].w=dims[j].w;history[4*n*t+3*n+j].w=bounciness(s[3*n+j].w);
            }
            for(uint k=offsets[t];k<offsets[t+1];k++){
              uint j=uint(events[2*k].w);
              if(s[j].w!=0 || s[3*n+j].w<2*sleepy)continue;
              again=1;history[4*n*t+j].w=dims[j].w;history[4*n*t+3*n+j].w=bounciness(s[3*n+j].w);
            }
          }
          SYNC;
          if(again){t--;continue;}
        }
        if(lane==0){
          total=0;colors=0;
          float depth=0,points=0;
          for(uint i=0;i<=n;i++){
            bool link=i==0;
            uint num=link?nj:counts[i-1];
            for(uint k=0;k<num;k++){
              uint index=link?k:(i-1)*cap+k;
              uint2 ids=link?uint2(joints[k*6].xy):rows[index].code.xy;
              if(!link){
                depth=max(depth,-rows[index].normal.w);
                points+=rows[index].code.z;
              }
              if(!link)ids=uint2(sys.owner(ids.x),sys.owner(ids.y));
              uint color=ctz(~(used[ids.x]|used[ids.y])|0x80000000u);
              if(s[ids.x].w>0)used[ids.x]|=1u<<color;
              if(s[ids.y].w>0)used[ids.y]|=1u<<color;
              work[total++]=uint2(link?k:nj+index,color);
              colors=max(colors,color+1);
            }
          }
          stats[t+1]=float4(total-nj,points,depth,0);
        }
        SYNC;
        float error=0;
        for(uint pass=0;pass<=ctl[7];pass++){
          if(pass>0 && nd>0 && (colors>0 || batches>1 || ctl[14]>0))
            scheduled(sys,plan,samples,pads,nd,batches,lane,width,t+1,false);
          for(uint color=0;color<colors;color++){
            uint stride=color==31?1:width;
            for(uint k=color==31 && lane!=0?total:lane;k<total;k+=stride){
              uint2 job=work[k];
              if(job.y!=color)continue;
              if(job.x<nj)error=max(error,joint(sys,joints+6*job.x,impulses+7*job.x,pass==0));
              else contact(sys,rows[job.x-nj],pass==0);
            }
            SYNC;
          }
        }
        if(bonds>0){
          // What was hit harder than it holds comes apart before this tick, which then begins again: so its pieces
          // meet with all the speed they had what broke it.
          if(lane==0){
            again=0;
            device float4* before=history+4*n*t;
            for(uint c=n-bonds;c<n;c++)if(s[c].w>0){
              float hit=0;
              for(uint i=0;i<n;i++)for(uint k=0;k<counts[i];k++){
                device Pair& row=rows[i*cap+k];
                if(sys.owner(row.code.x)!=c && sys.owner(row.code.y)!=c)continue;
                for(uint m=0;m<row.code.z;m++)hit+=row.impulse[m].w;
              }
              for(uint k=offsets[t];k<offsets[t+1];k++)if(sys.owner(uint(events[2*k].w))==c)hit+=length(events[2*k].xyz);
              if(hit<=dims[2*n+c].x*dims[2*n+c].y)continue;
              again=1;
              for(uint i=0;i<n-bonds;i++)if(before[i].w<0 && uint(dims[2*n+i].w)==c)before[i].w=-before[i].w;
              before[c].w=0;
            }
          }
          SYNC;
          if(again){t--;continue;}
        }
        if(ctl[14]>0)for(uint i=lane;i<nd;i+=width)
          padReport(sys,plan+4*i,pads,t+1,samples[(t+1)*nd+i]);
        if(lane==0)atomic_store_explicit(&required,0,RELAXED);
        SYNC;
        for(uint i=lane;i<n;i+=width)if(s[i].w>0){
          s[i].xyz+=stepTime*s[2*n+i].xyz;
          s[n+i]=normalize(s[n+i]+0.5f*stepTime*mul(float4(s[3*n+i].xyz,0),s[n+i]));
          if(bonds>0 && uint(dims[2*n+i].w)!=i){
            float speed=length(s[2*n+i].xyz)+dims[i].z*length(s[3*n+i].xyz);
            // The last rocking of a splinter dies away, and what has gone nowhere for a while sleeps, even if it trembles.
            if(speed<0.3f){
              s[2*n+i].xyz*=0.97f;s[3*n+i].xyz*=0.94f;
              device float4* before=history+4*n*(t-min(t,uint(sleepy)));
              if(t>=uint(sleepy) && before[i].w>0 && distance(before[i].xyz,s[i].xyz)<0.002f && abs(dot(before[n+i],s[n+i]))>0.9998f){
                s[i].w=0;s[2*n+i].xyz=0;s[3*n+i].xyz=0;s[3*n+i].w+=2*sleepy;
              }
            }
          }
          if(!all(abs(s[i].xyz)<1e6f)||!all(isfinite(s[n+i]))||!all(isfinite(s[2*n+i]))||!all(isfinite(s[3*n+i])))error=INFINITY;
        }
        if(bonds>0){
          SYNC;
          for(uint i=lane;i<n;i+=width)if(s[i].w<0)sys.follow(i,true);
        }
        atomic_fetch_max_explicit(&required,as_type<uint>(error),RELAXED);
        SYNC;
        if(lane==0){
          stats[t+1].w=as_type<float>(atomic_load_explicit(&required,RELAXED));
          if(!isfinite(stats[t+1].w))ctl[1]=0xffffffffu;
          else ctl[0]=t+1;
        }
        SYNC;
      }
    }
    """
}
