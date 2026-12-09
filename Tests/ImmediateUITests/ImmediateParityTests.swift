import Foundation
import AppKit
import XCTest
import simd
@testable import MetalGraphicsCore
@testable import ImmediateUI

/// Every design-system component (`DesignSystemWeb/meta.mjs`) has an immediate counterpart, or is
/// named here as one that has none on purpose. A component added to the design system fails this
/// until it gets an immediate widget (or a reason).
final class ImmediateParityTests: XCTestCase {
  /// Web component → the immediate API that draws it.
  static let counterparts: [String: String] = [
    "MGRoot": "ImmediateContent / AppScene(_:id:mode:frame:)",
    "Glass": "Style.glass(_:)",
    "Icon": "icon(_:size:color:) / image(_:mode:tint:)",
    "AnimatedIcon": "animatedIcon(_:active:loop:mount:size:color:)",
    "Divider": "divider()",
    "ScrollIndicator": "scroll(_:)",
    "Button": "button(_:)",
    "Toggle": "toggle(_:isOn:style:)",
    "TextField": "textField(_:text:prompt:)",
    "Picker": "picker(_:selection:count:style:title:)",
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
    "Chart": "chart(_:_:config:locale:timeZone:content:)",
    "Sparkline": "sparkline(_:_:color:area:_:)",
    "StatTile": "statTile(_:value:delta:spark:color:)",
    "Gauge": "gauge(_:value:in:style:thresholds:suffix:_:)",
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
    "ChoiceCard": "choiceCard(_:count:picked:other:allowOther:multiSelect:resolution:_:option:)",
    "InlinePrompt": "inlinePrompt(_:text:placeholder:phase:status:diffTitle:diff:valuesTitle:valueCount:_:value:)",
    "Window": "the core's window host (AppScene, MetalWindowView), shared with the retained UI",
    "TitleBar": "the core's window host (TitleBarInsets), shared with the retained UI",
    "TrafficLights": "the core's window host, shared with the retained UI",
    "ColorPicker": "colorPicker(_:color:supportsOpacity:)",
    "ColorWell": "colorWell(_:color:supportsOpacity:)",
    "ColorPickerPanel": "colorPickerPanel(_:color:supportsOpacity:)",
    "DatePicker": "datePicker(_:date:in:components:style:)",
    "CalendarView": "calendar(_:date:in:today:)",
    "TimePanel": "timePanel(_:date:)",
    "DropPreview": "dockArea(_:layout:host:panel:) (the drop zone tint)",
    "FloatingPanel": "dockArea(_:layout:host:panel:) (a host's floating trees)",
    "DropMarkers": "dockArea(_:layout:host:panel:) (the five zone markers over the group a tab is dragged over)",
  ]

  /// Components with no immediate counterpart, and why.
  static let exempt: [String: String] = [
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

  /// The exemptions are only what gains nothing from immediate mode: the Renderer's chat and the
  /// Editor's chrome. Anything else needs a counterpart.
  func testOnlyTheChatAndEditorChromeAreExempt() {
    let allowed: Set<String> = [
      "ChatMessage", "MarkdownText", "ThinkingBlock", "ToolCallCard", "PlanChecklist", "DiffView", "ApprovalCard",
      "ChatComposer", "ReferenceChip", "MentionPopup", "CompletionList", "StatusBar",
    ]
    XCTAssertEqual(Set(Self.exempt.keys).subtracting(allowed), [])
  }

  /// One screen using the counterparts the parity plan added, so a renamed or removed function
  /// breaks this build rather than leaving a stale name in `counterparts`.
  @MainActor
  func testTheCounterpartsCompileAndRecord() {
    final class Model: @unchecked Sendable {
      var level = 0
      var tint = float4(0.2, 0.4, 0.9, 1)  // design: test data
      var due = Date(timeIntervalSinceReferenceDate: 800_000_000)
      var shown = false
      let series = ChartSeriesStore(name: "s", values: [1, 3, 2])
      var path: [Int] = []
      var layout = DockLayout(hosts: [DockHost(id: "main", root: .tabs(DockTabs(id: "t", panels: ["a"], selected: "a")))])
    }
    let m = Model()
    let h = ImmediateHarness(size: float2(900, 700)) { ui in
      ui.splitView("split", .fill(), sidebar: { _ = ui.sidebarLink("Page", selected: true) }, detail: {
        ui.navigationStack("stack", depth: m.path.count, .fill(), title: { _ in "Root" }, onBack: { m.path.removeLast() }) { _ in
          ui.vstack(.spacing(4).alignment(.leading)) {
            ui.icon(.folder)
            ui.animatedIcon(.chevronRight, active: true)
            ui.image(ui.loadImage(svg: "<svg xmlns='http://www.w3.org/2000/svg' width='4' height='4' viewBox='0 0 4 4'><rect width='4' height='4'/></svg>"))
            ui.canvas("c", width: 10, height: 10) { c in c.circle(center: float2(5, 5), radius: 4).fill(.accent) }
            ui.chart("Chart", .frame(width: 120, height: 60)) { c in c.line(m.series) }
            ui.sparkline("Spark", m.series)
            ui.statTile("Tile", value: "1", delta: 1, spark: m.series)
            ui.gauge("Gauge", value: 0.5)
            ui.picker("Level", selection: &m.level, count: 2, title: { _ in "Option" })
            ui.colorPicker("Tint", color: &m.tint)
            ui.datePicker("Due", date: &m.due)
            _ = ui.pressable("Press") { ui.text("Press") }
            ui.keyScope("scope") { _ = ui.shortcut(Shortcut(KeyEquivalent("k"), .command)) }
            ui.geometry("geo", .frame(height: 20)) { size in ui.text("\(Int(size.x))") }
            ui.firstThatFits(.horizontal, count: 2) { i in ui.text(i == 0 ? "Wide option" : "Narrow") }
            ui.transition("t", .opacity) { ui.text("Shown", .shadow(radius: 2).scale(0.9)) }
            ui.presentInWindow("w", kind: .sheet, isPresented: m.shown, onDismiss: { m.shown = false }, content: { ui in ui.text("In a window") })
            _ = ui.dockArea("dock", layout: &m.layout, host: "main", .frame(height: 80)) { _ in ui.text("Panel") }
          }
        }
      })
    }
    h.step(frames: 2)
    XCTAssertTrue(h.context.automationNodes().contains { $0.label == "Level" })
    XCTAssertTrue(h.context.automationNodes().contains { $0.label == "Panel" })
  }
}
