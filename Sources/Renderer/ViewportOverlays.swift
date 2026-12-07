import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
import simd

extension SceneShading {
  var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// What a viewport draws besides the scene, saved in its panel's storage: the shading mode,
/// the grid, the transform gizmo and the hover outline.
struct ViewportOptions: Equatable, Sendable, RawRepresentable {
  var shading: SceneShading = .lit
  var grid = true
  var gizmos = true
  var hover = true

  init() {}

  init?(rawValue: String) {
    let parts = rawValue.split(separator: ",").map(String.init)
    guard parts.count == 4, let shading = SceneShading(rawValue: parts[0]) else { return nil }
    self.shading = shading
    grid = parts[1] == "1"
    gizmos = parts[2] == "1"
    hover = parts[3] == "1"
  }

  var rawValue: String { "\(shading.rawValue),\(grid ? 1 : 0),\(gizmos ? 1 : 0),\(hover ? 1 : 0)" }

  var automationValue: AutomationValue {
    ["shading": .string(shading.rawValue), "grid": .bool(grid), "gizmos": .bool(gizmos), "hover": .bool(hover)]
  }
}

/// A button with a face of its own that opens a menu of items when pressed: `Menu`, whose face is
/// fixed to a bordered pop-up. The items are made afresh each time it opens.
final class LabelMenu: SingleChildElement {
  private let button: Button
  private let menu: ContextMenuElement

  init(style: ButtonStyle, items: @escaping () -> [UIElement], @UIElementBuilder label: () -> [UIElement]) {
    let button = Button(label: label).buttonStyle(style)
    let menu = button.contextMenu(items)
    self.button = button
    self.menu = menu
    super.init()
    child = menu
    button.action = { [unowned menu] in menu.open() }
  }

  /// Opens the menu, as a press on its face does.
  func open() { menu.open() }
}

/// The view gizmo: the three world axes as the camera sees them, positive ends as letters on the
/// axis hue, negative ends as rings. Clicking an end turns the camera to look down that axis,
/// the centre switches perspective and orthographic. It draws when the camera or the hover
/// changes, and runs a clock only while it turns the camera.
final class ViewGizmo: UIRenderableElement {
  static let size = SIMD2<Float>(72, 92)
  enum Hit: Equatable { case end(CameraAxis), center }

  private enum Metrics {
    static let center = SIMD2<Float>(36, 36)
    static let arm: Float = 24
    static let positiveRadius: Float = 8
    static let negativeRadius: Float = 5
    static let centerRadius: Float = 7
    static let line: Float = 1.5
    static let captionY: Float = 72
    /// An end closer than this to the centre belongs to the centre (looking along its axis).
    static let minimumArm: Float = 6
  }

  private struct End {
    let axis: CameraAxis
    let point: SIMD2<Float>
    let depth: Float
    let positive: Bool
    let hue: ThemeHue
    let letter: String
  }

  private(set) var camera: OrbitCamera
  private(set) var hover: Hit?
  /// The yaw and pitch the gizmo wants the camera at, while it turns it.
  var onAngles: ((Float, Float) -> Void)?
  var onToggleProjection: (() -> Void)?
  private weak var context: UIContext?
  /// Where layout put it, in window points.
  private(set) var position = SIMD2<Float>.zero
  private var size = SIMD2<Float>.zero
  private var turn: (yaw: Float, toYaw: Float, pitch: Float, toPitch: Float) = (0, 0, 0, 0)
  private(set) var isTurning = false

  init(camera: OrbitCamera) {
    self.camera = camera
    super.init()
  }

  override func mount(_ context: UIContext) {
    self.context = context
    context.registerRenderableView(self)
  }

  override func unmount(_ context: UIContext) {
    context.unregisterRenderableView(self)
    self.context = nil
    isTurning = false
  }

  override func sizeThatFits(_ proposal: ProposedSize) -> SIMD2<Float> { Self.size }
  override func calcSize(_ proposal: ProposedSize) -> SIMD2<Float> { size = Self.size; return size }
  override func getSize() -> SIMD2<Float> { size }
  override func calcPosition(_ position: SIMD2<Float>) { self.position = position }

  // MARK: Camera

  func setCamera(_ next: OrbitCamera) {
    guard next.yaw != camera.yaw || next.pitch != camera.pitch || next.projection != camera.projection else { return }
    camera = next
    context?.invalidate(.render)
  }

  func setHover(_ next: Hit?) {
    guard next != hover else { return }
    hover = next
    context?.invalidate(.render)
  }

