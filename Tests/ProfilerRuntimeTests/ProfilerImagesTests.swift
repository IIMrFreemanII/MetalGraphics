import Darwin
import XCTest
@testable import ProfilerRuntime

final class ProfilerImagesTests: XCTestCase {
  func testSnapshotListsTheLoadedImages() throws {
    let images = ProfilerImages.snapshot()
    XCTAssertFalse(images.isEmpty)
    let executable = Bundle(for: Self.self).executablePath.map { ($0 as NSString).lastPathComponent }
    let known = images.first { image in
      image.path.hasSuffix("libswiftCore.dylib") || (executable.map { image.path.hasSuffix($0) } ?? false)
    }
    let image = try XCTUnwrap(known)
    XCTAssertEqual(image.uuid.count, 36)
    XCTAssertNotNil(UUID(uuidString: image.uuid))
    XCTAssertEqual(image.uuid, image.uuid.uppercased())
    XCTAssertGreaterThan(image.size, 0)
    XCTAssertGreaterThan(image.address, 0)
  }

  func testAFunctionOfTheTestsLivesInAnImageOfTheSnapshot() throws {
    let function: @convention(c) () -> Void = {}
    var info = Dl_info()
    XCTAssertNotEqual(dladdr(unsafeBitCast(function, to: UnsafeRawPointer.self), &info), 0)
    let base = UInt64(UInt(bitPattern: info.dli_fbase))
    let match = try XCTUnwrap(ProfilerImages.snapshot().first { $0.address == base })
    let address = UInt64(UInt(bitPattern: unsafeBitCast(function, to: UnsafeRawPointer.self)))
    XCTAssertTrue(address >= match.address && address < match.address + match.size, "inside its __TEXT")
  }

  func testTheChunkHoldsTheSnapshotAsJSON() throws {
    let bytes = ProfilerImages.chunk()
    var decoded: [ProfilerChunk.Image] = []
    bytes.withUnsafeBytes { raw in
      ProfilerFormat.forEachChunk(in: raw) { kind, _, payload in
        if kind == .images { decoded = (try? JSONDecoder().decode([ProfilerChunk.Image].self, from: Data(payload))) ?? [] }
      }
    }
    XCTAssertFalse(decoded.isEmpty)
  }
}
