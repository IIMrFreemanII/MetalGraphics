import Darwin
import XCTest
import ProfilerRuntime
@testable import ProfilerModel

@inline(never)
@_cdecl("mg_symbolicator_target_xyzzy")
func symbolicatorTargetXyzzy() -> Int { Int.random(in: 0..<10) }

final class SymbolicatorTests: XCTestCase {
  private func image(containing function: @convention(c) () -> Int) -> (ProfilerChunk.Image, UInt64) {
    let address = UInt(bitPattern: unsafeBitCast(function, to: UnsafeRawPointer.self))
    var info = Dl_info()
    XCTAssertNotEqual(dladdr(UnsafeRawPointer(bitPattern: address), &info), 0)
    let path = String(cString: info.dli_fname)
    let base = UInt64(UInt(bitPattern: info.dli_fbase))
    return (ProfilerChunk.Image(path: path, uuid: "", address: base, size: 0), UInt64(address))
  }

  func testResolvesAFunctionOfTheTestProcess() throws {
    try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/atos"))
    let (image, address) = self.image(containing: symbolicatorTargetXyzzy)
    let symbolicator = Symbolicator(images: [image])
    let name = symbolicator.symbol(address)
    XCTAssertTrue(name.lowercased().contains("xyzzy"), "got \(name)")
    XCTAssertFalse(name.contains(" (in "))
    // Cached: the same answer again.
    XCTAssertEqual(symbolicator.symbol(address), name)
  }

  func testPrefetchResolvesABatch() throws {
    try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/atos"))
    let (image, address) = self.image(containing: symbolicatorTargetXyzzy)
    let symbolicator = Symbolicator(images: [image])
    symbolicator.prefetch([address, address, address + 1])
    XCTAssertTrue(symbolicator.symbol(address).lowercased().contains("xyzzy"))
  }

  func testAnAddressInNoImageIsHex() {
    let symbolicator = Symbolicator(images: [ProfilerChunk.Image(path: "/nope", uuid: "", address: 0x1000, size: 0x100)])
    XCTAssertEqual(symbolicator.symbol(0x5000), "0x5000")
    XCTAssertEqual(symbolicator.symbol(0x10), "0x10")
  }

  func testAFailingAtosFallsBackToHex() {
    let symbolicator = Symbolicator(images: [ProfilerChunk.Image(path: "/definitely/not/here", uuid: "", address: 0x1000, size: 0x100)])
    XCTAssertEqual(symbolicator.symbol(0x1010), "0x1010")
  }

  func testCleaningAtosOutput() {
    XCTAssertEqual(Symbolicator.clean("foo(bar:) (in Editor) (Foo.swift:12)", hex: "0x10"), "foo(bar:)")
    XCTAssertEqual(Symbolicator.clean("0x10", hex: "0x10"), "0x10")
    XCTAssertEqual(Symbolicator.clean("main (in a.out) + 4", hex: "0x10"), "main")
  }

  func testStaticSymbols() {
    let symbols = StaticSymbols([1: "one"])
    XCTAssertEqual(symbols.symbol(1), "one")
    XCTAssertEqual(symbols.symbol(255), "0xff")
  }

  /// An address in no recorded image counts as resolved (to its hex) once prefetched, so a caller
  /// that prefetches until nothing is left stops (the Profiler's flame graph did not, and redrew
  /// every frame).
  func testAnAddressOutsideEveryImageIsResolvedToItsHex() {
    let symbols = Symbolicator(images: [.init(path: "/nonexistent", uuid: "", address: 0x1_0000_0000, size: 0x1000)])
    let outside: UInt64 = 0x42
    XCTAssertEqual(symbols.unresolved([outside]), [outside])
    symbols.prefetch([outside])
    XCTAssertEqual(symbols.unresolved([outside]), [])
    XCTAssertEqual(symbols.cacheOnly.symbol(outside), "0x42")
  }

  func testTheCacheOnlyResolverNeverRunsAtos() {
    let symbols = Symbolicator(images: [.init(path: "/usr/lib/dyld", uuid: "", address: 0x1000, size: 0x10_0000)])
    // Not prefetched: the cache-only resolver answers with the hex at once.
    XCTAssertEqual(symbols.cacheOnly.symbol(0x2000), "0x2000")
    XCTAssertNil(symbols.cachedSymbol(0x2000))
  }
}
