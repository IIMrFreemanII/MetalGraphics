import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// The pickers group's components, with the retained Storybook's component, story and arg
/// names, drawn with ImmediateUI. Dates are the fixed `StoryFixtures`, and the calendar's
/// "today" is fixed too, so goldens never follow the clock.
enum PickerStories {
  static func register(_ builder: inout CatalogBuilder) {
    builder.component(
      .pickers, "ColorWell", summary: "A colour on a rounded well, 44 × 24, over a checkerboard when translucent.",
      source: "Sources/ImmediateUI/Widgets/ColorPicker.swift",
      args: ColorWellStory.args, stories: ColorWellStory.stories, render: ColorWellStory.render, snippet: ColorWellStory.snippet
    )
    builder.component(
      .pickers, "ColorPickerPanel",
      summary: "What a colour well opens: the swatch grid, the selection ringed, and hue, saturation, brightness and opacity sliders.",
      source: "Sources/ImmediateUI/Widgets/ColorPicker.swift",
      args: ColorPanelStory.args, stories: ColorPanelStory.stories, render: ColorPanelStory.render, snippet: ColorPanelStory.snippet
    )
    builder.component(
      .pickers, "CalendarView",
      summary: "A month: title with ‹ ›, weekdays and six weeks. The selection on an accent circle, today in the accent, other months faded.",
      source: "Sources/ImmediateUI/Widgets/DatePicker.swift",
      args: CalendarStory.args, stories: CalendarStory.stories, render: CalendarStory.render, snippet: CalendarStory.snippet
    )
    builder.component(
      .pickers, "TimePanel", summary: "What a compact date picker's time pill opens: hour and minute steppers.",
      source: "Sources/ImmediateUI/Widgets/DatePicker.swift",
      args: TimePanelStory.args, stories: TimePanelStory.stories, render: TimePanelStory.render, snippet: TimePanelStory.snippet
    )
    builder.component(
      .pickers, "ColorPicker",
      summary: "A form row with a colour well; a click opens the swatch grid and hue, saturation, brightness and opacity sliders.",
      source: "Sources/ImmediateUI/Widgets/ColorPicker.swift",
      args: ColorPickerStory.args, stories: ColorPickerStory.stories, render: ColorPickerStory.render, snippet: ColorPickerStory.snippet
    )
    builder.component(
      .pickers, "DatePicker",
      summary: "A date and time: compact pills that open a calendar and time steppers, or the calendar in place.",
      source: "Sources/ImmediateUI/Widgets/DatePicker.swift",
      args: DatePickerStory.args, stories: DatePickerStory.stories, render: DatePickerStory.render, snippet: DatePickerStory.snippet
    )
  }
}

/// A colour as Swift writes it.
private func colorLiteral(_ c: float4) -> String {
  String(format: "float4(%.2f, %.2f, %.2f, %.2f)", c.x, c.y, c.z, c.w)
}

// MARK: - ColorWell

enum ColorWellStory {
  static let color = 0

  static let args: [ArgSpec] = [
    ArgSpec(name: "color", summary: "The colour.", control: .color, initial: .color(float4(0.19, 0.69, 0.78, 1)))  // design: a colour picker edits a plain colour
  ]

  static let stories: [StorySpec] = [
    StorySpec("Opaque"),
    StorySpec("Translucent", [("color", .color(float4(1, 0.23, 0.19, 0.4)))]),  // design: a colour picker edits a plain colour
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var c = args[color: color]
    // The retained story draws the swatch alone; the well is found by its label, "Color".
    if ui.colorWell("Color", color: &c) { args[color: color] = c }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.colorWell(\"Color\", color: &\(colorLiteral(args[color: color])))")
  }
}

// MARK: - ColorPickerPanel

enum ColorPanelStory {
  static let selection = 0, supportsOpacity = 1
  /// The swatch grid's second row, eighth column: what the retained story starts on.
  static let initial: float4 = ColorSwatches.standard[1][7]

  static let args: [ArgSpec] = [
    ArgSpec(name: "selection", summary: "The colour: a binding.", control: .color, initial: .color(initial)),
    .bool("supportsOpacity", true, "The opacity slider."),
  ]

