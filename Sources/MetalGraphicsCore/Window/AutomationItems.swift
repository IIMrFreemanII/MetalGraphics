import simd

/// Window content that automation reads as a flat list of labelled items: an immediate-mode
/// window, which keeps no element tree. (The retained UI is read through its elements.) MCP's
/// `inspect`, `act` by label, `assert`, `capture` crops and an action's `changes` work on these.
public protocol AutomationItemSource: AnyObject {
  /// The items the last frame drew, in paint order. Called between frames, on the window's thread.
  func automationItems() -> [AutomationItem]
}

/// One control, text or labelled group of an `AutomationItemSource`, as automation reports it.
public struct AutomationItem: Sendable, Equatable {
  /// Stable for as long as the widget is drawn: its widget id, or its position for a plain text.
  public var key: String
  /// What kind of thing it is: "Button", "Text", "Toggle", "Slider", "TextField", "Group"…
  public var type: String
  /// What it is found by.
  public var label: String?
  public var value: Value?
  /// x, y, width, height, window points, y down: the visible part.
  public var bounds: float4
  public var visible: Bool
  public var enabled: Bool
  public var selected: Bool?
  public var focused: Bool
  /// Depth in the window's layout.
  public var depth: Int
  /// The key of the labelled item it is inside, if any.
  public var parent: String?
  /// What `act` can do to it: "click", "drag", "type", "scroll".
  public var actions: [String]

  public enum Value: Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
  }

  public init(
    key: String, type: String, label: String?, value: Value?, bounds: float4, visible: Bool, enabled: Bool,
    selected: Bool?, focused: Bool, depth: Int, parent: String?, actions: [String]
  ) {
    self.key = key
    self.type = type
    self.label = label
    self.value = value
    self.bounds = bounds
    self.visible = visible
    self.enabled = enabled
    self.selected = selected
    self.focused = focused
    self.depth = depth
    self.parent = parent
    self.actions = actions
  }

  /// Where a tap lands: the middle of its visible part.
  public var center: float2 { float2(self.bounds.x + self.bounds.z * 0.5, self.bounds.y + self.bounds.w * 0.5) }
}
