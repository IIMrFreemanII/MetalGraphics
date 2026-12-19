import Foundation
import MetalGraphicsLib
import simd

/// The `image.*`, `mask.*` and `media.*` commands every app with an `ImageViewer`, a `MaskPainter`
/// or a `MediaPlayer` serves: each found by label in its registry (the newest when the label is
/// left out: `viewer`, `mask`, `player`) and run on its window's thread through the paths its
/// pointer and keys take, so a change reaches the app's bindings and `onStroke` as the user's
/// would. Each returns its `*.inspect`.
@MainActor public enum MediaAutomation {
  public static var commands: [String: AutomationHost.Command] {
    [
      "image.list": { _ in ["viewers": .array(ImageViewer.registry.labels.map { .string($0) })] },
      "image.inspect": { a in try await viewer(a) { _ in nil } },
      "image.zoom": { a in
        let to = a["to"]
        let step = a["step"].number.map { Int($0) }
        let anchor = try a["anchor"] == .null ? SIMD2<Float>.zero : AutomationInspector.point(a["anchor"])
        guard to != .null || step != nil else {
          throw invalid("image.zoom needs to (a zoom, 1 fitted; \"fit\"; \"actual\") or step (1 in, -1 out).")
        }
        return try await viewer(a) { v in
          if let step { v.step(step) }
          else if to.string == "fit" { v.fitToView() }
          else if to.string == "actual" { v.actualSize() }
          else if let zoom = to.number { v.setZoomLevel(Float(zoom), anchor: anchor) }
          else { return "image.zoom's to is a number, \"fit\" or \"actual\"." }
          return nil
        }
      },
      "image.pan": { a in
        let by = try AutomationInspector.point(a["by"])
        return try await viewer(a) { v in v.pan(by: by); return nil }
      },
      "image.split": { a in
        guard let to = a["to"].number else { throw invalid("image.split needs to: the divider, 0 to 1.") }
        return try await viewer(a) { v in
          guard v.mode == .split else { return "The viewer is not comparing in split mode." }
          v.setSplit(Float(to))
          return nil
        }
      },

      "mask.list": { _ in ["masks": .array(MaskPainter.registry.labels.map { .string($0) })] },
      "mask.inspect": { a in try await mask(a) { _ in nil } },
      "mask.stroke": { a in
        guard let list = a["points"].array, !list.isEmpty else {
          throw invalid("mask.stroke needs points: [[x, y], …], 0 to 1 across and down the image.")
        }
        let points = try list.map { try AutomationInspector.point($0) }
        let width = a["width"].number.map(Float.init)
        let erase = a["erase"].bool
        return try await mask(a) { m in
          guard m.image != nil else { return "The painter has no image." }
          m.paint(MaskStroke(points: points, width: width ?? m.brush, erase: erase ?? m.erasing))
          return nil
        }
      },

      "media.list": { _ in ["players": .array(MediaPlayer.registry.labels.map { .string($0) })] },
      "media.inspect": { a in try await player(a) { _ in nil } },
      "media.play": { a in try await player(a) { p in p.play(); return nil } },
      "media.pause": { a in try await player(a) { p in p.pause(); return nil } },
      "media.toggle": { a in try await player(a) { p in p.toggle(); return nil } },
      "media.seek": { a in
        let seconds = a["to"].number
        let fraction = a["fraction"].number
        guard seconds != nil || fraction != nil else {
          throw invalid("media.seek needs to (seconds) or fraction (0 to 1).")
        }
        return try await player(a) { p in
          if let seconds { p.seek(to: seconds) } else if let fraction { p.seek(fraction: fraction) }
          return nil
        }
      },
    ]
  }

  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_argument", message) }

  nonisolated static func point(_ p: SIMD2<Float>) -> AutomationValue { .array([.number(Double(p.x)), .number(Double(p.y))]) }