  static let stories: [StorySpec] = [StorySpec("Open")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var c = args[color: selection]
    let opacity = args[bool: supportsOpacity]
    ui.popoverCard {
      if ui.colorPickerPanel("selection", color: &c, supportsOpacity: opacity) { args[color: selection] = c }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.colorPickerPanel(\"tint panel\", color: &tint, supportsOpacity: \(args[bool: supportsOpacity]))")
  }
}

// MARK: - CalendarView

enum CalendarStory {
  static let selection = 0, limited = 1

  /// Only today onwards, two months of it, as the retained story.
  static let range: ClosedRange<Date> = StoryFixtures.now ... StoryFixtures.now.addingTimeInterval(60 * 86400)

  static let args: [ArgSpec] = [
    ArgSpec(name: "selection", summary: "The day picked: a binding.", control: .date, initial: .date(StoryFixtures.due)),
    .bool("limited", false, "Only today onwards can be picked."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("October"),
    StorySpec("From today", [("limited", .bool(true)), ("selection", .date(StoryFixtures.now))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var day = args[date: selection]
    let bounds: ClosedRange<Date>? = args[bool: limited] ? range : nil
    ui.popoverCard(.padding(10)) {
      if ui.calendar("selection", date: &day, in: bounds, today: StoryFixtures.now) { args[date: selection] = day }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.calendar(\"day\", date: &due\(args[bool: limited] ? ", in: Date() ... end" : ""))")
  }
}

// MARK: - TimePanel

enum TimePanelStory {
  static let selection = 0

  static let args: [ArgSpec] = [
    ArgSpec(name: "selection", summary: "The time: a binding.", control: .date, initial: .date(StoryFixtures.due))
  ]

  static let stories: [StorySpec] = [StorySpec("Open")]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var time = args[date: selection]
    ui.popoverCard {
      if ui.timePanel("selection", date: &time) { args[date: selection] = time }
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.timePanel(\"due time\", date: &due)")
  }
}

// MARK: - ColorPicker

enum ColorPickerStory {
  static let label = 0, selection = 1, supportsOpacity = 2

  static let args: [ArgSpec] = [
    .text("label", "Tint", "Its label."),
    ArgSpec(name: "selection", summary: "The colour: a binding.", control: .color, initial: .color(float4(0.0, 0.48, 1.0, 1))),  // design: a colour picker edits a plain colour
    .bool("supportsOpacity", true, "Whether it has an opacity slider."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Default"),
    StorySpec("Translucent", [("selection", .color(float4(0.2, 0.78, 0.35, 0.5)))]),  // design: a colour picker edits a plain colour
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var c = args[color: selection]
    if ui.colorPicker(ImText(args[text: label]), color: &c, supportsOpacity: args[bool: supportsOpacity], .frame(width: 360)) {
      args[color: selection] = c
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.colorPicker(\(swiftString(args[text: label])), color: &tint, supportsOpacity: \(args[bool: supportsOpacity]))")
  }
}

// MARK: - DatePicker

enum DatePickerStory {
  static let label = 0, selection = 1, style = 2, time = 3

  static let args: [ArgSpec] = [
    .text("label", "Due", "Its label."),
    ArgSpec(name: "selection", summary: "The date: a binding.", control: .date, initial: .date(StoryFixtures.due)),
    .options("style", ["compact", "graphical"], "compact", "Pills, or the calendar in place."),
    .bool("time", true, "Whether it picks the time too."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("Compact"),
    StorySpec("Graphical", layout: .padded, [("style", .option("graphical")), ("label", .text("Start")), ("time", .bool(false))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var date = args[date: selection]
    let parts: ImmediateContext.DatePickerComponents = args[bool: time] ? [.date, .hourAndMinute] : .date
    let look: ImmediateContext.DatePickerStyle = args[option: style] == 1 ? .graphical : .compact
    if ui.datePicker(ImText(args[text: label]), date: &date, components: parts, style: look, today: StoryFixtures.now, .frame(width: 380)) {
      args[date: selection] = date
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.datePicker(\(swiftString(args[text: label])), date: &due")
    if !args[bool: time] { out.write(", components: .date") }
    if args[option: style] == 1 { out.write(", style: .graphical") }
    out.write(")")
  }
}
