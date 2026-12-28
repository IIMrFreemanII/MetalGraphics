# LinuxSupport

What the library needs on Linux, where there is no Metal and none of Apple's modules, so that its source files stay as they are.

- `VectorMath` (and `simd`): Apple's `simd` on Swift's SIMD types; `CSimd` the same for C.
- `AppleStandIns` (and `os`, `CryptoKit`, `Compression`, `Accelerate`): only the parts that the library uses.
  - `OSAllocatedUnfairLock` on a pthread mutex; `SHA256`.
  - `compression_*_buffer`: reads all of LZFSE and LZ4; writes them as small as Apple does, to within a few percent, at 80 to 500 MB a second and core.
    zlib and xz come from the system's `libz.so.1` and `liblzma.so.5`; xz is read only.
  - The FFTs and vector sums of the sound code, packed and scaled as Apple's.
- `PictureFiles`: JPEG and PNG files as numbers, with wider colours such as those of phones turned into sRGB's (`PictureFile.shown`), PNG files written, and raised letters drawn from a TrueType file. OpenEXR files with named layers written and read, and Cryptomatte's masks made for them.

The library without Metal also has its own files in folders named `Headless`.

## Vectors on the processor

Swift has `SIMD3`, `SIMD4` and their sums and products on every system, but dot, cross, matrices and quaternions are Apple's `simd`, which Linux lacks.
`Sources/VectorMath` is that module for Linux, under Apple's names. C and C++ find `<simd/simd.h>` in `CSimd`:

```swift
import simd   // Apple's on a Mac, this package's on Linux (product `simd`)

let turn = simd_quatf(angle: .pi / 3, axis: [0, 1, 0])
let place = simd_float4x4(turn) * simd_float4x4(diagonal: [2, 2, 2, 1])
let normal = simd_normalize(simd_cross(b - a, c - a))
```

It has the functions of vectors (`simd_dot`, `simd_mix`, `simd_clamp`, `simd_smoothstep`, ... and the same without `simd_`), the square matrices of 2, 3 and 4
and the quaternions, of `Float` and `Double`, laid out in memory as Apple's. Not there: matrices that are not square, half floats, splines, and the `simd_fast_` and `simd_precise_` variants. Everything is
compiled into the code that calls it. Where it matters which lane goes where, `Float` has kernels in C (`Sources/CVectorMath`), because the compiler makes
arithmetic number by number of the same in Swift. On a Mac the tests hold the functions to Apple's.

Nanoseconds for one, over arrays of 1,024, the best of nine runs (`swift run -c release MathTimes`), 26 December 2026:

| | written out, number by number, Linux | `simd`, Linux | the same code on the Mac | Apple's `simd` on the Mac |
|---|---|---|---|---|
| dot | 0.80 | 0.65 | 0.27 | 0.38 |
| cross | 1.2 | 0.88 | 0.64 | 0.64 |
| normalize | 1.3 | 2.4 | 1.1 | 1.1 |
| 4x4 by 4x4 | 5.2 | 4.8 | 1.1 | 1.0 |
| 4x4 by a vector | | 1.2 | 0.27 | |
| inverse of 4x4 | | 10 | 6.0 | 5.4 |
| quaternion by quaternion | | 2.1 | 0.64 | 0.58 |
| a quaternion turns a vector | | 2.3 | 1.3 | 1.2 |
| slerp | | 31 | 9.3 | 12 |

Linux is the 4090's machine (AMD Threadripper PRO 3955WX), the Mac an M4 Max. A long loop over numbers written out can be faster, as `normalize` shows:
the compiler then takes four vectors at once. AVX2 (`-Xcc -march=x86-64-v3`) makes the matrices and quaternions up to 30 % faster and a scene no faster, so
the package does not ask for it.

A picture has little of this: the processor reads the scene (45 ms for the car's 34 MB), brings the corners of all copies to their places (19 ms for 3.2
million, on all cores at once) and hands them over. Everything that is done for each ray is done on the GPU.

## Tests

`swift build --build-tests && swift test --skip-build` here. On a Mac each part is held to Apple's own module; on Linux to fixed values.
