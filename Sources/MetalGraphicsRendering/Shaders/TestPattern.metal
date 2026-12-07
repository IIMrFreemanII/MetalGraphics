#include <metal_stdlib>
using namespace metal;

// An aspect-correct circle, a square grid and a color ramp make orientation and stretching
// visible when the same render source is embedded in differently sized viewports.
kernel void viewportTestPattern(texture2d<float, access::write> target [[texture(0)]],
                                uint2 pixel [[thread_position_in_grid]]) {
    float2 size(target.get_width(), target.get_height());
    if (any(pixel >= uint2(size))) return;
    float2 uv = (float2(pixel) + 0.5f) / size;
    float2 p = (uv - 0.5f) * size / min(size.x, size.y);
    float gridWidth = min(size.x, size.y) / 8.0f;
    float2 grid = abs(fract((float2(pixel) + 0.5f) / gridWidth + 0.5f) - 0.5f) * gridWidth;
    float3 color = mix(float3(0.035, 0.09, 0.18), float3(0.10, 0.45, 0.55), uv.x);
    color += 0.12f * (1.0f - smoothstep(0.25f, 1.25f, min(grid.x, grid.y)));
    float ring = abs(length(p) - 0.30f) * min(size.x, size.y);
    color = mix(color, float3(1.0, 0.68, 0.28), 1.0f - smoothstep(1.0f, 2.0f, ring));
    target.write(float4(color, 1.0f), pixel);
}
