import Foundation

/// Where the sources an agent works on are: an app's package, and the MetalGraphics library's
/// checkout. An app may live in a repository of its own beside the library
/// (docs/ConsumerProjectsPlan.md), so the two can differ.
public enum AgentProjectRoot {
  /// The nearest folder above `file` with a `Package.swift`, or nil.
  public static func package(containing file: String) -> URL? {
    var folder = URL(fileURLWithPath: file).deletingLastPathComponent()
    while folder.path != "/" {
      if FileManager.default.fileExists(atPath: folder.appendingPathComponent("Package.swift").path) { return folder }
      folder.deleteLastPathComponent()
    }
    return nil
  }

  /// The library's checkout: the package that holds this file, when its sources are on disk
  /// (debug builds run from a checkout or an app's `.build/checkouts`), else nil.
  public static let library: URL? = {
    guard let root = package(containing: #filePath),
          FileManager.default.fileExists(atPath: root.appendingPathComponent("Sources/MetalGraphicsAgent").path) else { return nil }
    return root
  }()

  /// The library's Claude plugin skills (`ClaudePlugin/skills`), when the checkout has them.
  public static var pluginSkills: URL? {
    guard let skills = library?.appendingPathComponent("ClaudePlugin/skills", isDirectory: true),
          FileManager.default.fileExists(atPath: skills.path) else { return nil }
    return skills
  }
}
