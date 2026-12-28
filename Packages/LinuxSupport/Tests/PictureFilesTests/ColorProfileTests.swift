import Foundation
import Testing
@testable import PictureFiles
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

/// 3x1, 8-bit RGB with the profile Display P3: (200, 100, 50), (128, 128, 128) and (0, 255, 0).
private let wide = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAABCAIAAACUgoPjAAABVWlDQ1BEaXNwbGF5IFAzAAB42pWQMUvDUBSFT6tS0DqIDg4OmcQhSkkFXRzaCqI4hKpgdXpNk1RI4yOJSMHNP1DwH6jg7GZxqKODgyA6iW5OTgouWp73JZHUwcH7uLyPwzmXywXS44xzpx9Aww288lJR2axsKZkXpOiFxQyfF3R9VfLP/7s+HiLv3bSchf/VYM30Dfq/qHMG9wIgpRLr+wGXfEA85tFSxC3JdsSnkqsRX4Se9XKJ+IZYMeqsRvxKrFZ7dLuHG86eEe8gt8+a7saanEM9gUXswAeHA4YmFOjI/+GfDf0l7JK7CY9yNuoIKFMgRU4wiZfhwsAMVGINOWpN3jm+3318PzXRDp+BhY4Q4jLRVjrA+RydrJ1oU/PAyBBw3ebMY6HUR522LODtDBiuAKO3lNn2rbwWbZ8tAgNPQrxPApkjoNsS4vNYiO4JhR+BK/cbA6diE+VG87gAAAASSURBVHjaYziRYtTQ0MDwnwEAFQ4D3ml6jisAAAAASUVORK5CYII=")!

@Test func widerColoursBecomeThoseOfSRGB() throws {
  #expect(try PictureFile.colors(wide).bytes == [200, 100, 50, 255, 128, 128, 128, 255, 0, 255, 0, 255])
  let shown = try PictureFile.shown(wide)
  #expect((shown.width, shown.height) == (3, 1))
  // Red gets redder, as there is less of it in sRGB. Grey stays, and a green that sRGB does not have is as green as that goes.
  #expect(shown.bytes == [215, 93, 31, 255, 128, 128, 128, 255, 0, 255, 0, 255], "\(shown.bytes)")
}

/// A profile of its own making: a header, a table of tags and what they name.
private func profile(_ space: String, _ tags: [(name: String, bytes: [UInt8])]) -> [UInt8] {
  func whole(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(value >> $0 & 255) } }
  var header = [UInt8](repeating: 0, count: 128), table = whole(tags.count), rest = [UInt8]()
  header.replaceSubrange(16..<20, with: space.utf8)
  header.replaceSubrange(20..<24, with: "XYZ ".utf8)
  header.replaceSubrange(36..<40, with: "acsp".utf8)
  for tag in tags {
    table += Array(tag.name.utf8) + whole(132 + 12 * tags.count + rest.count) + whole(tag.bytes.count)
    rest += tag.bytes
  }
  return header + table + rest
}
private func place(_ x: Double, _ y: Double, _ z: Double) -> [UInt8] {
  Array("XYZ \0\0\0\0".utf8) + [x, y, z].flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: Int((value * 65536).rounded()) >> $0) } }
}
private let ofSRGB = [("rXYZ", place(0.4360747, 0.2225045, 0.0139322)), ("gXYZ", place(0.3850649, 0.7168786, 0.0971045)), ("bXYZ", place(0.1430804, 0.0606169, 0.7141733))]

@Test func aCurveIsAPowerATableOrNone() throws {
  let square = Array("curv\0\0\0\0".utf8) + [0, 0, 0, 1, 2, 0], table = Array("curv\0\0\0\0".utf8) + [0, 0, 0, 3, 0, 0, 0x40, 0, 0xFF, 0xFF], none = Array("curv\0\0\0\0".utf8) + [0, 0, 0, 0]
  let curved = try #require(ColorProfile(profile("RGB ", ofSRGB + [("rTRC", square), ("gTRC", table), ("bTRC", none)])))
  // 128 of 255 is 0.252 of the light when squared, 0.253 by the table, and 0.502 as it is.
  let shown = curved.shown([128, 0, 0, 255, 0, 128, 0, 255, 0, 0, 128, 255])
  #expect(shown[0] == 137 && abs(Int(shown[5]) - 138) <= 1 && shown[10] == 188, "\(shown)")
  #expect(!curved.isSRGB)
  let grey = try #require(ColorProfile(profile("GRAY", [("kTRC", square)])))
  #expect(grey.shown([128, 128, 128, 255]) == [137, 137, 137, 255])
}

