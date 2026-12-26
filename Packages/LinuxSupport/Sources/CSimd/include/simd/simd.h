// As much of Apple's <simd/simd.h> as C and C++ here use, for a C target of its own: in Swift its vectors are SIMD3<Float> and their like, as Apple's are.
// Its matrices are types of their own there, called `c_simd_float4x4` and so on: `simd_float4x4` is VectorMath's.
#pragma once
#define C_SIMD_VECTORS(T) \
  typedef __attribute__((ext_vector_type(2))) T simd_##T##2; typedef __attribute__((ext_vector_type(3))) T simd_##T##3; typedef __attribute__((ext_vector_type(4))) T simd_##T##4;
C_SIMD_VECTORS(float) C_SIMD_VECTORS(double)
#undef C_SIMD_VECTORS
typedef struct { simd_float3 columns[3]; } c_simd_float3x3;
/// Three columns of four numbers.
typedef struct { simd_float4 columns[3]; } c_simd_float3x4;
typedef struct { simd_float4 columns[4]; } c_simd_float4x4;
#define simd_float3x3 c_simd_float3x3
#define simd_float3x4 c_simd_float3x4
#define simd_float4x4 c_simd_float4x4

#ifdef __cplusplus
#include <cmath>
namespace simd {
#define C_SIMD static inline __attribute__((always_inline))
C_SIMD float dot(simd_float3 a, simd_float3 b) { const simd_float3 c = a * b; return c.x + c.y + c.z; }
C_SIMD double dot(simd_double3 a, simd_double3 b) { const simd_double3 c = a * b; return c.x + c.y + c.z; }
C_SIMD simd_float3 cross(simd_float3 a, simd_float3 b) { return (a * b.yzx - a.yzx * b).yzx; }
C_SIMD simd_double3 cross(simd_double3 a, simd_double3 b) { return (a * b.yzx - a.yzx * b).yzx; }
}
C_SIMD simd_double3 simd_min(simd_double3 a, simd_double3 b) { return {std::fmin(a.x, b.x), std::fmin(a.y, b.y), std::fmin(a.z, b.z)}; }
C_SIMD simd_double3 simd_max(simd_double3 a, simd_double3 b) { return {std::fmax(a.x, b.x), std::fmax(a.y, b.y), std::fmax(a.z, b.z)}; }
C_SIMD float simd_length(simd_float3 a) { return std::sqrt(simd::dot(a, a)); }
C_SIMD double simd_length(simd_double3 a) { return std::sqrt(simd::dot(a, a)); }
C_SIMD simd_double3 simd_normalize(simd_double3 a) { return a / simd_length(a); }
/// Whether a comparison of two vectors holds for one of their numbers.
template <class T> C_SIMD bool simd_any(T a) { return a.x || a.y || a.z; }
C_SIMD simd_float4 simd_make_float4(simd_float3 a, float w) { return {a.x, a.y, a.z, w}; }
C_SIMD simd_float4 simd_mul(simd_float4x4 m, simd_float4 v) { return m.columns[0] * v.x + m.columns[1] * v.y + m.columns[2] * v.z + m.columns[3] * v.w; }
C_SIMD simd_float4x4 simd_transpose(simd_float4x4 m) {
  simd_float4x4 r;
  for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) r.columns[i][j] = m.columns[j][i];
  return r;
}
#undef C_SIMD
#endif
