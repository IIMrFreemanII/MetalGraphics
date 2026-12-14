import simd

/// A spherical contact pad on a translating proxy. Specify one fixed centre
/// or a full 120 Hz path, in world-axis offsets from the partner's centre.
public struct RigidPad: Sendable {
  public var centers: [SIMD3<Float>]
  public var radius: Float

  public init(centers: [SIMD3<Float>], radius: Float) {
    self.centers = centers
    self.radius = radius
  }
}

/// A drive sampled at the rigid world's 120 Hz.
/// targets[t] is the desired position at tick t, or an offset in world axes
/// from a second body's centre. A nonzero rest length makes a tension-only
/// tether. Both bodies receive equal and opposite impulses when linked.
///
/// With pads, the partner is required. Its orientation is controlled
/// externally. Only unilateral pad contact and Coulomb friction can move
/// the payload. Targets gate capture / release, stiffness
/// and damping are ignored, and maxForce bounds total normal load. Opposing
/// pads share equal limits. Supporting pads can take up unused capacity.
/// A loss of all contacts stops forces immediately and breaks the grip
/// after four consecutive absent ticks.
/// The interval names the first and last output ticks on which the drive
/// can act. A latch captures within the specified distance and breaks once
/// outside the release distance. A prerequisite is an earlier drive index.
/// It must have been latched at the previous tick, or ended successfully.
/// A transfer already made is independent of later changes in its source.
public struct RigidDrive: Sendable {
  public var body: Int
  public var targets: [SIMD3<Float>]
  public var first, last: Int
  public var stiffness, damping, maxForce, capture, release: Float
  public var requires: Int?
  public var restLength: Float
  public var partner: Int?
  public var pads: [RigidPad]
  public var friction: Float

  public init(
    body: Int, targets: [SIMD3<Float>], first: Int, last: Int,
    stiffness: Float = 4500, damping: Float = 135, maxForce: Float = 100,
    capture: Float = 0.1, release: Float = 0.22, requires: Int? = nil, restLength: Float = 0,
    partner: Int? = nil, pads: [RigidPad] = [], friction: Float = 0.8
  ) {
    self.body = body
    self.targets = targets
    self.first = first
    self.last = last
    self.stiffness = stiffness
    self.damping = damping
    self.maxForce = maxForce
    self.capture = capture
    self.release = release
    self.requires = requires
    self.restLength = restLength
    self.partner = partner
    self.pads = pads
    self.friction = friction
  }
}

public struct RigidDriveSample: Sendable, Equatable {
  public let engaged, broken: Bool
  /// Net linear impulse in N·s, applied to the driven body this tick.
  public let impulse: SIMD3<Float>
  /// Pre-solve separation from the target, or extension beyond tether slack.
  public let error: Float
  /// Bit i denotes geometric contact with pad i during the solve.
  public let contactMask: UInt32
  /// Sum of individual pad force magnitudes in N, before cancellation.
  public let normalForce, frictionForce: Float
  /// Maximum relative tangential speed across contacts in m/s.
  public let slip: Float
}

/// Compile conflict-free batches once. Immutable descriptors precede a
/// tick-major target table. Drive indices stay stable across every frame.
struct RigidDrivePlan {
  var data = [R4]()
  var colors = 0
  // One float4 per grip sample plus four transient float4s per pad.
  var padStorage = 0

