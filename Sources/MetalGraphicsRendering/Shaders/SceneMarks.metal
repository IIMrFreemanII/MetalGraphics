#include <metal_stdlib>
using namespace metal;

// The edges, points and picks of a mesh that is worked on, over the finished frame of any backend.
// SceneMarks.swift encodes it: first the mesh into a depth buffer of its own, then the marks against it.

struct MarkUniforms {
  float4x4 clip;
  float4 color;   // display sRGB, a opacity
  float4 screen;  // the frame in pixels, z how wide a line or point is, w the rim of a point
  float4 rim;
};

struct MarkVertex {
  float4 position [[position]];
  float2 at;                 // in pixels
  float2 from [[flat]];
  float2 to [[flat]];
};

vertex MarkVertex markFace(uint id [[vertex_id]], constant MarkUniforms &u [[buffer(13)]],
                           device const uint *indices [[buffer(14)]], device const float3 *positions [[buffer(18)]]) {
  MarkVertex out = {};
  out.position = u.clip * float4(positions[indices[id]], 1);
  return out;
}

fragment float4 markFill(constant MarkUniforms &u [[buffer(13)]]) { return u.color; }

constant float2 markCorners[6] = {{0, -1}, {1, -1}, {0, 1}, {0, 1}, {1, -1}, {1, 1}};

vertex MarkVertex markLine(uint id [[vertex_id]], uint line [[instance_id]], constant MarkUniforms &u [[buffer(13)]],
                           device const uint2 *ends [[buffer(14)]], device const float3 *positions [[buffer(18)]]) {
  MarkVertex out = {};
  float4 a = u.clip * float4(positions[ends[line].x], 1), b = u.clip * float4(positions[ends[line].y], 1);
  // Only what lies in front of the camera.
  if (a.z < 0 && b.z < 0) { out.position = float4(0, 0, -1, 1); return out; }
  if (a.z < 0) a = mix(a, b, a.z / (a.z - b.z));
  else if (b.z < 0) b = mix(b, a, b.z / (b.z - a.z));
  float2 half_ = u.screen.xy / 2;
  float2 from = (a.xy / a.w * float2(1, -1) + 1) * half_, to = (b.xy / b.w * float2(1, -1) + 1) * half_;
  float2 along = to - from;
  float far = length(along);
  along = far > 1e-4 ? along / far : float2(1, 0);
  float reach = u.screen.z / 2 + 1;
  float2 corner = markCorners[id];
  float4 end = corner.x > 0.5 ? b : a;
  float2 at = (corner.x > 0.5 ? to : from) + along * (corner.x * 2 - 1) * reach + float2(-along.y, along.x) * corner.y * reach;
  out.position = float4((at / half_ - 1) * float2(1, -1) * end.w, end.z, end.w);
  out.at = at;
  out.from = from;
  out.to = to;
  return out;
}

// Round ends, so that lines meet without a gap.
fragment float4 markLineFill(MarkVertex in [[stage_in]], constant MarkUniforms &u [[buffer(13)]]) {
  float2 p = in.position.xy, along = in.to - in.from;
  float t = saturate(dot(p - in.from, along) / max(dot(along, along), 1e-6));
  float cover = saturate(u.screen.z / 2 + 0.5 - distance(p, in.from + t * along));
  if (cover <= 0) discard_fragment();
  return float4(u.color.rgb, u.color.a * cover);
}

vertex MarkVertex markPoint(uint id [[vertex_id]], uint point [[instance_id]], constant MarkUniforms &u [[buffer(13)]],
                            device const uint *indices [[buffer(14)]], device const float3 *positions [[buffer(18)]]) {
  MarkVertex out = {};
  float4 a = u.clip * float4(positions[indices[point]], 1);
  if (a.z < 0) { out.position = float4(0, 0, -1, 1); return out; }
  float2 half_ = u.screen.xy / 2, middle = (a.xy / a.w * float2(1, -1) + 1) * half_;
  float2 at = middle + float2(markCorners[id].x * 2 - 1, markCorners[id].y) * (u.screen.z / 2 + 1);
  // A point is a little nearer than the edges that meet in it.
  out.position = float4((at / half_ - 1) * float2(1, -1) * a.w, a.z * 0.99999, a.w);
  out.from = middle;
  return out;
}

fragment float4 markPointFill(MarkVertex in [[stage_in]], constant MarkUniforms &u [[buffer(13)]]) {
  float2 away = abs(in.position.xy - in.from);
  float out = max(away.x, away.y) - u.screen.z / 2 + 0.5, cover = saturate(1 - out);
  if (cover <= 0) discard_fragment();
  float4 color = u.screen.w > 0 ? mix(u.color, u.rim, saturate(out + u.screen.w)) : u.color;
  return float4(color.rgb, color.a * cover);
}
