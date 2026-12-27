import MetalStandIn
#if HAS_GPU
import CUDA
import MetalDevice
#endif

// XCTest brings Apple's own along on a Mac.
typealias MTLDevice = MetalStandIn.MTLDevice
typealias MTLTexture = MetalStandIn.MTLTexture

/// The GPU that the package `MG_GPU_PACKAGE` names brings, in place of the Mac's: the tests ask for it by Metal's name.
let MTLCreateSystemDefaultDevice: @Sendable () -> (any MTLDevice)? = { device }
private let device: (any MTLDevice)? = {
#if HAS_GPU
  do { return try MetalDevice(.default) } catch { print("There is no GPU for these tests: \(error)") }
#endif
  return nil
}()
