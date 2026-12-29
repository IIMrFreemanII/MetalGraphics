import Foundation
import MetalGraphicsNodes
import simd

/// What the graph of an effect that is a cloud comes to. `EffectRecipe` is the same for air that moves.
public struct CloudRecipe: Equatable, Sendable {
  public enum Source: Equatable, Sendable { case made(CloudForm), file(CloudFiles) }
  public var source: Source
  /// How it looks where its numbers are 1: its density takes the light away that the cloud's own settings say.
  public var look: SmokeLook
  /// Whether it is another one at another time.
  public var moves: Bool {
    switch source {
    case .made(let form): form.moves
    case .file(let files): files.rate > 0
    }
  }
}

/// A file with a cloud in it, or a row of numbered ones that show one after the other.
public struct CloudFiles: Equatable, Sendable {
  public var path: String
  /// Which of its grids says how dense it is, "" for the one named density or else the first that can.
  public var grid: String
  public var up: VDBFile.Up
  /// Whether it stands on its place, instead of where the file has it.
  public var stands: Bool
  /// So many files a second, 0 for only this one, and the second at which the row begins.
  public var rate, start: Double

  public init(path: String, grid: String = "", up: VDBFile.Up = .auto, stands: Bool = true, rate: Double = 0, start: Double = 0) {
    (self.path, self.grid, self.up, self.stands, self.rate, self.start) = (path, grid, up, stands, rate, start)
  }

  /// The files that it shows, from its own one on: those in the same folder that are named alike but for the number at their end. Only its own when nothing plays.
  public func row() -> [String] {
    let url = URL(fileURLWithPath: path), name = url.deletingPathExtension().lastPathComponent, digits = name.reversed().prefix { $0.isASCII && $0.isNumber }.count
    guard rate > 0, digits > 0, digits < 10, let first = Int(name.suffix(digits)) else { return [path] }
    let folder = url.deletingLastPathComponent(), start = name.dropLast(digits), end = "." + url.pathExtension
    let all = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { file -> (number: Int, file: String)? in
      guard file.hasPrefix(start), file.hasSuffix(end), file.count > start.count + end.count else { return nil }
      let number = file.dropFirst(start.count).dropLast(end.count)
      return number.allSatisfy { $0.isASCII && $0.isNumber } ? Int(number).flatMap { $0 >= first ? ($0, file) : nil } : nil
    }
    return all.isEmpty ? [path] : all.sorted { $0.number < $1.number }.map { folder.appendingPathComponent($0.file).path }
  }
  /// Which of so many files shows so many seconds into the scene. Before the row begins it is the first, and after its end the last.
  public func picture(at seconds: Double, of count: Int) -> Int { count > 1 ? Int(min(max((seconds - start) * rate + 1e-6, 0), Double(count - 1))) : 0 }
}

extension EffectGraph {
  /// The ready effect of + Add ▸ Effect ▸ Cloud: a small heap cloud. Whoever wants one of a kilometre makes its object larger, and it looks the same.
  public static var cloud: EffectGraph { ready(EffectNode(id: "cloud", kind: .cloud)) }
  /// The ready effect of + Add ▸ Effect ▸ Fog: a thin bank of it on the ground that a light wind draws along.
  public static var fog: EffectGraph {
    ready(EffectNode(id: "cloud", kind: .cloud, settings: [
      "shape": .text("box"), "size": .vector([16, 1.4, 16]), "distance": .number(6), "fill": .number(0.6), "billows": .number(2.5), "detail": .number(5), "rough": .number(0.5), "soft": .number(0.8),
      "wisps": .number(0.3), "settles": .number(0.7), "pace": .number(2), "cell": .number(0.06),
    ]), wind: EffectNode(id: "wind", kind: .wind, settings: ["wind": .vector([0.15, 0, 0.05])]))
  }
  /// The ready effect of a cloud that another program has written.
  public static func cloud(file path: String) -> EffectGraph { ready(EffectNode(id: "cloud", kind: .cloudFile, settings: ["path": .text(path)])) }

  private static func ready(_ cloud: EffectNode, wind: EffectNode? = nil) -> EffectGraph {
    EffectGraph(nodes: (wind.map { [$0] } ?? []) + [
      EffectNode(id: cloud.id, kind: cloud.kind, settings: cloud.settings, position: [220, 0]),
      EffectNode(id: "smokeLook", kind: .smokeLook, settings: ["color": .vector([1, 1, 1]), "onwards": .number(0.85)], position: [440, 0]),
      EffectNode(id: "output", kind: .output, position: [660, 0]),
    ], wires: (wind.map { [WiredLink(.init($0.id, "out"), .init(cloud.id, "forces"))] } ?? []) + [
      WiredLink(.init(cloud.id, "gas"), .init("smokeLook", "gas")),
      WiredLink(.init("smokeLook", "look"), .init("output", "looks")),
    ])
  }

  /// Whether it is a cloud, made of noise or from a file. What it comes to then is `clouded()`.
  public var isCloud: Bool { nodes.contains { $0.kind == .cloud || $0.kind == .cloudFile } }

  /// What an effect that is a cloud comes to. Only what is wired up counts, as in `recipe()`.
  public func clouded() throws -> CloudRecipe {
    try validate()
    guard let cloud = nodes.first(where: { $0.kind == .cloud || $0.kind == .cloudFile }) else { throw EffectError("This effect has no cloud.") }
    guard let smoke = looks.first(where: { $0.kind == .smokeLook }) else { throw EffectError("Nothing leads to \"Output\".") }
    var look = SmokeLook(color: smoke.vector("color"), density: smoke.number("density"), onwards: smoke.number("onwards"))
    if cloud.kind == .cloudFile {
      let path = cloud.word("path")
      guard !path.isEmpty else { throw EffectError("Choose the file of the cloud.") }
      // Smoke of density 1 takes 8.7 of the light away in a metre where there is a gram of it.
      look.density *= cloud.number("density") / 8.7
      return CloudRecipe(source: .file(CloudFiles(path: path, grid: cloud.word("grid"), up: VDBFile.Up(rawValue: cloud.word("up")) ?? .auto, stands: cloud.value("stands") == .flag(true),
                                                  rate: Double(cloud.number("rate")), start: Double(cloud.number("start")))), look: look)
    }
    var wind = SIMD3<Float>.zero
    for force in leading(to: cloud, "forces") {
      switch force.kind {
      case .wind: wind += force.vector("wind")
      case .turbulence: throw EffectError("Turbulence moves only air.")
      default: break
      }
    }
    // As far as one can see is where a fiftieth of the light is left.
    look.density *= 3.912 / cloud.number("distance") / 8.7
    return CloudRecipe(source: .made(CloudForm(
      shape: CloudForm.Shape(rawValue: cloud.word("shape")) ?? .ball, size: cloud.vector("size"), fill: cloud.number("fill"), billows: cloud.number("billows"), detail: Int(cloud.number("detail")),
      rough: cloud.number("rough"), soft: cloud.number("soft"), wisps: cloud.number("wisps"), flat: cloud.number("flat"), settles: cloud.number("settles"), seed: Int(cloud.number("seed")),
      drift: wind, pace: cloud.number("pace"), cell: cloud.number("cell"))), look: look)
  }
}