  /// The camera's axes in screen terms: x right, y down, and depth toward the viewer.
  private func project(_ v: SIMD3<Float>) -> (screen: SIMD2<Float>, depth: Float) {
    let yaw = camera.yaw, pitch = camera.pitch
    let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
    let backward = SIMD3<Float>(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
    let up = simd_cross(backward, right)
    return (SIMD2(simd_dot(v, right), -simd_dot(v, up)), simd_dot(v, backward))
  }

  private func ends() -> [End] {
    let table: [(CameraAxis, CameraAxis, SIMD3<Float>, ThemeHue, String)] = [
      (.positiveX, .negativeX, [1, 0, 0], .red, "X"),
      (.positiveY, .negativeY, [0, 1, 0], .green, "Y"),
      (.positiveZ, .negativeZ, [0, 0, 1], .blue, "Z"),
    ]
    var result: [End] = []
    for (plus, minus, vector, hue, letter) in table {
      let p = project(vector)
      result.append(End(axis: plus, point: Metrics.center + p.screen * Metrics.arm, depth: p.depth,
                        positive: true, hue: hue, letter: letter))
      result.append(End(axis: minus, point: Metrics.center - p.screen * Metrics.arm, depth: -p.depth,
                        positive: false, hue: hue, letter: letter))
    }
    return result
  }

  /// Where `axis`'s end is, in the gizmo's own points.
  func localPoint(of axis: CameraAxis) -> SIMD2<Float> {
    ends().first { $0.axis == axis }?.point ?? Metrics.center
  }

  static var centerPoint: SIMD2<Float> { Metrics.center }

  /// What a pointer at `point` (gizmo-local) is over: the nearest end to the viewer within its
  /// radius, else the centre disc.
  func hit(at point: SIMD2<Float>) -> Hit? {
    var best: End?
    for end in ends() {
      let radius = (end.positive ? Metrics.positiveRadius : Metrics.negativeRadius) + 2
      guard simd_distance(end.point, point) <= radius,
            simd_distance(end.point, Metrics.center) >= Metrics.minimumArm else { continue }
      if best == nil || end.depth > best!.depth { best = end }
    }
    if let best { return .end(best.axis) }
    return simd_distance(point, Metrics.center) <= Metrics.centerRadius + 2 ? .center : nil
  }

  func tap(at point: SIMD2<Float>) {
    switch hit(at: point) {
    case .end(let axis): turn(to: axis)
    case .center: onToggleProjection?()
    case nil: break
    }
  }

  /// Turns the camera to look down `axis`'s end over the theme's navigation time, by the
  /// shorter way round in yaw.
  func turn(to axis: CameraAxis) {
    let target = OrbitCamera.angles(lookingFrom: axis)
    var delta = target.yaw - camera.yaw
    delta = atan2(sin(delta), cos(delta))
    // Looking straight down or up, the yaw is only the screen's roll: keep the view's.
    if abs(target.pitch) >= .pi / 2 - 1e-4 { delta = 0 }
    turn = (camera.yaw, camera.yaw + delta, camera.pitch, target.pitch)
    guard let context else { step(1); return }
    isTurning = true
    context.animator.set(self, .progress, from: Float(0), to: Float(1), Theme.current.motion.navigation, context) {
      element, value, _ in
      unsafeDowncast(element, to: ViewGizmo.self).step(value.x)
    }
  }

  fileprivate func step(_ t: Float) {
    let t = min(max(t, 0), 1)
    onAngles?(turn.yaw + (turn.toYaw - turn.yaw) * t, turn.pitch + (turn.toPitch - turn.pitch) * t)
    if t >= 1 { isTurning = false }
  }

  // MARK: Drawing

  override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    let scale = effect.scale
    let origin = effect.apply(to: position) - renderer.size * 0.5
    let opacity = effect.opacity
    func at(_ point: SIMD2<Float>) -> SIMD2<Float> { origin + point * scale }
    func faded(_ color: float4, _ alpha: Float = 1) -> float4 {
      var color = color
      color.w *= opacity * alpha
      return color
    }
    let center = at(Metrics.center)
    let centerHover = hover == .center
    renderer.draw(circle: Circle2D(position: center, radius: Metrics.centerRadius * scale,
                                   color: faded(centerHover ? .pressed : .fill)))
    var sorted = ends()
    sorted.sort { $0.depth < $1.depth }
    for end in sorted {
      let near = end.depth >= -0.05
      let alpha: Float = near ? 1 : 0.55
      let color = faded(.hue(end.hue), alpha)
      let point = at(end.point)
      if end.positive {
        renderer.draw(stroke: center, to: point, width: Metrics.line * scale, color: color)
      }
      let hovered = hover == .end(end.axis)
      if end.positive {
        let radius = (Metrics.positiveRadius + (hovered ? 1.5 : 0)) * scale
        renderer.draw(circle: Circle2D(position: point, radius: radius, color: color))
        let style = TextStyle(color: renderer.resolve(faded(.accentForeground)), fontSize: 10 * scale)
        let layout = layoutText(end.letter, style: style)
        renderer.draw(textLayout: layout, at: point - layout.size * 0.5, color: style.color)
      } else {
        let radius = (Metrics.negativeRadius + (hovered ? 1.5 : 0)) * scale
        if hovered {
          renderer.draw(circle: Circle2D(position: point, radius: radius, color: faded(.hue(end.hue), 0.35)))
        }
        renderer.draw(roundedRect: point - SIMD2(repeating: radius), size: SIMD2(repeating: radius * 2),
                      radii: SIMD4(repeating: radius), color: color, strokeWidth: Metrics.line * scale)
      }
    }
    let caption = camera.projection == .perspective ? "Persp" : "Ortho"
    let style = TextStyle(color: renderer.resolve(faded(.secondaryLabel)), fontSize: 11 * scale)
    let layout = layoutText(caption, style: style)
    renderer.draw(textLayout: layout, at: at(SIMD2(Self.size.x * 0.5, Metrics.captionY + 10)) - layout.size * 0.5,
                  color: style.color)
  }
}
