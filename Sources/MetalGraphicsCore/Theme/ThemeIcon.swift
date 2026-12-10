/// The small glyphs the design system draws with: disclosure chevrons, a folder, a document, a
/// magnifier, a cross. Each is an SVG in `currentColor`, baked once into the distance-field atlas
/// the first time any window shows it, so it is sharp at any size and tinted like text:
/// `Image(icon: .folder).foregroundColor(.secondaryLabel)`.
public enum ThemeIcon: String, CaseIterable, Sendable {
  /// 10 × 10, stroked.
  case chevronRight, chevronDown, chevronLeft
  /// 10 × 10: a pop-up button's up and down arrows.
  case upDown
  /// 12 × 12: a menu item's check.
  case checkmark
  /// 16 × 13, filled.
  case folder
  /// 13 × 15, outlined.
  case document
  /// 12 × 12.
  case magnifier
  /// 8 × 8.
  case xmark
  /// 16 × 16, stroked: three stacked rhombi, an outliner's.
  case layers
  /// 16 × 16, stroked: a rounded rect with a vertical divider and two short lines on its right,
  /// a properties panel's.
  case inspector
  /// 16 × 16, stroked: a circle with eight short rays.
  case sun
  /// 16 × 14, stroked: a rounded rect with a mountain and a small circle.
  case photo
  /// 12 × 12, stroked.
  case plus
  /// 14 × 4, filled: three dots.
  case ellipsis
  /// 16 × 16, filled: a four-pointed star.
  case sparkle
  /// 12 × 12: a circle outline with its right half filled.
  case shading
  /// 12 × 12, stroked: a circular arrow.
  case refresh
  /// 16 × 16, stroked: two columns side by side, one higher: a comparison of two captures.
  case compare
  /// 16 × 16, stroked: an arrow down into a tray: saving to a file.
  case save

