import simd

/// Where a translucent window's title bar is, over the tree: the content runs under it, so the
/// views along the window's top edge make room for it. A sidebar starts its content below it
/// with the traffic lights on its top; a navigation bar or a dock tab bar takes its row,
/// clear of the traffic lights. Zero in a window with a title bar of its own, and in full screen.
///
/// Measured on the main thread (`MetalWindowView`), posted to the window's thread like its
/// size, and read during layout through `TitleBarInsets.current`.
public struct TitleBarInsets: Hashable, Sendable {
  /// The title bar's height, from the window's top.
  public var top: Float
  /// Past the traffic lights, from the window's left edge.
  public var leading: Float

  public init(top: Float, leading: Float) {
    self.top = top
    self.leading = leading
  }

  public static let zero = TitleBarInsets(top: 0, leading: 0)

  /// What a headless translucent window has: a standard macOS title bar.
  public static let standard = TitleBarInsets(top: 32, leading: 78)

  /// The height of a bar that shares the title bar's row: a navigation bar in a split view.
  public static let unifiedBarHeight: Float = 52
  /// The height of the row a dock area gives the title bar: tab bars sit in it or below it.
  public static let dockRowHeight: Float = 40
}