  /// Runs `change` on the viewer labelled `viewer`; a returned message is an `invalid_argument`.
  static func viewer(_ a: AutomationValue, _ change: @escaping @Sendable (ImageViewer) -> String?) async throws -> AutomationValue {
    let label = a["viewer"].string
    let result = await ImageViewer.registry.perform(label) { v in change(v) }
    try check(result ?? nil, found: result != nil, label: label, kind: "image viewer", code: "viewer_not_found",
              labels: ImageViewer.registry.labels)
    await AutomationHost.settle()
    guard let value = await ImageViewer.registry.perform(label, { v in snapshot(v) }) else {
      throw AutomationError("viewer_not_found", "The image viewer went away.")
    }
    return value
  }

  static func mask(_ a: AutomationValue, _ change: @escaping @Sendable (MaskPainter) -> String?) async throws -> AutomationValue {
    let label = a["mask"].string
    let result = await MaskPainter.registry.perform(label) { m in change(m) }
    try check(result ?? nil, found: result != nil, label: label, kind: "mask painter", code: "mask_not_found",
              labels: MaskPainter.registry.labels)
    await AutomationHost.settle()
    guard let value = await MaskPainter.registry.perform(label, { m in snapshot(m) }) else {
      throw AutomationError("mask_not_found", "The mask painter went away.")
    }
    return value
  }

  static func player(_ a: AutomationValue, _ change: @escaping @Sendable (MediaPlayer) -> String?) async throws -> AutomationValue {
    let label = a["player"].string
    let result = await MediaPlayer.registry.perform(label) { p in change(p) }
    try check(result ?? nil, found: result != nil, label: label, kind: "media player", code: "player_not_found",
              labels: MediaPlayer.registry.labels)
    await AutomationHost.settle()
    guard let value = await MediaPlayer.registry.perform(label, { p in snapshot(p) }) else {
      throw AutomationError("player_not_found", "The media player went away.")
    }
    return value
  }

  private static func check(
    _ failure: String?, found: Bool, label: String?, kind: String, code: String, labels: [String]
  ) throws {
    guard found else {
      throw AutomationError(
        code, label.map { "No \(kind) labelled \($0)." } ?? "No \(kind) is mounted.",
        details: ["labels": .array(labels.map { .string($0) })]
      )
    }
    if let failure { throw invalid(failure) }
  }

  nonisolated static func snapshot(_ v: ImageViewer) -> AutomationValue {
    let frame = v.imageFrame
    func size(_ t: BitmapTexture?) -> AutomationValue {
      t.map { .array([.number(Double($0.pixelSize.x)), .number(Double($0.pixelSize.y))]) } ?? .null
    }
    return [
      "viewer": .string(v.label), "mode": .string(v.mode.rawValue),
      "zoom": .number(Double(v.zoom.zoom)), "offset": point(v.zoom.offset),
      "percent": .number(Double(v.zoom.percent(fit: v.fit))), "fitted": .bool(v.zoom.isFitted),
      "split": .number(Double(v.split)),
      "image": size(v.image), "compare": size(v.compare), "difference": size(v.difference),
      "frame": .array([frame.origin.x, frame.origin.y, frame.size.x, frame.size.y].map { .number(Double($0)) }),
      "size": point(v.hitSize),
    ]
  }

  nonisolated static func snapshot(_ m: MaskPainter) -> AutomationValue {
    [
      "mask": .string(m.label), "strokes": .number(Double(m.strokes.count)), "brush": .number(Double(m.brush)),
      "erasing": .bool(m.erasing), "base": .bool(m.base != nil),
      "image": m.image.map { .array([.number(Double($0.pixelSize.x)), .number(Double($0.pixelSize.y))]) } ?? .null,
      "coverage": .number((m.coverage * 1000).rounded() / 1000),
    ]
  }

  nonisolated static func snapshot(_ p: MediaPlayer) -> AutomationValue {
    [
      "player": .string(p.label), "kind": .string(p.kind.rawValue),
      "name": p.name.map(AutomationValue.string) ?? .null,
      "duration": .number(p.duration), "position": .number((p.position * 1000).rounded() / 1000),
      "playing": .bool(p.isPlaying), "muted": .bool(p.isMuted), "peaks": .number(Double(p.peaks.count)),
    ]
  }
}