  /// The icon's markup.
  public var svg: String {
    switch self {
    case .chevronRight:
      Self.stroked(10, 10, "M3.5 2 L6.5 5 L3.5 8", width: 1.4)
    case .chevronDown:
      Self.stroked(10, 10, "M2 3.5 L5 6.5 L8 3.5", width: 1.4)
    case .chevronLeft:
      Self.stroked(10, 10, "M6.5 2 L3.5 5 L6.5 8", width: 1.4)
    case .upDown:
      Self.stroked(10, 10, "M3 4 L5 2 L7 4 M3 6 L5 8 L7 6", width: 1.2)
    case .checkmark:
      Self.stroked(12, 12, "M2.5 6.5 L5 9 L9.5 3", width: 1.5)
    case .folder:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="13" viewBox="0 0 16 13">\
      <path d="M1 2.5 A1.5 1.5 0 0 1 2.5 1 H6 L7.6 2.6 H13.5 A1.5 1.5 0 0 1 15 4.1 V10.5 \
      A1.5 1.5 0 0 1 13.5 12 H2.5 A1.5 1.5 0 0 1 1 10.5 Z" fill="currentColor"/></svg>
      """
    case .document:
      Self.stroked(
        13, 15, "M2 0.75 H8 L11.75 4.5 V13.25 A1 1 0 0 1 10.75 14.25 H2 A1 1 0 0 1 1 13.25 V1.75 A1 1 0 0 1 2 0.75 Z",
        width: 1.1
      )
    case .magnifier:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 12 12">\
      <circle cx="5" cy="5" r="3.8" fill="none" stroke="currentColor" stroke-width="1.3"/>\
      <path d="M8 8 L11 11" fill="none" stroke="currentColor" stroke-width="1.3"/></svg>
      """
    case .xmark:
      Self.stroked(8, 8, "M1 1 L7 7 M7 1 L1 7", width: 1.3)
    case .layers:
      Self.stroked(
        16, 16, "M8 2 L14 5 L8 8 L2 5 Z M2 8 L8 11 L14 8 M2 11 L8 14 L14 11", width: 1.3, rounded: true
      )
    case .inspector:
      Self.stroked(
        16, 16,
        "M4.5 2.5 H11.5 A3 3 0 0 1 14.5 5.5 V10.5 A3 3 0 0 1 11.5 13.5 H4.5 A3 3 0 0 1 1.5 10.5 V5.5 "
          + "A3 3 0 0 1 4.5 2.5 Z M6.5 2.5 V13.5 M9 6 H12 M9 9 H12",
        width: 1.3, rounded: true
      )
    case .sun:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">\
      <circle cx="8" cy="8" r="3" fill="none" stroke="currentColor" stroke-width="1.3"/>\
      <path d="M8 1 V3 M8 13 V15 M1 8 H3 M13 8 H15 M3.05 3.05 L4.46 4.46 M11.54 4.46 L12.95 3.05 \
      M3.05 12.95 L4.46 11.54 M11.54 11.54 L12.95 12.95" fill="none" stroke="currentColor" \
      stroke-width="1.3" stroke-linecap="round"/></svg>
      """
    case .photo:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="14" viewBox="0 0 16 14">\
      <rect x="1" y="1" width="14" height="12" rx="2" fill="none" stroke="currentColor" stroke-width="1.3"/>\
      <path d="M1.5 10.5 L5.5 6.5 L8.5 9.5 L10.5 7.5 L14.5 11.5" fill="none" stroke="currentColor" \
      stroke-width="1.3" stroke-linejoin="round" stroke-linecap="round"/>\
      <circle cx="11.2" cy="4.6" r="1.1" fill="currentColor"/></svg>
      """
    case .plus:
      Self.stroked(12, 12, "M6 1.5 V10.5 M1.5 6 H10.5", width: 1.4, rounded: true)
    case .ellipsis:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="14" height="4" viewBox="0 0 14 4">\
      <circle cx="2" cy="2" r="1.3" fill="currentColor"/><circle cx="7" cy="2" r="1.3" fill="currentColor"/>\
      <circle cx="12" cy="2" r="1.3" fill="currentColor"/></svg>
      """
    case .sparkle:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">\
      <path d="M8 1 C8.6 5.2 10.8 7.4 15 8 C10.8 8.6 8.6 10.8 8 15 C7.4 10.8 5.2 8.6 1 8 \
      C5.2 7.4 7.4 5.2 8 1 Z" fill="currentColor"/></svg>
      """
    case .shading:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 12 12">\
      <circle cx="6" cy="6" r="4.9" fill="none" stroke="currentColor" stroke-width="1.2"/>\
      <path d="M6 1.1 A4.9 4.9 0 0 1 6 10.9 Z" fill="currentColor"/></svg>
      """
    case .refresh:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 12 12">\
      <path d="M11.5 2 V5 H8.5 M10.245 7.5 A4.5 4.5 0 1 1 9.185 2.82 L11.5 5" fill="none" \
      stroke="currentColor" stroke-width="1.2" stroke-linecap="round" stroke-linejoin="round"/></svg>
      """
    case .compare:
      Self.stroked(16, 16, "M2.5 4.5 H7 V13 H2.5 Z M9 3 H13.5 V11.5 H9 Z", width: 1.4, rounded: true)
    case .save:
      Self.stroked(16, 16, "M8 2 V10 M4.5 6.5 L8 10 L11.5 6.5 M2.5 10.5 V13.5 H13.5 V10.5", width: 1.4, rounded: true)
    }
  }

  private static func stroked(
    _ width: Int, _ height: Int, _ path: String, width strokeWidth: Float, rounded: Bool = false
  ) -> String {
    let caps = rounded ? #" stroke-linecap="round" stroke-linejoin="round""# : ""
    return """
    <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(height)" viewBox="0 0 \(width) \(height)">\
    <path d="\(path)" fill="none" stroke="currentColor" stroke-width="\(strokeWidth)"\(caps)/></svg>
    """
  }
}

extension AnimatedGlyph {
  /// The animated glyph of the same name as `icon`, for an icon that has one: `plus` and
  /// `refresh` do; `layers`, `inspector`, `sun`, `photo`, `ellipsis`, `sparkle`, `shading`, `compare` and `save` do not yet.
  public init?(matching icon: ThemeIcon) {
    self.init(rawValue: "\(icon)")
  }
}
