// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "ViewportClient",
  platforms: [.macOS(.v26)],
  dependencies: [.package(name: "MetalGraphics", path: "../..")],
  targets: [
    .executableTarget(name: "ViewportClient", dependencies: [
      .product(name: "MetalGraphicsLib", package: "MetalGraphics"),
      .product(name: "MetalGraphicsRendering", package: "MetalGraphics"),
      .product(name: "MetalGraphicsAutomation", package: "MetalGraphics"),
    ])
  ]
)
