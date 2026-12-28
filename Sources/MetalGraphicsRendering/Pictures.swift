import Accelerate
import AppleTextureEncoder
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal
import os
import simd

/// Does short work on the GPU for a picture. Now and then macOS stops the GPU for up to 10 ms, and what it was doing is lost (docs/GPUStops.md). Then it is done again, up to
/// twice, on a queue of its own: it is not known whether one that was stopped goes on.
private func onGPU(_ work: (_ again: Bool) throws -> Void) throws {
  for i in 0..<3 {
    // Without a pause all three could fall into one stop.
    if i > 0 { Thread.sleep(forTimeInterval: 0.05) }
    if (try? work(i > 0)) != nil { return }
  }
  throw StudioError.invalid("The GPU could not read this picture in 3 tries.")
}

extension SceneImage {
  private static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
  /// Reads light in a colour space, and numbers as they are without one.
  private static func reader(_ space: CGColorSpace?) -> CIContext {
    CIContext(options: [.workingColorSpace: space ?? NSNull(), .outputColorSpace: space ?? NSNull(), .cacheIntermediates: false])
  }
  private static let raw = reader(nil), lit = reader(linear)

  /// Throws when the picture was lost, about which `CIContext.render(_:toBitmap:…)` says nothing.
  static func draw(_ image: CIImage, _ context: CIContext, _ target: CIRenderDestination) throws {
    _ = try context.startTask(toRender: image, from: image.extent, to: target, at: .zero).waitUntilCompleted()
  }

