import Foundation

// The data and results of the profiler's three widgets: a strip of frames stacked by phase, one
// thread's zones on a time axis, and a flame graph of aggregated zones. Both UIs (the retained
// `FrameStrip`, `TimelineTrack` and `FlameGraph`, the immediate `ui.frameStrip`, `ui.timelineTrack`
// and `ui.flameGraph`) hand them to one engine each (`ProfilingEngine`) and report these results.

/// What `ui.frameStrip` reports this frame. Indices are frames of the arrays passed in (not
/// columns); -1 is none.
public struct FrameStripResult: Equatable, Sendable {
  /// The frame under the pointer.
  public var hovered: Int
  /// The frame clicked this frame.
  public var clicked: Int
  /// A drag-selection that ended this frame: the frames from where the button went down to where
  /// it came up. Nil on every other frame.
  public var range: Range<Int>?
  /// Whole frames the wheel or trackpad asks to move the strip by this frame; positive is later.
  public var scroll: Int

  public init(hovered: Int = -1, clicked: Int = -1, range: Range<Int>? = nil, scroll: Int = 0) {
    self.hovered = hovered
    self.clicked = clicked
    self.range = range
    self.scroll = scroll
  }
}

/// How a frame of a frame strip ended up.
public enum FrameKind: UInt8, Sendable {
  /// Rendered normally.
  case drawn = 0
  /// Nothing changed, so nothing was drawn: shown faint.
  case idle = 1
  /// Woken from idle: shown as a dashed outline.
  case wake = 2
}

/// What `ui.timelineTrack` reports this frame. Zone indices are into the `TimelineZones` passed
/// in; -1 is none.
public struct TimelineResult: Equatable, Sendable {
  public var hovered: Int
  public var clicked: Int
  public var doubleClicked: Int
  /// Milliseconds to move the visible range by (a drag or horizontal scroll): positive is later.
  public var pan: Double
  /// A factor to zoom the visible range by about `zoomAnchor` (1 is none; above 1 zooms in).
  /// Option and the wheel, or a pinch.
  public var zoom: Double
  /// The time under the pointer, in milliseconds, which a zoom keeps where it is.
  public var zoomAnchor: Double

  public init(hovered: Int = -1, clicked: Int = -1, doubleClicked: Int = -1, pan: Double = 0, zoom: Double = 1, zoomAnchor: Double = 0) {
    self.hovered = hovered
    self.clicked = clicked
    self.doubleClicked = doubleClicked
    self.pan = pan
    self.zoom = zoom
    self.zoomAnchor = zoomAnchor
  }
}

/// The zones of one thread, as columns sorted by start: what a timeline track draws. A zone's
/// `depth` is its row, 0 for a root; a zone lies inside the zone before it of the depth above, so
/// the zones overlapping a moment are one per depth.
public struct TimelineZones: Sendable, Equatable {
  /// Milliseconds on the track's time axis.
  public var start: [Double]
  public var end: [Double]
  public var depth: [UInt8]
  public var hue: [ThemeHue]
  /// Indices into `names`.
  public var name: [Int32]
  public var names: [String]

  public init(
    start: [Double] = [], end: [Double] = [], depth: [UInt8] = [], hue: [ThemeHue] = [], name: [Int32] = [], names: [String] = []
  ) {
    self.start = start
    self.end = end
    self.depth = depth
    self.hue = hue
    self.name = name
    self.names = names
  }

  public var count: Int { self.start.count }
}

/// What `ui.flameGraph` reports this frame; -1 is none.
public struct FlameResult: Equatable, Sendable {
  public var hovered: Int
  public var clicked: Int
  public var doubleClicked: Int

  public init(hovered: Int = -1, clicked: Int = -1, doubleClicked: Int = -1) {
    self.hovered = hovered
    self.clicked = clicked
    self.doubleClicked = doubleClicked
  }
}

/// The aggregated zones of a flame graph, as columns: a box per node, at `depth` rows down, from
/// `x0` to `x1` as fractions of the width.
public struct FlameNodes: Sendable, Equatable {
  public var depth: [UInt8]
  public var x0: [Float]
  public var x1: [Float]
  public var hue: [ThemeHue]
  /// Indices into `names`.
  public var name: [Int32]
  /// An index into `names` for the text after the name in a wide box (a duration), or -1.
  public var detail: [Int32]
  public var names: [String]

  public init(
    depth: [UInt8] = [], x0: [Float] = [], x1: [Float] = [], hue: [ThemeHue] = [], name: [Int32] = [], detail: [Int32] = [],
    names: [String] = []
  ) {
    self.depth = depth
    self.x0 = x0
    self.x1 = x1
    self.hue = hue
    self.name = name
    self.detail = detail
    self.names = names
  }

  public var count: Int { self.depth.count }
}

/// Metrics shared by the three widgets, in points.
public enum ProfilingMetrics {
  public static let rowHeight: Float = 18
  public static let rowPitch: Float = 20
  /// A name is drawn in a box wider than this, and the duration after it in one wider than `detailWidth`.
  public static let nameWidth: Float = 34
  public static let detailWidth: Float = 110
  public static let boxPadding: Float = 4
  public static let fillOpacity: Float = 0.30
  public static let hoverOpacity: Float = 0.46
  public static let outline: Float = 1.5

  public static let gutter: Float = 40
  public static let barWidth: Float = 5
  public static let barPitch: Float = 7
  /// Room above the tallest bar for the over-budget dot.
  public static let dotRoom: Float = 6
  public static let budget120: Float = 8.33
  public static let budget60: Float = 16.67
  public static let dash: Float = 3
  /// Between a box's name and its duration.
  public static let labelGap: Float = 6
  /// A frame strip's height unless told another.
  public static let stripHeight: Float = 64
  /// How far the pointer moves with the button held before a press is a drag, in points.
  public static let dragThreshold: Float = 3
}
