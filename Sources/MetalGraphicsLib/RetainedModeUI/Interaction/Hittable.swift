import simd

/// Something the pointer can hover, press and tap: a `HittableView`, which is hit anywhere in
/// its laid-out rect, or a `VectorCanvas` shape, which is hit only inside its own outline.
public protocol Hittable: AnyObject {
  var mounted: Bool { get }
  /// Top left corner and size of the rect the hit grid files it under, in points, window top
  /// left origin, y down. Nothing outside it can hit.
  var hitPosition: float2 { get }
  var hitSize: float2 { get }

  var isHovered: Bool { get set }
  var isPressed: Bool { get set }

  var onTap: ((Input) -> Void)? { get }
  var onHover: ((Bool, Input) -> Void)? { get }
  var onPress: ((Bool, Input) -> Void)? { get }
  /// Called as the pointer moves while the left button is held, after it went down on this view,
  /// wherever the pointer is by then.
  var onDrag: ((Input) -> Void)? { get }
  /// Its pointer style, continuous hover, tap gesture and `.gesture`, when it has any.
  var pointer: PointerHandlers? { get }

  /// Whether `point` — window top left origin, y down, in points — hits it.
  func hitTest(_ point: float2) -> Bool
}

extension Hittable {
  /// Whether the pointer has anything to deliver to it. One that has nothing is passed over:
  /// it neither takes the pointer nor stops it reaching what is under it.
  var handlesEvents: Bool {
    self.onTap != nil || self.onHover != nil || self.onPress != nil || self.onDrag != nil
      || self.pointer?.handlesEvents == true || (self as? HittableView)?.onObservedPress != nil
  }

  /// Whether a left press on it goes to it.
  var handlesPress: Bool {
    self.onPress != nil || self.onDrag != nil || self.pointer?.handlesPress == true
  }
}

/// Pointer and keyboard input for a canvas under the regular clipped hit grid.
package protocol CanvasInputTarget: Hittable {
  func handleScroll(_ input: Input) -> Bool
  /// A double tap with two fingers over it.
  func handleSmartMagnify(_ input: Input) -> Bool
  /// The fingers of a swipe or a pinch it took have lifted. Momentum may still scroll after it.
  func endGesture(_ input: Input)
  /// Whether a trackpad's gestures over it give it the keyboard, as a click on it does.
  var takesKeyboardFromGestures: Bool { get }
  func beginMiddleDrag(at point: float2)
  func moveMiddleDrag(to point: float2)
  func beginSecondaryDrag(at point: float2) -> Bool
  func moveSecondaryDrag(to point: float2)
  func endSecondaryDrag()
  func handleCanvasKey(_ press: KeyPress, captured: Bool) -> Bool
  /// The same with the frame's input, for a key that acts where the pointer is.
  func handleCanvasKey(_ press: KeyPress, captured: Bool, input: Input) -> Bool
  /// Returns true while there is continuous motion requiring another update.
  func updateSecondaryDrag(_ input: Input, time: Double, allowsKeys: Bool) -> Bool
}

extension CanvasInputTarget {
  package func handleSmartMagnify(_ input: Input) -> Bool { false }
  package func endGesture(_ input: Input) {}
  package var takesKeyboardFromGestures: Bool { false }
  package func handleCanvasKey(_ press: KeyPress, captured: Bool, input: Input) -> Bool {
    self.handleCanvasKey(press, captured: captured)
  }
  package func beginSecondaryDrag(at point: float2) -> Bool { false }
  package func moveSecondaryDrag(to point: float2) {}
  package func endSecondaryDrag() {}
  package func handleCanvasKey(_ press: KeyPress, captured: Bool) -> Bool { false }
  package func updateSecondaryDrag(_ input: Input, time: Double, allowsKeys: Bool) -> Bool { false }
}
