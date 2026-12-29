#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

// The viewport's selection outline: a silhouette line around the selected and hovered objects,
// drawn over the finished frame of any backend that traces the scene. SceneGPU.drawOutline
// encodes it; SceneSelectionStyle is its Swift side.

struct OutlineUniforms {
  float4x4 inverseVP;  // seen from the camera, without its place
  float4 camera;       // its place
  float4 primary;   // display sRGB rgb, a opacity: the primary selection
  float4 others;    // the rest of the selection
  float4 hover;     // the object under the pointer
  float4 widths;    // x selection width, y hover width (pixels), z opacity of the hidden part
  uint4 counts;     // x object count
};

// A copy with a turn of its own is named by where its place is, which names its object: `TURN` in Studio.metal.
static uint owner(uint part, device const float4 *copies) {
  return part >> 30 == 1 ? uint(copies[part & 0x3FFFFFFF].w) : part;
}

// Per pixel: bits 0-1 the outlined class whose silhouette covers it (0 none, 1 primary, 2 the
// rest of the selection, 3 hover), seen through anything in front of it; bit 2 set where that
// object is also the visible surface.
kernel void selectionClassify(
  constant OutlineUniforms &u [[buffer(13)]],
  device const uint *classes [[buffer(14)]],
  device const uint *parts [[buffer(15)]],
  device const float4 *copies [[buffer(12)]],
  instance_acceleration_structure scene [[buffer(3)]],
  texture2d<ushort, access::write> mask [[texture(8)]],
  uint2 xy [[thread_position_in_grid]]
) {
  uint2 size = uint2(mask.get_width(), mask.get_height());
  if (any(xy >= size)) return;
  float2 uv = (float2(xy) + 0.5) / float2(size);
  float4 far = u.inverseVP * float4(2 * uv.x - 1, 1 - 2 * uv.y, 1, 1);
  float4 near = u.inverseVP * float4(2 * uv.x - 1, 1 - 2 * uv.y, 0, 1);
  float3 origin = near.xyz / near.w;
  ray r(u.camera.xyz + origin, normalize(far.xyz / far.w - origin), 0, INFINITY);

  // The mask leaves out hair, whose curves these queries cannot meet.
  intersector<instancing> nearest;
  nearest.assume_geometry_type(geometry_type::triangle);
  auto visible = nearest.intersect(r, scene, 0x01);
  uint visibleObject = visible.type == intersection_type::none ? 0xFFFFFFFFu
    : owner(parts[visible.user_instance_id + visible.geometry_id], copies);

  // The nearest outlined object, through whatever stands in front of it: every triangle is a
  // candidate, and only an outlined object's is committed.
  intersection_params params;
  params.assume_geometry_type(geometry_type::triangle);
  params.force_opacity(forced_opacity::non_opaque);
  intersection_query<instancing> query(r, scene, 0x01, params);
  uint count = u.counts.x;
  while (query.next()) {
    uint id = owner(parts[query.get_candidate_user_instance_id() + query.get_candidate_geometry_id()], copies);
    if (id < count && classes[id] != 0) query.commit_triangle_intersection();
  }
  ushort value = 0;
  if (query.get_committed_intersection_type() == intersection_type::triangle) {
    uint id = owner(parts[query.get_committed_user_instance_id() + query.get_committed_geometry_id()], copies);
    value = ushort(classes[id] & 3) | (id == visibleObject ? 4 : 0);
  }
  mask.write(ushort4(value, 0, 0, 0), xy);
}

// Draws each class's line just outside its silhouette, `widths` pixels wide with an
// anti-aliased edge; where the outlined object is hidden the line is `widths.z` as opaque.
kernel void selectionOutline(
  constant OutlineUniforms &u [[buffer(13)]],
  texture2d<ushort, access::read> mask [[texture(8)]],
  texture2d<float, access::read_write> color [[texture(0)]],
  uint2 xy [[thread_position_in_grid]]
) {
  int2 size = int2(mask.get_width(), mask.get_height());
  int2 p = int2(xy);
  if (any(p >= size)) return;
  uint here = mask.read(xy).r & 3;
  float width[4] = {0, u.widths.x, u.widths.x, u.widths.y};
  int radius = int(ceil(max(u.widths.x, u.widths.y))) + 1;
  radius = min(radius, 8);
  // Per class: the nearest covered pixel and whether its object is visible there.
  float best[4] = {INFINITY, INFINITY, INFINITY, INFINITY};
  bool shown[4] = {false, false, false, false};
  for (int dy = -radius; dy <= radius; dy++) {
    for (int dx = -radius; dx <= radius; dx++) {
      int2 q = p + int2(dx, dy);
      if (any(q < 0) || any(q >= size)) continue;
      uint value = mask.read(uint2(q)).r;
      uint c = value & 3;
      if (c == 0 || c == here) continue;
      float d = length(float2(dx, dy));
      bool seen = (value & 4) != 0;
      if (d < best[c] - 0.01 || (abs(d - best[c]) <= 0.01 && seen)) {
        best[c] = d;
        shown[c] = seen;
      }
    }
  }
  // The primary selection wins over the rest, the rest over hover.
  for (uint c = 1; c <= 3; c++) {
    float coverage = saturate(width[c] + 1 - best[c]);
    if (coverage <= 0) continue;
    float4 tint = c == 1 ? u.primary : c == 2 ? u.others : u.hover;
    float alpha = coverage * tint.a * (shown[c] ? 1.0 : u.widths.z);
    if (alpha <= 0) continue;
    float4 under = color.read(xy);
    color.write(float4(mix(under.rgb, tint.rgb, alpha), under.a), xy);
    return;
  }
}

// A picture that somebody else drew (`ScenePicture`), stretched to the frame, under the outline.
kernel void scenePicture(
  texture2d<float> picture [[texture(1)]],
  texture2d<float, access::write> color [[texture(0)]],
  uint2 xy [[thread_position_in_grid]]
) {
  uint2 size = uint2(color.get_width(), color.get_height());
  if (any(xy >= size)) return;
  constexpr sampler linear(filter::linear, address::clamp_to_edge);
  color.write(float4(picture.sample(linear, (float2(xy) + 0.5) / float2(size)).rgb, 1), xy);
}
