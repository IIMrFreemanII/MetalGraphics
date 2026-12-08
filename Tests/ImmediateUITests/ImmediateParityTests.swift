import Foundation
import XCTest

/// Every design-system component (`DesignSystemWeb/meta.mjs`) has an immediate counterpart, or is
/// named here as one that has none on purpose. A component added to the design system fails this
/// until it gets an immediate widget (or a reason).
final class ImmediateParityTests: XCTestCase {
  /// Web component → the immediate API that draws it.
  static let counterparts: [String: String] = [
    "MGRoot": "ImmediateContent / AppScene(_:id:mode:frame:)",
    "Glass": "Style.glass(_:)",
    "Icon": "text glyphs (no icon node yet)",
    "Divider": "divider()",
    "ScrollIndicator": "scroll(_:)",
    "Button": "button(_:)",
    "Toggle": "toggle(_:isOn:style:)",
    "TextField": "textField(_:text:prompt:)",
    "Picker": "segmented(_:selection:count:title:)",
    "Slider": "slider(_:value:in:step:)",
    "ProgressView": "progress(_:)",
    "Stepper": "stepper(_:value:in:step:)",
    "DisclosureGroup": "disclosure(_:content:)",
    "LabeledContent": "labeled(_:content:)",
    "ListRow": "list(_:count:rowHeight:row:) / sidebarLink(_:selected:)",
    "KindBadge": "box(.capsule().background(_:)) with text",
    "Table": "table(_:rows:columns:selection:sort:header:width:cell:)",
    "Form": "form(_:content:)",
    "Section": "section(_:footer:content:)",
    "FormRow": "formRow(_:content:)",
    "DockTabBar": "dockArea(_:layout:host:panel:)",
    "DockTab": "dockArea(_:layout:host:panel:)",
    "DockGap": "dockArea(_:layout:host:panel:)",
    "Popover": "popover(_:isPresented:placement:onDismiss:content:)",
    "Menu": "menu(_:content:)",
    "MenuItem": "menuItem(_:checked:shortcut:)",
    "MenuSeparator": "menuDivider()",
    "Tooltip": "Style.help(_:)",
    "Scrim": "sheet(_:isPresented:onDismiss:content:)",
    "Sheet": "sheet(_:isPresented:onDismiss:content:)",
    "Alert": "alert(_:message:isPresented:onDismiss:actions:)",
    "Sidebar": "sidebar(_:content:)",
    "SidebarLink": "sidebarLink(_:selected:)",
    "NavigationBar": "navigationBar(_:leading:trailing:)",
    "ConfirmationDialog": "alert(_:message:isPresented:onDismiss:actions:)",
    "InsertionLine": "dropTarget(_:content:) (its isTargeted state)",
    "CodeEditor": "textEditor(_:editor:)",
    "FindBar": "findBar(query:matches:current:)",
    "ToggleChip": "toggleChip(_:isOn:)",
    "Window": "the core's window host (AppScene, MetalWindowView), shared with the retained UI",
    "TitleBar": "the core's window host (TitleBarInsets), shared with the retained UI",
    "TrafficLights": "the core's window host, shared with the retained UI",
    "DropPreview": "dockArea(_:layout:host:panel:) (the drop zone tint)",
  ]

  /// Components with no immediate counterpart, and why.
  static let exempt: [String: String] = [
    "AnimatedIcon": "needs an icon node; the retained AnimatedIcon draws vector glyphs",
    "ChatMessage": "the Renderer's chat; gains nothing from immediate mode",
    "MarkdownText": "the Renderer's chat",
    "ThinkingBlock": "the Renderer's chat",
    "ToolCallCard": "the Renderer's chat",
    "PlanChecklist": "the Renderer's chat",
    "DiffView": "the Renderer's chat",
    "ApprovalCard": "the Renderer's chat",
    "ChatComposer": "the Renderer's chat",
    "ReferenceChip": "the Renderer's chat",
    "MentionPopup": "the Renderer's chat",
    "CompletionList": "the Editor's LSP completion; the immediate editor has no LSP",
    "StatusBar": "the Editor app's chrome",
    "FloatingPanel": "floating dock hosts are out of scope for dockArea (docs/ImmediateModePlan.md, P6)",
    "DropMarkers": "dockArea shows a tint over the target, not zone markers",
    // Not built yet: planned with the controls (W3), a follow-up.
    "ColorPicker": "not built yet (follow-up)",
    "ColorWell": "not built yet (follow-up)",
    "ColorPickerPanel": "not built yet (follow-up)",
    "DatePicker": "not built yet (follow-up)",
    "CalendarView": "not built yet (follow-up)",
    "TimePanel": "not built yet (follow-up)",
  ]

  func testEveryDesignSystemComponentHasAnImmediateCounterpart() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let meta = try String(contentsOf: root.appendingPathComponent("DesignSystemWeb/meta.mjs"), encoding: .utf8)
    let pattern = try NSRegularExpression(pattern: #"^ *"?name"?: "([^"]+)""#, options: .anchorsMatchLines)
    let names = pattern.matches(in: meta, range: NSRange(meta.startIndex..., in: meta)).compactMap {
      Range($0.range(at: 1), in: meta).map { String(meta[$0]) }
    }
    XCTAssertGreaterThan(names.count, 20, "read the components from meta.mjs")
    let missing = names.filter { Self.counterparts[$0] == nil && Self.exempt[$0] == nil }
    XCTAssertEqual(missing, [], "design-system components with no immediate counterpart: add one, or a reason in `exempt`")
  }
}
