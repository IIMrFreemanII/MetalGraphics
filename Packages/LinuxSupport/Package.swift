// swift-tools-version: 6.2
import PackageDescription

/// What stands in for Apple's own modules on Linux, so that the library's files need no change there. README.md.
let settings: [SwiftSetting] = [
  .strictMemorySafety(), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("InternalImportsByDefault"),
  .enableUpcomingFeature("MemberImportVisibility"),
]
/// Its loops go over millions of numbers, in debug builds too.
let fast = settings + [.unsafeFlags(["-O"], .when(configuration: .debug))]

let package = Package(
  name: "LinuxSupport", platforms: [.macOS(.v26)],
  products: [.library(name: "VectorMath", targets: ["VectorMath"]), .library(name: "PictureFiles", targets: ["PictureFiles"]), .library(name: "AppleStandIns", targets: ["AppleStandIns"]),
             .library(name: "MetalStandIn", targets: ["MetalStandIn"])],
  targets: [
    // Apple's `simd` on Swift's own SIMD types.
    .target(name: "CVectorMath"),
    .target(name: "VectorMath", dependencies: ["CVectorMath"], swiftSettings: settings),
    // As much of `os`, `CryptoKit`, `Compression` and `Accelerate` as the library and the apps on it use.
    .target(name: "AppleStandIns", swiftSettings: fast),
    // The names of Metal that air and fire use. An app brings the GPU.
    .target(name: "MetalStandIn", swiftSettings: settings),
    // JPEG and PNG files as numbers, with stb_image.h (v2.34, public domain; nothings/stb at 1da9ade1).
    .target(name: "CPictureFiles", cSettings: [.unsafeFlags(["-O2"], .when(configuration: .debug))]),
    .target(name: "PictureFiles", dependencies: ["CPictureFiles"], swiftSettings: fast),
    // On a Mac each is held to what Apple's own does.
    .testTarget(name: "AppleStandInsTests", dependencies: ["AppleStandIns"]),
    .testTarget(name: "PictureFilesTests", dependencies: ["PictureFiles"]),
  ], cxxLanguageStandard: .cxx20)
#if os(Linux)
// Under Apple's names, where Apple's are not.
for (name, source) in [("simd", "VectorMath"), ("os", "AppleStandIns"), ("CryptoKit", "AppleStandIns"), ("Compression", "AppleStandIns"), ("Accelerate", "AppleStandIns")] {
  package.targets.append(.target(name: name, dependencies: [.byName(name: source)], swiftSettings: settings))
  package.products.append(.library(name: name, targets: [name]))
}
// Its header has the place that Apple's has: <simd/simd.h>.
package.targets.append(.target(name: "CSimd"))
package.products.append(.library(name: "CSimd", targets: ["CSimd"]))
package.targets.append(.testTarget(name: "VectorMathTests", dependencies: ["VectorMath", "simd"]))
#else
package.targets.append(.testTarget(name: "VectorMathTests", dependencies: ["VectorMath"]))
#endif
