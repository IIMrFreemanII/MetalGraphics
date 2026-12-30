import Foundation
import MetalGraphicsSimulation

/// The kernels of air, of what burns and of water.
let airKernels = KernelSet(.module, files: ["Air.metal", "Skin.metal", "Wet.metal", "Water.metal", "WaterSurface.metal"], headers: ["Air.h", "Water.h"])
