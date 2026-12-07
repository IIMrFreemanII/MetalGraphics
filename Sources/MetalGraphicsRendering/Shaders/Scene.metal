#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct MeshVertex {
  float4 position;
  float4 normal;
};

struct SceneInstance {
  float4x4 model;
  float4x4 normalMatrix;
  float4 color;     // rgb base color (display sRGB), a roughness
  float4 params;    // x metallic, y emission strength
  float4 emission;  // rgb emission (display sRGB)
  uint4 flags;      // x selected, y plane, z hovered
};

constant constexpr uint kMaxLights = 8;

struct SceneLight {
  float4 positionKind;    // xyz position, w kind (0 directional, 1 point, 2 spot)
  float4 direction;       // xyz unit direction (directional: toward the light; spot: shine direction), w cos(outer)
  float4 colorIntensity;  // rgb color, w intensity
  float4 params;          // x range, y cos(inner), z casts shadows
};

struct SceneUniforms {
  float4x4 viewProjection;
  float4 cameraPosition;
  uint4 counts;           // x light count, y shadows enabled, z shading (0 lit, 1 unlit, 2 normals, 3 wireframe, 4 clay), w grid on
  SceneLight lights[kMaxLights];
};

struct Surface {
  float4 position [[position]];
  float3 world;
  float3 normal;
  float4 color;
  float4 params;
  float3 emission;
  uint3 flags [[flat]];
};

vertex Surface sceneVertex(
  uint vertexID [[vertex_id]], uint instanceID [[instance_id]],
  device const MeshVertex *vertices [[buffer(0)]],
  constant SceneUniforms &frame [[buffer(1)]],
  device const SceneInstance *instances [[buffer(2)]]
) {
  MeshVertex v = vertices[vertexID];
  SceneInstance object = instances[instanceID];
  float4 world = object.model * v.position;
  return {frame.viewProjection * world, world.xyz, (object.normalMatrix * v.normal).xyz,
          object.color, object.params, object.emission.rgb, object.flags.xyz};
}

static float3 srgbToLinear(float3 rgb) {
  rgb = saturate(rgb);
  return select(pow((rgb + 0.055) / 1.055, 2.4), rgb / 12.92, rgb <= 0.04045);
}

static float3 linearToSrgb(float3 rgb) {
  rgb = saturate(rgb);
  return select(1.055 * pow(rgb, 1.0 / 2.4) - 0.055, 12.92 * rgb, rgb <= 0.0031308);
}

static float3 applyTints(float3 color, uint3 flags) {
  if (flags.x != 0) color = mix(color, float3(1.0, 0.56, 0.16), 0.11);
  if (flags.z != 0) color = mix(color, float3(0.25, 0.55, 1.0), 0.18);
  return color;
}

fragment float4 sceneFragment(
  Surface in [[stage_in]], constant SceneUniforms &frame [[buffer(1)]],
  instance_acceleration_structure scene [[buffer(3)]]
) {
  uint shading = frame.counts.z;
  float3 N = normalize(in.normal);
  if (shading == 3) {
    return float4(linearToSrgb(applyTints(srgbToLinear(float3(0.78, 0.82, 0.86)), in.flags)), 1.0);
  }
  if (shading == 2) {
    return float4(applyTints(N * 0.5 + 0.5, in.flags), 1.0);
  }
  float3 V = normalize(frame.cameraPosition.xyz - in.world);
  float NdotV = max(dot(N, V), 1e-3);
  bool clay = shading == 4;
  float roughness = clay ? 0.6 : clamp(in.color.a, 0.04, 1.0);
  float metallic = clay ? 0.0 : saturate(in.params.x);
  float alpha = roughness * roughness;
  float alpha2 = alpha * alpha;
  float k = alpha * 0.5;

  float3 albedo = clay ? float3(0.6) : srgbToLinear(in.color.rgb);
  if (in.flags.y != 0 && frame.counts.w != 0) {
    // A one-world-unit grid keeps scale visible while orbiting a plane.
    float2 grid = abs(fract(in.world.xz + 0.5) - 0.5) / max(fwidth(in.world.xz), 0.0001);
    albedo *= mix(0.78, 1.0, saturate(min(grid.x, grid.y)));
  }
  float3 emissive = clay ? float3(0.0) : srgbToLinear(in.emission) * in.params.y;
  float3 F0 = mix(float3(0.04), albedo, metallic);
  float bias = max(0.00015, length(in.world) * 0.00002);

  float3 color;
  if (shading == 1) {
    color = albedo + emissive;
  } else {
  float3 radianceSum = float3(0.0);
  intersector<triangle_data, instancing> tracer;
  tracer.assume_geometry_type(geometry_type::triangle);
  tracer.accept_any_intersection(true);
  uint lightCount = min(frame.counts.x, kMaxLights);
  for (uint i = 0; i < lightCount; i++) {
    constant SceneLight &light = frame.lights[i];
    uint kind = uint(light.positionKind.w);
    float3 L = light.direction.xyz;
    float3 radiance = light.colorIntensity.rgb * light.colorIntensity.w;
    float maxDistance = INFINITY;
    if (kind != 0) {
      float3 toLight = light.positionKind.xyz - in.world;
      float d = max(length(toLight), 1e-4);
      L = toLight / d;
      float ratio = d / max(light.params.x, 0.01);
      float window = saturate(1.0 - ratio * ratio * ratio * ratio);
      radiance *= window * window / (d * d + 1.0);
      if (kind == 2) {
        radiance *= smoothstep(light.direction.w, light.params.y, dot(-L, light.direction.xyz));
      }
      maxDistance = d - bias;
    }
    float NdotL = saturate(dot(N, L));
    if (NdotL <= 0.0 || all(radiance <= 0.0)) continue;
    float visibility = 1.0;
    if (frame.counts.y != 0 && light.params.z > 0.0) {
      ray shadow(in.world + N * bias, L, bias, maxDistance);
      visibility = tracer.intersect(shadow, scene, 0xFF).type == intersection_type::none ? 1.0 : 0.0;
    }
    float3 H = normalize(L + V);
    float NdotH = saturate(dot(N, H));
    float VdotH = saturate(dot(V, H));
    float denom = NdotH * NdotH * (alpha2 - 1.0) + 1.0;
    float D = alpha2 / (M_PI_F * denom * denom);
    float G = (NdotL / (NdotL * (1.0 - k) + k)) * (NdotV / (NdotV * (1.0 - k) + k));
    float3 F = F0 + (1.0 - F0) * pow(1.0 - VdotH, 5.0);
    float3 specular = D * G * F / max(4.0 * NdotL * NdotV, 1e-4);
    float3 diffuse = albedo * (1.0 - metallic) * (1.0 - F);
    radianceSum += (diffuse + specular) * radiance * NdotL * visibility;
  }

  float hemi = N.y * 0.5 + 0.5;
  float3 ambient = mix(float3(0.16, 0.17, 0.21), float3(0.38, 0.43, 0.52), hemi);
  color = albedo * (1.0 - metallic) * ambient + F0 * ambient * 0.5 + radianceSum;
  color += emissive;
  }
  return float4(linearToSrgb(applyTints(color, in.flags)), 1.0);
}