  /// How solid each point of a picture is, from 0 to 255. Nil where all of it is.
  private static func clearness(_ image: CGImage) -> [UInt8]? {
    guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return nil }
    var bytes = [UInt8](repeating: 0, count: image.width * image.height)
    let drawn = bytes.withUnsafeMutableBytes { b in
      guard let context = CGContext(
        data: b.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
      context.setBlendMode(.copy)
      context.interpolationQuality = .none
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    return drawn && bytes.contains { $0 < 255 } ? bytes : nil
  }
  /// Whether some of a JPEG or PNG file is not solid.
  public static func isClear(_ file: Data) -> Bool {
    guard let source = CGImageSourceCreateWithData(file as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
    return clearness(image) != nil
  }

  /// The numbers of a picture file. A test puts in a `draw` that fails.
  static func decode(_ file: Data, _ role: Role, draw: (CIImage, CIContext, CIRenderDestination) throws -> Void = SceneImage.draw) throws -> PicturePixels {
    let unreadable = StudioError.invalid("Unreadable image, or one above 16384 pixels.")
    func size(_ w: Int, _ h: Int) throws -> (Int, Int) {
      guard (1...16384).contains(w), (1...16384).contains(h) else { throw unreadable }
      return (w, h)
    }
    func read(_ image: CIImage, _ context: CIContext, _ format: CIFormat, _ w: Int, _ h: Int, into bytes: UnsafeMutableRawBufferPointer) throws {
      let target = CIRenderDestination(bitmapData: bytes.baseAddress!, width: w, height: h, bytesPerRow: bytes.count / h, format: format)
      target.colorSpace = context.workingColorSpace
      try onGPU { again in try draw(image, again ? reader(context.workingColorSpace) : context, target) }
    }
    switch role {
    case .color, .data, .normal:
      guard let source = CGImageSourceCreateWithData(file as CFData, nil), var image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw unreadable }
      let (w, h) = try size(image.width, image.height)
      let grey = role == .data && image.colorSpace?.model == .monochrome
      var space = CGColorSpace(name: CGColorSpace.sRGB)!
      if role != .color {
        // Numbers, not colours: nothing may convert them on the way.
        space = grey ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        image = image.copy(colorSpace: space) ?? image
      }
      var bytes = [UInt8](repeating: 0, count: w * h * (grey ? 1 : 4))
      let drawn = bytes.withUnsafeMutableBytes { b in
        guard let context = CGContext(
          data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * (grey ? 1 : 4), space: space,
          bitmapInfo: grey ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        if image.alphaInfo != .none && image.alphaInfo != .noneSkipLast && image.alphaInfo != .noneSkipFirst { context.setBlendMode(.normal) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
      }
      guard drawn else { throw unreadable }
      return PicturePixels(width: w, height: h, layout: role == .color ? .color : grey ? .single : .plain, bytes: bytes)
    case .opacity:
      guard let source = CGImageSourceCreateWithData(file as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw unreadable }
      let (w, h) = try size(image.width, image.height)
      if let clear = clearness(image) { return PicturePixels(width: w, height: h, layout: .single, bytes: clear) }
      let read = try decode(file, .data, draw: draw)
      return read.layout == .single ? read : PicturePixels(width: w, height: h, layout: .single, bytes: stride(from: 0, to: read.bytes.count, by: 4).map { read.bytes[$0] })
    case .height:
      var values: [Float], w: Int, h: Int
      if let image = CIImage(data: file, options: [.colorSpace: NSNull()]), image.extent.width >= 1 {
        (w, h) = try size(Int(image.extent.width), Int(image.extent.height))
        values = [Float](repeating: 0, count: w * h)
        try values.withUnsafeMutableBytes { try read(image, raw, .Rf, w, h, into: $0) }
      } else if file.starts(with: [0x76, 0x2f, 0x31, 0x01]) {
        // Most scans come with a kind of compression that the system does not read.
        let exr = try OpenEXR(file)
        guard let grey = exr.grey else { throw unreadable }
        (w, h) = try size(exr.width, exr.height)
        values = try exr.channel(grey)
      } else {
        throw unreadable
      }
      return try heights(&values, w, h)
    case .light:
      guard let sky = CIImage(data: file), sky.extent.width >= 1 else { throw unreadable }
      let (w, h) = try size(Int(sky.extent.width), Int(sky.extent.height))
      // A sun can be brighter than half floats hold. It would be infinite, and with it all that it lights.
      let most: CGFloat = 65504, image = sky.applyingFilter("CIColorClamp", parameters: ["inputMaxComponents": CIVector(x: most, y: most, z: most, w: 1)])
      var bytes = [UInt8](repeating: 0, count: w * h * 8)
      try bytes.withUnsafeMutableBytes { try read(image, lit, .RGBAh, w, h, into: $0) }
      return PicturePixels(width: w, height: h, layout: .light, bytes: bytes)
    }
  }

  /// Stretches heights from their lowest to their highest over 16 bits.
  private static func heights(_ values: inout [Float], _ w: Int, _ h: Int) throws -> PicturePixels {
    let count = vDSP_Length(values.count)
    var low: Float = 0, high: Float = 0
    vDSP_minv(values, 1, &low, count)
    vDSP_maxv(values, 1, &high, count)
    guard low.isFinite, high.isFinite else { throw StudioError.invalid("This height picture has numbers that are not finite.") }
    var scale = high > low ? 65535 / (high - low) : 0, shift = -low * scale
    values.withUnsafeMutableBufferPointer { v in
      vDSP_vsmsa(v.baseAddress!, 1, &scale, &shift, v.baseAddress!, 1, count)
      // Rounding may end a hair outside.
      var least: Float = 0, most: Float = 65535
      vDSP_vclip(v.baseAddress!, 1, &least, &most, v.baseAddress!, 1, count)
    }
    var bytes = [UInt8](repeating: 0, count: values.count * 2)
    bytes.withUnsafeMutableBytes { vDSP_vfixru16(values, 1, $0.bindMemory(to: UInt16.self).baseAddress!, 1, count) }
    return PicturePixels(width: w, height: h, layout: .fine, bytes: bytes)
  }
}

/// The textures of the pictures that some renderer still shows. Each is made once for all of them.
final class PictureStore: @unchecked Sendable {
  static let shared = PictureStore()
  private struct Weak { weak var texture: (any MTLTexture)? }
  private struct Key: Hashable { let image: UUID; let device: UInt64 }
  private let known = OSAllocatedUnfairLock(uncheckedState: [Key: Weak]())
  private let queues = OSAllocatedUnfairLock(uncheckedState: [UInt64: any MTLCommandQueue]())
  /// For tests: whether the GPU has done some work, or it was lost.
  var isDone: (any MTLCommandBuffer) -> Bool = { $0.status == .completed }

  func textures(_ images: [SceneImage], _ device: any MTLDevice) throws -> [any MTLTexture] {
    let results = OSAllocatedUnfairLock(uncheckedState: [Result<any MTLTexture, any Error>?](repeating: nil, count: images.count))
    let gate = DispatchSemaphore(value: 4)
    DispatchQueue.concurrentPerform(iterations: images.count) { i in
      // A large picture takes a few hundred megabytes while it is read.
      gate.wait()
      defer { gate.signal() }
      let result = Result { try texture(images[i], device) }
      results.withLockUnchecked { $0[i] = result }
    }
    return try results.withLockUnchecked { $0 }.map { try $0!.get() }
  }

  private func texture(_ image: SceneImage, _ device: any MTLDevice) throws -> any MTLTexture {
    let key = Key(image: image.id, device: device.registryID)
    if let made = known.withLockUnchecked({ $0[key]?.texture }) { return made }
    let texture = try make(image.pixelsOfFile(), device)
    texture.label = "Picture \(image.role?.rawValue ?? "")"
    known.withLockUnchecked { known in
      known[key] = Weak(texture: texture)
      if known.count > 64 { known = known.filter { $0.value.texture != nil } }
    }
    return texture
  }

  private func make(_ p: PicturePixels, _ device: any MTLDevice) throws -> any MTLTexture {
    let failure = StudioError.invalid("Image allocation failed.")
    let format: MTLPixelFormat = switch p.layout {
    case .color: .rgba8Unorm_srgb
    case .plain: .rgba8Unorm
    case .single: .r8Unorm
    case .fine: .r16Unorm
    case .light: .rgba16Float
    }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: p.width, height: p.height, mipmapped: p.layout != .light)
    descriptor.storageMode = .shared
    descriptor.usage = .shaderRead
    // One number answers for all three.
    if p.layout == .single || p.layout == .fine { descriptor.swizzle = MTLTextureSwizzleChannels(red: .red, green: .red, blue: .red, alpha: .one) }
    guard let whole = device.makeTexture(descriptor: descriptor) else { throw failure }
    p.bytes.withUnsafeBytes {
      whole.replace(region: MTLRegionMake2D(0, 0, p.width, p.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: p.width * p.layout.bytes)
    }
    if whole.mipmapLevelCount > 1 {
      try onGPU { again in
        let queue = try queues.withLockUnchecked { queues in
          if !again, let queue = queues[device.registryID] { return queue }
          guard let queue = device.makeCommandQueue() else { throw failure }
          queues[device.registryID] = queue
          return queue
        }
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder() else { throw failure }
        encoder.generateMipmaps(for: whole)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard isDone(commands) else { throw failure }
      }
    }
    return p.layout == .color || p.layout == .plain ? squeeze(whole, p, device) ?? whole : whole
  }

  /// The same picture at a quarter of the memory, or nil where the system cannot do it.
  private func squeeze(_ whole: any MTLTexture, _ p: PicturePixels, _ device: any MTLDevice) -> (any MTLTexture)? {
    guard device.supportsFamily(.apple2),
          let encoder = at_encoder_create(at_texel_format_rgba8_unorm, at_alpha_opaque, at_block_format_astc_4x4_ldr, at_alpha_opaque, nil) else { return nil }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: p.layout == .color ? .astc_4x4_srgb : .astc_4x4_ldr, width: p.width, height: p.height, mipmapped: true)
    descriptor.storageMode = .shared
    descriptor.usage = .shaderRead
    guard let result = device.makeTexture(descriptor: descriptor) else { return nil }
    var flags = at_flags_skip_error_calculation.rawValue
    if p.layout == .plain { flags |= at_flags_weight_channels_equally.rawValue }
    let texels = UnsafeMutableRawPointer.allocate(byteCount: p.width * p.height * 4, alignment: 16)
    let blocks = UnsafeMutableRawPointer.allocate(byteCount: (p.width + 3) / 4 * ((p.height + 3) / 4) * 16, alignment: 16)
    defer { texels.deallocate(); blocks.deallocate() }
    for level in 0..<result.mipmapLevelCount {
      let w = max(1, p.width >> level), h = max(1, p.height >> level), row = (w + 3) / 4 * 16
      let area = MTLRegionMake2D(0, 0, w, h)
      whole.getBytes(texels, bytesPerRow: w * 4, from: area, mipmapLevel: level)
      var from = at_texel_region_t(texels: texels, validSize: at_size_t(x: UInt32(w), y: UInt32(h), z: 1), rowBytes: w * 4, sliceBytes: 0)
      var to = at_block_buffer_t(blocks: blocks, rowBytes: row, sliceBytes: 0)
      guard at_encoder_compress_texels(encoder, &from, &to, 0.01, at_flags_t(rawValue: flags)) >= 0 else { return nil }
      result.replace(region: area, mipmapLevel: level, withBytes: blocks, bytesPerRow: row)
    }
    return result
  }
}