  init(_ drives: [RigidDrive], _ bodies: [RigidBody], _ duration: Int) throws {
    guard !drives.isEmpty else { return }
    guard drives.count <= 4096 else { throw ComputeError.invalidBatch }
    var used = [UInt32](repeating: 0, count: bodies.count)
    data = [R4](repeating: .zero, count: (duration + 5) * drives.count)
    for (i, d) in drives.enumerated() {
      guard bodies.indices.contains(d.body), bodies[d.body].settings.mass > 0,
        d.partner.map({ bodies.indices.contains($0) && $0 != d.body }) ?? true,
        d.requires.map({ (0..<i).contains($0) }) ?? true,
        d.first >= 1, d.last >= d.first, d.last <= duration,
        (0...1e7).contains(d.stiffness), (0...1e6).contains(d.damping),
        (0...1e7).contains(d.maxForce), (0...1e5).contains(d.capture),
        d.release >= d.capture, d.release <= 1e5, (0...1e5).contains(d.restLength),
        d.targets.count == duration + 1, d.pads.count <= 32, (0...4).contains(d.friction)
      else { throw ComputeError.invalidBatch }
      let other = d.partner ?? d.body
      let color = min(31, (~(used[d.body] | used[other])).trailingZeroBitCount)
      colors = max(colors, color + 1)
      used[d.body] |= 1 << color
      used[other] |= 1 << color
      data[4 * i] = [
        Float(d.body), Float(d.partner ?? bodies.count), Float(d.requires ?? drives.count),
        Float(color),
      ]
      data[4 * i + 1] = [Float(d.first), Float(d.last), d.capture, d.release]
      data[4 * i + 2] = [d.stiffness, d.damping, d.maxForce, d.restLength]
      if !d.pads.isEmpty {
        guard d.partner != nil, d.restLength == 0 else { throw ComputeError.invalidBatch }
        let stride = d.pads.allSatisfy { $0.centers.count == 1 } ? 0 : d.pads.count
        let samples = stride == 0 ? 1 : duration + 1
        // Float indices remain exact up to the world's 256 MiB buffer limit.
        guard data.count + samples * d.pads.count <= (1 << 24),
          d.pads.allSatisfy({ pad in
            (0.0001...10000).contains(pad.radius)
              && (pad.centers.count == 1 || pad.centers.count == duration + 1)
              && pad.centers.allSatisfy { length($0) < 1e6 }
          })
        else { throw ComputeError.invalidBatch }
        data[4 * i + 2] = [Float(padStorage + duration + 1), Float(stride), d.maxForce, 0]
        data[4 * i + 3] = [Float(data.count), Float(d.pads.count), Float(padStorage), d.friction]
        padStorage += duration + 1 + 4 * d.pads.count
        for t in 0..<samples {
          for pad in d.pads {
            data.append(R4(pad.centers[pad.centers.count == 1 ? 0 : t], pad.radius))
          }
        }
      }
      for (t, position) in d.targets.enumerated() {
        guard length(position) < 1e6 else { throw ComputeError.invalidBatch }
        data[(t + 4) * drives.count + i] = R4(position, 0)
      }
    }
  }
}

