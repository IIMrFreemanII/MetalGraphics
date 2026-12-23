#if DEBUG
import Foundation
import MetalGraphicsCore
import XCTest

/// Which folders hot reload watches: an app in a repository of its own is watched too.
final class HotReloadRootsTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appending(path: "HotReloadRoots-\(UUID().uuidString)").standardizedFileURL
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

  /// A file at `path`, with the folders above it.
  @discardableResult private func file(_ path: String, _ data: Data = Data()) throws -> URL {
    let url = folder.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
    return url
  }
  /// An executable in a DerivedData folder that names `workspace`.
  private func derivedData(_ workspace: String) throws -> URL {
    let info = ["WorkspacePath": folder.appending(path: workspace).path]
    try file("Derived/App-abc/info.plist", PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0))
    return try file("Derived/App-abc/Build/Products/Debug/App")
  }

  func testAnAppFindsItsPackageFromItsBuildFolder() throws {
    try file("App/Package.swift")
    let app = folder.appending(path: "App").path
    XCTAssertEqual(HotReload.appRoot(of: try file("App/.build/arm64/debug/App"))?.path, app)
    XCTAssertEqual(HotReload.appRoot(of: try file("App/build/App.app/Contents/MacOS/App"))?.path, app)
  }

  func testAnAppFindsItsPackageThroughDerivedData() throws {
    try file("App/Package.swift")
    let app = folder.appending(path: "App").path
    XCTAssertEqual(HotReload.appRoot(of: try derivedData("App"))?.path, app)
    XCTAssertEqual(HotReload.appRoot(of: try derivedData("App/.swiftpm/xcode/package.xcworkspace"))?.path, app)
  }

  func testAnAppWithoutItsPackageHasNoRoot() throws {
    XCTAssertNil(HotReload.appRoot(of: try file("Applications/App.app/Contents/MacOS/App")))
    XCTAssertNil(HotReload.appRoot(of: try derivedData("Gone")))
  }

  func testOnlyAnXcodeBuildHasCompileCommands() throws {
    try file("App/Package.swift")
    let logs = folder.appending(path: "App/.build/xcode/Logs/Build")
    try file("App/.build/xcode/Logs/Build/1.xcactivitylog")
    let roots = [folder.appending(path: "App")]
    func found(_ executable: String) throws -> String? { HotReload.buildLogs(of: try file(executable), roots: roots)?.path }
    XCTAssertEqual(try found("App/.build/xcode/Build/Products/Debug/App"), logs.path)
    XCTAssertEqual(try found("App/build/App.app/Contents/MacOS/App"), logs.path)
    XCTAssertNil(try found("App/.build/out/Products/Debug/App"))
    XCTAssertNil(try found("Derived/App-abc/Build/Products/Debug/App"), "a DerivedData folder without logs")
    // Xcode deletes older logs; the build script keeps every file's command here.
    try file("App/.build/xcode/HotReload/commands.xcactivitylog")
    XCTAssertEqual(try found("App/.build/xcode/Build/Products/Debug/App"), folder.appending(path: "App/.build/xcode/HotReload").path)
  }

  /// Another app's build log, in the library's build folder, must not become this app's.
  func testOnlySourcesAreWatched() throws {
    try file("App/Package.swift")
    try file("App/Sources/App/App.swift")
    let watched = HotReload.watched([folder.appending(path: "App"), folder.appending(path: "Flat")]).map(\.path)
    XCTAssertEqual(watched.first, folder.appending(path: "App/Sources").path)
    XCTAssertEqual(watched[1], folder.appending(path: "Flat").path)
    XCTAssertFalse(watched.contains { $0.contains(".build") })
  }

  func testTheAppIsWatchedBesideTheLibrary() {
    let library = URL(fileURLWithPath: "/code/Library")
    func roots(_ app: String?) -> [String] {
      HotReload.roots(app: app.map { URL(fileURLWithPath: $0) }, library: library).map(\.path)
    }
    XCTAssertEqual(roots("/code/App"), ["/code/App", "/code/Library"])
    XCTAssertEqual(roots("/code/Library"), ["/code/Library"])
    XCTAssertEqual(roots("/code/Library/Examples/Notes"), ["/code/Library/Examples/Notes", "/code/Library"])
    XCTAssertEqual(roots(nil), ["/code/Library"])
  }
}
#endif
