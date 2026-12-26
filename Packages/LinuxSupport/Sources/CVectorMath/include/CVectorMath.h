// What VectorMath cannot say in Swift: which lanes of a vector go where. From single lanes that are put together again the compiler makes arithmetic number
// by number, at half the speed. All of it is compiled into the code that calls it. `contract(fast)` lets a product and a sum be one instruction, where the
// processor has it.
#pragma once
#pragma clang fp contract(fast)
#define VM static inline __attribute__((always_inline))
#define VM_MIX __builtin_shufflevector

typedef float vm_3 __attribute__((ext_vector_type(3)));
typedef float vm_4 __attribute__((ext_vector_type(4)));
typedef struct { vm_4 a, b, c, d; } vm_4x4;

VM float vm_dot3(vm_3 a, vm_3 b) {
  const vm_3 c = a * b;
  return c.x + c.y + c.z;
}
VM float vm_dot4(vm_4 a, vm_4 b) {
  const vm_4 c = a * b;
  return (c.x + c.y) + (c.z + c.w);
}
VM vm_3 vm_normalize3(vm_3 a) { return a * (1 / __builtin_sqrtf(vm_dot3(a, a))); }
VM vm_4 vm_normalize4(vm_4 a) { return a * (1 / __builtin_sqrtf(vm_dot4(a, a))); }

VM vm_3 vm_cross(vm_3 a, vm_3 b) {
  // One turn of the lanes at the end instead of two before each product.
  const vm_3 c = a * b.yzx - a.yzx * b;
  return c.yzx;
}
VM vm_3 vm_act(vm_4 q, vm_3 v) {
  const vm_3 half = vm_cross(q.xyz, v), t = half + half;
  return v + t * q.w + vm_cross(q.xyz, t);
}
VM vm_4 vm_product(vm_4 p, vm_4 q) {
#if defined(__ARM_NEON)
  return p * q.w + VM_MIX(p, -p, 3, 2, 5, 4) * q.x + VM_MIX(p, -p, 6, 3, 0, 5) * q.y + VM_MIX(p, -p, 1, 4, 3, 6) * q.z;
#else
  // Without a second register for -p: only the last lane of the middle two products changes its sign.
  const vm_4 sides = p.xyzx * q.wwwx + p.yzxy * q.zxyy;
  return p.w * q - p.zxyz * q.yzxz + VM_MIX(sides, -sides, 0, 1, 2, 7);
#endif
}
VM vm_3 vm_transform3(vm_3 a, vm_3 b, vm_3 c, vm_3 v) { return a * v.x + b * v.y + c * v.z; }
VM vm_4 vm_transform4(vm_4 a, vm_4 b, vm_4 c, vm_4 d, vm_4 v) {
#if defined(__FMA__) || defined(__ARM_NEON)
  return a * v.x + b * v.y + c * v.z + d * v.w;  // Each product takes the sum along.
#else
  return (a * v.x + b * v.y) + (c * v.z + d * v.w);  // Two sums side by side are done sooner.
#endif
}
VM vm_4x4 vm_transpose(vm_4 a, vm_4 b, vm_4 c, vm_4 d) {
  const vm_4 x = VM_MIX(a, c, 0, 4, 1, 5), y = VM_MIX(b, d, 0, 4, 1, 5), z = VM_MIX(a, c, 2, 6, 3, 7), w = VM_MIX(b, d, 2, 6, 3, 7);
  return (vm_4x4){VM_MIX(x, y, 0, 4, 1, 5), VM_MIX(x, y, 2, 6, 3, 7), VM_MIX(z, w, 0, 4, 1, 5), VM_MIX(z, w, 2, 6, 3, 7)};
}

// The inverse of a matrix from its four quarters, each a matrix of two by two in one vector (E. Zhang, Fast 4x4 Matrix Inverse with SSE SIMD, Explained).
// Rows and columns may change places, as they do so in the result too.
VM vm_4 vm_quarters(vm_4 a, vm_4 b) { return a * b.xwxw + a.yxwz * b.zyzy; }              // a b
VM vm_4 vm_adjugateTimes(vm_4 a, vm_4 b) { return a.wwxx * b - a.yyzz * b.zwxy; }         // adjugate of a, times b
VM vm_4 vm_timesAdjugate(vm_4 a, vm_4 b) { return a * b.wxwx - a.yxwz * b.zyzy; }         // a times the adjugate of b
VM vm_4x4 vm_inverse(vm_4 m0, vm_4 m1, vm_4 m2, vm_4 m3) {
  const vm_4 a = VM_MIX(m0, m1, 0, 1, 4, 5), b = VM_MIX(m0, m1, 2, 3, 6, 7), c = VM_MIX(m2, m3, 0, 1, 4, 5), d = VM_MIX(m2, m3, 2, 3, 6, 7);
  // The determinants of a, b, c and d.
  const vm_4 dets = VM_MIX(m0, m2, 0, 2, 4, 6) * VM_MIX(m1, m3, 1, 3, 5, 7) - VM_MIX(m0, m2, 1, 3, 5, 7) * VM_MIX(m1, m3, 0, 2, 4, 6);
  const vm_4 dc = vm_adjugateTimes(d, c), ab = vm_adjugateTimes(a, b);
  const vm_4 x = dets.w * a - vm_quarters(b, dc), w = dets.x * d - vm_quarters(c, ab);
  const vm_4 y = dets.y * c - vm_timesAdjugate(d, ab), z = dets.z * b - vm_timesAdjugate(a, dc);
  const vm_4 trace = ab * dc.xzyw, halves = trace + trace.zwxy;
  const float part = 1 / (dets.x * dets.w + dets.y * dets.z - (halves.x + halves.y));
  const vm_4 signs = {part, -part, -part, part}, x1 = x * signs, y1 = y * signs, z1 = z * signs, w1 = w * signs;
  return (vm_4x4){VM_MIX(x1, y1, 3, 1, 7, 5), VM_MIX(x1, y1, 2, 0, 6, 4), VM_MIX(z1, w1, 3, 1, 7, 5), VM_MIX(z1, w1, 2, 0, 6, 4)};
}