extension RigidWorld {
  static let scheduledDrives = """
    struct DriveResult {
      float4 impulse; // xyz impulse on driven body, w pre-solve error
      float4 state;   // x: 0 waiting, 1 latched, 2 complete, -1 broken
                      // y: separated ticks, z: site count, w: normal impulse
    };

    // Return the outward normal and signed distance in payload-local space.
    // A hull point projects onto its nearest face, boundary edge or vertex.
    float4 padSurface(thread const Shape& body,float3 p){
      if(body.kind<3){
        p.y-=clamp(p.y,-body.h,body.h);
        return float4(unit(p),length(p)-body.r);
      }
      if(body.kind==3){
        float3 extent=abs(body.data[1].xyz);
        float3 diff=p-clamp(p,-extent,extent);
        if(any(diff!=0))return float4(unit(diff),length(diff));
        float3 d=abs(p)-extent;
        uint k=d.x>d.y ? 0:1;
        if(d.z>d[k])k=2;
        return float4(axis(k)*(p[k]<0 ? -1.f:1.f),d[k]);
      }
      float4 best=float4(0,0,0,-INFINITY);
      device const float4* planes=body.data+1+body.vertices;
      for(uint j=0;j<body.faces;j++){
        float dist=dot(p,planes[j].xyz)-planes[j].w;
        if(dist>best.w)best=float4(planes[j].xyz,dist);
      }
      if(best.w<=0)return best;
      float3 foot=p-best.xyz*best.w;
      bool onFace=true;
      for(uint j=0;j<body.faces;j++)if(dot(foot,planes[j].xyz)>planes[j].w+1e-6f){
        onFace=false;break;
      }
      if(onFace)return best;
      float3 delta=0;
      float closest=INFINITY;
      for(uint j=0;j<body.edges;j++){
        uint2 e=edge(body,j);
        float3 d=p-nearest(p,body.data[1+e.x].xyz,body.data[1+e.y].xyz);
        if(dot(d,d)<closest){closest=dot(d,d);delta=d;}
      }
      return float4(unit(delta),sqrt(closest));
    }

    // The pad carrier translates in world axes. Its orientation is prescribed,
    // so its linear reaction acts on the proxy and the payload receives the
    // full moment at the surface point. Scratch rows are rebuilt once a tick.
    void grasp(System sys,device const float4* plan,device float4* pads,
               float4 grip,float4 control,uint a,uint b,uint t,bool initial,
               float4 prior,device DriveResult& out){
      device float4& report=pads[uint(grip.z)+t];
      device float4* rows=pads+uint(control.x);
      if(initial){
        Shape body=shape(a,sys.n,sys.s,sys.dims,sys.tags,sys.geometry);
        uint stride=uint(control.y),mask=0,sites=0;
        device const float4* path=plan+uint(grip.x)+(t-1)*stride;
        for(uint j=0;j<uint(grip.y);j++){
          float3 p=rot(inv(body.q),path[j].xyz+(sys.s[b].xyz-body.p));
          float4 surface=padSurface(body,p);
          float depth=path[j].w-surface.w;
          if(depth < -1e-6f)continue;
          float3 normal=-rot(body.q,surface.xyz);
          float3 arm=rot(body.q,p-surface.w*surface.xyz);
          float3 v=(path[j+stride].xyz-path[j].xyz)/stepTime;
          device float4* row=rows+4*sites++;
          row[0]=float4(arm,0);
          row[1]=float4(normal,dot(normal,v)+clamp(0.22f*depth/stepTime,0.f,2.f));
          row[2]=float4(v,0);
          row[3]=0;
          mask|=1u<<j;
        }
        if(sites==0){
          // A brief separation can occur when a palm first meets the load.
          // No contact means no impulse or permission to hand off the load.
          float lost=(prior.x==1 || prior.y>0) ? prior.y+1:0;
          out.state=float4(lost>=4 ? -1.f:0.f,lost,0,0);
          return;
        }
        // Opposing pads form a pinch. Equal limits keep its unloaded
        // squeeze balanced. A support patch may instead load its leading
        // edge as the payload shifts, up to the remaining shared budget.
        for(uint j=0;j<sites;j++){
          float limit=control.z*stepTime;
          for(uint k=0;k<sites;k++)if(dot(rows[4*j+1].xyz,rows[4*k+1].xyz)< -0.95f){
            limit/=sites;break;
          }
          rows[4*j].w=limit;
        }
        out.state=float4(1,0,sites,0);
        report.x=as_type<float>(mask);
      }
      uint sites=uint(out.state.z);
      float budget=control.z*stepTime,total=out.state.w;
      for(uint j=0;j<sites;j++){
        device float4* row=rows+4*j;
        Constraint c={sys,a,b,row[0].xyz,float3(0),false};
        float3 n=row[1].xyz;
        float4 f=row[3];
        total=clamp(total-f.w,0.f,budget);
        f.w=c.solve(n,row[1].w,f.w,0,min(row[0].w,budget-total));
        total+=f.w;
        f.xyz=c.shear(n,c.dv()-row[2].xyz,f.xyz,grip.w*f.w);
        row[3]=f;
      }
      out.state.w=total;
    }

    // Read the final relative velocity after all contacts, joints and
    // drives have solved. Reports are immutable along the completed prefix.
    void padReport(System sys,device const float4* plan,device float4* pads,
                   uint t,device DriveResult& out){
      float4 grip=plan[3];
      if(grip.y==0 || out.state.x!=1)return;
      uint a=uint(plan[0].x),b=uint(plan[0].y);
      device const float4* rows=pads+uint(plan[2].x);
      float3 net=0;
      float normal=0,friction=0,slip=0;
      for(uint j=0;j<uint(out.state.z);j++){
        device const float4* row=rows+4*j;
        Constraint c={sys,a,b,row[0].xyz,float3(0),false};
        float3 n=row[1].xyz,v=c.dv()-row[2].xyz;
        float4 f=row[3];
        net+=n*f.w+f.xyz;
        normal+=f.w;
        friction+=length(f.xyz);
        slip=max(slip,length(v-n*dot(n,v)));
      }
      out.impulse.xyz=net;
      pads[uint(grip.z)+t].yzw=float3(normal/stepTime,friction/stepTime,slip);
    }

    // Each row is the exact implicit Euler solve for a spring/dashpot.
    // Feed forward successive target velocities, and remove only this
    // row's accumulated impulse before revisiting it. The force limit
    // bounds the whole tick, independent of the iteration count.
    void servo(System sys,device const float4* plan,device DriveResult* history,
               device float4* pads,uint count,uint i,uint t,bool initial){
      float4 link=plan[4*i],window=plan[4*i+1];
      uint a=uint(link.x), b=uint(link.y), needs=uint(link.z);
      device DriveResult* prev=history+(t-1)*count;
      device DriveResult& out=history[t*count+i];
      float4 grip=plan[4*i+3];
      if(initial){
        if(grip.y>0)pads[uint(grip.z)+t]=0;
        float prior=prev[i].state.x;
        out.impulse=0;
        out.state=float4(prior,0,0,0);
        if(t>window.y && prior==1)out.state.x=2;
        if(t<window.x || t>window.y || prior<0)return;
      }else if(out.state.x!=1)return;

      device float4* s=sys.s;
      float4 control=plan[4*i+2];
      float k=control.x,d=control.y,cap=control.z*stepTime,rest=control.w;
      float3 target=plan[(4+t)*count+i].xyz;
      float3 feed=(target-plan[(3+t)*count+i].xyz)/stepTime;
      float3 delta=target-s[a].xyz, speed=s[2*sys.n+a].xyz;
      float invM=s[a].w;
      if(b<sys.n){
        delta+=s[b].xyz;
        speed-=s[2*sys.n+b].xyz;
        invM+=s[b].w;
      }
      float gap=length(delta);
      float stretch=max(0.f,gap-rest);
      if(initial){
        out.impulse.w=stretch;
        if(out.state.x==1 || prev[i].state.y>0){
          if(stretch>window.w){out.state.x=-1;return;}
        }else if(stretch>window.z || (needs<count && prev[needs].state.x<=0)){
          return;
        }else out.state.x=1;
      }
      if(grip.y>0){
        grasp(sys,plan,pads,grip,control,a,b,t,initial,prev[i].state,out);
        return;
      }
      float3 old=out.impulse.xyz;
      float3 v=speed-invM*old;
      float beta=d+stepTime*k;
      float alpha=stepTime/(1.f+invM*stepTime*beta);
      float3 next;
      if(rest>0){
        float3 dir=unit(delta);
        float tension=alpha*(k*stretch+dot(dir,d*feed-beta*v));
        next=gap<=rest?float3(0):dir*clamp(tension,0.f,cap);
      }else{
        next=alpha*(k*delta+d*feed-beta*v);
        next*=min(1.f,cap/max(length(next),1e-15f));
      }
      sys.kick(a,float3(0),next-old);
      if(b<sys.n)sys.kick(b,float3(0),old-next);
      out.impulse.xyz=next;
    }
    """
}