@Test func whatCannotBeReadCountsAsNone() throws {
  let good = profile("RGB ", ofSRGB + ["rTRC", "gTRC", "bTRC"].map { ($0, Array("curv\0\0\0\0".utf8) + [0, 0, 0, 1, 2, 0]) })
  #expect(ColorProfile(good) != nil)
  for count in stride(from: 0, to: good.count, by: 7) { #expect(ColorProfile(Array(good[..<count])) == nil, "\(count) bytes") }
  #expect(ColorProfile(profile("CMYK", [])) == nil && ColorProfile(profile("RGB ", ofSRGB)) == nil)
  var strange = good
  for i in 128..<good.count { strange[i] = 0xFF }
  #expect(ColorProfile(strange) == nil)
  // A table that says it has two million numbers, of which there are half.
  let short = Array("curv\0\0\0\0".utf8) + [0, 0x20, 0, 0] + [UInt8](repeating: 0x80, count: 2 << 20)
  #expect(ColorProfile(profile("GRAY", [("kTRC", short)])) == nil)
}

#if canImport(ImageIO)
/// Colours of all kinds, as a file of a Mac with this profile, and as that Mac shows them in sRGB. Each has a square to itself, as readers of JPEG differ in how they draw out its colours.
private func file(_ space: String, _ type: String) throws -> (file: Data, shown: [UInt8]) {
  let side = 240, space = try #require(CGColorSpace(name: space as CFString)), isGrey = space.model == .monochrome, each = isGrey ? 1 : 4
  let info = isGrey ? CGImageAlphaInfo.none : .noneSkipLast
  func context(_ bytes: UnsafeMutableRawPointer?, _ space: CGColorSpace, _ each: Int, _ info: CGImageAlphaInfo) throws -> CGContext {
    try #require(CGContext(data: bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: each * side, space: space, bitmapInfo: info.rawValue))
  }
  let there = try context(nil, space, each, info), room = try #require(there.data).assumingMemoryBound(to: UInt8.self)
  for i in 0..<side * side {
    let one = i / side / 16 * 15 + i % side / 16, color = [UInt8(one % 6 * 51), UInt8(one / 6 % 6 * 51), UInt8(one / 36 % 6 * 51), 255]
    if isGrey { room[i] = UInt8(one) } else { for k in 0..<4 { room[4 * i + k] = color[k] } }
  }
  let data = NSMutableData(), made = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
  CGImageDestinationAddImage(made, try #require(there.makeImage()), [kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
  #expect(CGImageDestinationFinalize(made))
  let source = try #require(CGImageSourceCreateWithData(data, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  var shown = [UInt8](repeating: 0, count: 4 * side * side)
  try shown.withUnsafeMutableBytes { bytes in
    try context(bytes.baseAddress, #require(CGColorSpace(name: CGColorSpace.sRGB)), 4, .noneSkipLast).draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
  }
  return (data as Data, shown)
}

@Test(arguments: [CGColorSpace.displayP3, CGColorSpace.adobeRGB1998, CGColorSpace.dcip3, CGColorSpace.rommrgb, CGColorSpace.linearGray].map { $0 as String }, ["public.png", "public.jpeg"])
func aMacShowsTheSame(_ space: String, _ type: String) throws {
  let (file, wanted) = try file(space, type), picture = try PictureFile.shown(file), found = picture.bytes
  #expect(found != (try PictureFile.colors(file).bytes))
  #expect(picture.difference(from: wanted) < 0.002)
  // Two readers of a JPEG already differ by a step here and there, which is several in the dark.
  guard type == "public.png" else { return }
  let far = zip(found, wanted).enumerated().filter { $0.offset % 4 < 3 && abs(Int($0.element.0) - Int($0.element.1)) > 2 }
  #expect(far.isEmpty, "\(far.count) of \(found.count), e.g. \(far.prefix(6).map { ($0.offset, $0.element.0, $0.element.1) })")
}

@Test(arguments: ["public.png", "public.jpeg"]) func whatIsSRGBStays(_ type: String) throws {
  let file = try file(CGColorSpace.sRGB as String, type).file
  #expect(ColorProfile(of: file)?.isSRGB ?? true)
  #expect(try PictureFile.shown(file) == PictureFile.colors(file))
}
#endif
