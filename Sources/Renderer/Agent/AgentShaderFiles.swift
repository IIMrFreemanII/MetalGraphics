import Foundation


/// The shader sources the agent may read and edit: the renderer's `.metal` files only.
enum AgentShaderFiles {
  static func isAllowedName(_ name: String) -> Bool {
    AgentReference.isShaderName(name)
  }

  /// `Sources/MetalGraphicsRendering/Shaders` in the source tree, in Debug builds that have it.
  static var directory: URL? {
    #if DEBUG
    if let root = ProcessInfo.processInfo.environment["METALGRAPHICS_SOURCE_ROOT"], !root.isEmpty {
      let url = URL(fileURLWithPath: root).appendingPathComponent("Sources/MetalGraphicsRendering/Shaders", isDirectory: true)
      return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    // This file is Sources/Renderer/Agent/AgentShaderFiles.swift.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let url = root.appendingPathComponent("Sources/MetalGraphicsRendering/Shaders", isDirectory: true)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
    #else
    return nil
    #endif
  }

  static func url(_ name: String) -> URL? {
    guard isAllowedName(name), let directory else { return nil }
    return directory.appendingPathComponent(name)
  }

  static var names: [String] {
    guard let directory,
          let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
    return files.filter(isAllowedName).sorted()
  }
}
