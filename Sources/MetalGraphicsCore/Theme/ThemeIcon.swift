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
  /// 12 × 12, filled: a triangle pointing right.
  case play
  /// 12 × 12, filled: two bars.
  case pause
  /// 12 × 12, filled: a triangle pointing right with a bar at its right.
  case stepForward
  /// 12 × 12, filled: a triangle pointing left with a bar at its left.
  case stepBack
  /// 12 × 12, filled: two triangles pointing left.
  case rewind
  /// 12 × 12, filled: a circle, a recording's.
  case record
  /// 16 × 16, stroked: two small rounded rects joined by a curve, a node graph's.
  case nodes
  /// 16 × 16, stroked: a track with a playhead (a line under a small triangle) and two keyframe
  /// diamonds.
  case timeline
  /// 16 × 16, stroked: a set square, a right triangle with a smaller one cut out, and two ticks
  /// on its vertical edge.
  case study
  /// 16 × 16, stroked: a ball with an arrow going round it, a view's navigation.
  case orbit
  /// 16 × 16, stroked: a pair of curly braces, a code or script panel's.
  case braces
  /// 12 × 12, stroked: a magnifier with a plus in its lens.
  case zoomIn
  /// 12 × 12, stroked: a magnifier with a minus in its lens.
  case zoomOut
  /// 12 × 12, stroked: the horizontal stroke of `plus`.
  case minus
  /// 16 × 14, stroked: two triangles facing each other across a line: copy to the other side.
  case mirror
  /// 14 × 14, stroked: an arrow turning back: undo what was set.
  case reset
  /// 12 × 12: a keyframe's diamond, outlined and filled.
  case key, keyFilled
  /// 14 × 14, stroked: four corners: fill the space.
  case expand
  /// 16 × 14, stroked: two arrows running round: play again from the start.
  case loop
  /// 12 × 12, filled: a triangle pointing left, `play` turned round.
  case playBack
  /// 16 × 16, stroked: a person with arms spread, a figure's rig.
  case figure
  /// 16 × 14, stroked: a window in three columns: show or hide the column at the side.
  case columns
  /// 16 × 14, stroked: a loudspeaker with two arcs, and with a cross in their place: sound on and off.
  case speaker, speakerOff
  /// 8 × 12, filled: two columns of three dots, a row's drag handle.
  case grip
  /// 16 × 12, stroked: an eye, what is shown.
  case eye
  /// 12 × 12, stroked: a clock's face, what waits.
  case clock
  /// 14 × 13, stroked: a triangle with an exclamation mark.
  case warning
  /// 12 × 12: a square filled, with one thick side, and with dots at its corners: picked faces, edges and points of a mesh.
  case pickFaces, pickEdges, pickPoints
  /// 14 × 14, stroked: an arrow up out of a slab, a square in a square, a square cut in two, two bars joined, and a pentagon: what is
  /// done to the faces of a mesh.
  case extrude, inset, loopCut, bridge, fill
  /// 14 × 14, stroked: a square with one corner cut off.
  case bevel
  /// 14 × 12, stroked: an arrow to a wall, a setting that goes to the outside of what it belongs to.
  case outside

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
    case .play:
      Self.filled("M3 1.5 L10.5 6 L3 10.5 Z")
    case .pause:
      Self.filled("M2.5 1.5 H5 V10.5 H2.5 Z M7 1.5 H9.5 V10.5 H7 Z")
    case .stepForward:
      Self.filled("M1.5 1.5 L8 6 L1.5 10.5 Z M9.5 1.5 H11 V10.5 H9.5 Z")
    case .stepBack:
      Self.filled("M10.5 1.5 L4 6 L10.5 10.5 Z M1 1.5 H2.5 V10.5 H1 Z")
    case .rewind:
      Self.filled("M5.5 2 L0.8 6 L5.5 10 Z M11.2 2 L6.5 6 L11.2 10 Z")
    case .record:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 12 12">\
      <circle cx="6" cy="6" r="4.5" fill="currentColor"/></svg>
      """
    case .nodes:
      Self.stroked(
        16, 16,
        "M2.5 2.5 H5.5 A1 1 0 0 1 6.5 3.5 V5.5 A1 1 0 0 1 5.5 6.5 H2.5 A1 1 0 0 1 1.5 5.5 V3.5 A1 1 0 0 1 2.5 2.5 Z "
          + "M10.5 9.5 H13.5 A1 1 0 0 1 14.5 10.5 V12.5 A1 1 0 0 1 13.5 13.5 H10.5 A1 1 0 0 1 9.5 12.5 V10.5 "
          + "A1 1 0 0 1 10.5 9.5 Z M6.5 4.5 C10 4.5 6 11.5 9.5 11.5",
        width: 1.3, rounded: true
      )
    case .timeline:
      Self.stroked(
        16, 16,
        "M1.5 13.5 H14.5 M8 4 V13.5 M6.2 1.8 H9.8 L8 4 Z M4 8 L6 10 L4 12 L2 10 Z M12 8 L14 10 L12 12 L10 10 Z",
        width: 1.2, rounded: true
      )
    case .study:
      Self.stroked(
        16, 16, "M2.5 13.5 V2.5 L13.5 13.5 Z M5.5 10.5 V8 L8 10.5 Z M2.5 5.5 H4 M2.5 8.5 H4", width: 1.3, rounded: true
      )
    case .orbit:
      // The ring passes behind the ball, so it is left open there and ends in the arrow.
      Self.stroked(
        16, 16,
        "M8 4.6 A3.4 3.4 0 1 1 7.99 4.6 Z M4.2 5.7 C2.6 6.4 1.5 7.3 1.5 8.3 C1.5 10.3 4.4 11.9 8 11.9 C9.2 11.9 10.3 11.7 11.3 11.4 "
          + "M11.8 5.7 C13.4 6.4 14.5 7.3 14.5 8.3 C14.5 9 14.1 9.7 13.4 10.2 M9.6 9.9 L11.6 11.3 L10.2 13.3",
        width: 1.3, rounded: true
      )
    case .braces:
      Self.stroked(
        16, 16,
        "M6 2.5 C4.5 2.5 4.5 3.5 4.5 5 V6.5 C4.5 7.5 3.5 8 2.5 8 C3.5 8 4.5 8.5 4.5 9.5 V11 C4.5 12.5 4.5 13.5 6 13.5 "
          + "M10 2.5 C11.5 2.5 11.5 3.5 11.5 5 V6.5 C11.5 7.5 12.5 8 13.5 8 C12.5 8 11.5 8.5 11.5 9.5 V11 "
          + "C11.5 12.5 11.5 13.5 10 13.5",
        width: 1.3, rounded: true
      )
    case .zoomIn:
      Self.lens("M3.2 5 H6.8 M5 3.2 V6.8")
    case .zoomOut:
      Self.lens("M3.2 5 H6.8")
    case .minus:
      Self.stroked(12, 12, "M1.5 6 H10.5", width: 1.4, rounded: true)
    case .mirror:
      Self.stroked(16, 14, "M8 1 V13 M5.5 3 V11 H1 Z M10.5 3 V11 H15 Z", width: 1.2, rounded: true)
    case .reset:
      Self.stroked(14, 14, "M2 2.2 V5.4 H5.2 M2.4 5.2 A5 5 0 1 1 2.1 8.4", width: 1.3, rounded: true)
    case .key:
      Self.stroked(12, 12, "M6 1.6 L10.4 6 L6 10.4 L1.6 6 Z", width: 1.3, rounded: true)
    case .keyFilled:
      Self.filled("M6 0.8 L11.2 6 L6 11.2 L0.8 6 Z")
    case .expand:
      Self.stroked(14, 14, "M1.5 4.8 V1.5 H4.8 M9.2 1.5 H12.5 V4.8 M12.5 9.2 V12.5 H9.2 M4.8 12.5 H1.5 V9.2", width: 1.3, rounded: true)
    case .loop:
      Self.stroked(
        16, 14, "M1.8 6.6 V5.6 A2 2 0 0 1 3.8 3.6 H13.6 M11.6 1.6 L13.8 3.6 L11.6 5.6 M14.2 7.4 V8.4 A2 2 0 0 1 12.2 10.4 H2.4 "
          + "M4.4 8.4 L2.2 10.4 L4.4 12.4",
        width: 1.3, rounded: true
      )
    case .playBack:
      Self.filled("M9 1.5 L1.5 6 L9 10.5 Z")
    case .columns:
      Self.stroked(16, 14, "M1.5 1.5 H14.5 V12.5 H1.5 Z M6 1.5 V12.5 M10.5 1.5 V12.5", width: 1.3, rounded: true)
    case .speaker:
      Self.speaker("M10.3 4.9 C11.5 6.1 11.5 7.9 10.3 9.1 M12.4 2.9 C14.7 5.2 14.7 8.8 12.4 11.1")
    case .speakerOff:
      Self.speaker("M10.3 5.2 L13.9 8.8 M13.9 5.2 L10.3 8.8")
    case .grip:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="8" height="12" viewBox="0 0 8 12">\
      <circle cx="2" cy="2" r="0.9" fill="currentColor"/><circle cx="6" cy="2" r="0.9" fill="currentColor"/>\
      <circle cx="2" cy="6" r="0.9" fill="currentColor"/><circle cx="6" cy="6" r="0.9" fill="currentColor"/>\
      <circle cx="2" cy="10" r="0.9" fill="currentColor"/><circle cx="6" cy="10" r="0.9" fill="currentColor"/></svg>
      """
    case .eye:
      Self.stroked(
        16, 12, "M1.2 6 C3 3 5.3 1.5 8 1.5 C10.7 1.5 13 3 14.8 6 C13 9 10.7 10.5 8 10.5 C5.3 10.5 3 9 1.2 6 Z M8 4 A2 2 0 1 1 7.99 4 Z",
        width: 1.3, rounded: true
      )
    case .clock:
      Self.stroked(12, 12, "M6 1.2 A4.8 4.8 0 1 1 5.99 1.2 Z M6 3.4 V6 L7.9 7.2", width: 1.2, rounded: true)
    case .warning:
      Self.stroked(14, 13, "M7 1.2 L13 11.8 H1 Z M7 5 V8 M7 9.9 V10", width: 1.3, rounded: true)
    case .pickFaces:
      Self.filled("M1.5 1.5 H10.5 V10.5 H1.5 Z")
    case .pickEdges:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 12 12">\
      <path d="M1.5 1.5 H10.5 V10.5 H1.5 Z" fill="none" stroke="currentColor" stroke-width="0.8"/>\
      <path d="M0.8 1.1 H3.2 V10.9 H0.8 Z" fill="currentColor"/></svg>
      """
    case .extrude:
      Self.stroked(14, 14, "M7 7.5 V1.8 M4.6 4.2 L7 1.8 L9.4 4.2 M2 9.5 H12 V12.3 H2 Z", width: 1.2, rounded: true)
    case .inset:
      Self.stroked(14, 14, "M1.7 1.7 H12.3 V12.3 H1.7 Z M4.8 4.8 H9.2 V9.2 H4.8 Z", width: 1.2, rounded: true)
    case .loopCut:
      Self.stroked(14, 14, "M1.7 1.7 H12.3 V12.3 H1.7 Z M7 1.7 V12.3", width: 1.2, rounded: true)
    case .bridge:
      Self.stroked(14, 14, "M2.2 1.7 V12.3 M11.8 1.7 V12.3 M2.2 5 H11.8 M2.2 9 H11.8", width: 1.2, rounded: true)
    case .fill:
      Self.stroked(14, 14, "M7 1.6 L12.4 5.5 L10.3 11.9 H3.7 L1.6 5.5 Z", width: 1.2, rounded: true)
    case .bevel:
      Self.stroked(14, 14, "M1.7 12.3 V7 L7 1.7 H12.3 V12.3 Z", width: 1.2, rounded: true)
    case .outside:
      Self.stroked(14, 12, "M1.5 6 H9 M6 3 L9 6 L6 9 M12.3 1.8 V10.2", width: 1.3, rounded: true)
    case .pickPoints:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 12 12">\
      <path d="M2 2 H10 V10 H2 Z" fill="none" stroke="currentColor" stroke-width="0.8"/>\
      <circle cx="2" cy="2" r="1.6" fill="currentColor"/><circle cx="10" cy="2" r="1.6" fill="currentColor"/>\
      <circle cx="2" cy="10" r="1.6" fill="currentColor"/><circle cx="10" cy="10" r="1.6" fill="currentColor"/></svg>
      """
    case .figure:
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">\
      <circle cx="8" cy="2.9" r="1.6" fill="none" stroke="currentColor" stroke-width="1.2"/>\
      <path d="M2.2 5.6 L6.4 7 V9.8 L4.4 14.2 M13.8 5.6 L9.6 7 V9.8 L11.6 14.2 M6.4 7 H9.6 M6.4 9.8 H9.6" fill="none" \
      stroke="currentColor" stroke-width="1.2" stroke-linecap="round" stroke-linejoin="round"/></svg>
      """
    }
  }

  /// The loudspeaker, with what stands to its right.
  private static func speaker(_ right: String) -> String {
    stroked(16, 14, "M1.6 4.8 H4.4 L7.8 2 V12 L4.4 9.2 H1.6 Z " + right, width: 1.3, rounded: true)
  }

  /// A 12 × 12 filled shape.
  private static func filled(_ path: String) -> String {
    """
    <svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 12 12">\
    <path d="\(path)" fill="currentColor"/></svg>
    """
  }

  /// The magnifier's lens and handle, with `inner` strokes in the lens.
  private static func lens(_ inner: String) -> String {
    """
    <svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 12 12">\
    <circle cx="5" cy="5" r="3.8" fill="none" stroke="currentColor" stroke-width="1.3"/>\
    <path d="M8 8 L11 11" fill="none" stroke="currentColor" stroke-width="1.3"/>\
    <path d="\(inner)" fill="none" stroke="currentColor" stroke-width="1.1" stroke-linecap="round"/></svg>
    """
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
  /// `refresh` do; `layers`, `inspector`, `sun`, `photo`, `ellipsis`, `sparkle`, `shading`, `compare`, `save`,
  /// `play`, `pause`, `stepForward`, `stepBack`, `rewind`, `record`, `nodes`, `timeline`, `study`, `orbit`, `zoomIn`,
  /// `zoomOut`, `minus`, `braces`, `mirror`, `reset`, `key`, `keyFilled`, `expand`, `loop`, `playBack`,
  /// `figure`, `columns`, `speaker`, `speakerOff`, `grip`, `eye`, `clock`, `warning`, `pickFaces`, `pickEdges`, `pickPoints`, `extrude`, `inset`,
  /// `loopCut`, `bridge`, `fill` and `bevel` do not yet.
  public init?(matching icon: ThemeIcon) {
    self.init(rawValue: "\(icon)")
  }
}
